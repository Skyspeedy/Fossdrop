"""Generate disposable Flutter platform hosts for the selected build target."""
import argparse
from pathlib import Path
import re
import shutil
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
APP_NAME = (ROOT / 'app_name.txt').read_text(encoding='utf-8').strip()
if not re.fullmatch(r'[A-Za-z][A-Za-z0-9 -]{0,39}', APP_NAME):
    raise ValueError('Choose a display name of 1–40 letters, digits, spaces or hyphens')


def replace(path, old, new):
    text = path.read_text(encoding='utf-8')
    if old not in text:
        raise ValueError(f'Unexpected Flutter template: missing {old!r} in {path.name}')
    path.write_text(text.replace(old, new), encoding='utf-8')


def prepare(target):
    flutter = shutil.which('flutter')
    if not flutter:
        raise SystemExit('Add Flutter to PATH first.')
    output = ROOT / target
    if output.exists() and not (output / '.generated').exists():
        raise SystemExit(f'Cannot replace unmanaged directory: {output}')
    with tempfile.TemporaryDirectory() as temp:
        project = Path(temp) / 'fossdrop'
        subprocess.run([flutter, 'create', '--no-pub', '--org', 'org.fossdrop',
                        '--platforms', target, str(project)], check=True)
        host = project / target
        if target == 'android':
            manifest = host / 'app/src/main/AndroidManifest.xml'
            replace(manifest, 'android:label="fossdrop"', f'android:label="{APP_NAME}"')
        elif target == 'windows':
            replace(host / 'runner/main.cpp', 'L"fossdrop"', f'L"{APP_NAME}"')
            replace(host / 'runner/Runner.rc', '"fossdrop"', f'"{APP_NAME}"')
        else:
            replace(host / 'runner/my_application.cc', '"fossdrop"', f'"{APP_NAME}"')
        (host / '.generated').touch()
        if output.exists():
            shutil.rmtree(output)
        shutil.copytree(host, output)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('target', choices=['android', 'windows', 'linux'])
    prepare(parser.parse_args().target)
