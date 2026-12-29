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

Use the `fossdrop-android-<version-code>.apk` from a successful private CI run’s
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
release checks are **UNVERIFIED**.
