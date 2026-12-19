import io
from pathlib import Path
import struct
import tempfile
import unittest
from unittest import mock
import xml.etree.ElementTree as ET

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

    def test_second_check_failure_does_not_publish_an_unverified_pair(self):
        with tempfile.TemporaryDirectory() as raw:
            root = Path(raw)
            (root / 'pubspec.lock').write_text('frozen')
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
                    mock.patch.object(delivery.subprocess, 'check_output',
                                      return_value="versionCode='1' versionName='0.1.0'"), \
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
