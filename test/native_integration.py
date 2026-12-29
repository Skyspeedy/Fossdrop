"""Loopback tests of the actual Flutter FFI library, including TLS interop."""

import base64
import ctypes as c
import hashlib
import os
from pathlib import Path
import socket
import ssl
import struct
import tempfile
import time
import unittest


ROOT = Path(__file__).resolve().parents[1]
DEFAULT = 'Release/fossdrop_core.dll' if os.name == 'nt' else 'libfossdrop_core.so'
lib = c.CDLL(os.getenv('FOSSDROP_LIBRARY', str(ROOT / 'build/native' / DEFAULT)))
lib.fd_start.argtypes = [c.c_char_p] * 3
lib.fd_start.restype = c.c_void_p
lib.fd_call.argtypes = [c.c_void_p, c.c_char_p]
lib.fd_call.restype = c.c_char_p
lib.fd_stop.argtypes = [c.c_void_p]
lib.fd_stop.restype = None


class Device:
    def __init__(self, root, name, secret=''):
        self.folder = root / name
        self.handle = lib.fd_start(str(self.folder).encode(), name.encode(), secret.encode())
        if not self.handle:
            raise RuntimeError('Could not create test device')
        self.pin, self.port, self.secret = self.call('info')
        self.events = []

    def call(self, *args):
        msg = '\n'.join(map(str, args)).encode()
        status, *fields = lib.fd_call(self.handle, msg).decode().split('\n')
        if status != 'ok':
            raise RuntimeError(fields[0])
        return fields

    def wait(self, kind, job=None, timeout=8):
        until = time.monotonic() + timeout
        while time.monotonic() < until:
            event = self.call('poll')
            if not event:
                time.sleep(0.005)
                continue
            self.events.append(event)
            if job is not None and job != event[1]:
                continue
            if event[0] == kind:
                return event
            if event[0] == 'failed':
                raise AssertionError(event)
        raise AssertionError(f'Missing {kind}: {self.events[-6:]}')

    def connect(self, action, other, *args, pin=None):
        return self.call(action, pin or other.pin, '127.0.0.1', other.port, *args)[0]

    def close(self):
        if self.handle:
            lib.fd_stop(self.handle)
            self.handle = None


def send(sock, *fields):
    payload = '\n'.join(map(str, fields)).encode()
    sock.sendall(struct.pack('!I', len(payload)) + payload)


def read(sock):
    def exact(n):
        buffer = bytearray()
        while len(buffer) < n:
            part = sock.recv(n - len(buffer))
            if not part:
                raise EOFError()
            buffer.extend(part)
        return bytes(buffer)

    return exact(struct.unpack('!I', exact(4))[0]).decode().split('\n')


def pem(label, der):
    return f'-----BEGIN {label}-----\n{base64.encodebytes(der).decode()}-----END {label}-----\n'


class Integration(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.a = self.device('Desk')
        self.b = self.device('Phone')

    def device(self, name, secret=''):
        dev = Device(self.root, name, secret)
        self.addCleanup(dev.close)
        return dev

    def compare(self):
        code, = self.a.call('invite')
        self.assertRegex(code, r'^\d{8}$')
        self.b.connect('pair', self.a, code)
        host, guest = self.a.wait('confirm'), self.b.wait('confirm')
        self.assertEqual(host[2:4], [self.b.pin, 'Phone'])
        self.assertEqual(guest[2:4], [self.a.pin, 'Desk'])
        self.assertEqual(host[4], guest[4])
        self.assertRegex(host[4], r'^[0-9a-f]{8}$')
        return code, host[1], guest[1]

    def pair(self):
        code, host, guest = self.compare()
        self.a.call('reply', host, 'yes')
        self.b.call('reply', guest, 'yes')
        optical = self.a.wait('paired', host)[4]
        self.assertRegex(optical, r'^[0-9a-f]{64}$')
        self.assertEqual(optical, self.b.wait('paired', guest)[4])
        return code

    def client(self, sender, receiver):
        # An independent TLS implementation loads the generated test identity.
        der = bytes.fromhex(sender.secret)
        n = der[1] & 127
        split = 2 + n + int.from_bytes(der[2:2 + n], 'big') if der[1] >= 128 else 2 + n
        cert = self.root / 'test.pem'
        cert.write_text(pem('CERTIFICATE', der[split:]) + pem('EC PRIVATE KEY', der[:split]))
        ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT)
        ctx.check_hostname = False
        ctx.verify_mode = ssl.CERT_NONE  # Exact leaf pin checked below, before sending.
        ctx.load_cert_chain(str(cert))
        cert.unlink()
        raw = socket.create_connection(('127.0.0.1', int(receiver.port)), timeout=4)
        sock = ctx.wrap_socket(raw)
        self.addCleanup(sock.close)
        self.assertEqual(sock.version(), 'TLSv1.3')
        # OpenSSL-generated P-256 SubjectPublicKeyInfo, checked independently
        # from the native fingerprint routine using the saved test certificate.
        peer_der = sock.getpeercert(True)
        self.assertTrue(bytes.fromhex(receiver.secret).endswith(peer_der))
        index = peer_der.index(bytes.fromhex('3059301306072a8648ce3d020106082a8648ce3d03010703420004'))
        self.assertEqual(hashlib.sha256(peer_der[index:index + 91]).hexdigest(), receiver.pin)
        send(sock, 'FD1', 'send')
        return sock

    def test_confirmation_decline_replay_and_attempt_limit(self):
        code, host, guest = self.compare()
        self.a.call('reply', host, 'yes')
        self.b.call('reply', guest, 'no')
        self.a.wait('failed', host)
        self.b.wait('failed', guest)
        self.assertEqual(read(self.client(self.b, self.a)), ['unpaired'])
        job = self.b.connect('pair', self.a, code)
        self.assertIn('used', self.b.wait('failed', job)[2])
        code, = self.a.call('invite')
        wrong = '00000000' if code != '00000000' else '11111111'
        for attempt in [wrong] * 5 + [code]:
            job = self.b.connect('pair', self.a, attempt)
            self.assertIn('expired', self.b.wait('failed', job)[2])

    def test_pair_by_ip_without_discovery_then_remove_offline(self):
        code, = self.a.call('invite')
        job = self.b.connect('pair', self.a, code, pin='manual')
        host = self.a.wait('confirm')
        guest = self.b.wait('confirm', job)
        self.assertEqual(guest[2], self.a.pin)
        self.assertEqual(host[4], guest[4])
        self.a.call('reply', host[1], 'yes')
        self.b.call('reply', guest[1], 'yes')
        self.a.wait('paired')
        self.b.wait('paired')
        self.a.call('forget', self.b.pin)
        path = self.root / 'local.txt'
        path.write_text('offline test')
        job = self.b.connect('send', self.a, path, path.name)
        self.b.wait('removed')
        self.assertIn('removed', self.b.wait('failed', job)[2])

    def test_pause_new_connections_then_resume_without_repairing(self):
        self.pair()
        self.a.call('listen', 'off')
        path = self.root / 'paused.txt'
        path.write_bytes(b'foreground only')
        job = self.b.connect('send', self.a, path, path.name)
        self.b.wait('failed', job)
        self.assertEqual(self.a.call('poll'), [])
        self.a.call('listen', 'on')
        job = self.b.connect('send', self.a, path, path.name)
        offer = self.a.wait('offer')
        self.a.call('reply', offer[1], 'yes')
        self.b.wait('sent', job)
        self.assertEqual(Path(self.a.wait('received')[3]).read_bytes(), path.read_bytes())

    def test_paired_text_defaults_to_auto_and_can_require_approval(self):
        self.pair()
        path = self.root / 'note.txt'
        payload = 'First line\n\tCafé 🌿'.encode()
        path.write_bytes(payload)
        job = self.b.connect('send', self.a, path, 'Shared text.txt')
        received = self.a.wait('received')
        self.assertNotIn('offer', [event[0] for event in self.a.events])
        self.assertEqual(Path(received[3]).read_bytes(), payload)
        self.b.wait('sent', job)

        path.write_bytes(b'\x00\xffnot plain text')
        job = self.b.connect('send', self.a, path, 'Shared text.txt')
        self.assertIn('Invalid plain text', self.a.wait('failed')[2])
        self.assertIn('rejected', self.b.wait('failed', job)[2])
        self.assertFalse(any((self.a.folder / 'Partial').iterdir()))

        path.write_bytes(payload)
        job = self.b.connect('send', self.a, path, 'note.txt')
        offer = self.a.wait('offer')
        self.assertEqual(offer[3], 'note.txt')
        self.a.call('reply', offer[1], 'no')
        self.a.wait('failed', offer[1])
        self.b.wait('failed', job)

        self.a.call('policy', self.b.pin, 'auto')
        self.a.call('textPolicy', 'ask')
        job = self.b.connect('send', self.a, path, 'Shared text.txt')
        offer = self.a.wait('offer')
        self.assertEqual(offer[3], 'Shared text.txt')
        self.a.call('reply', offer[1], 'yes')
        self.b.wait('sent', job)

    @unittest.skipUnless(os.getenv('FOSSDROP_SLOW'), 'set FOSSDROP_SLOW=1 for wall-clock expiry')
    def test_two_minute_expiry(self):
        code, = self.a.call('invite')
        time.sleep(120.1)
        job = self.b.connect('pair', self.a, code)
        self.assertIn('expired', self.b.wait('failed', job)[2])

    def test_encrypted_transfer_acceptance_identity_pinning_and_revocation(self):
        code = self.pair()
        other = self.device('Other')
        self.assertEqual(read(self.client(other, self.a)), ['unpaired'])
        with self.client(self.b, self.a) as authorized:
            self.assertEqual(read(authorized), ['ready'])
        job = other.connect('pair', self.a, code)
        other.wait('failed', job)
        path = self.root / 'file.bin'
        path.write_bytes(os.urandom(800000))
        job = self.b.connect('send', other, path, path.name, pin=self.a.pin)
        self.assertIn('identity', self.b.wait('failed', job)[2])
        job = self.b.connect('send', self.a, path, path.name)
        offer = self.a.wait('offer')
        self.assertEqual(offer[2:], [self.b.pin, path.name, '800000'])
        self.assertFalse(any((self.a.folder / 'Partial').iterdir()))
        self.a.call('reply', offer[1], 'no')
        self.a.wait('failed', offer[1])
        self.b.wait('failed', job)
        self.assertFalse(any((self.a.folder / 'Partial').iterdir()))
        self.a.call('policy', self.b.pin, 'auto')
        for content in (path.read_bytes(), b''):
            path.write_bytes(content)
            job = self.b.connect('send', self.a, path, path.name)
            result = self.a.wait('received')
            self.b.wait('sent', job)
            self.assertEqual(Path(result[3]).read_bytes(), content)
        self.assertEqual(len(list((self.a.folder / 'Inbox').glob('*/file.bin'))), 2)
        self.a.connect('forget', self.b)
        self.b.wait('removed')
        self.assertEqual(read(self.client(self.b, self.a)), ['unpaired'])

    def start_file(self, data, filename='hello.dat'):
        sock = self.client(self.b, self.a)
        self.assertEqual(read(sock), ['ready'])
        send(sock, 'file', filename, len(data), hashlib.sha256(data).hexdigest())
        self.assertEqual(read(sock), ['accepted'])
        self.assertEqual(read(sock)[0:2], ['offset', '0'])
        send(sock, 'start', 0)
        return sock

    def test_cancel_restart_resume_and_corrupt_prefix(self):
        self.pair()
        self.a.call('policy', self.b.pin, 'auto')
        for damaged in (False, True):
            data = os.urandom(3 * 262144 + 137)
            path = self.root / 'hello.dat'
            path.write_bytes(data)
            sock = self.start_file(data)
            sock.sendall(data[:262144])
            progress = self.a.wait('progress')
            self.a.call('cancel', progress[1])
            self.a.wait('failed', progress[1])
            sock.close()
            partial, = (self.a.folder / 'Partial').glob('*.part')
            self.assertEqual(partial.read_bytes(), data[:262144])
            if damaged:
                partial.write_bytes(b'x' * 262144)
            old = self.a
            old.close()
            self.a = self.device('Desk', old.secret)
            self.assertEqual(old.pin, self.a.pin)
            self.a.call('trust', self.b.pin, 'auto')
            job = self.b.connect('send', self.a, path, path.name)
            begin = self.b.wait('begin', job)
            self.assertEqual(int(begin[6]), 0 if damaged else 262144)
            result = self.a.wait('received')
            self.b.wait('sent', job)
            self.assertEqual(Path(result[3]).read_bytes(), data)
            self.assertFalse(partial.exists())

    def test_checksum_and_receiver_path_validation(self):
        self.pair()
        self.a.call('policy', self.b.pin, 'auto')
        sock = self.start_file(b'abc')
        sock.sendall(b'abd')
        self.assertEqual(read(sock), ['corrupt'])
        self.assertIn('Checksum', self.a.wait('failed')[2])
        for name in ('../out', '/tmp/out', '..\\out', 'C:out', 'NUL.txt', 'x\u202efile', '.', '..'):
            sock = self.client(self.b, self.a)
            self.assertEqual(read(sock), ['ready'])
            send(sock, 'file', name, 3, hashlib.sha256(b'abc').hexdigest())
            with self.assertRaises((EOFError, ConnectionError, ssl.SSLError)):
                read(sock)
            sock.close()
        self.assertFalse(any((self.a.folder / 'Inbox').iterdir()))
        self.assertFalse(any((self.a.folder / 'Partial').iterdir()))


if __name__ == '__main__':
    unittest.main(verbosity=2)
