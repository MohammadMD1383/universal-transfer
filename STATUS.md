# What works where, and what is still untested

Versions from before 2026-12-23 19:00 UTC do not connect to later ones: both devices
need the same version.

## Every way against every step

"Yes" means that a test does it from end to end between two copies of the app, or between the
app and the engine, with a stand-in for the radio, cable, camera, speaker or microphone
(`app/test/matrix_test.dart`, `app/test/one_way_test.dart`, `core/test/exchange_test.dart`).
What was also tried on hardware is in the next chapters. "-" means that the way has no such step.

| Way | Find | Pair | Check who it is | Send and receive |
| --- | --- | --- | --- | --- |
| Same network | Yes, by itself | Yes, remembered after the first time | Yes: 4 digits, QR code or touch | Yes, either side can start |
| Code on the screen | - | Yes, by scanning, touch, Bluetooth or sound | Yes, by the code itself. By sound: 4 digits, once | Yes, both directions |
| Bluetooth | Yes, by itself | Yes, remembered | Yes: 4 digits, QR code or touch | Yes, either side can start. Moves to Wi-Fi when it can |
| NFC | By touch | Yes | Yes, by the touch itself | Yes, both directions and both roles. By Wi-Fi, or all of it by NFC |
| Cable, Android | Yes, by itself | Yes | Yes, by the cable itself | Yes, both directions |
| Cable, iPhone | Yes, by itself | Yes, remembered | Yes: 4 digits, QR code or touch | Yes, both directions |
| Temporary Wi-Fi | - | Yes, through a code, Bluetooth, NFC or sound | Yes, as with what paired it | Yes, both directions |
| Light, one way | - | - | - (passphrase if wanted) | Yes, one direction |
| Light, face to face | By facing each other | - | - (encrypted, for this transfer only) | Yes, both directions |
| Sound | - | - | - (passphrase, required for passwords) | Yes, one direction |
| Browser page | - | By the code or 6 digits | Yes, by the code or 6 digits | Yes, both directions |

Light and sound have nothing to find or pair with: whoever sees or hears it can receive it.

## Tested by running it

- Laptop and phone, final builds: a picture and a link from Android's share menu to Linux, identical. Shortly before: a film and a folder from Linux to the phone, finished with the phone's screen off.
- Two Linux copies used by mouse and keyboard: a login, a link, a 157 MB film and a folder, chosen in the real file dialog.
- `tools/network_test.sh`: 600 MB, a cable pulled for 24 s, the receiver killed and restarted, 3% packet loss each way, a full disk, 5,000 small files.
- `tools/browser_test.mjs`: 15 checks of the browser page in Chrome, also two phones uploading the same name at once.

- Two whole copies of the app on one network (`app/test/model_test.dart`): finding each other, confirming once, moving a file and text, declining and trying again, refusing an unconfirmed device, fetching what the other holds ready, pairing codes in both directions, history without text.
- Two running copies of the Linux app: every screen opened, a login, a text, a 300 MB file and a folder sent, files identical.
- The Android app on an Android 14 emulator: an installed app, a shared picture and a text sent to Linux; a folder, a file and a text received into Downloads, all identical. The temporary Wi-Fi network was created and its codes shown. After the new look, a text went from the phone to Linux again.
- Direct network cable without a router: two separated networks joined by a virtual cable, 60 MB identical.
- Own Bonjour on Linux against the system's Avahi: each sees the other.
- Browser page in Chrome: every kind of data shown, opened with the scanned code and with only the address and the 6-digit number, password shown, files stored only after a yes, a refusal shown.
- Codes on screen (`app/test/light_test.dart`): drawn, tilted, blurred, given noise, read by the app's own scanner, at every density. Face to face, both directions, and with one side only receiving (`app/test/face_to_face_test.dart`, camera left out).
- Speed: 600 MB between two processes on one computer at about 270 MB/s, encrypted and checked. Plain HTTP without encryption did 290 to 370 MB/s on the same computer.
- Engine tests: published encryption vectors, resume after a break, damaged partial files, unsafe file names, a stranger relaying in the middle.

## Tested only against stand-ins

- iPhone on an Android phone's cable: a simulated iPhone that follows the same USB protocol, 3 MB each way.
- Sound through the app's real player and recorder, joined by a virtual audio device.
- iPhone on a computer's cable, NFC exchange, Bluetooth packets with losses, sound with echo and noise, choosing hotspot or shared network.
- Bluetooth between two Android phones: a stand-in for the plugin (`app/test/bluetooth_test.dart`): finding, connecting after a failed attempt, a file, Bluetooth switched off and on, and what is said when something is wrong.
- Being found over Bluetooth on Linux: a stand-in for the system's Bluetooth service.
- Touching two phones and moving them apart at once: Wi-Fi takes over all the same, on the same network and with a temporary one from either side.
- The page that explains and asks for permissions on the first start (`app/test/permissions_test.dart`): a stand-in for the system's questions.
- The code played as a sound: what is played names the temporary network, and the page that hears it asks the phone to join. Between two whole copies of the app it connects in both directions (`app/test/model_test.dart`). A sound carries no secret, because everyone in the room hears it.
- Pairing by touch beside the code, then sending over the network (`app/test/pair_test.dart`): a stand-in for the phone's NFC.

## Needs real devices

- Android: a second device joining the temporary network, pairing by sound, NFC in both roles, Bluetooth, cable in both roles and with an iPhone, camera, microphone, choosing from the contacts app, location, installing an app in parts. "Share this app" from one phone to another, by code and as a file. Transfers with the screen off worked on the emulator, real phones save power harder.
- iPhone and Mac: everything. Both compile on GitHub, but neither has been started yet.
- Windows: everything. It compiles on GitHub, but has not been started yet.
- Linux: hotspot, Bluetooth, cable and camera.
- Network over IPv6 only: this test computer has no IPv6.
- Light and sound speeds with a real camera, screen, speaker and room.

`.github/workflows/build.yml` tests and compiles all five on GitHub at every push.

## What each pair can use

| | Android | iPhone | Computer |
| --- | --- | --- | --- |
| **Android** | Wi-Fi, hotspot, Bluetooth, NFC, USB cable, light, sound | Wi-Fi, hotspot made by Android, Bluetooth, NFC with the iPhone reading, USB cable, light, sound | Wi-Fi, hotspot, Bluetooth, USB cable, light, sound |
| **iPhone** | | Wi-Fi, direct Apple link, Bluetooth, network cable with adapters, light, sound | Wi-Fi, hotspot made by the computer, Bluetooth, USB cable, light, sound. Mac: direct Apple link too |
| **Computer** | | | Wi-Fi, network cable, hotspot, Bluetooth, light, sound |

## Limits set by the systems, and what to use instead

- **iPhone to iPhone over a plain USB cable:** the two only charge each other, and [Apple offers apps no data link](https://developer.apple.com/forums/thread/744559) for it. Instead they connect directly without Wi-Fi, the way AirDrop does, or with a [USB network adapter](https://developer.apple.com/forums/thread/790725) on each.
- **iPhone to iPhone by NFC:** an iPhone can read but not answer as a card without a [special agreement with Apple](https://nfcore.app/en-GB/guides/iphone-nfc-chip-opened-third-party-apps). Android to iPhone works with the iPhone reading.
- **An iPhone or Mac app cannot create a hotspot.** The other device makes it. Two Apple devices use the direct link. iOS and Android ask the person before joining.
- **Direct Wi-Fi between Android and iPhone without any network** (Wi-Fi Aware, iOS 26 and later) needs a [permission from Apple](https://developer.apple.com/documentation/WiFiAware) and has no proven Android counterpart yet. The temporary network does the same job.
- **Browser page:** files travel unencrypted on the local network, because browsers refuse unknown certificates on local addresses. Text and passwords are encrypted. For private files use the app on both devices.
- **An iPhone stops transfers soon after the app leaves the screen.** They continue when it is opened again.
- **Android phone on a Windows computer's cable** needs the WinUSB driver assigned once, for example with Zadig. Without it, turn on USB tethering on the phone: the cable then acts as a network and the two find each other.
- **iPhone share menu:** files can be opened in the app from other apps. Text and links have to be pasted, because a share extension could not be built and tried without a Mac.

- **Symbolic links** inside a folder are skipped.

## How smooth it is

Measured on a computer with four processor cores and no graphics chip, so every pixel is drawn
by the processor. That is the slowest case. A 420 x 850 window, old look and new look side by side.

| | Old | New |
| --- | --- | --- |
| Working out a frame, half are faster than | 0.2 ms | 0.3 ms |
| Working out a frame, 95 of 100 are faster than | 0.5 ms | 1.2 ms |
| Frames a second, changing pages and scrolling | 48 to 53 | 53 to 55 |
| Sending 1.5 GB, average of three runs | 5.5 s | 5.6 s |

A screen of 60 frames a second leaves 16.7 ms for each. Real phones have not been measured.

## Speeds to expect

| Way | Roughly | Basis |
| --- | --- | --- |
| Wi-Fi, network cable | the speed of the network, up to about 270 MB/s here | measured on one computer |
| Codes, face to face | 250 KB each way in 8 s with a good camera, 15 s average, over a minute with a poor one | simulated |
| Moving codes, one way | 7 KB/s for one code at 12 per second, 28 KB/s for four | calculated, all codes read in simulation |
| Sound | 35 bytes a second, 13 in noisy or near-silent mode | calculated from the format |
| NFC only | about 12 KB/s at best, less with an iPhone | estimate |

Sound suits short text and passwords. Even one photo would take hours.

## Before publishing in a store

An Apple developer account and a decision on the
app's name and identifier (`app.universaltransfer.universal_transfer` for now).
