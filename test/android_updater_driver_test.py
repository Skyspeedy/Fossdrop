"""Fixture checks for the AOSP Settings, notification and installer drivers."""
from pathlib import Path
import sys
import unittest
from unittest.mock import patch
import xml.etree.ElementTree as ET

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'tool'))
import android_background_test as driver
import android_storage_test as storage
import android_update_test as upgrade


class UpdaterDriver(unittest.TestCase):
    def hierarchy(self, *nodes):
        return '<hierarchy>' + ''.join(nodes) + '</hierarchy>'

    def node(self, package, text='', **attributes):
        return ET.tostring(ET.Element('node', {
            'package': package, 'text': text, 'enabled': 'true',
            'bounds': '[10,20][110,60]', **attributes,
        }), encoding='unicode')

    def test_battery_saver_covers_receipt_but_does_not_leak_into_settings(self):
        unplugged, mode = False, '0'

        def adb(*args):
            nonlocal unplugged, mode
            if args[:3] == ('shell', 'cmd', 'battery'):
                unplugged = args[3] == 'unplug'
            elif args[:4] == ('shell', 'cmd', 'power', 'set-mode'):
                mode = args[4]
            elif args == ('shell', 'settings', 'get', 'global', 'low_power'):
                return mode
            return ''

        with patch.object(driver, 'adb', side_effect=adb), patch.object(driver, 'notifications'):
            driver.check('home')
            driver.check('offer')
            driver.check('received')
            driver.check('notice-home')
            driver.check('notice-received')
            self.assertEqual((unplugged, mode), (True, '1'))
            driver.check('disabled')
            self.assertEqual((unplugged, mode), (False, '0'))
            with self.assertRaisesRegex(AssertionError, 'turned off during receipt'):
                driver.check('received')

    def test_recreation_requires_both_lifecycle_events_in_the_same_process(self):
        # Deleting the picker setting can leave 100 effective even when
        # Settings reports null. A stopped activity may relaunch on return.
        weight, effective, pid = 'null', '100', '41'
        events = []

        def adb(*args):
            nonlocal weight
            if args[1] == 'pidof':
                return pid
            if args[1] == 'settings':
                if args[2] == 'put':
                    weight = args[-1]
                return weight
            if args[0] == 'logcat':
                if '-c' in args:
                    events.clear()
                return '\n'.join(events)
            self.fail(args)

        def resume():
            nonlocal effective
            if effective != weight:
                effective = weight
                events.extend(f'wm_on_{action}_called: {driver.PACKAGE}.MainActivity'
                              for action in ('destroy', 'create'))

        def restarted():
            nonlocal pid
            pid = '42'
            resume()

        with patch.object(driver, 'adb', side_effect=adb), patch.object(driver.time, 'monotonic',
                side_effect=range(0, 100, 20)):
            driver.recreate_activity('update', weight='150', on_change=resume)
            with self.assertRaisesRegex(AssertionError, 'restarted the process'):
                driver.recreate_activity('update', weight='150', on_change=restarted)
            with self.assertRaisesRegex(AssertionError, 'Expected update activity recreation'):
                driver.recreate_activity('update', weight='150', on_change=lambda: None)

    def test_permission_denial_does_not_toggle_and_grant_does(self):
        state = False

        def adb(*args):
            nonlocal state
            if args[:3] == ('shell', 'uiautomator', 'dump'):
                return 'UI hierchary dumped to: ' + args[3]
            if args[:2] == ('shell', 'cat'):
                return self.hierarchy(
                    self.node(driver.PACKAGE, checkable='true', checked='false'),
                    self.node('com.android.settings', checkable='true', checked=str(state).lower()),
                )
            if args[:3] == ('shell', 'input', 'tap'):
                state = True
            return ''

        with patch.object(driver, 'adb', side_effect=adb) as calls:
            driver.check('updater-settings-denied')
            self.assertFalse(state)
            self.assertEqual(calls.call_args.args, ('shell', 'input', 'keyevent', 'KEYCODE_BACK'))
            calls.reset_mock()
            driver.check('updater-settings-granted')
            self.assertTrue(state)
            taps = [c.args for c in calls.call_args_list if c.args[:3] == ('shell', 'input', 'tap')]
            self.assertEqual(taps, [('shell', 'input', 'tap', '60', '40')])
            self.assertEqual(calls.call_args.args, ('shell', 'input', 'keyevent', 'KEYCODE_BACK'))

    def test_receiver_settings_require_the_app_category_and_aligned_switch(self):
        settings = 'com.android.settings'
        app = self.node(settings, driver.APP)
        category = self.node(settings, 'Background receiving')
        title = self.node(settings, 'Show notifications')
        other = self.node(settings, checkable='true', checked='true', bounds='[120,150][192,220]')
        toggle = self.node(settings, checkable='true', checked='true', bounds='[120,18][192,70]')

        def control(*nodes, state='on'):
            return driver.receiver_control(ET.fromstring(self.hierarchy(*nodes)), state)

        self.assertEqual(control(app, category, title, other, toggle).get('bounds'), '[120,18][192,70]')
        self.assertIsNone(control(app, category, title, other, toggle, state='off'))
        self.assertIsNone(control(app, category, title, other))
        self.assertIsNone(control(app, category, title, toggle, toggle))
        self.assertIsNone(control(app, self.node(settings, 'Incoming files'), title, toggle))
        self.assertIsNone(control(self.node(settings, 'Other'), category, title, toggle))

    def test_receiver_battery_decision_only_in_fossdrop_prompt(self):
        settings = 'com.android.settings'
        title = self.node(settings, 'Let app always run in background?')
        allow = self.node(settings, 'ALLOW')
        deny = self.node(settings, 'Deny')

        def prompt(name, *nodes):
            body = self.node(settings, f'Allowing {name} to always run in the background may reduce battery life.')
            return ET.fromstring(self.hierarchy(body, *nodes))

        ui = prompt(driver.APP, title, allow, deny, self.node(driver.PACKAGE, 'Allow'))
        self.assertEqual(driver.receiver_control(ui, 'Deny').get('text'), 'Deny')
        self.assertEqual(driver.receiver_control(ui, 'Allow').get('text'), 'ALLOW')
        for wrong in [prompt('Other', title, allow), prompt(driver.APP, allow),
                      prompt(driver.APP, title, allow, allow), prompt(driver.APP, title, deny)]:
            self.assertIsNone(driver.receiver_control(wrong, 'Allow'))

    def test_save_copy_cancels_or_saves_only_the_new_inbox_fixture(self):
        docs = 'com.android.documentsui'

        def picker(*, name='auto.bin', folder=driver.FIXTURE, package=docs, enabled='true'):
            return self.hierarchy(
                self.node(docs, folder), self.node(docs, driver.FILENAME),
                self.node(docs, name, **{'resource-id': 'android:id/title', 'class': 'android.widget.EditText'}),
                self.node(package, 'SAVE', enabled=enabled, **{'resource-id': 'android:id/button1'}),
            )

        screens = iter([picker(), picker(), self.hierarchy()])
        inputs = []
        files = [driver.FILENAME]

        def adb(*args):
            if args[:3] == ('shell', 'uiautomator', 'dump'):
                return 'dumped to: ' + args[3]
            if args[:2] == ('shell', 'cat'):
                return next(screens)
            if args[:3] == ('shell', 'dumpsys', 'activity'):
                return 'topResumedActivity=' + (driver.PACKAGE + '/.MainActivity' if len(inputs) == 2 else docs)
            if args[:2] == ('shell', 'input'):
                inputs.append(args[2:])
                return ''
            if args == ('shell', 'ls', '-1', driver.DOCUMENTS):
                return '\n'.join(files)
            self.fail(args)

        with patch.object(driver, 'adb', side_effect=adb), patch.object(driver.time, 'sleep'):
            driver.check('save-cancel')
            self.assertEqual(inputs, [('keyevent', 'KEYCODE_BACK')] * 2)
            inputs.clear()
            screens = iter([picker(), picker(name='wrong.bin'), picker(folder='Other'),
                            picker(package=driver.PACKAGE), picker(enabled='false'), picker()])
            driver.check('save-copy')
            self.assertEqual(inputs, [('tap', '60', '40')])
            self.assertEqual(list(screens), [])
            inputs.clear()
            files.append('auto.bin')
            screens = iter([picker(), picker()])
            with self.assertRaisesRegex(AssertionError, 'Export already exists'):
                driver.check('save-copy')
            self.assertEqual(inputs, [])

    def test_notification_action_requires_matching_sender_and_image_in_one_row(self):
        ui = 'com.android.systemui'
        name = 'notice-accept.png'

        def row(sender, file, controls):
            return ('<node package="com.android.systemui" resource-id="com.android.systemui:id/expandableNotificationRow">'
                    + self.node('android', sender) + self.node(ui, file + ' · 73 B') + controls + '</node>')

        wrong = self.node(ui, 'Accept', bounds='[1,1][20,20]')
        decoys = [row('File from Test phone', 'other.png', wrong), row('File from Other', name, wrong), wrong]

        def find(controls):
            xml = self.hierarchy(*decoys, row('File from Test phone', name, controls))
            return driver.offer_control(ET.fromstring(xml), name, 'Accept')

        self.assertIsNone(find(self.node(ui, 'Decline') + self.node(ui, 'Accept', enabled='false')))
        self.assertIsNone(find(wrong + wrong))
        self.assertEqual(find(self.node(ui, **{'resource-id': 'android:id/expand_button'}))[0], 'Expand')
        label, action = find(self.node(ui, 'Decline') + self.node(ui, 'ACCEPT'))
        self.assertEqual((label, action.get('bounds')), ('Accept', '[10,20][110,60]'))

    def test_notification_expands_then_declines_and_checks_removal(self):
        ui = 'com.android.systemui'
        controls = iter([self.node(ui, **{'resource-id': 'android:id/expand_button'}),
                         self.node(ui, 'Decline', bounds='[20,100][180,160]')])

        def adb(*args):
            if args[:3] == ('shell', 'uiautomator', 'dump'):
                return 'UI hierchary dumped to: ' + args[3]
            if args[:2] == ('shell', 'cat'):
                return self.hierarchy(
                    '<node resource-id="com.android.systemui:id/expandableNotificationRow">',
                    self.node(ui, 'File from Test phone'), self.node(ui, 'notice-decline.png · 91 B'),
                    self.node(ui, 'Accept', bounds='[200,100][280,160]'), next(controls), '</node>')
            return ''

        with patch.object(driver, 'adb', side_effect=adb) as calls, patch.object(driver, 'notifications') as ids:
            driver.check('notice-decline')
            taps = [c.args[3:] for c in calls.call_args_list if c.args[:3] == ('shell', 'input', 'tap')]
            self.assertEqual(taps, [('60', '40'), ('100', '130')])
            self.assertEqual([c.args[0] for c in ids.call_args_list], [{1, 2, 3}, {1, 3}])
            calls.assert_any_call('shell', 'cmd', 'statusbar', 'collapse')
            calls.assert_any_call('shell', 'rm', '-f', driver.SHADE)

    def test_installer_is_observed_then_only_cancel_is_tapped(self):
        xml = self.hierarchy(
            self.node(driver.PACKAGE, 'Cancel', bounds='[900,900][950,950]'),
            self.node('com.android.packageinstaller', 'Cancel', enabled='false'),
            self.node('com.android.packageinstaller', 'Update', bounds='[200,20][300,60]'),
            self.node('com.android.packageinstaller', 'Cancel'),
        )

        def adb(*args):
            if args[:3] == ('shell', 'uiautomator', 'dump'):
                return 'UI hierchary dumped to: ' + args[3]
            if args[:2] == ('shell', 'cat'):
                return xml
            return ''

        with patch.object(driver, 'adb', side_effect=adb) as calls:
            for route in ('full', 'patch', 'fallback'):
                with self.subTest(route=route):
                    calls.reset_mock()
                    driver.check(f'updater-installer-{route}-open')
                    self.assertFalse(any(c.args[:2] == ('shell', 'input') for c in calls.call_args_list))
                    driver.check(f'updater-installer-{route}-cancel')
                    taps = [c.args for c in calls.call_args_list if c.args[:3] == ('shell', 'input', 'tap')]
                    self.assertEqual(taps, [('shell', 'input', 'tap', '60', '40')])

    def test_signed_text_opt_out_is_changed_only_before_the_first_install_replacement(self):
        def home(checked):
            return [ET.fromstring(self.node(upgrade.PACKAGE, checkable='true', checked=value,
                                            bounds=bounds, **{'content-desc': label + '\nSubtitle'}))
                    for label, value, bounds in [
                        ('Background receiving', 'true', '[10,10][300,100]'),
                        ('Auto-accept shared text', checked, '[10,240][300,340]'),
                    ]]

        with patch.object(upgrade, 'screen', side_effect=[home('true'), home('false'),
                                                         home('false'), home('true')]), \
                patch.object(upgrade, 'adb') as adb:
            upgrade.check_text_opt_out(initial=True)
            upgrade.check_text_opt_out(initial=False)
            with self.assertRaisesRegex(AssertionError, 'opt-out was lost'):
                upgrade.check_text_opt_out(initial=False)
            adb.assert_called_once_with('shell', 'input', 'tap', '155', '290')

    def test_retained_preview_requires_the_complete_original_text(self):
        def preview(*labels):
            return upgrade.retained_preview([ET.Element('node', {'content-desc': label}) for label in labels])

        actions = ['Close', 'Copy text']
        self.assertTrue(preview(*actions, 'original.txt', upgrade.RETAINED))
        self.assertTrue(preview(*actions, 'original.txt\n' + upgrade.RETAINED))
        self.assertTrue(preview(*actions, upgrade.RETAINED + ', original.txt'))
        self.assertFalse(preview('original.txt', upgrade.RETAINED))
        self.assertFalse(preview(*actions, 'other.txt', upgrade.RETAINED))
        for wrong in (upgrade.RETAINED[:-1], upgrade.RETAINED + '\nextra', '25 B · Preview'):
            self.assertFalse(preview(*actions, 'original.txt', wrong))
            self.assertFalse(preview(*actions, 'original.txt\n' + wrong))

    def test_retained_preview_uses_the_last_tile_not_the_whole_panel_centre(self):
        # Run 77: tapping (160, 333) left the home screen visible.
        panel = ET.Element('node', {'bounds': '[18,74][302,592]', 'content-desc': 'original.txt\n25 B · Preview'})
        x, y = upgrade.preview_point(panel, 1)
        self.assertTrue(70 < x < 232 and 486 < y < 558)
        for top in (416, 496):
            ET.SubElement(panel, 'node', {'content-desc': 'Save a copy', 'bounds': f'[236,{top}][284,{top+48}]'})
        self.assertEqual(upgrade.preview_point(panel, 1), (160, 520))
        tile = ET.Element('node', {'bounds': '[72,972][568,1116]'})
        self.assertEqual(upgrade.preview_point(tile, 2), (320, 1044))

    def test_invalid_bounds_and_unknown_stages_fail_without_adb(self):
        with patch.object(driver, 'adb') as adb:
            for bounds in ('[0,0][0,0]', '[40,40][20,20]'):
                with self.assertRaises(AssertionError):
                    driver.tap_node(ET.fromstring(self.node(driver.PACKAGE, bounds=bounds)))
            with self.assertRaises(ValueError):
                driver.check('updater-confirm-install')
            adb.assert_not_called()

    def test_storage_switch_requires_the_correct_app_and_permission(self):
        settings = 'com.android.settings'
        app = self.node(settings, storage.APP)
        title = self.node(settings, 'Allow access to manage all files')
        toggle = self.node(settings, checkable='true', checked='false')
        other = self.node(driver.PACKAGE, checkable='true', checked='false')
        correct = ET.fromstring(self.hierarchy(app, title, toggle, other))
        self.assertIsNotNone(storage.storage_switch(correct, False))
        self.assertIsNone(storage.storage_switch(correct, True))
        for nodes in [(app, title, other), (app, toggle), (title, toggle),
                      (app, title, toggle, toggle), (self.node(settings, 'Other'), title, toggle)]:
            self.assertIsNone(storage.storage_switch(ET.fromstring(self.hierarchy(*nodes)), False))

    def test_storage_grant_is_reset_even_if_reopening_fails(self):
        with patch.object(storage, 'find_node'), patch.object(storage, 'tap') as tap, \
                patch.object(storage, 'switch', side_effect=['off', 'grant', 'on']), \
                patch.object(storage, 'adb') as adb, patch.object(storage, 'launch', side_effect=TimeoutError):
            with self.assertRaises(TimeoutError):
                storage.main()
            self.assertEqual([c.args[0] for c in tap.call_args_list if isinstance(c.args[0], str)], ['grant'])
            adb.assert_any_call('shell', 'appops', 'set', '--uid', driver.PACKAGE,
                                'MANAGE_EXTERNAL_STORAGE', 'default')


if __name__ == '__main__':
    unittest.main()
