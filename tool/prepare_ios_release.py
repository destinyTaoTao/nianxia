"""Prepare an iOS-only checkout from HEAD, without Flutter development plugins."""

import argparse
import io
import json
from pathlib import Path, PurePosixPath
import re
import stat
import subprocess
import sys
import zipfile


ROOT = Path(__file__).resolve().parents[1]
INPUTS = ('.metadata', 'pubspec.yaml', 'pubspec.lock', 'assets', 'lib', 'ios')
PACKAGE = 'ios/Flutter/ephemeral/Packages/FlutterGeneratedPluginSwiftPackage/Package.swift'


def production_pubspec(source):
    """Limit the edit to the single block in this project's pubspec."""
    blocks = list(re.finditer(r'(?m)^dev_dependencies:[ \t]*$', source))
    if len(blocks) != 1:
        raise ValueError('Expected one development dependency block')
    start = blocks[0].start()
    following = re.search(r'(?m)^[a-zA-Z_]\w*:', source[blocks[0].end():])
    if not following:
        raise ValueError('Missing production Flutter settings')
    end = blocks[0].end() + following.start()
    if not re.search(r'(?m)^  integration_test:', source[start:end]):
        raise ValueError('Unexpected development dependency structure')
    return source[:start] + source[end:]


def locked_packages(source):
    # The pub lockfile is generated. Compare entire package stanzas, including
    # the source URI and checksum, without reserializing the YAML.
    sections = re.fullmatch(r'(?s)(?:#[^\n]*\n)*packages:\n(.*)\nsdks:\n(.+)', source)
    if not sections:
        raise ValueError('Unexpected pub lockfile format')
    packages = {}
    for block in re.split(r'(?m)(?=^  \w+:\n)', sections[1]):
        if not block:
            continue
        name, sep, fields = block.partition(':\n')
        if not sep or not re.fullmatch(r'  \w+', name) or name in packages:
            raise ValueError('Invalid or duplicate pub package')
        packages[name] = fields.rstrip('\n')
    if not packages:
        raise ValueError('Empty pub package list')
    return packages


def check_lock(before, after):
    original = locked_packages(before)
    resolved = locked_packages(after)
    for name, fields in original.items():
        if 'dependency: "direct main"' in fields and name not in resolved:
            raise ValueError('A production dependency disappeared')
    for name, fields in resolved.items():
        if fields != original.get(name) or 'dependency: "direct dev"' in fields:
            raise ValueError('Production dependency changed or a development package remains')
    return len(resolved)


def extract(snapshot, destination):
    # A release keeps its own absolute Flutter paths. Never populate an
    # existing checkout, reuse a previous Pods installation or edit the input.
    destination.mkdir(mode=0o700)
    with zipfile.ZipFile(io.BytesIO(snapshot)) as files:
        for entry in files.infolist():
            path = PurePosixPath(entry.filename)
            if (not path.parts or path.parts[0] not in INPUTS or '..' in path.parts
                    or '\\' in entry.filename or stat.S_ISLNK(entry.external_attr >> 16)):
                raise ValueError('Unexpected release archive path')
            if entry.is_dir():
                continue
            target = destination / path
            target.parent.mkdir(parents=True, exist_ok=True)
            with target.open('xb') as output:
                output.write(files.read(entry))
    pubspec = destination / 'pubspec.yaml'
    pubspec.write_text(production_pubspec(pubspec.read_text(encoding='utf-8')), encoding='utf-8')


def check_plugins(directory):
    metadata = json.loads((directory / '.flutter-plugins-dependencies').read_text())
    ios = metadata['plugins']['ios']
    if not ios or any(p['name'] == 'integration_test' or p.get('dev_dependency') for p in ios):
        raise ValueError('Missing iOS plugins or a development plugin remains')
    for filename in ('ios/Runner/GeneratedPluginRegistrant.m', PACKAGE):
        generated = (directory / filename).read_text()
        if not generated.strip() or re.search('integration_?test', generated, re.I):
            raise ValueError(f'Unexpected generated plugin list in {filename}')
    return metadata


def check_configuration(directory):
    # Command Line Tools alone can emit an empty placeholder Package.swift.
    # Require the generated SwiftPM graph only after Xcode configuration.
    metadata = check_plugins(directory)
    if not metadata.get('swift_package_manager_enabled', {}).get('ios'):
        raise ValueError('Swift Package Manager is not active for this iOS build')
    expected = {'FlutterFramework'} | {
        p['name'] for p in metadata['plugins']['ios']
        if p.get('native_build', True) and p['name'] != 'onnxruntime'
    }
    package = (directory / PACKAGE).read_text()
    actual = re.findall(r'\.package\(\s*name:\s*"([^"]+)"', package)
    products = re.findall(
        r'\.product\(\s*name:\s*"([^"]+)"\s*,\s*package:\s*"([^"]+)"', package)
    if (sorted(actual) != sorted(expected) or
            sorted(products) != sorted((p.replace('_', '-'), p) for p in expected)):
        raise ValueError('Unexpected iOS package or linked Swift product list')

    # Native dependencies reviewed with pubspec.lock. ONNX Runtime and
    # sherpa-onnx use FFI. Neither has a Flutter registration callback.
    registrars = {
        'audio_session': 'AudioSessionPlugin',
        'file_picker_darwin': 'FilePickerPlugin',
        'flutter_secure_storage_darwin': 'FlutterSecureStorageDarwinPlugin',
        'just_audio': 'JustAudioPlugin',
        'quick_actions_ios': 'QuickActionsPlugin',
        'record_ios': 'RecordIosPlugin',
        'share_plus': 'FPPSharePlusPlugin',
    }
    native = [p['name'] for p in metadata['plugins']['ios'] if p.get('native_build', True)]
    if sorted(native) != sorted([*registrars, 'onnxruntime', 'sherpa_onnx_ios']):
        raise ValueError('Review changes to the native iOS plugin list before release')
    source = (directory / 'ios/Runner/GeneratedPluginRegistrant.m').read_text()
    calls = re.findall(
        r'(?m)^\s*\[(\w+)\s+registerWithRegistrar:\s*\[registry\s+registrarForPlugin:@"(\w+)"\]', source)
    if sorted(calls) != sorted((c, c) for c in registrars.values()):
        raise ValueError('Unexpected registered iOS plugin list')

    revision = (directory / '.nianxia-revision').read_text().strip()
    if not re.fullmatch(r'[a-f0-9]{40}|[a-f0-9]{64}', revision):
        raise ValueError('Missing or invalid prepared commit')
    original = subprocess.check_output(['git', 'show', revision + ':ios/Podfile.lock'], cwd=ROOT)
    lock = (directory / 'ios/Podfile.lock').read_bytes()
    if not lock or lock != original or lock != (directory / 'ios/Pods/Manifest.lock').read_bytes():
        raise ValueError('CocoaPods installation does not match the committed lockfile')


def prepare(destination):
    revision = subprocess.check_output(
        ['git', 'rev-parse', '--verify', 'HEAD^{commit}'], cwd=ROOT).decode('ascii').strip()
    snapshot = subprocess.check_output(
        ['git', 'archive', '--format=zip', revision, '--', *INPUTS], cwd=ROOT)
    extract(snapshot, destination)
    with (destination / '.nianxia-revision').open('x', encoding='ascii') as marker:
        marker.write(revision + '\n')
    lock = destination / 'pubspec.lock'
    before = lock.read_text()
    subprocess.run(['flutter', 'pub', 'get', '--offline'], cwd=destination, check=True)
    count = check_lock(before, lock.read_text())
    check_plugins(destination)
    return revision, count


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('destination', type=Path, help='release directory')
    parser.add_argument('--check-config', action='store_true',
                        help='inspect the generated Swift and pod configuration after Xcode setup')
    args = parser.parse_args()
    destination = args.destination.absolute()
    if args.check_config:
        check_configuration(destination)
        print('iOS plugin configuration and CocoaPods manifest checked.')
        return
    revision, count = prepare(destination)
    print(f'Prepared iOS sources from {revision} in {destination}')
    print(f'Confirmed {count} unchanged dependency pins. Xcode build and signing still required.')


if __name__ == '__main__':
    try:
        main()
    except (KeyError, ValueError, OSError, subprocess.CalledProcessError, zipfile.BadZipFile) as error:
        print(f'iOS release preparation failed: {error}', file=sys.stderr)
        sys.exit(1)
