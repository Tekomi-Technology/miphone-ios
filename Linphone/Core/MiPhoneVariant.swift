/*
 * miPhone connection modes. Two apps share this code:
 *   - "miPhone"      (no flag):        modes standard / tls
 *   - "miPhone VPN"  (MIPHONE_VPN):    modes standard / tls / vpn
 * The mode is a runtime setting (UserDefaults) changed from the "Ket noi" screen, which is also
 * reachable before login. See VARIANTS.md.
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

import SwiftUI
import linphonesw
import Foundation

enum ConnectionMode: String, CaseIterable {
	case standard, tls, vpn

	var title: String {
		switch self {
		case .standard: return "Thường"
		case .tls: return "TLS"
		case .vpn: return "VPN"
		}
	}

	var detail: String {
		switch self {
		case .standard: return "Như trước đây: SIP qua TCP/UDP, mã hoá giọng nói không bắt buộc."
		case .tls: return "SIP qua TLS (cổng 5061) kiểm tra chứng chỉ, giọng nói mã hoá SRTP bắt buộc. Máy đối diện phải hỗ trợ SRTP."
		case .vpn: return "TLS + SRTP, và toàn bộ tín hiệu tới tổng đài đi qua đường hầm VPN WireGuard (cần mã kích hoạt từ web tổng đài)."
		}
	}
}

enum MiPhoneVariant {
#if MIPHONE_VPN
	static let name = "vpn"
	static let hasVpn = true
	static let defaultMode: ConnectionMode = .tls
#else
	static let name = "std"
	static let hasVpn = false
	static let defaultMode: ConnectionMode = .standard
#endif

	private static let modeKey = "miphone_connection_mode"

	static var availableModes: [ConnectionMode] { hasVpn ? [.standard, .tls, .vpn] : [.standard, .tls] }

	/// Current connection mode (thread-safe: UserDefaults).
	static var mode: ConnectionMode {
		if let raw = UserDefaults.standard.string(forKey: modeKey),
		   let stored = ConnectionMode(rawValue: raw), availableModes.contains(stored) { return stored }
		return defaultMode
	}

	/// TLS + mandatory SRTP (tls and vpn modes).
	static var secureSip: Bool { mode != .standard }

	/// Transport preselected on the SIP login screen.
	static var defaultTransport: String { secureSip ? "TLS" : "TCP" }

	/// SIP hosts reached through the VPN; accounts pointing at them are left on their transport.
	static var vpnSipHosts = Set<String>()

	/// Changes the mode and applies it right away (no restart): media/TLS settings, account transports,
	/// VPN tunnel and routes, then re-registers.
	static func setMode(_ new: ConnectionMode) {
		guard availableModes.contains(new) else { return }
		let old = mode
		UserDefaults.standard.set(new.rawValue, forKey: modeKey)
		guard old != new else { return }
		Log.info("[miPhone] Connection mode \(old.rawValue) -> \(new.rawValue)")
#if MIPHONE_VPN
		MiPhoneVPN.shared.setEnabled(new == .vpn)
#endif
		CoreContext.shared.doOnCoreQueue { core in
			applyMediaSettings(core: core)
			if secureSip { migrateAccountsToTls(core: core) }
#if MIPHONE_VPN
			MiPhoneVPN.shared.applySipRoute(core: core)
#endif
			core.refreshRegisters()
		}
	}

	/// Called on the Core queue right before Core.start() (also when woken up by a VoIP push).
	static func beforeCoreStart(core: Core) {
		applyMediaSettings(core: core)
#if MIPHONE_VPN
		MiPhoneVPN.shared.ensureUpBeforeRegister()
#endif
	}

	/// Called on the Core queue when the Core is On, before accounts are used.
	static func onCoreStarted(core: Core) {
		applyMediaSettings(core: core)
#if MIPHONE_VPN
		MiPhoneVPN.shared.applySipRoute(core: core)
#endif
		if secureSip { migrateAccountsToTls(core: core) }
	}

	/// Media encryption and TLS verification for the current mode.
	static func applyMediaSettings(core: Core) {
		if secureSip {
			try? core.setMediaencryption(newValue: .SRTP)
			core.mediaEncryptionMandatory = true
			// Write the TLS verification flags to the config: calling core.verifyServerCertificates()
			// on a stopped Core (iOS enters foreground after core.stop()) dereferences a null Sal and
			// crashes. liblinphone reads these keys when the Core starts.
			core.config?.setInt(section: "sip", key: "verify_server_certs", value: 1)
			core.config?.setInt(section: "sip", key: "verify_server_cn", value: 1)
			if core.globalState == .On {
				core.verifyServerCertificates(yesno: true)
				core.verifyServerCn(yesno: true)
			}
		} else {
			try? core.setMediaencryption(newValue: .None)
			core.mediaEncryptionMandatory = false
		}
		Log.info("[miPhone] mode \(mode.rawValue): media encryption \(secureSip ? "SRTP mandatory" : "none")")
	}

	/// Tekomi accounts still on UDP/TCP are moved to TLS (port 5061 by default).
	static func migrateAccountsToTls(core: Core) {
		for account in core.accountList {
			guard let params = account.params,
				  params.identityAddress?.domain == CoreContext.tekomiDomain,
				  let server = params.serverAddress,
				  !vpnSipHosts.contains(server.domain ?? ""),
				  server.transport != .Tls,
				  let newParams = params.clone(),
				  let newServer = server.clone() else { continue }
			try? newServer.setTransport(newValue: .Tls)
			if newServer.port == 5060 { try? newServer.setPort(newValue: -1) }
			try? newParams.setServeraddress(newValue: newServer)
			let routes = params.routesAddresses.map { route -> Address in
				if vpnSipHosts.contains(route.domain ?? "") { return route }
				let copy = route.clone() ?? route
				try? copy.setTransport(newValue: .Tls)
				if copy.port == 5060 { try? copy.setPort(newValue: -1) }
				return copy
			}
			try? newParams.setRoutesaddresses(newValue: routes)
			account.params = newParams
			Log.info("[miPhone] Account \(params.identityAddress?.asStringUriOnly() ?? "") moved to TLS: \(newServer.asStringUriOnly())")
		}
	}
}

// MARK: - Connection screen (all builds)

struct MiPhoneConnectionView: View {
	@Environment(\.dismiss) private var dismiss
	@State private var mode = MiPhoneVariant.mode
	@State private var showVpn = false
	@State private var alertMessage: String?

	var body: some View {
		NavigationView {
			Form {
				Section(header: Text("Chế độ kết nối")) {
					Picker("Chế độ", selection: $mode) {
						ForEach(MiPhoneVariant.availableModes, id: \.self) { Text($0.title).tag($0) }
					}
					.pickerStyle(.segmented)
					Text(mode.detail).font(.footnote)
				}
#if MIPHONE_VPN
				Section(footer: Text("VPN chỉ chuyển lưu lượng tới tổng đài; Internet còn lại không đi qua VPN.")) {
					Button("Cài đặt VPN (mã kích hoạt, QR)…") { showVpn = true }
				}
#endif
				Section(footer: Text("Đổi chế độ có hiệu lực ngay. Tài khoản đăng nhập mới dùng giao thức mặc định của chế độ đang chọn.")) {
					EmptyView()
				}
			}
			.navigationTitle("Kết nối")
			.navigationBarTitleDisplayMode(.inline)
			.toolbar { ToolbarItem(placement: .navigationBarTrailing) { Button("Đóng") { dismiss() } } }
			.onChange(of: mode) { value in
#if MIPHONE_VPN
				if value == .vpn && MiPhoneVPN.shared.profile == nil {
					mode = MiPhoneVariant.mode
					alertMessage = "Chưa có cấu hình VPN. Hãy kích hoạt VPN bằng mã từ web tổng đài trước."
					showVpn = true
					return
				}
#endif
				MiPhoneVariant.setMode(value)
			}
			.alert(item: Binding(get: { alertMessage.map { AlertText(text: $0) } }, set: { _ in alertMessage = nil })) { item in
				Alert(title: Text(item.text))
			}
#if MIPHONE_VPN
			.sheet(isPresented: $showVpn, onDismiss: { mode = MiPhoneVariant.mode }) { MiPhoneVPNView() }
#endif
		}
		.navigationViewStyle(StackNavigationViewStyle())
	}

	private struct AlertText: Identifiable { let text: String; var id: String { text } }
}

/// Floating "Kết nối" button on the welcome / login screens (the side menu only exists after login).
struct MiPhoneConnectionEntryButton: View {
	@State private var show = false

	var body: some View {
		Button {
			show = true
		} label: {
			Label("Kết nối", systemImage: "lock.shield")
				.font(.system(size: 15, weight: .semibold))
				.foregroundColor(.primary)
				.padding(.horizontal, 14)
				.padding(.vertical, 8)
				.background(.thinMaterial)
				.clipShape(Capsule())
				.overlay(Capsule().stroke(Color.gray.opacity(0.4), lineWidth: 1))
		}
		.padding(.top, 8)
		.sheet(isPresented: $show) { MiPhoneConnectionView() }
	}
}

extension View {
	/// Adds the "Kết nối" button (top centre), usable before login.
	func miPhoneVpnEntry() -> some View {
		self.overlay(alignment: .top) { MiPhoneConnectionEntryButton() }
	}
}
