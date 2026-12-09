/*
 * miPhone "vpn" variant: WireGuard Packet Tunnel (split tunnel to the PBX only) built on WireGuardKit (MIT).
 * Configuration comes from NETunnelProviderProtocol.providerConfiguration (set by the app);
 * the private key is read from the keychain group shared with the app.
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

import Foundation
import NetworkExtension
import os.log
import Security
import WireGuardKit

final class PacketTunnelProvider: NEPacketTunnelProvider {
	private lazy var adapter = WireGuardAdapter(with: self) { _, message in
		os_log("WireGuard: %{public}@", message)
	}

	private enum TunnelError: Error { case missingConfiguration(String) }

	override func startTunnel(options: [String: NSObject]?, completionHandler: @escaping (Error?) -> Void) {
		do {
			let configuration = try makeConfiguration()
			adapter.start(tunnelConfiguration: configuration) { error in
				if let error = error { os_log("miPhone tunnel start failed: %{public}@", String(describing: error)) }
				completionHandler(error)
			}
		} catch {
			os_log("miPhone tunnel configuration error: %{public}@", String(describing: error))
			completionHandler(error)
		}
	}

	override func stopTunnel(with reason: NEProviderStopReason, completionHandler: @escaping () -> Void) {
		adapter.stop { _ in completionHandler() }
	}

	/// The app asks for the WireGuard runtime state (UAPI text, includes last_handshake_time_sec) to know whether the
	/// tunnel really reaches the PBX; NEVPNStatus alone says "connected" even when the handshake never completes.
	override func handleAppMessage(_ messageData: Data, completionHandler: ((Data?) -> Void)? = nil) {
		adapter.getRuntimeConfiguration { settings in
			completionHandler?(settings?.data(using: .utf8))
		}
	}

	private func makeConfiguration() throws -> TunnelConfiguration {
		guard let proto = protocolConfiguration as? NETunnelProviderProtocol,
			  let config = proto.providerConfiguration else { throw TunnelError.missingConfiguration("providerConfiguration") }
		guard let keyString = readPrivateKey(), let privateKey = PrivateKey(base64Key: keyString) else {
			throw TunnelError.missingConfiguration("private key")
		}
		var interface = InterfaceConfiguration(privateKey: privateKey)
		if let address = config["address"] as? String {
			interface.addresses = address.split(separator: ",").compactMap { IPAddressRange(from: $0.trimmingCharacters(in: .whitespaces)) }
		}
		// No DNS: only the PBX is routed through the tunnel.
		guard let serverKeyString = config["serverPublicKey"] as? String,
			  let serverKey = PublicKey(base64Key: serverKeyString) else { throw TunnelError.missingConfiguration("server key") }
		var peer = PeerConfiguration(publicKey: serverKey)
		if let endpoint = config["endpoint"] as? String { peer.endpoint = Endpoint(from: endpoint) }
		let allowed = (config["allowedIPs"] as? String) ?? "10.99.0.1/32"
		peer.allowedIPs = allowed.split(separator: ",").compactMap { IPAddressRange(from: $0.trimmingCharacters(in: .whitespaces)) }
		let keepalive = (config["persistentKeepalive"] as? Int) ?? 25
		peer.persistentKeepAlive = keepalive > 0 ? UInt16(keepalive) : nil
		return TunnelConfiguration(name: "miPhone", interface: interface, peers: [peer])
	}

	private func readPrivateKey() -> String? {
		let query: [String: Any] = [
			kSecClass as String: kSecClassGenericPassword,
			kSecAttrService as String: "vn.tekomi.miphone.vpn",
			kSecAttrAccount as String: "wireguard-private-key",
			kSecAttrAccessGroup as String: "4PZ462R73Y.vn.tekomi.miphone.vpn.shared",
			kSecReturnData as String: true
		]
		var item: CFTypeRef?
		guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return nil }
		return String(data: data, encoding: .utf8)
	}
}
