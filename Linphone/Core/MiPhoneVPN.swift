/*
 * miPhone "vpn" variant only (compiled with MIPHONE_VPN): WireGuard split tunnel to the PBX through the
 * MiPhoneTunnel Packet Tunnel extension, enrollment against the PBX portal, VPN screen.
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

#if MIPHONE_VPN

import AVFoundation
import CryptoKit
import Foundation
import linphonesw
import NetworkExtension
import Security
import SwiftUI
import UIKit

// MARK: - Profile

struct MiPhoneVPNProfile: Codable, Equatable {
	var address: String            // client address, e.g. 10.99.0.2/32
	var serverPublicKey: String
	var endpoint: String           // host:port
	var allowedIPs: String         // comma separated, e.g. 10.99.0.1/32
	var persistentKeepalive: Int = 25
	var sipHost: String = "10.99.0.1"
	var sipTransport: String = "tcp"
	var sipPort: Int = -1
	var sipDomain: String = CoreContext.tekomiDomain

	/// What the Packet Tunnel extension needs (no private key: it is read from the shared keychain).
	var providerConfiguration: [String: Any] {
		[
			"address": address,
			"serverPublicKey": serverPublicKey,
			"endpoint": endpoint,
			"allowedIPs": allowedIPs,
			"persistentKeepalive": persistentKeepalive
		]
	}
}

// MARK: - Keychain (private key shared with the tunnel extension)

enum MiPhoneVPNKeychain {
	static let accessGroup = "4PZ462R73Y.vn.tekomi.miphone.vpn.shared"
	static let service = "vn.tekomi.miphone.vpn"
	static let account = "wireguard-private-key"

	static func save(privateKey: String) -> Bool {
		delete()
		let query: [String: Any] = [
			kSecClass as String: kSecClassGenericPassword,
			kSecAttrService as String: service,
			kSecAttrAccount as String: account,
			kSecAttrAccessGroup as String: accessGroup,
			kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
			kSecValueData as String: Data(privateKey.utf8)
		]
		return SecItemAdd(query as CFDictionary, nil) == errSecSuccess
	}

	static func delete() {
		let query: [String: Any] = [
			kSecClass as String: kSecClassGenericPassword,
			kSecAttrService as String: service,
			kSecAttrAccount as String: account,
			kSecAttrAccessGroup as String: accessGroup
		]
		SecItemDelete(query as CFDictionary)
	}

	static func hasKey() -> Bool {
		let query: [String: Any] = [
			kSecClass as String: kSecClassGenericPassword,
			kSecAttrService as String: service,
			kSecAttrAccount as String: account,
			kSecAttrAccessGroup as String: accessGroup,
			kSecReturnData as String: false
		]
		return SecItemCopyMatching(query as CFDictionary, nil) == errSecSuccess
	}
}

// MARK: - Enrollment (POST https://td1.tekomi.vn/pbx-admin/api/vpn/enroll {code, public_key})

enum MiPhoneVPNEnroll {
	static let defaultURL = "https://td1.tekomi.vn/pbx-admin/api/vpn/enroll"

	struct EnrollError: LocalizedError {
		let status: Int
		let code: String
		var errorDescription: String? {
			switch code {
			case "code_not_found": return "không tìm thấy mã, hãy kiểm tra lại"
			case "code_expired": return "mã đã hết hạn, hãy tạo mã mới"
			case "code_already_used": return "mã đã được dùng, hãy tạo mã mới"
			case "vpn_disabled_for_tenant": return "công ty bạn chưa bật VPN"
			case "vpn_quota_reached": return "đã đủ số thiết bị VPN, liên hệ quản trị viên"
			case "rate_limited": return "thử quá nhiều lần, đợi một phút"
			default:
				if status == 429 { return "thử quá nhiều lần, đợi một phút rồi thử lại" }
				if status == 410 { return "mã đã hết hạn hoặc đã dùng, hãy tạo mã mới" }
				return "\(code) (HTTP \(status))"
			}
		}
	}

	/// QR payload {"url", "code", "ext", "tenant"} or a bare code.
	static func parseQR(_ text: String) -> (url: String, code: String)? {
		let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
		if trimmed.hasPrefix("{"),
		   let data = trimmed.data(using: .utf8),
		   let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
		   let code = obj["code"] as? String {
			return ((obj["url"] as? String) ?? defaultURL, code)
		}
		return trimmed.isEmpty ? nil : (defaultURL, trimmed)
	}

	static func endpointURL(_ input: String) -> String {
		var url = input.trimmingCharacters(in: .whitespacesAndNewlines)
		while url.hasSuffix("/") { url.removeLast() }
		if url.isEmpty { return defaultURL }
		if !url.hasPrefix("http://") && !url.hasPrefix("https://") { url = "https://" + url }
		if url.hasSuffix("/vpn/enroll") { return url }
		if url.hasSuffix("/pbx-admin") { return url + "/api/vpn/enroll" }
		return url + "/pbx-admin/api/vpn/enroll"
	}

	static func enroll(url: String, code: String) async throws -> MiPhoneVPNProfile {
		let privateKey = Curve25519.KeyAgreement.PrivateKey()
		let publicKey = privateKey.publicKey.rawRepresentation.base64EncodedString()

		guard let endpoint = URL(string: endpointURL(url)) else { throw EnrollError(status: 0, code: "bad_url") }
		var request = URLRequest(url: endpoint, timeoutInterval: 15)
		request.httpMethod = "POST"
		request.setValue("application/json", forHTTPHeaderField: "Content-Type")
		request.setValue(String("\(UIDevice.current.name) (\(UIDevice.current.model))".prefix(64)), forHTTPHeaderField: "X-Device-Name")
		request.httpBody = try JSONSerialization.data(withJSONObject: [
			"code": code.trimmingCharacters(in: .whitespacesAndNewlines),
			"public_key": publicKey
		])
		let (data, response) = try await URLSession.shared.data(for: request)
		let status = (response as? HTTPURLResponse)?.statusCode ?? 0
		let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
		guard (200..<300).contains(status) else {
			throw EnrollError(status: status, code: (obj["error"] as? String) ?? "http_\(status)")
		}
		let profile = try profile(from: obj)
		guard MiPhoneVPNKeychain.save(privateKey: privateKey.rawRepresentation.base64EncodedString()) else {
			throw EnrollError(status: status, code: "keychain_error")
		}
		return profile
	}

	static func profile(from obj: [String: Any]) throws -> MiPhoneVPNProfile {
		let wg = obj["wireguard"] as? [String: Any] ?? obj
		let sip = obj["sip"] as? [String: Any] ?? obj
		func str(_ dict: [String: Any], _ keys: String...) -> String? {
			for key in keys {
				if let value = dict[key] as? String, !value.isEmpty { return value }
				if let value = dict[key] as? [String] { return value.joined(separator: ",") }
			}
			return nil
		}
		guard var address = str(wg, "address", "assigned_ip", "client_ip"),
			  let serverKey = str(wg, "server_public_key", "public_key"),
			  let endpoint = str(wg, "endpoint", "server_endpoint") else {
			throw EnrollError(status: 200, code: "invalid_response")
		}
		if !address.contains("/") { address += "/32" }
		var profile = MiPhoneVPNProfile(
			address: address,
			serverPublicKey: serverKey,
			endpoint: endpoint,
			allowedIPs: str(wg, "allowed_ips") ?? "10.99.0.1/32"
		)
		// DNS is ignored on purpose: split tunnel, only the PBX goes through the VPN.
		profile.persistentKeepalive = (wg["persistent_keepalive"] as? Int) ?? 25
		profile.sipHost = (str(sip, "sip_host", "host", "server") ?? "10.99.0.1").components(separatedBy: ":")[0]
		profile.sipTransport = (str(sip, "sip_transport", "transport") ?? "tcp").lowercased()
		profile.sipPort = (sip["sip_port"] as? Int) ?? (sip["port"] as? Int) ?? -1
		profile.sipDomain = str(sip, "sip_domain", "domain") ?? str(obj, "domain") ?? CoreContext.tekomiDomain
		return profile
	}

	/// Manual fallback: a wg-quick .conf ([Interface] PrivateKey/Address, [Peer] PublicKey/Endpoint/AllowedIPs).
	static func profile(fromConf text: String, sipHost: String, sipTransport: String) throws -> MiPhoneVPNProfile {
		var values: [String: String] = [:]
		for rawLine in text.components(separatedBy: .newlines) {
			let line = rawLine.components(separatedBy: "#")[0]
			let parts = line.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
			if parts.count == 2 { values[parts[0].lowercased()] = parts[1] }
		}
		guard let privateKey = values["privatekey"], Data(base64Encoded: privateKey)?.count == 32,
			  let address = values["address"]?.components(separatedBy: ",").first,
			  let publicKey = values["publickey"], let endpoint = values["endpoint"] else {
			throw EnrollError(status: 0, code: "cấu hình thiếu PrivateKey/Address/PublicKey/Endpoint")
		}
		var profile = MiPhoneVPNProfile(
			address: address.contains("/") ? address : address + "/32",
			serverPublicKey: publicKey,
			endpoint: endpoint,
			allowedIPs: values["allowedips"] ?? "10.99.0.1/32"
		)
		profile.persistentKeepalive = Int(values["persistentkeepalive"] ?? "") ?? 25
		let host = sipHost.trimmingCharacters(in: .whitespaces)
		profile.sipHost = host.isEmpty ? (profile.allowedIPs.components(separatedBy: ",")[0].components(separatedBy: "/")[0]) : host
		let transport = sipTransport.trimmingCharacters(in: .whitespaces).lowercased()
		profile.sipTransport = transport.isEmpty ? "tcp" : transport
		guard MiPhoneVPNKeychain.save(privateKey: privateKey) else { throw EnrollError(status: 0, code: "keychain_error") }
		return profile
	}
}

// MARK: - Tunnel manager

final class MiPhoneVPN: ObservableObject {
	static let shared = MiPhoneVPN()
	static let tunnelBundleId = "vn.tekomi.miphone.vpn.tunnel"
	private static let profileKey = "miphone_vpn_profile"
	private static let enabledKey = "miphone_vpn_enabled"
	private static let origSection = "miphone_vpn_orig"

	@Published private(set) var status: NEVPNStatus = .invalid
	@Published private(set) var profile: MiPhoneVPNProfile?
	@Published var lastError: String?

	var enabled: Bool {
		get { UserDefaults.standard.bool(forKey: Self.enabledKey) }
		set { UserDefaults.standard.set(newValue, forKey: Self.enabledKey) }
	}

	private var manager: NETunnelProviderManager?
	private var observer: NSObjectProtocol?

	/// True only when the WireGuard handshake with the PBX completed recently (a "connected" NEVPNStatus is not enough).
	private var tunnelHealthy = false

	/// Asks the Packet Tunnel for its runtime state and checks last_handshake_time_sec (< 3 min old).
	private func probeHandshake(_ done: @escaping (Bool) -> Void) {
		guard let session = manager?.connection as? NETunnelProviderSession, statusSnapshot == .connected else { done(false); return }
		do {
			try session.sendProviderMessage(Data([1])) { data in
				guard let data = data, let text = String(data: data, encoding: .utf8) else { done(false); return }
				var best: Int64 = 0
				for line in text.split(separator: "\n") where line.hasPrefix("last_handshake_time_sec=") {
					best = max(best, Int64(line.dropFirst("last_handshake_time_sec=".count)) ?? 0)
				}
				let age = Int64(Date().timeIntervalSince1970) - best
				Log.info("[miPhone VPN] handshake probe: last_handshake_time_sec=\(best) age=\(best > 0 ? age : -1)s")
				done(best > 0 && age < 180)
			}
		} catch {
			Log.error("[miPhone VPN] handshake probe failed: \(error)")
			done(false)
		}
	}

	/// After the tunnel reports connected, keep probing (every 3 s) until the handshake is real; then switch the SIP route.
	private func refreshHealth(attempts: Int) {
		probeHandshake { healthy in
			if healthy != self.tunnelHealthy {
				self.tunnelHealthy = healthy
				Log.info("[miPhone VPN] tunnel healthy=\(healthy)")
				CoreContext.shared.doOnCoreQueue { core in self.applySipRoute(core: core) }
			}
			if !healthy && attempts > 0 && self.statusSnapshot == .connected {
				DispatchQueue.main.asyncAfter(deadline: .now() + 3) { self.refreshHealth(attempts: attempts - 1) }
			}
		}
	}

	private init() {
		if let data = UserDefaults.standard.data(forKey: Self.profileKey) {
			profile = try? JSONDecoder().decode(MiPhoneVPNProfile.self, from: data)
		}
		if let host = profile?.sipHost { MiPhoneVariant.vpnSipHosts.insert(host) }
		observer = NotificationCenter.default.addObserver(forName: .NEVPNStatusDidChange, object: nil, queue: .main) { [weak self] note in
			guard let self = self, let connection = note.object as? NEVPNConnection,
				  connection === self.manager?.connection else { return }
			self.updateStatus(connection.status)
		}
		loadManager(completion: nil)
	}

	var isConnected: Bool { status == .connected }

	private func updateStatus(_ newStatus: NEVPNStatus) {
		let changed = newStatus != status
		DispatchQueue.main.async { self.status = newStatus }
		statusSnapshot = newStatus
		if changed {
			Log.info("[miPhone VPN] Tunnel status \(newStatus.rawValue)")
			if newStatus != .connected { tunnelHealthy = false }
			CoreContext.shared.doOnCoreQueue { core in self.applySipRoute(core: core) }
			if newStatus == .connected { DispatchQueue.main.async { self.refreshHealth(attempts: 10) } }
		}
	}

	/// Thread-safe copy of the status for the Core queue.
	private var statusSnapshot: NEVPNStatus = .invalid

	func loadManager(completion: ((NETunnelProviderManager?) -> Void)?) {
		NETunnelProviderManager.loadAllFromPreferences { managers, error in
			if let error = error { Log.error("[miPhone VPN] load preferences: \(error)") }
			let found = managers?.first { ($0.protocolConfiguration as? NETunnelProviderProtocol)?.providerBundleIdentifier == Self.tunnelBundleId }
			self.manager = found
			self.updateStatus(found?.connection.status ?? .invalid)
			completion?(found)
		}
	}

	func save(profile: MiPhoneVPNProfile) {
		if let data = try? JSONEncoder().encode(profile) { UserDefaults.standard.set(data, forKey: Self.profileKey) }
		MiPhoneVariant.vpnSipHosts.insert(profile.sipHost)
		DispatchQueue.main.async { self.profile = profile }
		self.profile = profile
		configure(enabled: enabled, completion: nil)
	}

	func removeProfile() {
		if MiPhoneVariant.mode == .vpn { MiPhoneVariant.setMode(.tls) }
		setEnabled(false)
		manager?.removeFromPreferences { _ in }
		manager = nil
		MiPhoneVPNKeychain.delete()
		UserDefaults.standard.removeObject(forKey: Self.profileKey)
		DispatchQueue.main.async { self.profile = nil; self.status = .invalid }
		statusSnapshot = .invalid
		CoreContext.shared.doOnCoreQueue { core in self.applySipRoute(core: core) }
	}

	func setEnabled(_ on: Bool) {
		enabled = on
		configure(enabled: on) { error in
			if let error = error {
				DispatchQueue.main.async { self.lastError = error.localizedDescription }
			}
		}
	}

	/// Creates/updates the system VPN configuration. On-demand keeps the tunnel up whenever a network is
	/// available, so a VoIP push wake-up finds it connected (or connecting) before the Core registers.
	private func configure(enabled on: Bool, completion: ((Error?) -> Void)?) {
		guard let profile = profile else { completion?(nil); return }
		loadManager { existing in
			let manager = existing ?? NETunnelProviderManager()
			let proto = (manager.protocolConfiguration as? NETunnelProviderProtocol) ?? NETunnelProviderProtocol()
			proto.providerBundleIdentifier = Self.tunnelBundleId
			proto.serverAddress = profile.endpoint
			proto.providerConfiguration = profile.providerConfiguration
			proto.includeAllNetworks = false
			proto.disconnectOnSleep = false
			manager.protocolConfiguration = proto
			manager.localizedDescription = "miPhone"
			let rule = NEOnDemandRuleConnect()
			rule.interfaceTypeMatch = .any
			manager.onDemandRules = [rule]
			manager.isOnDemandEnabled = on
			manager.isEnabled = true
			manager.saveToPreferences { error in
				if let error = error {
					Log.error("[miPhone VPN] save preferences: \(error)")
					completion?(error)
					return
				}
				manager.loadFromPreferences { _ in
					self.manager = manager
					if on {
						do { try manager.connection.startVPNTunnel() } catch { completion?(error); return }
					} else {
						manager.connection.stopVPNTunnel()
					}
					completion?(nil)
				}
			}
		}
	}

	/// Core queue, before Core.start(): if the VPN is enabled, start the tunnel and wait (max 4 s) for it.
	func ensureUpBeforeRegister() {
		guard MiPhoneVariant.mode == .vpn, enabled, profile != nil else { return }
		if statusSnapshot == .connected { return }
		let loaded = DispatchSemaphore(value: 0)
		DispatchQueue.main.async {
			self.loadManager { manager in
				if let manager = manager, manager.connection.status != .connected, manager.connection.status != .connecting {
					try? manager.connection.startVPNTunnel()
				}
				loaded.signal()
			}
		}
		_ = loaded.wait(timeout: .now() + 2)
		let deadline = Date().addingTimeInterval(4)
		while Date() < deadline {
			if let status = manager?.connection.status { statusSnapshot = status }
			if statusSnapshot == .connected { break }
			usleep(100_000)
		}
		Log.info("[miPhone VPN] Before Core start: tunnel status \(statusSnapshot.rawValue)")
		// A connected NEVPNStatus can still be a dead tunnel (no handshake): wait briefly for a real one.
		var healthy = false
		let probeEnd = Date().addingTimeInterval(3)
		while statusSnapshot == .connected && Date() < probeEnd && !healthy {
			let sem = DispatchSemaphore(value: 0)
			DispatchQueue.main.async { self.probeHandshake { ok in healthy = ok; sem.signal() } }
			_ = sem.wait(timeout: .now() + 1)
			if !healthy { usleep(500_000) }
		}
		tunnelHealthy = healthy
		Log.info("[miPhone VPN] Before Core start: tunnel healthy=\(healthy)")
		if statusSnapshot == .connected && !healthy { DispatchQueue.main.async { self.refreshHealth(attempts: 10) } }
	}

	/// Tunnel up: Tekomi accounts (and the enrolled domain) use sip:<sip_host>;transport=<t> as server AND route
	/// (liblinphone sends REGISTER to the server address only). Tunnel down: saved public settings are restored.
	func applySipRoute(core: Core) {
		guard let config = core.config else { return }
		let up = MiPhoneVariant.mode == .vpn && profile != nil && statusSnapshot == .connected && tunnelHealthy
		let domains: Set<String> = [CoreContext.tekomiDomain, profile?.sipDomain ?? CoreContext.tekomiDomain]
		var changed = false
		for account in core.accountList {
			guard let params = account.params, let identity = params.identityAddress,
				  domains.contains(identity.domain ?? ""), let newParams = params.clone() else { continue }
			let key = identity.asStringUriOnly()
			let saved = config.getString(section: Self.origSection, key: key, defaultString: "") ?? ""
			if up, let profile = profile {
				let port = profile.sipPort > 0 ? ":\(profile.sipPort)" : ""
				let vpnUri = "sip:\(profile.sipHost)\(port);transport=\(profile.sipTransport)"
				if params.serverAddress?.asStringUriOnly() == vpnUri,
				   params.routesAddresses.map({ $0.asStringUriOnly() }) == [vpnUri] { continue }
				guard let vpnAddress = try? Factory.Instance.createAddress(addr: vpnUri) else { continue }
				if saved.isEmpty {
					let orig = (params.serverAddress?.asString() ?? "") + "\n" + params.routesAddresses.map { $0.asString() }.joined(separator: "\t")
					config.setString(section: Self.origSection, key: key, value: orig)
				}
				try? newParams.setServeraddress(newValue: vpnAddress)
				try? newParams.setRoutesaddresses(newValue: [vpnAddress])
				Log.info("[miPhone VPN] Account \(key) now uses the VPN: \(vpnUri)")
			} else {
				if saved.isEmpty { continue }
				let parts = saved.components(separatedBy: "\n")
				let server = (try? Factory.Instance.createAddress(addr: parts[0]))
					?? (try? Factory.Instance.createAddress(addr: "sip:\(CoreContext.tekomiDomain);transport=tls"))
				if let server = server { try? newParams.setServeraddress(newValue: server) }
				let routes = (parts.count > 1 ? parts[1] : "").components(separatedBy: "\t")
					.filter { !$0.isEmpty }
					.compactMap { try? Factory.Instance.createAddress(addr: $0) }
				try? newParams.setRoutesaddresses(newValue: routes)
				config.cleanEntry(section: Self.origSection, key: key)
				Log.info("[miPhone VPN] Account \(key) back on the public address")
			}
			account.params = newParams
			changed = true
		}
		if changed {
			try? config.sync()
			core.refreshRegisters()
		}
	}
}

// MARK: - QR scanner

struct MiPhoneVPNQRScanner: UIViewControllerRepresentable {
	var onCode: (String) -> Void

	func makeUIViewController(context: Context) -> ScannerController {
		let controller = ScannerController()
		controller.onCode = onCode
		return controller
	}

	func updateUIViewController(_ uiViewController: ScannerController, context: Context) {}

	final class ScannerController: UIViewController, AVCaptureMetadataOutputObjectsDelegate {
		var onCode: ((String) -> Void)?
		private let session = AVCaptureSession()
		private var done = false

		override func viewDidLoad() {
			super.viewDidLoad()
			view.backgroundColor = .black
			guard let device = AVCaptureDevice.default(for: .video),
				  let input = try? AVCaptureDeviceInput(device: device),
				  session.canAddInput(input) else { return }
			session.addInput(input)
			let output = AVCaptureMetadataOutput()
			guard session.canAddOutput(output) else { return }
			session.addOutput(output)
			output.setMetadataObjectsDelegate(self, queue: .main)
			output.metadataObjectTypes = [.qr]
			let preview = AVCaptureVideoPreviewLayer(session: session)
			preview.videoGravity = .resizeAspectFill
			preview.frame = view.layer.bounds
			view.layer.addSublayer(preview)
			DispatchQueue.global(qos: .userInitiated).async { self.session.startRunning() }
		}

		override func viewDidLayoutSubviews() {
			super.viewDidLayoutSubviews()
			view.layer.sublayers?.first?.frame = view.layer.bounds
		}

		override func viewWillDisappear(_ animated: Bool) {
			super.viewWillDisappear(animated)
			session.stopRunning()
		}

		func metadataOutput(_ output: AVCaptureMetadataOutput, didOutput metadataObjects: [AVMetadataObject], from connection: AVCaptureConnection) {
			guard !done, let object = metadataObjects.first as? AVMetadataMachineReadableCodeObject,
				  let value = object.stringValue else { return }
			done = true
			onCode?(value)
		}
	}
}

// MARK: - VPN screen

struct MiPhoneVPNView: View {
	@ObservedObject var vpn = MiPhoneVPN.shared
	@Environment(\.dismiss) private var dismiss
	@State private var url = MiPhoneVPNEnroll.defaultURL
	@State private var code = ""
	@State private var conf = ""
	@State private var sipHost = ""
	@State private var sipTransport = ""
	@State private var busy = false
	@State private var message: String?
	@State private var showScanner = false
	@State private var enabled = MiPhoneVariant.mode == .vpn

	private var statusText: String {
		switch vpn.status {
		case .connected: return "đã kết nối"
		case .connecting, .reasserting: return "đang kết nối…"
		case .disconnecting: return "đang ngắt…"
		default: return "đang tắt"
		}
	}

	var body: some View {
		NavigationView {
			Form {
				Section {
					Text("Trạng thái: \(statusText)")
					if let profile = vpn.profile {
						Text("Endpoint: \(profile.endpoint)\nIP: \(profile.address)\nRoutes: \(profile.allowedIPs)\nSIP: \(profile.sipHost) (\(profile.sipTransport))")
							.font(.footnote)
						Toggle("Dùng chế độ VPN", isOn: $enabled)
							.onChange(of: enabled) { value in MiPhoneVariant.setMode(value ? .vpn : .tls) }
					} else {
						Text("Chưa có cấu hình VPN. Quét mã QR trên web tổng đài hoặc nhập mã kích hoạt.")
							.font(.footnote)
					}
					if let error = vpn.lastError { Text(error).foregroundColor(.red).font(.footnote) }
				}

				Section(header: Text("Cài đặt từ web tổng đài")) {
					Button("Quét mã QR") { showScanner = true }
					TextField("Địa chỉ tổng đài", text: $url)
						.keyboardType(.URL).autocapitalization(.none).disableAutocorrection(true)
					TextField("Mã kích hoạt", text: $code)
						.autocapitalization(.allCharacters).disableAutocorrection(true)
					Button(busy ? "Đang kích hoạt…" : "Kích hoạt") { enroll() }
						.disabled(busy || code.isEmpty)
				}

				Section(header: Text("Nhập cấu hình thủ công (.conf)")) {
					TextEditor(text: $conf)
						.font(.system(.footnote, design: .monospaced))
						.frame(minHeight: 120)
					TextField("Địa chỉ SIP trong VPN (mặc định 10.99.0.1)", text: $sipHost)
						.autocapitalization(.none).disableAutocorrection(true)
					TextField("Giao thức SIP trong VPN: udp, tcp hoặc tls (mặc định tcp)", text: $sipTransport)
						.autocapitalization(.none).disableAutocorrection(true)
					Button("Nhập cấu hình") { importConf() }.disabled(conf.isEmpty)
				}

				Section(footer: Text("VPN này chỉ chuyển lưu lượng tới tổng đài (10.99.0.1); Internet còn lại không đi qua VPN. Khi bật, VPN tự kết nối lại mỗi khi có mạng để nhận cuộc gọi.\n\nWireGuard® (WireGuardKit, MIT). miPhone: GNU GPLv3, https://github.com/Tekomi-Technology/miphone-ios")) {
					if vpn.profile != nil {
						Button("Xoá cấu hình VPN", role: .destructive) { vpn.removeProfile(); enabled = false }
					}
				}

				if let message = message {
					Section { Text(message).font(.footnote) }
				}
			}
			.navigationTitle("Kết nối riêng (VPN)")
			.navigationBarTitleDisplayMode(.inline)
			.toolbar {
				ToolbarItem(placement: .navigationBarTrailing) { Button("Đóng") { dismiss() } }
			}
			.sheet(isPresented: $showScanner) {
				MiPhoneVPNQRScanner { text in
					showScanner = false
					if let parsed = MiPhoneVPNEnroll.parseQR(text) {
						url = parsed.url
						code = parsed.code
						enroll()
					} else {
						message = "Mã QR này không phải mã VPN của miPhone"
					}
				}
				.ignoresSafeArea()
			}
		}
	}

	private func enroll() {
		busy = true
		message = nil
		Task {
			do {
				let profile = try await MiPhoneVPNEnroll.enroll(url: url, code: code)
				await MainActor.run {
					vpn.save(profile: profile)
					busy = false
					code = ""
					message = "Đã lưu cấu hình VPN. Bật công tắc để kết nối."
				}
			} catch {
				await MainActor.run {
					busy = false
					message = "Kích hoạt thất bại: \(error.localizedDescription)"
				}
			}
		}
	}

	private func importConf() {
		do {
			let profile = try MiPhoneVPNEnroll.profile(fromConf: conf, sipHost: sipHost, sipTransport: sipTransport)
			vpn.save(profile: profile)
			conf = ""
			message = "Đã nhập cấu hình"
		} catch {
			message = "Cấu hình không hợp lệ: \(error.localizedDescription)"
		}
	}
}

#endif
