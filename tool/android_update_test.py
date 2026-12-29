"""Verify an in-place release-signed upgrade on the AOSP CI emulator."""
import os
from pathlib import Path
import re
import subprocess


PACKAGE = 'org.fossdrop.fossdrop'


def adb(*args):
    return subprocess.check_output(['adb', *args], text=True, timeout=90).strip()


def info():
    dump = adb('shell', 'dumpsys', 'package', PACKAGE)
    version = int(re.search(r'^\s*versionCode=(\d+)', dump, re.M)[1])
    installed = re.search(r'^\s*firstInstallTime=(.+)', dump, re.M)[1]
    return version, installed


def main():
    number = 1000 + 2 * int(os.environ['GITHUB_RUN_NUMBER'])
    artifacts = Path(os.environ['RUNNER_TEMP'])
    old, new = (str(artifacts / f'fossdrop-android-{n}.apk') for n in (number - 1, number))
    assert 'Success' in adb('uninstall', PACKAGE)  # CI instrumentation uses a disposable key.
    assert 'Success' in adb('install', old)
    before, installed = info()
    assert before == number - 1, before
    assert 'Success' in adb('install', '-r', new)
    after, still_installed = info()
    assert (after, still_installed) == (number, installed), (after, still_installed)
    assert 'Status: ok' in adb('shell', 'am', 'start', '-W', '-n', PACKAGE + '/.MainActivity')
    print(f'Persistent signing: {before} → {after} installed in place; firstInstallTime unchanged.', flush=True)


if __name__ == '__main__':
    main()
