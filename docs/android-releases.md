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
while retaining the saved appearance and first-install time.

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
   granted and verify **Open installer** still works.
4. Interrupt/kill during a download and reopen without visiting App updates;
   verify cleanup. After a successful update, verify no update APK remains.
5. Use automated fixtures for corrupt/missing/wrong-base/wrong-target patches;
   verify complete-APK fallback and no fallback after cancellation. Do not
   weaken HTTPS, digest or signing checks to induce a failure on a phone.

Physical-phone checks for these additions are **UNVERIFIED**.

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
