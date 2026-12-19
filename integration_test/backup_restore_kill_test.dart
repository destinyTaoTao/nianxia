import 'dart:convert';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nianxia/app/notebook.dart';
import 'package:path/path.dart' as p;

import '../test/support/backup_restore_crash_child.dart';
import '../test/support/backup_restore_crash_scenario.dart';
import '../test/support/media_cleanup_fixture.dart';
import 'support/capture_faults.dart';
import 'support/isolated_validation.dart';

void main() {
  final binding = initializeIsolatedValidation();
  testWidgets('隔离 Release 强制停止后验证备份恢复的提交边界', (tester) async {
    final identity = await requireIsolatedValidation();
    const runId = String.fromEnvironment('VALIDATION_RUN_ID');
    const testCase = String.fromEnvironment('VALIDATION_CASE');
    final (stage, phase) = switch (testCase) {
      'restore-kill-prepared' => (
        RestoreCrashStage.prepared,
        'restore-media-prepared',
      ),
      'restore-kill-transaction' => (
        RestoreCrashStage.transaction,
        'restore-in-transaction',
      ),
      'restore-kill-committed' => (
        RestoreCrashStage.committed,
        'restore-source-committed',
      ),
      _ => throw StateError('Unexpected isolated restore case'),
    };
    final checkpoint = await readCaptureFaultCheckpoint();
    final root = Directory(
      p.join(identity['cacheRoot'] as String, '$restoreCrashRootPrefix$runId'),
    );
    final description = File(p.join(root.path, 'fixture.json'));
    await tester.pumpWidget(
      const Directionality(
        textDirection: TextDirection.ltr,
        child: Text('备份恢复进程隔离验收'),
      ),
    );
    if (checkpoint == null) {
      if (FileSystemEntity.typeSync(root.path, followLinks: false) !=
          FileSystemEntityType.notFound) {
        throw StateError('Synthetic restore fixture already exists');
      }
      await root.create();
      final fixture = await seedRestoreCrashFixture(root);
      await description.writeAsString(
        jsonEncode({
          'parentId': fixture.parentId,
          'archiveHash': fixture.archiveHash,
          'waveHash': fixture.waveHash,
        }),
        flush: true,
      );
      final publish = await prepareValidationCheckpoint(
        phase,
        fixture.parentId,
      );
      await reachRestoreCrashCheckpoint(
        Directory(p.join(root.path, restoreCrashLibrary)),
        File(p.join(root.path, restoreCrashArchive)),
        stage,
        () {
          publish();
          sleep(const Duration(seconds: 45));
          // An expired checkpoint must never unwind the SQLite transaction
          // while the published PID is still alive.
          exit(74);
        },
      );
      throw StateError('Restore returned without a checkpoint');
    }
    expect(checkpoint['phase'], phase);
    expect(checkpoint['pid'], isA<int>());
    expect(checkpoint['pid'], isNot(pid));
    expect(await root.resolveSymbolicLinks(), root.path);
    final data = jsonDecode(await description.readAsString()) as Map;
    final fixture = (
      parentId: data['parentId'] as String,
      archiveHash: data['archiveHash'] as String,
      waveHash: data['waveHash'] as String,
    );
    expect(checkpoint['sessionId'], fixture.parentId);
    final observed = await verifyInterruptedRestore(root, stage, fixture);
    final book = await Notebook.open(
      Directory(p.join(root.path, restoreCrashLibrary)),
      deferMaintenance: true,
    );
    try {
      observed['bulkCleanupWalFrames'] = await verifyMediaCleanupWal(book);
      observed['bulkCleanupIntents'] = mediaCleanupFixtureIntents;
      observed['restoreCleanupWalFrames'] = await verifyRestoreCleanupWal(book);
      observed['restoreCleanupIntents'] = mediaCleanupFixtureIntents;
    } finally {
      await book.close();
    }
    await root.delete(recursive: true);
    binding.reportData = validationResult(
      passed: true,
      metrics: {...observed, 'processRestarted': 1, 'recoveryPid': pid},
    );
  }, timeout: const Timeout(Duration(minutes: 2)));
}
