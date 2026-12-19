#!/usr/bin/env python3
"""Stage pinned models and two synthetic PCM fixtures on the dedicated AVD."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import subprocess
import tempfile
import wave


def sha256(path):
    digest = hashlib.sha256()
    with path.open('rb') as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b''):
            digest.update(block)
    return digest.hexdigest()


def require_dedicated_avd(command, compatibility):
    name, sdk = {
        None: ('nianxia-acceptance-runtime', None),
        'api24': ('nianxia-compat-24', '24'),
        'api35-16k': ('nianxia-compat-35', '35'),
    }[compatibility]
    if (command('emu', 'avd', 'name').splitlines()[:1] != [name]
            or command('shell', 'getprop', 'ro.kernel.qemu') != '1'
            or sdk and command('shell', 'getprop', 'ro.build.version.sdk') != sdk
            or compatibility == 'api35-16k' and command('shell', 'getconf', 'PAGESIZE') != '16384'):
        raise SystemExit('Refused: target is not the dedicated acceptance AVD')
    packages = command('shell', 'pm', 'list', 'packages', 'app.nianxia.nianxia')
    if any(line not in ('package:app.nianxia.nianxia.test', 'package:app.nianxia.nianxia.trial')
           for line in packages.splitlines()):
        raise SystemExit('Refused: formal or unknown package is present')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('fixtures', type=Path)
    parser.add_argument('--device', required=True)
    parser.add_argument('--compatibility', choices=('api24', 'api35-16k'))
    parser.add_argument('--evidence', required=True, type=Path)
    args = parser.parse_args()
    if not re.fullmatch(r'emulator-[0-9]+', args.device):
        parser.error('a dedicated Android emulator is required')
    if args.evidence.exists() or args.evidence.is_symlink():
        parser.error('evidence path already exists')
    if not args.evidence.parent.is_dir():
        parser.error('evidence parent directory must exist')

    root = Path(__file__).resolve().parents[3]
    specs = json.loads((root / 'assets/models.json').read_text(encoding='utf-8'))
    model_files, audio_files = [], []
    evidence = {'models': {}, 'audio': {}}
    for spec in specs:
        folder = f"{spec['id']}-{spec['version']}"
        for asset in spec['files']:
            relative = f"{folder}/{asset['name']}"
            file = args.fixtures / relative
            if file.stat().st_size != asset['bytes'] or sha256(file) != asset['sha256']:
                raise SystemExit(f'Pinned model fixture does not match: {relative}')
            model_files.append((file, relative, asset['sha256']))
            evidence['models'][relative] = {
                'bytes': asset['bytes'], 'sha256': asset['sha256'],
            }

    for name in ('note.wav', 'query.wav'):
        file = args.fixtures / name
        with wave.open(str(file)) as audio:
            if (audio.getframerate(), audio.getnchannels(), audio.getsampwidth()) != (16000, 1, 2):
                raise SystemExit(f'16 kHz mono PCM16 fixture required: {name}')
            frames = audio.getnframes()
        digest = sha256(file)
        audio_files.append((file, name, digest))
        evidence['audio'][name] = {'frames': frames, 'sampleRate': 16000, 'sha256': digest}

    sdk = Path(os.environ['ANDROID_SDK_ROOT'])
    adb = [str(sdk / 'platform-tools/adb'), '-s', args.device]

    def command(*parts, allow_missing=False):
        result = subprocess.run([*adb, *parts], text=True, capture_output=True, timeout=180)
        if result.returncode:
            if allow_missing:
                return ''
            raise SystemExit(f'ADB fixture command failed: {parts[0]}')
        return result.stdout.strip()

    require_dedicated_avd(command, args.compatibility)

    remote = '/data/local/tmp/nianxia-models'
    for file, relative, expected in [*model_files, *audio_files]:
        target = f'{remote}/{relative}'
        command('shell', 'mkdir', '-p', target.rsplit('/', 1)[0])
        if args.compatibility == 'api24':
            # Stock API 24 lacks sha256sum. Round-trip the public fixture
            # through ADB to verify the installed bytes on the host.
            command('push', str(file), target)
            with tempfile.TemporaryDirectory(prefix='nianxia-public-fixture-') as temp:
                copy = Path(temp) / 'copy'
                command('pull', target, str(copy))
                if sha256(copy) != expected:
                    raise SystemExit(f'Device fixture does not match: {relative}')
            continue
        if command('shell', 'sha256sum', target, allow_missing=True).split()[:1] != [expected]:
            command('push', str(file), target)
        if command('shell', 'sha256sum', target).split()[:1] != [expected]:
            raise SystemExit(f'Device fixture does not match: {relative}')
    for folder in sorted({relative.split('/', 1)[0] for _, relative, _ in model_files}):
        command('shell', 'touch', f'{remote}/{folder}/.ready')

    with args.evidence.open('x', encoding='utf-8') as stream:
        json.dump(evidence, stream, indent=2)
        stream.write('\n')


if __name__ == '__main__':
    main()
