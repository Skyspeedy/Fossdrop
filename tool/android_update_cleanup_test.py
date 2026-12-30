"""Check cold-launch and package-replaced cleanup using only the debug sandbox.

No root or extra app permissions. Run after Android Flutter integration and
before the persistent-key upgrade test removes the disposable debug package.
"""
import os
from pathlib import Path
import subprocess
import time

PACKAGE = 'org.fossdrop.fossdrop'


def adb(*args):
    return subprocess.check_output(['adb', *map(str, args)], text=True, timeout=90).strip()


def launch():
    assert 'Status: ok' in adb('shell', 'am', 'start', '-W', '-n', PACKAGE + '/.MainActivity')


def seed():
    adb('shell', 'run-as', PACKAGE, 'mkdir', '-p', 'cache/updates/download-stale')
    adb('shell', 'run-as', PACKAGE, 'touch', 'cache/updates/stale.apk',
        'cache/updates/download-stale/update.part')
    assert 'stale.apk' in adb('shell', 'run-as', PACKAGE, 'ls', 'cache/updates')


def cleared(stage):
    deadline = time.monotonic() + 15
    while adb('shell', 'run-as', PACKAGE, 'ls', '-A', 'cache/updates'):
        if time.monotonic() > deadline:
            raise AssertionError(f'Update cache was not cleared on {stage}')
        time.sleep(0.25)
    print(f'Android update APK and partial-file cleanup passed: {stage}', flush=True)


def main():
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
