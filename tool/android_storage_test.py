"""Exercise the optional all-files Settings switch on the disposable AOSP emulator."""
from pathlib import Path
import re
import time
import xml.etree.ElementTree as ET

from android_background_test import FIXTURE
from android_update_cleanup_test import launch
from android_update_test import PACKAGE, adb, find_node, screen, tap

UI = '/sdcard/fossdrop-storage-ui.xml'
APP = (Path(__file__).resolve().parents[1] / 'app_name.txt').read_text().strip()


def storage_switch(root, enabled):
    nodes = [n for n in root.iter('node') if n.get('package') == 'com.android.settings']
    # Never toggle an arbitrary switch on a different Settings page.
    labels = {n.get('text') for n in nodes}
    if not {APP, 'Allow access to manage all files'} <= labels:
        return None
    toggles = [n for n in nodes if n.get('enabled') == 'true' and n.get('checkable') == 'true']
    if len(toggles) == 1 and toggles[0].get('checked') == str(enabled).lower():
        return toggles[0]
    return None


def switch(enabled):
    deadline = time.monotonic() + 20
    while time.monotonic() < deadline:
        if 'dumped to:' in adb('shell', 'uiautomator', 'dump', UI):
            node = storage_switch(ET.fromstring(adb('shell', 'cat', UI)), enabled)
            if node is not None:
                return node
        time.sleep(0.25)
    raise AssertionError(f'Missing Android all-files switch with checked={enabled}')


def verify_restored_sort():
    # The Flutter test left Largest first selected. Check the actual visible
    # rows after process loss, rather than reading the saved preference.
    tap(find_node(FIXTURE, by_line=True))
    tap(find_node('SortFixtures', by_line=True))
    find_node('middle.txt', by_line=True)
    names = ['Subfolder', 'alpha.txt', 'zulu.txt', 'middle.txt']
    positions = {}
    for node in screen():
        labels = node.get('text', '').splitlines() + node.get('content-desc', '').splitlines()
        for name in names:
            if name in labels:
                _, top, _, bottom = map(int, re.findall(r'-?\d+', node.get('bounds', '')))
                assert top < bottom and name not in positions, name
                positions[name] = top
    assert sorted(positions, key=positions.get) == names, positions
    assert len(set(positions.values())) == len(names), positions
    print('Android storage: Largest first restored after process restart (folder, 10 B, 1 B, 0 B)', flush=True)


def main():
    # Run on the ordinary debug APK after the cleanup test. Changing a UID's
    # storage permission can stop its process, including a live Flutter test.
    try:
        tap(find_node('Files'))
        tap(find_node('Internal storage', by_line=True))
        switch(False)
        adb('shell', 'input', 'keyevent', 'KEYCODE_BACK')
        find_node('Add location', by_line=True)
        find_node('Internal storage access is off. You can still add a folder.')
        print('Android storage: declining all-files access kept folder selection available', flush=True)

        tap(find_node('Internal storage', by_line=True))
        tap(switch(False))
        switch(True)
        adb('shell', 'input', 'keyevent', 'KEYCODE_BACK')
        adb('shell', 'am', 'force-stop', PACKAGE)
        launch()
        tap(find_node('Files'))
        tap(find_node('Internal storage', by_line=True))
        find_node(FIXTURE, by_line=True)
        print('Android storage: granted all-files access in Settings and listed the fixture after restart', flush=True)
        verify_restored_sort()
    finally:
        adb('shell', 'appops', 'set', '--uid', PACKAGE, 'MANAGE_EXTERNAL_STORAGE', 'default')
        adb('shell', 'rm', '-f', UI)


if __name__ == '__main__':
    main()
