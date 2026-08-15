# Deployment

Building the Torrent Manager client for iOS and macOS.

## Generate the Xcode project

The project is defined by `project.yml` and generated with xcodegen:

```bash
cd apple
xcodegen generate
```

Regenerate after adding, removing, or renaming source files.

## Build and run (macOS)

```bash
cd apple
xcodebuild -scheme TorrentManager -destination 'platform=macOS' build
open ~/Library/Developer/Xcode/DerivedData/TorrentManager-*/Build/Products/Debug/TorrentManager.app
```

Or open `TorrentManager.xcodeproj` in Xcode, pick the My Mac destination, and press Cmd+R.

## Build and run (iOS simulator)

```bash
cd apple
xcodebuild -scheme TorrentManager_iOS -destination 'platform=iOS Simulator,name=iPhone 17 Pro' build
xcrun simctl install booted ~/Library/Developer/Xcode/DerivedData/TorrentManager-*/Build/Products/Debug-iphonesimulator/TorrentManager.app
xcrun simctl launch booted com.philiporange.TorrentManager
```

## Build and run (iOS device)

The signing team is `JD42U22H4R` (Philip Orange). With the iPhone connected:

```bash
xcodebuild -scheme TorrentManager_iOS -destination 'id=DEVICE_UDID' -configuration Debug \
  DEVELOPMENT_TEAM=JD42U22H4R -allowProvisioningUpdates build
xcrun devicectl device install app --device DEVICE_UDID \
  ~/Library/Developer/Xcode/DerivedData/TorrentManager-*/Build/Products/Debug-iphoneos/TorrentManager.app
xcrun devicectl device process launch --device DEVICE_UDID com.philiporange.TorrentManager
```

If code signing fails with `errSecInternalComponent`, unlock the login keychain first:

```bash
security unlock-keychain ~/Library/Keychains/login.keychain-db
```

## Signing in

The app talks to a running Torrent Manager API server. Enter the server URL
(for example `http://10.0.0.5:8144`) plus username and password. Login mints an
API key that is stored in the Keychain; signing out revokes it.
