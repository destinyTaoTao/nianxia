import hashlib
import json
import os
from pathlib import Path
import tempfile
import unittest
import zipfile

from tool import package_offline_models as packaging


class OfflineModelsTest(unittest.TestCase):
    def setUp(self):
        work = tempfile.TemporaryDirectory()
        self.addCleanup(work.cleanup)
        self.root = Path(work.name)
        self.assets = self.root / 'assets'
        self.assets.mkdir()
        self.inputs = self.root / 'fixtures'
        self.dest = self.root / 'models.zip'
        self.files = {}
        self.specs = json.loads((packaging.ASSETS / 'models.json').read_text())
        self.expected = {}
        for spec in self.specs:
            directory = self.inputs / f"{spec['id']}-{spec['version']}"
            directory.mkdir(parents=True)
            for item in spec['files']:
                body = f"{spec['id']} {item['name']}".encode()
                item.update(bytes=len(body), sha256=hashlib.sha256(body).hexdigest())
                path = directory / item['name']
                path.write_bytes(body)
                self.files[spec['id'], item['name']] = path
                (directory / 'private-note.wav').write_bytes(b'never package this')
            (directory / '.ready').touch()
        (self.inputs / 'secret.txt').write_text('not a fixture')
        self.manifest = self.assets / 'models.json'
        self.manifest.write_text(json.dumps(self.specs))
        (self.assets / 'licenses').mkdir()
        for name in ['BGE-LICENSE.txt', 'FunASR-MODEL-LICENSE.txt']:
            (self.assets / 'licenses' / name).write_text(name)
            self.expected['来源与许可/' + name] = name.encode()

    def package(self):
        return packaging.build(self.inputs, self.dest, assets=self.assets)

    def test_exact_contents_and_stable_output_without_machine_metadata(self):
        digest = self.package()
        self.assertEqual(digest, hashlib.sha256(self.dest.read_bytes()).hexdigest())
        with zipfile.ZipFile(self.dest) as bundle:
            self.expected.update({
                '来源与许可/models.json': self.manifest.read_bytes(),
                '语音转文字/model.int8.onnx': b'sensevoice model.int8.onnx',
                '语音转文字/tokens.txt': b'sensevoice tokens.txt',
                '按意思查找/model_int8.onnx': b'bge model.int8.onnx',
                '按意思查找/vocab.txt': b'bge vocab.txt',
            })
            self.assertCountEqual(bundle.namelist(), [*self.expected, '导入说明.txt'])
            guide = bundle.read('导入说明.txt').decode('utf-8-sig')
            for name, expected in self.expected.items():
                self.assertEqual(bundle.read(name), expected)
                if not name.startswith('来源与许可'):
                    self.assertIn(hashlib.sha256(expected).hexdigest(), guide)
            self.assertIn('无需解压', guide)
            self.assertIn('从文件导入', guide)
            self.assertNotIn(str(self.root), guide)
            self.assertIn('model_int8.onnx', guide)
            self.assertIsNone(bundle.testzip())
        self.dest = self.root / 'repeat.zip'
        os.utime(self.files['sensevoice', 'tokens.txt'], (1, 1))
        self.assertEqual(self.package(), digest)

    def test_corrupt_and_truncated_assets_leave_no_partial_package(self):
        path = self.files['bge', 'vocab.txt']
        for bad in [b'x' * path.stat().st_size, b'']:
            with self.subTest(size=len(bad)):
                path.write_bytes(bad)
                with self.assertRaises(ValueError):
                    self.package()
                self.assertFalse(self.dest.exists())
                self.assertEqual(set(self.root.iterdir()), {self.inputs, self.assets})

    def test_missing_license_and_unexpected_model_are_not_published(self):
        (self.assets / 'licenses/BGE-LICENSE.txt').unlink()
        with self.assertRaises(FileNotFoundError):
            self.package()
        self.assertFalse(self.dest.exists())
        self.specs[0]['files'][0]['name'] = '../secret.txt'
        self.manifest.write_text(json.dumps(self.specs))
        with self.assertRaises(ValueError):
            self.package()
        self.assertFalse(self.dest.exists())

    def test_an_empty_license_or_duplicate_vocabulary_is_not_published(self):
        (self.assets / 'licenses/BGE-LICENSE.txt').write_bytes(b' ')
        with self.assertRaisesRegex(ValueError, 'Empty license'):
            self.package()
        self.specs[0]['files'].append(self.specs[0]['files'][1])
        self.manifest.write_text(json.dumps(self.specs))
        with self.assertRaisesRegex(ValueError, 'asset list'):
            self.package()
        self.assertFalse(self.dest.exists())

    def test_existing_output_and_links_are_never_replaced(self):
        self.dest.write_bytes(b'existing')
        with self.assertRaises(FileExistsError):
            self.package()
        self.assertEqual(self.dest.read_bytes(), b'existing')
        self.dest.unlink()
        self.dest.symlink_to(self.root / 'missing')
        with self.assertRaises(FileExistsError):
            self.package()
        self.assertTrue(self.dest.is_symlink())
        self.assertFalse((self.root / 'missing').exists())
