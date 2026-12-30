"""Verify an in-place release-signed upgrade on the AOSP CI emulator."""
import os
from pathlib import Path
import re
import subprocess
import time
import xml.etree.ElementTree as ET


PACKAGE = 'org.fossdrop.fossdrop'
UI_DUMP = '/sdcard/fossdrop-upgrade.xml'


def adb(*args):
    return subprocess.check_output(['adb', *args], text=True, timeout=90).strip()


def info():
    dump = adb('shell', 'dumpsys', 'package', PACKAGE)
    version = int(re.search(r'^\s*versionCode=(\d+)', dump, re.M)[1])
    installed = re.search(r'^\s*firstInstallTime=(.+)', dump, re.M)[1]
    return version, installed


def appearance():
    assert 'Status: ok' in adb('shell', 'am', 'start', '-W', '-n', PACKAGE + '/.MainActivity')
    tap(find_node('appearance-settings', attribute='resource-id'))


def find_node(label, *, attribute=None, selected=None, by_line=False):
    deadline = time.monotonic() + 25
    attributes = (attribute,) if attribute else ('text', 'content-desc')
    while time.monotonic() < deadline:
        # A dump can return no hierarchy while Android or Flutter is changing screens.
        if 'dumped to:' in adb('shell', 'uiautomator', 'dump', UI_DUMP):
            root = ET.fromstring(adb('shell', 'cat', UI_DUMP))
            for node in root.iter('node'):
                if (node.get('package') == PACKAGE
                        and any((label in node.get(name, '').splitlines() if by_line else node.get(name) == label)
                                for name in attributes)
                        and (selected is None or node.get('selected') == str(selected).lower())):
                    return node
        time.sleep(0.25)
    raise AssertionError(f'Could not find {label!r} with selected={selected} in FossDrop')


def tap(node):
    x1, y1, x2, y2 = map(int, re.findall(r'-?\d+', node.get('bounds', '')))
    assert x1 < x2 and y1 < y2, node.attrib
    adb('shell', 'input', 'tap', str((x1 + x2) // 2), str((y1 + y2) // 2))


def main():
    number = 1000 + 2 * int(os.environ['GITHUB_RUN_NUMBER'])
    artifacts = Path(os.environ['RUNNER_TEMP'])
    old, new = (str(artifacts / f'fossdrop-android-{n}.apk') for n in (number - 1, number))
    split = str(Path('build/android-update') / f'fossdrop-android-{number}-x86_64.apk')
    assert 'Success' in adb('uninstall', PACKAGE)  # CI instrumentation uses a disposable key.
    assert 'Success' in adb('install', old)
    before, installed = info()
    assert before == number - 1, before
    try:
        appearance()
        find_node('System', selected=True)
        tap(find_node('Dark', selected=False))
        find_node('Dark', selected=True)
        adb('shell', 'am', 'force-stop', PACKAGE)
        assert 'Success' in adb('install', '-r', split)
        after, still_installed = info()
        assert (after, still_installed) == (number, installed), (after, still_installed)
        appearance()
        find_node('Dark', selected=True)
        adb('shell', 'am', 'force-stop', PACKAGE)
        assert 'Success' in adb('install', '-r', new)
        assert info() == (number, installed), info()
        appearance()
        find_node('Dark', selected=True)
        print(f'Persistent signing: universal {before} → x86_64 {after} → universal {after} installed in place; '
              'firstInstallTime and saved Dark mode preserved.', flush=True)
    finally:
        adb('shell', 'rm', '-f', UI_DUMP)


if __name__ == '__main__':
    main()
