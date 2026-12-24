# SignalQuest iOS

Native SwiftUI app (iOS 16+, Swift 6) for a social-first SignalQuest companion: end-to-end-encrypted (E2EE) messaging, LiveKit real-time calls, a WidgetKit extension with Live Activities, and MapKit-based coverage/antenna maps. It does not attempt to reproduce Android radio scanning because iOS public APIs do not expose fine cellular metrics such as RSRP, RSRQ, SINR, PCI, Cell ID, eNB/gNB, bands, ARFCN/EARFCN, timing advance, handovers, or neighbor cells.

## Scope

- Social feed, community map, speedtest, photos, messages, leaderboards, and profile.
- iOS speedtests contribute throughput, latency, consented location, network path type, coarse cellular technology, and device model.
- Radio summaries displayed on iOS are server/community data only.
- iOS submissions can report `WIFI`, `2G`, `3G`, `4G`, `5G NSA`, or `5G SA`; modem-level radio metrics stay unavailable.

## Generate The Project

This repo uses XcodeGen to keep project generation deterministic.

```bash
cd /Users/alexandregermain/Site/iOS
brew install xcodegen
xcodegen generate
open SignalQuest.xcodeproj
```

If XcodeGen is already installed:

```bash
cd /Users/alexandregermain/Site/iOS
xcodegen generate
```

`project.yml` is the source of truth. `SignalQuest.xcodeproj` is generated from it and also tracked in git: regenerate it with `xcodegen generate` after changing `project.yml`, never edit `project.pbxproj` by hand.

## Build And Test

Check the installed simulator runtimes first (`xcrun simctl list runtimes`), then prefer the repo runner (`ci_scripts/run_ios_quality_gates.sh`, see `docs/ios-quality-gates.md`). For a direct run, name a simulator that exists on the machine:

```bash
cd /Users/alexandregermain/Site/iOS
xcodegen generate
xcodebuild test -scheme SignalQuest -destination 'platform=iOS Simulator,name=iPhone 17 Pro'
```

Create a simulator when the device type exists but none is created (replace the runtime identifier with an installed one):

```bash
xcrun simctl create "iPhone 17 Pro" com.apple.CoreSimulator.SimDeviceType.iPhone-17-Pro com.apple.CoreSimulator.SimRuntime.iOS-26-4
```

Physical device note: a real build/run requires the device to be online, trusted in Xcode, and signed with a valid Apple team/provisioning profile. Do not treat physical-device visibility as a completed test.

Quick syntax check without building the project:

```bash
APP_SDK=$(xcrun --sdk iphonesimulator --show-sdk-path)
APP_TARGET=arm64-apple-ios18.0-simulator
xcrun swiftc -target "$APP_TARGET" -sdk "$APP_SDK" -swift-version 6 -typecheck $(find SignalQuestApp -name '*.swift' | sort)
```

## Configuration

Default config values (`Config/Debug.xcconfig` and `Config/Release.xcconfig`):

- `SQ_APP_BASE_URL=https://signalquest.fr`
- `SQ_API_BASE_URL=https://api.signalquest.fr`

`Config/Staging.xcconfig` ships safe-by-default placeholder hosts (`app.staging.invalid` / `api.staging.invalid`), not production. A Beta build must override them with the real isolated staging services. The `ci_scripts/validate_build_environment.sh` build phase fails the build when a staging configuration still uses the placeholder hosts or points to a production host.

## iOS Radio Limits

iOS public APIs do not expose modem-level radio metrics. This app uses:

- `Network.framework` for Wi-Fi/cellular/other path type, expensive, constrained.
- `CoreTelephony` for coarse cellular radio access technology: 2G, 3G, 4G, 5G NSA, or 5G SA.
- `CoreLocation` only after consent.
- `PhotosUI` for user-selected image contribution.
- Keychain for auth/session and E2EE local material.

Never hardcode secrets, private API keys, certificates, provisioning profiles, or private Apple entitlements in this repo.

## Distribution privée

- Installing via profile requires a signed binary with a suitable provisioning profile.
- For a small pilot, use Ad Hoc distribution with registered UDIDs.
- For testing without a public App Store release, TestFlight is appropriate.
- Apple Developer Enterprise Program is only for eligible organizations and internal use, not broad community distribution.
- MDM or Apple Configurator can be used depending on the deployment context.

Archive/export example after project generation and signing setup:

```bash
xcodebuild archive \
  -scheme SignalQuest \
  -configuration Release \
  -archivePath build/SignalQuest.xcarchive

xcodebuild -exportArchive \
  -archivePath build/SignalQuest.xcarchive \
  -exportPath build/ad-hoc \
  -exportOptionsPlist ExportOptions-AdHoc.plist.example
```

## Backend Notes

- Auth uses `auth_token` from `Set-Cookie` and sends it back as `Cookie: auth_token=...`.
- `/api/social/radio-snapshot` is called by `LivePresenceService.publishRadio` only while live radio sharing is active (technology/operator only — iOS does not expose raw RSRP); it is not called otherwise.
- Photo upload uses authenticated multipart `POST /api/photos`; external v1 photo write routes require API key scopes and are not used by the app.
- E2EE messages never fall back to cleartext in encrypted conversations.
