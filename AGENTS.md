This is a note taking iOS app that stores the notes as plain text  in Org Mode format

The goal is to keep it minimal and focused:
- Support basic Org Mode
  - Focus on outlining and Tasks
- Show agenda
- Sync via iCloud
- UI should be as stock as possible, following Apple's conventions

The plan is to make the app configurable. It will be configurable through a custom `#+BEGIN_SRC` JS block in the `init.org` file. So some of the features should be gated behind config flags

## iOS Simulator
- Don't open the simulator until explicitly asked

## Tests
- Run unit tests with `make test` (`swift test`). `Package.swift` compiles the UIKit-free Org logic for macOS, so tests take seconds and never boot a simulator or launch the app.
- Only test code that builds without UIKit. Never run tests on an iOS Simulator destination.
- A new logic file must be added to the `sources` list in `Package.swift` to be testable.

## Physical iPhone
- To reproduce Xcode's Run flow from Terminal, build the `Caprica` scheme for the connected device with `xcodebuild`, then install and launch the signed `.app` with `xcrun devicectl`. Keep the phone unlocked; this does not attach a debugger.

```sh
xcodebuild -project Caprica.xcodeproj -scheme Caprica -configuration Debug -destination 'platform=iOS,id=00008150-001E25C01A08401C' -derivedDataPath /tmp/CapricaDeviceBuild -allowProvisioningUpdates build
xcrun devicectl device install app --device BA4DD0AA-B2C6-5045-9E02-C04DB0F70963 /tmp/CapricaDeviceBuild/Build/Products/Debug-iphoneos/Caprica.app
xcrun devicectl device process launch --device BA4DD0AA-B2C6-5045-9E02-C04DB0F70963 --terminate-existing com.ciebiada.Caprica
```
