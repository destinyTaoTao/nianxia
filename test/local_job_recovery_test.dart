import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:nianxia/app/notebook.dart';
import 'package:nianxia/domain/local_job.dart';
import 'package:nianxia/domain/ports.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:crypto/crypto.dart';

import 'recording_search_test.dart' show writeWave;

class _JobSpeech implements Transcriber {
  int calls = 0;
  @override
  Future<String> transcribe(String path) async {
    calls++;
    return 'synthetic committed transcript';
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory home;
  late Notebook book;
  setUp(() async {
    home = await Directory.systemTemp.createTemp('nx-jobs-');
    book = await Notebook.open(home);
  });
  tearDown(() async {
    await book.close();
    await home.delete(recursive: true);
  });
  test('sourceCommittedBeforeJobAckDoesNotRepeatInference', () async {
    final draft = await book.beginCapture();
    await writeWave(draft.path);
    final saved = await book.finishCapture(draft);
    final job = await book.claimLocalJob(
      kinds: {JobKind.transcription},
      speechModelVersion: 'speech-v1',
    );
    expect(job, isNotNull);
    final speech = _JobSpeech();
    expect(await book.transcribe(saved.id, speech), isTrue);
    await book.close();
    book = await Notebook.open(home);
    expect(
      await book.claimLocalJob(
        kinds: {JobKind.transcription},
        speechModelVersion: 'speech-v1',
      ),
      isNull,
    );
    expect(speech.calls, 1);
    expect(
      (await book.get(saved.id))!.transcript,
      'synthetic committed transcript',
    );
  });
  test(
    'newRevisionInvalidatesOldLease without overwriting edited source',
    () async {
      final saved = await book.saveText('original synthetic');
      final job = await book.claimLocalJob(kinds: {JobKind.embedding});
      expect(job, isNotNull);
      await book.edit(saved.id, 'edited synthetic', expectedRevision: 1);
      await book.finishLocalJob(job!, outcome: JobOutcome.succeeded);
      final next = await book.claimLocalJob(kinds: {JobKind.embedding});
      expect(next!.sourceRevision, 2);
      expect(next.leaseToken, isNot(job.leaseToken));
      expect((await book.get(saved.id))!.body, 'edited synthetic');
    },
  );
  test('futureJobsStoreDoesNotBlockRecords and remains unchanged', () async {
    final file = File('${home.path}/jobs.sqlite');
    final db = sqlite3.open(file.path);
    db.execute('PRAGMA application_id=${0x4e584a42}');
    db.execute('PRAGMA user_version=2');
    db.execute('CREATE TABLE future(value TEXT)');
    db.execute('INSERT INTO future VALUES(?)', ['future sentinel']);
    db.close();
    final before = sha256.convert(await file.readAsBytes());
    final saved = await book.saveText('source remains usable');
    expect(await book.claimLocalJob(), isNull);
    expect((await book.get(saved.id))!.body, 'source remains usable');
    expect(sha256.convert(await file.readAsBytes()), before);
  });
  test('transient retry uses one and five second backoff then stops at three attempts', () async {
    await book.saveText('synthetic retry');
    final first = (await book.claimLocalJob(kinds: {JobKind.embedding}))!;
    await book.finishLocalJob(first, outcome: JobOutcome.failedTransient);
    expect(await book.claimLocalJob(kinds: {JobKind.embedding}), isNull);
    final db = sqlite3.open('${home.path}/jobs.sqlite');
    db.execute('UPDATE jobs SET next_attempt_at=0');
    db.close();
    final second = (await book.claimLocalJob(kinds: {JobKind.embedding}))!;
    expect(second.attempt, 2);
    await book.finishLocalJob(second, outcome: JobOutcome.failedTransient);
    final check = sqlite3.open('${home.path}/jobs.sqlite');
    final row = check.select('SELECT next_attempt_at FROM jobs WHERE key=?', [
      second.key,
    ]).single;
    expect(
      (row['next_attempt_at'] as int) -
          DateTime.now().toUtc().millisecondsSinceEpoch,
      greaterThan(4000),
    );
    check.execute('UPDATE jobs SET next_attempt_at=0');
    check.close();
    final third = (await book.claimLocalJob(kinds: {JobKind.embedding}))!;
    expect(third.attempt, 3);
    await book.finishLocalJob(third, outcome: JobOutcome.failedTransient);
    expect(await book.claimLocalJob(kinds: {JobKind.embedding}), isNull);
  });
  test('deleted source and hot model invalidate old leases; corrupt sidecar leaves originals available', () async {
    final saved = await book.saveText('synthetic delete');
    final old = (await book.claimLocalJob(kinds: {JobKind.embedding}))!;
    await book.setSearchModelVersion('replacement');
    await book.finishLocalJob(old, outcome: JobOutcome.succeeded);
    final current = (await book.claimLocalJob(kinds: {JobKind.embedding}))!;
    expect(current.modelGeneration, 'replacement');
    await book.delete(saved.id);
    await book.finishLocalJob(current, outcome: JobOutcome.failedTransient);
    expect(await book.claimLocalJob(), isNull);
    await book.close();
    await File('${home.path}/jobs.sqlite')
        .writeAsString('corrupt synthetic cache');
    book = await Notebook.open(home);
    final usable = await book.saveText('retained source');
    expect(await book.claimLocalJob(), isNull);
    expect((await book.get(usable.id))!.body, 'retained source');
  });
  test(
    '第二个存储实例等待活跃租约，释放所有权后接管',
    () async {
      const kinds = {JobKind.embedding};
      final record = await book.saveText('synthetic owned lease');
      final first = (await book.claimLocalJob(kinds: kinds))!;
      final second = await Notebook.open(home);
      try {
        expect(await second.claimLocalJob(kinds: kinds), isNull);
        expect((await second.get(record.id))?.body, record.body);
        final check = sqlite3.open('${home.path}/jobs.sqlite');
        try {
          final row = check.select(
            'SELECT state,lease_token FROM jobs WHERE key=?',
            [first.key],
          ).single;
          expect(row['state'], 'running');
          expect(row['lease_token'], first.leaseToken);
        } finally {
          check.close();
        }
        await book.close();
        final retry = await second.repository.nextLocalJobAttempt(kinds);
        expect(retry, isNotNull);
        await Future<void>.delayed(
          retry!.difference(DateTime.now().toUtc()) + const Duration(milliseconds: 30),
        );
        expect(
          (await second.repository.localJobSchedule(kinds)).availability,
          JobQueueAvailability.busy,
        );
        final renewed = (await second.claimLocalJob(kinds: kinds))!;
        expect(renewed.attempt, 2);
        expect(renewed.leaseToken, isNot(first.leaseToken));
        await second.finishLocalJob(first, outcome: JobOutcome.failedPermanent);
        final probe = sqlite3.open('${home.path}/jobs.sqlite');
        try {
          expect(
            probe.select('SELECT lease_token FROM jobs').single['lease_token'],
            renewed.leaseToken,
          );
        } finally {
          probe.close();
        }
      } finally {
        await second.close();
      }
    },
  );

  test('首次打开时留下的空任务库可以完成初始化', () async {
    final unused = File('${home.path}/jobs.sqlite');
    await unused.writeAsBytes([]);
    final record = await book.saveText('空缓存可重建');
    final claimed = await book.claimLocalJob(kinds: {JobKind.embedding});
    expect(claimed?.sourceId, record.id);
    expect(claimed?.attempt, 1);
    expect(claimed?.leaseToken, isNotEmpty);
  });

  test('未标识且含其他表的任务库原样保留', () async {
    final file = File('${home.path}/jobs.sqlite');
    final db = sqlite3.open(file.path);
    try {
      db.execute('CREATE TABLE unrelated(value TEXT)');
      db.execute("INSERT INTO unrelated VALUES ('fixture')");
    } finally {
      db.close();
    }
    final before = sha256.convert(await file.readAsBytes());
    final record = await book.saveText('源资料可用');
    expect(await book.claimLocalJob(kinds: {JobKind.embedding}), isNull);
    expect((await book.get(record.id))?.body, record.body);
    expect(sha256.convert(await file.readAsBytes()), before);
  });

  for (final name in [
    'jobs-owner.sqlite',
    'jobs.sqlite-wal',
    'jobs-owner.sqlite-shm',
    'jobs.sqlite-journal',
  ]) {
    test('任务缓存拒绝跟随 $name 链接', () async {
      final outside = await Directory.systemTemp.createTemp('nx-link-target-');
      try {
        final target = await File('${outside.path}/fixture.sqlite')
            .writeAsBytes([]);
        final link = await Link('${home.path}/$name').create(target.path);
        final record = await book.saveText('链接应拒绝');
        expect(await book.claimLocalJob(kinds: {JobKind.embedding}), isNull);
        expect(await link.target(), target.path);
        expect(await target.length(), 0);
        expect((await book.get(record.id))?.body, record.body);
      } finally {
        await outside.delete(recursive: true);
      }
    });
  }

  test('任务库辅助文件与原库硬链接同 inode 时保持原库字节', () async {
    final record = await book.saveText('原库不能被任务缓存打开');
    final raw = File('${home.path}/records.sqlite');
    await book.close();
    final before = sha256.convert(await raw.readAsBytes());
    book = await Notebook.open(home);
    final alias = '${home.path}/jobs.sqlite-wal';
    final linked = await Process.run('ln', [raw.path, alias]);
    expect(linked.exitCode, 0);
    try {
      expect(await book.claimLocalJob(kinds: {JobKind.embedding}), isNull);
      expect(FileSystemEntity.identicalSync(raw.path, alias), isTrue);
    } finally {
      await File(alias).delete();
    }
    await book.close();
    expect(sha256.convert(await raw.readAsBytes()), before);
    book = await Notebook.open(home);
    expect((await book.get(record.id))?.body, record.body);
  }, skip: !(Platform.isMacOS || Platform.isLinux));

  test('启动回收租约遇到实际页数上限后自动保留重试时间', () async {
    final path = '${home.path}/jobs.sqlite';
    const kinds = {JobKind.embedding};
    final fixture = sqlite3.open(path);
    fixture.execute('PRAGMA page_size=512');
    fixture.execute('PRAGMA application_id=${0x4e584a42}');
    fixture.execute('PRAGMA user_version=1');
    final original = await book.saveText('写满仍保留原文');
    final lease = (await book.claimLocalJob(kinds: kinds))!;
    await book.close();
    try {
      fixture.execute('CREATE TABLE fill(payload BLOB)');
      fixture.execute('''CREATE TRIGGER full_open BEFORE UPDATE ON jobs
        WHEN OLD.state='running' AND NEW.state='pending' BEGIN
          INSERT INTO fill VALUES (zeroblob(9437184)); END''');
      book = await Notebook.open(home);
      expect(await book.claimLocalJob(kinds: kinds), isNull);
      final retry = await book.repository.nextLocalJobAttempt(kinds);
      expect(retry, isNotNull);
      final row = fixture.select('SELECT state,lease_token FROM jobs').single;
      expect(row['state'], 'running');
      expect(row['lease_token'], lease.leaseToken);
      fixture.execute('DROP TRIGGER full_open');
      await Future<void>.delayed(
        retry!.difference(DateTime.now().toUtc()) + const Duration(milliseconds: 30),
      );
      final resumed = (await book.claimLocalJob(kinds: kinds))!;
      expect(resumed.attempt, 2);
      expect(resumed.leaseToken, isNot(lease.leaseToken));
      expect((await book.get(original.id))?.body, original.body);
    } finally {
      fixture.close();
    }
  });
}
