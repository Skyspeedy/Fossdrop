# FossDrop

Private sharing between paired Android, Windows and Linux devices. Apache-2.0.

## Build check · 0.0.1

This first checkpoint is an empty Flutter application. Launching it should show
a teal drop, the configured name and **Build check · 0.0.1**. It has no sharing
or discovery features. A successful compile is separate from an on-device test.

1. Sign in to GitHub and open [Build apps](https://github.com/Skyspeedy/Fossdrop/actions/workflows/build.yml).
2. Open a successful run. Under **Artifacts**, download `android-<number>` or
   `windows-<number>` and extract the ZIP.
3. **Android:** install `app-debug.apk` from the extracted folder. Allow the
   installer if prompted. CI uses a fresh debug key. Later builds may require
   uninstalling the previous APK, which erases that installation's local data.
4. **Windows x64:** keep the entire extracted folder together and run
   `fossdrop.exe`. This is a portable app. There is no installer or code-signing
   certificate in this build.

CI keeps artifacts for 14 days. Test releases are published after phase approval.

## Local build

Use Flutter 3.50.4, Python 3.10+ and the Android SDK/JDK 17, or Visual Studio
with Desktop development with C++ on Windows. Run `flutter doctor` first.
From the repository root, choose one target:

```sh
python tool/prepare.py android
flutter pub get
flutter analyze
flutter test
flutter build apk --debug
```

For Windows use `python tool/prepare.py windows` and `flutter build windows --release`.
Linux is a planned target. The application display name lives in `app_name.txt`;
edit it and rerun preparation to rename the installed app and window. Package
identifiers and executable names are stable. The generated platform directories
are disposable; make host changes in `tool/prepare.py` or its source templates.

## GitHub from Termux

Install `git` and `gh` with `pkg install git gh`. Run
`gh auth login --hostname github.com --git-protocol https --web --scopes workflow`.
Enter the device code on <https://github.com/login/device> in your own browser.
Authorize GitHub CLI, then run `gh auth setup-git` and `gh auth status`.
Keep authorization codes, credentials and signing keys out of chat and Git.
