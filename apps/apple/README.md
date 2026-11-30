# Belay for iPhone and Apple Watch

The native iPhone app: SwiftUI, iOS 26.1 and later, Swift 6 with the main actor as the default
isolation. It talks to any Belay instance of this release or a later one, keeps what it needs on
the phone to work offline, and syncs when it can. Its rules and its store live in `BelayCore`, a
Swift package tested against cases the shared TypeScript rules compute. The **BelayActivity**
extension draws the session on the lock screen. The **Apple Watch app** (watchOS 26.0 and later,
`BelayWatch`) is embedded in the iPhone app and signed in by it: the iPhone hands it its session
when the watch asks, and the watch never signs in on its own.

## Build for the simulator

It needs Xcode 27.2 or later, for the iOS 27 SDK. Nothing else to set up, the build needs no
signing. It builds the watch app too, so it names no `-sdk`: an iPhone SDK would force its platform
on the watch app.

```sh
xcodebuild -project apps/apple/Belay.xcodeproj -scheme Belay -configuration Debug \
  -destination 'generic/platform=iOS Simulator' \
  -derivedDataPath "$HOME/belay-dd" CODE_SIGNING_ALLOWED=NO build -quiet
```

## Run the tests

The core's tests run on the Mac, with no simulator:

```sh
swift test --package-path apps/apple/BelayCore
```

Part of them read cases computed by the shared rules in `packages/shared`, written as JSON under
`BelayCore/Tests/BelayCoreTests/Vectors`. When a shared rule changes, regenerate them from the root
of the repository; the check fails when they are stale, and CI runs it:

```sh
pnpm vectors
pnpm vectors:check
```

The UI tests run on a simulator, one class at a time. The watch app has its own scheme,
`BelayWatch`, and its tests run on a watch simulator paired with an iPhone simulator (list the pairs
with `xcrun simctl list pairs`). Install the iPhone app on that paired iPhone simulator first
(`xcrun simctl install <paired iPhone simulator> "$HOME/belay-dd/Build/Products/Debug-iphonesimulator/Belay.app"`,
after one build of the `Belay` scheme): without it, the watch simulator removes the watch app during
the run.

```sh
xcodebuild test -project apps/apple/Belay.xcodeproj -scheme Belay \
  -destination 'platform=iOS Simulator,name=<an installed iPhone simulator>' \
  -derivedDataPath "$HOME/belay-dd" -only-testing:BelayUITests/ShellTests CODE_SIGNING_ALLOWED=NO

xcodebuild test -project apps/apple/Belay.xcodeproj -scheme BelayWatch \
  -destination 'platform=watchOS Simulator,name=<an installed Apple Watch simulator>' \
  -derivedDataPath "$HOME/belay-dd" -only-testing:BelayWatchUITests/WatchShellTests \
  CODE_SIGNING_ALLOWED=NO
```

## Install on your phone from the command line

1. Copy `local.example.xcconfig` to `local.xcconfig` and put your own team id in it. The file is
   ignored by git.
2. Plug the phone in, unlock it, and find its identifier with `xcrun devicectl list devices`.
3. Build for the device. Keep the derived data folder outside the repository:

   ```sh
   xcodebuild -project apps/apple/Belay.xcodeproj -scheme Belay -configuration Debug \
     -destination 'generic/platform=iOS' -derivedDataPath "$HOME/belay-dd-device" \
     -allowProvisioningUpdates build -quiet
   ```

4. Install and launch:

   ```sh
   xcrun devicectl device install app --device <identifier> \
     "$HOME/belay-dd-device/Build/Products/Debug-iphoneos/Belay.app"
   xcrun devicectl device process launch --device <identifier> cloud.libresoftware.belay
   ```

The bundle id is `cloud.libresoftware.belay`, the same as the previous app, so the new one installs
in its place and keeps its icon slot.

The watch app (`cloud.libresoftware.belay.watchkitapp`) rides inside the iPhone app. Installing it
on a real watch is not settled yet: with a free developer account the watch app signs, but the
watch refuses it (« the integrity of this app could not be verified ») when the Watch app on the
iPhone installs it. A paid account is expected to fix this; until then the watch app is tested in
the simulator. To try on a watch anyway:

- Turn on Developer Mode on the watch, in **Settings › Privacy & Security**; it restarts the watch.
  The setting appears once Xcode has connected to the watch (**Window › Devices and Simulators**).
- Put the iPhone, the watch and the Mac on the same Wi-Fi network, with no Personal Hotspot on.
- Build the `BelayWatch` scheme once for the watch itself, so your team registers it:
  `xcodebuild -project apps/apple/Belay.xcodeproj -scheme BelayWatch -destination 'id=<watch identifier>'
  -allowProvisioningUpdates -allowProvisioningDeviceRegistration build`, then steps 3 and 4 again, and
  in the Watch app on the iPhone, **Belay › Install**.

Open Belay on the watch and it asks the iPhone for its session; the iPhone must be signed in.

## Re-install every 7 days

With a free developer account, the profile that signs the app expires after 7 days and the app
stops opening. Run steps 3 and 4 again; nothing stored on the phone is lost
by installing over the top. A paid account lasts a year.

## Local mode

On its first screen the app offers to use Belay with no server. In local mode nothing leaves the
phone: the data lives in the app's container and rides only the iPhone's own backup, and no request
goes to any instance. **Settings › Account › Erase this device's data** removes all of it from the
phone after a confirmation, and the app returns to its first screen. What Belay wrote to Apple
Health stays there. Connecting a local phone to a server is not built yet.

A report by mail needs an address, and in local mode no instance names one. Set it at build time
in `local.xcconfig`:

```
BELAY_SUPPORT_ADDRESS = support@example.org
```

The setting reaches the app through `Info.plist`. Left empty, **Report a problem** offers GitHub
only.

## Apple Health

**Settings › Apple Health** in the app writes each session you finish and each weigh-in to Health,
from the moment it is on. **Import weigh-ins from Health** brings the whole weigh-in history the
first time, then each new one, and never replaces a weigh-in already in Belay. **Import steps from
Health** brings the totals of today and the 6 days before; a day further back keeps the total it
had when it left that window.

The app carries the HealthKit entitlement (`Belay/Belay.entitlements`), with no team in it. The
simulator build above is unsigned, so Health refuses it: to see Health at work, install a signed
build. iOS keeps the permissions in the Health app: tap your picture, then **Privacy › Apps ›
Belay**. Turning the setting off, or deleting the account, removes nothing from Health.

## Privacy manifests

The app (`Belay/`), the watch app (`BelayWatch/`) and the Live Activity (`BelayActivity/`) each
carry a `PrivacyInfo.xcprivacy`. Each one declares no tracking, no tracking domain and no collected
data type: the project receives nothing, and data goes only to the instance you pick, run by its
operator. Each one also gives a reason for every required-reason API its target uses: the app's own
settings (`UserDefaults`, reason `CA92.1`) and the timestamps of files inside the app's container
(reason `C617.1`), which the shared core reads to keep the newest exercise loops. The Live Activity
uses neither. GRDB ships its own manifest.

`scripts/check-privacy-manifests.sh .` (from `apps/apple`) checks all three: it searches each
target's sources and the core it links for those APIs, and fails when a manifest tracks, collects
or misses a reason. A new use of `UserDefaults`, file timestamps, disk space, boot time or the active keyboards needs its
reason in the manifest of each target that uses it, and only the reason codes the script allows
for that category pass.

## CI

The `ios` workflow (`.github/workflows/ios.yml`) runs one job on a macOS runner with Xcode 27.2: the
core's tests, then the simulator build above, which builds the iPhone app with its watch app,
unsigned and with no secret, then a check that the watch app asks for no privilege and the check of the privacy manifests. It starts only when a
pull request or a push to `main` changes `apps/apple`, `packages/shared`,
`scripts/swift-vectors.ts` or the workflow itself. A newer push cancels the older run, and the job
stops at 30 minutes. The UI tests stay off CI: the suite takes about 85 minutes, so they run on a
Mac before a merge.

Never make this job a required check. A pull request that changes none of those paths starts no
run, and GitHub then leaves a required check pending forever, which blocks the merge of every such
pull request.
