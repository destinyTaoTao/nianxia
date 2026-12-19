import json
import hashlib
import os
import re
from contextlib import redirect_stderr
from io import StringIO
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import time
import unittest
from types import SimpleNamespace
from unittest.mock import patch
import uuid

from tool import run_isolated_validation as validation


RUNNER = Path(__file__).resolve().parents[1] / 'run_isolated_validation.py'


class IsolatedValidationRunnerTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        # Separate subprocess suites and real AVDs use independent serials.
        cls.emulator = f'nianxia-fixture-{uuid.uuid4().hex}'
        cls.second_emulator = f'{cls.emulator}-other'
        for serial in (cls.emulator, cls.second_emulator):
            cls.addClassCleanup(validation.validation_lock_path(serial).unlink, missing_ok=True)

    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name).resolve()
        self.addCleanup(validation.workspace_lock_path(self.root).unlink, missing_ok=True)
        (self.root / 'tool').mkdir()
        if RUNNER.exists():
            shutil.copyfile(RUNNER, self.root / 'tool' / RUNNER.name)
        for target in ('isolation_smoke_test.dart', 'background_capture_test.dart',
                       'backup_crypto_test.dart', 'app_acceptance_test.dart', 'ui_flows_test.dart', 'continuous_home_test.dart', 'theme_performance_test.dart', 'hold_recording_test.dart', 'memo_capture_test.dart', 'explicit_search_test.dart', 'voice_query_test.dart', 'detail_edit_test.dart', 'text_append_test.dart', 'voice_append_test.dart', 'search_origin_test.dart', 'delete_confirmation_test.dart', 'continuous_workflow_test.dart', 'ordinary_capture_kill_test.dart', 'backup_restore_kill_test.dart'):
            path = self.root / 'integration_test' / target
            path.parent.mkdir(exist_ok=True)
            path.write_text('// controlled build target\n')
        self.log = self.root / 'commands.jsonl'
        self.env = dict(os.environ, CALL_LOG=str(self.log), APP_ID='app.nianxia.nianxia.test')
        self.env.update(FIXTURE_EMULATOR=self.emulator, FIXTURE_SECOND_EMULATOR=self.second_emulator)
        self.env['FLUTTER_BIN'] = str(self.root / 'flutter')
        self.env['ANDROID_SDK_ROOT'] = str(self.root / 'android')
        self.stub(self.root / 'flutter', '''
import plistlib,time
if 'devices' in sys.argv:
 if os.environ.get('UNREADABLE_DEVICES') == '1':
  sys.stdout.buffer.write(bytes([255]))
  sys.exit(0)
 print(json.dumps([{'id':os.environ[key],'targetPlatform':'android-arm64','emulator':True}
                   for key in ('FIXTURE_EMULATOR','FIXTURE_SECOND_EMULATOR')] + [
                   {'id':'ios-test-id','targetPlatform':'ios','emulator':False},
                   {'id':'android-phone','targetPlatform':'android-arm64','emulator':False}]))
elif 'build' in sys.argv:
 if os.environ.get('PAUSE_FIXTURE_BUILD') == '1':
  Path('fixture-build-started').touch()
  deadline=time.monotonic()+10
  while not Path('fixture-build-resume').exists():
   if time.monotonic() >= deadline: sys.exit(2)
   time.sleep(.01)
 if 'apk' in sys.argv:
  mode=next(a[2:] for a in sys.argv if a in ('--debug','--profile','--release'))
  p=Path(f'build/app/outputs/flutter-apk/app-{mode}.apk'); p.parent.mkdir(parents=True,exist_ok=True); p.write_bytes(b'candidate')
 else:
  p=Path('build/ios/iphoneos/Runner.app'); p.mkdir(parents=True,exist_ok=True)
  (p/'Info.plist').write_bytes(plistlib.dumps({'CFBundleIdentifier':os.environ['APP_ID']}))
elif 'drive' in sys.argv:
 if os.environ.get('DRIVE_EXIT') == '1': sys.exit(1)
 case=next(a.split('=',2)[-1] for a in sys.argv if a.startswith('--dart-define=VALIDATION_CASE='))
 Path(os.environ['NIANXIA_VALIDATION_RESULT']).write_text(json.dumps({'passed':True,'runId':os.environ['NIANXIA_VALIDATION_RUN_ID'],'case':case,'applicationId':os.environ['APP_ID'],'metrics':{'checks':2},'unused':'private device path'}))
''')
        self.stub(self.root / 'android/build-tools/36.0.0/aapt', '''
print("package: name='"+os.environ['APP_ID']+"' versionCode='1'")
if os.environ.get('CHANGE_BUILD_OUTPUT') == '1':
 Path('build/app/outputs/flutter-apk/app-debug.apk').write_bytes(b'replacement')
''')
        self.stub(self.root / 'android/platform-tools/adb', '''
if 'settings' in sys.argv:
 print('0')
elif 'wifi' in sys.argv and 'status' in sys.argv:
 print('Wifi is enabled')
elif 'dumpsys' in sys.argv:
 print('Active default network: none')
elif 'airplane-mode' in sys.argv:
 if sys.argv[-1] == 'enable' and os.environ.get('DISCONNECT_AIRPLANE_FAILED') == '1': sys.exit(1)
 if sys.argv[-1] == 'disable' and os.environ.get('RESTORE_AIRPLANE_FAILED') == '1': sys.exit(1)
elif 'svc' in sys.argv and 'enable' in sys.argv and os.environ.get('RESTORE_WIFI_FAILED') == '1':
 sys.exit(1)
elif 'getprop' in sys.argv:
 checks=sum('ro.kernel.qemu' in json.loads(row) for row in Path(os.environ['CALL_LOG']).read_text().splitlines())
 rejected=checks >= int(os.environ.get('REJECT_EMULATOR_CHECK_AT', '999'))
 print('0' if 'android-phone' in sys.argv or rejected else '1')
elif 'path' in sys.argv:
 prior=sum('path' in json.loads(row) for row in Path(os.environ['CALL_LOG']).read_text().splitlines())
 if 1 < prior <= 1 + int(os.environ.get('FORMAL_FINAL_OFFLINE_COUNT', '0')):
  print('adb: device offline', file=sys.stderr)
  sys.exit(1)
 if os.environ.get('FORMAL_ABSENT') == '1':
  if os.environ.get('FORMAL_PATH_ERROR') == '1': print('Package manager unavailable',file=sys.stderr)
  sys.exit(1)
 path='changed' if os.environ.get('FORMAL_PATH_CHANGED') == '1' and prior > 1 else 'formal'
 print(f'package:/data/app/{path}/base.apk')
elif 'list' in sys.argv and 'packages' in sys.argv:
 if os.environ.get('FORMAL_LIST_ERROR') == '1': sys.exit(1)
 if os.environ.get('FORMAL_LIST_INSTALLED') == '1': print('package:app.nianxia.nianxia')
elif 'install' in sys.argv:
 if os.environ.get('CHANGE_BUILD_OUTPUT') == '1' and Path(sys.argv[-1]).read_bytes() != b'candidate': sys.exit(2)
 sys.exit(int(os.environ.get('INSTALL_EXIT','0')))
elif 'pidof' in sys.argv and os.environ.get('FAKE_RELEASE_CASE', '').startswith(('ordinary-kill-', 'restore-kill-')):
 commands=[json.loads(row) for row in Path(os.environ['CALL_LOG']).read_text().splitlines()]
 starts=sum('start' in command for command in commands)
 stops=sum('force-stop' in command for command in commands)
 if starts <= stops:
  if os.environ.get('FAKE_STOP_STUCK') == '1': print('1234')
  else: sys.exit(1)
 else: print('1234' if starts == 1 else '2345')
elif 'read' in sys.argv and '/progress/' in sys.argv[-1]:
 case=os.environ['FAKE_RELEASE_CASE']
 phases={'ordinary-kill-open-writer':'ordinary-open-writer',
         'ordinary-kill-after-commit':'ordinary-source-committed',
         'restore-kill-prepared':'restore-media-prepared',
         'restore-kill-transaction':'restore-in-transaction',
         'restore-kill-committed':'restore-source-committed'}
 print(json.dumps({'runId':sys.argv[-1].split('/')[-1],
                   'case':case,'applicationId':os.environ['APP_ID'],
                   'phase':phases[case],
                   'pid':1234}))
elif ('read' in sys.argv or 'cat' in sys.argv) and os.environ.get('FAKE_RELEASE_CASE'):
 case=os.environ['FAKE_RELEASE_CASE']
 result={'passed':True,'runId':sys.argv[-1].split('/')[-1].removesuffix('.json'),
         'case':case,'applicationId':os.environ['APP_ID']}
 if case.startswith(('ordinary-kill-', 'restore-kill-')):
  result['metrics']={'processRestarted':1,'recoveryPid':int(os.environ.get('FAKE_RECOVERY_PID','2345'))}
 print(json.dumps(result))
''')

    def stub(self, path, body):
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(f'#!{sys.executable}\nimport os,sys,json\nfrom pathlib import Path\n'
                        "with open(os.environ['CALL_LOG'],'a') as f: f.write(json.dumps(sys.argv)+'\\n')\n" + body)
        path.chmod(0o755)

    def command(self, *args):
        path = self.root / 'tool' / RUNNER.name
        self.assertTrue(path.exists(), '缺少受保护的跨平台验证 runner')
        return [sys.executable, str(path), '--platform', 'android',
                '--device', self.emulator, '--target', 'capture',
                '--mode', 'debug', '--case', 'isolation-smoke', *args]

    def invoke(self, *args):
        return subprocess.run(self.command(*args), cwd=self.root, env=self.env,
                              text=True, capture_output=True)

    def calls(self):
        return [json.loads(line) for line in self.log.read_text().splitlines()] if self.log.exists() else []

    def test_evidence_binds_guarded_result_to_checked_apk_even_if_build_output_changes(self):
        self.env['CHANGE_BUILD_OUTPUT'] = '1'
        report = self.root / 'evidence.json'
        result = self.invoke('--evidence', str(report))
        self.assertEqual(result.returncode, 0, result.stderr)
        evidence = json.loads(report.read_text())
        self.assertEqual(evidence['apk']['sha256'], hashlib.sha256(b'candidate').hexdigest())
        self.assertEqual(evidence['apk']['bytes'], len(b'candidate'))
        self.assertEqual(evidence['mode'], 'debug')
        self.assertEqual(evidence['formalPackagePaths'], 'present-paths-unchanged')
        self.assertEqual(evidence['result']['metrics'], {'checks': 2})
        self.assertNotIn('unused', evidence['result'])
        self.assertNotIn('/data/app/formal', report.read_text())
        install = next(c for c in self.calls() if 'install' in c)
        check = next(c for c in self.calls() if 'badging' in c)
        drive = next(c for c in self.calls() if 'drive' in c)
        self.assertEqual(install[-1], check[-1])
        self.assertIn(f'--use-application-binary={install[-1]}', drive)

    def test_evidence_is_not_published_after_driver_failure_or_overwritten(self):
        report = self.root / 'evidence.json'
        self.env['DRIVE_EXIT'] = '1'
        result = self.invoke('--evidence', str(report))
        self.assertNotEqual(result.returncode, 0)
        self.assertFalse(report.exists())
        report.write_text('prior evidence')
        self.log.unlink(missing_ok=True)
        result = self.invoke('--evidence', str(report))
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(self.calls(), [])
        self.assertEqual(report.read_text(), 'prior evidence')

    def test_final_metadata_retries_transport_offline_before_publishing(self):
        self.env['FORMAL_FINAL_OFFLINE_COUNT'] = '1'
        report = self.root / 'evidence.json'
        result = self.invoke('--evidence', str(report))
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(sum('path' in c for c in self.calls()), 3)
        self.assertEqual(sum('drive' in c for c in self.calls()), 1)
        self.assertEqual(json.loads(report.read_text())['formalPackagePaths'],
                         'present-paths-unchanged')

    def test_driver_and_final_metadata_failures_are_both_reported(self):
        self.env['DRIVE_EXIT'] = '1'
        self.env['FORMAL_FINAL_OFFLINE_COUNT'] = '99'
        report = self.root / 'evidence.json'
        result = self.invoke('--evidence', str(report))
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('flutter drive', result.stderr)
        self.assertIn('Cannot verify formal installation metadata', result.stderr)
        self.assertFalse(report.exists())
        self.assertEqual(sum('drive' in c for c in self.calls()), 1)

    def test_disconnect_and_both_network_rollback_failures_are_reported(self):
        self.env.update(DISCONNECT_AIRPLANE_FAILED='1', RESTORE_AIRPLANE_FAILED='1',
                        RESTORE_WIFI_FAILED='1')
        report = self.root / 'evidence.json'
        result = self.invoke('--target', 'acceptance', '--case', 'continuous-workflow',
                             '--evidence', str(report))
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('Validation tool failed: adb', result.stderr)
        self.assertIn('Cannot restore emulator airplane mode', result.stderr)
        self.assertIn('Cannot restore emulator Wi-Fi', result.stderr)
        self.assertFalse(report.exists())
        self.assertFalse(any('drive' in c for c in self.calls()))

    def test_rejected_emulator_recheck_does_not_arm_network_rollback(self):
        self.env['REJECT_EMULATOR_CHECK_AT'] = '2'
        report = self.root / 'evidence.json'
        result = self.invoke('--target', 'acceptance', '--case', 'continuous-workflow',
                             '--evidence', str(report))
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('requires an emulator', result.stderr)
        self.assertFalse(any('airplane-mode' in c or 'svc' in c
                             for c in self.calls()))
        self.assertFalse(report.exists())

    def test_network_rollback_refuses_a_transport_now_reported_as_physical(self):
        self.env['REJECT_EMULATOR_CHECK_AT'] = '3'
        report = self.root / 'evidence.json'
        result = self.invoke('--target', 'acceptance', '--case', 'continuous-workflow',
                             '--evidence', str(report))
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('Cannot restore network without an emulator', result.stderr)
        modes = [c[-1] for c in self.calls() if 'airplane-mode' in c]
        self.assertEqual(modes, ['enable'])
        self.assertFalse(report.exists())

    def test_unreadable_tool_output_is_a_redacted_validation_failure(self):
        self.env['UNREADABLE_DEVICES'] = '1'
        result = self.invoke()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('Validation tool returned unreadable output', result.stderr)
        self.assertNotIn('Traceback', result.stderr)
        self.assertFalse(any('build' in c or 'install' in c for c in self.calls()))

    def test_metrics_match_android_provider_key_limits(self):
        report = self.root / 'metrics.json'
        for key in ('', 'speed.dark', 'speed-dark', 'x' * 65, '速度', 1):
            with self.subTest(key=key), self.assertRaises(validation.ValidationError):
                validation.write_evidence(
                    report, args=SimpleNamespace(target='acceptance', mode='release'),
                    apk={'sha256': 'a' * 64, 'bytes': 100}, formal_before='', offline=False,
                    data={'applicationId': validation.TEST_ID, 'runId': 'synthetic',
                          'case': 'detail-edit', 'passed': True, 'metrics': {key: 2000}})
            self.assertFalse(report.exists())

    def test_post_publication_cleanup_failure_does_not_misreport_receipt(self):
        class CleanupFailure(tempfile.TemporaryDirectory):
            def cleanup(self):
                super().cleanup()
                raise OSError('discarded private metadata')

        report = self.root / 'evidence.json'
        errors = StringIO()
        with patch.object(validation.tempfile, 'TemporaryDirectory', CleanupFailure), redirect_stderr(errors):
            validation.write_evidence(
                report, args=SimpleNamespace(target='acceptance', mode='release'),
                apk={'sha256': 'a' * 64, 'bytes': 100}, formal_before='', offline=False,
                data={'applicationId': validation.TEST_ID, 'runId': 'synthetic',
                      'case': 'continuous-home', 'passed': True})
        self.assertTrue(json.loads(report.read_text())['result']['passed'])
        self.assertIn('temporary cleanup incomplete', errors.getvalue())
        self.assertNotIn('private metadata', errors.getvalue())

    def test_offline_case_refuses_physical_device_before_build_and_install(self):
        result = self.invoke('--device', 'android-phone', '--target', 'acceptance',
                             '--case', 'continuous-workflow')
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('emulator', result.stderr)
        self.assertFalse(any('build' in c or 'install' in c for c in self.calls()))

    def test_offline_latency_requires_disconnected_release_emulator_without_mic_grant(self):
        self.env['FAKE_RELEASE_CASE'] = 'offline-latency'
        args = ('--target', 'acceptance', '--case', 'offline-latency')
        for extra in ((), ('--mode', 'release', '--device', 'android-phone')):
            refused = self.invoke(*args, *extra)
            self.assertNotEqual(refused.returncode, 0)
            self.assertFalse(any('build' in c or 'install' in c for c in self.calls()))
        report = self.root / 'latency.json'
        result = self.invoke(*args, '--mode', 'release', '--evidence', str(report))
        self.assertEqual(result.returncode, 0, result.stderr)
        evidence = json.loads(report.read_text())
        self.assertEqual(evidence['result']['case'], 'offline-latency')
        self.assertEqual(evidence['offline'], 'default-network-disconnected-settings-restored')
        self.assertFalse(any('grant' in c for c in self.calls()))

    def test_evidence_is_not_published_if_formal_paths_change(self):
        self.env['FORMAL_PATH_CHANGED'] = '1'
        report = self.root / 'evidence.json'
        result = self.invoke('--evidence', str(report))
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('Formal installation changed', result.stderr)
        self.assertFalse(report.exists())

    def test_offline_evidence_is_not_published_if_restoring_wifi_fails(self):
        self.env['RESTORE_WIFI_FAILED'] = '1'
        report = self.root / 'evidence.json'
        result = self.invoke('--target', 'acceptance', '--case', 'continuous-workflow',
                             '--evidence', str(report))
        self.assertNotEqual(result.returncode, 0)
        self.assertFalse(report.exists())
        calls = self.calls()
        self.assertTrue(any('drive' in c for c in calls))
        self.assertTrue(any(c[-3:] == ['svc', 'wifi', 'enable'] for c in calls))
        self.assertEqual(sum('path' in c for c in calls), 2)
        self.env.pop('RESTORE_WIFI_FAILED')

        result = self.invoke('--target', 'acceptance', '--case', 'continuous-workflow',
                             '--evidence', str(report))
        self.assertEqual(result.returncode, 0, result.stderr)
        evidence = json.loads(report.read_text())
        self.assertEqual(evidence['offline'], 'default-network-disconnected-settings-restored')

    def test_device_lock_rejects_an_overlapping_runner_before_mutation(self):
        with validation.android_validation_lock(self.emulator):
            result = self.invoke()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('already running on this device', result.stderr)
        self.assertFalse(any('build' in c or 'install' in c for c in self.calls()))

    def test_different_device_in_same_workspace_cannot_start_a_second_build(self):
        with subprocess.Popen(
            self.command(), cwd=self.root, env=dict(self.env, PAUSE_FIXTURE_BUILD='1'),
            text=True, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
        ) as first:
            try:
                deadline = time.monotonic() + 5
                while not (self.root / 'fixture-build-started').exists():
                    if first.poll() is not None or time.monotonic() >= deadline:
                        self.fail('first fixture did not start building')
                    time.sleep(.01)
                second = self.invoke('--device', self.second_emulator)
            finally:
                (self.root / 'fixture-build-resume').touch()
                try:
                    _, first_error = first.communicate(timeout=10)
                except subprocess.TimeoutExpired:
                    first.kill()
                    first.communicate()
                    raise
        self.assertEqual(first.returncode, 0, first_error)
        self.assertNotEqual(second.returncode, 0)
        self.assertIn('workspace', second.stderr)
        self.assertEqual(sum('build' in c for c in self.calls()), 1)
        self.assertEqual(sum('install' in c for c in self.calls()), 1)

        retry = self.invoke('--device', self.second_emulator)
        self.assertEqual(retry.returncode, 0, retry.stderr)

    def test_android_success_checks_artifact_and_never_installs_formal_package(self):
        result = self.invoke()
        self.assertEqual(result.returncode, 0, result.stderr)
        calls = self.calls()
        install = next(i for i, c in enumerate(calls) if 'install' in c)
        inspect = next(i for i, c in enumerate(calls) if 'badging' in c)
        self.assertLess(inspect, install)
        self.assertTrue(any('drive' in c and '--keep-app-running' in c for c in calls))
        self.assertFalse(any('grant' in c or 'uninstall' in c or 'clear' in c for c in calls))

    def test_fresh_emulator_without_formal_app_still_validates_isolated_identity(self):
        self.env['FORMAL_ABSENT'] = '1'
        result = self.invoke()
        self.assertEqual(result.returncode, 0, result.stderr)
        calls = self.calls()
        self.assertEqual(sum('path' in c for c in calls), 2)
        self.assertEqual(sum('list' in c and 'packages' in c for c in calls), 2)
        self.assertTrue(any('install' in c for c in calls))
        self.assertFalse(any('clear' in c or 'uninstall' in c for c in calls))

    def test_failed_or_contradictory_metadata_does_not_masquerade_as_absence(self):
        self.env['FORMAL_ABSENT'] = '1'
        for failure in ['FORMAL_PATH_ERROR', 'FORMAL_LIST_ERROR', 'FORMAL_LIST_INSTALLED']:
            with self.subTest(failure=failure):
                self.env[failure] = '1'
                self.log.unlink(missing_ok=True)
                result = self.invoke()
                self.assertNotEqual(result.returncode, 0)
                self.assertFalse(any('build' in c or 'install' in c for c in self.calls()))
                self.env.pop(failure)

    def test_formal_android_artifact_is_rejected_before_install(self):
        self.env['APP_ID'] = 'app.nianxia.nianxia'
        result = self.invoke()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('identity', result.stderr)
        self.assertFalse(any('install' in c or 'drive' in c for c in self.calls()))

    def test_absent_device_is_rejected_before_build_or_install(self):
        result = self.invoke('--device', 'unconnected-device')
        self.assertNotEqual(result.returncode, 0)
        self.assertFalse(any('build' in c or 'install' in c for c in self.calls()))

    def test_unknown_case_is_rejected_before_any_tool(self):
        result = self.invoke('--case', 'arbitrary-operation')
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(self.calls(), [])

    def test_signature_failure_never_falls_back_to_uninstall(self):
        self.env['INSTALL_EXIT'] = '1'
        result = self.invoke()
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(sum('install' in c for c in self.calls()), 1)
        self.assertFalse(any('uninstall' in c or 'clear' in c or 'drive' in c for c in self.calls()))
        self.assertEqual(sum('path' in c for c in self.calls()), 2)

    def test_driver_failure_still_checks_formal_installation(self):
        self.env['DRIVE_EXIT'] = '1'
        result = self.invoke()
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(sum('path' in c for c in self.calls()), 2)

    def test_fault_cases_without_release_orchestrator_are_rejected_before_build(self):
        self.env['FAKE_RELEASE_CASE']='process-kill-active'
        result=self.invoke('--mode','release','--case','process-kill-active')
        self.assertNotEqual(result.returncode,0)
        self.assertFalse(any('build' in c or 'install' in c for c in self.calls()))

    def test_ordinary_release_crash_restarts_the_verified_test_process(self):
        self.env['FAKE_RELEASE_CASE'] = 'ordinary-kill-open-writer'
        report = self.root / 'crash.json'
        result = self.invoke('--mode', 'release', '--case', 'ordinary-kill-open-writer',
                             '--evidence', str(report))
        self.assertEqual(result.returncode, 0, result.stderr)
        calls = self.calls()
        starts = [i for i, c in enumerate(calls) if 'start' in c]
        stops = [i for i, c in enumerate(calls) if 'force-stop' in c]
        self.assertEqual(len(starts), 2)
        self.assertEqual(len(stops), 1)
        self.assertLess(starts[0], stops[0])
        self.assertLess(stops[0], starts[1])
        self.assertEqual(calls[stops[0]][-1], validation.TEST_ID)
        self.assertFalse(any('run-as' in c or 'grant' in c
                             or 'uninstall' in c or 'clear' in c for c in calls))
        self.assertEqual(sum('install' in c for c in calls), 1)
        restart = json.loads(report.read_text())['processRestart']
        self.assertEqual(restart, {'checkpoint': 'ordinary-open-writer',
                                   'initialPid': 1234, 'restartedPid': 2345})

    def test_ordinary_release_crash_rejects_a_physical_device(self):
        result = self.invoke('--device', 'android-phone', '--mode', 'release',
                             '--case', 'ordinary-kill-after-commit')
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('requires an Android emulator', result.stderr)
        self.assertFalse(any('build' in c or 'install' in c or 'force-stop' in c
                             for c in self.calls()))

    def test_backup_release_crash_routes_to_the_guarded_backup_entry(self):
        self.env['FAKE_RELEASE_CASE'] = 'restore-kill-transaction'
        report = self.root / 'restore-crash.json'
        result = self.invoke('--target', 'backup', '--mode', 'release',
                             '--case', 'restore-kill-transaction', '--evidence', str(report))
        self.assertEqual(result.returncode, 0, result.stderr)
        calls = self.calls()
        build = next(c for c in calls if 'build' in c)
        self.assertIn('integration_test/backup_restore_kill_test.dart', build)
        stops = [c for c in calls if 'force-stop' in c]
        self.assertEqual(len(stops), 1)
        self.assertEqual(stops[0][-1], validation.TEST_ID)
        self.assertFalse(any('grant' in c or 'clear' in c or 'uninstall' in c for c in calls))
        self.assertEqual(json.loads(report.read_text())['processRestart'],
                         {'checkpoint': 'restore-in-transaction',
                          'initialPid': 1234, 'restartedPid': 2345})

    def test_release_checkpoint_cases_match_the_android_provider(self):
        provider = RUNNER.parents[1] / (
            'android/app/src/main/kotlin/app/nianxia/nianxia/ValidationResultProvider.kt'
        )
        mappings = re.findall(r'^\s*"([a-z-]+)"\s*->\s*"([a-z-]+)"\s*$',
                              provider.read_text(), re.MULTILINE)
        self.assertCountEqual(mappings, validation.RELEASE_KILL_PHASES.items())

    def test_backup_process_stop_rejects_non_release_and_mismatched_target(self):
        for mode, target in (('debug', 'backup'), ('release', 'capture')):
            with self.subTest(mode=mode, target=target):
                result = self.invoke('--target', target, '--mode', mode,
                                     '--case', 'restore-kill-prepared')
                self.assertNotEqual(result.returncode, 0)
        self.assertFalse(any('build' in c or 'install' in c or 'force-stop' in c
                             for c in self.calls()))

    def test_ordinary_release_crash_never_relaunches_a_surviving_process(self):
        self.env.update(FAKE_RELEASE_CASE='ordinary-kill-open-writer', FAKE_STOP_STUCK='1')
        report = self.root / 'crash.json'
        result = self.invoke('--mode', 'release', '--case', 'ordinary-kill-open-writer',
                             '--evidence', str(report))
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('did not stop', result.stderr)
        self.assertEqual(sum('start' in c for c in self.calls()), 1)
        self.assertFalse(report.exists())

    def test_ordinary_release_crash_rejects_a_result_from_another_process(self):
        self.env.update(FAKE_RELEASE_CASE='ordinary-kill-after-commit', FAKE_RECOVERY_PID='3456')
        report = self.root / 'crash.json'
        result = self.invoke('--mode', 'release', '--case', 'ordinary-kill-after-commit',
                             '--evidence', str(report))
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('restarted PID', result.stderr)
        self.assertFalse(report.exists())

    def test_release_crash_checkpoint_with_wrong_pid_never_stops_any_process(self):
        def fake(command, **kwargs):
            if 'pidof' in command:
                return SimpleNamespace(returncode=0, stdout='1234\n', stderr='')
            if 'content' in command:
                return SimpleNamespace(returncode=0, stderr='', stdout=json.dumps({
                    'applicationId': validation.TEST_ID,
                    'runId': 'nonce',
                    'case': 'ordinary-kill-open-writer',
                    'phase': 'ordinary-open-writer',
                    'pid': 9999,
                }))
            self.fail(f'unexpected runner command {command[2:]}')

        with patch.object(validation, 'run', side_effect=fake):
            with self.assertRaisesRegex(validation.ValidationError, 'PID'):
                validation.restart_isolated_release(
                    ['adb', '-s', self.emulator], 'nonce', 'ordinary-kill-open-writer',
                )

    def test_home_case_checks_identity_and_never_grants_microphone(self):
        self.env['FAKE_RELEASE_CASE'] = 'continuous-home'
        result = self.invoke('--target', 'acceptance', '--mode', 'release', '--case', 'continuous-home')
        self.assertEqual(result.returncode, 0, result.stderr)
        calls = self.calls()
        inspect = next(i for i, c in enumerate(calls) if 'badging' in c)
        install = next(i for i, c in enumerate(calls) if 'install' in c)
        self.assertLess(inspect, install)
        self.assertFalse(any('grant' in c or 'clear' in c or 'uninstall' in c for c in calls))
        self.assertTrue(any('integration_test/continuous_home_test.dart' in c for c in calls))

    def test_theme_case_checks_identity_and_never_grants_microphone(self):
        self.env['FAKE_RELEASE_CASE'] = 'theme-performance'
        result = self.invoke('--target', 'acceptance', '--mode', 'profile', '--case', 'theme-performance')
        self.assertEqual(result.returncode, 0, result.stderr)
        calls = self.calls()
        inspect = next(i for i, c in enumerate(calls) if 'badging' in c)
        install = next(i for i, c in enumerate(calls) if 'install' in c)
        self.assertLess(inspect, install)
        self.assertFalse(any('grant' in c or 'clear' in c or 'uninstall' in c for c in calls))
        self.assertTrue(any('integration_test/theme_performance_test.dart' in c for c in calls))
        self.assertFalse(any('drive' in c for c in calls))
        self.assertTrue(any('run-as' in c and 'app.nianxia.nianxia.test' in c for c in calls))

    def test_ui_case_grants_microphone_only_after_verified_isolated_install(self):
        self.env['FAKE_RELEASE_CASE'] = 'ui-flows'
        result = self.invoke('--target', 'acceptance', '--mode', 'release', '--case', 'ui-flows')
        self.assertEqual(result.returncode, 0, result.stderr)
        calls = self.calls()
        inspect = next(i for i, c in enumerate(calls) if 'badging' in c)
        install = next(i for i, c in enumerate(calls) if 'install' in c)
        grant = next(i for i, c in enumerate(calls) if 'grant' in c)
        self.assertLess(inspect, install)
        self.assertLess(install, grant)
        self.assertIn('app.nianxia.nianxia.test', calls[grant])
        self.env['APP_ID'] = 'app.nianxia.nianxia'
        self.log.unlink()
        result = self.invoke('--target', 'acceptance', '--mode', 'release', '--case', 'ui-flows')
        self.assertNotEqual(result.returncode, 0)
        self.assertFalse(any('install' in c or 'grant' in c for c in self.calls()))

    def test_memo_capture_requires_android_release_emulator_and_an_isolated_microphone(self):
        self.env['FAKE_RELEASE_CASE'] = 'memo-capture'
        args = ('--target', 'acceptance', '--case', 'memo-capture')
        for extra in ((), ('--device', 'android-phone', '--mode', 'release')):
            result = self.invoke(*args, *extra)
            self.assertNotEqual(result.returncode, 0)
            self.assertFalse(any('install' in c or 'grant' in c for c in self.calls()))
        result = self.invoke(*args, '--mode', 'release')
        self.assertEqual(result.returncode, 0, result.stderr)
        calls = self.calls()
        self.assertTrue(any('integration_test/memo_capture_test.dart' in c for c in calls))
        inspect = next(i for i, c in enumerate(calls) if 'badging' in c)
        install = next(i for i, c in enumerate(calls) if 'install' in c)
        grants = [c for c in calls if 'grant' in c]
        self.assertEqual(len(grants), 1)
        self.assertLess(inspect, install)
        self.assertLess(install, calls.index(grants[0]))
        self.assertEqual(grants[0][-2:], ['app.nianxia.nianxia.test', 'android.permission.RECORD_AUDIO'])

    def test_hold_case_grants_only_verified_test_package(self):
        self.env['FAKE_RELEASE_CASE'] = 'hold-recording'
        result = self.invoke('--target', 'acceptance', '--mode', 'release', '--case', 'hold-recording')
        self.assertEqual(result.returncode, 0, result.stderr)
        calls = self.calls()
        inspect = next(i for i, c in enumerate(calls) if 'badging' in c)
        install = next(i for i, c in enumerate(calls) if 'install' in c)
        grant = next(i for i, c in enumerate(calls) if 'grant' in c)
        self.assertLess(inspect, install)
        self.assertLess(install, grant)
        self.assertIn('app.nianxia.nianxia.test', calls[grant])
        self.assertTrue(any('integration_test/hold_recording_test.dart' in c for c in calls))
        self.env['APP_ID'] = 'app.nianxia.nianxia'
        self.log.unlink()
        result = self.invoke('--target', 'acceptance', '--mode', 'release', '--case', 'hold-recording')
        self.assertNotEqual(result.returncode, 0)
        self.assertFalse(any('install' in c or 'grant' in c or 'clear' in c for c in self.calls()))

    def test_detail_edit_grants_only_verified_test_package(self):
        self.env['FAKE_RELEASE_CASE'] = 'detail-edit'
        result = self.invoke('--target', 'acceptance', '--mode', 'release', '--case', 'detail-edit')
        self.assertEqual(result.returncode, 0, result.stderr)
        calls = self.calls()
        inspect = next(i for i, c in enumerate(calls) if 'badging' in c)
        install = next(i for i, c in enumerate(calls) if 'install' in c)
        grant = next(i for i, c in enumerate(calls) if 'grant' in c)
        self.assertLess(inspect, install)
        self.assertLess(install, grant)
        self.assertIn('app.nianxia.nianxia.test', calls[grant])
        self.assertTrue(any('integration_test/detail_edit_test.dart' in c for c in calls))
        self.env['APP_ID'] = 'app.nianxia.nianxia'
        self.log.unlink()
        result = self.invoke('--target', 'acceptance', '--mode', 'release', '--case', 'detail-edit')
        self.assertNotEqual(result.returncode, 0)
        self.assertFalse(any('install' in c or 'grant' in c or 'clear' in c for c in self.calls()))

    def test_theme_trace_only_applies_to_android_profile_theme_sampling(self):
        self.env['FAKE_RELEASE_CASE'] = 'theme-performance'
        result = self.invoke('--target', 'acceptance', '--mode', 'profile', '--case', 'theme-performance', '--theme-trace')
        self.assertEqual(result.returncode, 0, result.stderr)
        build = next(c for c in self.calls() if 'build' in c)
        self.assertIn('--dart-define=THEME_TIMING_TRACE=true', build)
        self.log.unlink()
        result = self.invoke('--target', 'acceptance', '--mode', 'profile', '--case', 'isolation-smoke', '--theme-trace')
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(self.calls(), [])

    def test_search_origin_never_grants_microphone_or_accepts_formal_package(self):
        self.env['FAKE_RELEASE_CASE'] = 'search-origin'
        result = self.invoke('--target', 'acceptance', '--mode', 'release', '--case', 'search-origin')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertTrue(any('integration_test/search_origin_test.dart' in c for c in self.calls()))
        self.assertFalse(any('grant' in c or 'clear' in c for c in self.calls()))
        self.env['APP_ID'] = 'app.nianxia.nianxia'
        self.log.unlink()
        result = self.invoke('--target', 'acceptance', '--mode', 'release', '--case', 'search-origin')
        self.assertNotEqual(result.returncode, 0)
        self.assertFalse(any('install' in c or 'grant' in c or 'clear' in c for c in self.calls()))

    def test_delete_confirmation_never_grants_microphone_or_accepts_formal_package(self):
        self.env['FAKE_RELEASE_CASE'] = 'delete-confirmation'
        result = self.invoke('--target', 'acceptance', '--mode', 'release', '--case', 'delete-confirmation')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertTrue(any('integration_test/delete_confirmation_test.dart' in c for c in self.calls()))
        self.assertFalse(any('grant' in c or 'clear' in c for c in self.calls()))
        self.env['APP_ID'] = 'app.nianxia.nianxia'
        self.log.unlink()
        result = self.invoke('--target', 'acceptance', '--mode', 'release', '--case', 'delete-confirmation')
        self.assertNotEqual(result.returncode, 0)
        self.assertFalse(any('install' in c or 'grant' in c or 'clear' in c for c in self.calls()))

    def test_voice_append_grants_only_verified_test_package(self):
        self.env['FAKE_RELEASE_CASE'] = 'voice-append'
        result = self.invoke('--target', 'acceptance', '--mode', 'release', '--case', 'voice-append')
        self.assertEqual(result.returncode, 0, result.stderr)
        calls = self.calls()
        inspect = next(i for i, c in enumerate(calls) if 'badging' in c)
        install = next(i for i, c in enumerate(calls) if 'install' in c)
        grant = next(i for i, c in enumerate(calls) if 'grant' in c)
        self.assertLess(inspect, install)
        self.assertLess(install, grant)
        self.assertIn('app.nianxia.nianxia.test', calls[grant])
        self.assertTrue(any('integration_test/voice_append_test.dart' in c for c in calls))
        self.env['APP_ID'] = 'app.nianxia.nianxia'
        self.log.unlink()
        result = self.invoke('--target', 'acceptance', '--mode', 'release', '--case', 'voice-append')
        self.assertNotEqual(result.returncode, 0)
        self.assertFalse(any('install' in c or 'grant' in c or 'clear' in c for c in self.calls()))

    def test_voice_query_grants_only_verified_test_package(self):
        self.env['FAKE_RELEASE_CASE'] = 'voice-query'
        result = self.invoke('--target', 'acceptance', '--mode', 'release', '--case', 'voice-query')
        self.assertEqual(result.returncode, 0, result.stderr)
        calls = self.calls()
        inspect = next(i for i, c in enumerate(calls) if 'badging' in c)
        install = next(i for i, c in enumerate(calls) if 'install' in c)
        grant = next(i for i, c in enumerate(calls) if 'grant' in c)
        self.assertLess(inspect, install)
        self.assertLess(install, grant)
        self.assertIn('app.nianxia.nianxia.test', calls[grant])
        self.assertTrue(any('integration_test/voice_query_test.dart' in c for c in calls))
        self.env['APP_ID'] = 'app.nianxia.nianxia'
        self.log.unlink()
        result = self.invoke('--target', 'acceptance', '--mode', 'release', '--case', 'voice-query')
        self.assertNotEqual(result.returncode, 0)
        self.assertFalse(any('install' in c or 'grant' in c or 'clear' in c for c in self.calls()))

    def test_search_case_is_isolated_and_never_grants_microphone(self):
        self.env['FAKE_RELEASE_CASE'] = 'explicit-search'
        result = self.invoke('--target', 'acceptance', '--mode', 'release', '--case', 'explicit-search')
        self.assertEqual(result.returncode, 0, result.stderr)
        calls = self.calls()
        inspect = next(i for i,c in enumerate(calls) if 'badging' in c)
        install = next(i for i,c in enumerate(calls) if 'install' in c)
        self.assertLess(inspect,install)
        self.assertFalse(any('grant' in c or 'clear' in c or 'uninstall' in c for c in calls))
        self.assertTrue(any('integration_test/explicit_search_test.dart' in c for c in calls))
        self.env['APP_ID']='app.nianxia.nianxia'
        self.log.unlink()
        result=self.invoke('--target','acceptance','--mode','release','--case','explicit-search')
        self.assertNotEqual(result.returncode,0)
        self.assertFalse(any('install' in c or 'grant' in c for c in self.calls()))

    def test_text_append_is_isolated_and_never_grants_microphone(self):
        self.env['FAKE_RELEASE_CASE'] = 'text-append'
        result = self.invoke('--target', 'acceptance', '--mode', 'release', '--case', 'text-append')
        self.assertEqual(result.returncode, 0, result.stderr)
        calls = self.calls()
        inspect = next(i for i,c in enumerate(calls) if 'badging' in c)
        install = next(i for i,c in enumerate(calls) if 'install' in c)
        self.assertLess(inspect,install)
        self.assertFalse(any('grant' in c or 'clear' in c or 'uninstall' in c for c in calls))
        self.assertTrue(any('integration_test/text_append_test.dart' in c for c in calls))
        self.env['APP_ID']='app.nianxia.nianxia'
        self.log.unlink()
        result=self.invoke('--target','acceptance','--mode','release','--case','text-append')
        self.assertNotEqual(result.returncode,0)
        self.assertFalse(any('install' in c or 'grant' in c for c in self.calls()))

    def test_ios_uses_actual_bundle_identifier_and_isolated_flavor(self):
        result = self.invoke('--platform', 'ios', '--device', 'ios-test-id')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertTrue(any('build' in c and '--flavor' in c and 'isolated' in c for c in self.calls()))
        self.assertFalse(any('install' in c for c in self.calls()))
        self.env['APP_ID'] = 'app.nianxia.nianxia'
        self.log.unlink()
        result = self.invoke('--platform', 'ios', '--device', 'ios-test-id')
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('identity', result.stderr)
        self.assertFalse(any('drive' in c for c in self.calls()))


if __name__ == '__main__':
    unittest.main()
