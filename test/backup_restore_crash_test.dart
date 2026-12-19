import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:uuid/uuid.dart';

import 'support/backup_restore_crash_child.dart'
    show
        RestoreCrashStage,
        restoreCrashOwner,
        restoreCrashReady,
        restoreCrashRootPrefix;
import 'support/backup_restore_crash_scenario.dart';
import 'support/host_dart_executable.dart';

Future<void> _killAt(Directory root, RestoreCrashStage stage) async {
  final token = const Uuid().v4();
  await File(p.join(root.path, restoreCrashOwner)).writeAsString(token);
  final child = await Process.start(hostDartExecutable(), [
    '--packages=${File('.dart_tool/package_config.json').absolute.path}',
    File('test/support/backup_restore_crash_child.dart').absolute.path,
    root.path,
    stage.name,
    token,
  ]);
  final errors = child.stderr.transform(utf8.decoder).join();
  final output = child.stdout.drain<void>();
  final force = Platform.isWindows
      ? ProcessSignal.sigterm
      : ProcessSignal.sigkill;
  var exited = false;
  final exit = child.exitCode.then((value) {
    exited = true;
    return value;
  });
  try {
    final ready = File(p.join(root.path, restoreCrashReady));
    final watch = Stopwatch()..start();
    while (!ready.existsSync() &&
        !exited &&
        watch.elapsed < const Duration(seconds: 15)) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    expect(ready.existsSync(), isTrue, reason: stage.name);
    expect(await ready.readAsString(), '$token/${stage.name}');
    expect(child.kill(force), isTrue);
    expect(await exit, Platform.isWindows ? isNot(0) : -force.signalNumber);
  } finally {
    if (!exited) child.kill(force);
    await exit;
    await output;
    expect(await errors, isEmpty);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  for (final stage in RestoreCrashStage.values) {
    test('恢复进程强制终止后保持原文、原音及幂等重试 ${stage.name}', () async {
      final root = await Directory.systemTemp.createTemp(
        restoreCrashRootPrefix,
      );
      addTearDown(() => root.delete(recursive: true));
      final fixture = await seedRestoreCrashFixture(root);
      await _killAt(root, stage);
      await verifyInterruptedRestore(root, stage, fixture);
    });
  }
}
