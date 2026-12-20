import io
import json
from pathlib import Path
import re
import tempfile
import unittest
from unittest import mock
import zipfile

from tool import prepare_ios_release as release


def snapshot(extra=None):
    buffer = io.BytesIO()
    with zipfile.ZipFile(buffer, 'w') as archive:
        for name in ('.metadata', 'lib/main.dart', 'assets/models.json', 'pubspec.yaml',
                     'pubspec.lock', 'ios/Podfile.lock', 'ios/Runner/PrivacyInfo.xcprivacy'):
            archive.writestr(name, (release.ROOT / name).read_bytes())
        if extra:
            archive.writestr(extra, 'unexpected')
    return buffer.getvalue()


class PrepareIosReleaseTests(unittest.TestCase):
    def test_production_copy_preserves_version_assets_and_removes_only_dev_block(self):
        source = (release.ROOT / 'pubspec.yaml').read_text()
        output = release.production_pubspec(source)
        self.assertNotIn('integration_test:', output)
        self.assertNotIn('dev_dependencies:', output)
        self.assertEqual(output, source[:source.index('dev_dependencies:')] +
                         source[source.index('\nflutter:') + 1:])
        for invalid in [source.replace('dev_dependencies:', 'other:'),
                        source + 'dev_dependencies:\n', source.replace('integration_test:', 'other:')]:
            with self.assertRaises(ValueError):
                release.production_pubspec(invalid)

    def test_lock_requires_all_direct_packages_and_exact_pins(self):
        root = (release.ROOT / 'pubspec.lock').read_text()
        prod = re.sub(r'(?ms)^  \w+:\n    dependency: "direct dev".*?(?=^  \w+:|^sdks:)', '', root)
        self.assertGreater(release.check_lock(root, prod), 5)
        for broken in (root, prod.replace('sha256:', 'sha256: changed', 1),
                       prod.replace('version: "', 'version: "99.', 1),
                       prod.replace('  record:', '  renamed:'),
                       prod.replace('  record:', '  share_plus:'),
                       re.sub(r'(?ms)^  record:.*?(?=^  \w+:)', '', prod), ''):
            with self.assertRaises(ValueError):
                release.check_lock(root, broken)

    def test_temporary_tree_never_reuses_a_directory_or_follows_archive_paths(self):
        with tempfile.TemporaryDirectory() as root:
            parent = Path(root)
            out = parent / 'build'
            out.mkdir()
            marker = out / 'marker'
            marker.write_text('old')
            with self.assertRaises(FileExistsError):
                release.extract(snapshot(), out)
            self.assertEqual(marker.read_text(), 'old')
            with self.assertRaises(ValueError):
                release.extract(snapshot('../marker'), parent / 'new')
            self.assertFalse((parent / 'marker').exists())
            with self.assertRaises(ValueError):
                release.extract(snapshot('integration_test/entry.dart'), parent / 'extra')
            prepared = parent / 'prepared'
            release.extract(snapshot(), prepared)
            self.assertTrue((prepared / 'ios/Podfile.lock').is_file())
            self.assertNotIn('integration_test:', (prepared / 'pubspec.yaml').read_text())

    def test_dev_plugin_is_rejected_in_each_generated_file(self):
        with tempfile.TemporaryDirectory() as temp:
            folder = Path(temp)
            plugins = folder / '.flutter-plugins-dependencies'
            def registry(name, dev):
                plugins.write_text(json.dumps({'plugins': {'ios': [
                    {'name': name, 'dev_dependency': dev, 'native_build': True}
                ]}}))
            reg = folder / 'ios/Runner/GeneratedPluginRegistrant.m'
            reg.parent.mkdir(parents=True)
            reg.write_text('RegisterAudio();')
            package = folder / release.PACKAGE
            package.parent.mkdir(parents=True)
            package.write_text('.package(name: "record_ios", path: "../record_ios")')
            registry('record_ios', False)
            release.check_plugins(folder)
            for name, dev in [('integration_test', False), ('mystery', True)]:
                registry(name, dev)
                with self.assertRaises(ValueError):
                    release.check_plugins(folder)
            registry('record_ios', False)
            for file, token in [(reg, 'IntegrationTestPlugin'), (package, 'integration_test')]:
                source = file.read_text()
                file.write_text(source + token)
                with self.assertRaises(ValueError):
                    release.check_plugins(folder)
                file.write_text(source)

    def test_configuration_rejects_placeholder_packages_cocoa_drift_and_stale_plugins(self):
        with tempfile.TemporaryDirectory() as work:
            base = Path(work)
            app = base / 'ios'
            (app / 'Runner').mkdir(parents=True)
            (app / 'Pods').mkdir()
            registration = app / 'Runner/GeneratedPluginRegistrant.m'
            classes = ['AudioSessionPlugin', 'FilePickerPlugin', 'FlutterSecureStorageDarwinPlugin',
                       'JustAudioPlugin', 'QuickActionsPlugin', 'RecordIosPlugin', 'FPPSharePlusPlugin']
            lines = [
                f'[{name} registerWithRegistrar:[registry registrarForPlugin:@"{name}"]];'
                for name in classes
            ]
            registration.write_text('\n'.join(lines))
            metadata = base / '.flutter-plugins-dependencies'
            native = ['audio_session', 'file_picker_darwin', 'flutter_secure_storage_darwin',
                      'just_audio', 'quick_actions_ios', 'record_ios', 'share_plus', 'sherpa_onnx_ios']
            plugins = [{'name': name, 'native_build': True, 'dev_dependency': False}
                       for name in [*native, 'onnxruntime']]
            plugins.append({'name': 'path_provider_foundation', 'native_build': False})
            metadata.write_text(json.dumps({
                'plugins': {'ios': plugins}, 'swift_package_manager_enabled': {'ios': True}
            }))
            package = base / release.PACKAGE
            package.parent.mkdir(parents=True)
            lock = app / 'Podfile.lock'
            manifest = app / 'Pods/Manifest.lock'
            lock.write_text('onnxruntime')
            manifest.write_bytes(lock.read_bytes())
            dependencies = [*native, 'FlutterFramework']
            packages = ', '.join(f'.package(name: "{name}", path: "x")' for name in dependencies)
            targets = ', '.join(
                f'.product(name: "{name.replace("_", "-")}", package: "{name}")'
                for name in dependencies
            )
            good = packages + '\n' + targets
            package.write_text(good)
            (base / '.nianxia-revision').write_text('f' * 40)
            with mock.patch.object(release.subprocess, 'check_output', return_value=b'onnxruntime') as git:
                release.check_configuration(base)
                for stale in ['dependencies: []', good.replace('record_ios', 'other'),
                              good + ', .package(name: "old", path: "z")', packages,
                              good.replace('record-ios', 'unexpected'),
                              good + ', .product(name: "old", package: "old")']:
                    package.write_text(stale)
                    with self.subTest(package=stale[:30]), self.assertRaises(ValueError):
                        release.check_configuration(base)
                package.write_text(good)
                for stale in [lines[1:], lines + lines[:1], ['// no actual registration'],
                              [line.replace('RecordIosPlugin', 'UnreviewedPlugin') for line in lines]]:
                    registration.write_text('\n'.join(stale))
                    with self.assertRaises(ValueError):
                        release.check_configuration(base)
                registration.write_text('\n'.join(lines))
                manifest.write_text('changed')
                with self.assertRaises(ValueError):
                    release.check_configuration(base)
                lock.write_text('changed')
                with self.assertRaises(ValueError):
                    release.check_configuration(base)
                git.assert_called_with(['git', 'show', 'f' * 40 + ':ios/Podfile.lock'], cwd=release.ROOT)
                (base / '.nianxia-revision').write_text('HEAD')
                git.reset_mock()
                with self.assertRaises(ValueError):
                    release.check_configuration(base)
                git.assert_not_called()

    def test_prepare_uses_the_committed_source_and_offline_resolution(self):
        with tempfile.TemporaryDirectory() as temp:
            out = Path(temp) / 'prepared'
            with mock.patch.object(release.subprocess, 'check_output',
                                   side_effect=[b'f' * 40 + b'\n', snapshot()]) as git, \
                    mock.patch.object(release.subprocess, 'run') as run, \
                    mock.patch.object(release, 'check_plugins'), \
                    mock.patch.object(release, 'check_lock', return_value=8):
                release.prepare(out)
            self.assertEqual((out / '.nianxia-revision').read_text().strip(), 'f' * 40)
            self.assertIn('archive', git.call_args_list[1][0][0])
            self.assertIn('f' * 40, git.call_args_list[1][0][0])
            self.assertEqual(run.call_args[0][0], ['flutter', 'pub', 'get', '--offline'])
            self.assertEqual(run.call_args.kwargs['cwd'], out)
