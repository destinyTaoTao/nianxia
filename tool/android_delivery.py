#!/usr/bin/env python3
"""Build and check ordinary ARM64 APKs. Never install, upload or log credentials."""
import argparse
import hashlib
import os
from pathlib import Path
import re
import shutil
import struct
import subprocess
import sys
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


def verify(apk, mode, tools):
    application, label = identity(mode)

    def dump(kind, *args):
        return subprocess.check_output([tools / 'aapt', 'dump', kind, apk, *args], text=True)

    badging = dump('badging')
    manifest = dump('xmltree', 'AndroidManifest.xml')
    require(badging.startswith(f"package: name='{application}' ") and
            f"application-label:'{label}'" in badging and 'application-debuggable' not in badging,
            'Unexpected application identity or debuggable build')
    require("sdkVersion:'24'" in badging and "targetSdkVersion:'36'" in badging,
            'Unexpected Android SDK range')
    permissions = set(re.findall(r"^uses-permission(?:-sdk-\d+)?: name='([^']+)'", badging, re.M))
    require(permissions == {'android.permission.INTERNET', 'android.permission.ACCESS_NETWORK_STATE',
                            'android.permission.RECORD_AUDIO',
                            application + '.DYNAMIC_RECEIVER_NOT_EXPORTED_PERMISSION'},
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
        names = archive.namelist()
        check_files(names)
        lib = 'lib/arm64-v8a/'
        libraries = [name for name in names if name.endswith('.so')]
        require(all(name.startswith(lib) for name in libraries) and
                all(libraries.count(lib + n) == 1 for n in ('libapp.so', 'libflutter.so',
                    'libonnxruntime.so', 'libsherpa-onnx-c-api.so', 'libsqlite3.so')),
                'Missing or unexpected native libraries')
        for name in libraries:
            with archive.open(name) as stream:
                check_library(stream)
        for resource in ['models.json', 'licenses/BGE-LICENSE.txt', 'licenses/FunASR-MODEL-LICENSE.txt']:
            require(archive.read('assets/flutter_assets/assets/' + resource) ==
                    (ROOT / 'assets' / resource).read_bytes(), 'Model metadata or license mismatch')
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
    args = parser.parse_args()
    sdk = os.environ.get('ANDROID_HOME') or os.environ.get('ANDROID_SDK_ROOT')
    require(sdk, 'Set ANDROID_HOME or ANDROID_SDK_ROOT')
    tools = Path(sdk) / 'build-tools' / '36.0.0'
    require(all((tools / t).is_file() for t in ('aapt', 'apksigner', 'zipalign')),
            'Android SDK Build Tools 36.0.0 required')
    subprocess.run(['flutter', 'build', 'apk', '--release', '--target-platform', 'android-arm64',
                    '--target', 'lib/main.dart'], cwd=ROOT, check=True,
                   env=dict(os.environ, NIANXIA_ANDROID_DELIVERY=args.mode))
    apk = ROOT / 'build/app/outputs/flutter-apk/app-release.apk'
    app = verify(apk, args.mode, tools)
    destination = ROOT / 'build/delivery' / f'nianxia-arm64-{args.mode}.apk'
    destination.parent.mkdir(exist_ok=True)
    shutil.copyfile(apk, destination)
    digest = hashlib.sha256(destination.read_bytes()).hexdigest()
    print(f'{app}  {destination.relative_to(ROOT)}  SHA-256 {digest}')


if __name__ == '__main__':
    try:
        main()
    except (ValueError, subprocess.CalledProcessError, OSError, zipfile.BadZipFile) as error:
        print(f'Android delivery failed: {error}', file=sys.stderr)
        sys.exit(1)
