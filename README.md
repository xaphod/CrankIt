# Crank It - iOS

Crank It for iOS controls the volume of Denon (and some Marantz) receivers, using the Network.framework on port 23.

This software is provided under the GNU GPL 3.0 license -- see LICENSE.

## SVS subwoofers

If you have an SVS subwoofer that the SVS app can control, Crank It finds it over Bluetooth and shows a "Connect to SVS..." button at the bottom of the screen. Once you have chosen a sub, a slider for its volume takes the button's place, and Crank It connects to that sub by itself from then on. To use another one, disconnect in the settings menu. The protocol isn't documented by SVS; it was worked out by [pySVS](https://github.com/logon84/pySVS). A sub accepts one connection at a time, so close Crank It to use the SVS app on another device, and the other way around. Bluetooth doesn't work in the iOS Simulator.

## Installation

Just want the app on your phone? It's live on the App Store - [get it here](https://apps.apple.com/il/app/crank-it-for-denon-marantz/id1511655050)

Otherwise, to compile it locally so you can make your own changes: fork the repo, clone it, and open `DenonVolume.xcodeproj`. The dependencies (Firebase, XMLCoder, SwiftSSDP) are Swift packages, which Xcode fetches on first open; their versions are pinned in `Package.resolved`.

## Firebase Crashlytics
This project uses Google Firebase to provide crash reporting (Crashlytics). The project expects the file `GoogleService-Info.plist` in the `DenonVolume/` folder, which is a Firebase-generated file that identifies the project. 

You can either remove Firebase by editing `AppDelegate.swift` and removing the lines `import FirebaseCore` and `FirebaseApp.configure()` (and the firebase-ios-sdk package and the Crashlytics build phase from the project), or, create your own Firebase project and provide `GoogleService-Info.plist`.

## Running
Open `DenonVolume.xcodeproj` in Xcode 27 and compile & run.

## Tests
The `DenonVolumeTests` target covers the connection to the receiver: command and response matching, reconnecting, and spotting a dead connection. Most tests use an in-memory pretend receiver; a few talk to one on the loopback interface over real TCP. Run them with Cmd-U in Xcode, or:

```
xcodebuild -project DenonVolume.xcodeproj -scheme "Crank It" -destination 'platform=iOS Simulator,name=iPhone 17' test
```

## Requirements
iOS 15 and above (Xcode 27 builds nothing older).


