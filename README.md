# miPhone for iOS

miPhone is the softphone of the Tekomi PBX. It is a fork of
[Linphone iOS](https://gitlab.linphone.org/BC/public/linphone-iphone) 6.2.5 by
Belledonne Communications, rebranded and preconfigured for `td1.tekomi.vn`.

The original Linphone README is kept in [README.linphone.md](README.linphone.md).
The Android app lives in [miphone-android](https://github.com/Tekomi-Technology/miphone-android).

## License

miPhone is distributed under the **GNU General Public License v3.0**, the same license as
Linphone iOS (see [LICENSE.txt](LICENSE.txt)). It links the Linphone SDK, which is
licensed under the GNU AGPLv3.

- Original work: Copyright © Belledonne Communications.
- Modifications: Copyright © Công ty TNHH Công nghệ và Dịch vụ Tekomi.

"Linphone" is a trademark of Belledonne Communications. miPhone is not affiliated with or
endorsed by Belledonne Communications.

## Changes from upstream

The full list is in the git history on top of tag `6.2.5`. In short:

- Bundle id `vn.tekomi.miphone`, name, icon and colors.
- Default configuration (`Linphone/Ressources`): domain `td1.tekomi.vn`, TCP transport,
  STUN on the PBX, push notifications allowed, chat and meetings disabled, linphone.org
  servers removed.
- The assistant opens the SIP account login screen directly; linphone.org account creation
  is hidden.
- The share, intents and notification-service extensions are not embedded, so the app uses
  a regular Linphone core in its own container instead of an App Group shared core.
  Firebase Crashlytics is disabled.
- Help and terms links point to Tekomi.

## Building

Open `LinphoneApp.xcodeproj` in Xcode 16.3 or later and build the `Linphone` scheme.

Release builds go to TestFlight via [.github/workflows/testflight.yml](.github/workflows/testflight.yml).
The Release configuration signs manually with the App Store profile "miPhone Linphone AppStore".
The workflow reads the distribution certificate, the profile and the App Store Connect API key
from repository secrets (`IOS_DIST_P12_BASE64`, `IOS_DIST_P12_PASSWORD`, `IOS_PROFILE_BASE64`,
`ASC_KEY_ID`, `ASC_ISSUER_ID`, `ASC_KEY_P8_BASE64`).

## Push notifications

The app registers with RFC 8599 parameters in its Contact header
(`pn-provider=apns`, `pn-prid=<voip token>:voip&<remote token>:remote`,
`pn-param=<team>.<bundle>.voip&remote`). The PBX push gateway sends an APNs VoIP push
to wake the app before ringing it.

## Build variants

`std` (current behaviour), `tls` (SIP over TLS + mandatory SRTP) and `vpn` (tls + WireGuard Packet
Tunnel, separate app). See [VARIANTS.md](VARIANTS.md) and [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
