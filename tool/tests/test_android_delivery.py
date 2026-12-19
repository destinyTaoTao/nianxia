import io
from pathlib import Path
import struct
import unittest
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
