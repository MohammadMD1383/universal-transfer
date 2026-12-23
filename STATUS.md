# What works where, and what is still untested

## Tested by running it

- Two copies of the Linux app: finding each other, comparing the 4-digit code, sending and receiving text.
- Android app on an emulator (Android 14): starts, receives a 5 MB file and text from Linux with the file identical, saves to Downloads, takes text from the share menu, and creates its temporary Wi-Fi network when there is none.
- Browser page in Chrome at phone size: opened from the on-screen code, text and password decrypted in the page, a 3 MB file sent back.
- Sound between two Linux copies through a virtual speaker and microphone.
- Moving codes: drawn, tilted, blurred, given noise, then read by the app's scanner. Also face to face, both directions.
- Command line tool: 1 GB between two processes on one computer at 58 MB/s, files identical.
- Engine tests: published encryption test vectors, resume after a break, damaged partial files, unsafe file names, a stranger relaying in the middle.

## Tested only against stand-ins

Bluetooth packets (with losses), NFC exchange, iPhone cable, sound with echo and noise, choosing hotspot or shared network.

## Needs real devices

- Android: a second device joining the temporary network, NFC in both roles, Bluetooth, USB cable, camera, microphone, transfers with the screen off.
- iPhone and Mac: everything. The Swift code has only had a syntax check. It has never been compiled, because that needs a Mac.
- Windows: everything. The app has never been compiled there, because that needs Windows.
- Linux: hotspot, Bluetooth, cable and camera.
- Light and sound speeds with a real camera, screen, speaker and room.

`.github/workflows/build.yml` compiles all five as soon as the project is on GitHub. It has not run yet.

## What each pair can use

| | Android | iPhone | Computer |
| --- | --- | --- | --- |
| **Android** | Wi-Fi, hotspot, Bluetooth, NFC, cable, light, sound | Wi-Fi, hotspot made by Android, Bluetooth, NFC with the iPhone reading, light, sound | Wi-Fi, hotspot, Bluetooth, cable, light, sound |
| **iPhone** | | Wi-Fi, direct Apple link, Bluetooth, light, sound | Wi-Fi, hotspot made by the computer, Bluetooth, cable, light, sound. Mac: direct Apple link too |
| **Computer** | | | Wi-Fi, network cable, hotspot, Bluetooth except between two Linux computers, light, sound |

## Limits set by the systems

- **An iPhone app cannot create a hotspot.** The other device makes it. Two iPhones use Apple's direct link instead. iOS and Android ask the person before joining.
- **No NFC between two iPhones.** iPhone apps can read, but answering as a card needs a special Apple agreement, in Europe only. Android to iPhone works with the iPhone reading.
- **No Android-iPhone or iPhone-iPhone USB cable.** An iPhone does not accept Android's cable protocol, and direct iPhone-to-iPhone data could not be confirmed. Two iPhones with network adapters count as a network cable.
- **Android to iPhone has no direct Wi-Fi link** without a shared or temporary network.
- **Linux can start a Bluetooth connection but cannot be found by one.** The Mac hotspot has to be switched on by hand, since macOS offers apps no way to do it.
- **Browser page:** files travel unencrypted on the local network, because browsers refuse unknown certificates on local addresses. Text and passwords are encrypted. For private files use the app on both devices.
- **An iPhone stops transfers soon after the app leaves the screen.** They continue when it is opened again.
- **Android apps made of several parts** (most from the Play Store) are not offered for sending, because one part alone cannot be installed.
- **Windows cable to Android** needs the WinUSB driver assigned to the phone once, for example with Zadig.

## Speeds to expect

| Way | Roughly | Basis |
| --- | --- | --- |
| Wi-Fi, network cable | the speed of the network, up to about 58 MB/s here | measured on one computer |
| Moving codes | 7 KB/s for one code at 12 per second, 28 KB/s for four | calculated, all codes read in simulation |
| Sound | 35 bytes a second, 13 in noisy or near-silent mode | calculated from the format |
| NFC only | about 12 KB/s at best, less with an iPhone | estimate |

Sound suits short text and passwords. Even one photo would take hours.

## Before publishing in a store

Your own Android signing key, an Apple developer account, and a decision on the
app's name and identifier (`app.universaltransfer.universal_transfer` for now).
