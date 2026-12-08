# iOS app and IPA release

`SonixLink.xcodeproj` is the native SwiftUI iOS app. It targets iOS 16 and later, supports iPhone and iPad, and has English and Japanese UI strings. It uses the same Sonix Player HTTP API and downloaded SQLite library/thumbnail stores as the Android app.

## Open and build locally

1. Open `ios/SonixLink.xcodeproj` in Xcode 14 or newer.
2. Choose the `SonixLink` scheme and an iOS 16+ simulator or device.
3. Set a development team in **Signing & Capabilities** for a physical device, then run.

The app requests Local Network access because discovery and control happen over the player's Wi-Fi LAN. If permission was denied, enable **Settings → Privacy & Security → Local Network → SonixLink**. A host/IP and port field is also available when Bonjour discovery is unavailable.

## TestFlight IPA workflow

`.github/workflows/ios-testflight.yml` creates a signed App Store IPA, stores it as a 30-day Actions artifact, and uploads the build to App Store Connect (where it appears in TestFlight after Apple's processing). Pushing a tag named `ios-vX.Y.Z` also publishes `SonixLink-X.Y.Z.ipa` as a GitHub Release asset. A manual run from **Actions → iOS IPA and TestFlight upload → Run workflow** builds/uploads to App Store Connect but does not create a GitHub Release.

Configure these **GitHub Actions repository secrets** before running it:

| Secret | Value |
| --- | --- |
| `IOS_TEAM_ID` | Apple Developer Team ID |
| `IOS_BUNDLE_ID` | Optional override; defaults to `com.mattiadoronzo.sonixlink`. It must match the App Store Connect app and provisioning profile. |
| `IOS_DISTRIBUTION_CERTIFICATE_BASE64` | Base64-encoded Apple Distribution `.p12` certificate (including its private key) |
| `IOS_CERTIFICATE_PASSWORD` | Password used to export that `.p12` |
| `IOS_PROVISIONING_PROFILE_BASE64` | Base64-encoded App Store distribution provisioning profile for the bundle ID |
| `APP_STORE_CONNECT_API_KEY_ID` | App Store Connect API key ID |
| `APP_STORE_CONNECT_ISSUER_ID` | App Store Connect API issuer ID |
| `APP_STORE_CONNECT_API_KEY_BASE64` | Base64-encoded API key `.p8` file |

On macOS, encode the signing files with `base64 -i distribution.p12 | pbcopy`, `base64 -i AppStore.mobileprovision | pbcopy`, and `base64 -i AuthKey_XXXXXXXXXX.p8 | pbcopy`; paste each value directly into the matching GitHub secret. Do not commit certificates, provisioning profiles, API keys, or passwords.

Create the matching app record and App Store Connect API key in your Apple account first. The workflow uploads the IPA; it does not submit App Store metadata or automatically release to the public App Store. After processing, enable the build for internal/external TestFlight testing, or complete the App Store listing, compliance/privacy information, and App Review submission in App Store Connect.

The distribution IPA is App Store signed. It is intended for App Store Connect/TestFlight and is not a general-purpose sideloading IPA.
