import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nianxia/app/backup.dart';
import 'package:nianxia/app/notebook.dart';
import 'package:nianxia/data/pcm_wave_writer.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

import 'backup_restore_crash_child.dart';
import 'ordinary_capture_crash_child.dart' show captureCrashPcm;

const _original = '备份中的原始父项';
const _edited = '本地修改的父项';

typedef RestoreCrashFixture = ({
  String parentId,
  String archiveHash,
  String waveHash,
});

Future<RestoreCrashFixture> seedRestoreCrashFixture(Directory root) async {
  final home = Directory(p.join(root.path, restoreCrashLibrary));
  final archive = File(p.join(root.path, restoreCrashArchive));
  final book = await Notebook.open(home);
  try {
    final parent = await book.saveText(_original);
    final draft = await book.beginCapture(parentId: parent.id);
    final writer = await PcmWaveWriter.open(
      draft.path,
      onLimit: () => throw StateError('Unexpected synthetic limit'),
      onFailure: () => throw StateError('Cannot write synthetic PCM'),
    );
    writer.add(captureCrashPcm());
    await writer.close();
    final child = await book.finishCapture(draft);
    final waveHash = await _digest(File(book.audioPath(child)));
    final exported = await BackupService(book).export();
    await exported.copy(archive.path);
    final archiveHash = await _digest(archive);
    await book.edit(parent.id, _edited, expectedRevision: parent.revision);
    await book.delete(child.id);
    return (parentId: parent.id, archiveHash: archiveHash, waveHash: waveHash);
  } finally {
    await book.close();
  }
}

Future<Map<String, num>> verifyInterruptedRestore(
  Directory root,
  RestoreCrashStage stage,
  RestoreCrashFixture fixture,
) async {
  final home = Directory(p.join(root.path, restoreCrashLibrary));
  final archive = File(p.join(root.path, restoreCrashArchive));
  final pending = _pending(home);
  expect(pending, hasLength(1));
  final staged = File(p.join(home.path, 'audio', pending.single));
  expect(await _digest(staged), fixture.waveHash);
  final waveBytes = await staged.length();
  final work = Directory(p.join(home.path, 'imports'));
  expect(work.existsSync(), isTrue);
  final committed = stage == RestoreCrashStage.committed;
  String? restoredAudio;
  for (var reopen = 0; reopen < 2; reopen++) {
    final current = await Notebook.open(home);
    try {
      expect((await current.get(fixture.parentId))?.body, _edited);
      expect(_pending(home), isEmpty);
      expect(work.existsSync(), isFalse);
      final hasRestored = committed || reopen > 0;
      expect(await current.records, hasLength(hasRestored ? 3 : 1));
      expect(staged.existsSync(), committed);
      final report = await BackupService(current).restore(archive);
      expect(report.added, hasRestored ? 0 : 2);
      expect(report.skipped, hasRestored ? 2 : 0);
      expect(report.conflicts, hasRestored ? 0 : 1);
      final records = await current.records;
      expect(records, hasLength(3));
      final restoredParent = records.singleWhere(
        (row) => row.body == _original,
      );
      final restoredChild = records.singleWhere((row) => row.audio != null);
      expect(restoredChild.parentId, restoredParent.id);
      expect(restoredChild.durationMs, 1000);
      expect(
        await _digest(File(current.audioPath(restoredChild))),
        fixture.waveHash,
      );
      restoredAudio ??= restoredChild.audio;
      expect(restoredChild.audio, restoredAudio);
      if (committed) expect(restoredChild.audio, pending.single);
      expect(_pending(home), isEmpty);
      final media = await Directory(p.join(home.path, 'audio')).list().toList();
      expect(media.map((entry) => p.basename(entry.path)), [restoredAudio]);
      expect(await _digest(archive), fixture.archiveHash);
    } finally {
      await current.close();
    }
  }
  return {
    'verifiedOpens': 2,
    'sourceRowsOnFirstOpen': committed ? 3 : 1,
    'sourceRowsAfterRetry': 3,
    'mediaBytesVerified': waveBytes,
    'verifiedIdempotentRetry': 1,
    'verifiedOriginalEdit': 1,
    'verifiedCleanupIntent': 1,
  };
}

List<String> _pending(Directory home) {
  final db = sqlite3.open(
    p.join(home.path, 'records.sqlite'),
    mode: OpenMode.readOnly,
  );
  try {
    expect(db.userVersion, 2);
    return db
        .select('SELECT audio FROM pending_media_deletions')
        .map((row) => row['audio'] as String)
        .toList();
  } finally {
    db.close();
  }
}

Future<String> _digest(File file) async =>
    (await sha256.bind(file.openRead()).first).toString();
