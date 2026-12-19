import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nianxia/app/notebook.dart';
import 'package:nianxia/app/background_tasks.dart';
import 'package:nianxia/app/inference_runtime.dart';
import 'package:nianxia/domain/local_job.dart';
import 'package:nianxia/domain/ports.dart';
import 'package:nianxia/platform/local_models.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:uuid/uuid.dart';

import '../test/recording_search_test.dart' show writeWave;
import '../test/support/local_job_crash_fixture.dart';
import 'support/isolated_validation.dart';

class _Speech implements Transcriber {
  @override
  Future<String> transcribe(String path) async =>
      'synthetic committed transcript';
}

class _Runtime extends ChangeNotifier implements InferenceRuntime {
  int readinessFailures = 0;
  int speechChecks = 0;
  final speechReady = Completer<bool>();

  @override
  String get searchModelVersion => 'synthetic-model-v1';
  @override
  String get speechModelVersion => 'synthetic-speech-v1';
  @override
  void setCaptureActive(bool active) {}
  @override
  Future<void> close() async => dispose();
  @override
  Future<bool> ready(InferenceCapability capability) async {
    if (capability == InferenceCapability.speech) {
      speechChecks++;
      return speechReady.future;
    }
    if (readinessFailures == 0) {
      readinessFailures++;
      throw const FileSystemException('fixture readiness failure');
    }
    return true;
  }

  @override
  Future<List<double>> embed(String text, {required bool query}) async => [
    1,
    0,
  ];
  @override
  Future<String> transcribe(String path, {bool foreground = true}) =>
      _Speech().transcribe(path);
}

Future<void> _recoverAndroidHotJournal() async {
  final home = await Directory.systemTemp.createTemp('nx-job-device-crash-');
  Notebook? book;
  Process? child;
  try {
    const kinds = {JobKind.embedding};
    book = await Notebook.open(home);
    final record = await book.saveText('synthetic native journal recovery');
    final held = (await book.claimLocalJob(kinds: kinds))!;
    await book.close();
    book = null;
    final raw = File('${home.path}/records.sqlite');
    final digest = sha256.convert(await raw.readAsBytes());
    final path = '${home.path}/jobs.sqlite';
    final seed = sqlite3.open(path);
    try {
      seedJobCrashPages(seed);
    } finally {
      seed.close();
    }

    final nonce = const Uuid().v4();
    final marker = File('${home.path}/crash-ready');
    child = await Process.start('/system/bin/sqlite3', [path]);
    final errors = child.stderr.transform(utf8.decoder).join();
    final output = child.stdout.drain<void>();
    // The shell remains blocked on its private stdin while the transaction is
    // open. A marker written by the shell acknowledges the last SQL statement.
    child.stdin.writeln('.bail on');
    for (final sql in jobCrashWrites()) {
      child.stdin.writeln('$sql;');
    }
    child.stdin.writeln('.once "${marker.path}"');
    child.stdin.writeln("SELECT '$nonce';");
    await child.stdin.flush();
    final deadline = DateTime.now().add(const Duration(seconds: 10));
    while (!marker.existsSync() && DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    expect(await marker.readAsString(), '$nonce\n');
    expect(child.kill(ProcessSignal.sigkill), isTrue);
    expect(await child.exitCode, -9);
    expect(await errors, isEmpty);
    await output;
    child = null;

    final journal = File('$path-journal');
    expect(await journal.length(), greaterThan(512));
    final readOnly = sqlite3.open(path, mode: OpenMode.readOnly);
    try {
      expect(
        () => readOnly.userVersion,
        throwsA(
          isA<SqliteException>().having(
            (error) => error.extendedResultCode,
            'extendedResultCode',
            SqlExtendedError.SQLITE_READONLY_ROLLBACK,
          ),
        ),
      );
    } finally {
      readOnly.close();
    }
    book = await Notebook.open(home);
    final resumed = (await book.claimLocalJob(kinds: kinds))!;
    expect(resumed.key, held.key);
    expect(resumed.attempt, held.attempt + 1);
    expect(resumed.leaseToken, isNot(held.leaseToken));
    expect(await journal.exists(), isFalse);
    expect((await book.get(record.id))?.body, record.body);
    await book.close();
    book = null;
    expect(sha256.convert(await raw.readAsBytes()), digest);
  } finally {
    if (child != null) {
      child.kill(ProcessSignal.sigkill);
      await child.exitCode;
    }
    await book?.close();
    await home.delete(recursive: true);
  }
}

void main() {
  final binding = initializeIsolatedValidation();
  testWidgets('隔离任务恢复、旧租约拒绝及在途队列资源关闭', (tester) async {
    await requireIsolatedValidation();
    await tester.pumpWidget(
      const Directionality(
        textDirection: TextDirection.ltr,
        child: Text('任务恢复隔离验证'),
      ),
    );
    final home = await Directory.systemTemp.createTemp('jobs-synthetic-');
    var book = await Notebook.open(home);
    try {
      final jobPath = '${home.path}/jobs.sqlite';
      final seed = sqlite3.open(jobPath);
      try {
        seed.execute('PRAGMA page_size=512');
        seed.execute('PRAGMA application_id=${0x4e584a42}');
        seed.execute('PRAGMA user_version=1');
      } finally {
        seed.close();
      }
      final draft = await book.beginCapture();
      await writeWave(draft.path);
      final saved = await book.finishCapture(draft);
      expect(
        await book.claimLocalJob(kinds: {JobKind.transcription}),
        isNotNull,
      );
      expect(await book.transcribe(saved.id, _Speech()), isTrue);
      await book.close();
      book = await Notebook.open(home);
      expect(await book.claimLocalJob(kinds: {JobKind.transcription}), isNull);
      final old = (await book.claimLocalJob(kinds: {JobKind.embedding}))!;
      final r = (await book.get(saved.id))!;
      await book.edit(
        saved.id,
        'synthetic edited body',
        expectedRevision: r.revision,
      );
      await book.finishLocalJob(old, outcome: JobOutcome.succeeded);
      final fresh = (await book.claimLocalJob(kinds: {JobKind.embedding}))!;
      expect(fresh.sourceRevision, r.revision + 1);
      expect(fresh.leaseToken, isNot(old.leaseToken));
      final competing = await Notebook.open(home);
      var handedOff = false;
      try {
        const kinds = {JobKind.embedding};
        expect(await competing.claimLocalJob(kinds: kinds), isNull);
        final schedule = await competing.repository.localJobSchedule(kinds);
        expect(schedule.availability, JobQueueAvailability.busy);
        await book.close();
        await Future<void>.delayed(
          schedule.nextAttempt!.difference(DateTime.now().toUtc()) +
              const Duration(milliseconds: 30),
        );
        final resumed = (await competing.claimLocalJob(kinds: kinds))!;
        expect(resumed.key, fresh.key);
        expect(resumed.attempt, fresh.attempt + 1);
        expect(resumed.leaseToken, isNot(fresh.leaseToken));
        await competing.finishLocalJob(resumed, outcome: JobOutcome.deferred);
        book = competing;
        handedOff = true;
      } finally {
        if (!handedOff) await competing.close();
      }
      final queue = InferenceQueue();
      final entered = Completer<void>();
      final release = Completer<void>();
      var freed = false;
      final rejected = expectLater(
        queue.run(() async {
          entered.complete();
          try {
            await release.future;
            return 1;
          } finally {
            freed = true;
          }
        }),
        throwsA(isA<NotebookException>()),
      );
      await entered.future;
      var closed = false;
      final closing = queue.close().then((_) => closed = true);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(closed, isFalse);
      release.complete();
      await closing;
      await rejected;
      expect(freed, isTrue);
      final text = await book.saveText('synthetic capture pause');
      book.captureActive = true;
      final runtime = _Runtime();
      await book.setSearchModelVersion(runtime.searchModelVersion);
      final tasks = BackgroundTasks(book, runtime);
      var notifications = 0;
      try {
        await Future<void>.delayed(const Duration(milliseconds: 400));
        expect((await book.get(text.id))!.vectorRevision, isNull);
        expect(runtime.readinessFailures, 0);
        final busy = Timer.periodic(const Duration(milliseconds: 25), (_) {
          notifications++;
          book.changed(content: false);
        });
        try {
          book.captureActive = false;
          final until = DateTime.now().add(const Duration(seconds: 5));
          while ((await book.get(text.id))!.vectorRevision == null &&
              DateTime.now().isBefore(until)) {
            await Future<void>.delayed(const Duration(milliseconds: 25));
          }
          expect((await book.get(text.id))!.vectorRevision, 1);
          expect(runtime.readinessFailures, 1);
          expect(runtime.speechChecks, 1);
          expect(runtime.speechReady.isCompleted, isFalse);
          expect(notifications, greaterThan(3));
        } finally {
          busy.cancel();
        }
        final cache = sqlite3.open(jobPath);
        try {
          cache.execute('PRAGMA busy_timeout=1000');
          cache.execute('CREATE TABLE fill(payload BLOB)');
          cache.execute(
            '''CREATE TRIGGER full_budget BEFORE INSERT ON jobs BEGIN
            INSERT INTO fill VALUES (zeroblob(9437184)); END''',
          );
          final blocked = await book.saveText('synthetic cache space recovery');
          final until = DateTime.now().add(const Duration(seconds: 5));
          while (!(book.backgroundNotice?.contains('存储空间不足') ?? false) &&
              DateTime.now().isBefore(until)) {
            await Future<void>.delayed(const Duration(milliseconds: 25));
          }
          expect(book.backgroundNotice, contains('存储空间不足'));
          await Future<void>.delayed(const Duration(milliseconds: 650));
          expect((await book.get(blocked.id))!.vectorRevision, isNull);
          cache.execute('DROP TRIGGER full_budget');
          final recoveryUntil = DateTime.now().add(const Duration(seconds: 5));
          while (DateTime.now().isBefore(recoveryUntil) &&
              (book.backgroundNotice != null ||
                  (await book.get(blocked.id))!.vectorRevision == null)) {
            await Future<void>.delayed(const Duration(milliseconds: 25));
          }
          expect((await book.get(blocked.id))!.vectorRevision, 1);
          expect(book.backgroundNotice, isNull);
          expect(runtime.speechChecks, 1);
        } finally {
          cache.close();
        }
      } finally {
        tasks.dispose();
        runtime.speechReady.complete(false);
        await runtime.close();
      }
      final db = sqlite3.open('${home.path}/records.sqlite');
      expect(db.userVersion, 2);
      db.close();
      if (Platform.isAndroid) await _recoverAndroidHotJournal();
      binding.reportData = validationResult(
        passed: true,
        metrics: {
          'sourceRows': (await book.records).length,
          'committedTranscriptReplayed': 0,
          'staleLeaseRejected': 1,
          'inFlightActionReleased': freed ? 1 : 0,
          'sourceSchema': 2,
          'captureStateWakeup': 1,
          'transientReadinessRecovered': runtime.readinessFailures,
          'indexedWhileSpeechReadinessPending': 1,
          'continuousNotificationWakeup': notifications > 3 ? 1 : 0,
          'queueSpaceRecovered': 1,
          'ownerLeaseProtected': 1,
          'ownerLeaseHandedOff': 1,
          if (Platform.isAndroid) 'nativeHotJournalRecovered': 1,
        },
      );
    } catch (_) {
      binding.reportData = validationResult(passed: false);
      rethrow;
    } finally {
      await book.close();
      await home.delete(recursive: true);
    }
  }, timeout: const Timeout(Duration(minutes: 3)));
}
