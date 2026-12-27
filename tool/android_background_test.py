"""Drive a fresh AOSP CI emulator during the Flutter integration test."""
import os
import socket
import subprocess
import time


PACKAGE = 'org.fossdrop.fossdrop'
PORT = 'tcp:48131'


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


def check(stage):
    if stage == 'share':
        adb('shell', 'am', 'start', '-W', '--activity-single-top', '-n',
            PACKAGE + '/.MainActivity', '-a', 'android.intent.action.SEND',
            '-t', 'text/plain', '--es', 'android.intent.extra.TEXT', 'android-shared-text')
    elif stage == 'home':
        notifications({1})
        adb('shell', 'input', 'keyevent', 'KEYCODE_HOME')
    elif stage == 'offer':
        notifications({1, 2})
    elif stage == 'received':
        notifications({1, 3})
        adb('shell', 'am', 'start', '-W', '-n', PACKAGE + '/.MainActivity')
    elif stage == 'disabled':
        notifications({3})


def run():
    with socket.create_server(('127.0.0.1', 48131)) as server:
        server.settimeout(2)
        adb('reverse', PORT, PORT)
        try:
            with subprocess.Popen(['flutter', 'test', '--no-pub', '-d', os.environ['ANDROID_SERIAL'],
                                   '--dart-define=FOSSDROP_ADB_TEST=true',
                                   'integration_test/sharing_test.dart']) as test:
                try:
                    for stage in ('share', 'home', 'offer', 'received', 'disabled'):
                        while True:
                            try:
                                connection, _ = server.accept()
                                break
                            except TimeoutError:
                                if test.poll() is not None:
                                    raise RuntimeError('Flutter exited before ' + stage)
                        with connection:
                            connection.settimeout(10)
                            with connection.makefile('r') as stream:
                                if stream.readline(64).strip() != stage:
                                    raise AssertionError('Expected stage ' + stage)
                            check(stage)
                            connection.sendall(b'ok')
                    if test.wait(timeout=90) != 0:
                        raise RuntimeError('Flutter integration test failed')
                finally:
                    if test.poll() is None:
                        test.terminate()
        finally:
            adb('reverse', '--remove', PORT)


if __name__ == '__main__':
    run()
