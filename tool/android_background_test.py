"""Drive a fresh AOSP CI emulator during the Flutter integration test."""
import base64
import hashlib
import json
import os
from pathlib import Path
import re
import socket
import subprocess
import tempfile
import time
from urllib.parse import quote
import xml.etree.ElementTree as ET

import android_update_assets
import android_update_test


PACKAGE = 'org.fossdrop.fossdrop'
APP = (Path(__file__).resolve().parents[1] / 'app_name.txt').read_text().strip()
PORT = 'tcp:48131'
# Sort before Android's stock folders even on the small AOSP display.
FIXTURE = '000FossDropFixture'
FILENAME = 'selection.txt'
DOCUMENTS = f'/sdcard/{FIXTURE}'
FONT = 'font_weight_adjustment'
SHADE = '/data/local/tmp/fossdrop-notification.xml'
NOTIFICATION_ROW = 'com.android.systemui:id/expandableNotificationRow'
RECEIVER_UI = '/data/local/tmp/fossdrop-receiver.xml'
DOCUMENT_UI = '/data/local/tmp/fossdrop-documents.xml'
UPDATER_UI = '/sdcard/fossdrop-updater-ui.xml'


def installer_fixture():
    return Path(os.environ['RUNNER_TEMP']) / 'fossdrop-installer-fixture.apk'


def installer_version():
    return 1000 + 2 * int(os.environ['GITHUB_RUN_NUMBER'])


def stage_file(source, name):
    # Only the debug app sandbox receives these fixtures, outside cache/updates.
    with source.open('rb') as stream:
        subprocess.run(['adb', 'shell', '-T', f"run-as {PACKAGE} sh -c 'cat > cache/{name}'"],
                       stdin=stream, check=True, timeout=60)


def release_metadata(root, tag, assets):
    prefix = f'https://github.com/Skyspeedy/Fossdrop/releases/download/{tag}/'
    metadata = root / 'release.json'
    metadata.write_text(json.dumps({
        'tag_name': tag, 'draft': False, 'prerelease': False,
        'assets': [{'name': item['name'], 'size': item['size'], 'digest': 'sha256:' + item['sha256'],
                    'browser_download_url': prefix + item['name']} for item in assets],
    }))
    return metadata


def delta_fixture(root, base, version, apk, name, *, apks=None):
    """Build a private patch from the running Flutter test build outside the CI artifacts."""
    bases, output = root / 'base', root / 'output'
    bases.mkdir()
    output.mkdir()
    (bases / f'fossdrop-android-{version}.apk').symlink_to(base.resolve(strict=True))
    (output / name).symlink_to(apk.resolve(strict=True))
    report = android_update_assets.prepare(output, bases)
    if apks is None:
        # Same single-APK release layout as the disposable-key installer test.
        apks = report['apks']
    else:
        target, = (item for item in apks if item['abi'] == 'x86_64')
        assert report['apks'] == [target], 'Signed CI target does not match the size report'
    patch, = report['patches']
    metadata = release_metadata(root, 'v-delta-fixture', [*apks, patch])
    return metadata, output / patch['name']


def adb(*args):
    return subprocess.check_output(['adb', *args], text=True, timeout=15).strip()


def notifications(expected):
    # Only inspect this app's notification keys, never notification contents.
    deadline = time.monotonic() + 12
    while True:
        keys = adb('shell', 'cmd', 'notification', 'list').splitlines()
        active = {int(parts[2]) for key in keys if len(parts := key.split('|')) >= 4
                  and parts[1] == PACKAGE}
        # AOSP can add an auto-group summary under the app's package.
        active.discard(2147483647)  # NotificationManagerService: Integer.MAX_VALUE
        if active == expected:
            print(f'Android notification IDs verified: {sorted(active)}', flush=True)
            return
        if time.monotonic() > deadline:
            raise AssertionError(f'Expected IDs {expected}, got {active}')
        time.sleep(0.25)


def offer_control(root, name, action):
    """Find the requested action only inside the known AOSP fixture notification."""
    if action not in ('Accept', 'Decline'):
        raise ValueError(action)
    # RemoteViews may use the posting app's package or SystemUI's. Only
    # consider buttons in the same notification as the sender and file.
    for row in root.iter('node'):
        if row.get('resource-id') != NOTIFICATION_ROW:
            continue
        nodes = [n for n in row.iter('node') if n.get('package') in (PACKAGE, 'com.android.systemui', 'android')]
        if not any(n.get('text') == 'File from Test phone' for n in nodes):
            continue
        if not any(n.get('text', '').startswith(name + ' · ') for n in nodes):
            continue
        if sum(n.get('text', '').startswith('File from ') for n in nodes) != 1:
            continue
        enabled = [n for n in nodes if n.get('enabled') == 'true']
        buttons = [n for n in enabled if n.get('text', '').casefold() == action.casefold()]
        if len(buttons) == 1:
            return action, buttons[0]
        toggles = [n for n in enabled if n.get('resource-id', '').endswith(':id/expand_button')]
        if len(toggles) == 1 and not buttons:
            return 'Expand', toggles[0]
    return None


def respond_from_shade(action):
    name = f'notice-{action.lower()}.png'
    notifications({1, 2, 3})
    adb('shell', 'cmd', 'statusbar', 'expand-notifications')
    try:
        deadline = time.monotonic() + 25
        expanded = False
        seen = 'no hierarchy'
        while time.monotonic() < deadline:
            if 'dumped to:' in adb('shell', 'uiautomator', 'dump', SHADE):
                root = ET.fromstring(adb('shell', 'cat', SHADE))
                choice = offer_control(root, name, action)
                if choice is not None:
                    label, node = choice
                    if label == action:
                        tap_node(node)
                        notifications({1, 3})  # Android removed the pending offer.
                        print(f'Android notification: tapped {action} for {name}', flush=True)
                        return
                    if not expanded:
                        tap_node(node)
                        expanded = True
                # Keep unrelated notification text out of the CI log.
                rows = sum(n.get('resource-id') == NOTIFICATION_ROW for n in root.iter('node'))
                labels = [n.get('text', '') for n in root.iter('node')]
                seen = (f'rows={rows}, sender={"File from Test phone" in labels}, '
                        f'filename={any(t.startswith(name) for t in labels)}, '
                        f'action={any(t.casefold() == action.casefold() for t in labels)}')
            time.sleep(0.25)
        raise AssertionError(f'No {action} control for the fixture image; expanded={expanded}, {seen}')
    finally:
        adb('shell', 'cmd', 'statusbar', 'collapse')
        adb('shell', 'rm', '-f', SHADE)


def battery_saver(enabled):
    mode = '1' if enabled else '0'
    if enabled:
        adb('shell', 'cmd', 'battery', 'unplug')
    adb('shell', 'cmd', 'power', 'set-mode', mode)
    if not enabled:
        adb('shell', 'cmd', 'battery', 'reset')
    deadline = time.monotonic() + 8
    while adb('shell', 'settings', 'get', 'global', 'low_power') != mode:
        if time.monotonic() > deadline:
            raise AssertionError(f'Could not set AOSP battery saver to {mode}')
        time.sleep(0.25)
    print('AOSP battery saver enabled for background receipt' if enabled else
          'AOSP battery saver off and battery simulation reset before updater test', flush=True)


def receiver_control(root, action):
    """Only target FossDrop's own AOSP power prompt or status category."""
    nodes = [n for n in root.iter('node') if n.get('package') == 'com.android.settings']
    labels = {n.get('text', '') for n in nodes}
    if action in ('Allow', 'Deny'):
        if ('Let app always run in background?' not in labels
                or not any(label.startswith(f'Allowing {APP} to always run in the background') for label in labels)):
            return None
        buttons = [n for n in nodes if n.get('enabled') == 'true'
                   and n.get('text', '').casefold() == action.casefold()]
        return buttons[0] if len(buttons) == 1 else None
    if action not in ('on', 'off'):
        raise ValueError(action)
    if not {APP, 'Background receiving', 'Show notifications'} <= labels:
        return None
    # Other rows can also have switches (e.g. vibration). Match only the
    # switch vertically aligned with this category's main label.
    titles = [n for n in nodes if n.get('text') == 'Show notifications']
    if len(titles) != 1:
        return None
    _, top, _, bottom = android_update_test.bounds(titles[0])
    switches = []
    for node in nodes:
        if node.get('checkable') == 'true':
            _, y1, _, y2 = android_update_test.bounds(node)
            if y1 < bottom and top < y2:
                switches.append(node)
    if (len(switches) == 1 and switches[0].get('enabled') == 'true'
            and switches[0].get('checked') == ('true' if action == 'on' else 'false')):
        return switches[0]
    return None


def receiver_node(action):
    deadline = time.monotonic() + 20
    seen = []
    while time.monotonic() < deadline:
        if 'dumped to:' in adb('shell', 'uiautomator', 'dump', RECEIVER_UI):
            root = ET.fromstring(adb('shell', 'cat', RECEIVER_UI))
            node = receiver_control(root, action)
            if node is not None:
                return node
            settings = [n for n in root.iter('node') if n.get('package') == 'com.android.settings']
            labels = [n.get('text', '') for n in settings]
            seen = {'labels': [s for s in [APP, 'Background receiving', 'Show notifications', 'Allow', 'Deny']
                               if any(s.casefold() in label.casefold() for label in labels)],
                    'switches': [(n.get('resource-id'), n.get('checked')) for n in settings
                                 if n.get('checkable') == 'true']}
        time.sleep(0.25)
    raise AssertionError(f'No matching FossDrop receiver control for {action}; Settings switches: {seen}')


def battery_exempt():
    state = adb('shell', 'dumpsys', 'deviceidle', 'whitelist', '=' + PACKAGE)
    assert state in ('true', 'false'), 'Missing AOSP device-idle result for FossDrop'
    return state == 'true'


def receiver_settings(stage):
    if stage in ('receiver-deny', 'receiver-allow'):
        notifications({1, 3})
        assert not battery_exempt()
        grant = stage == 'receiver-allow'
        tap_node(receiver_node('Allow' if grant else 'Deny'))
        deadline = time.monotonic() + 10
        while True:
            activities = adb('shell', 'dumpsys', 'activity', 'activities')
            if any('topResumedActivity=' in line and PACKAGE + '/.MainActivity' in line
                   for line in activities.splitlines()) and battery_exempt() == grant:
                break
            if time.monotonic() > deadline:
                raise AssertionError(f'Android did not return with battery exemption={grant}')
            time.sleep(0.25)
        print(f'Android receiver Settings: battery exemption={grant}', flush=True)
    elif stage in ('receiver-channel-off', 'receiver-channel-on'):
        enable = stage.endswith('-on')
        tap_node(receiver_node('off' if enable else 'on'))
        receiver_node('on' if enable else 'off')
        adb('shell', 'input', 'keyevent', 'KEYCODE_BACK')
        print(f'Android receiver Settings: ongoing category enabled={enable}', flush=True)
    elif stage in ('receiver-home-deny', 'receiver-home-allow'):
        notifications({1, 3} if stage.endswith('-allow') else {3})
        adb('shell', 'input', 'keyevent', 'KEYCODE_HOME')
    elif stage in ('receiver-offer-deny', 'receiver-offer-allow'):
        grant = stage.endswith('-allow')
        assert battery_exempt() == grant
        notifications({1, 2, 3} if grant else {2, 3})
        adb('shell', 'am', 'start', '-W', '-n', PACKAGE + '/.MainActivity')
        notifications({1, 3} if grant else {3})
    elif stage == 'receiver-stopped':
        notifications({3})
        if battery_exempt():
            adb('shell', 'dumpsys', 'deviceidle', 'whitelist', '-' + PACKAGE)
            assert not battery_exempt()
    else:
        raise ValueError(stage)


def document_nodes():
    # During a window transition uiautomator can exit 0 with a null root,
    # leaving either no file or the previous screen's stale hierarchy.
    if 'dumped to:' not in adb('shell', 'uiautomator', 'dump', DOCUMENT_UI):
        return []
    tree = ET.fromstring(adb('shell', 'cat', DOCUMENT_UI))
    return [node for node in tree.iter('node') if node.get('package') == 'com.android.documentsui']


def tap_document(*labels, allow_restored_folder=False):
    deadline = time.monotonic() + 15
    seen = []
    while time.monotonic() < deadline:
        nodes = document_nodes()
        seen = [node.get('text') or node.get('content-desc') for node in nodes]
        # ACTION_OPEN_DOCUMENT_TREE can reopen the last file pick's directory
        # without a roots drawer. Require both its name and its contents.
        if allow_restored_folder and FIXTURE in seen and FILENAME in seen:
            print('DocumentsUI restored the fixture folder', flush=True)
            return False
        for node in nodes:
            if node.get('enabled') != 'true':
                continue
            names = (node.get('text', '').casefold(), node.get('content-desc', '').casefold())
            if any(label.casefold() in names for label in labels):
                x1, y1, x2, y2 = map(int, re.findall(r'\d+', node.get('bounds', '')))
                if x1 < x2 and y1 < y2:
                    adb('shell', 'input', 'tap', str((x1 + x2) // 2), str((y1 + y2) // 2))
                    print(f'DocumentsUI selected {labels}', flush=True)
                    return True
        time.sleep(0.25)
    raise AssertionError(f'Cannot find {labels} in DocumentsUI: {[label for label in seen if label]}')


def open_fixture(*, allow_restored_folder=False):
    if not tap_document('Show roots', allow_restored_folder=allow_restored_folder):
        return
    device = adb('shell', 'settings', 'get', 'global', 'device_name')
    tap_document(device, 'Internal storage')
    tap_document(FIXTURE)


def save_received(*, cancel):
    if not cancel:
        open_fixture(allow_restored_folder=True)
    deadline = time.monotonic() + 25
    backs = 0
    while time.monotonic() < deadline:
        nodes = document_nodes()
        if backs and any('topResumedActivity=' in line and PACKAGE + '/.MainActivity' in line
                         for line in adb('shell', 'dumpsys', 'activity', 'activities').splitlines()):
            return
        titles = [n.get('text') for n in nodes if n.get('resource-id') == 'android:id/title'
                  and n.get('class') == 'android.widget.EditText']
        buttons = [n for n in nodes if n.get('resource-id') == 'android:id/button1'
                   and n.get('text', '').casefold() == 'save']
        if titles == ['auto.bin'] and len(buttons) == 1:
            # Back can first dismiss the keyboard or leave a restored subfolder.
            if cancel and backs < 4:
                adb('shell', 'input', 'keyevent', 'KEYCODE_BACK')
                backs += 1
            elif not cancel and buttons[0].get('enabled') == 'true':
                labels = {n.get('text') or n.get('content-desc') for n in nodes}
                if {FIXTURE, FILENAME} <= labels:
                    assert 'auto.bin' not in adb('shell', 'ls', '-1', DOCUMENTS).splitlines(), 'Export already exists'
                    tap_node(buttons[0])
                    return
        time.sleep(0.25)
    raise AssertionError(f'DocumentsUI did not complete the auto.bin export, cancel={cancel}, backs={backs}')


def recreate_activity(subject, *, on_change, weight='100'):
    original = adb('shell', 'pidof', PACKAGE)
    adb('logcat', '-b', 'events', '-c')
    current_font = adb('shell', 'settings', 'get', 'secure', FONT)
    target = '200' if current_font == weight else weight
    adb('shell', 'settings', 'put', 'secure', FONT, target)
    assert adb('shell', 'settings', 'get', 'secure', FONT) == target
    # Android may defer a stopped Activity's relaunch until its picker returns.
    on_change()
    deadline = time.monotonic() + 10
    while True:
        events = adb('logcat', '-b', 'events', '-d', '-v', 'brief',
                     'wm_on_destroy_called:I', 'wm_on_create_called:I', '*:S')
        calls = [line for line in events.splitlines() if PACKAGE + '.MainActivity' in line]
        if len(calls) >= 2 and 'wm_on_destroy_called' in calls[0] and 'wm_on_create_called' in calls[-1]:
            assert adb('shell', 'pidof', PACKAGE) == original, f'{subject} recovery restarted the process'
            print(f'Android {subject} activity destroyed and recreated in the retained process', flush=True)
            return
        if time.monotonic() > deadline:
            raise AssertionError(f'Expected {subject} activity recreation for weight {current_font} → {target}, '
                                 f'got {calls}; PID {original} → {adb("shell", "pidof", PACKAGE)}')
        time.sleep(0.25)


def check(stage):
    if stage in ('share', 'share-text-again'):
        adb('shell', 'am', 'start', '-W', '--activity-single-top', '-n',
            PACKAGE + '/.MainActivity', '-a', 'android.intent.action.SEND',
            '-t', 'text/plain', '--es', 'android.intent.extra.TEXT',
            'android-shared-text' if stage == 'share' else 'android-shared-text-Café')
    elif stage == 'share-image':
        # Reuse the tree granted by DocumentsUI. A caption must not replace the
        # stream or cause a second, automatic transfer.
        tree = 'primary:' + FIXTURE
        uri = ('content://com.android.externalstorage.documents/tree/' + quote(tree, safe='')
               + '/document/' + quote(tree + '/thumbnail.png', safe=''))
        adb('shell', 'am', 'start', '-W', '--activity-single-top', '-n',
            PACKAGE + '/.MainActivity', '-a', 'android.intent.action.SEND',
            '-t', 'image/png', '--eu', 'android.intent.extra.STREAM', uri,
            '--es', 'android.intent.extra.TEXT', 'image-caption')
    elif stage == 'photo':
        deadline = time.monotonic() + 15
        while True:
            resumed = [line for line in adb('shell', 'dumpsys', 'activity', 'activities').splitlines()
                       if 'topResumedActivity=' in line]
            if any('PhotoPickerActivity' in line for line in resumed):
                adb('shell', 'input', 'keyevent', 'KEYCODE_BACK')
                print('Android system Photo Picker opened and cancelled', flush=True)
                break
            if time.monotonic() > deadline:
                raise AssertionError(f'Android Photo Picker did not open: {resumed}')
            time.sleep(0.25)
    elif stage == 'pick':
        open_fixture()
        recreate_activity('picker', on_change=lambda: tap_document(FILENAME))
    elif stage == 'folder':
        open_fixture(allow_restored_folder=True)
        tap_document('Use this folder')
        tap_document('Allow')
    elif stage == 'home':
        notifications({1})
        battery_saver(True)
        adb('shell', 'input', 'keyevent', 'KEYCODE_HOME')
    elif stage == 'offer':
        notifications({1, 2})
    elif stage in ('save-cancel', 'save-copy'):
        save_received(cancel=stage == 'save-cancel')
    elif stage == 'notice-home':
        notifications({1, 3})
        adb('shell', 'input', 'keyevent', 'KEYCODE_HOME')
    elif stage in ('notice-decline', 'notice-accept'):
        respond_from_shade('Decline' if stage == 'notice-decline' else 'Accept')
    elif stage in ('received', 'notice-received'):
        notifications({1, 3})
        if adb('shell', 'settings', 'get', 'global', 'low_power') != '1':
            raise AssertionError('AOSP battery saver turned off during receipt')
        adb('shell', 'am', 'start', '-W', '-n', PACKAGE + '/.MainActivity')
    elif stage == 'disabled':
        notifications({3})
        # The receiver is now stopped. Don't carry the sharing test's power
        # restrictions into Flutter's next background trip to Android Settings.
        battery_saver(False)
    elif stage in ('appearance-light', 'appearance-dark'):
        mode = 'yes' if stage == 'appearance-dark' else 'no'
        adb('shell', 'cmd', 'uimode', 'night', mode)
        assert 'Night mode: ' + mode in adb('shell', 'cmd', 'uimode', 'night')
    elif stage.startswith('receiver-'):
        receiver_settings(stage)
    elif stage == 'optical-home':
        adb('shell', 'input', 'keyevent', 'KEYCODE_HOME')
    elif stage == 'optical-return':
        adb('shell', 'am', 'start', '-W', '-n', PACKAGE + '/.MainActivity')
    elif stage == 'updater-fixture':
        stage_file(installer_fixture(), 'installer-fixture.apk')
    elif stage in ('updater-settings-denied', 'updater-settings-granted'):
        # The app requests this stage while the download is still in progress.
        source_permission(grant=stage == 'updater-settings-granted')
    elif stage in ('updater-installer-full-open', 'updater-installer-patch-open',
                   'updater-installer-fallback-open'):
        # The second visit reconstructs the APK; the third retries via fallback.
        updater_node('installer', label='Update', timeout=45)
        updater_node('installer', label='Cancel')
    elif stage in ('updater-installer-full-cancel', 'updater-installer-patch-cancel',
                   'updater-installer-fallback-cancel'):
        tap_node(updater_node('installer', label='Cancel'))
    elif stage in ('updater-installer-patch', 'updater-delta'):
        # Flutter has now rebuilt app-debug.apk with the integration entrypoint.
        # AndroidUpdates.check must match it to the installed sourceDir by hash.
        version, _ = android_update_test.info()
        base = Path('build/app/outputs/flutter-apk/app-debug.apk')
        with tempfile.TemporaryDirectory() as tmp:
            if stage == 'updater-installer-patch':
                name = f'fossdrop-android-{installer_version()}.apk'
                metadata, patch = delta_fixture(Path(tmp), base, version, installer_fixture(), name)
                stage_file(metadata, 'installer-fixture.json')
                stage_file(patch, 'installer-fixture.fdpatch')
            else:
                # Advertise all four signed CI variants, but serve only the emulator ABI.
                assets = Path('build/android-update')
                apks = json.loads((assets / 'download-sizes.json').read_text())['apks']
                name = f'fossdrop-android-{installer_version()}-x86_64.apk'
                metadata, patch = delta_fixture(Path(tmp), base, version, assets / name, name, apks=apks)
                stage_file(metadata, 'delta-fixture.json')
                stage_file(patch, 'delta-fixture.fdpatch')
                stage_file(assets / name, 'delta-fixture.apk')
    else:
        raise ValueError(f'Unexpected Android integration stage: {stage}')


def source_permission(*, grant):
    toggle = updater_node('settings', checked=False, timeout=45)
    if grant:
        tap_node(toggle)
        updater_node('settings', checked=True)
    adb('shell', 'input', 'keyevent', 'KEYCODE_BACK')


def updater_node(screen, *, checked=None, label=None, timeout=20):
    """Only interact with the real Settings switch or installer Cancel button."""
    deadline = time.monotonic() + timeout
    seen = []
    while time.monotonic() < deadline:
        if 'dumped to:' in adb('shell', 'uiautomator', 'dump', UPDATER_UI):
            root = ET.fromstring(adb('shell', 'cat', UPDATER_UI))
            nodes = [node for node in root.iter('node') if node.get('enabled') == 'true'
                     and (node.get('package') == 'com.android.settings' if screen == 'settings'
                          else node.get('package', '').endswith('.packageinstaller'))]
            seen = [node.get('text') or node.get('resource-id') for node in nodes]
            for node in nodes:
                if screen == 'settings':
                    if (node.get('checkable') == 'true'
                            and node.get('checked') == str(checked).lower()):
                        return node
                elif node.get('text', '').casefold() == label.casefold():
                    return node
        time.sleep(0.25)
    raise AssertionError(f'Updater {screen}: missing label={label}, checked={checked}; saw {seen}')


def tap_node(node):
    x1, y1, x2, y2 = map(int, re.findall(r'-?\d+', node.get('bounds', '')))
    assert x1 < x2 and y1 < y2, node.attrib
    adb('shell', 'input', 'tap', str((x1 + x2) // 2), str((y1 + y2) // 2))


def updater_failure_info(pid):
    # A lost VM connection can leave Flutter with only "did not complete".
    # Look for the system UI transition even if the runner already stopped the app.
    try:
        exits = adb('shell', 'dumpsys', 'activity', 'exit-info', PACKAGE)
        print('FossDrop exit history:', *exits.splitlines()[:16], sep='\n', flush=True)
        events = adb('logcat', '-b', 'events', '-d', '-v', 'brief', 'wm_resume_activity:I',
                     'wm_pause_activity:I', 'wm_stop_activity:I', 'am_kill:I', '*:S')
        transitions = [line for line in events.splitlines()
                       if any(name in line for name in (PACKAGE, 'com.android.settings/', '.packageinstaller/'))]
        print('Updater activity transitions:', *transitions[-15:], sep='\n', flush=True)
        if pid.isdecimal():
            crash = adb('logcat', '-b', 'crash', '-d', '--pid=' + pid, '-t', '64')
            if crash:
                print(crash, flush=True)
    except (subprocess.CalledProcessError, subprocess.TimeoutExpired) as error:
        print(f'Could not read updater diagnostics: {error}', flush=True)


def exercise(server, log):
    # Regenerate the debug plugin registrant after the signed release builds.
    # The upgrade check explicitly replaces the disposable-key installation.
    fixture = installer_fixture()
    with fixture.open('rb') as stream:
        sha = hashlib.file_digest(stream, 'sha256').hexdigest()
    version = installer_version()
    with subprocess.Popen(['flutter', 'test', '--no-uninstall', '--reporter', 'expanded',
                           '-d', os.environ['ANDROID_SERIAL'], '--dart-define=FOSSDROP_ADB_TEST=true',
                           f'--dart-define=FOSSDROP_INSTALLER_VERSION={version}',
                           f'--dart-define=FOSSDROP_INSTALLER_SIZE={fixture.stat().st_size}',
                           f'--dart-define=FOSSDROP_INSTALLER_SHA={sha}',
                           'integration_test/sharing_test.dart'], stdout=log, stderr=subprocess.STDOUT) as test:
        updater_pid = None
        try:
            for stage in ('share', 'share-text-again', 'photo', 'pick', 'folder', 'share-image',
                          'home', 'offer', 'received', 'save-cancel', 'save-copy',
                          'notice-home', 'notice-decline', 'notice-accept', 'notice-received', 'disabled',
                          'appearance-light', 'appearance-dark', 'appearance-light',
                          'receiver-deny', 'receiver-channel-off', 'receiver-home-deny', 'receiver-offer-deny',
                          'receiver-channel-on', 'receiver-stopped', 'receiver-allow', 'receiver-home-allow',
                          'receiver-offer-allow', 'receiver-stopped', 'optical-home', 'optical-return',
                          'updater-fixture', 'updater-settings-denied', 'updater-settings-granted',
                          'updater-installer-full-open', 'updater-installer-full-cancel', 'updater-installer-patch',
                          'updater-installer-patch-open', 'updater-installer-patch-cancel',
                          'updater-installer-fallback-open', 'updater-installer-fallback-cancel', 'updater-delta'):
                print(f'Waiting for Android stage: {stage}', flush=True)
                deadline = time.monotonic() + (360 if stage == 'share' else 120)
                while True:
                    try:
                        connection, _ = server.accept()
                        break
                    except TimeoutError:
                        if time.monotonic() > deadline:
                            raise TimeoutError('Flutter did not reach ' + stage)
                        if test.poll() is not None:
                            if stage == 'share' and test.returncode != 0:
                                log.seek(0)
                                # Retry once only if Flutter's debugger could not
                                # attach. A test failure is never retried here.
                                if 'Failed to start Dart Development Service' in log.read():
                                    return False
                            raise RuntimeError('Flutter exited before ' + stage)
                with connection:
                    connection.settimeout(10)
                    with connection.makefile('r') as stream:
                        received = stream.readline(64).strip()
                        if received != stage:
                            raise AssertionError(f'Expected stage {stage}, got {received!r}')
                    if stage == 'updater-fixture':
                        updater_pid = adb('shell', 'pidof', PACKAGE)
                    check(stage)
                    connection.sendall(b'ok')
                    # Host tests call check() with mocked ADB. Only this live
                    # handshake confirms the emulator completed the named step.
                    if stage.startswith('updater-'):
                        print(f'AOSP completed: {stage}', flush=True)
            # The debug Dart VM hashes the installed APK for selection, patch
            # application and the final source integrity check.
            if test.wait(timeout=180) != 0:
                raise RuntimeError('Flutter integration test failed')
            return True
        except Exception:
            if updater_pid is not None:
                updater_failure_info(updater_pid)
            raise
        finally:
            if test.poll() is None:
                test.terminate()
                try:
                    test.wait(timeout=10)
                except subprocess.TimeoutExpired:
                    test.kill()
                    test.wait()
            log.seek(0)
            print(log.read(), end='', flush=True)


def run():
    with socket.create_server(('127.0.0.1', 48131)) as server:
        server.settimeout(2)
        adb('reverse', PORT, PORT)
        original_font = adb('shell', 'settings', 'get', 'secure', FONT)
        original_night = adb('shell', 'cmd', 'uimode', 'night').split()[-1]
        assert original_night in ('no', 'yes', 'auto'), original_night
        assert not battery_exempt(), 'Run on a fresh AOSP emulator'
        try:
            # Changing this app op can restart the app. Set it before launching
            # Flutter, while the installed test package is still stopped.
            adb('shell', 'appops', 'set', '--uid', PACKAGE, 'MANAGE_EXTERNAL_STORAGE', 'allow')
            # Settings changes this app op per package. A UID-level denial would
            # take precedence even after the user enables the Settings switch.
            adb('shell', 'appops', 'set', PACKAGE, 'REQUEST_INSTALL_PACKAGES', 'deny')
            adb('shell', 'mkdir', '-p', DOCUMENTS + '/Target')
            adb('shell', f"printf 'FossDrop picker fixture\\n' > {DOCUMENTS}/{FILENAME}")
            # A small valid PNG; the test exercises the native decoder and Flutter row.
            png = base64.b64decode('iVBORw0KGgoAAAANSUhEUgAAAAIAAAACCAIAAAD91JpzAAAAEElEQVR4nGP4z8AARAwQCgAf7gP9i18U1AAAAABJRU5ErkJggg==')
            with tempfile.NamedTemporaryFile(suffix='.png') as photo:
                photo.write(png)
                photo.flush()
                adb('push', photo.name, DOCUMENTS + '/thumbnail.png')
            sort_dir = DOCUMENTS + '/SortFixtures'
            adb('shell', 'mkdir', '-p', sort_dir + '/Subfolder')
            for name, contents, timestamp in [('alpha.txt', '10 bytes!!', '202012301200'),
                                              ('middle.txt', '', '202112301200'),
                                              ('zulu.txt', 'z', '201912301200')]:
                adb('shell', f"printf '%s' '{contents}' > {sort_dir}/{name}")
                adb('shell', 'touch', '-t', timestamp, f'{sort_dir}/{name}')
            with tempfile.TemporaryFile(mode='w+', encoding='utf-8', errors='replace') as log:
                if exercise(server, log):
                    return
            print('DDS failed before the first stage; restarting the test app once', flush=True)
            adb('shell', 'am', 'force-stop', PACKAGE)
            adb('reverse', PORT, PORT)
            with tempfile.TemporaryFile(mode='w+', encoding='utf-8', errors='replace') as log:
                if not exercise(server, log):
                    raise RuntimeError('Flutter DDS failed to start twice')
        finally:
            for args in [('reverse', '--remove', PORT),
                         ('shell', 'rm', '-f', UPDATER_UI, RECEIVER_UI, DOCUMENT_UI),
                         ('shell', 'dumpsys', 'deviceidle', 'whitelist', '-' + PACKAGE),
                         ('shell', 'run-as', PACKAGE, 'rm', '-f', 'cache/installer-fixture.apk',
                          'cache/installer-fixture.fdpatch', 'cache/installer-fixture.json',
                          'cache/delta-fixture.json', 'cache/delta-fixture.fdpatch', 'cache/delta-fixture.apk'),
                         ('shell', 'appops', 'set', PACKAGE, 'REQUEST_INSTALL_PACKAGES', 'default'),
                         ('shell', 'appops', 'set', '--uid', PACKAGE, 'MANAGE_EXTERNAL_STORAGE', 'default'),
                         ('shell', 'cmd', 'power', 'set-mode', '0'),
                         ('shell', 'cmd', 'battery', 'reset'),
                         ('shell', 'cmd', 'uimode', 'night', original_night),
                         ('shell', 'settings', 'delete', 'secure', FONT) if original_font == 'null'
                         else ('shell', 'settings', 'put', 'secure', FONT, original_font)]:
                try:
                    adb(*args)
                except (subprocess.CalledProcessError, subprocess.TimeoutExpired) as error:
                    print(f'Emulator cleanup failed: {error}', flush=True)


if __name__ == '__main__':
    run()
