# FossDrop

Private sharing between paired Android, Windows and Linux devices. Apache-2.0.

## 0.5.1 test builds

Choose a file, image or text, choose a paired device, and send on your LAN. No account,
relay, Internet connection or Google Play Services are needed to share. Pairing
uses EC-JPAKE and confirmation on both devices; transfers use pinned mutual TLS
and SHA-256. See [architecture and trust boundaries](docs/architecture.md).

Phase 1 was approved after two physical Android phones successfully paired,
transferred files both ways, declined a file and restarted. Those results are
for Phase 1; this build has not been tested on physical devices.

**UNVERIFIED on physical devices:** all changes since Phase 1, including
Android background receiving (Home, Recents and lock screen), notification
actions, activity reattachment, Android system sharing, cancel/resume, and the
Android file browser and system picker on low-RAM phones. Text and image
selection, preview, clipboard, pairing and file QR camera scans, Windows
and Linux desktop behavior (including image import, tray and notifications),
and cross-platform transfers also need physical testing. Background receiving
is experimental and off by default.

1. Sign in to GitHub and open [Build apps](https://github.com/Skyspeedy/Fossdrop/actions/workflows/build.yml).
2. Open the latest successful run. Under **Artifacts**, download `android-<number>`,
   `windows-<number>` or `linux-<number>` and extract the ZIP.
3. **Android:** install `app-debug.apk` from the extracted folder. Allow the
   installer if prompted. CI uses a fresh debug key. Later builds may require
   uninstalling the previous APK, which erases that installation's local data.
   **Save any files you need outside the app before uninstalling.** Pair again
   after reinstalling, removing stale device entries on the other phone first.
4. **Windows x64:** keep the entire extracted folder together and run
   `fossdrop.exe`. This is a portable app. There is no installer or code-signing
    certificate in this build.
5. **Linux x64:** extract `fossdrop-linux.tar.gz` and run `./fossdrop` from
   the bundle. CI targets Ubuntu 24.04. Use GTK 3 with an unlocked Secret
   Service keyring, Avahi, OpenSSL 3, libnotify, a notification daemon and
   Ayatana AppIndicator. A desktop tray extension may be needed on GNOME.

CI keeps artifacts for 14 days. Building does not publish a GitHub Release.

### Pair and send

1. Open both apps on the same private IPv4 LAN. Allow the desktop app through
   the private network firewall. Guest Wi-Fi may prevent devices reaching each other.
2. Choose **Pair device → Show QR and code** on A. On B use **Pair device →
   Scan QR** (Android), **Open QR image** (desktop), or select A and enter all
   eight digits. The invitation is single-use and expires in two minutes.
3. If discovery fails, on B choose **Connect by IP address**. Enter the exact
   `address:port` shown on A and use its code. The port can change on restart.
   For a paired device use **Connect by IP address** from home. Refresh clears
   manual routes. Check the comparison values match before both select **Confirm**.
4. Choose **Send → File** on B, select a file and tap A. With **Ask first**, A sees
   sender, name and size. Test **Decline**, then resend and **Accept**. Check
   **Checksum verified** and **Recently received**. Use **Save a copy** before
   **Clear**, which deletes app-private received files. Nothing opens automatically.
5. Try a larger file. Cancel during progress, choose **Resume** on the sender,
   then pick the same peer. The receiver rechecks permission and the partial
   file. After a restart choose the same unchanged file again to resume.

### Optical file transfer · Experimental · OFF by default

**Pairing** uses a standard black-and-white QR or an eight-digit code. The
automated screenshot test checks that the desktop reader recovers the full
pin and code from a pairing invitation.

Android, Windows and Linux can display file QR frames. An Android recipient
uses its camera to collect the file bytes. Both black-and-white and multicolour
frames carry file data; no network route is needed after pairing. Use IP for
files larger than 128 KiB and for delivery status on the sending device.

1. Pair on current builds. For a pairing made before 0.5.1, remove the device
   on **both** sides and pair again to enable file QRs. Existing pairings still
   work for IP sharing.
2. Enable **Optical file transfer · Experimental** on both devices. The switch
   resets when the app process restarts. On the sender, choose content and
   **Send via file QR**, then choose the paired recipient.
3. On Android, choose **Scan file QR**, select the paired sender and allow
   camera access. Fit the entire QR in view. For colour, turn on **Multicolour**
   on both screens. You can switch modes without losing already collected blocks.
4. Keep the sender's display open until the receiver verifies the file. With
   **Ask first**, accept the verified file to add it to **Recently received**.
   The sequence expires after five minutes; close and start a new one if needed.

Real-camera transfer success and speed in both modes are **UNVERIFIED**. The
[camera benchmark](docs/qr-benchmark.md) describes how to compare verified file
bytes per second in matched trials.

### Choose files on Android

**Send → File** and **Send → Image** open a lightweight browser with no
thumbnails. Choose a received file, or tap **Add a local folder** and grant
read access in Android once. Tap **Remove folder access** to revoke a grant.
Use **Browse with Android** for a location outside the in-app browser. When
Android replaces the FossDrop activity while its picker is open, the retained
engine can still receive the result. If the process is killed during copying,
reopen FossDrop: it can retry the copy if the provider allowed a persistent
grant. If the selection has not yet been returned or access is unavailable,
select the file again.

### Test text and images

* **Send → Text**: type or paste up to 64 KiB of UTF-8, then **Choose device**.
  On the other device accept `Shared text.txt`. In **Recently received**, tap
  the item to read it and **Copy text** to copy it. Links stay plain text.
* **Send → Image**: pick an image and choose a paired device. The original
  bytes, including any photo metadata, are sent. Tap the eye on the selection
  or the received row for a local preview (JPEG/PNG up to 16 MiB and 16 MP).
  Other formats and larger images can still be transferred and saved.
* On Android try **Share → FossDrop** from another app with one image or plain
  text. Check the selection before choosing a recipient. Try declining first,
  then accepting, saving a copy and clearing. No automatic opening or copying.

### Nearby radios · Android only · Experimental · OFF by default

**UNVERIFIED on physical devices:** permissions, BLE scan/advertising, Wi-Fi
Direct group negotiation, addressing, range, interoperability and transfers
over a real direct link. Windows/Linux use LAN discovery and manual IP; they
do not manage Bluetooth or Wi-Fi Direct radios in this build.

1. **BLE:** pair two Android phones first and join the same network. On both,
   expand **Nearby radios** and tap **Discover via BLE** for the correct private
   address. Grant Nearby devices (older Android: Location). This advertises a
   short public key ID and local IP/port for two minutes or until leaving the
   foreground. When mDNS is unavailable, look for **BLE · LAN**. Send a file
   normally; Bluetooth only finds a route, and still requires IP connectivity.
2. **Wi-Fi Direct:** enable Wi-Fi and system Location if required. With both
   phones open, tap **Find Wi-Fi Direct devices** on both. Select the other
   phone on one side and approve Android's connection prompt on the other.
   Check the displayed local group addresses. If mDNS doesn't work on the
   group, use **Connect by IP address** with the other phone's group IP and
   port to pair or send. You can also start BLE on the group addresses.
   Confirm pairing on both devices as usual. Test a decline, a transfer in
   each direction, cancellation and resume, then **Stop Wi-Fi Direct**.
3. Try denying permissions, disabling either radio, and returning to LAN
   sharing. Neither experiment starts automatically. Radio support and Android
   routing vary. Check system Wi-Fi settings if a group remains after stopping.

### Test background receiving

Background receiving defaults to off and is separate from the per-device
**Ask first** / **Auto-accept** setting. Turn it on on the receiver only.

* **Android:** grant notification permission, verify the persistent listening
  notification and press Home. Send from the other device. Expand the alert,
  check sender, filename and size, and **Decline**. Send again and **Accept**
  from the alert while unlocked. Check the completion notification. Tap it and
  verify the file in **Recently received**. Repeat by tapping the incoming
  alert itself and approving in the app. On the lock screen, unlock to respond.
* **Windows/Linux:** turn on **Background receiving** and close the window.
  Check the tray (also the hidden icons area on Windows). On Linux without
  a tray host, the window minimizes instead. Send a file; open the notification
  or restore the app from the tray to accept or decline. Use the tray's **Quit**
  to exit, or disable the switch then close the window.
* Tap the sender's device settings on the receiver and select **Auto-accept**.
  Repeat while away from the app. Expect a completion alert without a prompt.
  Verify its contents, then return the device to **Ask first**. Try locking the
  phone, switching apps during a transfer and leaving the device idle. Android
  power management and network changes may interrupt listening or transfers.
* Restart the app and check the switch and device settings. Disable the switch:
  Android's service notification should disappear; press Home and verify a new
  transfer cannot start. Foreground receiving should resume on reopening. On
  desktop, closing now exits. Force-stop or reboot requires reopening the app.
* Deny notification permission on Android and verify the switch stays off and
  foreground transfers still work. To retry, allow notifications in Android
  settings. If a notification is missed, check the app; unanswered offers time
  out after two minutes. Only completed files appear in **Recently received**.

## Local build

Use Flutter 3.50.4, Python 3.10+ and `flutter doctor`. From the repository root:

**Android** (Linux x86-64 host, Android SDK 36, JDK 17, NDK 28.2.13676358,
CMake 3.31.6, Perl, curl and make; set `ANDROID_HOME` first):

```sh
python tool/prepare.py android
ANDROID_NDK_ROOT="$ANDROID_HOME/ndk/28.2.13676358" bash tool/android_openssl.sh
flutter pub get
flutter analyze
flutter test
flutter build apk --debug
```

**Windows** (Visual Studio Desktop development with C++, vcpkg, PowerShell):

```powershell
vcpkg install openssl:x64-windows-static-md
$env:OPENSSL_ROOT_DIR = "$env:VCPKG_INSTALLATION_ROOT\installed\x64-windows-static-md"
python tool/prepare.py windows
flutter pub get
flutter build windows --release
```

**Linux** (Ubuntu 24.04, Flutter's Linux desktop toolchain):

```sh
sudo apt install libgtk-3-dev ninja-build libsecret-1-dev libssl-dev libjsoncpp-dev libayatana-appindicator3-dev libnotify-dev
python tool/prepare.py linux
flutter pub get
flutter build linux --release
```

The [build workflow](.github/workflows/build.yml) runs native tests, Flutter
analysis and widget tests, and a two-engine integration test in fresh profiles.
Only run the integration test on a disposable profile; it changes device settings
and clears the test inbox. The application display name lives in `app_name.txt`;
edit it and rerun preparation to rename the installed app and window. Package
identifiers and executable names are stable. The generated platform directories
are disposable; make host changes in `tool/prepare.py` or its source templates.

## GitHub from Termux

Install `git` and `gh` with `pkg install git gh`. Run
`gh auth login --hostname github.com --git-protocol https --web --scopes workflow`.
Enter the device code on <https://github.com/login/device> in your own browser.
Authorize GitHub CLI, then run `gh auth setup-git` and `gh auth status`.
Keep authorization codes, credentials and signing keys out of chat and Git.
