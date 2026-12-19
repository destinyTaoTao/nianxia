import json
from pathlib import Path
import plistlib
import shutil
import subprocess
import sys
import tempfile
import unittest
import xml.etree.ElementTree as ET


ROOT = Path(__file__).resolve().parents[2]


@unittest.skipUnless(shutil.which('plutil'), 'OpenStep build settings require Apple plutil')
class IosIsolatedConfigurationTest(unittest.TestCase):
    def setUp(self):
        parsed = subprocess.run(['plutil', '-convert', 'json', '-o', '-',
                                 str(ROOT / 'ios/Runner.xcodeproj/project.pbxproj')],
                                check=True, capture_output=True, text=True)
        objects = json.loads(parsed.stdout)['objects']
        runner = next(v for v in objects.values()
                      if v.get('isa') == 'PBXNativeTarget' and v.get('name') == 'Runner')
        self.objects = objects
        self.runner = runner
        ids = objects[runner['buildConfigurationList']]['buildConfigurations']
        self.configs = {objects[i]['name']: objects[i] for i in ids}

    def test_calendar_validation_has_the_same_source_in_app_and_tests(self):
        for name in ('Runner', 'RunnerTests'):
            target = next(v for v in self.objects.values()
                          if v.get('isa') == 'PBXNativeTarget' and v.get('name') == name)
            phase = next(self.objects[i] for i in target['buildPhases']
                         if self.objects[i]['isa'] == 'PBXSourcesBuildPhase')
            files = [self.objects[self.objects[i]['fileRef']]['path'] for i in phase['files']]
            self.assertEqual(files.count('CalendarDraft.swift'), 1, name)

    @unittest.skipUnless(sys.platform == 'darwin' and shutil.which('swiftc'), 'Swift compiler required')
    def test_calendar_draft_without_event_store(self):
        with tempfile.TemporaryDirectory() as scratch:
            binary = Path(scratch) / 'calendar-check'
            subprocess.run([
                'swiftc', '-swift-version', '5', '-parse-as-library', '-warnings-as-errors',
                '-DNIANXIA_HOST_CHECK', ROOT / 'ios/Runner/CalendarDraft.swift',
                ROOT / 'ios/RunnerTests/RunnerTests.swift', '-o', binary,
            ], check=True, timeout=90)
            subprocess.run([binary], check=True, timeout=10)

    def test_isolated_schemes_resolve_test_bundle_without_changing_runner_identity(self):
        configs = {name: config['buildSettings'] for name, config in self.configs.items()}
        for mode in ('Debug', 'Profile', 'Release'):
            self.assertEqual(configs[mode]['PRODUCT_BUNDLE_IDENTIFIER'], 'app.nianxia.nianxia')
            self.assertIn(f'{mode}-isolated', configs, '缺少隔离构建配置')
            self.assertEqual(configs[f'{mode}-isolated']['PRODUCT_BUNDLE_IDENTIFIER'],
                             'app.nianxia.nianxia.test')
        scheme = ROOT / 'ios/Runner.xcodeproj/xcshareddata/xcschemes/isolated.xcscheme'
        self.assertTrue(scheme.exists(), '缺少共享隔离scheme')
        tree = ET.parse(scheme)
        self.assertEqual(tree.find('LaunchAction').attrib['buildConfiguration'], 'Debug-isolated')
        self.assertEqual(tree.find('ArchiveAction').attrib['buildConfiguration'], 'Release-isolated')

    def test_runner_includes_reasons_for_private_storage_and_restore_checks(self):
        phases = [self.objects[i] for i in self.runner['buildPhases']]
        resources = next(p for p in phases if p['isa'] == 'PBXResourcesBuildPhase')
        files = [self.objects[self.objects[i]['fileRef']].get('path') for i in resources['files']]
        self.assertEqual(files.count('PrivacyInfo.xcprivacy'), 1)
        data = plistlib.loads((ROOT / 'ios/Runner/PrivacyInfo.xcprivacy').read_bytes())
        self.assertIs(data['NSPrivacyTracking'], False)
        reasons = {item['NSPrivacyAccessedAPIType']: set(item['NSPrivacyAccessedAPITypeReasons'])
                   for item in data['NSPrivacyAccessedAPITypes']}
        self.assertEqual(reasons, {
            'NSPrivacyAccessedAPICategoryFileTimestamp': {'C617.1', '3B52.1'},
            'NSPrivacyAccessedAPICategoryDiskSpace': {'E174.1'},
            'NSPrivacyAccessedAPICategorySystemBootTime': {'35F9.1'},
        })

    def test_every_configuration_uses_its_own_pods_and_keeps_the_ffi_entry_point(self):
        for name, config in self.configs.items():
            reference = self.objects[config['baseConfigurationReference']]
            config_file = ROOT / 'ios' / reference['path']
            contents = config_file.read_text()
            self.assertIn(f'Pods-Runner.{name.lower()}.xcconfig"', contents, name)
            self.assertIn('#include "Runtime.xcconfig"', contents, name)
        common = (ROOT / 'ios/Flutter/Runtime.xcconfig').read_text()
        self.assertIn('#include "Generated.xcconfig"', common)
        self.assertIn('OTHER_LDFLAGS = $(inherited) -Wl,-u,_OrtGetApiBase', common)
        flags = [line.split('=', 1)[1].split() for line in common.splitlines()
                 if line.startswith('OTHER_LDFLAGS =')]
        self.assertEqual(len(flags), 1)
        self.assertIn('-Wl,-u,_SherpaOnnxCreateOfflineRecognizer', flags[0])


class IosRuntimeSourceTest(unittest.TestCase):
    def test_onnx_pods_use_hash_pinned_matching_releases(self):
        podfile = (ROOT / 'ios/Podfile').read_text()
        for name, host in (('onnxruntime-c', 'api.nuget.org'),
                           ('onnxruntime-objc', 'codeload.github.com')):
            path = f'Specs/{name}.podspec.json'
            spec = json.loads((ROOT / 'ios' / path).read_text())
            self.assertIn(f"pod '{name}', :podspec => '{path}'", podfile)
            self.assertEqual(spec['name'], name)
            self.assertEqual(spec['version'], '1.15.1')
            self.assertTrue(spec['source']['http'].startswith(f'https://{host}/'))
            self.assertRegex(spec['source']['sha256'], r'^[a-f0-9]{64}$')


if __name__ == '__main__':
    unittest.main()
