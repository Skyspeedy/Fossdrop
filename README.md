# FossDrop

Private sharing between paired Android, Windows and Linux devices. Apache-2.0.

## 0.5.1 test builds

Choose a file, image or text, choose a paired device, and send on your LAN. No account,
relay, Internet connection or Google Play Services are needed to share. Pairing
uses EC-JPAKE and confirmation on both devices; transfers use pinned mutual TLS
and SHA-256. See [architecture and trust boundaries](docs/architecture.md).
See the [roadmap](docs/roadmap.md) for milestones and verification status.

Phase 1 was approved after two physical Android phones successfully paired,
transferred files both ways, declined a file and restarted. Those results are
for Phase 1; this build has not been tested on physical devices.

The owner has confirmed the existing in-app Android download, install and
signing flow works. This does not verify the other changes below.

**UNVERIFIED on physical devices:** other changes since Phase 1, including
Android background receiving (Home, Recents and lock screen), notification
actions, activity reattachment, Android system sharing, cancel/resume, and the
Android file browser and system picker on low-RAM phones. Text and image
selection, preview, clipboard, pairing and file QR camera scans, Windows
and Linux desktop behavior (including image import, tray and notifications),
and cross-platform transfers also need physical testing. Background receiving
is experimental and off by default.

**Public Android download:** [FossDrop v0.5.1, build 1112 APK](https://github.com/Skyspeedy/Fossdrop/releases/download/v0.5.1/fossdrop-android-1112.apk)
([release notes](https://github.com/Skyspeedy/Fossdrop/releases/tag/v0.5.1)). No GitHub
sign-in is needed. Read the signing-key migration warning in step 3 below.

For Windows, Linux or newer development builds, use CI artifacts:

1. Sign in to GitHub and open [Build apps](https://github.com/Skyspeedy/Fossdrop/actions/workflows/build.yml).
2. Open the latest successful run. Under **Artifacts**, download `android-<number>`,
   `windows-<number>` or `linux-<number>` and extract the ZIP.
3. **Android:** install `fossdrop-android-<version-code>.apk` from the extracted
   folder, or the smaller `-arm64-v8a.apk`, `-armeabi-v7a.apk` or `-x86_64.apk`
   for your processor when available. Each ABI APK installs on its own; do not
   install `.fdpatch` files. These builds use FossDrop’s persistent signing key. If you already
   have a disposable-key `app-debug.apk` installed, Android requires a one-time
   uninstall before you can switch. **Save any files you need outside the app
   before uninstalling.** Pair again after reinstalling, removing stale entries
   on the other phone first. Older runs may only have the debug APK.
4. **Windows x64:** keep the entire extracted folder together and run
   `fossdrop.exe`. This is a portable app. There is no installer or code-signing
    certificate in this build.
5. **Linux x64:** extract `fossdrop-linux.tar.gz` and run `./fossdrop` from
   the bundle. CI targets Ubuntu 24.04. Use GTK 3 with an unlocked Secret
   Service keyring, Avahi, OpenSSL 3, libnotify, a notification daemon and
   Ayatana AppIndicator. A desktop tray extension may be needed on GNOME.

CI keeps artifacts for 14 days. Building does not publish a GitHub Release.

### Android app updates

Open **App updates → Check for updates** to query the latest stable GitHub
Release. Checks are manual. A newer signed release can be downloaded over HTTPS;
FossDrop checks the file size, SHA-256, package name, version and signing
certificate before opening Android’s installer. If Android asks, enable
**Allow from this source**, return to FossDrop and tap **Open installer**. Android
asks you to confirm the install. The release must be publicly readable for the
anonymous checker to see it. See [release signing and backup](docs/android-releases.md).

New development builds prefer a standalone APK for the phone’s processor and
show the universal, ABI and applicable patch sizes. When an exact installed-APK
patch is available and smaller, FossDrop reconstructs a separate APK, verifies
its SHA-256, and uses the same identity checks and Android confirmation. Any
patch error falls back to the complete selected APK. **Cancel update** removes
downloaded update files; cleanup also runs after installer cancellation/failure,
successful replacement and the next cold launch. The APK is retained while the
installer is using it or while you enable **Allow from this source**.
The published build 1112 predates these additions; their physical-phone
behaviour is **UNVERIFIED**. No new release is published automatically.
The [verified CI build 1118 record](docs/android-releases.md#verified-updater-build-1118--ci-only)
links the signed test APKs and lists the measured full/ABI/patch download sizes.
See the [installed-APK and update-screen tests](docs/android-releases.md#aosp-installed-apk-delta-verification)
for AOSP reconstruction, fallback and cancellation results and newer signed builds.

### Appearance

Tap the **Appearance** palette icon next to **Send**. Pick **System**, **Light**
or **Dark**, and choose one of eight colour themes: Teal, Ocean, Indigo, Violet,
Rose, Forest, Amber or Slate. Both choices are saved locally across restarts.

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

Android, Windows and Linux can display file QR frames; an Android recipient
scans them with its camera. This is a direct, unpaired screen-to-camera transfer:
no account, pairing, Wi-Fi, or network connection is needed. The QR is visible
plaintext, so anyone who can see the sender's display can scan the file. The
receiver checks the included checksum and asks before saving; sender identity
is not authenticated. Both monochrome and multicolour frames carry file data.

1. Enable **Optical file transfer · Experimental** on both devices. This opt-in
resets when the app process restarts.
2. On the sender choose a file and **Send directly by QR**. On Android choose
   **Receive by QR** and allow camera access. No paired-device selection is needed.
3. Fit the full QR in view. Turn on **Multicolour** on both screens to use the
   three-layer mode. The sender can choose careful, balanced or fast display
   pacing; the scanner profiles decode time and suggests a pacing. Switching
   modes keeps already collected blocks.
4. Keep the sender's display open until the receiver verifies the file. Accept
   the confirmation to save it in **Recently received**. Transfers expire after
   five minutes. The limit is 128 KiB; use IP sharing for larger files and a
   sender-visible delivery status.

The carousel uses 280 data bytes per QR block. Its displayed one-pass time is
an estimate based on the selected pacing; camera retries can take longer. The
idealized payload ceiling at balanced pacing is about 1.4 kB/s monochrome and
4.2 kB/s in the three-layer colour mode, before metadata and missed camera
frames. Those are design-rate estimates, **not measured camera speeds**. Real-camera transfer
success and speed remain **UNVERIFIED**. The
[camera benchmark](docs/qr-benchmark.md) describes how to compare verified file
bytes per second in matched trials.

### Choose files on Android

Tap **Files** below **Send** on the home screen to open FossDrop's file manager.
**Send → File** opens the same browser; **Send → Image** filters it to images.
On Android 11+, **Internal storage** opens Android's optional all-files access
setting. Allow access and return to browse shared storage directly. Android
still protects private app data. Alternatively, choose **Add location** to
grant just a local folder. Navigate folders and select a file; enable multi-select
to send several files together. Batches send one file at a time. Changing
folders clears the selection.

Open **Sort by** in the folder toolbar to sort by name (A–Z or Z–A), last
modified (newest or oldest first), or size (smallest or largest first).
Folders stay above files, and entries with missing dates or sizes go last
within their group. FossDrop remembers your last sort order when you reopen
the browser or restart the app. The history filter shows most recent picks first.

Tap **⋮** beside a file for **Rename**, **Copy**, **Move** or **Delete**.
For copy or move, browse to the destination (use Back to go up a level) and
tap **Copy here** or **Move here**. Copying in the same folder asks for a new
name. Existing files are not replaced. Delete requires confirmation and cannot
be undone in FossDrop. For older read-only grants, try **Add location** again
to request write access. Some providers only support reading.

Use the star and history buttons to filter the current folder by favorites or
recent picks (last 20 per location, newest first). Both persist locally.
Folder search and sorting, file details, bounded text/image preview and Android
**Open with…** are available. **Remove folder access** revokes the grant and
clears that location's favorites and recents. **Browse all
files with Android** opens the system picker for locations not granted to the
in-app browser. The browser shows folders and files without thumbnails. When
Android replaces the FossDrop activity while its picker is open, the retained
engine can still receive the result. If the process is killed during copying,
reopen FossDrop: it can retry the copy if the provider allowed a persistent
grant. If the selection has not yet been returned or access is unavailable,
select the file again.

### Test text and images

* **Send → Text**: type or paste up to 64 KiB of UTF-8, then **Choose device**.
  Paired devices accept valid shared text by default. Turn off **Auto-accept
  shared text** on the receiving device to ask first. In **Recently received**,
  tap the item to read it and **Copy text** to copy it. Links stay plain text.
* **Send → Image**: pick an image and choose a paired device. The original
  bytes, including any photo metadata, are sent. Tap the eye on the selection
  or the received row for a local preview (up to 16 MiB; 16 MP for JPEG and
  8 MP for static PNG).
  Other formats and larger images can still be transferred and saved.
* On Android, **Send → Image → Open Android photo picker** opens the system
  photo picker (or the image-only Files picker on older devices). **Recent** in
  the built-in browser shows earlier picks from locations FossDrop can still
  access. Image rows show a small thumbnail when available.
* On Android try **Share → FossDrop** from another app with one image or plain
  text. Check the selection before choosing a recipient. Try declining an image,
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
   To hide only the listening notification, tap **Ongoing notification** and
   turn off Android's **Background receiving** notification category if your
   phone allows it. Leave **Incoming files** enabled. **Unrestricted battery**
   requests a battery optimisation exemption; some phones also have separate
   battery or auto-start settings. The foreground service remains visible in
   Android's active-apps panel where supported.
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

**Android** (Linux x86-64 host, Android SDK 36, JDK 21, NDK 28.2.13676358,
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
