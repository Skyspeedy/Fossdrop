"""Check interrupted and retained updates using only the debug sandbox.

No root or extra app permissions. Run after Android Flutter integration and
before the persistent-key upgrade test removes the disposable debug package.
"""
import hashlib
import os
from pathlib import Path
import re
import subprocess
import tempfile
import time

from android_background_test import (FONT, UPDATER_UI, installer_fixture, installer_version,
                                     recreate_activity, release_metadata, source_permission, stage_file)
from android_update_test import PACKAGE, UI_DUMP, find_node, info, tap

STATE = 'cache/interrupt-state'


def adb(*args):
    return subprocess.check_output(['adb', *map(str, args)], text=True, timeout=90).strip()


def launch():
    assert 'Status: ok' in adb('shell', 'am', 'start', '-W', '-n', PACKAGE + '/.MainActivity')


def wait_state(expected):
    deadline = time.monotonic() + 15
    while time.monotonic() < deadline:
        if ('interrupt-state' in adb('shell', 'run-as', PACKAGE, 'ls', 'cache').splitlines()
                and adb('shell', 'run-as', PACKAGE, 'cat', STATE) == expected):
            return
        time.sleep(0.25)
    raise AssertionError(f'Interrupted update did not reach {expected}')


def interrupted_download():
    # CI builds this debug-only entry point after the normal APK artifact and
    # Flutter suite. Do not replace the package between interruption and launch.
    assert 'Success' in adb('install', '-r', '-t', 'build/app/outputs/flutter-apk/app-debug.apk')
    font = adb('shell', 'settings', 'get', 'secure', FONT)
    try:
        adb('shell', 'run-as', PACKAGE, 'rm', '-f', STATE)
        launch()
        wait_state('downloading')
        original = adb('shell', 'pidof', PACKAGE)
        part, = adb('shell', 'run-as', PACKAGE, 'find', 'cache/updates', '-name', 'update.part').splitlines()
        assert re.fullmatch(r'cache/updates/download-[\w-]+/update\.part', part), part
        expected = hashlib.sha256(b'Z' * 65536).hexdigest()

        def check_partial():
            assert adb('shell', 'run-as', PACKAGE, 'sha256sum', part).split()[0] == expected

        check_partial()
        print('Android update: live 64 KiB partial matched SHA-256 before recreation', flush=True)
        # The picker already used 100 (or 200). Removing the secure setting
        # need not reset the effective configuration to its initial value.
        # Use a distinct weight and bring the stopped activity back to the front.
        adb('shell', 'input', 'keyevent', 'KEYCODE_HOME')
        recreate_activity('update', weight='150', on_change=launch)
        assert adb('shell', 'pidof', PACKAGE) == original
        assert adb('shell', 'run-as', PACKAGE, 'cat', STATE) == 'downloading'
        check_partial()
        adb('shell', 'am', 'force-stop', PACKAGE)
        check_partial()
        print('Android update: 64 KiB on disk survived activity recreation and force-stop', flush=True)
        launch()
        wait_state('reopened')
        assert adb('shell', 'pidof', PACKAGE) != original
        cleared('cold launch after interrupting a live download')
    finally:
        adb('shell', 'run-as', PACKAGE, 'rm', '-f', STATE)
        if font == 'null':
            adb('shell', 'settings', 'delete', 'secure', FONT)
        else:
            adb('shell', 'settings', 'put', 'secure', FONT, font)


def retained_download():
    # AOSP can kill the process on revocation. Reset access only while this
    # disposable entry point is stopped, never during Flutter integration.
    fixture = installer_fixture()
    version = installer_version()
    before = info()
    assert version > before[0]
    with fixture.open('rb') as stream:
        digest = hashlib.file_digest(stream, 'sha256').hexdigest()
    name = f'{version}-{digest}.apk'
    asset = {'name': f'fossdrop-android-{version}.apk', 'size': fixture.stat().st_size, 'sha256': digest}
    try:
        with tempfile.TemporaryDirectory() as tmp:
            stage_file(fixture, 'retained.apk')
            stage_file(release_metadata(Path(tmp), 'v-retained', [asset]), 'retained.json')
        for action in ('Cancel update', 'Back'):
            adb('shell', 'am', 'force-stop', PACKAGE)
            adb('shell', 'appops', 'set', PACKAGE, 'REQUEST_INSTALL_PACKAGES', 'deny')
            launch()
            pid = adb('shell', 'pidof', PACKAGE)
            tap(find_node('Check for updates'))
            tap(find_node('Download and install', scroll=True))
            source_permission(grant=True)
            assert find_node('Open installer', scroll=True).get('enabled') == 'true'
            assert adb('shell', 'run-as', PACKAGE, 'ls', '-A', 'cache/updates') == name
            assert adb('shell', 'run-as', PACKAGE, 'sha256sum', 'cache/updates/' + name).split()[0] == digest
            if action == 'Cancel update':
                tap(find_node('Cancel update', scroll=True))
                assert find_node('Download and install', scroll=True).get('enabled') == 'true'
            else:
                adb('shell', 'input', 'keyevent', 'KEYCODE_BACK')
                find_node('Update page closed')
            cleared(f'{action} after Settings retained the verified {asset["size"]}-byte APK')
            assert adb('shell', 'pidof', PACKAGE) == pid, 'Cleanup must not depend on a cold start'
            assert info() == before
            print(f'Android retained APK: {action} kept the same process, version and first install time', flush=True)
    finally:
        adb('shell', 'am', 'force-stop', PACKAGE)
        adb('shell', 'appops', 'set', PACKAGE, 'REQUEST_INSTALL_PACKAGES', 'default')
        adb('shell', 'run-as', PACKAGE, 'rm', '-f', 'cache/retained.apk', 'cache/retained.json')
        adb('shell', 'rm', '-f', UI_DUMP, UPDATER_UI)


def seed():
    adb('shell', 'run-as', PACKAGE, 'mkdir', '-p', 'cache/updates/download-stale')
    adb('shell', 'run-as', PACKAGE, 'touch', 'cache/updates/stale.apk',
        'cache/updates/download-stale/update.part', 'cache/updates/download-stale/update.fdpatch')
    assert 'stale.apk' in adb('shell', 'run-as', PACKAGE, 'ls', 'cache/updates')


def cleared(stage):
    deadline = time.monotonic() + 15
    while adb('shell', 'run-as', PACKAGE, 'ls', '-A', 'cache/updates'):
        if time.monotonic() > deadline:
            raise AssertionError(f'Update cache was not cleared on {stage}')
        time.sleep(0.25)
    print(f'Android update APK and partial-file cleanup passed: {stage}', flush=True)


def main():
    interrupted_download()
    retained_download()
    debug = Path(os.environ['RUNNER_TEMP']) / 'fossdrop-normal-debug.apk'
    # Restore the ordinary entry point after Flutter's integration-test APK.
    assert 'Success' in adb('install', '-r', '-t', debug)
    launch()
    adb('shell', 'input', 'keyevent', 'KEYCODE_HOME')
    seed()
    assert 'Success' in adb('install', '-r', '-t', debug)
    cleared('package replacement, before reopening the app')
    adb('shell', 'am', 'force-stop', PACKAGE)
    seed()
    launch()
    cleared('cold launch')


if __name__ == '__main__':
    main()
