"""Check cold-launch and package-replaced cleanup using only the debug sandbox.

No root or extra app permissions. Run after Android Flutter integration and
before the persistent-key upgrade test removes the disposable debug package.
"""
import hashlib
import os
from pathlib import Path
import re
import subprocess
import time

from android_background_test import FONT, recreate_activity

PACKAGE = 'org.fossdrop.fossdrop'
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
