"""Verify an in-place release-signed upgrade on the AOSP CI emulator."""
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import time
import xml.etree.ElementTree as ET


PACKAGE = 'org.fossdrop.fossdrop'
UI_DUMP = '/data/local/tmp/fossdrop-upgrade.xml'
RETAINED = 'Retained FossDrop fixture'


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


def screen():
    # A dump can return no hierarchy while Android or Flutter is changing screens.
    if 'dumped to:' not in adb('shell', 'uiautomator', 'dump', UI_DUMP):
        return []
    root = ET.fromstring(adb('shell', 'cat', UI_DUMP))
    return [node for node in root.iter('node') if node.get('package') == PACKAGE]


def scroll_down():
    width, height = map(int, re.findall(r'(\d+)x(\d+)', adb('shell', 'wm', 'size'))[-1])
    x = str(width // 2)
    adb('shell', 'input', 'swipe', x, str(height * 4 // 5), x, str(height // 3), '400')


def find_node(label, *, attribute=None, selected=None, by_line=False, scroll=False):
    deadline = time.monotonic() + 25
    attributes = (attribute,) if attribute else ('text', 'content-desc')
    while time.monotonic() < deadline:
        nodes = screen()
        for node in nodes:
            if (any((label in node.get(name, '').splitlines() if by_line else node.get(name) == label)
                    for name in attributes)
                    and (selected is None or node.get('selected') == str(selected).lower())):
                return node
        if scroll and nodes:
            scroll_down()
        time.sleep(0.25)
    raise AssertionError(f'Could not find {label!r} with selected={selected} in FossDrop')


def bounds(node):
    x1, y1, x2, y2 = map(int, re.findall(r'-?\d+', node.get('bounds', '')))
    assert x1 < x2 and y1 < y2, node.get('bounds')
    return x1, y1, x2, y2


def tap(node):
    left, top, right, bottom = bounds(node)
    adb('shell', 'input', 'tap', str((left + right) // 2), str((top + bottom) // 2))


def listener_port():
    # The home screen displays either the LAN addresses or just the port.
    for node in screen():
        for attr in ('text', 'content-desc'):
            match = re.search(r'(?:Listening on port |(?:\d+\.){3}\d+:)(\d{1,5})\b', node.get(attr, ''))
            if match and 0 < int(match[1]) <= 65535:
                return match[1]
    raise AssertionError('No FossDrop listener address on the Android home screen')


def pair_host(peer):
    tap(find_node('Pair device', scroll=True))
    tap(find_node('Connect by IP address', scroll=True))
    find_node('Next')
    # 10.0.2.2 is the Android emulator's alias for the runner's loopback.
    adb('shell', 'input', 'text', '10.0.2.2:' + peer.port)
    tap(find_node('Next'))
    find_node('Pair')
    code, = peer.call('invite')
    adb('shell', 'input', 'text', code)
    tap(find_node('Pair'))
    confirmation = peer.wait('confirm', timeout=20)
    value = confirmation[4].upper()
    find_node('Pair with Upgrade peer?')
    find_node(value[:4] + ' ' + value[4:])
    peer.call('reply', confirmation[1], 'yes')
    tap(find_node('Confirm'))
    paired = peer.wait('paired', confirmation[1], timeout=20)
    assert paired[2] == confirmation[2]
    print('Signed Android app paired with the Linux test peer after matching both displays', flush=True)
    return paired[2]


def check_text_opt_out(*, initial):
    # Change the default once. Never repair a lost preference after an upgrade.
    def toggle():
        node = find_node('Auto-accept shared text', by_line=True, scroll=True)
        assert node.get('enabled') == node.get('checkable') == 'true'
        return node

    if initial:
        switch = toggle()
        assert switch.get('checked') == 'true', 'Expected shared text on by default'
        tap(switch)
    assert toggle().get('checked') == 'false', 'Shared text opt-out was lost'


def send_to_android(peer, pin, port, path):
    # The port can change on every restart. Always reuse the original peer pin.
    local = adb('forward', 'tcp:0', 'tcp:' + port)

    def offer(name):
        job, = peer.call('send', pin, '127.0.0.1', local, path, name)
        find_node('Text from Upgrade peer')
        find_node(name)
        return job

    try:
        # Only the exact shared-text wire name uses the text preference. Send
        # the same bytes again as an ordinary file to check both paths.
        shared = offer('Shared text.txt')
        tap(find_node('Decline'))
        failure = peer.wait('failed', shared, timeout=20)
        assert 'declined' in failure[2], failure
        print(f'Signed Android {path.stem}: shared text prompted with opt-out and was declined', flush=True)
        job = offer(path.name)
        tap(find_node('Accept'))
        peer.wait('sent', job, timeout=20)
    finally:
        adb('forward', '--remove', 'tcp:' + local)


def retained_preview(nodes):
    # Flutter can expose the title and selectable body as separate labels or
    # merge them. In both cases require the entire original text, not a prefix.
    labels = {n.get(attr, '') for n in nodes for attr in ('text', 'content-desc')}
    if not {'Close', 'Copy text'} <= labels:
        return False
    if {'original.txt', RETAINED} <= labels:
        return True
    return any(f'original.txt{sep}{RETAINED}' in labels or f'{RETAINED}{sep}original.txt' in labels
               for sep in ('\n', ', '))


def preview_point(row, density):
    left, top, right, bottom = bounds(row)
    x = (left + right) // 2
    if bottom - top <= 120 * density:
        return x, (top + bottom) // 2
    # Flutter can give original.txt the bounds of the entire LayoutBuilder
    # (devices AND inbox). Its centre is above the inbox. Align with the last
    # row's trailing icon, staying horizontally clear of the Save action.
    saves = [bounds(n) for n in row.iter('node')
             if 'Save a copy' in (n.get('text'), n.get('content-desc'))]
    if saves:
        start, y1, _, y2 = max(saves, key=lambda b: b[1])
        assert start > x and top <= y1 < y2 <= bottom, saves
        return x, (y1 + y2) // 2
    # AOSP's XML dump can omit IconButton tooltips. At the end of the list
    # Panel has 16 dp below it and 18 dp inside, then half a two-line tile.
    return x, bottom - round((16 + 18 + 36) * density)


def verify_preview(stage):
    # The oldest file is last. Scroll it clear of the navigation bar before
    # tapping: UIAutomator can already see the title in a clipped row.
    row = find_node('original.txt', by_line=True, scroll=True)
    for _ in range(4):
        scroll_down()
        previous, row = row, find_node('original.txt', by_line=True)
        if bounds(previous) == bounds(row):
            break
    else:
        raise AssertionError(f'{stage}: original.txt did not settle at the end of the inbox')
    dpi = int(re.findall(r'density: (\d+)', adb('shell', 'wm', 'density'))[-1])
    x, y = preview_point(row, dpi / 160)
    adb('shell', 'input', 'tap', str(x), str(y))
    print(f'Signed Android {stage}: tapped original.txt at {x},{y} in {row.get("bounds")}', flush=True)
    deadline = time.monotonic() + 25
    while time.monotonic() < deadline:
        nodes = screen()
        if retained_preview(nodes):
            tap(find_node('Close'))
            print(f'Signed Android {stage}: original.txt preview matched the complete retained text', flush=True)
            return
        time.sleep(0.25)
    # Log only fixture-specific labels and geometry, never a full UI dump.
    labels = [n.get(attr, '') for n in nodes for attr in ('text', 'content-desc')]
    seen = [label for label in ('original.txt', RETAINED, 'Close', 'Copy text', 'Recently received',
                               'Preview supports small', 'Pair device', 'After x86_64')
            if any(label in value for value in labels)]
    raise AssertionError(f'{stage}: retained preview mismatch; row={row.get("bounds")}, saw {seen}')


def verify_data(peer, root, pin, stage):
    adb('shell', 'input', 'keyevent', 'KEYCODE_BACK')  # Appearance → home
    find_node('appearance-settings', attribute='resource-id')
    port = listener_port()
    check_text_opt_out(initial=pin is None)
    path = root / (stage + '.txt')
    if pin is None:
        pin = pair_host(peer)
        path.write_text(RETAINED)
    else:
        # Read the original file through FossDrop, without accessing app storage.
        verify_preview(stage)
        path.write_text('After ' + stage)
    send_to_android(peer, pin, port, path)
    print(f'Signed Android {stage}: verified file transfer with the original pairing', flush=True)
    return pin


def main():
    sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'test'))
    from native_integration import Device

    with tempfile.TemporaryDirectory() as folder:
        root = Path(folder)
        peer = Device(root, 'Upgrade peer')
        try:
            upgrade(peer, root)
        finally:
            peer.close()


def upgrade(peer, root):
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
        find_node('Teal', selected=True)
        tap(find_node('Ocean', selected=False))
        find_node('Ocean', selected=True)
        tap(find_node('Dark', selected=False))
        find_node('Dark', selected=True)
        find_node('Ocean', selected=True)
        pin = verify_data(peer, root, None, 'original')
        adb('shell', 'am', 'force-stop', PACKAGE)
        assert 'Success' in adb('install', '-r', split)
        after, still_installed = info()
        assert (after, still_installed) == (number, installed), (after, still_installed)
        appearance()
        find_node('Dark', selected=True)
        find_node('Ocean', selected=True)
        print('Signed Android x86_64: firstInstallTime, Dark mode and Ocean restored', flush=True)
        verify_data(peer, root, pin, 'x86_64')
        adb('shell', 'am', 'force-stop', PACKAGE)
        assert 'Success' in adb('install', '-r', new)
        assert info() == (number, installed), info()
        appearance()
        find_node('Dark', selected=True)
        find_node('Ocean', selected=True)
        print('Signed Android universal: firstInstallTime, Dark mode and Ocean restored', flush=True)
        verify_data(peer, root, pin, 'universal')
        print(f'Persistent signing: universal {before} → x86_64 {after} → universal {after} installed in place; '
              'firstInstallTime, Dark mode, Ocean, original inbox text and pairing preserved.', flush=True)
    finally:
        adb('shell', 'rm', '-f', UI_DUMP)


if __name__ == '__main__':
    main()
