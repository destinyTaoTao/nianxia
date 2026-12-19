import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:nianxia/app/notebook.dart';
import 'package:nianxia/data/backup_codec.dart'
    show createIncoming, openIncoming;
import 'package:nianxia/data/restore_store.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

import 'storage_probe.dart';

const mediaCleanupFixtureIntents = 320;

Future<int> verifyMediaCleanupWal(Notebook book) async {
  final names = List.generate(
    mediaCleanupFixtureIntents,
    (index) => 'media-${(index + 1).toString().padLeft(4, '0')}.wav',
  );
  return _verifyCleanupWal(book, 'Media cleanup', names, book.runMaintenance);
}

Future<int> verifyRestoreCleanupWal(Notebook book) async {
  final imports = await Directory(p.join(book.home.path, 'imports')).create();
  final work = await imports.createTemp('cleanup-fixture-');
  try {
    final entries = List.generate(mediaCleanupFixtureIntents, (index) {
      final id = 'fixture-${index.toString().padLeft(4, '0')}';
      return (id, RestoreStore.preparedMediaName(work.path, id));
    });
    seedRestoreCleanupStage(work, entries);
    return await _verifyCleanupWal(
      book,
      'Restore cleanup',
      entries.map((entry) => entry.$2).toList(),
      () async {
        expect(await book.repository.cleanupRestore(work.path), 0);
      },
    );
  } finally {
    await work.delete(recursive: true);
  }
}

void seedRestoreCleanupStage(Directory work, Iterable<(String, String)> rows) {
  final stage = openIncoming(work.path);
  try {
    createIncoming(stage);
    stage.execute('BEGIN');
    for (final (id, name) in rows) {
      stage.execute(
        'INSERT INTO incoming(id,json,fingerprint,duration_ms,new_audio) VALUES(?,?,?,?,?)',
        [id, '{}', '', 1000, name],
      );
    }
    stage.execute('COMMIT');
  } finally {
    stage.close();
  }
}

Future<int> _verifyCleanupWal(
  Notebook book,
  String label,
  List<String> names,
  Future<void> Function() cleanup,
) async {
  expect(await book.repository.pendingMediaDeletions(), isEmpty);
  StorageProbe(book).execute(
    'INSERT INTO pending_media_deletions(audio) VALUES ${List.filled(names.length, '(?)').join(',')}',
    names,
  );
  final dbPath = p.join(book.home.path, 'records.sqlite');
  final reader = sqlite3.open(dbPath, mode: OpenMode.readOnly);
  try {
    // Pin a known WAL snapshot so checkpointing cannot reset file length.
    reader.execute('BEGIN');
    expect(
      reader
          .select('SELECT count(*) FROM pending_media_deletions')
          .single
          .values
          .single,
      names.length,
    );
    final pageBytes =
        reader.select('PRAGMA page_size').single.values.single as int;
    final wal = File('$dbPath-wal');
    final before = wal.lengthSync();
    await cleanup();
    expect(await book.repository.pendingMediaDeletions(), isEmpty);
    final frames = (wal.lengthSync() - before) ~/ (pageBytes + 24);
    // ignore: avoid_print
    print('$label WAL: ${names.length} intents, $frames frames');
    expect(frames, isPositive);
    expect(frames, lessThan(48));
    return frames;
  } finally {
    reader.close();
  }
}
