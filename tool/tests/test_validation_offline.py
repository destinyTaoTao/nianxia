import importlib.util
from pathlib import Path
import subprocess
import unittest
from unittest.mock import patch

spec = importlib.util.spec_from_file_location('offline_runner', Path(__file__).resolve().parents[1] / 'run_isolated_validation.py')
runner = importlib.util.module_from_spec(spec)
spec.loader.exec_module(runner)

class OfflineValidationTest(unittest.TestCase):
    def exercise(self, phone=False, failure=False):
        calls = []
        state = {'airplane': '0', 'wifi': 'enabled'}
        def run(args, **kwargs):
            calls.append(args)
            if 'getprop' in args:
                out = '0' if phone else '1'
            elif args[-3:] == ['global', 'airplane_mode_on', 'unused']:
                raise AssertionError('Malformed settings read')
            elif 'settings' in args:
                out = state['airplane']
            elif 'status' in args:
                out = 'Wifi is ' + state['wifi']
            elif 'airplane-mode' in args:
                state['airplane'] = '1' if args[-1] == 'enable' else '0'
                out = ''
            elif 'wifi' in args:
                state['wifi'] = 'disabled' if args[-1] == 'disable' else 'enabled'
                out = ''
            elif 'connectivity' in args:
                if failure: raise runner.ValidationError('controlled disconnect failure')
                out = 'Active default network: none'
            else: out = ''
            return subprocess.CompletedProcess(args, 0, out, '')
        with patch.object(runner, 'run', side_effect=run):
            if phone or failure:
                with self.assertRaises(runner.ValidationError):
                    runner.disconnect_validation_emulator(['adb', '-s', 'test'])
            else:
                snapshot = runner.disconnect_validation_emulator(['adb', '-s', 'test'])
                self.assertEqual(state, {'airplane': '1', 'wifi': 'disabled'})
                runner.restore_validation_network(['adb', '-s', 'test'], snapshot)
        self.assertEqual(state, {'airplane': '0', 'wifi': 'enabled'})
        return calls

    def api24(self, state=None, *, after=False):
        readings = {
            'ro.kernel.qemu': '1', 'ro.build.version.sdk': '24',
            'airplane_mode_on': '1', 'wifi': 'Wi-Fi is disabled\nother text',
            'connectivity': 'Active default network: none\n',
        }

        def read(args, **kwargs):
            self.assertFalse(any(cmd in args for cmd in ('svc', 'cmd', 'put', 'broadcast')))
            return subprocess.CompletedProcess(args, 0, readings[args[-1]], '')

        with patch.object(runner, 'run', side_effect=read):
            if not after:
                readings.update(state or {})
            result = runner.disconnect_validation_emulator(['adb', '-s', 'test'])
            if after:
                readings.update(state or {})
            runner.restore_validation_network(['adb', '-s', 'test'], result)

    def test_api24_already_offline_is_read_only(self):
        self.api24()

    def test_api24_rejects_ambiguous_or_changed_network_state_before_and_after(self):
        for key, value in (
                ('ro.kernel.qemu', '0'), ('airplane_mode_on', '0'),
                ('wifi', 'Wi-Fi is enabled'), ('wifi', 'unknown'),
                ('connectivity', 'Active default network: 101'),
                ('connectivity', 'Active default network: none\nActive default network: 101'),
                ('connectivity', 'unable to read')):
            for after in (False, True):
                with self.subTest(key=key, value=value, after=after):
                    with self.assertRaises(runner.ValidationError):
                        self.api24({key: value}, after=after)

    def test_restores_exact_original_states_after_success(self):
        self.exercise()

    def test_restores_after_disconnect_failure(self):
        self.exercise(failure=True)

    def test_never_changes_real_phone_settings(self):
        calls = self.exercise(phone=True)
        self.assertFalse(any('airplane-mode' in call or 'svc' in call for call in calls))


class FixtureTargetTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        path = (Path(__file__).resolve().parents[2] / 'docs' / 'validation' /
                '2026-11-28-android-offline' / 'stage_fixtures.py')
        loader = importlib.util.spec_from_file_location('fixtures', path)
        cls.fixtures = importlib.util.module_from_spec(loader)
        loader.loader.exec_module(cls.fixtures)

    def verify(self, profile='api24', name='nianxia-compat-24', sdk='24',
               qemu='1', page='4096', packages='package:app.nianxia.nianxia.trial'):
        outputs = {
            'name': name + '\nOK', 'ro.kernel.qemu': qemu,
            'ro.build.version.sdk': sdk, 'PAGESIZE': page,
            'app.nianxia.nianxia': packages,
        }
        self.fixtures.require_dedicated_avd(lambda *args: outputs[args[-1]], profile)

    def test_profiles_are_explicit_and_bound_to_the_expected_emulator(self):
        self.verify()
        self.verify(None, 'nianxia-acceptance-runtime', sdk='36', packages='')
        self.verify('api35-16k', 'nianxia-compat-35', sdk='35', page='16384')
        for kwargs in (
                {'name': ''}, {'name': 'nianxia-acceptance-runtime'},
                {'profile': None}, {'sdk': '35'}, {'qemu': '0'},
                {'profile': 'api35-16k', 'name': 'nianxia-compat-35', 'sdk': '35'},
                {'packages': 'package:app.nianxia.nianxia.test\npackage:app.nianxia.nianxia'},
                {'packages': 'package:app.nianxia.nianxia.unrecognized'}):
            with self.subTest(args=kwargs):
                with self.assertRaises(SystemExit):
                    self.verify(**kwargs)
