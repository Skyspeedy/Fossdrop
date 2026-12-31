# Android release signing and updates

CI signs the APK with the `fossdrop` alias in the persistent PKCS#12 keystore.
The GitHub Actions secrets are `ANDROID_RELEASE_KEYSTORE` (base64 of the binary
keystore) and `ANDROID_RELEASE_PASSWORD`. The certificate SHA-256 fingerprint
is `A7:C9:10:C3:A4:AB:7D:8F:00:7D:37:DC:77:F9:B1:DD:78:0B:0E:C6:E1:E2:9A:3A:31:C2:D4:E6:69:49:94:0E`.

## Back up and restore

The original files are `~/.config/fossdrop/android/release.p12` and
`~/.config/fossdrop/android/password`. Back up the keystore to encrypted offline
storage and save the password separately in a password manager. Keep a second
encrypted copy on a different device. GitHub’s secret values cannot be recovered
from its settings page. Losing the key can prevent users from installing later
updates over their existing app.

Test that a restored copy opens and shows the fingerprint above. On Linux or
Termux, with the restored files in the original paths:

```sh
signing="$HOME/.config/fossdrop/android"
keytool -list -keystore "$signing/release.p12" -storetype PKCS12 \
  -storepass:file "$signing/password" -alias fossdrop
```

If the CI secrets need to be restored, run from the repository:

```sh
signing="$HOME/.config/fossdrop/android"
base64 -w0 "$signing/release.p12" | gh secret set ANDROID_RELEASE_KEYSTORE
tr -d '\n' < "$signing/password" | gh secret set ANDROID_RELEASE_PASSWORD
```

## Release procedure (requires owner approval)

Use the `fossdrop-android-<version-code>.apk` from a successful CI run’s
`android-<run-number>` artifact. Its version code must exceed the last published
APK. CI checks the certificate and tests replacing a signed build with the next
one on AOSP, including whether a saved appearance setting survives. Once
distribution is approved and releases are publicly readable,
attach the raw APK unchanged to the stable GitHub Release and check that the
release API exposes the asset’s `sha256:` digest. The updater uses the latest
stable release, expects one matching APK, and compares its Android version code
with the installed package. Build artifacts and draft releases do not count.
Keep the universal APK even when publishing ABI APKs and patches, so existing
updaters can still find exactly one `fossdrop-android-<version-code>.apk`.

On a phone, install the older signed APK first. Once a newer stable release is
available, open **App updates → Check for updates → Download and install**.
Allow installs from FossDrop if prompted, return and select **Open installer**,
then confirm in Android. Reopen the app and verify an existing preference,
paired contact or received file is still present. The owner confirmed the
existing in-app download, installation and signing work. Device details and a
physical-phone retained-data result were not recorded; the new cleanup, ABI
selection and delta paths below remain **UNVERIFIED** on physical phones.

## ABI APKs, patches and cleanup

The Android CI artifact now includes:

- `fossdrop-android-<code>.apk`: the complete universal APK (legacy naming).
- `fossdrop-android-<code>-<abi>.apk`: a complete standalone APK for
  `arm64-v8a`, `armeabi-v7a` or `x86_64`, not a multi-file Android split install.
- Optional `fossdrop-android-<from>-<to>-<abi-or-universal>-<base-sha256>.fdpatch`
  files. CI uses the preceding signed CI build and the latest public release
  as baselines; unavailable public baselines do not prevent full-APK builds.
  Patches at least as large as the selected complete APK are omitted.
- `download-sizes.json`: exact byte counts and SHA-256 values for every APK and
  patch, including each patch’s base and target hashes. The Actions summary
  also reports bytes and MiB. Copy these measured sizes into approved release
  notes; savings vary with each build and baseline.

All APK variants use the existing signing key and the **same version code**.
CI verifies package, version, certificate and native ABI contents. The AOSP
upgrade test covers universal → newer ABI → same-version universal installation
while retaining the saved appearance, first-install time, inbox text and
pairing. See [the signed upgrade results](#signed-build-1196--ci-only).

Publish all desired assets unchanged from the same successful CI artifact, only
with owner approval. Confirm GitHub exposes a `sha256:` digest for each APK and
patch. Clients use GitHub asset metadata, not the size-report JSON, to select
and verify downloads. Old clients ignore the extra assets. Build 1112 and
earlier cannot apply patches; their first update to this implementation must
still download a complete universal APK.

New clients prefer a supported ABI APK, with the universal APK as the metadata
fallback when no matching ABI asset is available. A patch is eligible only for
the installed version **and exact installed APK SHA-256**, and only when it is
smaller than the selected complete APK. The source is read from Android’s
installed `sourceDir`; the installed APK is never modified. The patch download
is checked against GitHub’s size and digest; reconstruction must match the
target APK’s advertised size and SHA-256 before the existing native package,
version and signing-certificate checks and installer handoff. A missing,
corrupted, mismatched or otherwise failing patch triggers a complete selected
APK download. Cancellation does not trigger fallback. A failed patch attempt
can therefore consume the patch bytes **plus** the complete APK’s bytes.

`FDAPK1` is a gzip-compressed, bounded copy/literal format implemented here with
Python’s standard library and Dart’s existing `crypto` dependency. It copies
matching 64 KiB chunks anchored at ZIP entry boundaries, and includes literal
bytes for changed regions. The header binds source and target sizes/hashes;
the decoder caps APKs at 256 MiB, instructions at 65,536, each instruction at
256 KiB and decompressed data at target size + 1 MiB. This is only an Android
app-update format, not approval or implementation of the M3/M4 transfer format.

Downloaded APKs, patches and partial files live only in `cache/updates`.
Explicit download cancellation/failure removes staging files. Android installer
return removes the cached APK on cancel/failure; successful replacement uses
`MY_PACKAGE_REPLACED`. A cold launch clears any leftovers even without opening
**App updates**. Activity recreation does not clear a download in progress.
Cleanup must not remove an APK while Android’s installer is reading its URI,
or after granting unknown-source permission before **Open installer**. Leaving
the update page cancels the pending update unless Android still owns that URI.

### New updater verification checklist

1. Install an older signed build containing the new updater. Publish nothing
   merely to run this check; wait for an approved newer stable release with
   matching ABI and optional patch assets.
2. Check the displayed universal, ABI, selected patch and fallback sizes. Apply
   an eligible patch, confirm Android’s install, and verify retained app data.
3. Cancel a download and Android’s installer separately; check the update cache
   is empty. Decline unknown-source permission, then repeat with permission
   granted. At **Open installer**, try **Cancel update** and leaving **App
   updates** with Back on separate attempts. Both should clear the retained
   APK. Verify **Open installer** reuses the file on a third attempt. Turn
   **Allow from this source** off before each attempt to get the Settings prompt.
4. Interrupt/kill during a download and reopen without visiting App updates;
   verify cleanup. After a successful update, verify no update APK remains.
5. Use automated fixtures for corrupt/missing/wrong-base/wrong-target patches;
   verify complete-APK fallback and no fallback after cancellation. Do not
   weaken HTTPS, digest or signing checks to induce a failure on a phone.

Physical-phone checks for these additions are **UNVERIFIED**.

### Subsequent updates from universal and standalone APKs

In [run 94][qr-viewport-ci] (`83b96ee`) and [run 95][text-retention-ci]
(`27318d6`), Android, Linux and Windows passed the Flutter selection test.
The Python producer made seven patches from four synthetic APKs sharing a
version code. For each route the updater requested metadata and only the
patch matching the installed bytes and preferred ABI. The output matched the
target and the base was unchanged. With ARMv7 installed but ARM64 preferred,
there was no matching ARM64 patch, so it fetched just the complete ARM64 APK.

The Android jobs for [1188][qr-viewport-job], [1190][text-retention-job],
[1192][fallback-route-job] and [1194][legacy-docs-job] verified signing and
reconstructed all four real APKs from both public 1112 and the preceding CI
build. AOSP verified **Save a copy** and private inbox cleanup, then stopped
at the monochrome QR display before Home. None reached the installer, restart
or signed replacement checks. No signed artifact was uploaded.

In particular, [run 96][fallback-route-ci] and [docs-only run 97][legacy-docs-ci]
included the third installer visit for a damaged patch. The **Cancel** logged
before emulator startup came from the mocked host test. AOSP never received
the first updater fixture. The three handoffs, damaged complete APK rejection
and signed shared-text opt-out therefore have no result from these runs.
Physical phones and real cameras **UNVERIFIED**.

## AOSP installed-APK delta verification

All four jobs passed in [run 66][delta-ci] (`a08598e`, 30 December 2026).
The [Android job][delta-job] used local HTTP fixtures and Android's real
installed version, supported ABIs and `sourceDir` on AOSP API 35. The host
created a private test patch from the Flutter integration APK (code 7) to the
signed x86_64 CI target. This patch was outside the artifact directory.

- With all four APK variants advertised, the app requested only the 12,294,302-byte
  test patch. Its separate output matched the 29,798,907-byte x86_64 APK's
  SHA-256. The complete universal APK was 78,657,095 bytes.
- The installed test app used the disposable debug key. Native identity checks
  rejected the release-key APK and left an empty update cache. The separate
  matching-key installer test tapped **Cancel** and verified cleanup.
- A damaged patch triggered exactly one complete x86_64 download, with the
  same verified output. Cancelling a patch left no partial files and made no
  complete-APK request. The installed APK's SHA-256 still matched the base.
- Package replacement and cold-launch cleanup passed. The release-key upgrade
  test installed universal 1131 → x86_64 1132 → universal 1132 in place and
  retained both Dark mode and `firstInstallTime`.

[Download signed build 1132 (`android-66`)][delta-apk] (GitHub sign-in required;
expires 13 January 2027 at 17:13 UTC). Choose one matching standalone APK or
`fossdrop-android-1132.apk` for the universal variant. The `download-sizes.json`
in the ZIP describes the distributed patches from builds 1112 and 1131. The
private test patch size above does not predict savings from either baseline.
See the [phone checklist](#new-updater-verification-checklist); physical phones
remain **UNVERIFIED**.

### AOSP size display and fallback cancellation

[Run 67][update-ui-ci] (`dc8570a`) passed all four jobs. The [Android test][update-ui-job]
verified that opening **App updates** made no request. **Check for updates**
requested metadata only. Before downloading, the page showed every size in MiB
and bytes: universal 78,657,091; ARM64 28,013,052; ARMv7 23,293,038; x86_64
29,798,903; and the private test patch 12,294,291. It selected the patch and
showed the complete x86_64 APK as fallback.

The fixture corrupted the patch, then paused the complete download after its
first 64 KiB. With a partial file on disk, the test tapped **Cancel update**,
checked the removal message, verified no further requests and found the cache
empty. Installer cancellation, signer rejection and upgrade retention also
passed for this run. [Signed build 1134 (`android-67`)][update-ui-apk] expires
13 January 2027 at 17:21 UTC. Physical-phone behaviour is **UNVERIFIED**.

### AOSP rejection of a damaged complete APK

[Run 88][fallback-ci] (`06748ec`, 31 December 2026) passed all four jobs.
After cancelling a partial fallback, the [AOSP API 35 test][fallback-job]
tapped **Download and install** again without another metadata lookup. The
local fixture supplied a bad patch, then all **29,798,903 bytes** of the
selected x86_64 APK with just the final byte changed. The app showed the
size/SHA-256 error, left `cache/updates` empty and kept the installed APK's
SHA-256 intact. **Download and install** was enabled, with neither **Open
installer** nor **Cancel update** shown.

The valid fallback, both installer cancellations, signer rejection, interrupted
download and package-replacement cleanup also passed. **Save a copy** retained
all 300,007 exported bytes after inbox cleanup. Universal 1175 → x86_64 1176 →
universal 1176 retained `firstInstallTime`, Dark Ocean, the full inbox text
and the original Linux pairing after each replacement. [Signed `android-88`][fallback-apk]
requires GitHub sign-in and expires **14 January 2027 at 03:59:00 UTC**.
Physical phones **UNVERIFIED**.

## AOSP installer-return verification

All four jobs passed in [CI run 64][installer-ci] for `18327ca` on 30 December
2026. The [Android job][installer-job] ran `integration_test/android_updates.dart`
on AOSP API 35, separately from the four mocked host-driver tests. The update
page, native APK identity checks, Android Settings and package installer were
real. Local HTTP responses supplied the metadata and a 43,239,809-byte x86_64
profile APK signed with the same disposable debug key as the test app.

1. Leaving **Allow from this source** off cleared the first download and
   restored **Download and install**.
2. Enabling it on the second visit retained the APK with the expected size and
   SHA-256. **Open installer** reused that file. The emulator log recorded exactly
   two fixture downloads across both visits.
3. While the installer showed **Update** and **Cancel**, native cleanup returned
   `false` and the file backing the installer URI remained available. The driver
   tapped only **Cancel**. FossDrop resumed and showed the removal message.
   The test verified an empty `cache/updates` and an unchanged installed version.

Separate AOSP checks verified APK and partial-file cleanup on package replacement
before reopening and on cold launch. CI verified the pinned release certificate,
and the signed universal 1127 → x86_64 1128 → universal 1128 in-place installs
preserved Dark mode and `firstInstallTime`.

[Download signed build 1128 (`android-64`)][installer-apk] (GitHub sign-in
required; expires 13 January 2027 at 15:53 UTC). For a phone check, extract the
matching standalone APK or `fossdrop-android-1128.apk` if unsure. Install it over
an older persistent-key build and verify saved settings and files. The public
release is still build 1112. Use the [updater checklist](#new-updater-verification-checklist)
when a newer approved stable release is available. Physical phones remain
**UNVERIFIED**.

### AOSP patched installer handoff

The [Android job in run 75][patch-installer] (`e49765e`, 31 December 2026)
passed all three Flutter integration tests on AOSP API 35. Local HTTP fixtures
targeted a newer profile APK (code 1150) signed with the integration app's
disposable debug key. Android's package checks and installer were real.

1. Denying and then granting unknown-source access produced two complete
   downloads. **Open installer** reused the second verified APK.
2. After cancelling, a second manual check offered a private patch from the
   installed integration APK (code 7). FossDrop downloaded only the 14,448,295-byte
   patch and reconstructed the 43,239,809-byte profile APK. Its size and SHA-256
   matched the original fixture when Android's installer opened.
3. On both visits, cleanup refused to remove the sole APK while the installer
   held its URI. The driver tapped only **Cancel**. Both returns emptied
   `cache/updates` and left the installed version unchanged.

The separate release-key fixture reconstructed a 29,798,903-byte x86_64 APK
from a 12,294,302-byte patch and correctly failed the signer check. Corrupt
patch fallback, cancellation and automatic cleanup also passed. The later
signed-upgrade test stopped at the inbox preview, so this run has no signed
Android artifact. Neither private patch represents public update savings.
Physical phones remain **UNVERIFIED**.

## Signed build 1204 — CI only

All four jobs passed in each run on 31 December 2026. Signed artifacts
expire on 14 January 2027. Times are UTC.

| Run | Commit | Signed artifact | Expiry |
|---|---|---|---|
| [100][run100-ci] | `869b508` | [1200][run100-apk] | 06:00:35 |
| [101][run101-ci] | `dd6aaa5` (docs only) | [1202][run101-apk] | 06:12:59 |
| [102][run102-ci] | `3bd218e` | [1204][run102-apk] | 06:30:55 |

[Run 100][run100-job] logged all 11 live AOSP stages in order. In
[run 102][run102-job], cumulative APK/patch downloads were 2/0 after the
full installer visit, 2/1 after the matching patch and 3/2 after the
damaged patch required one full fallback. Each visit protected the URI
until **Cancel**, emptied staging and preserved the installed version.

A live 64 KiB partial survived activity recreation and force-stop, then
cleared on cold launch. For each of **Cancel update** and Android **Back**
at **Open installer**, the driver checked the retained 43,239,809-byte
test APK by SHA-256 after Settings. Both exits emptied staging without
changing the process, version or first-install time. Package replacement
cleared staging before reopening. Ordinary cold launch also passed.
After process restart, direct storage access and Largest first persisted.

Universal 1203 → x86_64 1204 → universal 1204 preserved first-install time,
Dark, Ocean and the complete `original.txt` preview across both replacements.
At each stage the shared-text opt-out prompted for approval, the driver
declined and a file transfer succeeded with the original Linux pairing.
Physical phones and real cameras **UNVERIFIED**.

## Signed build 1198 — CI only

[Run 99][stream-ci] (`b7c28fe`, 31 December 2026) passed all four jobs.
[Signed `android-99`][stream-apk] expires **14 January 2027 at 05:43:32 UTC**.
Android, Linux and Windows each passed all ten Flutter updater tests. The new
`mid-stream failures respect cancellation and allow retry` test interrupted
both responses halfway through. Cancellation skipped fallback. After two
disconnects the cache was empty, and retrying the same offer fetched the
correct complete APK without another lookup. HTTP and Android calls in this
test were simulated.

The [AOSP log][stream-job] recorded real installer cancellations at 05:38:38,
05:38:56 and 05:39:05 UTC. The retained APK, private 14,448,298-byte patch and
damaged patch with one 43,239,809-byte fallback each passed URI protection and
cleanup. The separate damaged 29,798,903-byte fallback was rejected. Restart
and replacement cleanup passed. Both QR modes recovered all 513 bytes; pause
survived Home. Universal 1197 → x86_64 1198 → universal 1198 retained the full
preview, Linux pairing, first-install time, Dark and Ocean. All three stages
prompted and declined shared text with the opt-out set once, then accepted
an ordinary file from the same peer.

CI reconstructed all eight patch routes. An independent download matched the
ZIP SHA-256 `f71d389139ca77f018bb93bc99c4124a6ea0380359ff0c6c196fff369dcb38e5`,
all 12 reported asset sizes and hashes, and all four APKs' ABI contents and
pinned certificate. Physical phones and real cameras **UNVERIFIED**.

## Signed build 1196 — CI only

[Run 98][qr-recovery-ci] (`857b3b0`, 31 December 2026) passed all four jobs.
[Download signed `android-98`][qr-recovery-apk] with GitHub sign-in before
**14 January 2027 at 05:27:13 UTC**. Extract one matching standalone APK or
the universal `fossdrop-android-1196.apk`. Public v0.5.1 remains build 1112.
Physical phones and real cameras **UNVERIFIED**.

### Installer, fallback and cleanup

The [AOSP API 35 job][qr-recovery-job] used local HTTP fixtures and the real
Android installer. Before Settings, Android rejected two byte-identical copies
of a valid matching-key profile APK, one with the wrong expected SHA-256 and
one with the wrong expected version. Native code removed each staged copy.

The emulator log records exactly three installer visits, each ending with
**Cancel**. On each visit cleanup refused to remove the file backing the URI,
its size and SHA-256 matched, and returning left `cache/updates` empty and the
installed version unchanged.

1. **Complete APK:** Permission denial cleared the first download. Granting
   permission retained the second. **Open installer** reused the verified APK.
2. **Patch:** One private 14,448,297-byte patch rebuilt the 43,239,809-byte
   profile APK without another complete download.
3. **Fallback:** Retrying the same offer requested the same patch, damaged in
   transit, then exactly one complete 43,239,809-byte APK. No new lookup ran.

A separate 12,294,300-byte patch rebuilt the release-signed x86_64 APK. The
debug installation rejected the different signer. Corrupt-patch fallback,
manual lookup and displayed sizes passed. Cancelling a partial fallback cleared
staging. Retrying with a damaged final byte in the full 29,798,903-byte APK
left the cache empty, the installed hash intact and retry enabled. A live
64 KiB partial survived activity recreation and force-stop, then disappeared
on relaunch. Package replacement cleared the cache before reopening too.

### Signed upgrades and sharing

Universal 1195 → x86_64 1196 → universal 1196 used in-place replacements and
one pairing with a Linux peer. **Auto-accept shared text** was disabled only
on 1195. At all three stages the switch was off, `Shared text.txt` prompted
and was declined, and the same bytes were accepted as an ordinary text file.
After each replacement `firstInstallTime`, Dark and Ocean were unchanged and
the `original.txt` preview matched the entire text `Retained FossDrop fixture`.

Android, Linux and Windows passed subsequent-update ABI selection and batch
retry. **Cancel remaining** kept the first offer live; **Resume** waited for a
peer and only the retried 300,007 bytes arrived. On AOSP, cancelling **Save a
copy** wrote nothing; the successful export retained all bytes after inbox
cleanup. **Largest first** survived process restart. After peer removal, both
monochrome and multicolour QR display pixels yielded the same transfer ID,
filename and all 513 bytes. Pause survived Home and return.

### Distributed build 1196 sizes

Bytes in the signed artifact, separate from the private installer fixtures:

| Target | Complete APK | Patch from universal 1112 | Patch from universal 1195 |
| --- | ---: | ---: | ---: |
| Universal | 78,657,091 | 9,492,714 | 17,425 |
| ARM64 | 28,013,052 | 3,738,638 | 14,740 |
| ARMv7 | 23,293,038 | 4,030,193 | 14,609 |
| x86-64 | 29,798,903 | 3,773,220 | 14,820 |

CI reconstructed all eight signed targets. Build 1112 cannot apply patches;
1195 used the same source as 1196. An independent download matched GitHub's
ZIP SHA-256 `8fd5ba13840a705f02528eafcdd03cb4e32c0d6506ab9f3909a65a7b0607f6e9`,
all 12 asset sizes and hashes, and the expected native ABIs. Android `apksig`
verified all four APKs against the pinned certificate. Universal APK SHA-256:
`51c7c8ede12b5d395b6b5d2ae50ed1b268ce02535170eea19130444aff707bd8`.

## Signed build 1172 — CI only

[Run 86][export-ci] (`b1ab425`, 31 December 2026) passed all four jobs.
[Download `android-86`][export-apk] with GitHub sign-in before **14 January
2027, 03:57:02 UTC**. Extract the matching standalone APK or the universal
`fossdrop-android-1172.apk`. Public v0.5.1 is still 1112. Physical phones
**UNVERIFIED**.

The [AOSP API 35 job][export-job] verified:

- **Save a copy:** After background receipt under Battery Saver, cancelling
  DocumentsUI wrote nothing and left the private `auto.bin` intact. Saving to
  `000FossDropFixture/auto.bin` preserved all 300,007 bytes, including after
  clearing the private inbox. The driver removed its test export afterwards.
- **Notifications and Settings:** SystemUI Decline and Accept worked while
  paused. The incoming alert survived disabling the ongoing category after
  battery exemption denial. Restoring the category and granting the exemption
  allowed a byte-verified receipt. System light → dark → light kept Ocean.
- **Updates:** Permission denial/grant, APK reuse and both installer **Cancel**
  checks passed. The private matching-key patch (14,448,297 bytes) rebuilt the
  43,239,809-byte installer fixture without a complete download. A different
  signer was rejected. Manual sizes, corrupt-patch fallback, cancellation,
  interrupted-download cleanup and package-replacement cleanup all passed.
- **Signed replacements:** Universal 1171 → x86_64 1172 → universal 1172 kept
  `firstInstallTime`, Dark mode, Ocean and the complete `original.txt` preview.
  After each replacement a new transfer used the original Linux peer pairing.

Distributed sizes in bytes:

| Target | Complete APK | Patch from universal 1112 | Patch from universal 1171 |
| --- | ---: | ---: | ---: |
| Universal | 78,657,091 | 9,492,742 | 17,438 |
| ARM64 | 28,013,052 | 3,738,644 | 14,756 |
| ARMv7 | 23,293,038 | 4,030,214 | 14,621 |
| x86-64 | 29,798,903 | 3,773,225 | 14,831 |

CI applied all eight patches and matched the signed APKs. Build 1112 cannot
apply patches. The 1171 baseline used the same source as 1172.

An independent download matched all 12 asset sizes and hashes, the APK native
ABIs and GitHub's ZIP SHA-256
`ba8afccb70fee43d3c160ee99e9142874432e1e60f10d7056462684ff72d11da`.
Android `apksig` verified all four signatures against the pinned certificate.
Universal APK SHA-256:
`1ab0579e1499476d8cd666cc715244393c00599f759a6a4ded9445879d15847b`.

A separate local test generated seven **private** patches using signed build
1118: universal → all four targets and each standalone ABI → the same ABI.
With local HTTP fixtures and stubbed Android calls, the Dart updater selected
each exact patch and cancelled after writing 1,097,728 reconstructed bytes.
Each cancellation emptied staging without fallback. Retrying the same release
requested only the patch, matched the signed target's size and SHA-256, and
left the source unchanged. These seven patches are outside the artifact.

## Signed builds 1168 and 1170 — CI only

All four jobs passed in both runs on 31 December 2026. The signed artifacts
require GitHub sign-in. Extract one standalone APK for the device or the
universal APK. Public v0.5.1 remains build 1112. Phones **UNVERIFIED**.

| Run | AOSP in-place installs | Signed artifact | Expires (UTC) |
| --- | --- | --- | --- |
| [84, `708e7fb`][appearance-ci] | universal 1167 → x86_64 1168 → universal 1168 | [android-84][appearance-apk] | 14 January 2027, 02:47:18 |
| [85, `bc61ab1`][png-ci] | universal 1169 → x86_64 1170 → universal 1170 | [android-85][png-apk] | 14 January 2027, 03:08:16 |

The [run 84][appearance-job] and [run 85][png-job] Android jobs verified the
pinned certificate. After **each** replacement, the signed app retained Dark
mode, Ocean, `firstInstallTime` and the complete `original.txt` preview. A new
transfer from the original Linux peer succeeded without pairing again.

Both AOSP jobs also verified manual size reporting, permission denial/grant,
verified APK reuse, matching-key patch handoff, different-signer rejection,
corrupt-patch fallback and cancellation. Both installer visits used **Cancel**
and kept the APK readable until Android returned. The 64 KiB partial survived
activity recreation and force-stop, then cleared on relaunch. Separate package
replacement and cold-launch cleanup passed. **Largest first** survived restart.

Build 1170 distributed sizes, in bytes:

| Target | Complete APK | Patch from universal 1112 | Patch from universal 1169 |
| --- | ---: | ---: | ---: |
| Universal | 78,657,091 | 9,492,727 | 17,436 |
| ARM64 | 28,013,052 | 3,738,638 | 14,760 |
| ARMv7 | 23,293,038 | 4,030,202 | 14,622 |
| x86-64 | 29,798,903 | 3,773,234 | 14,832 |

CI applied all eight patches and matched the four signed APKs. An independent
download matched all 12 sizes and hashes in `download-sizes.json` and GitHub's ZIP SHA-256
`f25966749ee57af6c124e5cb403caf6e84496521fca5659d9823ce3912990173`.
Universal `fossdrop-android-1170.apk` SHA-256:
`c7742586b37e937ddfc61a29c39ed357d99f1157f7ae0108b252058a93b6dd6e`.
Build 1112 cannot apply patches itself. Build 1169 used the same source;
its small patches are not a forecast for future releases.

## Verified updater build 1160 — CI only

[Run 80][retention-ci] (`f326617`, 31 December 2026) passed Android, Linux,
Windows and native integration. [Download `android-80`][retention-apk] with
GitHub sign-in before **14 January 2027, 02:05 UTC**. Extract the matching
standalone APK, or `fossdrop-android-1160.apk` for the universal build.
The public release is still 1112. Physical phones **UNVERIFIED**.

The [AOSP API 35 test][retention-job] verified:

- **Interrupted download:** A debug-only entry point paused the updater's
  local HTTP stream halfway through 128 KiB. The same file matched the SHA-256
  of 65,536 `Z` bytes before and after activity destruction/recreation in the
  original process and after force-stop. Relaunching the same APK in a new
  process emptied `cache/updates` before any explicit cleanup request. Separate
  seeded APK, partial and patch files were also cleared on package replacement
  before reopening, and on ordinary cold launch.
- **Signed upgrade:** The signed app paired once with a Linux peer and received
  `original.txt`. Universal 1159 → x86_64 1160 → universal 1160 preserved
  `firstInstallTime` and Dark mode. After each replacement the driver opened
  **Recently received**, checked the complete text `Retained FossDrop fixture`
  and sent another file (`x86_64.txt`, then `universal.txt`) to the same pinned
  Android identity. The APK replacements used `adb install -r`.
- **Updater:** Settings denial/grant, verified APK reuse and both installer
  cancellations passed. One private 14,448,306-byte patch produced the exact
  43,239,809-byte matching-key profile APK with no complete download. Both
  installer visits protected the URI and tapped only **Cancel**. The separate
  release-key fixture was rejected for its different signer. Manual size
  reporting, corrupt-patch fallback and cancellation during fallback passed.
- **Sharing and storage:** Real SystemUI Decline and Accept worked under
  Battery Saver. After the all-files permission round trips and process
  restart, **Largest first** displayed the folder, 10 B, 1 B and 0 B in order.

Distributed sizes in bytes (separate from the private installer fixtures):

| Target | Complete APK | Patch from universal 1112 | Patch from universal 1159 |
| --- | ---: | ---: | ---: |
| Universal | 78,657,095 | 9,492,734 | 17,435 |
| ARM64 | 28,013,056 | 3,738,636 | 14,760 |
| ARMv7 | 23,293,042 | 4,030,201 | 14,624 |
| x86-64 | 29,798,907 | 3,773,226 | 14,835 |

CI verified the pinned certificate and reconstructed all eight patches.
An independent download matched GitHub's ZIP SHA-256
`59522b6162d69ba2d75fc0bc4b13ed196b0cdadb12c5e34c12529dc641f90689`
and all 12 asset sizes and hashes in `download-sizes.json`. Universal APK SHA-256:
`cedd2c87b67d63865b5be340f39d645cbd4738a14279c6500f11fb25f136f984`.
Build 1112 itself cannot apply patches. Build 1159 used the same source, so
its patch sizes do not predict typical release savings.

### AOSP interrupted download and signed upgrade checks

[Run 77][upgrade-preview] (`0b7d212`) and [run 78][interrupt-first] (`2b9b08f`)
passed all three Flutter integration tests on AOSP API 35. They verified
notification actions, installer cancellation for full and patched APKs,
different-signer rejection, corrupt-patch fallback, size display and partial
fallback cancellation. Linux, Windows and native integration passed in both.

- Run 77 also cleared seeded files on package replacement before reopening and
  on cold launch. The signed app paired with the Linux peer and received
  `original.txt`. Universal 1153 → x86_64 1154 retained `firstInstallTime`,
  Dark mode and the filename. The preview tap at the centre of `[18,74][302,592]`
  left **Recently received** visible. Neither the file contents nor reuse of
  the pairing after replacement was confirmed.
- Run 78 used a separate debug entry point to pause a local HTTP fixture
  halfway through a 128 KiB download. The real `update.part` matched the
  SHA-256 of 65,536 `Z` bytes. No activity destroy/create events were observed,
  so this run stopped before force-stop, relaunch or signed upgrades.

Neither run uploaded a signed Android artifact. Physical phones **UNVERIFIED**.

## Verified updater build 1118 — CI only

All four jobs passed in [CI run 59][updater-ci] for `dc3dff8` on 30 December
2026. [Download the signed `android-59` artifact][updater-apk] (GitHub sign-in
required; expires 13 January 2027). This is **not a published release**; the
public v0.5.1 release still contains build 1112.

Measured asset sizes, in bytes (1 MiB = 1,048,576 bytes):

| Target APK | Complete APK | MiB | Patch from universal 1112 | Patch from universal 1117 |
| --- | ---: | ---: | ---: | ---: |
| Universal | 78,657,095 | 75.01 | 9,492,699 | 17,445 |
| ARM64 (`arm64-v8a`) | 28,013,056 | 26.72 | 3,738,636 | 14,766 |
| ARMv7 (`armeabi-v7a`) | 23,293,042 | 22.21 | 4,030,194 | 14,629 |
| x86-64 (`x86_64`) | 29,798,907 | 28.42 | 3,773,199 | 14,834 |

The artifact’s `download-sizes.json` has each APK/patch SHA-256 and the exact
source and target hashes. The 1117 baseline is the same source with the previous
CI version code, so its tiny patches are **not typical release savings**.
Build 1112 cannot apply these patches itself; it needs one complete update to
obtain the new updater. Do not open or install `.fdpatch` files manually.

**Compatibility with public build 1112.** A local test ran the unmodified
Dart updater from `5e655f7` against a simulated release containing the four
signed build 1118 APKs, eight patches and `download-sizes.json`. In all 13
rotations of the asset list it selected the universal APK. One download
requested only `fossdrop-android-1118.apk` and matched its size and SHA-256
below. Equal and newer installs got no offer. Missing or duplicate universal
APKs were rejected without downloading an asset. HTTP and Android calls were
stubbed; physical phones **UNVERIFIED**.

**Interrupted network responses.** A separate local test used the current
Dart updater with 1112 as the base file and all four signed 1118 targets.
Cancelling a patch made no complete request. Without cancellation, the HTTP
fixture dropped the patch and then the selected complete APK halfway through
each response. For example, the x86_64 partials reached 1,886,599 and
14,899,453 bytes on disk. Every failure left staging empty. Retrying the same
offer with the patch still interrupted fetched one complete APK, matched its
signed size and SHA-256 and left the base intact. No second lookup was needed.
Android calls were stubbed; physical phones **UNVERIFIED**.

APK SHA-256 values:

- Universal `fossdrop-android-1118.apk`:
  `a08575c8c03ee4f71d0a6ac52b7576ce3c3bb029bf881065139d3904b71d939f`
- `fossdrop-android-1118-arm64-v8a.apk`:
  `7ecc7e938c4b622cf86635a2cfda4f33f9ceb0ed264dfbc294e4bb9e5d09420f`
- `fossdrop-android-1118-armeabi-v7a.apk`:
  `6e4fd4ea8df638b10b165899c4719a24e8b98ae069914c962dcac0fd888c584a`
- `fossdrop-android-1118-x86_64.apk`:
  `192bd884f88688d12105a2db373ac184e3602d66dd8374984bd30312969e507f`

Verification evidence:

- Flutter analysis/unit tests, Python producer/report tests, native transport
  and Android/Linux/Windows sharing integration all passed. The import warning
  from the first CI attempt was fixed without disabling any checks.
- CI verified all APKs with the existing pinned signing certificate, package
  `org.fossdrop.fossdrop`, version `0.5.1`, code `1118`, and the intended native
  ABIs. No ABI version-code offsets are added.
- The production Dart decoder reconstructed and checked all eight patch outputs
  against the signed universal/ABI APK hashes. Unit tests passed corrupt,
  missing, digest-mismatched, wrong-base and wrong-output fallback, plus no
  fallback after cancellation and partial-file cleanup.
- AOSP API 35 passed native cache cleanup and invalid-APK rejection, cleanup on
  package replacement **before reopening**, and cold-launch cleanup. The signed
  universal 1117 → x86_64 1118 → universal 1118 upgrade preserved Dark mode and
  `firstInstallTime`.
- The downloaded artifact ZIP matched GitHub’s SHA-256 digest:
  `4b1399e2adc940f6558001ea6165c856397a894038c6db1775e51905e7eb1b62`.
  Independent local checks matched all 12 APK/patch sizes and hashes, confirmed
  all four APK package/version/ABI contents, and verified each APK signature
  against the unchanged certificate using Google's Android `apksig` verifier.

Run 59 predates the [AOSP Settings and installer cancellation test](#aosp-installer-return-verification).
Its sizes and hashes above apply only to build 1118. For migration from a
disposable-key debug build, see the [install notes](../README.md#051-test-builds).

## Published v0.5.1 — Android build 1112

Published on 30 December 2026 with owner approval. The [public release][release]
contains the unchanged APK from [successful CI run 52662576162][release-ci],
commit `5e655f779bc4ebc352a30a22e96440d0ecc9584f`.

- [Download `fossdrop-android-1112.apk`][release-apk] without signing in.
- Package/version: `org.fossdrop.fossdrop`, `0.5.1`, version code `1112`.
- Size: `78,624,259` bytes.
- APK SHA-256: `6ca8153039fd0c576fa18edba51acdc72b4d76e3c29c4373e4e0458b14a38838`.
- `apksigner` verified the pinned certificate above; all three native ABIs
  are present. The release tag points to the same commit as the CI artifact.

The production Dart updater was exercised against the public endpoint on
Termux, without GitHub authentication. Only Android platform-channel calls
for the installed version and destination path were stubbed; the repository's
release lookup, HTTPS redirects and streaming download validation were unchanged.
Build 1110 was offered 1112; builds 1112 and 1113 were not offered an update.
The downloaded APK matched the CI APK byte-for-byte and passed size and SHA-256
validation. GitHub's release asset digest matched too.

The owner subsequently confirmed in-app download, installation and signing
work. The original baseline is signed build 1110 from the [earlier CI
artifact][update-baseline] (expires 13 January 2027); do not use a disposable-key
debug APK. Broader physical-phone testing and the new updater paths above
remain outstanding.

[release]: https://github.com/Skyspeedy/Fossdrop/releases/tag/v0.5.1
[release-apk]: https://github.com/Skyspeedy/Fossdrop/releases/download/v0.5.1/fossdrop-android-1112.apk
[release-ci]: https://github.com/Skyspeedy/Fossdrop/actions/runs/52662576162
[update-baseline]: https://github.com/Skyspeedy/Fossdrop/actions/runs/52653289123/artifacts/18200163488
[updater-ci]: https://github.com/Skyspeedy/Fossdrop/actions/runs/52746506206
[updater-apk]: https://github.com/Skyspeedy/Fossdrop/actions/runs/52746506206/artifacts/18240606934
[installer-ci]: https://github.com/Skyspeedy/Fossdrop/actions/runs/52782819329
[installer-job]: https://github.com/Skyspeedy/Fossdrop/actions/runs/52782819329/job/163375831504
[installer-apk]: https://github.com/Skyspeedy/Fossdrop/actions/runs/52782819329/artifacts/18255011838
[delta-ci]: https://github.com/Skyspeedy/Fossdrop/actions/runs/52796887415
[delta-job]: https://github.com/Skyspeedy/Fossdrop/actions/runs/52796887415/job/163424173532
[delta-apk]: https://github.com/Skyspeedy/Fossdrop/actions/runs/52796887415/artifacts/18261647349
[update-ui-ci]: https://github.com/Skyspeedy/Fossdrop/actions/runs/52798186320
[update-ui-job]: https://github.com/Skyspeedy/Fossdrop/actions/runs/52798186320/job/163428572703
[update-ui-apk]: https://github.com/Skyspeedy/Fossdrop/actions/runs/52798186320/artifacts/18262325613
[patch-installer]: https://github.com/Skyspeedy/Fossdrop/actions/runs/52870246448/job/163673602753
[upgrade-preview]: https://github.com/Skyspeedy/Fossdrop/actions/runs/52873402357/job/163684200404
[interrupt-first]: https://github.com/Skyspeedy/Fossdrop/actions/runs/52873775528/job/163685442571
[retention-ci]: https://github.com/Skyspeedy/Fossdrop/actions/runs/52880762091
[retention-job]: https://github.com/Skyspeedy/Fossdrop/actions/runs/52880762091/job/163708624085
[retention-apk]: https://github.com/Skyspeedy/Fossdrop/actions/runs/52880762091/artifacts/18296420885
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
[run100-apk]: https://github.com/Skyspeedy/Fossdrop/actions/runs/52909625893/artifacts/18307169052
[run101-ci]: https://github.com/Skyspeedy/Fossdrop/actions/runs/52911208126
[run101-apk]: https://github.com/Skyspeedy/Fossdrop/actions/runs/52911208126/artifacts/18308955963
[run102-ci]: https://github.com/Skyspeedy/Fossdrop/actions/runs/52913483999
[run102-job]: https://github.com/Skyspeedy/Fossdrop/actions/runs/52913483999/job/163816265422
[run102-apk]: https://github.com/Skyspeedy/Fossdrop/actions/runs/52913483999/artifacts/18309458430
