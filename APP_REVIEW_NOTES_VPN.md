# App Review notes: miPhone VPN (vn.tekomi.miphone.vpn)

Paste into App Store Connect → App Review Information → Notes (adapt the demo details):

```
miPhone VPN is the business softphone of Tekomi PBX customers (same app as "miPhone",
with an optional private connection to the company's phone system).

Why a VPN (Network Extension, packet tunnel): some customers' networks block or degrade
SIP/RTP. The app can connect to the company's PBX through a WireGuard tunnel run by the
same company (Tekomi, td1.tekomi.vn). It is a split tunnel: only the PBX address
10.99.0.1/32 is routed through it. No other traffic, no DNS, no browsing goes through the
VPN; we do not collect, inspect, sell or share any traffic. The VPN profile is created only
after the user activates it with a one-time code issued by their company administrator,
and can be switched off or removed in the app at any time (menu → VPN).

Demo account: <extension> / <password>, domain td1.tekomi.vn.
VPN activation code for review: <code> (valid until <date>), or use the QR below.
How to test: sign in, open menu → VPN, enter the code, tap "Kích hoạt", switch on, then
call <echo/test number>.

The developer account belongs to the organization TEKOMI TECHNOLOGY AND SERVICES COMPANY
LIMITED, which operates the VPN server. Source code (GPLv3):
https://github.com/Tekomi-Technology/miphone-ios
```

App Privacy: no new data types (the WireGuard public key is sent to the PBX for the tunnel;
tunnel traffic is the user's own call signalling to their company PBX).
Export compliance: the app uses standard encryption (TLS, SRTP, WireGuard/ChaCha20-Poly1305).
`ITSAppUsesNonExemptEncryption` is currently NO (inherited); review this before submitting the
VPN app, since a VPN may need the encryption questionnaire / annual self-classification report.
