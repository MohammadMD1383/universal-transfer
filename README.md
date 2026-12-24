# Universal Transfer

[![Build](https://github.com/MohammadMD1383/universal-transfer/actions/workflows/build.yml/badge.svg)](https://github.com/MohammadMD1383/universal-transfer/actions/workflows/build.yml)

Sends text, links, passwords, logins, photos, voice, files, folders, contacts, places,
calendar events, Wi-Fi networks and Android apps between Android, iPhone, Linux,
Windows and Mac, over whatever connects the two devices. A receiver without the app
uses a web page.

## Where things are

| Path | What |
| --- | --- |
| `core/` | Transfer engine in plain Dart, no Flutter. Also a command line tool, `core/bin/utransfer.dart`. |
| `app/lib/` | The app. `model.dart` holds the logic, `ui/` the screens, `bluetooth.dart` and `bluez_host.dart` Bluetooth, `platform.dart` the bridge to phone code. |
| `app/android/app/src/main/kotlin/` | Android: hotspot, NFC, USB, share menu, contacts, Downloads, installing apps, background transfers. |
| `app/ios/Runner/`, `app/macos/Runner/`, `app/apple/` | iPhone and Mac: joining Wi-Fi, NFC reading, direct Apple-to-Apple link. |
| `.github/workflows/build.yml` | Tests and builds all five systems on GitHub, and publishes releases. |

Every way to connect is a `ByteChannel` (`core/lib/src/channel.dart`). Encryption
(`session.dart`, Noise XX), the 4-digit code, resume and checksums sit above it, so
they are the same on Wi-Fi, Bluetooth, NFC and cable. On a network, large files are
cut into pieces that travel over several encrypted connections at once, each on its
own processor core (`lanes.dart`). Light and sound are mostly one-way, so they use a
repeating code that fills gaps (`fountain.dart`) instead.

Bluetooth and NFC also serve only to pair: both devices then move to Wi-Fi when they can
(`exchange.dart`). The screens that show and scan the QR code offer them too (`app/lib/ui/pair.dart`).

An iPhone on the cable is reached through the system's own service on computers
(`usbmux.dart`) and by speaking its protocol directly from an Android phone
(`usbmux_host.dart`). Android phones use Android's accessory protocol.

The look lives in four files under `app/lib/ui/`. `look.dart` has the colours: blue is what
leaves this device, amber is what comes to it. `motion.dart` has the shared movements,
`scenes.dart` the moving pictures, and `lane.dart` the way between two devices with the real
progress on it. Every one of them stands still when the system or Settings asks for fewer
animations (`calm(context)`), and `Pace` slows them down while a transfer needs the processor.

"Share this app" (`app/lib/ui/share_app_page.dart`, on Send and in Settings) passes on the phone's own APK or
the download link of the newest release. It relies on the file names in `build.yml`.

## Set up

1. Flutter 3.50.4 (Dart 3.14).
2. For Linux: `apt install ninja-build clang cmake libgtk-3-dev libgstreamer1.0-dev libgstreamer-plugins-base1.0-dev libavahi-client-dev`.
   To run: `gstreamer1.0-plugins-base` and `gstreamer1.0-plugins-good` for sound, `libusb-1.0-0` for the cable, `network-manager` for hotspots, `bluez` for Bluetooth, `pulseaudio-utils` for sound,
   `xdg-desktop-portal` with a desktop backend for choosing files.
   `install.sh` in the built folder adds the app to the menu and to "Open with".
3. For Android: JDK 21 or later, Android SDK 36, build-tools 36.0.0, NDK 28.2.13676358, CMake 3.22.1.
4. For Windows: Visual Studio with C++ and `libusb-1.0.dll` beside the program for the cable.
5. For iPhone and Mac: a Mac with Xcode.

## Build

```
cd app
flutter build linux --release
flutter build apk --release --split-per-abi
flutter build windows --release          # on Windows
flutter build macos --release            # on a Mac
flutter build ios --release              # on a Mac, signed with a paid Apple developer account
```

The iPhone app needs the "Hotspot Configuration" and "NFC Tag Reading" capabilities
switched on for its identifier in the Apple developer account.

This makes one APK per processor: `arm64-v8a` for nearly every phone since 2017,
`armeabi-v7a` for older ones, `x86_64` for emulators.

APKs built on GitHub are signed with the release key, kept in the repository's secrets. On your own
computer they get a debug key, unless `ANDROID_KEYSTORE` (path), `ANDROID_KEYSTORE_PASSWORD` and
`ANDROID_KEY_ALIAS` are set.

## Release

Every pull request and every push to master is tested and built for all systems; the builds are attached to the run under
[Actions](https://github.com/MohammadMD1383/universal-transfer/actions). To publish a version, raise
both numbers of `version:` in `app/pubspec.yaml` (`1.1.0+2`), commit, then:

```
git tag v1.1.0
git push origin master v1.1.0
```

When all tests and builds pass, they appear under
[Releases](https://github.com/MohammadMD1383/universal-transfer/releases). The Mac app is not signed
by Apple, so a Mac asks before opening it. There is no iPhone download, that needs an Apple developer account.

## Test

`app/test/motion_test.dart` checks that animations end, never cover each other and can be switched off.

```
tools/test_all.sh                        # everything, about 5 minutes
cd core && dart test                     # only the engine
cd app  && flutter test                  # only the app
tools/network_test.sh                    # cut cable, crash, lost packets, full disk (Linux, root)
node tools/browser_test.mjs [folder]     # the browser page in Chrome, with screenshots (Playwright)
```

`trouble_test.dart` in `core/test` and `app/test` holds what goes wrong in real life:
devices that vanish, questions that overlap, names that clash, hostile senders.

`app/test/light_test.dart` draws real codes, distorts them like a hand-held camera
and reads them with the app's own scanner. `app/test/model_test.dart` runs two whole
copies of the app against each other on the network. `core/test/sound_test.dart` adds
echo, noise and clock drift. Bluetooth, NFC and the cables are tested against
stand-ins, not hardware.

The command line tool is handy for trying two devices:

```
dart run core/bin/utransfer.dart receive [folder] [--yes]
dart run core/bin/utransfer.dart list
dart run core/bin/utransfer.dart send <device name or address> <file, folder or text>...
```

What works where, and what is still untested: see `STATUS.md`.
