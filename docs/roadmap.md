# FossDrop master plan

Start every session by reading this page. Work through one milestone at a time;
skip anything already done and verified. Check off completed implementation with
its evidence, and keep physical-phone verification separate. **UNVERIFIED**
means no physical-phone result is recorded for the change; CI, emulators and
synthetic camera frames do not count as real phones.

## Rules

- Keep FossDrop open source and local-first: no server infrastructure, accounts,
  analytics, Firebase or Google Play services.
- Keep the AirDrop-style flow: pick → choose device → send. No chat.
- Commit and push after each working step. Keep session exports and secrets out
  of Git. Never delete or disable tests. Stop after three failed fixes of the
  same error.
- Mark anything not tested on real phones **UNVERIFIED**. Check upstream licences
  before reusing code; no AGPL code.
- Do not publish a GitHub Release without owner approval.
- Ask before using Shizuku or root, and only if a listed feature genuinely needs
  it. Keep it optional.
- After each milestone, report done, unfinished and **UNVERIFIED**, link the
  Android APK, give test steps, then wait before starting the next milestone.

## M1: Stabilise — awaiting physical-phone testing

- [x] Fix the cleanup analyzer failure and get all CI jobs green for the
  baseline `fe7552d`: [Android, Windows, Linux and native integration][baseline].
- [x] Land the existing file browser and direct QR cleanup (`fe7552d`): Android
  SAF browsing, details and preview, multi-select, QR display pacing and scanner
  profiling. CI builds/install checks and synthetic QR tests passed. These
  changes are **UNVERIFIED** on physical phones.
- [x] Persist Android picker favourites and the last 20 picks per location,
  filter the current folder and clear history on grant removal. Bound preview
  copies and remove temporary previews. AOSP CI passed reopening the folder,
  checking favourites and recents and removing the grant on [`bcc8e6f`][qr].
  Physical-phone checks: **UNVERIFIED**.
- [x] Suspend QR rendering in the background or while paused, keep the
  five-minute expiry, and count grouped colour frames in the display estimate.
  Restart the scanner stream after activity changes, including fallback when
  a camera resolution cannot stream. All three standalone synthetic pipeline
  tests passed, including render and decode workers. Real-camera checks:
  **UNVERIFIED**.
- [x] Send multi-file selections one at a time to stay within the native
  concurrent-job limit. The ten-file native integration check and all platform
  jobs passed on [`8a98b3a`][batch]. Physical-phone verification is **UNVERIFIED**.
- [x] Stream IP transfers and Android picker copies using bounded 256 KiB
  buffers; CI exercises IP transfer and the Android picker. Physical-phone
  verification for this build is **UNVERIFIED**.
- [x] Recover a system picker result across activity recreation with the
  retained Flutter engine; the AOSP integration test intentionally recreates
  the activity during selection. Physical-phone verification is **UNVERIFIED**.
- [x] Audit activity recreation and background receiving. Retain the service
  start result across recreation after Android has received the request, and
  time out a missing service callback after 15 seconds. [AOSP CI][m1] passed
  picker recreation, offer notification, decline and background receipt with
  battery saver enabled for the transfers. A mocked startup restriction test
  passed. Recreation during service startup, vendor battery policies, lock-screen
  behaviour and low-memory process loss on real phones are **UNVERIFIED**.
- [x] Limit image preview memory with scaled JPEG decoding, a lower PNG pixel
  cap and one preview at a time; release the thumbnail when the dialog closes.
  [CI `5bc5e98`][preview] passed JPEG sizing, PNG limits and original-byte
  checks. Physical-phone memory checks: **UNVERIFIED**.
- [ ] Run the physical-phone checklist below. **UNVERIFIED**.
- [x] Final M1 app build `4ec76fd`: [Android, Windows, Linux and native
  integration all passed][m1]. [Download the verified Android CI artifact][apk]
  and extract `app-debug.apk` (expires 11 January 2027). Both phones should
  use this build. CI uses a disposable debug signing key; save any needed
  files outside the app before uninstalling an older build.

### M1 physical-phone checklist

1. Install the Android CI APK on two phones, including a low-RAM phone. Pair
   over LAN. Transfer a large file in both directions, interrupt and resume,
   and compare the saved file's SHA-256 with the original.
2. Enable background receiving and test Home, Recents, lock/unlock and battery
   saver. Test declining and accepting an offer, switching back during a
   transfer, activity recreation while Android's picker is open, and reopening
   after process loss. Record device, Android version, battery settings and any
   missed offers or crashes. Force-stop and reboot require opening the app again.
3. Add a folder to the built-in picker. Try search, sort, details, preview,
   favourites, recents and selecting several files. Reopen the app and confirm
   what persists. Open and close several large JPEG previews; try a PNG over
   8 MP and confirm it can still be sent. Send a selection larger than eight
   files and verify every file.
4. With no pairing or network, follow the [QR benchmark](qr-benchmark.md) for
   both modes. Switch away from the scanner and back mid-scan, then verify the
   saved bytes, completion rate and verified throughput.

## M2: Core experience — awaiting physical-phone testing

- [x] Implement files, text and images with receive prompts. CI covers basic
  transfers and text staging; the current experience is **UNVERIFIED** on
  physical phones.
- [x] Implement background receiving and Android share-sheet sending. AOSP CI
  exercises the foreground service, notifications and a share intent. Closed
  here means the UI is away, or the desktop window is in the tray; physical
  Android lock screen, battery policy and share-sheet behaviour are **UNVERIFIED**.
- [x] [Run 72, `f63fe92`][share-image] verified `ACTION_SEND` using the existing
  DocumentsUI grant on AOSP. FossDrop selected the image over its caption,
  waited for a device choice and delivered the original 73 PNG bytes after
  approval. The later signed-upgrade check failed before artifact upload.
  Physical phones **UNVERIFIED**.
- [x] [Run 84][appearance-job] verified `ACTION_SEND` text on AOSP. Removing
  the first selection sent nothing. The second waited for a peer choice,
  delivered all 25 UTF-8 bytes and left neither draft folder on disk.
  Physical phones **UNVERIFIED**.
- [x] [Run 86, `b1ab425`][export-ci] passed all four jobs. After background
  receipt under Battery Saver, [AOSP][export-job] cancelled **Save a copy**
  without writing or losing `auto.bin`. The second DocumentsUI attempt saved
  all 300,007 bytes. Clearing the inbox deleted the private copy and preserved
  every exported byte. All 14 driver tests passed, including wrong-folder and
  existing-destination refusal. [Signed build 1172][export-apk] expires
  14 January 2027 at 03:57:02 UTC. [Upgrade evidence and sizes](android-releases.md#signed-build-1172--ci-only).
  Physical phones **UNVERIFIED**.
- [x] Implement built-in browsing, folder search, sorting, details, preview,
  multi-select and sharing. Add a **Files** shortcut below **Send** on Android
  and cover both entry points in [AOSP integration CI][files].
  Physical-phone behaviour is **UNVERIFIED**.
- [x] [M1 AOSP CI][m1] verified favourites and recents after reopening the
  built-in picker. Physical-phone behaviour is **UNVERIFIED**.
- [x] [Run 68, `5fb0abf`][picker-batch] passed all four jobs. AOSP verified
  granted-folder details and temporary preview removal, selected two files
  across mixed-case searches, waited for a device choice and compared both
  received files byte-for-byte after separate approvals. Updater and signed
  upgrade tests passed. [Signed build 1136][picker-batch-apk] expires 13 January
  2027. Physical phones **UNVERIFIED**.
- [x] Offer **Internal storage** on Android 11+ with optional all-files access,
  alongside individual folder grants. AOSP integration exercises direct listing,
  preview and selection after removing a grant. [Run 69, `d22b601`][storage-ci]
  passed all four jobs, including six host-driver tests. AOSP verified that
  declining all-files access left **Add location** available and that granting
  access in Android Settings allowed directory listing after a process restart.
  [Signed build 1138][storage-apk] expires 13 January 2027. Physical phones
  **UNVERIFIED**.
- [x] File menu: rename, copy, move and confirmed delete in writable Android
  locations. `integration_test/sharing_test.dart` checks duplicate refusal,
  original bytes, destination contents, cancellation and confirmation.
  Physical-phone behaviour is **UNVERIFIED**.
- [x] [Run 94][qr-viewport-ci] and [run 95][text-retention-ci] verified batch
  cancellation and retry on Android, Linux and Windows. **Cancel remaining**
  left the first offer live. After a decline, **Resume** waited for a device
  choice and only the retried file arrived, all 300,007 bytes intact.
  Physical phones **UNVERIFIED**.
- [x] Add name, last-modified date (newest/oldest) and size (smallest/largest)
  to the Android folder toolbar. Save the last choice locally as the default.
  [Run 79][sort-reopen] passed all six sort orders in both locations and
  restored **Largest first** on reopening. [Run 80][retention-job] also
  verified denial and grant of all-files access and the actual row order
  after process restart: folder, 10 B, 1 B, 0 B. Physical phones **UNVERIFIED**.
- [x] Add System, Light and Dark modes and eight colour themes. Save mode and
  colour independently on each installation. `test/appearance_test.dart`
  covers the live preview and preference restoration. Physical-phone behaviour
  is **UNVERIFIED**.
- [x] [Run 84, `708e7fb`][appearance-ci] and [run 85, `bc61ab1`][png-ci]
  passed all four jobs. Android, Linux and Windows selected Light, Ocean and
  Dark, checked the file prompt, restarted the session and verified Dark Ocean
  on Home and the text prompt. AOSP also checked Files and System following
  light → dark → light with Ocean retained. Tapping the enabled `ChoiceChip`
  fixed the [run 81][appearance-first] Light label failure inherited by runs
  82–83. Physical phones **UNVERIFIED**.
- [x] Show the selection tick in place of the mode icon so they cannot overlap.
  Dart formatting and diff checks passed. Physical-phone appearance is
  **UNVERIFIED**.
- [x] Implement direct file QR without pairing or connection, separate from the
  pairing QR. Automated reconstruction tests pass; physical-camera transfer is
  **UNVERIFIED**.
- [x] Add an AOSP check that decodes the app's painted file QR after peer
  removal, pauses across Home and return, then resumes in multicolour. Local
  synthetic pixel checks at 288, 328 and 418 dp recovered the same transfer ID,
  filename and 513 bytes in both modes. [Run 89][qr-display-first] passed native
  integration but stopped at `flutter analyze` on all three platforms before
  AOSP or signed upload. Runs [90][abi-selection-first], [91][batch-retry-first],
  [92][qr-display-docs] and [93][native-identity-first] inherited that one
  warning before Flutter tests. `83b96ee` awaited `readOpticalFrame` before
  disposing the image; analysis passed on all three platforms in runs 94–95.
- [x] Address the separate AOSP QR test failure in [run 94][qr-viewport-job].
  Runs [95][text-retention-job], [96][fallback-route-job] and [97][legacy-docs-job]
  used the identical test and also read zero monochrome blocks before Home.
  [Run 98][qr-recovery-job] passed on the first fix (`857b3b0`): scroll the
  square into view and wait for its painter before checking the caption. With
  no peers, AOSP recovered the name, transfer ID and all 513 bytes from each
  mode's displayed pixels. Pause survived Home, return and switching to
  multicolour. Real cameras and physical phones **UNVERIFIED**.
- [x] M2 app build `fbdd5aa`: [all four CI jobs passed][m2final]. AOSP verified
  edits in both a document tree and direct storage, checked preview preserved
  the original, and exercised all sort choices using the responsive sort
  dialog. [Download the Android artifact][m2finalapk] and extract
  `app-debug.apk`. See [install notes](../README.md#051-test-builds) before
  replacing a previously installed debug build.
- [x] Android picker refinements: system photo picker, a Recent tab across
  accessible locations, and inline image thumbnails. [AOSP CI][signer-ci]
  opened the system photo picker, checked recent picks after removing a grant,
  and verified an inline thumbnail. Physical-phone behaviour is **UNVERIFIED**.
- [x] [Run 85][png-job] verified that closing the PNG preview disposed both
  2 × 2 images. Only the granted folder created a temporary copy; its SHA-256
  matched the 73-byte original and it disappeared on close. Direct storage
  left staging untouched. The shared original also matched the fixture digest
  `97a3a410c9bca540512251c37ce63982edccbed54c6f2e1d06ec717b9f753e29` and
  reached the peer byte-for-byte. Physical phones **UNVERIFIED**.
- [x] Add **Ongoing notification** and **Unrestricted battery** controls for
  Android background receiving. [AOSP CI][m2signed] verified the default
  ongoing notification, incoming-file alerts and receipt with battery saver on.
  Changing the notification category and granting the battery exemption are
  **UNVERIFIED** on physical phones.
- [x] [Run 84][appearance-job] and [run 85][png-job] exercised the real AOSP
  **Unrestricted battery** and **Ongoing notification** controls. After denying
  the exemption and disabling only the ongoing category, the paused app still
  posted an incoming-file alert. Decline left the inbox empty. After restoring
  the category, restarting receiving and granting the exemption, both alerts
  appeared and Accept delivered all 300,007 bytes. The driver verified the
  exemption state and removed the grant. [Run 82][receiver-first] also passed
  the 13 host-driver tests. Physical phones **UNVERIFIED**.
- [x] [Run 74, `473e2e6`][notification-ci] verified SystemUI **Decline** and
  **Accept** on AOSP while FossDrop was paused under Battery Saver. Decline
  left the inbox empty, Accept preserved the image bytes and the offer ID
  disappeared after each action. The ongoing notification stayed until the
  receiver was disabled. Installer cancellation passed before the separate
  signed-upgrade preview failure. Physical phones **UNVERIFIED**.
- [x] Accept shared text from paired devices by default, with a persistent
  opt-out. Local native integration passed default acceptance, opt-out, invalid
  text rejection and continued prompts for ordinary `.txt` files. All eight
  native tests passed with `FOSSDROP_SLOW=1`, including the two-minute expiry.
  [Linux, Windows and Android integration][m2signed] verified default
  acceptance and preference persistence.
  Physical-phone behaviour is **UNVERIFIED**.
- [x] [Run 76, `15987a8`][text-policy-ci] verified the **Auto-accept shared
  text** switch on AOSP, Linux and Windows. After a session restart, shared
  text from a peer with automatic file receipt still required approval.
  Decline left the inbox empty; re-enabling the switch allowed automatic
  receipt of all 35 UTF-8 bytes. The separate Android upgrade preview failed
  before signed upload. Physical phones **UNVERIFIED**.
- [x] [Run 98, `857b3b0`][qr-recovery-ci] passed all four jobs. On AOSP,
  **Auto-accept shared text** was turned off once. On universal 1195, x86_64
  1196 and universal 1196, `Shared text.txt` prompted and was declined, then
  an ordinary file with the same bytes was accepted from the original Linux
  peer. Both replacements kept `firstInstallTime`, Dark, Ocean and the full
  `original.txt` preview. [Signed build 1196][qr-recovery-apk] expires
  14 January 2027 at 05:27:13 UTC. [Verified hashes and sizes](android-releases.md#signed-build-1196--ci-only).
  Physical phones **UNVERIFIED**.
- [x] Create the persistent Android signing key and configure both GitHub Actions
  secrets. See [backup and restore](android-releases.md).
- [x] Complete the pre-publication privacy audit (snapshot `af275f6`). No
  confirmed exposed credentials in 60 tracked files, 51 commits, 284 Git
  blobs, 358 available Actions logs, or 114 available artifacts. The GitHub
  account name, noreply address and commit timezone appeared in Git metadata.
  No session exports were tracked; they were subsequently removed locally.
- [x] Verify that a signed in-place upgrade preserves app data. All four CI
  jobs passed on [`2c69728`][m2signed]. The AOSP emulator installed 1109,
  selected Dark mode, installed 1110 over it, and verified the saved mode and
  unchanged first install time. [Download the signed Android artifact][m2signedapk]
  and extract `fossdrop-android-1110.apk` (expires 13 January 2027). APK SHA-256:
  `8c168c0badc0e6fb45a80478f336553e27cfe9b95b653679dce6a66527697716`.
- [x] Verify signed upgrade retention with a Linux peer. [Run 80, `f326617`][retention-ci]
  passed all four jobs. AOSP paired once, received `original.txt` and installed
  universal 1159 → x86_64 1160 → universal 1160 in place. After **each**
  replacement it verified `firstInstallTime`, Dark mode, the complete original
  text through **Recently received** and a new transfer with the original
  pairing. [Signed build 1160][retention-apk] expires 14 January 2027 at
  02:05 UTC. [Evidence and sizes](android-releases.md#verified-updater-build-1160--ci-only).
  Physical phones **UNVERIFIED**.
  Earlier [run 71][upgrade-pair] and [run 72][share-image] needed the exact
  receive prompt. [Runs 73][upgrade-first]–[76][text-policy-ci] stopped reading
  the preview. [Run 77][upgrade-preview] showed the accessibility container
  covered both panels. Targeting the bottom inbox tile fixed the tap.
- [x] Verify **Ocean** alongside Dark mode, first-install time, full inbox
  preview and Linux-peer reuse after **each** signed replacement on AOSP.
  [Build 1168][appearance-apk] (1167 → x86_64 1168 → universal 1168) expires
  14 January 2027 at 02:47:18 UTC. [Build 1170][png-apk] (1169 → x86_64
  1170 → universal 1170) expires 14 January 2027 at 03:08:16 UTC. Both passed
  the updater and interruption checks. [Signed artifacts and measured sizes](android-releases.md#signed-builds-1168-and-1170--ci-only).
  Physical phones **UNVERIFIED**.
- [x] Publish owner-approved [v0.5.1 / Android build 1112][release] from
  `5e655f7` on 30 December 2026. All four jobs in [CI][release-ci] passed,
  including the signed 1111 → 1112 upgrade. The published APK matches the
  verified CI artifact; see [checksums and evidence](android-releases.md#published-v051--android-build-1112).
- [x] Verify the live anonymous release lookup and HTTPS download using the
  production Dart updater with only Android platform calls stubbed. Build 1110
  was offered 1112; equal/newer builds were not. Streaming size/SHA-256 validation
  passed and the download matched the CI APK byte-for-byte.
- [x] Run the original public 1112 updater against [build 1118's mixed assets](android-releases.md#verified-updater-build-1118--ci-only).
  All 13 list rotations selected the universal APK. The single download matched
  all 78,657,095 signed bytes by SHA-256. Missing and duplicate universal APKs
  were rejected. Local fixtures only; physical phones **UNVERIFIED**.
- [x] Owner confirmed the existing real-app download, installation and signing
  flow works. Preserve this baseline. Phone model/Android version and a separate
  retained-data result were not recorded; do not extend this confirmation to
  other phone checks.
- [x] Implement the owner-requested Android updater extension: processor-specific
  standalone APKs alongside the compatible universal APK, exact-installed-APK
  copy/literal patches with reconstructed SHA-256 validation and complete-APK
  fallback, cancellation, full/ABI/patch size reporting, and update-cache cleanup
  at cold launch, installer return and package replacement. Signing and native
  APK identity checks are retained. Eight Dart updater tests, five decoder
  fixtures and two Python producer/report tests pass locally (Android channel
  calls stubbed). A 17,232-byte patch reconstructed the saved signed 1112 APK
  from 1110 with the exact target hash; this small baseline change is not a
  forecast of future savings. Full Flutter CI/AOSP checks passed on
  [`dc3dff8`][updater-ci]; see
  [format, release procedure and tests](android-releases.md#abi-apks-patches-and-cleanup).
  This scope is app updates only; M3/M4 transfer-delta work is not started.
- [x] Verify updater build 1118 in [all four CI jobs][updater-ci]. AOSP passed
  native update-cache cleanup and invalid-APK rejection, package-replaced cleanup
  before reopening, cold-launch cleanup, and universal 1117 → x86_64 1118 →
  universal 1118 installation with saved Dark mode and first-install time intact.
  The production Dart decoder reconstructed all eight patch outputs against the
  four signed full/ABI APKs from the public 1112 and CI 1117 baselines.
  Corrupt/missing/wrong-output patch fallback and cancellation passed the Dart
  tests. [Download signed build 1118][updater-apk] (expires 13 January 2027);
  measured APK/patch sizes and checksums are in
  [the build record](android-releases.md#verified-updater-build-1118--ci-only).
- [x] Verify **Allow from this source** and installer cancellation on AOSP API 35.
  All four jobs passed in [run 64, `18327ca`][installer-ci]. Denial cleared the
  first download. Granting access retained the second verified APK for **Open
  installer**, with no third download. Cleanup refused to remove the file while
  Android held its URI. **Cancel** emptied `cache/updates` and left the installed
  version intact. The test used local HTTP fixtures and the real Android system
  UI. [See the emulator evidence](android-releases.md#aosp-installer-return-verification)
  and [signed build 1128 artifact][installer-apk] (expires 13 January 2027).
  Physical-phone checks remain **UNVERIFIED**.
  Earlier runs stopped before the first Settings check: [61][installer-first]
  after staging, [62][installer-isolated] waiting for `resumed` during an in-app
  check, and [63][installer-download] after starting the download. The passing
  test isolates the updater, resets Battery Saver after the background receipt
  assertions and starts the UI driver before FossDrop loses focus.
- [x] [Run 75, `e49765e`][patch-installer] verified the matching-key patch
  handoff on AOSP. One 14,448,295-byte private patch reconstructed the exact
  43,239,809-byte profile APK with no extra full download. Both installer
  visits protected the URI, then **Cancel** cleared the cache and left the
  installed version intact. The later preview failure preceded the signed
  upload. [Evidence](android-releases.md#aosp-patched-installer-handoff).
  Physical phones **UNVERIFIED**.
- [x] Extend the AOSP installer test with a third **Cancel** visit. Retry the
  matching-key patch with one byte damaged in transit, require exactly the
  same patch URL followed by the complete APK URL and verify the downloaded
  APK while Android holds the URI. With local HTTP fixtures and Android calls
  stubbed, 1112 → 1118 requested one 78,657,095-byte universal fallback after
  the damaged patch, without another lookup. The result matched the signed
  APK and the base and patch were unchanged. [Run 96][fallback-route-ci] and
  [docs-only run 97][legacy-docs-ci] stopped before the first installer visit.
  [Run 98][qr-recovery-job] verified all three real installer visits: retained
  APK, patch alone, then the damaged patch and exactly one verified
  43,239,809-byte fallback without a new lookup. Each protected the URI until
  **Cancel**, emptied the cache and kept the installed version. The separate
  damaged 29,798,903-byte x86_64 fallback was rejected. [Evidence](android-releases.md#signed-build-1196--ci-only).
  Physical phones **UNVERIFIED**.
- [x] Distinguish the three installer visits in live AOSP logs. The driver
  records completed steps only after the emulator handshake. Flutter reports
  the protected URI, cache cleanup and request counts per route. All 15 local
  driver tests passed, including **Cancel**-only taps for all three routes.
  Local socket tests with mocked Android completed all 11 updater steps and
  rejected an out-of-order cancellation before the tap.
  [Run 100][run100-job] completed all 11 live AOSP stages in order.
  [Run 100][run100-ci] and [docs-only run 101][run101-ci] passed all four
  jobs. Physical phones **UNVERIFIED**.
- [x] Verify installed-base delta updates on AOSP API 35. [Run 66, `a08598e`][delta-ci]
  passed all four jobs. The app selected the x86_64 patch by its installed APK
  hash, reconstructed the [signed build 1132 APK][delta-apk] in a separate file,
  and rejected the mismatched signing key. Corruption downloaded the complete
  selected ABI; cancellation removed staging without fallback. The installed
  APK hash was unchanged. [Evidence and byte counts](android-releases.md#aosp-installed-apk-delta-verification).
  Physical phones **UNVERIFIED**.
- [x] Verify the update screen in [run 67, `dc8570a`][update-ui-ci] (all four
  jobs passed). AOSP checked manual lookup, all displayed APK and patch sizes,
  and the complete x86_64 fallback. **Cancel update** during the paused fallback
  removed the partially written file without opening the installer. [Signed
  build 1134][update-ui-apk] expires 13 January 2027. Physical phones **UNVERIFIED**.
- [x] Verify automatic cleanup after interrupting a real download on AOSP.
  [Runs 78][interrupt-first] and [79][sort-reopen] saw no recreation events.
  [Run 80][retention-job] resumed the task after a distinct font-weight change.
  The same 64 KiB partial matched SHA-256 before and after activity recreation
  in the same process and after force-stop. A new process cleared it on launch
  without an explicit cleanup request. Package replacement before reopening
  and ordinary cold-launch cleanup passed too. [Emulator evidence](android-releases.md#verified-updater-build-1160--ci-only).
  Physical phones **UNVERIFIED**.
- [x] Extend the updater test to reject a bad patch followed by a complete
  APK with the correct byte count but a damaged final byte. Local Dart checks
  with signed 1112 → 1118 fixtures and stubbed Android calls passed for all
  four APKs: rejection emptied staging, the base hash stayed intact and a
  retry with the unmodified fallback matched the signed target.
  [Run 88, `06748ec`][fallback-ci] passed all four jobs. After cancellation,
  [AOSP][fallback-job] retried without a new lookup and rejected the damaged
  29,798,903-byte x86_64 fallback. The cache was empty, the installed APK hash
  unchanged and **Download and install** enabled. [Signed build 1176][fallback-apk]
  expires 14 January 2027 at 03:59:00 UTC. [Evidence](android-releases.md#aosp-rejection-of-a-damaged-complete-apk).
  Physical phones **UNVERIFIED**.
- [x] Verify mid-stream network failure during both patch and fallback.
  [Run 99, `b7c28fe`][stream-ci] passed all four jobs, including all ten
  Flutter updater tests on Android, Linux and Windows. [AOSP][stream-job]
  repeated run 98's QR recovery, three installer cancellations, cleanup and
  signed data retention. [Signed build 1198][stream-apk] expires
  14 January 2027 at 05:43:32 UTC. [Evidence](android-releases.md#signed-build-1198--ci-only).
  With local [signed 1112 → 1118 fixtures](android-releases.md#verified-updater-build-1118--ci-only),
  all four targets left empty staging on failure. Cancellation skipped fallback;
  retrying the interrupted offer without another lookup recovered the exact
  signed APK. Android calls were stubbed; physical phones **UNVERIFIED**.
- [x] Add two AOSP checks for leaving a verified APK at **Open installer**.
  After granting source permission, verify the staged SHA-256, then use
  **Cancel update** or Android **Back**. Require empty staging in the same
  process with unchanged version and first-install time. A local probe with
  simulated UI and Android calls exercised both cleanup paths with the signed
  29,798,903-byte x86_64 build 1198. The driver rejected a wrong digest and
  a process restart. [Run 102][run102-ci] passed all four jobs.
  [AOSP][run102-job] verified both exits after the live interruption with
  the 43,239,809-byte fixture. [Signed build 1204][run102-apk] expires
  14 January 2027 at 06:30:55 UTC. [Cleanup and upgrade evidence](android-releases.md#signed-build-1204--ci-only).
  Physical phones **UNVERIFIED**.
- [x] [Run 98][qr-recovery-job] verified that Android's native identity check
  rejected a valid matching-key APK with a wrong digest and, separately, the
  wrong newer version. Each staged copy was deleted before Settings without
  Dart cleanup. Physical phones **UNVERIFIED**.
- [x] Exercise a second update with universal and standalone bases sharing a
  version code. All nine local Dart updater tests passed with stubbed Android
  calls. The Python producer generated seven patches from four synthetic APKs;
  each exact base selected only its matching patch and reproduced the target
  bytes. An ARMv7 base with ARM64 preferred requested only the complete ARM64
  APK. [Run 94][qr-viewport-ci] and [run 95][text-retention-ci] passed this
  Flutter test on all three platforms and [reconstructed the signed targets](android-releases.md#subsequent-updates-from-universal-and-standalone-apks).
  Physical phones **UNVERIFIED**.
- [x] Independently verify all four signed [build 1172 APKs][export-apk] and
  all 12 asset hashes. With seven local 1118 → 1172 test patches, cancelling
  during reconstruction cleared 1,097,728 bytes of partial output each time
  without fallback. Retrying each patch matched the signed target and left
  the base intact. [Setup and hashes](android-releases.md#signed-build-1172--ci-only).
  Android calls were stubbed; physical phones **UNVERIFIED**.
- [ ] Verify the new updater cleanup, ABI selection and patch/fallback paths on
  physical phones using the [new updater checklist](android-releases.md#new-updater-verification-checklist).
  **UNVERIFIED**. The owner’s existing-updater confirmation does not cover them.
- [ ] Run the M2 physical-phone checklist. **UNVERIFIED**.

### M2 physical-phone checklist

1. On Android, open **Files** below **Send**. Try **Add location** without
   all-files access. On Android 11+, also try **Internal storage**, first
   declining access, then allowing it in Settings. Check both after restart.
2. In a test folder with a subfolder, use **⋮** on a disposable file. Copy it
   to the subfolder. Try the same copy again and confirm the existing file
   remains intact. Rename the copy and move it back. Compare the bytes with
   the original. Cancel **Delete**, then confirm it for the copy only.
3. Check search, favourites, recents, preview and multi-select. In both storage
   modes, use **Sort by** on files of different sizes and last-modified dates;
   reopen Files and restart the app to check that the choice is remembered.
   Send to a paired phone. Try an image from Android's share sheet and text
   from FossDrop. Turn **Auto-accept shared text** off and try again after
   restarting. Decline an image offer and accept another with the receiver away.
4. Test direct file QR offline with two unpaired phones using the
   [camera checklist](qr-benchmark.md). Record phone models, Android versions,
   permission choices, results and failures, including outstanding M1 checks.
5. Open **Appearance** next to **Send**. Try Light and Dark with a different
   colour theme, check the Files screen and a receive prompt, then restart to
   check both choices persisted. Switch to System and change Android's theme.
6. Turn on **Background receiving** and confirm the ongoing notification is
   visible. Under **Ongoing notification**, disable its category if the phone
   allows it and verify an incoming-file alert still arrives. Re-enable the
   ongoing category. Open **Unrestricted battery** and check that both declining
   and granting the exemption leave the receiver usable.
7. Install signed build 1110, then use the app to update to public build 1112.
   Follow the [update test steps](android-releases.md#published-v051--android-build-1112)
   on a phone and verify saved app data. Do not start with a newer build.
8. With only disposable test receipts in the inbox, cancel **Save a copy** and
   check that the original is still available. Save to a new file, clear the
   private inbox and compare the saved file's SHA-256 with the sender's.

## M3: Shared transfer format

Use the feasibility report when planning M3. No copy is tracked in this
repository yet; locate it before choosing the format or migration strategy.

- [ ] Versioned manifest with file size, whole-file SHA-256, chunk boundaries
  and per-chunk hashes.
- [ ] Shared resume across LAN, Wi-Fi Direct and QR.
- [ ] Automatic zstd: sample first; skip if the saving is under 10% or if it is
  slower; cap decompressed size and interoperate with older versions.

## M4: Wi-Fi Direct and delta

- [x] Baseline Android Wi-Fi Direct discovery, group formation and LAN/manual
  routing exist. Actual Wi-Fi Direct transfer is **UNVERIFIED** on phones.
- [ ] Offer Wi-Fi Direct via QR, handle permissions and fall back when needed.
- [ ] Delta updates using fixed chunks; verify reconstructed results.

## M5: Colour QR — experimental, off by default

- [x] Baseline opt-in black-and-white and eight-colour QR carousel exists.
  Synthetic frames reconstruct; performance and reliability are **UNVERIFIED**.
- [ ] Evaluate libcimbar and Wirehair and re-check their licences before reuse.
  Use fountain codes.
- [ ] Support black-and-white, four and eight colours in the new design.
- [ ] Exchange screen/camera capabilities using a small receiver QR. Tune by
  verified KB/s rather than device model lists.
- [ ] Add optional feedback by screen code or sound and manual faster/slower
  controls. Keep one-way transfer working.
- [ ] Add full-screen display, high brightness, locked focus and exposure, and
  multithreaded decoding.
- [ ] Show speed and time remaining; warn about flashing.
- [ ] Add optional **Calibrate** for two phones on LAN or Wi-Fi Direct. Test
  at normal holding distance and lighting; send all test payload bytes by QR
  and use Wi-Fi only for coordination, settings and results. Tune colour mode,
  QR density, display frame rate, error correction and camera capture
  resolution. Account for decoding speed and rank by completion reliability
  and verified KB/s. See the [calibration benchmark plan](qr-benchmark.md#optional-two-phone-calibration).
- [ ] Save local directional profiles for each peer (this phone sends / this
  phone receives). Allow manual profile selection offline with a slightly more
  conservative preset, recalibration and deletion. Suggest recalibration when
  success drops or the camera, screen or QR format changes.
- [ ] Offer **Safe mode** when scanning stalls. Switch to more readable
  frames without restarting the transfer or discarding verified progress.
  Keep ordinary QR sending and receiving usable without a profile, calibration
  or network connection. Physical-phone calibration and fallback: **UNVERIFIED**.

## M6: Research only — report before building

- [ ] Research two simultaneous codes, front-camera two-way feedback and
  reducing density only in glare-affected areas.
- [ ] Research NFC tap-to-pair.

## M7: Owner approval required before work starts

- [ ] Send later: queue until the device appears.
- [ ] QR broadcast: one screen, several scanners.
- [ ] Group swarm: approved receivers share verified chunks with each other.

[baseline]: https://github.com/Skyspeedy/Fossdrop/actions/runs/52203382457
[batch]: https://github.com/Skyspeedy/Fossdrop/actions/runs/52206850750
[qr]: https://github.com/Skyspeedy/Fossdrop/actions/runs/52210965300
[preview]: https://github.com/Skyspeedy/Fossdrop/actions/runs/52237193808
[m1]: https://github.com/Skyspeedy/Fossdrop/actions/runs/52275789644
[apk]: https://github.com/Skyspeedy/Fossdrop/actions/runs/52275789644/artifacts/18042546975
[files]: https://github.com/Skyspeedy/Fossdrop/actions/runs/52322162545
[m2]: https://github.com/Skyspeedy/Fossdrop/actions/runs/52349062151
[m2apk]: https://github.com/Skyspeedy/Fossdrop/actions/runs/52349062151/artifacts/18072612731
[m2final]: https://github.com/Skyspeedy/Fossdrop/actions/runs/52411366433
[m2finalapk]: https://github.com/Skyspeedy/Fossdrop/actions/runs/52411366433/artifacts/18099662181
[signer-ci]: https://github.com/Skyspeedy/Fossdrop/actions/runs/52645355255
[m2signed]: https://github.com/Skyspeedy/Fossdrop/actions/runs/52653289123
[m2signedapk]: https://github.com/Skyspeedy/Fossdrop/actions/runs/52653289123/artifacts/18200163488
[release]: https://github.com/Skyspeedy/Fossdrop/releases/tag/v0.5.1
[release-ci]: https://github.com/Skyspeedy/Fossdrop/actions/runs/52662576162
[updater-ci]: https://github.com/Skyspeedy/Fossdrop/actions/runs/52746506206
[updater-apk]: https://github.com/Skyspeedy/Fossdrop/actions/runs/52746506206/artifacts/18240606934
[installer-first]: https://github.com/Skyspeedy/Fossdrop/actions/runs/52760788080
[installer-isolated]: https://github.com/Skyspeedy/Fossdrop/actions/runs/52771377153
[installer-download]: https://github.com/Skyspeedy/Fossdrop/actions/runs/52776032128
[installer-ci]: https://github.com/Skyspeedy/Fossdrop/actions/runs/52782819329
[installer-apk]: https://github.com/Skyspeedy/Fossdrop/actions/runs/52782819329/artifacts/18255011838
[delta-ci]: https://github.com/Skyspeedy/Fossdrop/actions/runs/52796887415
[delta-apk]: https://github.com/Skyspeedy/Fossdrop/actions/runs/52796887415/artifacts/18261647349
[update-ui-ci]: https://github.com/Skyspeedy/Fossdrop/actions/runs/52798186320
[update-ui-apk]: https://github.com/Skyspeedy/Fossdrop/actions/runs/52798186320/artifacts/18262325613
[picker-batch]: https://github.com/Skyspeedy/Fossdrop/actions/runs/52799722378
[picker-batch-apk]: https://github.com/Skyspeedy/Fossdrop/actions/runs/52799722378/artifacts/18262581913
[storage-ci]: https://github.com/Skyspeedy/Fossdrop/actions/runs/52801957422
[storage-apk]: https://github.com/Skyspeedy/Fossdrop/actions/runs/52801957422/artifacts/18263153700
[upgrade-pair]: https://github.com/Skyspeedy/Fossdrop/actions/runs/52807222054/job/163459486323
[share-image]: https://github.com/Skyspeedy/Fossdrop/actions/runs/52808720103/job/163464627817
[upgrade-first]: https://github.com/Skyspeedy/Fossdrop/actions/runs/52868856978/job/163668889721
[notification-ci]: https://github.com/Skyspeedy/Fossdrop/actions/runs/52869186516/job/163670008083
[patch-installer]: https://github.com/Skyspeedy/Fossdrop/actions/runs/52870246448/job/163673602753
[text-policy-ci]: https://github.com/Skyspeedy/Fossdrop/actions/runs/52870724411
[upgrade-preview]: https://github.com/Skyspeedy/Fossdrop/actions/runs/52873402357/job/163684200404
[interrupt-first]: https://github.com/Skyspeedy/Fossdrop/actions/runs/52873775528/job/163685442571
[sort-reopen]: https://github.com/Skyspeedy/Fossdrop/actions/runs/52876758615/job/163695367030
[retention-ci]: https://github.com/Skyspeedy/Fossdrop/actions/runs/52880762091
[retention-job]: https://github.com/Skyspeedy/Fossdrop/actions/runs/52880762091/job/163708624085
[retention-apk]: https://github.com/Skyspeedy/Fossdrop/actions/runs/52880762091/artifacts/18296420885
[appearance-first]: https://github.com/Skyspeedy/Fossdrop/actions/runs/52882064199
[receiver-first]: https://github.com/Skyspeedy/Fossdrop/actions/runs/52884066990
[appearance-ci]: https://github.com/Skyspeedy/Fossdrop/actions/runs/52886482987
[appearance-job]: https://github.com/Skyspeedy/Fossdrop/actions/runs/52886482987/job/163727829554
[appearance-apk]: https://github.com/Skyspeedy/Fossdrop/actions/runs/52886482987/artifacts/18298307287
[png-ci]: https://github.com/Skyspeedy/Fossdrop/actions/runs/52888590607
[png-job]: https://github.com/Skyspeedy/Fossdrop/actions/runs/52888590607/job/163734806697
[png-apk]: https://github.com/Skyspeedy/Fossdrop/actions/runs/52888590607/artifacts/18300026225
[export-ci]: https://github.com/Skyspeedy/Fossdrop/actions/runs/52894478745
[export-job]: https://github.com/Skyspeedy/Fossdrop/actions/runs/52894478745/job/163754214065
[export-apk]: https://github.com/Skyspeedy/Fossdrop/actions/runs/52894478745/artifacts/18301078251
[fallback-ci]: https://github.com/Skyspeedy/Fossdrop/actions/runs/52895432590
[fallback-job]: https://github.com/Skyspeedy/Fossdrop/actions/runs/52895432590/job/163757339294
[fallback-apk]: https://github.com/Skyspeedy/Fossdrop/actions/runs/52895432590/artifacts/18302690325
[qr-display-first]: https://github.com/Skyspeedy/Fossdrop/actions/runs/52896277651
[abi-selection-first]: https://github.com/Skyspeedy/Fossdrop/actions/runs/52897016595
[batch-retry-first]: https://github.com/Skyspeedy/Fossdrop/actions/runs/52897592893
[qr-display-docs]: https://github.com/Skyspeedy/Fossdrop/actions/runs/52898656954
[native-identity-first]: https://github.com/Skyspeedy/Fossdrop/actions/runs/52899581446
[qr-viewport-ci]: https://github.com/Skyspeedy/Fossdrop/actions/runs/52900626854
[qr-viewport-job]: https://github.com/Skyspeedy/Fossdrop/actions/runs/52900626854/job/163774267415
[text-retention-ci]: https://github.com/Skyspeedy/Fossdrop/actions/runs/52901167775
[text-retention-job]: https://github.com/Skyspeedy/Fossdrop/actions/runs/52901167775/job/163776032462
[fallback-route-ci]: https://github.com/Skyspeedy/Fossdrop/actions/runs/52903836316
[fallback-route-job]: https://github.com/Skyspeedy/Fossdrop/actions/runs/52903836316/job/163784759006
[legacy-docs-ci]: https://github.com/Skyspeedy/Fossdrop/actions/runs/52904522969
[legacy-docs-job]: https://github.com/Skyspeedy/Fossdrop/actions/runs/52904522969/job/163787018122
[qr-recovery-ci]: https://github.com/Skyspeedy/Fossdrop/actions/runs/52905888985
[qr-recovery-job]: https://github.com/Skyspeedy/Fossdrop/actions/runs/52905888985/job/163791475013
[qr-recovery-apk]: https://github.com/Skyspeedy/Fossdrop/actions/runs/52905888985/artifacts/18305927971
[stream-ci]: https://github.com/Skyspeedy/Fossdrop/actions/runs/52907714068
[stream-job]: https://github.com/Skyspeedy/Fossdrop/actions/runs/52907714068/job/163797442030
[stream-apk]: https://github.com/Skyspeedy/Fossdrop/actions/runs/52907714068/artifacts/18307497815
[run100-ci]: https://github.com/Skyspeedy/Fossdrop/actions/runs/52909625893
[run100-job]: https://github.com/Skyspeedy/Fossdrop/actions/runs/52909625893/job/163803660411
[run101-ci]: https://github.com/Skyspeedy/Fossdrop/actions/runs/52911208126
[run102-ci]: https://github.com/Skyspeedy/Fossdrop/actions/runs/52913483999
[run102-job]: https://github.com/Skyspeedy/Fossdrop/actions/runs/52913483999/job/163816265422
[run102-apk]: https://github.com/Skyspeedy/Fossdrop/actions/runs/52913483999/artifacts/18309458430
