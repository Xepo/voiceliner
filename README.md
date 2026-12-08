# <img src="assets/icon/icon.png" width="100" /> Voiceliner

A voice-memo outliner for iOS, written in SwiftUI. Hold the mic to record a note, drag up to change
its color, swipe to indent, drag to reorder. Notes are transcribed on-device with NVIDIA Parakeet
(Core ML, via [FluidAudio](https://github.com/FluidInference/FluidAudio)).

Originally a Flutter app by [maxkrieger](https://github.com/maxkrieger/voiceliner); rewritten natively.

## Screenshots

<table>
  <tr>
    <td><img src="assets/screenshots/1.png" width="300" /></td>
    <td><img src="assets/screenshots/2.png" width="300" /></td>
    <td><img src="assets/screenshots/3.png" width="300" /></td>
  </tr>
</table>

## Contributing & License

This project is AGPLv3 but with an exception for the App Store. [Learn More](CONTRIBUTING.md)

## Building

Requires Xcode 26 and [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`).

```
cd ios
xcodegen generate
open Voiceliner.xcodeproj
```

The Xcode project is generated from `ios/project.yml` and gitignored; re-run `xcodegen generate`
after adding or removing files. Swift packages (FluidAudio) resolve on first build.

Layout (`ios/Voiceliner/`):

- `Data/` sqlite wrapper + `AppDatabase` (Documents/voiceliner.db, recordings in Documents/recordings)
- `Audio/` AVAudioRecorder/AVAudioPlayer session handling, Parakeet transcription, CoreLocation
- `State/` `AppModel` (outlines, prefs, navigation) and `NotesModel` (one outline's notes)
- `Views/` SwiftUI screens

## Deploying

From a Mac, `./scripts/testflight.sh` archives this checkout and uploads it to TestFlight in one
command. It signs with the Apple ID in Xcode and uploads with an App Store Connect API key; setup
is in the script's header comment.

CI (`.github/workflows/prerelease_ios.yml`, on a GitHub prerelease or manual dispatch) builds and
uploads to TestFlight. iOS signs with Xcode automatic signing via the App Store Connect API key, so
no fastlane match repo is needed; bundle id and team id live in `ios/fastlane/Appfile`.

| Env Var           | Value                                            |
|-------------------|--------------------------------------------------|
| CONNECT_KEY       | app store connect .p8 file contents (Admin role) |
| CONNECT_KEY_ID    | app store connect key id                         |
| CONNECT_ISSUER_ID | app store connect key issuer id                  |

For local deployment, populate `ios/fastlane/.env`:

```
APP_IDENTIFIER=...
CONNECT_KEY_ID=...
CONNECT_ISSUER_ID=...
APPLE_ID=...
FIRST_NAME=...
LAST_NAME=...
PHONE_NUMBER=...
EMAIL_ADDRESS=...
```

and put the key at `ios/fastlane/local.p8`. Then `./deploy_ios.sh` uploads to TestFlight.

## Upgrading fastlane

```
ios/$ bundle update fastlane
```
