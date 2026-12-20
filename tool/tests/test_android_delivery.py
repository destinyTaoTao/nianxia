import hashlib
import io
from pathlib import Path
import struct
import tempfile
import unittest
from unittest import mock
import xml.etree.ElementTree as ET
import zipfile

from tool import android_delivery as delivery


class AndroidDeliveryTests(unittest.TestCase):
    def test_trial_does_not_share_either_existing_id(self):
        self.assertEqual(delivery.identity('trial'), ('app.nianxia.nianxia.trial', '念下·体验'))
        self.assertEqual(delivery.identity('unsigned'), ('app.nianxia.nianxia', '念下'))
        self.assertEqual(delivery.identity('store'), ('app.nianxia.nianxia', '念下'))
        with self.assertRaises(ValueError):
            delivery.identity('local')

    def test_foreground_prototype_stays_in_the_isolated_runner(self):
        base = Path(__file__).resolve().parents[2] / 'android/app/src'
        name = '{http://schemas.android.com/apk/res/android}name'
        node = '{http://schemas.android.com/tools}node'
        overlay = ET.parse(base / 'release/AndroidManifest.xml')
        self.assertEqual({tag.get(name) for tag in overlay.findall('uses-permission')
                          if tag.get(node) == 'remove'}, {
            'android.permission.FOREGROUND_SERVICE',
            'android.permission.FOREGROUND_SERVICE_MICROPHONE',
        })
        service = overlay.find('application/service')
        self.assertEqual((service.get(name), service.get(node)), ('.capture.CaptureService', 'remove'))
        test = ET.parse(base / 'isolatedRelease/AndroidManifest.xml')
        self.assertEqual(test.find('application/provider').get(name), '.ValidationResultProvider')

    def test_debug_signing_and_wrong_certificate_are_rejected_for_store(self):
        digest = 'a1' * 32
        template = ('Verified using v2 scheme (APK Signature Scheme v2): true\n'
                    'Signer #1 certificate DN: CN={}\n'
                    f'Signer #1 certificate SHA-256 digest: {digest}\n')
        valid = template.format('Release')
        debug = template.format('Android Debug')
        delivery.check_signer('trial', debug, '')
        delivery.check_signer('store', valid, ':'.join(['A1'] * 32))
        for data, expected in ((debug, digest), (valid, ''), (valid, 'bb' * 32),
                               (valid.replace('true', 'false'), digest),
                               (valid + valid, digest)):
            with self.subTest(expected=expected), self.assertRaises(ValueError):
                delivery.check_signer('store', data, expected)

    def test_store_bundle_is_an_explicit_addition_to_the_ordinary_apk(self):
        self.assertEqual(delivery.outputs('trial', False), ('apk',))
        self.assertEqual(delivery.outputs('unsigned', True), ('apk', 'appbundle'))
        self.assertEqual(delivery.outputs('store', True), ('apk', 'appbundle'))
        for mode in ('local', 'trial'):
            with self.subTest(mode=mode), self.assertRaises(ValueError):
                delivery.outputs(mode, True)

    def test_bundle_manifest_requires_the_production_identity_and_privacy_boundary(self):
        manifest = """<manifest xmlns:android="http://schemas.android.com/apk/res/android"
            package="app.nianxia.nianxia" android:versionCode="1" android:versionName="0.1.0">
            <uses-sdk android:minSdkVersion="24" android:targetSdkVersion="36"/>
            <uses-permission android:name="android.permission.RECORD_AUDIO"/>
            <uses-permission android:name="android.permission.INTERNET"/>
            <uses-permission android:name="android.permission.ACCESS_NETWORK_STATE"/>
            <uses-permission android:name="app.nianxia.nianxia.DYNAMIC_RECEIVER_NOT_EXPORTED_PERMISSION"/>
            <application android:allowBackup="false" android:label="念下"
                android:usesCleartextTraffic="false" android:fullBackupContent="@xml/backup_rules"
                android:dataExtractionRules="@xml/data_extraction_rules">
                <activity android:name="app.nianxia.nianxia.MainActivity"/>
            </application>
        </manifest>"""
        delivery.check_bundle_manifest(manifest, ('1', '0.1.0'))
        for old, new in [
            ('package="app.nianxia.nianxia"', 'package="app.nianxia.nianxia.test"'),
            ('"0.1.0"', '"0.2.0"'), ('"1"', '"2"'), ('"24"', '"25"'), ('"36"', '"35"'),
            ('"念下"', '"念下·体验"'), ('<application ', '<application android:debuggable="true" '),
            ('allowBackup="false"', 'allowBackup="true"'), ('android:usesCleartextTraffic="false"', ''),
            ('@xml/backup_rules', '@xml/other'), ('@xml/data_extraction_rules', '@xml/other'),
            ('MainActivity', 'ValidationResultProvider'), ('MainActivity', 'capture.CaptureService'),
            ('<application ', '<uses-permission-sdk-23 android:name="extra"/><application '),
            ('RECORD_AUDIO', 'READ_CONTACTS'),
        ]:
            with self.subTest(new=new), self.assertRaises(ValueError):
                delivery.check_bundle_manifest(manifest.replace(old, new), ('1', '0.1.0'))

    def test_bundle_native_page_alignment_and_module_set(self):
        def config(alignment):
            return {'optimizations': {'uncompressNativeLibraries': {
                'enabled': True, 'alignment': alignment}}}
        names = ['base/manifest/AndroidManifest.xml', 'base/res/xml/backup_rules.xml',
                 'base/res/xml/data_extraction_rules.xml']
        valid = config('PAGE_ALIGNMENT_16K')
        delivery.check_bundle_layout(valid, names)
        for settings, files in [({}, names), (config('PAGE_ALIGNMENT_4K'), names),
                                (valid, names[:-1]), (valid, names + [names[0]]),
                                (valid, names + ['experimental/manifest/AndroidManifest.xml'])]:
            with self.subTest(files=files), self.assertRaises(ValueError):
                delivery.check_bundle_layout(settings, files)

    def test_ordinary_apk_and_bundle_keep_the_same_version(self):
        self.assertEqual(delivery.apk_version(
            "package: name='app.nianxia.nianxia' versionCode='1' versionName='0.1.0'"),
            ('1', '0.1.0'))
        with self.assertRaises(ValueError):
            delivery.apk_version("package: name='app.nianxia.nianxia'")

    def test_snapshot_rejects_local_plugin_registrant_paths(self):
        delivery.check_build_paths(b'file:///tmp/nianxia-build-ABCD/.dart_tool/plugin.dart')
        for prefix in ('file:///Users/guest/', 'file:///home/runner/', 'file:///C:/Users/Guest/'):
            with self.subTest(prefix=prefix), self.assertRaises(ValueError):
                delivery.check_build_paths((prefix + 'checkout/.dart_tool/flutter_build/'
                                            'dart_plugin_registrant.dart').encode())

    def test_copy_includes_runtime_inputs_but_not_local_settings_or_test_packages(self):
        with tempfile.TemporaryDirectory() as raw:
            checkout = Path(raw)
            delivery.copy_sources(checkout)
            for name in ['lib/main.dart', 'assets/models.json', 'pubspec.lock',
                         'android/app/build.gradle', 'android/app/src/main/AndroidManifest.xml',
                         'android/app/src/release/AndroidManifest.xml']:
                self.assertEqual((checkout / name).read_bytes(), (delivery.ROOT / name).read_bytes())
            for name in ('android/local.properties', 'integration_test', '.git', 'docs',
                         'android/app/src/isolatedRelease', 'android/app/src/test', '.dart_tool', 'build'):
                self.assertFalse((checkout / name).exists())

    def test_keystore_inside_original_project_remains_rejected(self):
        with tempfile.TemporaryDirectory() as raw:
            root = Path(raw) / 'project'
            root.mkdir()
            outside = root.parent / 'demo.p12'
            outside.touch()
            inside = root / 'invalid.p12'
            inside.touch()
            link = root.parent / 'redirect.p12'
            link.symlink_to(inside)
            with mock.patch.object(delivery, 'ROOT', root):
                delivery.check_keystore(outside)
                for path in (inside, link, Path('relative.p12'), root.parent / 'missing.p12'):
                    with self.subTest(path=path), self.assertRaises(ValueError):
                        delivery.check_keystore(path)

    def test_declared_version_requires_one_explicit_build_number(self):
        self.assertEqual(delivery.declared_version("name: x\nversion: 0.1.0+2\n"),
                         ("2", "0.1.0"))
        self.assertEqual(delivery.declared_version(
            "version: '1.2.3-rc.1+42'  # trial\n  version: unused\n"),
            ("42", "1.2.3-rc.1"))
        for text in ("", "version: 0.1.0", "version: 1+2", "version: 1.0.1+0",
                     "version: 0.1.0+02", "version: 0.1.0+1x",
                     "version: 0.1.0+1\nversion: 0.1.0+2"):
            with self.subTest(text=text), self.assertRaisesRegex(ValueError, "pubspec"):
                delivery.declared_version(text)

    def test_rejects_stale_apk_even_during_a_trial_only_build(self):
        with tempfile.TemporaryDirectory() as work:
            root = Path(work)
            (root / 'pubspec.yaml').write_text('version: 0.1.0+8\n')
            (root / 'pubspec.lock').write_text('pinned')
            path = root / 'build/app/outputs/flutter-apk/app-release.apk'
            path.parent.mkdir(parents=True)
            path.write_bytes(b'outdated')
            old = root / 'build/delivery/nianxia-arm64-trial.apk'
            old.parent.mkdir()
            old.write_bytes(b'already verified')
            with mock.patch.object(delivery, 'ROOT', root), \
                    mock.patch.object(delivery.subprocess, 'run'), \
                    mock.patch.object(delivery.subprocess, 'check_output',
                                      return_value="versionCode='7' versionName='0.1.0'"):
                with self.assertRaisesRegex(ValueError, 'APK.*pubspec'):
                    delivery.build_outputs(root, ('apk',), 'trial', root)
            self.assertEqual(old.read_bytes(), b'already verified')
            self.assertEqual(list(old.parent.iterdir()), [old])

    def test_pair_compares_every_dex_library_and_flutter_asset_by_content(self):
        files = {
            'classes.dex': b'first', 'classes2.dex': b'second',
            'lib/arm64-v8a/libapp.so': b'dart',
            'lib/arm64-v8a/libexample.so': b'native',
            'assets/flutter_assets/fonts/example.otf': b'font',
            'assets/flutter_assets/assets/models.json': b'model',
        }

        def archive(entries, bundle):
            stream = io.BytesIO()
            with zipfile.ZipFile(stream, 'w', compression=zipfile.ZIP_DEFLATED if bundle
                                 else zipfile.ZIP_STORED) as target:
                for name, data in entries.items():
                    prefix = 'base/dex/' if name.endswith('.dex') else 'base/'
                    target.writestr(prefix + name if bundle else name, data)
                target.writestr('META-INF/build.txt', b'aab' if bundle else b'apk')
            stream.seek(0)
            return stream

        apk = archive(files, False)
        delivery.check_pair(apk, archive(files, True))
        for name in files:
            changed = dict(files)
            changed[name] = b'X' * len(changed[name])
            missing = dict(files)
            missing.pop(name)
            for variant in [changed, missing]:
                with self.subTest(name=name), self.assertRaisesRegex(ValueError, 'payload'):
                    delivery.check_pair(apk, archive(variant, True))
        extra = dict(files, **{'classes3.dex': b'extra'})
        with self.assertRaisesRegex(ValueError, 'payload'):
            delivery.check_pair(apk, archive(extra, True))
        with self.assertRaisesRegex(ValueError, 'payload'):
            delivery.check_pair(archive({}, False), archive({}, True))

    def test_pair_mismatch_keeps_both_previous_outputs(self):
        with tempfile.TemporaryDirectory() as work:
            root = Path(work)
            (root / 'pubspec.lock').write_text('pinned')
            (root / 'pubspec.yaml').write_text('version: 0.1.0+8\n')
            out = root / 'build/delivery'
            out.mkdir(parents=True)
            for suffix, source in [('apk', 'flutter-apk/app-release.apk'),
                                   ('aab', 'bundle/release/app-release.aab')]:
                path = root / 'build/app/outputs' / source
                path.parent.mkdir(parents=True, exist_ok=True)
                with zipfile.ZipFile(path, 'w') as archive:
                    archive.writestr('classes.dex' if suffix == 'apk' else
                                     'base/dex/classes.dex', suffix.encode())
                    prefix = '' if suffix == 'apk' else 'base/'
                    archive.writestr(prefix + 'lib/arm64-v8a/libapp.so', b'dart')
                    archive.writestr(prefix + 'assets/flutter_assets/assets/models.json', b'data')
                (out / f'nianxia-arm64-unsigned.{suffix}').write_bytes(b'previous')
            with mock.patch.object(delivery, 'ROOT', root), \
                    mock.patch.object(delivery.subprocess, 'run'), \
                    mock.patch.object(delivery, 'verify'), mock.patch.object(delivery, 'verify_bundle'):
                with self.assertRaisesRegex(ValueError, 'payloads differ'):
                    delivery.build_outputs(root, ('apk', 'appbundle'), 'unsigned', root)
            self.assertEqual([p.read_bytes() for p in out.iterdir()], [b'previous', b'previous'])

    def test_second_write_failure_restores_previous_pair_or_empty_directory(self):
        for existing in (False, True):
            with self.subTest(existing=existing), tempfile.TemporaryDirectory() as work:
                root = Path(work)
                (root / 'pubspec.lock').write_text('pinned')
                (root / 'pubspec.yaml').write_text('version: 0.1.0+8\n')
                out = root / 'build/delivery'
                out.mkdir(parents=True)
                for suffix, source in [('apk', 'flutter-apk/app-release.apk'),
                                       ('aab', 'bundle/release/app-release.aab')]:
                    path = root / 'build/app/outputs' / source
                    path.parent.mkdir(parents=True, exist_ok=True)
                    path.write_bytes(b'new')
                    if existing:
                        (out / f'nianxia-arm64-unsigned.{suffix}').write_bytes(b'previous')
                replace = Path.replace

                def fail_second(path, target):
                    if target.suffix == '.aab' and target.parent == out:
                        raise OSError('simulated replacement failure')
                    return replace(path, target)

                with mock.patch.object(delivery, 'ROOT', root), \
                        mock.patch.object(delivery.subprocess, 'run'), \
                        mock.patch.object(delivery, 'verify'), \
                        mock.patch.object(delivery, 'verify_bundle'), \
                        mock.patch.object(delivery, 'check_pair'), \
                        mock.patch.object(Path, 'replace', fail_second), \
                        mock.patch('builtins.print') as log:
                    with self.assertRaisesRegex(OSError, 'simulated replacement failure'):
                        delivery.build_outputs(root, ('apk', 'appbundle'), 'unsigned', root)
                self.assertEqual([p.read_bytes() for p in out.iterdir()],
                                 [b'previous', b'previous'] if existing else [])
                log.assert_not_called()

    def test_interrupted_immediately_after_rename_restores_previous_pair(self):
        with tempfile.TemporaryDirectory() as work:
            root = Path(work)
            out = root / 'delivery'
            out.mkdir()
            pair = [root / 'app.apk', root / 'app.aab']
            for path in pair:
                path.write_bytes(b'new')
                (out / path.name).write_bytes(b'old')
            replace = Path.replace

            def cancel(path, target):
                result = replace(path, target)
                if path == pair[0]:
                    raise KeyboardInterrupt()
                return result

            with mock.patch.object(delivery, 'ROOT', root), \
                    mock.patch.object(Path, 'replace', cancel), \
                    mock.patch('builtins.print') as log:
                with self.assertRaises(KeyboardInterrupt):
                    delivery.publish_verified(out, pair, 'unsigned')
            self.assertEqual([p.read_bytes() for p in out.iterdir()], [b'old', b'old'])
            log.assert_not_called()

    def test_another_publisher_cannot_interleave_the_same_pair(self):
        with tempfile.TemporaryDirectory() as work:
            root = Path(work)
            out = root / 'delivery'
            out.mkdir()

            def pair(label):
                folder = root / label
                folder.mkdir()
                files = [folder / 'pair.apk', folder / 'pair.aab']
                for path in files:
                    path.write_text(label)
                return files

            first, second = pair('one'), pair('two')
            replace = Path.replace

            def concurrent(path, target):
                result = replace(path, target)
                if path == first[0]:
                    with self.assertRaisesRegex(ValueError, 'already publishing'):
                        delivery.publish_verified(out, second, 'unsigned')
                return result

            with mock.patch.object(delivery, 'ROOT', root), \
                    mock.patch.object(Path, 'replace', concurrent), \
                    mock.patch('builtins.print') as log:
                delivery.publish_verified(out, first, 'unsigned')
                self.assertEqual({p.read_text() for p in out.iterdir()}, {'one'})
                self.assertEqual(log.call_count, 2)
                delivery.publish_verified(out, second, 'unsigned')
                self.assertEqual({p.read_text() for p in out.iterdir()}, {'two'})
                self.assertEqual(log.call_count, 4)

    def test_rollback_failure_reports_recoverable_backups_and_no_success(self):
        with tempfile.TemporaryDirectory() as work:
            root = Path(work)
            out = root / 'delivery'
            out.mkdir()
            staged = [root / suffix for suffix in ('release.apk', 'release.aab')]
            for path in staged:
                path.write_bytes(b'new')
                (out / path.name).write_bytes(b'old')
            replace = Path.replace

            def fail_twice(path, target):
                if path.suffix == '.aab' or path.parent.name.startswith('.previous-'):
                    raise OSError('cannot replace file')
                return replace(path, target)

            with mock.patch.object(delivery, 'ROOT', root), \
                    mock.patch.object(Path, 'replace', fail_twice), \
                    mock.patch('builtins.print') as log:
                with self.assertRaisesRegex(OSError, 'Recover previous delivery') as caught:
                    delivery.publish_verified(out, staged, 'unsigned')
            log.assert_not_called()
            previous, = out.glob('.previous-*')
            self.assertIn(str(previous.relative_to(root)), str(caught.exception))
            for path in staged:
                self.assertEqual((previous / path.name).read_bytes(), b'old')

    def test_linked_delivery_directory_is_rejected_before_staging(self):
        for parent in (False, True):
            with self.subTest(parent=parent), tempfile.TemporaryDirectory() as work:
                root = Path(work)
                (root / 'pubspec.yaml').write_text('version: 0.1.0+2\n')
                outside = root / 'unrelated'
                outside.mkdir()
                link = root / 'build' if parent else root / 'build/delivery'
                link.parent.mkdir(exist_ok=True)
                link.symlink_to(outside, target_is_directory=True)
                with mock.patch.object(delivery, 'ROOT', root), \
                        mock.patch.object(delivery.tempfile, 'TemporaryDirectory',
                                          side_effect=AssertionError('staged outside delivery')), \
                        self.assertRaisesRegex(ValueError, 'regular delivery directory'):
                    delivery.build_outputs(root, ['apk'], 'trial', None)
                self.assertEqual(list(outside.iterdir()), [])

    def test_no_follow_symlink_or_replace_directory_even_after_first_check(self):
        for symlink in (False, True):
            with self.subTest(symlink=symlink), tempfile.TemporaryDirectory() as work:
                root = Path(work)
                out = root / 'delivery'
                out.mkdir()
                outside = root / 'other'
                outside.write_bytes(b'untouched')
                first, second = root / 'first.apk', root / 'second.aab'
                first.write_bytes(b'new')
                second.write_bytes(b'new')
                (out / first.name).write_bytes(b'old')
                unsafe = out / second.name
                if symlink:
                    unsafe.symlink_to(outside)
                else:
                    unsafe.mkdir()
                with mock.patch.object(delivery, 'ROOT', root), \
                        self.assertRaisesRegex(ValueError, 'regular'):
                    delivery.publish_verified(out, [first, second], 'unsigned')
                self.assertEqual((out / first.name).read_bytes(), b'old')
                self.assertEqual(outside.read_bytes(), b'untouched')
                self.assertTrue(unsafe.is_symlink() if symlink else unsafe.is_dir())
                self.assertEqual(set(out.iterdir()), {out / first.name, unsafe})

    def test_reports_all_digests_only_once_the_whole_delivery_is_visible(self):
        for mode, names in [('trial', ['trial.apk']), ('unsigned', ['app.apk', 'app.aab'])]:
            with self.subTest(mode=mode), tempfile.TemporaryDirectory() as work:
                root = Path(work)
                out = root / 'delivery'
                out.mkdir()
                staged = [root / name for name in names]
                for path in staged:
                    (out / path.name).write_bytes(b'old')
                    path.write_bytes(path.name.encode())
                receipts = []

                def observe(line):
                    self.assertEqual({path.name for path in out.iterdir()}, set(names))
                    for path in out.iterdir():
                        self.assertEqual(path.read_bytes(), path.name.encode())
                    receipts.append(line)

                with mock.patch.object(delivery, 'ROOT', root), \
                        mock.patch('builtins.print', side_effect=observe):
                    delivery.publish_verified(out, staged, mode)
                self.assertEqual(len(receipts), len(staged))
                for line, path in zip(receipts, staged):
                    self.assertIn(str(Path('delivery') / path.name), line)
                    self.assertTrue(line.endswith(hashlib.sha256(path.name.encode()).hexdigest()))

    def test_second_check_failure_does_not_publish_an_unverified_pair(self):
        with tempfile.TemporaryDirectory() as raw:
            root = Path(raw)
            (root / 'pubspec.lock').write_text('frozen')
            (root / 'pubspec.yaml').write_text('version: 0.1.0+1\n')
            out = root / 'build/delivery'
            out.mkdir(parents=True)
            for extension, source in (('apk', 'flutter-apk/app-release.apk'),
                                      ('aab', 'bundle/release/app-release.aab')):
                path = root / 'build/app/outputs' / source
                path.parent.mkdir(parents=True, exist_ok=True)
                path.write_bytes(b'new')
                (out / f'nianxia-arm64-unsigned.{extension}').write_bytes(b'previous')
            with mock.patch.object(delivery, 'ROOT', root), \
                    mock.patch.object(delivery.subprocess, 'run'), \
                    mock.patch.object(delivery, 'verify'), \
                    mock.patch.object(delivery, 'verify_bundle', side_effect=ValueError('rejected')):
                with self.assertRaisesRegex(ValueError, 'rejected'):
                    delivery.build_outputs(root, ('apk', 'appbundle'), 'unsigned', root / 'build-tools/36.0.0')
            self.assertEqual([p.read_bytes() for p in out.iterdir()], [b'previous', b'previous'])

    def test_no_unexpected_assets_credentials_or_gated_native_library(self):
        for filename in ('assets/secret.wav', 'assets/a.DB', 'assets/b.sqlite', 'res/raw/x.jks',
                         'assets/models/x.onnx', 'lib/arm64-v8a/libnianxia_age_spike.so'):
            with self.subTest(filename=filename), self.assertRaises(ValueError):
                delivery.check_files(['assets/a.txt', filename])

    def test_device_transfer_and_cloud_exclusions_are_independent(self):
        exclusions = ''.join(f'E: exclude (line=1)\n  A: domain="{domain}"\n  A: path="."\n'
                             for domain in delivery.DOMAINS)
        xml = 'E: cloud-backup (line=1)\n' + exclusions + 'E: device-transfer (line=2)\n'
        scopes = ('cloud-backup', 'device-transfer')
        delivery.check_backup(xml + exclusions, scopes)
        with self.assertRaises(ValueError):
            delivery.check_backup(xml, scopes)
        with self.assertRaises(ValueError):
            delivery.check_backup(xml + exclusions.replace('path="."', 'path="subdir"', 1), scopes)

    def test_all_loadable_segments_must_support_16_kib_pages(self):
        def elf(align, offset=0):
            data = bytearray(64 + 2 * 56)
            data[:6] = b'\x7fELF\x02\x01'
            struct.pack_into('<H', data, 18, 183)
            struct.pack_into('<Q', data, 32, 64)
            struct.pack_into('<HH', data, 54, 56, 2)
            for start, alignment in [(64, 65536), (120, align)]:
                struct.pack_into('<I4xQQ24xQ', data, start, 1, offset, 0, alignment)
            return io.BytesIO(data)

        delivery.check_library(elf(16384))
        for invalid in (elf(4096), elf(16384, 4096), elf(24576), io.BytesIO(b'bad')):
            with self.assertRaises(ValueError):
                delivery.check_library(invalid)


if __name__ == '__main__':
    unittest.main()
