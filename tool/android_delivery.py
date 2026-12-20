#!/usr/bin/env python3
"""Build and check ordinary ARM64 APKs and optional App Bundles. Never install, upload or log credentials."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import struct
import subprocess
import sys
import tempfile
import xml.etree.ElementTree as ET
import zipfile

ROOT = Path(__file__).resolve().parents[1]
MODES = ('trial', 'unsigned', 'store')
DOMAINS = {'root', 'file', 'database', 'sharedpref', 'external',
           'device_root', 'device_file', 'device_database', 'device_sharedpref'}


def require(ok, message):
    if not ok:
        raise ValueError(message)


def identity(mode):
    require(mode in MODES, 'Unknown delivery mode')
    if mode == 'trial':
        return 'app.nianxia.nianxia.trial', '念下·体验'
    return 'app.nianxia.nianxia', '念下'


def check_signer(mode, output, expected):
    digests = re.findall(r'^Signer #\d+ certificate SHA-256 digest: ([0-9a-f]{64})$', output, re.M)
    names = re.findall(r'^Signer #\d+ certificate DN: (.+)$', output, re.M)
    require(len(digests) == len(names) == 1 and
            'Verified using v2 scheme (APK Signature Scheme v2): true' in output,
            'Expected one verified APK v2 signer')
    debug = 'CN=Android Debug' in names[0]
    if mode == 'store':
        require(not debug and digests[0] == expected.replace(':', '').lower(),
                'Store signature does not match the expected distribution certificate')
    else:
        require(mode == 'trial' and debug, 'Unexpected trial signing identity')


def check_files(names):
    forbidden = ('.age', '.onnx', '.safetensors', '.wav', '.m4a', '.sqlite', '.sqlite3',
                 '.db', '.jks', '.keystore', '.p12', '.pem', '.key', '.sqlite-wal', '.sqlite-shm')
    require(not any(n.lower().endswith(forbidden) or 'age_spike' in n.lower() for n in names),
            'Unexpected credentials, recording, data, model, or experimental crypto in APK')


def check_library(stream):
    """Read only the ELF64 header and program table, not the weights or code."""
    header = stream.read(64)
    require(len(header) == 64 and header[:6] == b'\x7fELF\x02\x01' and
            struct.unpack_from('<H', header, 18)[0] == 183, 'Expected ARM64 ELF')
    position = struct.unpack_from('<Q', header, 32)[0]
    size, count = struct.unpack_from('<HH', header, 54)
    require(size == 56 and 0 < count < 1024 and 64 <= position <= 65536, 'Invalid ELF header')
    stream.seek(position)
    loads = 0
    for _ in range(count):
        entry = stream.read(size)
        require(len(entry) == size, 'Truncated ELF program table')
        kind, offset, address, alignment = struct.unpack('<I4xQQ24xQ', entry)
        if kind == 1:  # PT_LOAD
            loads += 1
            require(alignment >= 16384 and alignment & (alignment - 1) == 0 and
                    offset % 16384 == address % 16384, 'Unsupported 16 KiB page alignment')
    require(loads, 'Missing ELF load segments')


def check_backup(xml, scopes):
    scope = 'backup'
    exclusions = {name: [] for name in scopes}
    for line in xml.splitlines():
        section = re.search(r'E: (cloud-backup|device-transfer) ', line)
        if section:
            scope = section.group(1)
        if 'E: exclude ' in line:
            exclusions[scope].append({})
        attribute = re.search(r'A: (domain|path)="([^"]*)"', line)
        if attribute and scope in exclusions and exclusions[scope]:
            exclusions[scope][-1][attribute.group(1)] = attribute.group(2)
    for entries in exclusions.values():
        require(len(entries) == len(DOMAINS) and {item.get('domain') for item in entries} == DOMAINS
                and all(item.get('path') == '.' for item in entries), 'Incomplete backup exclusions')


def check_build_paths(data):
    # Flutter can embed the absolute Dart plugin registrant URI in the AOT snapshot.
    require(not re.search(rb'file:///(?:[A-Za-z]:/)?(?:Users|home)/', data, re.I) and
            Path.home().as_posix().encode() + b'/' not in data and
            Path.home().as_uri().encode() + b'/' not in data,
            'A native artifact contains a developer home path')


def check_keystore(path):
    # Also check the original project before Gradle sees the disposable copy.
    require(path.is_absolute() and path.is_file() and not path.resolve().is_relative_to(ROOT.resolve()),
            'Store signing requires a keystore outside the repository')


def copy_sources(destination):
    # Include current product inputs, never a previous build, a local SDK
    # configuration, an integration entry point or private project notes.
    for name in ('.metadata', 'pubspec.yaml', 'pubspec.lock', 'android/app/build.gradle',
                 'android/build.gradle.kts', 'android/settings.gradle.kts', 'android/gradle.properties',
                 'android/gradle/wrapper/gradle-wrapper.properties', 'android/runtime-packaging.gradle'):
        target = destination / name
        target.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(ROOT / name, target)
    for name in ('assets', 'lib', 'android/app/src/main', 'android/app/src/release'):
        shutil.copytree(ROOT / name, destination / name, ignore=shutil.ignore_patterns(
            '.*', 'GeneratedPluginRegistrant.java', '*.jks', '*.p12', '*.pem', '*.keystore'))


def check_payload(archive, prefix):
    names = archive.namelist()
    require(len(names) == len(set(names)), 'Duplicate application entries')
    check_files(names)
    lib = prefix + 'lib/arm64-v8a/'
    libraries = [name for name in names if name.endswith('.so')]
    require(all(name.startswith(lib) for name in libraries) and
            all(libraries.count(lib + n) == 1 for n in ('libapp.so', 'libflutter.so',
                'libonnxruntime.so', 'libsherpa-onnx-c-api.so', 'libsqlite3.so')),
            'Missing or unexpected native libraries')
    for name in libraries:
        with archive.open(name) as stream:
            check_library(stream)
        check_build_paths(archive.read(name))
    for name in names:
        if name.endswith('.so.sym'):
            check_build_paths(archive.read(name))
    for resource in ['models.json', 'licenses/BGE-LICENSE.txt', 'licenses/FunASR-MODEL-LICENSE.txt']:
        require(archive.read(prefix + 'assets/flutter_assets/assets/' + resource) ==
                (ROOT / 'assets' / resource).read_bytes(), 'Model metadata or license mismatch')


def outputs(mode, bundle):
    require(mode in MODES and (not bundle or mode != 'trial'),
            'App Bundles require unsigned or store delivery')
    return ('apk', 'appbundle') if bundle else ('apk',)


def declared_version(pubspec):
    """Read the single top-level name+build used by this Flutter project."""
    entries = re.findall(r'^version[ \t]*:[ \t]*(.*)$', pubspec, re.M)
    require(len(entries) == 1, 'Expected one explicit pubspec version')
    match = re.fullmatch(
        r"""(['"]?)([0-9]+\.[0-9]+\.[0-9]+(?:-[0-9a-zA-Z.-]+)?)\+([1-9][0-9]*)\1(?:\s+#.*)?""",
        entries[0].strip())
    require(match, 'Expected pubspec version with an explicit positive build number')
    return match[3], match[2]


def sha256_stream(stream):
    digest = hashlib.sha256()
    for chunk in iter(lambda: stream.read(1024 * 1024), b''):
        digest.update(chunk)
    return digest.digest()


def _runtime_payload(path, bundle):
    # Signing metadata, resource tables, manifests and ART profiles use
    # different container formats. Compare uncompressed runtime files only.
    prefix = 'base/' if bundle else ''
    dex = prefix + 'dex/' if bundle else ''
    entries = {}
    with zipfile.ZipFile(path) as archive:
        for entry in archive.infolist():
            name = entry.filename
            if entry.is_dir():
                continue
            if name.endswith('.dex'):
                require(name.startswith(dex) and
                        re.fullmatch(r'classes[0-9]*\.dex', name[len(dex):]),
                        'Unexpected DEX payload location')
                key = name[len(dex):]
            elif name.startswith((prefix + 'lib/', prefix + 'assets/flutter_assets/')):
                key = name[len(prefix):]
            else:
                continue
            require(key not in entries and not {'', '.', '..'} & set(key.split('/')),
                    'Duplicate or ambiguous runtime payload')
            with archive.open(entry) as stream:
                entries[key] = sha256_stream(stream)
    require({'classes.dex', 'lib/arm64-v8a/libapp.so',
             'assets/flutter_assets/assets/models.json'} <= entries.keys(),
            'Missing runtime payload')
    return entries


def check_pair(apk, bundle):
    require(_runtime_payload(apk, False) == _runtime_payload(bundle, True),
            'APK and bundle runtime payloads differ')


def apk_version(badging):
    version = re.search(r"versionCode='([0-9]+)' versionName='([^']+)'", badging)
    require(version, 'Missing APK version')
    return version.groups()


def expected_permissions(application):
    return {'android.permission.INTERNET', 'android.permission.ACCESS_NETWORK_STATE',
            'android.permission.RECORD_AUDIO', application + '.DYNAMIC_RECEIVER_NOT_EXPORTED_PERMISSION'}


def check_bundle_manifest(manifest, version):
    ns = '{http://schemas.android.com/apk/res/android}'
    root = ET.fromstring(manifest)
    app = root.find('application')
    sdk = root.find('uses-sdk')
    package, label = identity('store')
    require(root.get('package') == package and app is not None and app.get(ns + 'label') == label and
            all(app.get(ns + flag, 'false') == 'false' for flag in ('debuggable', 'testOnly')),
            'Unexpected bundle identity or test application')
    require((root.get(ns + 'versionCode'), root.get(ns + 'versionName')) == version,
            'APK and bundle versions differ')
    require(sdk is not None and sdk.get(ns + 'minSdkVersion') == '24' and
            sdk.get(ns + 'targetSdkVersion') == '36', 'Unexpected bundle SDK range')
    permissions = {child.get(ns + 'name') for child in root if child.tag.startswith('uses-permission')}
    require(permissions == expected_permissions(package), 'Unexpected bundle permissions')
    require('ValidationResultProvider' not in manifest and '.capture.CaptureService' not in manifest,
            'Isolated component in bundle')
    require(app.get(ns + 'allowBackup') == app.get(ns + 'usesCleartextTraffic') == 'false' and
            app.get(ns + 'fullBackupContent') == '@xml/backup_rules' and
            app.get(ns + 'dataExtractionRules') == '@xml/data_extraction_rules',
            'Missing bundle privacy settings')


def check_bundle_layout(config, names):
    native = config.get('optimizations', {}).get('uncompressNativeLibraries', {})
    require(native.get('enabled') is True and native.get('alignment') == 'PAGE_ALIGNMENT_16K',
            'Bundle must request 16 KiB native library alignment')
    require(len(names) == len(set(names)) and
            [n for n in names if n.endswith('/manifest/AndroidManifest.xml')] ==
            ['base/manifest/AndroidManifest.xml'] and
            {'base/res/xml/backup_rules.xml', 'base/res/xml/data_extraction_rules.xml'} <= set(names),
            'Unexpected modules, duplicate entries or missing backup rules')


def verify_bundle(source, bundle, mode, version):
    require(mode in ('unsigned', 'store'), 'Unexpected bundle mode')
    expected = ('unsigned' if mode == 'unsigned' else
                os.environ.get('NIANXIA_ANDROID_CERT_SHA256', '').replace(':', '').lower())
    if mode == 'store':
        require(re.fullmatch('[0-9a-f]{64}', expected), 'Missing upload certificate fingerprint')
    # The verification subprocesses do not need access to the signing key.
    env = {k: v for k, v in os.environ.items() if not k.startswith('NIANXIA_ANDROID_')}
    android = source / 'android'
    wrapper = 'gradlew.bat' if os.name == 'nt' else 'gradlew'
    result = subprocess.run([android / wrapper, '--offline', '--no-configuration-cache',
                             '-q', '-I', ROOT / 'tool/check_android_bundle.gradle',
                             'verifyDeliveryBundle'], cwd=android, text=True, stdout=subprocess.PIPE,
                            env=dict(env, NIANXIA_CHECK_BUNDLE=str(bundle), NIANXIA_CHECK_CERT=expected))
    paths = re.findall(r'^NIANXIA_BUNDLETOOL=(.+)$', result.stdout, re.M)
    require(result.returncode == 0 and len(paths) == 1, 'Bundle signature or Gradle check failed')

    def run_tool(*command):
        result = subprocess.run(['java', '-cp', paths[0], 'com.android.tools.build.bundletool.BundleToolMain',
                                 *command, '--bundle', bundle], text=True, stdout=subprocess.PIPE, env=env)
        require(result.returncode == 0, f'Bundletool {" ".join(command)} failed')
        return result.stdout

    run_tool('validate')
    check_bundle_manifest(run_tool('dump', 'manifest', '--module', 'base'), version)
    config = json.loads(run_tool('dump', 'config'))
    with zipfile.ZipFile(bundle) as archive:
        check_bundle_layout(config, archive.namelist())
        check_payload(archive, 'base/')


def verify(apk, mode, tools):
    application, label = identity(mode)

    def dump(kind, *args):
        return subprocess.check_output([tools / 'aapt', 'dump', kind, apk, *args], text=True)

    badging = dump('badging')
    require(apk_version(badging) == declared_version((ROOT / 'pubspec.yaml').read_text()),
            'APK version does not match pubspec')
    manifest = dump('xmltree', 'AndroidManifest.xml')
    require(badging.startswith(f"package: name='{application}' ") and
            f"application-label:'{label}'" in badging and 'application-debuggable' not in badging,
            'Unexpected application identity or debuggable build')
    require("sdkVersion:'24'" in badging and "targetSdkVersion:'36'" in badging,
            'Unexpected Android SDK range')
    permissions = set(re.findall(r"^uses-permission(?:-sdk-\d+)?: name='([^']+)'", badging, re.M))
    require(permissions == expected_permissions(application),
            'Unexpected permission set')
    require('ValidationResultProvider' not in manifest and '.capture.CaptureService' not in manifest,
            'Isolated component in ordinary application')
    for attribute in ('allowBackup', 'usesCleartextTraffic'):
        require(re.search(r'android:' + attribute + r'[^\n]*\)0x0\b', manifest),
                f'Unsafe {attribute} setting')
    table = subprocess.check_output([tools / 'aapt', 'dump', '--values', 'resources', apk], text=True)
    for attribute, scopes in (('fullBackupContent', ['backup']),
                              ('dataExtractionRules', ['cloud-backup', 'device-transfer'])):
        ref = re.search(r'android:' + attribute + r'[^\n]*=@(0x[0-9a-f]+)', manifest)
        require(ref, f'Missing {attribute}')
        item = re.search(r'^\s+resource ' + ref.group(1) + r' [^\n]+\n\s+\(string8\) "([^"]+)"',
                         table, re.M)
        require(item, f'Cannot resolve {attribute}')
        check_backup(dump('xmltree', item.group(1)), scopes)
    with zipfile.ZipFile(apk) as archive:
        check_payload(archive, '')
    subprocess.run([tools / 'zipalign', '-c', '-P', '16', '4', apk], check=True)
    signature = subprocess.run([tools / 'apksigner', 'verify', '--verbose', '--print-certs', apk],
                               capture_output=True, text=True)
    if mode == 'unsigned':
        require(signature.returncode == 1 and 'Missing META-INF/MANIFEST.MF' in signature.stderr,
                'Expected an unsigned inspection APK')
    else:
        require(signature.returncode == 0, 'APK signature check failed')
        check_signer(mode, signature.stdout, os.environ.get('NIANXIA_ANDROID_CERT_SHA256', ''))
    return application


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('mode', choices=MODES)
    parser.add_argument('--bundle', action='store_true',
                        help='Also build and verify the App Bundle for unsigned or store delivery')
    args = parser.parse_args()
    kinds = outputs(args.mode, args.bundle)
    sdk = os.environ.get('ANDROID_HOME') or os.environ.get('ANDROID_SDK_ROOT')
    require(sdk, 'Set ANDROID_HOME or ANDROID_SDK_ROOT')
    tools = Path(sdk) / 'build-tools' / '36.0.0'
    require(all((tools / t).is_file() for t in ('aapt', 'apksigner', 'zipalign')),
            'Android SDK Build Tools 36.0.0 required')
    if args.mode == 'store':
        check_keystore(Path(os.environ.get('NIANXIA_ANDROID_KEYSTORE', '')))
    # A release must not carry the username or private workspace path. Let
    # Flutter generate the registrant in an anonymous, per-build directory.
    with tempfile.TemporaryDirectory(prefix='nianxia-build-', dir='/tmp' if os.name == 'posix' else None) as tmp:
        project = Path(tmp).resolve()
        copy_sources(project)
        subprocess.run(['flutter', 'pub', 'get', '--enforce-lockfile'], cwd=project, check=True,
                       env={k: v for k, v in os.environ.items() if not k.startswith('NIANXIA_ANDROID_')})
        build_outputs(project, kinds, args.mode, tools)


def _check_delivery_directory(delivery):
    require(not delivery.parent.is_symlink() and not delivery.is_symlink(),
            'Expected a regular delivery directory under build')


def publish_verified(delivery, staged, mode):
    """Keep concurrent publishers out of the same replacement and rollback."""
    _check_delivery_directory(delivery)
    if os.name == 'posix':
        handle = os.open(delivery, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
    else:
        handle = os.open(delivery.parent / '.android-delivery.lock', os.O_RDWR | os.O_CREAT, 0o600)
    try:
        try:
            if os.name == 'posix':
                import fcntl
                fcntl.flock(handle, fcntl.LOCK_EX | fcntl.LOCK_NB)
            else:
                import msvcrt
                msvcrt.locking(handle, msvcrt.LK_NBLCK, 1)
        except OSError as error:
            raise ValueError('Another build is already publishing or the lock is unavailable') from error
        _replace_outputs(delivery, staged, mode)
    finally:
        os.close(handle)


def _replace_outputs(delivery, staged, mode):
    """Recover from a failed file replacement without mixing two releases."""
    previous = Path(tempfile.mkdtemp(prefix='.previous-', dir=delivery))
    attempted = []
    keep_previous = False
    receipts = []
    try:
        for artifact in staged:
            destination = delivery / artifact.name
            require(not destination.is_symlink() and
                    (not destination.exists() or destination.is_file()),
                    'Expected regular delivery files')
            if destination.exists():
                shutil.copy2(destination, previous / artifact.name)
            with artifact.open('rb') as stream:
                digest = sha256_stream(stream).hex()
            receipts.append(f'{identity(mode)[0]}  {destination.relative_to(ROOT)}  SHA-256 {digest}')
        for artifact in staged:
            destination = delivery / artifact.name
            # An interrupt can arrive after rename but before the next line.
            attempted.append((artifact, destination))
            artifact.replace(destination)
    except BaseException:
        # This covers a failed rename or cancellation. If even rollback fails,
        # retain the backups outside the disposable build staging directory.
        keep_previous = True
        try:
            for artifact, destination in reversed(attempted):
                if artifact.exists():  # rename did not take place
                    continue
                saved = previous / destination.name
                if saved.exists():
                    saved.replace(destination)
                else:
                    destination.unlink()
        except OSError as error:
            raise OSError(f'Recover previous delivery from {previous.relative_to(ROOT)}') from error
        keep_previous = False
        raise
    finally:
        if not keep_previous:
            shutil.rmtree(previous)
    for receipt in receipts:
        print(receipt)


def build_outputs(project, kinds, mode, tools):
    # Verify private copies before publishing either file. A second Flutter
    # invocation can reuse or replace the outputs of the first build.
    pubspec = (ROOT / 'pubspec.yaml').read_bytes()
    version = declared_version(pubspec.decode('utf-8'))
    delivery = ROOT / 'build/delivery'
    _check_delivery_directory(delivery)
    delivery.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=delivery) as tmp:
        staged = []
        for kind in kinds:
            # Flutter's release build regenerates the platform registrant without
            # dev plugins. A generic pub get alone still registers integration_test.
            subprocess.run(['flutter', 'build', kind, '--release', '--target-platform', 'android-arm64',
                            '--target', 'lib/main.dart'], cwd=project, check=True,
                           env=dict(os.environ, NIANXIA_ANDROID_DELIVERY=mode))
            require((project / 'pubspec.yaml').read_bytes() == pubspec ==
                    (ROOT / 'pubspec.yaml').read_bytes(), 'Delivery pubspec changed')
            require((project / 'pubspec.lock').read_bytes() == (ROOT / 'pubspec.lock').read_bytes(),
                    'Delivery dependency lock changed')
            relative = ('flutter-apk/app-release.apk' if kind == 'apk'
                        else 'bundle/release/app-release.aab')
            source = project / 'build/app/outputs' / relative
            artifact = Path(tmp) / f'nianxia-arm64-{mode}{source.suffix}'
            shutil.copyfile(source, artifact)
            if kind == 'apk':
                verify(artifact, mode, tools)
            else:
                verify_bundle(project, artifact, mode, version)
                check_pair(staged[0], artifact)
            staged.append(artifact)
        publish_verified(delivery, staged, mode)


if __name__ == '__main__':
    try:
        main()
    except (ValueError, subprocess.CalledProcessError, OSError, KeyError, ET.ParseError, zipfile.BadZipFile) as error:
        print(f'Android delivery failed: {error}', file=sys.stderr)
        sys.exit(1)
