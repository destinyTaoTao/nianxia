import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:nianxia/app/notebook.dart';
import 'package:nianxia/data/media_cleanup.dart';

import 'recording_search_test.dart' show writeWave;
import 'support/media_cleanup_fixture.dart';
import 'support/storage_probe.dart';

void main() {
  late Directory home;
  setUp(() async {
    home = await Directory.systemTemp.createTemp('nianxia-storage-lifecycle-');
  });
  tearDown(() async => home.delete(recursive: true));

  test('备份媒体租约期间拒绝删除但允许编辑和新记录，嵌套释放后可删除', () async {
    final book = await Notebook.open(home);
    addTearDown(book.close);
    final record = await book.saveText('原始正文');
    await book.withMediaLease(() async {
      await expectLater(
        book.delete(record.id),
        throwsA(isA<NotebookException>()),
      );
      await book.edit(record.id, '用户编辑', expectedRevision: record.revision);
      await book.saveText('备份期间新记录');
      await book.withMediaLease(() async {
        await expectLater(
          book.delete(record.id),
          throwsA(isA<NotebookException>()),
        );
      });
      await expectLater(
        book.delete(record.id),
        throwsA(isA<NotebookException>()),
      );
    });
    expect((await book.get(record.id))!.body, '用户编辑');
    await book.delete(record.id);
    expect((await book.records).single.body, '备份期间新记录');
  });

  test('备份失败释放媒体租约，不把删除永久锁住', () async {
    final book = await Notebook.open(home);
    addTearDown(book.close);
    final record = await book.saveText('原始正文');
    await expectLater(
      book.withMediaLease<void>(
        () async => throw const FileSystemException('full'),
      ),
      throwsA(isA<FileSystemException>()),
    );
    await book.delete(record.id);
    expect((await book.records), isEmpty);
  });

  test('采集中和媒体租约期间维护不移动音频，空闲后可再处理', () async {
    final book = await Notebook.open(home, deferMaintenance: true);
    addTearDown(book.close);
    final orphan = File('${home.path}/audio/synthetic-orphan.wav');
    await orphan.writeAsBytes([1, 2, 3]);
    book.captureActive = true;
    await book.runMaintenance();
    expect(await orphan.exists(), isTrue);
    book.captureActive = false;
    await book.withMediaLease(() async {
      await book.runMaintenance();
      expect(await orphan.exists(), isTrue);
    });
    final draft = await book.beginCapture();
    await writeWave(draft.path);
    final saved = await book.finishCapture(draft);
    await book.runMaintenance();
    expect(await File(book.audioPath(saved)).exists(), isTrue);
    expect(await orphan.exists(), isFalse);
  });

  test('启动未知孤儿音频保留在隔离目录，不永久删除字节', () async {
    var book = await Notebook.open(home);
    final record = await book.saveText('健康资料');
    await book.close();
    await File('${home.path}/audio/unknown.wav').writeAsBytes([1, 2, 3, 4]);
    book = await Notebook.open(home);
    addTearDown(book.close);
    expect((await book.get(record.id))!.body, '健康资料');
    final retained = await Directory('${home.path}/quarantine')
        .list(recursive: true)
        .where((f) => f is File)
        .toList();
    expect(retained.length, 1);
    expect(await File(retained.single.path).readAsBytes(), [1, 2, 3, 4]);
    expect(book.recoveryWarnings, greaterThan(0));
  });

  test('启动恢复失败释放SQLite连接，重试前不残留文件锁', () async {
    final book = await Notebook.open(home);
    await book.saveText('保留原文');
    StorageProbe(book).execute("UPDATE records SET transcription='running'");
    StorageProbe(book).execute(
      "CREATE TRIGGER fail_startup BEFORE UPDATE OF transcription ON records BEGIN SELECT RAISE(ABORT,'startup failure'); END",
    );
    await book.close();
    await expectLater(Notebook.open(home), throwsA(isA<NotebookException>()));
    final check = sqlite3.open('${home.path}/records.sqlite');
    try {
      check.execute('PRAGMA locking_mode = EXCLUSIVE');
      check.execute('BEGIN EXCLUSIVE');
      expect(check.select('SELECT body FROM records').single['body'], '保留原文');
      check.execute('ROLLBACK');
    } finally {
      check.close();
    }
  });

  test('删除提交后进程中断，重启按日志清理，不把已删音频隔离保留', () async {
    var book = await Notebook.open(home);
    final draft = await book.beginCapture();
    await writeWave(draft.path);
    final saved = await book.finishCapture(draft);
    final audioPath = book.audioPath(saved);
    (await book.repository.delete(
      saved.id,
    )); // Simulate termination before file unlink.
    expect(await File(audioPath).exists(), isTrue);
    await book.close();
    book = await Notebook.open(home);
    addTearDown(book.close);
    expect((await book.records), isEmpty);
    expect(await File(audioPath).exists(), isFalse);
    expect((await book.repository.pendingMediaDeletions()), isEmpty);
    expect(await Directory('${home.path}/quarantine').exists(), isFalse);
  });

  test('媒体清理确认SQL失败不会误报已提交的删除失败，重启仍可打开', () async {
    var book = await Notebook.open(home);
    final draft = await book.beginCapture();
    await writeWave(draft.path);
    final saved = await book.finishCapture(draft);
    StorageProbe(book).execute(
      "CREATE TRIGGER fail_cleanup_ack BEFORE DELETE ON pending_media_deletions BEGIN SELECT RAISE(ABORT,'test cleanup failure'); END",
    );
    try {
      await book.delete(saved.id);
      expect((await book.get(saved.id)), isNull);
      expect(await File(book.audioPath(saved)).exists(), isFalse);
      expect((await book.repository.pendingMediaDeletions()), [saved.audio]);
      expect(book.recoveryWarnings, greaterThan(0));
    } finally {
      await book.close();
    }
    book = await Notebook.open(home);
    addTearDown(book.close);
    expect((await book.records), isEmpty);
    expect((await book.repository.pendingMediaDeletions()), [saved.audio]);
    StorageProbe(book).execute('DROP TRIGGER fail_cleanup_ack');
    await book.delete(saved.id);
    expect((await book.repository.pendingMediaDeletions()), isEmpty);
  });

  test('已删音频清理失败保留日志，阻塞目录移除后重启可重试', () async {
    var book = await Notebook.open(home);
    final draft = await book.beginCapture();
    await writeWave(draft.path);
    final saved = await book.finishCapture(draft);
    final path = book.audioPath(saved);
    await File(path).delete();
    await Directory(path).create();
    await book.delete(saved.id);
    expect((await book.get(saved.id)), isNull);
    expect((await book.repository.pendingMediaDeletions()), [saved.audio]);
    expect(book.recoveryWarnings, greaterThan(0));
    await book.close();
    await Directory(path).delete();
    book = await Notebook.open(home);
    addTearDown(book.close);
    expect((await book.repository.pendingMediaDeletions()), isEmpty);
  });

  test('大量已中断的媒体清理共享有界的原库提交次数', () async {
    final book = await Notebook.open(home, deferMaintenance: true);
    addTearDown(book.close);
    await verifyMediaCleanupWal(book);
  });

  test('清理前面批次时加入引用，保留后来提交的原音', () async {
    final book = await Notebook.open(home, deferMaintenance: true);
    addTearDown(book.close);
    final vault = Directory('${home.path}/audio');
    final blocked = Directory('${vault.path}/media-0000.wav')..createSync();
    final first = File('${vault.path}/media-0001.wav')
      ..writeAsStringSync('gone');
    final retained = File('${vault.path}/protected.wav');
    await writeWave(retained.path);
    final expected = await retained.readAsBytes();
    StorageProbe(book).execute('''
      WITH RECURSIVE entries(n) AS (
        SELECT 0 UNION ALL SELECT n+1 FROM entries WHERE n<768
      )
      INSERT INTO pending_media_deletions(audio)
        SELECT printf('media-%04d.wav', n) FROM entries
        UNION ALL SELECT 'protected.wav'
    ''');

    final cleanup = book.runMaintenance();
    try {
      await _waitForUnlink(first);
      expect(retained.existsSync(), isTrue, reason: 'still ahead of cleanup');
      await _insertAudioReference(book, 'protected.wav');
    } finally {
      await cleanup;
    }
    expect(await retained.readAsBytes(), expected);
    expect(blocked.existsSync(), isTrue);
    expect(await book.repository.pendingMediaDeletions(), ['media-0000.wav']);
    expect(book.recoveryWarnings, greaterThan(0));
  });

  test('清理途中出现比游标更早的删除意图，会在本次清理完成', () async {
    final book = await Notebook.open(home, deferMaintenance: true);
    addTearDown(book.close);
    final draft = await book.beginCapture();
    await writeWave(draft.path);
    final saved = await book.finishCapture(draft);
    final path = File(book.audioPath(saved));
    final first = File('${home.path}/audio/media-0000.wav')
      ..writeAsStringSync('gone');
    StorageProbe(book).execute('''
      WITH RECURSIVE entries(n) AS (
        SELECT 0 UNION ALL SELECT n+1 FROM entries WHERE n<768
      )
      INSERT INTO pending_media_deletions(audio)
        SELECT printf('media-%04d.wav', n) FROM entries
    ''');
    final cleanup = book.runMaintenance();
    try {
      await _waitForUnlink(first);
      await book.delete(saved.id);
    } finally {
      await cleanup;
    }
    expect(path.existsSync(), isFalse);
    expect(await book.repository.pendingMediaDeletions(), isEmpty);
  });

  test('检查媒体目录期间取得的备份租约优先于维护清理', () async {
    final book = await Notebook.open(home, deferMaintenance: true);
    addTearDown(book.close);
    final audio = File('${home.path}/audio/import-staged.wav');
    await writeWave(audio.path);
    StorageProbe(book).execute(
      'INSERT INTO pending_media_deletions(audio) VALUES(?)',
      ['import-staged.wav'],
    );
    final maintenance = book.runMaintenance();
    await book.withMediaLease(() async {
      await maintenance.timeout(const Duration(seconds: 5));
      expect(audio.existsSync(), isTrue);
    });
    await book.runMaintenance();
    expect(audio.existsSync(), isFalse);
    expect(await book.repository.pendingMediaDeletions(), isEmpty);
  });

  test('异常意图保留且不会阻断其他录音清理', () async {
    final book = await Notebook.open(home, deferMaintenance: true);
    addTearDown(book.close);
    final probe = StorageProbe(book);
    probe.execute(
      "INSERT INTO pending_media_deletions(audio) VALUES(NULL), (X'01'), ('absent.wav')",
    );
    await book.runMaintenance();
    expect(
      probe
          .select('SELECT typeof(audio) AS kind FROM pending_media_deletions')
          .map((row) => row['kind']),
      unorderedEquals(['null', 'blob']),
    );
    expect(book.recoveryWarnings, greaterThan(0));
  });

  for (final (name, alias) in const [
    ('legacy.wav', 'LEGACY.wav'),
    ('Äudio.wav', 'ÄUDIO.wav'),
    ('lim~原音.wav', 'LIM~原音.WAV'),
  ]) {
    test('保留仍被不同大小写路径引用的同一份原音 $name', () async {
      final book = await Notebook.open(home, deferMaintenance: true);
      addTearDown(book.close);
      final original = File('${home.path}/audio/$name');
      await writeWave(original.path);
      if (!File('${home.path}/audio/$alias').existsSync()) {
        markTestSkipped('Fixture requires a case-insensitive media directory.');
        return;
      }
      final contents = await original.readAsBytes();
      await _insertAudioReference(book, alias);
      StorageProbe(
        book,
      ).execute('INSERT INTO pending_media_deletions(audio) VALUES(?)', [name]);
      await book.runMaintenance();
      expect(await original.readAsBytes(), contents);
      expect(await book.repository.pendingMediaDeletions(), isEmpty);
    });
  }

  test('现存 WAV 的大小写别名按索引范围查找，索引缺失时仍保护引用', () async {
    final book = await Notebook.open(home, deferMaintenance: true);
    addTearDown(book.close);
    const name = 'abcfde00-0000-4000-8000-000000000001.wav';
    const alias = 'AbCfDE00-0000-4000-8000-000000000001.WAV';
    const stale = 'abcfde00-0000-4000-8000-000000000002.wav';
    const blobName = 'abcfde00-0000-4000-8000-000000000003.wav';
    final original = File('${home.path}/audio/$name');
    final unattached = File('${home.path}/audio/$stale');
    final withBlobReference = File('${home.path}/audio/$blobName');
    await writeWave(original.path);
    if (!File('${home.path}/audio/$alias').existsSync()) {
      markTestSkipped('Fixture requires a case-insensitive media directory.');
      return;
    }
    await writeWave(withBlobReference.path);
    final contents = await original.readAsBytes();
    final blobContents = await withBlobReference.readAsBytes();
    await _insertAudioReference(book, alias);
    withFixtureRepository(book, (repository) {
      final db = repository.db;
      db.execute('''
        WITH RECURSIVE entries(n) AS (
          SELECT 1 UNION ALL SELECT n+1 FROM entries WHERE n<8192
        ) INSERT INTO records (
          id,body,created_at,timezone,offset_minutes,revision,favorite,audio,
          duration_ms,transcription
        ) SELECT 'fixture-'||n,'','2026-03-01T00:00:00Z','UTC',0,1,0,
          printf('%08x-0000-4000-8000-000000000000.wav',n),1000,'done'
          FROM entries
      ''');
      db.execute(
        '''
        INSERT INTO records (
          id,body,created_at,timezone,offset_minutes,revision,favorite,audio,
          duration_ms,transcription
        ) VALUES ('fixture-blob','','2026-03-01T00:00:00Z','UTC',0,1,0,
          CAST(? AS BLOB),1000,'done')
      ''',
        [blobName.toUpperCase()],
      );
      var foldedRows = 0;
      db.createFunction(
        functionName: 'lower',
        argumentCount: const AllowedArgumentCount(1),
        function: (arguments) {
          foldedRows++;
          // All filenames in this fixture are ASCII, matching SQLite lower().
          final value = arguments[0];
          return (value is String
                  ? value
                  : String.fromCharCodes(value as List<int>))
              .toLowerCase();
        },
      );
      final cleanup = MediaCleanup(repository, home);
      for (final indexAvailable in [true, false]) {
        if (!indexAvailable) db.execute('DROP INDEX records_audio');
        unattached.writeAsBytesSync(contents);
        db.execute(
          'INSERT INTO pending_media_deletions(audio) VALUES(?),(?),(?)',
          [name, stale, blobName],
        );
        foldedRows = 0;
        expect(cleanup.cleanNamedBatch([name, stale, blobName]), 0);
        expect(original.readAsBytesSync(), contents);
        expect(withBlobReference.readAsBytesSync(), blobContents);
        expect(unattached.existsSync(), isFalse);
        expect(repository.pendingMediaDeletions(), isEmpty);
        if (indexAvailable) expect(foldedRows, lessThan(256));
      }
    });
  });

  test('路径查询没有权限时保留清理意图', () async {
    final book = await Notebook.open(home, deferMaintenance: true);
    addTearDown(book.close);
    final vault = Directory('${home.path}/audio');
    final audio = File('${vault.path}/blocked.wav');
    await writeWave(audio.path);
    StorageProbe(book).execute(
      "INSERT INTO pending_media_deletions(audio) VALUES('blocked.wav')",
    );
    expect((await Process.run('chmod', ['600', vault.path])).exitCode, 0);
    try {
      var inaccessible = false;
      try {
        audio.resolveSymbolicLinksSync();
      } on FileSystemException catch (error) {
        inaccessible = error.osError?.errorCode == 13;
      }
      if (!inaccessible) {
        markTestSkipped('Fixture requires filesystem permission enforcement.');
        return;
      }
      final page = await book.repository.cleanupMediaPage(null);
      expect(page.warnings, 1);
      expect(await book.repository.pendingMediaDeletions(), ['blocked.wav']);
    } finally {
      expect((await Process.run('chmod', ['700', vault.path])).exitCode, 0);
    }
    expect(audio.existsSync(), isTrue);
    await book.runMaintenance();
    expect(audio.existsSync(), isFalse);
    expect(await book.repository.pendingMediaDeletions(), isEmpty);
  }, skip: Platform.isWindows);

  test('准备隔离目录时提交的原音引用可阻止后续移动', () async {
    final book = await Notebook.open(home, deferMaintenance: true);
    addTearDown(book.close);
    final original = File('${home.path}/audio/fresh.wav');
    await writeWave(original.path);
    final contents = await original.readAsBytes();
    final quarantine = Directory('${home.path}/quarantine');
    final entered = Completer<void>();
    final release = Completer<void>();
    final outside = Zone.current;
    final running = IOOverrides.runZoned(
      book.runMaintenance,
      createDirectory: (path) => path == quarantine.path
          ? _PausedDirectory(quarantine, entered, release, outside)
          : outside.run(() => Directory(path)),
    );
    try {
      await entered.future.timeout(const Duration(seconds: 5));
      await _insertAudioReference(book, 'fresh.wav');
    } finally {
      release.complete();
      await running;
    }
    expect(await original.readAsBytes(), contents);
  });
}

Future<void> _waitForUnlink(File file) async {
  final watch = Stopwatch()..start();
  while (file.existsSync() && watch.elapsed < const Duration(seconds: 5)) {
    await Future<void>.delayed(const Duration(milliseconds: 1));
  }
  expect(file.existsSync(), isFalse);
}

Future<void> _insertAudioReference(Notebook book, String audio) =>
    book.repository.insert(
      Record(
        id: '12345678-1234-4234-8234-123456789012',
        body: '清理期间提交的原音',
        createdAt: DateTime.utc(2026, 3, 1),
        timezone: 'UTC',
        offsetMinutes: 0,
        audio: audio,
        durationMs: 1000,
      ),
    );

class _PausedDirectory implements Directory {
  _PausedDirectory(this.directory, this.entered, this.release, this.outside);

  final Directory directory;
  final Completer<void> entered, release;
  final Zone outside;

  @override
  String get path => directory.path;

  @override
  Future<String> resolveSymbolicLinks() => directory.resolveSymbolicLinks();

  @override
  Future<Directory> create({bool recursive = false}) async {
    entered.complete();
    await release.future;
    return outside.run(() => directory.create(recursive: recursive));
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
