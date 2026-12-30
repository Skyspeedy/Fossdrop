"""Make optional patches and report exact full/split/patch download sizes.

Consumes already-signed APKs. Never rewrites APK bytes or signs anything.
"""
import argparse
import json
from pathlib import Path
import re

from apk_patch import create, sha256

APK = re.compile(r'^fossdrop-android-([1-9][0-9]*)(?:-(arm64-v8a|armeabi-v7a|x86_64))?\.apk$')


def prepare(output, base_dir):
    targets = [(p, APK.fullmatch(p.name)) for p in output.glob('*.apk')]
    targets = [(p, m) for p, m in targets if m]
    bases = [(p, APK.fullmatch(p.name)) for p in base_dir.glob('*.apk')]
    report = {'format': 'FDAPK1', 'apks': [], 'patches': []}
    for target, match in sorted(targets):
        version, abi = int(match[1]), match[2] or 'universal'
        size = target.stat().st_size
        report['apks'].append({'name': target.name, 'version': version, 'abi': abi,
                              'size': size, 'sha256': sha256(target)})
        print(f'{abi}: {size:,} bytes ({size / 1048576:.2f} MiB)')
        for base, old in sorted(bases):
            if not old or int(old[1]) >= version or (old[2] and old[2] != match[2]):
                continue
            source = sha256(base)
            patch = output / f'fossdrop-android-{old[1]}-{version}-{abi}-{source}.fdpatch'
            patch_size = create(base, target, patch)
            if patch_size >= size:
                patch.unlink()
                print(f'  From {old[1]}: patch not smaller; use complete APK')
                continue
            report['patches'].append({'name': patch.name, 'from': int(old[1]),
                                     'to': version, 'abi': abi, 'baseSha256': source,
                                     'targetSha256': sha256(target),
                                     'size': patch_size, 'sha256': sha256(patch)})
            print(f'  Patch from {old[1]}: {patch_size:,} bytes ({patch_size / 1048576:.2f} MiB)')
    (output / 'download-sizes.json').write_text(json.dumps(report, indent=2) + '\n')
    return report


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--output', type=Path, required=True)
    parser.add_argument('--base-dir', type=Path, required=True)
    args = parser.parse_args()
    prepare(args.output, args.base_dir)
