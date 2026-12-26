"""Generate disposable Flutter platform hosts for the selected build target."""
import argparse
from pathlib import Path
import re
import shutil
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
APP_NAME = (ROOT / 'app_name.txt').read_text(encoding='utf-8').strip()
if not re.fullmatch(r'[A-Za-z][A-Za-z0-9 -]{0,39}', APP_NAME):
    raise ValueError('Choose a display name of 1–40 letters, digits, spaces or hyphens')


def replace(path, old, new):
    text = path.read_text(encoding='utf-8')
    if old not in text:
        raise ValueError(f'Unexpected Flutter template: missing {old!r} in {path.name}')
    path.write_text(text.replace(old, new), encoding='utf-8')


def android_host(host):
    overlay = ROOT / 'platform/android'
    main = host / 'app/src/main'
    replace(main / 'AndroidManifest.xml', '<application', '''<uses-permission android:name="android.permission.INTERNET" />
    <uses-permission android:name="android.permission.ACCESS_NETWORK_STATE" />
    <uses-permission android:name="android.permission.ACCESS_WIFI_STATE" />
    <uses-permission android:name="android.permission.CHANGE_WIFI_MULTICAST_STATE" />
    <uses-permission android:name="android.permission.CAMERA" />
    <uses-feature android:name="android.hardware.camera" android:required="false" />
    <application android:allowBackup="false" android:fullBackupContent="false" android:usesCleartextTraffic="false"''')
    replace(main / 'AndroidManifest.xml', '@mipmap/ic_launcher', '@drawable/launcher')
    replace(main / 'AndroidManifest.xml', '</activity>', '''    <intent-filter>
                <action android:name="android.intent.action.SEND" />
                <category android:name="android.intent.category.DEFAULT" />
                <data android:mimeType="*/*" />
            </intent-filter>
        </activity>''')
    shutil.copyfile(overlay / 'launcher.xml', main / 'res/drawable/launcher.xml')
    activity, = main.rglob('MainActivity.kt')
    package = activity.read_text(encoding='utf-8').splitlines()[0]
    shutil.copyfile(overlay / 'MainActivity.kt', activity)
    replace(activity, 'package org.fossdrop.app', package)
    gradle = host / 'app/build.gradle.kts'
    replace(gradle, 'minSdk = flutter.minSdkVersion', 'minSdk = maxOf(24, flutter.minSdkVersion)')
    replace(gradle, 'defaultConfig {', '''externalNativeBuild {
        cmake {
            path = file("../../native/CMakeLists.txt")
            version = "3.31.6"
        }
    }
    defaultConfig {
        ndk { abiFilters += setOf("arm64-v8a", "armeabi-v7a", "x86_64") }
        externalNativeBuild {
            cmake { arguments += listOf("-DANDROID_STL=c++_shared") }
        }''')
    with gradle.open('a', encoding='utf-8') as out:
        out.write('''
dependencies {
    implementation("com.journeyapps:zxing-android-embedded:4.3.0")
    implementation("com.google.zxing:core:3.5.3")
}
''')


def desktop_host(host, target):
    with (host / 'CMakeLists.txt').open('a', encoding='utf-8') as out:
        out.write('''
add_subdirectory("${CMAKE_CURRENT_SOURCE_DIR}/../native" fossdrop_native EXCLUDE_FROM_ALL)
add_dependencies(${BINARY_NAME} fossdrop_core)
install(FILES "$<TARGET_FILE:fossdrop_core>"
  DESTINATION "${INSTALL_BUNDLE_LIB_DIR}" COMPONENT Runtime)
''')
    if target == 'windows':
        replace(host / 'runner/main.cpp', 'L"fossdrop"', f'L"{APP_NAME}"')
        replace(host / 'runner/Runner.rc', '"fossdrop"', f'"{APP_NAME}"')
        replace(host / 'runner/main.cpp', '  flutter::DartProject project', f'''  if (auto window = FindWindow(L"FLUTTER_RUNNER_WIN32_WINDOW", L"{APP_NAME}")) {{
    ShowWindow(window, SW_RESTORE);
    SetForegroundWindow(window);
    return EXIT_SUCCESS;
  }}
  flutter::DartProject project''')
    else:
        runner = host / 'runner/my_application.cc'
        replace(runner, '"fossdrop"', f'"{APP_NAME}"')
        replace(runner, 'G_APPLICATION_NON_UNIQUE', 'static_cast<GApplicationFlags>(0)')
        replace(runner, '  GtkWindow* window =', '''  if (auto* existing = gtk_application_get_active_window(GTK_APPLICATION(application))) {
    gtk_window_present(existing);
    return;
  }
  GtkWindow* window =''')


def prepare(target):
    flutter = shutil.which('flutter')
    if not flutter:
        raise SystemExit('Add Flutter to PATH first.')
    output = ROOT / target
    if output.exists() and not (output / '.generated').exists():
        raise SystemExit(f'Cannot replace unmanaged directory: {output}')
    with tempfile.TemporaryDirectory() as temp:
        project = Path(temp) / 'fossdrop'
        subprocess.run([flutter, 'create', '--no-pub', '--org', 'org.fossdrop',
                        '--platforms', target, str(project)], check=True)
        host = project / target
        if target == 'android':
            manifest = host / 'app/src/main/AndroidManifest.xml'
            replace(manifest, 'android:label="fossdrop"', f'android:label="{APP_NAME}"')
            android_host(host)
        else:
            desktop_host(host, target)
        (host / '.generated').touch()
        if output.exists():
            shutil.rmtree(output)
        shutil.copytree(host, output)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('target', choices=['android', 'windows', 'linux'])
    prepare(parser.parse_args().target)
