# miPhone build variants (iOS)

| Variant | Bundle id (App Store app) | SIP | Media | VPN |
|---|---|---|---|---|
| `std` | `vn.tekomi.miphone` (current app) | UDP/TCP 5060, default TCP (unchanged) | as before | none |
| `tls` | `vn.tekomi.miphone` (same app, other build) | TLS 5061, certificate + CN verified | SRTP (SDES) mandatory | none |
| `vpn` | `vn.tekomi.miphone.vpn` (separate app) + extension `vn.tekomi.miphone.vpn.tunnel` | like tls; inside the tunnel `sip:10.99.0.1;transport=tcp` | SRTP mandatory | WireGuard Packet Tunnel |

`std` and `tls` are builds of the same App Store app: upload whichever should be reviewed. `vpn` is a
separate app so that the Network Extension entitlement and VPN review never touch the main app.

## How the variant is selected

`xcodebuild ... -xcconfig Variants/<variant>.xcconfig`. The file sets the Swift conditions
(`MIPHONE_TLS`, `MIPHONE_VPN`) and, for vpn, bundle id, display name, entitlements and profile.
Building without `-xcconfig` (as `testflight.yml` on `main` does) gives `std`.

- `Linphone/Core/MiPhoneVariant.swift`: hooks called by `CoreContext` before `Core.start()` and when the
  Core is On. For std they do nothing. For tls/vpn: SRTP mandatory, certificate checks, Tekomi accounts
  migrated to TLS, login screen defaults to TLS.
- `Linphone/Core/MiPhoneVPN.swift`: whole file under `#if MIPHONE_VPN` (tunnel manager, enrollment,
  VPN screen). Not compiled in std/tls; `NetworkExtension` is not linked there.
- `MiPhoneTunnel/`: the Packet Tunnel extension (XcodeGen `project.yml`, WireGuardKit via SwiftPM,
  wireguard-go bridge built with `make`). Only the vpn CI job builds it and embeds the `.appex`
  into the archive before export (export re-signs with both profiles).

## VPN behaviour

- Enrollment: QR `{"url","code","ext","tenant"}` or code typed in; key pair (Curve25519) generated on
  the device, private key stored in the keychain group `4PZ462R73Y.vn.tekomi.miphone.vpn.shared`
  (shared with the extension), `POST https://td1.tekomi.vn/pbx-admin/api/vpn/enroll {code, public_key}`
  with `X-Device-Name`. Manual `.conf` import as fallback. DNS from the response is ignored.
- Split tunnel: only `AllowedIPs` (10.99.0.1/32) is routed. On-demand rule "connect on any interface"
  keeps the tunnel up whenever there is a network, so a VoIP push wake-up finds it up.
- Before `Core.start()` (also on push wake-up) the app starts the tunnel if needed and waits up to 4 s.
- Tunnel connected: Tekomi accounts (td1.tekomi.vn or the enrolled domain) use
  `sip:10.99.0.1;transport=tcp` as server and route (REGISTER goes to the server address only).
  Tunnel down: saved public server/routes restored.

## CI

`.github/workflows/variants.yml` runs on pushes to `variants` (never `main`): std compile check,
tls archive + export + "no VPN content" check, vpn archive + extension + export. Upload to TestFlight
only with a commit message containing `[upload tls]`, `[upload vpn]` or `[upload both]` (or manual
dispatch once the workflow exists on the default branch). Build number `<last main build>.<run>`.
Profiles are fetched with the App Store Connect API (`scripts/asc.js`).

Apple resources (created 2026-12-03 via the API): bundle ids `vn.tekomi.miphone.vpn` (X5UJ59T6AT, Push +
Network Extensions) and `vn.tekomi.miphone.vpn.tunnel` (WCS4G87WZ3, Network Extensions); profiles
"miPhone VPN AppStore" and "miPhone VPN Tunnel AppStore" (certificate 962T4DN8C5).
