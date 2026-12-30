"""FossDrop APK copy/literal patches; Python stdlib only, no signing changes.

SPDX-License-Identifier: Apache-2.0
"""
import gzip
import hashlib
import mmap
from pathlib import Path
import struct
import zipfile

MAGIC = b'FDAPK1\0\n'
CHUNK = 64 * 1024
LIMIT = 256 * 1024 * 1024


def sha256(path):
    with open(path, 'rb') as stream:
        return hashlib.file_digest(stream, 'sha256').hexdigest()


def chunks(data):
    # Anchor chunks at ZIP payload boundaries. Native libraries are usually
    # stored, so an offset shift in another entry doesn't destroy their matches.
    boundaries = {0, len(data)}
    try:
        with zipfile.ZipFile(data) as archive:
            for entry in archive.infolist():
                start = entry.header_offset
                name, extra = struct.unpack_from('<HH', data, start + 26)
                payload = start + 30 + name + extra
                boundaries.update((start, payload, payload + entry.compress_size))
    except (zipfile.BadZipFile, ValueError):
        pass  # Synthetic/raw fixtures still support ordinary fixed chunks.
    positions = sorted(boundaries)
    if any(p < 0 or p > len(data) for p in positions):
        raise ValueError('ZIP entry outside APK')
    for start, end in zip(positions, positions[1:]):
        for offset in range(start, end, CHUNK):
            yield offset, min(CHUNK, end - offset)


def create(base, target, output):
    base, target, output = map(Path, (base, target, output))
    if not (0 < base.stat().st_size <= LIMIT and 0 < target.stat().st_size <= LIMIT):
        raise ValueError('Invalid APK size')
    if output.resolve() in (base.resolve(), target.resolve()):
        raise ValueError('Never overwrite an input APK')
    with base.open('rb') as src, target.open('rb') as dst:
        with mmap.mmap(src.fileno(), 0, access=mmap.ACCESS_READ) as old, \
                mmap.mmap(dst.fileno(), 0, access=mmap.ACCESS_READ) as new:
            index = {}
            for offset, length in chunks(old):
                index.setdefault((length, hashlib.sha256(old[offset:offset + length]).digest()), offset)
            with output.open('wb') as file, gzip.GzipFile(filename='', fileobj=file, mode='wb', mtime=0) as patch:
                patch.write(MAGIC + struct.pack('>II', len(old), len(new)))
                patch.write(hashlib.sha256(old).digest() + hashlib.sha256(new).digest())
                instructions = 0
                for offset, length in chunks(new):
                    instructions += 1
                    if instructions > 65536:
                        raise ValueError('Too many patch instructions')
                    data = new[offset:offset + length]
                    match = index.get((length, hashlib.sha256(data).digest()))
                    if match is None:
                        patch.write(b'\1' + struct.pack('>I', length) + data)
                    else:
                        patch.write(b'\0' + struct.pack('>II', match, length))
                patch.write(b'\xff')
    return output.stat().st_size
