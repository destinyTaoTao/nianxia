#!/usr/bin/env python3
"""Build and validate disposable test apps; never install a production identity."""
import argparse
from concurrent.futures import ThreadPoolExecutor
from contextlib import ExitStack, contextmanager
import hashlib
import json
import math
import os
from pathlib import Path
import plistlib
import re
import shutil
import stat
import subprocess
import sys
import tempfile
import time
import uuid


TEST_ID = 'app.nianxia.nianxia.test'
FORMAL_ID = 'app.nianxia.nianxia'
CAPTURE_RELEASE_KILL_PHASES = {
    'ordinary-kill-open-writer': 'ordinary-open-writer',
    'ordinary-kill-after-commit': 'ordinary-source-committed',
}
BACKUP_RELEASE_KILL_PHASES = {
    'restore-kill-prepared': 'restore-media-prepared',
    'restore-kill-transaction': 'restore-in-transaction',
    'restore-kill-committed': 'restore-source-committed',
}
RELEASE_KILL_PHASES = CAPTURE_RELEASE_KILL_PHASES | BACKUP_RELEASE_KILL_PHASES
RELEASE_KILL_TARGETS = {'capture': 'ordinary_capture_kill_test.dart',
                        'backup': 'backup_restore_kill_test.dart'}
CASES = {
    'capture': ('isolation-smoke', 'background-smoke', 'capture-matrix', 'deadline-auto-finalize',
                'process-kill-active', 'process-kill-query', 'kill-after-finalize',
                'kill-after-source-commit', 'engine-reconnect', *CAPTURE_RELEASE_KILL_PHASES),
    'backup': ('isolation-smoke', 'cipher-smoke', 'cipher-resources', 'backup-matrix',
               *BACKUP_RELEASE_KILL_PHASES),
    'acceptance': ('isolation-smoke', 'offline-end-to-end', 'offline-latency', 'performance', 'search-paging', 'diagnostics', 'local-jobs', 'ui-flows', 'continuous-home', 'theme-performance', 'hold-recording', 'memo-capture', 'explicit-search', 'voice-query', 'detail-edit', 'text-append', 'voice-append', 'search-origin', 'delete-confirmation', 'continuous-workflow'),
}
TARGETS = {'capture': 'background_capture_test.dart', 'backup': 'backup_crypto_test.dart',
           'acceptance': 'app_acceptance_test.dart'}
OFFLINE_CASES = ('offline-end-to-end', 'offline-latency', 'continuous-workflow')
API24_OFFLINE = 'api24-preconfigured-offline-verified-before-and-after'


class ValidationError(Exception):
    pass


def run(command, *, env=None, timeout=1200, allow_failure=False):
    try:
        result = subprocess.run(command, env=env, capture_output=True, text=True,
                                timeout=timeout, check=False)
    except (OSError, subprocess.TimeoutExpired) as error:
        raise ValidationError('Validation tool unavailable or timed out') from error
    except UnicodeError as error:
        raise ValidationError('Validation tool returned unreadable output') from error
    if result.returncode and not allow_failure:
        # Tool output can contain VM-service credentials or private paths.
        operation = command[1] if len(command) > 1 else ''
        raise ValidationError(f'Validation tool failed: {Path(command[0]).name} {operation}')
    return result


def formal_installation(adb):
    """Snapshot only package metadata, including verified absence on fresh AVDs."""
    def read(*command):
        # ADB can briefly reconnect after a driver exits. Retry only the
        # read-only probe, never installation, settings changes or the test.
        for delay in (0, .25, .5, 1):
            if delay:
                time.sleep(delay)
            result = run([*adb, 'shell', 'pm', *command], allow_failure=True, timeout=15)
            if (result.returncode != 1 or result.stdout
                    or result.stderr.strip() != 'adb: device offline'):
                break
        return result

    response = read('path', FORMAL_ID)
    lines = response.stdout.splitlines()
    if (response.returncode == 0 and not response.stderr.strip() and lines
            and all(line.startswith('package:/') for line in lines)):
        return response.stdout
    # API36 returns exit 1 with empty output for an absent package. Do not
    # mistake transport, permission or package-manager failure for absence.
    if (response.returncode not in (0, 1) or response.stdout.strip()
            or response.stderr.strip()):
        raise ValidationError('Cannot verify formal installation metadata')
    packages = read('list', 'packages', FORMAL_ID)
    listed = packages.stdout.splitlines()
    if (packages.returncode or packages.stderr.strip()
            or any(not line.startswith('package:') for line in listed)
            or f'package:{FORMAL_ID}' in listed):
        raise ValidationError('Cannot verify formal installation absence')
    return ''


def parse_args():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--platform', required=True, choices=('android', 'ios'))
    parser.add_argument('--device', required=True)
    parser.add_argument('--target', required=True, choices=tuple(CASES))
    parser.add_argument('--mode', default='debug', choices=('debug', 'profile', 'release'))
    parser.add_argument('--case', required=True)
    parser.add_argument('--theme-trace', action='store_true',
                        help='Add bounded diagnostic timing probes to Android Profile theme sampling')
    parser.add_argument('--evidence', type=Path,
                        help='Write a new Android JSON receipt after all validation checks pass')
    args = parser.parse_args()
    if args.case not in CASES[args.target]:
        parser.error('case is not allowed for this target')
    if args.case in RELEASE_KILL_PHASES and (args.platform != 'android'
                                            or args.mode != 'release'):
        parser.error('process recovery requires Android Release')
    if args.case in ('memo-capture', 'offline-latency') and (args.platform != 'android'
                                                            or args.mode != 'release'):
        parser.error('latency sampling requires Android Release')
    if args.theme_trace and (args.platform != 'android' or args.mode != 'profile'
                             or args.target != 'acceptance' or args.case != 'theme-performance'):
        parser.error('theme trace requires Android Profile theme-performance')
    if not re.fullmatch(r'[A-Za-z0-9_.:-]{1,128}', args.device) or args.device.startswith('-'):
        parser.error('invalid device identifier')
    if args.evidence is not None:
        if args.platform != 'android':
            parser.error('Evidence receipts currently bind Android APKs')
        args.evidence = args.evidence.absolute()
        if args.evidence.exists() or args.evidence.is_symlink():
            parser.error('Evidence path already exists')
        if not args.evidence.parent.is_dir():
            parser.error('Evidence parent directory must exist')
    return args


def require_result(data, run_id, case):
    if (not isinstance(data, dict) or data.get('passed') is not True
            or data.get('runId') != run_id or data.get('case') != case
            or data.get('applicationId') != TEST_ID):
        raise ValidationError('Missing or invalid guarded in-app result')


def apk_fingerprint(artifact):
    digest = hashlib.sha256()
    size = 0
    with artifact.open('rb') as source:
        for chunk in iter(lambda: source.read(1024 * 1024), b''):
            size += len(chunk)
            digest.update(chunk)
    return {'sha256': digest.hexdigest(), 'bytes': size}


def write_evidence(path, *, args, apk, data, formal_before, offline,
                   process_restart=None):
    metrics = data.get('metrics', {})
    if (not isinstance(metrics, dict) or len(metrics) > 128
            or any(not isinstance(name, str) or not re.fullmatch(r'[A-Za-z0-9_]{1,64}', name)
                   or type(value) not in (int, float)
                   or (isinstance(value, float) and not math.isfinite(value))
                   for name, value in metrics.items())):
        raise ValidationError('Guarded metrics must contain bounded numeric fields')
    evidence = {
        'schemaVersion': 1,
        'platform': 'android',
        'target': args.target,
        'mode': args.mode,
        'apk': apk,
        'formalPackagePaths': 'present-paths-unchanged' if formal_before else 'absent-before-and-after',
        'offline': (API24_OFFLINE if offline == API24_OFFLINE else
                    'default-network-disconnected-settings-restored' if offline else 'not-requested'),
        'result': {key: data[key] for key in ('applicationId', 'runId', 'case', 'passed')},
    }
    evidence['result']['metrics'] = metrics
    if process_restart is not None:
        evidence['processRestart'] = process_restart
    # Publish only a complete receipt, without replacing any preexisting path.
    published = False
    try:
        with tempfile.TemporaryDirectory(prefix='.nianxia-evidence-', dir=path.parent) as work:
            pending = Path(work) / 'receipt.json'
            pending.write_text(json.dumps(evidence, indent=2, allow_nan=False) + '\n',
                               encoding='utf-8')
            os.link(pending, path)
            published = True
    except OSError as error:
        if not published:
            raise ValidationError('Cannot publish validation evidence') from error
        print('Warning: validation receipt published; temporary cleanup incomplete', file=sys.stderr)


def validation_lock_path(key, *, workspace=False):
    namespace = 'nianxia-validation-workspace' if workspace else 'nianxia-validation'
    if os.name == 'posix':
        return Path('/tmp') / f'{namespace}-{os.getuid()}-{key}.lock'
    return Path(tempfile.gettempdir()) / f'{namespace}-{key}.lock'


def workspace_lock_path(root):
    return validation_lock_path(hashlib.sha256(os.fsencode(root)).hexdigest(),
                                workspace=True)


def android_validation_lock(device):
    return _validation_lock(
        validation_lock_path(device.replace(':', '_')),
        'Validation is already running on this device, or its lock is unavailable',
    )


@contextmanager
def _validation_lock(lock, busy_message):
    # An unlinked lock would let another runner lock a different inode.
    try:
        flags = os.O_CREAT | os.O_RDWR | getattr(os, 'O_NOFOLLOW', 0)
        handle = os.open(lock, flags, 0o600)
    except OSError as error:
        raise ValidationError(busy_message) from error
    try:
        info = os.fstat(handle)
        if not stat.S_ISREG(info.st_mode) or (os.name == 'posix' and info.st_uid != os.getuid()):
            raise ValidationError('Invalid validation lock file')
        try:
            if os.name == 'posix':
                import fcntl
                fcntl.flock(handle, fcntl.LOCK_EX | fcntl.LOCK_NB)
            else:
                import msvcrt
                msvcrt.locking(handle, msvcrt.LK_NBLCK, 1)
        except OSError as error:
            raise ValidationError(busy_message) from error
        yield
    finally:
        os.close(handle)


def drive_with_screen_off(drive, adb, run_id):
    """Only the disposable emulator may receive screen keys; never change its lock policy."""
    if run([*adb, 'shell', 'getprop', 'ro.kernel.qemu']).stdout.strip() != '1':
        raise ValidationError('Automatic screen-off validation requires an emulator')
    with ThreadPoolExecutor(max_workers=1) as workers:
        pending = workers.submit(drive)
        slept = False
        try:
            deadline = time.monotonic() + 90
            while time.monotonic() < deadline:
                response = run([*adb, 'exec-out', 'run-as', TEST_ID, 'cat',
                                f'cache/validation-progress/{run_id}.json'],
                               timeout=10, allow_failure=True)
                try:
                    data = json.loads(response.stdout)
                except ValueError:
                    data = None
                if (isinstance(data, dict) and data.get('runId') == run_id
                        and data.get('applicationId') == TEST_ID
                        and data.get('case') == 'capture-matrix'
                        and data.get('phase') == 'recording'):
                    foreground = run([*adb, 'shell', 'dumpsys', 'activity', 'activities']).stdout
                    if not re.search(r'^\s*(?:mResumedActivity:|topResumedActivity=|ResumedActivity:).*\s' + re.escape(TEST_ID) + r'/', foreground, re.MULTILINE):
                        raise ValidationError('Test app is not the resumed activity; screen keys refused')
                    slept = True  # Wake even if sending sleep itself fails.
                    run([*adb, 'shell', 'input', 'keyevent', '223'])
                    return pending.result()
                if pending.done():
                    pending.result()
                    raise ValidationError('Recording checkpoint missing; screen keys refused')
                time.sleep(.1)
            raise ValidationError('Recording checkpoint timed out; screen keys refused')
        finally:
            if slept:
                run([*adb, 'shell', 'input', 'keyevent', '224'])


KILL_PHASES = {'process-kill-active': 'active', 'process-kill-query': 'query-active',
               'kill-after-finalize': 'finalized', 'kill-after-source-commit': 'source-committed'}


def drive_with_process_kill(drive, adb, run_id, case):
    with ThreadPoolExecutor(max_workers=1) as workers:
        pending = workers.submit(drive)
        killed = False
        deadline = time.monotonic() + 90
        while time.monotonic() < deadline:
            response = run([*adb, 'exec-out', 'run-as', TEST_ID, 'cat',
                            f'cache/validation-progress/{run_id}.json'], timeout=10, allow_failure=True)
            try:
                data = json.loads(response.stdout)
            except ValueError:
                data = None
            if (isinstance(data, dict) and data.get('runId') == run_id
                    and data.get('applicationId') == TEST_ID and data.get('case') == case
                    and data.get('phase') == KILL_PHASES[case]):
                if not run([*adb, 'shell', 'pidof', TEST_ID], allow_failure=True).stdout.strip():
                    raise ValidationError('Test process exited before the requested kill checkpoint')
                run([*adb, 'shell', 'am', 'force-stop', TEST_ID])
                killed = True
                break
            if pending.done():
                pending.result()
                raise ValidationError('Kill checkpoint missing; no process was stopped')
            time.sleep(.1)
        if not killed:
            raise ValidationError('Kill checkpoint timed out; no process was stopped')
        try:
            pending.result()
        except ValidationError:
            pass  # The first driver is expected to lose the stopped process.
        if run([*adb, 'shell', 'pidof', TEST_ID], allow_failure=True).stdout.strip():
            raise ValidationError('Test process did not terminate')
        drive()  # Same binary/nonce; persistent checkpoint chooses recovery stage.


def _isolated_pid(adb):
    result = run([*adb, 'shell', 'pidof', TEST_ID], timeout=10, allow_failure=True)
    output = result.stdout.strip()
    if result.returncode == 1 and not output and not result.stderr.strip():
        return None
    if result.returncode or result.stderr.strip() or not re.fullmatch(r'[1-9][0-9]*', output):
        raise ValidationError('Cannot verify a single isolated process PID')
    return int(output)


def _start_isolated(adb):
    run([*adb, 'shell', 'am', 'start', '-W', '-n',
         f'{TEST_ID}/app.nianxia.nianxia.MainActivity'])


def restart_isolated_release(adb, run_id, case):
    initial = _isolated_pid(adb)
    if initial is None:
        raise ValidationError('Isolated Release process has no initial PID')
    phase = RELEASE_KILL_PHASES[case]
    deadline = time.monotonic() + 45
    while time.monotonic() < deadline:
        response = run([*adb, 'shell', 'content', 'read', '--uri',
                        f'content://{TEST_ID}.validation/progress/{run_id}'],
                       timeout=10, allow_failure=True)
        if response.returncode == 0:
            try:
                checkpoint = json.loads(response.stdout)
            except ValueError:
                checkpoint = None
            if (isinstance(checkpoint, dict) and checkpoint.get('applicationId') == TEST_ID
                    and checkpoint.get('runId') == run_id and checkpoint.get('case') == case
                    and checkpoint.get('phase') == phase):
                if type(checkpoint.get('pid')) is not int or checkpoint['pid'] != initial:
                    raise ValidationError('Release checkpoint PID did not match the initial process')
                break
        time.sleep(.2)
    else:
        raise ValidationError('Release kill checkpoint timed out; no process was stopped')
    if run([*adb, 'shell', 'getprop', 'ro.kernel.qemu']).stdout.strip() != '1':
        raise ValidationError('Release process stop requires a verified emulator')
    if _isolated_pid(adb) != initial:
        raise ValidationError('Release checkpoint process changed before stop')
    run([*adb, 'shell', 'am', 'force-stop', TEST_ID])
    # Reading the provider could start the process, so use only pidof here.
    if _isolated_pid(adb) is not None:
        raise ValidationError('Isolated Release process did not stop')
    _start_isolated(adb)
    restarted = _isolated_pid(adb)
    if restarted is None or restarted == initial:
        raise ValidationError('Cannot verify a new isolated Release PID')
    return {'checkpoint': phase, 'initialPid': initial, 'restartedPid': restarted}


def require_api24_offline(adb):
    """Android 7 has no cmd wifi status / cmd connectivity airplane-mode.

    Never try to change radios using undocumented settings. Require a
    preconfigured emulator and verify the same conditions again at exit.
    """
    airplane = run([*adb, 'shell', 'settings', 'get', 'global', 'airplane_mode_on']).stdout.strip()
    wifi = run([*adb, 'shell', 'dumpsys', 'wifi']).stdout.splitlines()
    state = run([*adb, 'shell', 'dumpsys', 'connectivity']).stdout.splitlines()
    defaults = [line.strip() for line in state if line.strip().startswith('Active default network:')]
    if (airplane != '1' or wifi[:1] != ['Wi-Fi is disabled']
            or defaults != ['Active default network: none']):
        raise ValidationError('API 24 requires airplane mode, Wi-Fi off and no default network')


def validation_network_snapshot(adb):
    airplane = run([*adb, 'shell', 'settings', 'get', 'global', 'airplane_mode_on']).stdout.strip()
    wifi = run([*adb, 'shell', 'cmd', 'wifi', 'status']).stdout
    match = re.match(r'Wifi is (enabled|disabled)\b', wifi)
    if airplane not in ('0', '1') or match is None:
        raise ValidationError('Cannot safely snapshot emulator network settings')
    return airplane, match.group(1)


def restore_validation_network(adb, snapshot):
    if run([*adb, 'shell', 'getprop', 'ro.kernel.qemu']).stdout.strip() != '1':
        raise ValidationError('Cannot restore network without an emulator')
    if snapshot == API24_OFFLINE:
        if run([*adb, 'shell', 'getprop', 'ro.build.version.sdk']).stdout.strip() != '24':
            raise ValidationError('Compatibility emulator changed during validation')
        require_api24_offline(adb)
        return
    airplane, wifi = snapshot
    failures = []
    for component, command in (
        ('airplane mode', ['cmd', 'connectivity', 'airplane-mode',
                           'enable' if airplane == '1' else 'disable']),
        ('Wi-Fi', ['svc', 'wifi', 'enable' if wifi == 'enabled' else 'disable']),
    ):
        try:
            run([*adb, 'shell', *command])
        except ValidationError:
            failures.append(f'Cannot restore emulator {component}')
    if failures:
        raise ValidationError(' | '.join(failures))
    deadline = time.monotonic() + 10
    while validation_network_snapshot(adb) != snapshot:
        if time.monotonic() >= deadline:
            raise ValidationError('Original emulator network settings were not restored')
        time.sleep(.1)


def disconnect_validation_emulator(adb):
    if run([*adb, 'shell', 'getprop', 'ro.kernel.qemu']).stdout.strip() != '1':
        raise ValidationError('Automatic offline validation requires an emulator')
    if run([*adb, 'shell', 'getprop', 'ro.build.version.sdk']).stdout.strip() == '24':
        require_api24_offline(adb)
        return API24_OFFLINE
    snapshot = validation_network_snapshot(adb)
    try:
        run([*adb, 'shell', 'cmd', 'connectivity', 'airplane-mode', 'enable'])
        run([*adb, 'shell', 'svc', 'wifi', 'disable'])
        deadline = time.monotonic() + 15
        while True:
            state = run([*adb, 'shell', 'dumpsys', 'connectivity']).stdout
            if re.search(r'^Active default network: none\s*$', state, re.MULTILINE):
                return snapshot
            if time.monotonic() >= deadline:
                raise ValidationError('Emulator default network remains connected')
            time.sleep(.1)
    except BaseException as error:
        try:
            restore_validation_network(adb, snapshot)
        except ValidationError as rollback:
            if isinstance(error, ValidationError):
                raise ValidationError(f'{error} | {rollback}') from error
            print(f'Warning: {rollback}', file=sys.stderr)
        raise


def main():
    args = parse_args()
    root = Path(__file__).resolve().parents[1]
    os.chdir(root)
    flutter = os.environ.get('FLUTTER_BIN') or shutil.which('flutter')
    if not flutter:
        raise ValidationError('Set FLUTTER_BIN or put flutter on PATH')
    try:
        devices = json.loads(run([flutter, 'devices', '--machine'], timeout=60).stdout)
    except (ValueError, TypeError) as error:
        raise ValidationError('Cannot verify requested device') from error
    device = next((d for d in devices if d.get('id') == args.device), None)
    if device is None or not str(device.get('targetPlatform', '')).startswith(args.platform):
        raise ValidationError('Requested device is unavailable or has a different platform')
    if args.platform == 'ios' and args.case == 'theme-performance':
        raise ValidationError('Theme sampling requires the guarded Android native-result runner')
    if args.platform == 'ios' and args.mode == 'release':
        raise ValidationError('iOS release installation requires a verified native-device runner; refused')
    if args.mode == 'release' and (args.case in KILL_PHASES or args.case == 'capture-matrix'):
        raise ValidationError('Automatic capture faults require the debug/profile orchestrator; release refused')
    emulator_only = (args.case in OFFLINE_CASES or args.case in ('capture-matrix', 'memo-capture')
                     or args.case in RELEASE_KILL_PHASES)
    if emulator_only and (args.platform != 'android' or device.get('emulator') is not True):
        raise ValidationError('Requested case requires an Android emulator')
    if args.platform != 'android' and args.case in KILL_PHASES:
        raise ValidationError('Process kill validation currently requires Android')
    with ExitStack() as locks:
        if args.platform == 'android':
            locks.enter_context(android_validation_lock(args.device))
        # Flutter's build outputs and iOS app bundle are shared by all
        # invocations from this checkout, even across different devices.
        locks.enter_context(_validation_lock(
            workspace_lock_path(root),
            'Validation is already running in this workspace, or its lock is unavailable',
        ))
        validate(args, root, flutter, device, emulator_only)


def validate(args, root, flutter, device, emulator_only):
    target = 'integration_test/' + (RELEASE_KILL_TARGETS[args.target] if args.case in RELEASE_KILL_PHASES
                                    else 'memo_capture_test.dart' if args.case == 'memo-capture'
                                    else 'isolation_smoke_test.dart' if args.case == 'isolation-smoke'
                                    else 'engine_reconnect_test.dart' if args.case == 'engine-reconnect' else 'deadline_capture_test.dart' if args.case == 'deadline-auto-finalize' else 'search_paging_test.dart' if args.case == 'search-paging' else 'local_jobs_test.dart' if args.case == 'local-jobs' else 'ui_flows_test.dart' if args.case == 'ui-flows' else 'continuous_home_test.dart' if args.case == 'continuous-home' else 'continuous_workflow_test.dart' if args.case == 'continuous-workflow' else 'delete_confirmation_test.dart' if args.case == 'delete-confirmation' else 'search_origin_test.dart' if args.case == 'search-origin' else 'voice_append_test.dart' if args.case == 'voice-append' else 'text_append_test.dart' if args.case == 'text-append' else 'detail_edit_test.dart' if args.case == 'detail-edit' else 'voice_query_test.dart' if args.case == 'voice-query' else 'explicit_search_test.dart' if args.case == 'explicit-search' else 'hold_recording_test.dart' if args.case == 'hold-recording' else 'theme_performance_test.dart' if args.case == 'theme-performance' else 'diagnostics_test.dart' if args.case == 'diagnostics' else TARGETS[args.target])
    if not (root / target).is_file():
        raise ValidationError('Requested test entry point is not implemented')
    run_id = str(uuid.uuid4())
    print(f'Validation run: {run_id}', flush=True)
    definitions = [f'--dart-define=VALIDATION_RUN_ID={run_id}',
                   f'--dart-define=VALIDATION_CASE={args.case}']
    if args.theme_trace:
        definitions.append('--dart-define=THEME_TIMING_TRACE=true')
    adb = None
    before = None
    offline_snapshot = None
    if args.platform == 'android':
        sdk_value = os.environ.get('ANDROID_SDK_ROOT') or os.environ.get('ANDROID_HOME')
        if not sdk_value:
            raise ValidationError('Set ANDROID_SDK_ROOT')
        sdk = Path(sdk_value)
        adb = [str(sdk / 'platform-tools/adb'), '-s', args.device]
        if emulator_only and run([*adb, 'shell', 'getprop', 'ro.kernel.qemu']).stdout.strip() != '1':
            raise ValidationError('Requested case requires an Android emulator')
        aapts = sorted((sdk / 'build-tools').glob('*/aapt'),
                       key=lambda p: tuple(int(n) for n in re.findall(r'\d+', p.parent.name)))
        if not aapts:
            raise ValidationError('Android build-tools unavailable')
        before = formal_installation(adb)
    apk_workspace = tempfile.TemporaryDirectory(prefix='nianxia-validation-apk-') if adb else None
    fingerprint = None
    process_restart = None
    failures = []
    try:
        command = [flutter, 'build', 'apk' if adb else 'ios', f'--{args.mode}',
                   '--target', target, *definitions]
        if adb:
            command += ['--target-platform', 'android-arm64']
        else:
            command += ['--flavor', 'isolated']
            if device.get('emulator'):
                command += ['--simulator']
        run(command)
        if adb:
            built = root / f'build/app/outputs/flutter-apk/app-{args.mode}.apk'
            artifact = Path(apk_workspace.name) / built.name
            try:
                shutil.copyfile(built, artifact)
                if args.evidence is not None:
                    fingerprint = apk_fingerprint(artifact)
            except OSError as error:
                raise ValidationError('Cannot snapshot built APK') from error
            badging = run([str(aapts[-1]), 'dump', 'badging', str(artifact)]).stdout
            identity = re.search(r"^package: name='([^']+)'", badging, re.MULTILINE)
            if identity is None or identity.group(1) != TEST_ID:
                raise ValidationError('APK identity is not the isolated test package; refused')
            run([*adb, 'install', '-r', '-t', str(artifact)])
            if (args.target == 'capture' and args.case != 'isolation-smoke'
                    and args.case not in RELEASE_KILL_PHASES
                    or args.case in ('ui-flows', 'hold-recording', 'memo-capture', 'voice-query', 'detail-edit', 'voice-append')):
                run([*adb, 'shell', 'pm', 'grant', TEST_ID, 'android.permission.RECORD_AUDIO'])
        else:
            destination = 'iphonesimulator' if device.get('emulator') else 'iphoneos'
            artifact = root / 'build/ios' / destination / 'Runner.app'
            try:
                identity = plistlib.loads((artifact / 'Info.plist').read_bytes())['CFBundleIdentifier']
            except (OSError, ValueError, KeyError) as error:
                raise ValidationError('Cannot read built iOS identity; refused') from error
            if identity != TEST_ID:
                raise ValidationError('iOS identity is not the isolated test bundle; refused')
        if args.case in OFFLINE_CASES:
            offline_snapshot = disconnect_validation_emulator(adb)
        if args.mode == 'release' or args.case == 'theme-performance':
            _start_isolated(adb)
            if args.case in RELEASE_KILL_PHASES:
                process_restart = restart_isolated_release(adb, run_id, args.case)
            # Allow 20 full 30-second transcriptions even near the 15 s/sample budget.
            deadline = time.monotonic() + (600 if args.case == 'offline-latency' else 240)
            data = None
            while time.monotonic() < deadline:
                result_command = ([*adb, 'shell', 'content', 'read', '--uri',
                                   f'content://{TEST_ID}.validation/{run_id}']
                                  if args.mode == 'release' else
                                  [*adb, 'exec-out', 'run-as', TEST_ID, 'cat',
                                   f'cache/validation-results/{run_id}.json'])
                response = run(result_command, timeout=10, allow_failure=True)
                if response.returncode == 0:
                    try:
                        data = json.loads(response.stdout)
                    except ValueError:
                        pass
                    if data is not None:
                        break
                time.sleep(0.5)
            require_result(data, run_id, args.case)
            if process_restart is not None:
                metrics = data.get('metrics')
                if (not isinstance(metrics, dict)
                        or type(metrics.get('processRestarted')) is not int
                        or metrics['processRestarted'] != 1
                        or type(metrics.get('recoveryPid')) is not int
                        or metrics['recoveryPid'] != process_restart['restartedPid']):
                    raise ValidationError('Recovery result did not confirm the restarted PID')
        else:
            with tempfile.TemporaryDirectory(prefix='nianxia-validation-result-') as work:
                result_file = Path(work) / 'result.json'
                env = dict(os.environ, NIANXIA_VALIDATION_RESULT=str(result_file),
                           NIANXIA_VALIDATION_RUN_ID=run_id)
                drive = [flutter, 'drive', f'--{args.mode}',
                         '--driver=test_driver/isolated_validation_driver.dart',
                         f'--target={target}', f'--use-application-binary={artifact}',
                         '-d', args.device, '--no-dds', '--keep-app-running', *definitions]
                if not adb:
                    drive += ['--flavor', 'isolated']
                if args.case == 'capture-matrix':
                    drive_with_screen_off(lambda: run(drive, env=env), adb, run_id)
                elif args.case in KILL_PHASES:
                    drive_with_process_kill(lambda: run(drive, env=env, timeout=120), adb, run_id, args.case)
                else:
                    run(drive, env=env)
                try:
                    data = json.loads(result_file.read_text())
                except (OSError, ValueError) as error:
                    raise ValidationError('Guarded test result missing') from error
                require_result(data, run_id, args.case)
    except ValidationError as error:
        failures.append(error)
    finally:
        try:
            if offline_snapshot is not None:
                restore_validation_network(adb, offline_snapshot)
        except ValidationError as error:
            failures.append(error)
        finally:
            try:
                if adb and before is not None:
                    after = formal_installation(adb)
                    if before != after:
                        raise ValidationError('Formal installation changed; stop and inspect')
            except ValidationError as error:
                failures.append(error)
            finally:
                if apk_workspace is not None:
                    try:
                        apk_workspace.cleanup()
                    except OSError:
                        failures.append(ValidationError('Cannot remove temporary validation APK'))
    if failures:
        if len(failures) == 1:
            raise failures[0]
        raise ValidationError(' | '.join(str(error) for error in failures)) from failures[0]
    if args.evidence is not None:
        write_evidence(args.evidence, args=args, apk=fingerprint, data=data,
                       formal_before=before, offline=offline_snapshot,
                       process_restart=process_restart)
    print(f'Passed isolated validation: {args.target}/{args.case} ({args.mode}); formal data not read.')


if __name__ == '__main__':
    try:
        main()
    except ValidationError as error:
        print(f'Error: {error}', file=sys.stderr)
        sys.exit(1)
