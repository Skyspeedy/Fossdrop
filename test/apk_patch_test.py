"""Producer fixtures for APK and raw copy/literal deltas (stdlib only)."""
import gzip
import io
from pathlib import Path
import random
import struct
import sys
import tempfile
import unittest
import zipfile

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'tool'))
import apk_patch
import android_update_assets


def reconstruct(base, patch):
    stream = io.BytesIO(gzip.decompress(patch))
    magic, old_size, size, before, after = struct.unpack('>8sII32s32s', stream.read(80))
    assert magic == apk_patch.MAGIC and old_size == len(base)
    assert before.hex() == apk_patch.hashlib.sha256(base).hexdigest()
    out = bytearray()
    while (op := stream.read(1)) != b'\xff':
        if op == b'\0':
            start, count = struct.unpack('>II', stream.read(8))
            out.extend(base[start:start + count])
        else:
            assert op == b'\1'
            count, = struct.unpack('>I', stream.read(4))
            out.extend(stream.read(count))
    assert len(out) == size and not stream.read()
    assert after.hex() == apk_patch.hashlib.sha256(out).hexdigest()
    return bytes(out)


class Patches(unittest.TestCase):
    def test_raw_and_shifted_zip(self):
        random_bytes = random.Random(42).randbytes(400000)
        def archive(extra):
            result = io.BytesIO()
            with zipfile.ZipFile(result, 'w') as z:
                z.writestr('classes.dex', extra, compress_type=zipfile.ZIP_DEFLATED)
                z.writestr('lib/arm64-v8a/libflutter.so', random_bytes)
            return result.getvalue()
        with tempfile.TemporaryDirectory() as name:
            root = Path(name)
            for before, after in [(b'a' * 90000, b'a' * 65536 + b'b' * 2000),
                                  (archive(b'old'), archive(b'new longer metadata'))]:
                old, new, patch = (root / n for n in ('base.apk', 'new.apk', 'delta.fdpatch'))
                old.write_bytes(before)
                new.write_bytes(after)
                apk_patch.create(old, new, patch)
                self.assertEqual(reconstruct(before, patch.read_bytes()), after)
                self.assertLess(patch.stat().st_size, len(after))
                self.assertEqual(old.read_bytes(), before)

    def test_asset_report_abi_matching_and_small_patch_omission(self):
        with tempfile.TemporaryDirectory() as name:
            root = Path(name)
            base, output = root / 'base', root / 'output'
            base.mkdir()
            output.mkdir()
            before = random.Random(7).randbytes(150000)
            after = before[:65536] + b'changed'
            (base / 'fossdrop-android-100.apk').write_bytes(before)
            (base / 'fossdrop-android-100-arm64-v8a.apk').write_bytes(before + b'split base')
            sources = {apk_patch.sha256(p): p.read_bytes() for p in base.glob('*.apk')}
            for suffix in ('', '-arm64-v8a', '-armeabi-v7a', '-x86_64'):
                (output / f'fossdrop-android-101{suffix}.apk').write_bytes(after)
            report = android_update_assets.prepare(output, base)
            self.assertEqual(len(report['apks']), 4)
            self.assertEqual(len(report['patches']), 5)
            self.assertEqual(len({p['name'] for p in report['patches']}), 5)
            for item in report['patches']:
                patch = output / item['name']
                self.assertEqual(item['size'], patch.stat().st_size)
                self.assertEqual(item['sha256'], apk_patch.sha256(patch))
                self.assertEqual(reconstruct(sources[item['baseSha256']], patch.read_bytes()), after)
            # A tiny target has no worthwhile delta. Only the complete APK is kept.
            for target in output.glob('*.apk'):
                target.write_bytes(b'tiny')
            report = android_update_assets.prepare(output, base)
            self.assertEqual(report['patches'], [])
            self.assertEqual(list(output.glob('*.fdpatch')), [])


if __name__ == '__main__':
    unittest.main()
