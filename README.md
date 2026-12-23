# Universal Transfer

Sends text, links, passwords, photos, files, folders, contacts, Wi-Fi networks and
Android apps between Android, iPhone, Linux, Windows and Mac, over whatever connects
the two devices. A receiver without the app uses a web page.

Specification: `../technical_analysis_structured.md` in the project's shared folder.

## Where things are

| Path | What |
| --- | --- |
| `core/` | Transfer engine in plain Dart, no Flutter. Also a command line tool, `core/bin/utransfer.dart`. |
| `app/lib/` | The app. `model.dart` holds the logic, `ui/` the screens, `platform.dart` the bridge to phone code. |
| `app/android/app/src/main/kotlin/` | Android: hotspot, NFC, USB, share menu, Downloads, background transfers. |
| `app/ios/Runner/`, `app/macos/Runner/`, `app/apple/` | iPhone and Mac: joining Wi-Fi, NFC reading, direct Apple-to-Apple link. |
| `.github/workflows/build.yml` | Builds all five systems on GitHub once the project is pushed there. |

Every way to connect is a `ByteChannel` (`core/lib/src/channel.dart`). Encryption,
the 4-digit code, resume and checksums sit above it, so they are the same on Wi-Fi,
Bluetooth, NFC and cable. Light and sound are mostly one-way, so they use a
repeating code that fills gaps (`fountain.dart`) instead.

## Set up

1. Flutter 3.50.4 (Dart 3.14).
2. For Linux: `apt install ninja-build clang cmake libgtk-3-dev libgstreamer1.0-dev libgstreamer-plugins-base1.0-dev libavahi-client-dev`.
   To run: `libusb-1.0-0` for the cable, `network-manager` for hotspots, `pulseaudio-utils` for sound.
3. For Android: JDK 17 or later, Android SDK 36, build-tools 36.0.0, NDK 28.2.13676358, CMake 3.22.1.
4. For Windows: Visual Studio with C++ and `libusb-1.0.dll` beside the program for the cable.
5. For iPhone and Mac: a Mac with Xcode.

## Build

```
cd app
flutter build linux --release
flutter build apk --release
flutter build windows --release          # on Windows
flutter build macos --release            # on a Mac
flutter build ios --release              # on a Mac, signed with a paid Apple developer account
```

The iPhone app needs the "Hotspot Configuration" and "NFC Tag Reading" capabilities
switched on for its identifier in the Apple developer account.

The APK is signed with a debug key. Replace it in `app/android/app/build.gradle.kts` before publishing.

## Test

```
cd core && dart test
cd app  && flutter test
```

`app/test/light_test.dart` draws real codes, distorts them like a hand-held camera
and reads them with the app's own scanner. `core/test/sound_test.dart` adds echo,
noise and clock drift. Bluetooth, NFC and the iPhone cable are tested against
stand-ins, not hardware.

The command line tool is handy for trying two devices:

```
dart run core/bin/utransfer.dart receive
dart run core/bin/utransfer.dart send <file>
```

What works where, and what is still untested: see `STATUS.md`.
