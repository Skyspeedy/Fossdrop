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

On a phone, install the older signed APK first. Once a newer stable release is
available, open **App updates → Check for updates → Download and install**.
Allow installs from FossDrop if prompted, return and select **Open installer**,
then confirm in Android. Reopen the app and verify an existing preference,
paired contact or received file is still present. Physical-phone and live
installer checks are **UNVERIFIED**.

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

Android installer handoff, confirmation and update via the real app UI remain
**UNVERIFIED**. For that test, install signed build 1110 from the [earlier CI
artifact][update-baseline] first, then follow the steps above. The baseline
artifact expires on 13 January 2027; do not use a disposable-key debug APK.
Physical-phone testing remains outstanding.

[release]: https://github.com/Skyspeedy/Fossdrop/releases/tag/v0.5.1
[release-apk]: https://github.com/Skyspeedy/Fossdrop/releases/download/v0.5.1/fossdrop-android-1112.apk
[release-ci]: https://github.com/Skyspeedy/Fossdrop/actions/runs/52662576162
[update-baseline]: https://github.com/Skyspeedy/Fossdrop/actions/runs/52653289123/artifacts/18200163488
