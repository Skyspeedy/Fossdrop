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
    <uses-permission android:name="android.permission.CHANGE_WIFI_STATE" />
    <uses-permission android:name="android.permission.CHANGE_NETWORK_STATE" />
    <uses-permission android:name="android.permission.BLUETOOTH" android:maxSdkVersion="30" />
    <uses-permission android:name="android.permission.BLUETOOTH_ADMIN" android:maxSdkVersion="30" />
    <uses-permission android:name="android.permission.ACCESS_COARSE_LOCATION" android:maxSdkVersion="32" />
    <uses-permission android:name="android.permission.ACCESS_FINE_LOCATION" android:maxSdkVersion="32" />
    <uses-permission android:name="android.permission.BLUETOOTH_SCAN" android:usesPermissionFlags="neverForLocation" />
    <uses-permission android:name="android.permission.BLUETOOTH_ADVERTISE" />
    <uses-permission android:name="android.permission.BLUETOOTH_CONNECT" />
    <uses-permission android:name="android.permission.NEARBY_WIFI_DEVICES" android:usesPermissionFlags="neverForLocation" />
    <uses-feature android:name="android.hardware.bluetooth_le" android:required="false" />
    <uses-feature android:name="android.hardware.wifi.direct" android:required="false" />
    <uses-permission android:name="android.permission.CHANGE_WIFI_MULTICAST_STATE" />
    <uses-permission android:name="android.permission.POST_NOTIFICATIONS" />
    <uses-permission android:name="android.permission.REQUEST_IGNORE_BATTERY_OPTIMIZATIONS" />
    <uses-permission android:name="android.permission.REQUEST_INSTALL_PACKAGES" />
    <uses-permission android:name="android.permission.FOREGROUND_SERVICE" />
    <uses-permission android:name="android.permission.FOREGROUND_SERVICE_CONNECTED_DEVICE" />
    <uses-permission android:name="android.permission.CAMERA" />
    <uses-permission android:name="android.permission.MANAGE_EXTERNAL_STORAGE" />
    <uses-feature android:name="android.hardware.camera" android:required="false" />
    <application android:allowBackup="false" android:fullBackupContent="false" android:usesCleartextTraffic="false"''')
    replace(main / 'AndroidManifest.xml', '@mipmap/ic_launcher', '@drawable/launcher')
    replace(main / 'AndroidManifest.xml', '</activity>', '''    <intent-filter>
                <action android:name="android.intent.action.SEND" />
                <category android:name="android.intent.category.DEFAULT" />
                <data android:mimeType="*/*" />
            </intent-filter>
        </activity>
        <provider android:name="androidx.core.content.FileProvider"
            android:authorities="${applicationId}.shared" android:exported="false"
            android:grantUriPermissions="true">
            <meta-data android:name="android.support.FILE_PROVIDER_PATHS" android:resource="@xml/shared_paths" />
        </provider>
        <provider android:name=".UpdateFiles"
            android:authorities="${applicationId}.updates" android:exported="false"
            android:grantUriPermissions="true">
            <meta-data android:name="android.support.FILE_PROVIDER_PATHS" android:resource="@xml/update_paths" />
        </provider>
        <service android:name=".ReceiveService" android:exported="false"
            android:foregroundServiceType="connectedDevice" android:stopWithTask="false" />
        <receiver android:name=".OfferAction" android:exported="false" />
        <receiver android:name=".UpdateFinished" android:exported="false">
            <intent-filter><action android:name="android.intent.action.MY_PACKAGE_REPLACED" /></intent-filter>
        </receiver>''')
    shutil.copyfile(overlay / 'launcher.xml', main / 'res/drawable/launcher.xml')
    shutil.copyfile(overlay / 'notification.xml', main / 'res/drawable/notification.xml')
    (main / 'res/xml').mkdir(exist_ok=True)
    shutil.copyfile(overlay / 'shared_paths.xml', main / 'res/xml/shared_paths.xml')
    shutil.copyfile(overlay / 'update_paths.xml', main / 'res/xml/update_paths.xml')
    activity, = main.rglob('MainActivity.kt')
    package = activity.read_text(encoding='utf-8').splitlines()[0]
    for source in overlay.glob('*.kt'):
        target = activity.with_name(source.name)
        shutil.copyfile(source, target)
        replace(target, 'package org.fossdrop.app', package)
    gradle = host / 'app/build.gradle.kts'
    # A universal APK and each standalone ABI APK must be interchangeable in
    # place. Flutter's default ABI offsets would prevent later universal updates.
    with (host / 'gradle.properties').open('a', encoding='utf-8') as out:
        out.write('\nforce-version-code-ignoring-abi=true\n')
    replace(gradle, 'minSdk = flutter.minSdkVersion', 'minSdk = maxOf(24, flutter.minSdkVersion)')
    replace(gradle, '    buildTypes {', '''    val updateKey = System.getenv("FOSSDROP_ANDROID_KEYSTORE")
    if (updateKey != null) {
        val password = checkNotNull(System.getenv("FOSSDROP_ANDROID_KEY_PASSWORD"))
        signingConfigs.create("fossdropUpdates") {
            storeFile = file(updateKey)
            storeType = "PKCS12"
            storePassword = password
            keyAlias = "fossdrop"
            keyPassword = password
        }
    }
    buildTypes {''')
    replace(gradle, 'signingConfig = signingConfigs.getByName("debug")',
            'signingConfig = signingConfigs.getByName(if (updateKey != null) "fossdropUpdates" else "debug")')
    replace(gradle, 'defaultConfig {', '''externalNativeBuild {
        cmake {
            path = file("../../native/CMakeLists.txt")
            version = "3.31.6"
        }
    }
    defaultConfig {
        // AGP rejects ndk.abiFilters together with per-ABI APK splits. Flutter
        // supplies the same three ABI split filters when split-per-abi is set.
        if (project.findProperty("split-per-abi")?.toString()?.toBoolean() != true) {
            ndk { abiFilters += setOf("arm64-v8a", "armeabi-v7a", "x86_64") }
        }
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
    shutil.copyfile(ROOT / 'platform' / target / 'background.h', host / 'runner/background.h')
    with (host / 'CMakeLists.txt').open('a', encoding='utf-8') as out:
        out.write('''
add_subdirectory("${CMAKE_CURRENT_SOURCE_DIR}/../native" fossdrop_native EXCLUDE_FROM_ALL)
add_dependencies(${BINARY_NAME} fossdrop_core)
install(FILES "$<TARGET_FILE:fossdrop_core>"
  DESTINATION "${INSTALL_BUNDLE_LIB_DIR}" COMPONENT Runtime)
''')
    if target == 'windows':
        replace(host / 'runner/flutter_window.h', '#include "win32_window.h"',
                '#include "win32_window.h"\n#include "background.h"')
        replace(host / 'runner/flutter_window.h', '  // The project to run.',
                '  BackgroundReceiver receiver_;\n  // The project to run.')
        window = host / 'runner/flutter_window.cpp'
        replace(window, '  RegisterPlugins(flutter_controller_->engine());',
                '''  RegisterPlugins(flutter_controller_->engine());
  receiver_.attach(GetHandle(), flutter_controller_->engine()->messenger());''')
        replace(window, '  // Give Flutter, including plugins,',
                '''  if (receiver_.handle(message, lparam)) return 0;
  // Give Flutter, including plugins,''')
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
        replace(runner, '#include "flutter/generated_plugin_registrant.h"',
                '#include "flutter/generated_plugin_registrant.h"\n#include "background.h"')
        replace(runner, '  gtk_widget_grab_focus(GTK_WIDGET(view));',
                '  new BackgroundReceiver(window, view);\n  gtk_widget_grab_focus(GTK_WIDGET(view));')
        with (host / 'runner/CMakeLists.txt').open('a', encoding='utf-8') as out:
            out.write('''
pkg_check_modules(TRAY REQUIRED IMPORTED_TARGET ayatana-appindicator3-0.1 libnotify)
target_link_libraries(${BINARY_NAME} PRIVATE PkgConfig::TRAY)
# Flutter 3.50 exports a conflicting unwinder (flutter/flutter#196402).
# Load the system C++ unwinder first, including for dlopened FFI libraries.
target_link_options(${BINARY_NAME} PRIVATE
  "LINKER:--push-state,--no-as-needed,-lgcc_s,--pop-state")
''')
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
