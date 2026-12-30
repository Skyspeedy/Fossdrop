"""Fixture checks for the AOSP Settings and installer drivers; no device required."""
from pathlib import Path
import sys
import unittest
from unittest.mock import patch
import xml.etree.ElementTree as ET

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'tool'))
import android_background_test as driver
import android_storage_test as storage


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
            self.assertEqual((unplugged, mode), (True, '1'))
            driver.check('disabled')
            self.assertEqual((unplugged, mode), (False, '0'))
            with self.assertRaisesRegex(AssertionError, 'turned off during receipt'):
                driver.check('received')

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
            driver.check('updater-installer-open')
            self.assertFalse(any(c.args[:2] == ('shell', 'input') for c in calls.call_args_list))
            driver.check('updater-installer-cancel')
            taps = [c.args for c in calls.call_args_list if c.args[:3] == ('shell', 'input', 'tap')]
            self.assertEqual(taps, [('shell', 'input', 'tap', '60', '40')])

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
