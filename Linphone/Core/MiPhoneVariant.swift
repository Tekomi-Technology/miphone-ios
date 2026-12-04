/*
 * miPhone build variants: std (default), tls (MIPHONE_TLS), vpn (MIPHONE_VPN, implies TLS behaviour).
 * The variant is chosen at build time with Variants/<name>.xcconfig (see VARIANTS.md).
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

import SwiftUI
import linphonesw
import Foundation

enum MiPhoneVariant {
#if MIPHONE_VPN
	static let name = "vpn"
	static let secureSip = true
	static let hasVpn = true
#elseif MIPHONE_TLS
	static let name = "tls"
	static let secureSip = true
	static let hasVpn = false
#else
	static let name = "std"
	static let secureSip = false
	static let hasVpn = false
#endif

	/// Transport preselected on the SIP login screen.
	static var defaultTransport: String { secureSip ? "TLS" : "TCP" }

	/// SIP hosts reached through the VPN; accounts pointing at them are left on their transport.
	static var vpnSipHosts = Set<String>()

	/// Called on the Core queue right before Core.start() (also when woken up by a VoIP push).
	static func beforeCoreStart(core: Core) {
		guard secureSip else { return }
		applySecureCoreSettings(core: core)
#if MIPHONE_VPN
		MiPhoneVPN.shared.ensureUpBeforeRegister()
#endif
	}

	/// Called on the Core queue when the Core is On, before accounts are used.
	static func onCoreStarted(core: Core) {
		guard secureSip else { return }
		applySecureCoreSettings(core: core)
#if MIPHONE_VPN
		MiPhoneVPN.shared.applySipRoute(core: core)
#endif
		migrateAccountsToTls(core: core)
	}

	static func applySecureCoreSettings(core: Core) {
		try? core.setMediaencryption(newValue: .SRTP)
		core.mediaEncryptionMandatory = true
		// Write the TLS verification flags to the config: calling core.verifyServerCertificates()
		// on a stopped Core (iOS enters foreground after core.stop()) dereferences a null Sal and
		// crashes. liblinphone reads these keys when the Core starts.
		core.config?.setInt(section: "sip", key: "verify_server_certs", value: 1)
		core.config?.setInt(section: "sip", key: "verify_server_cn", value: 1)
		// Core is running: also apply to the live Sal.
		if core.globalState == .On {
			core.verifyServerCertificates(yesno: true)
			core.verifyServerCn(yesno: true)
		}
		Log.info("[miPhone] \(name): SRTP mandatory, server certificate verification on")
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


extension View {
	/// vpn variant: adds a VPN button (top right) usable before login. No-op for std / tls.
	@ViewBuilder
	func miPhoneVpnEntry() -> some View {
#if MIPHONE_VPN
		self.overlay(alignment: .top) { MiPhoneVPNEntryButton() }
#else
		self
#endif
	}
}
