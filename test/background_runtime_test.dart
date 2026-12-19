import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:sqlite3/sqlite3.dart';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nianxia/app/background_tasks.dart';
import 'package:nianxia/app/diagnostics.dart';
import 'package:nianxia/app/inference_runtime.dart';
import 'package:nianxia/app/notebook.dart';
import 'package:nianxia/domain/local_job.dart';

import 'recording_search_test.dart' show writeWave;
import 'support/storage_probe.dart';

// A second adapter at the runtime seam, independent of native engine classes.
class _Runtime extends ChangeNotifier implements InferenceRuntime {
  final priorities = <bool>[];
  VoidCallback? onSpeechVersion;
  int embeddings = 0;
  @override
  String get speechModelVersion {
    onSpeechVersion?.call();
    return 'test-speech-v1';
  }

  @override
  void setCaptureActive(bool active) {}
  @override
  Future<void> close() async => dispose();
  @override
  String get searchModelVersion => 'replacement-model-v1';
  @override
  Future<bool> ready(InferenceCapability capability) async => true;
  @override
  Future<String> transcribe(String path, {bool foreground = true}) async {
    priorities.add(foreground);
    return '替换实现的转写';
  }

  @override
  Future<List<double>> embed(String text, {required bool query}) async {
    embeddings++;
    return [1, 0];
  }
}

class _SwitchingRuntime extends _Runtime {
  final oldStarted = Completer<void>();
  final releaseOld = Completer<void>();
  String version = 'old-model';
  VoidCallback? onSearchVersion;
  @override
  String get searchModelVersion {
    final snapshot = version;
    onSearchVersion?.call();
    return snapshot;
  }

  void switchModel() {
    version = 'new-model';
    notifyListeners();
  }

  @override
  Future<List<double>> embed(String text, {required bool query}) async {
    if (version == 'new-model') return [0, 1];
    oldStarted.complete();
    await releaseOld.future;
    return [1, 0];
  }
}

class _SwitchingSpeech extends _Runtime {
  final oldStarted = Completer<void>();
  final releaseOld = Completer<void>();
  String version = 'old-speech';
  @override
  String get speechModelVersion => version;
  @override
  Future<bool> ready(InferenceCapability capability) async =>
      capability == InferenceCapability.speech;

  void switchModel() {
    version = 'new-speech';
    notifyListeners();
  }

  @override
  Future<String> transcribe(String path, {bool foreground = true}) async {
    if (version == 'new-speech') return '新代际合成转写';
    oldStarted.complete();
    await releaseOld.future;
    return '旧代际合成转写';
  }
}

class _FlakyReadiness extends _Runtime {
  _FlakyReadiness(this.failing, this.failuresRemaining);

  final InferenceCapability failing;
  int failuresRemaining;
  int failures = 0;

  @override
  Future<bool> ready(InferenceCapability capability) async {
    if (capability == failing && failuresRemaining > 0) {
      failuresRemaining--;
      failures++;
      throw const FileSystemException('synthetic model check failure');
    }
    return capability == InferenceCapability.semantic;
  }
}

class _WaitingReadiness extends _Runtime {
  _WaitingReadiness(this.waiting);

  final InferenceCapability waiting;
  final entered = Completer<void>();
  final release = Completer<bool>();
  final refreshed = Completer<void>();
  int waitingChecks = 0;
  bool? replacementReady;

  void reportReadiness(bool ready) {
    replacementReady = ready;
    notifyListeners();
  }

  @override
  Future<bool> ready(InferenceCapability capability) async {
    if (capability != waiting) return true;
    waitingChecks++;
    final replacement = replacementReady;
    if (replacement != null) {
      if (!refreshed.isCompleted) refreshed.complete();
      return replacement;
    }
    if (!entered.isCompleted) entered.complete();
    return release.future;
  }
}

class _ChangingReadiness extends _Runtime {
  bool semanticReady = true;
  int blockedAttempts = 0;

  void setSemanticReady(bool ready) {
    semanticReady = ready;
    notifyListeners();
  }

  @override
  Future<bool> ready(InferenceCapability capability) async =>
      capability == InferenceCapability.semantic && semanticReady;

  @override
  Future<List<double>> embed(String text, {required bool query}) async {
    if (!semanticReady) {
      blockedAttempts++;
      throw const NotebookException('合成语义模型暂不可用');
    }
    return super.embed(text, query: query);
  }
}

class _RetryThenWaitingReadiness extends _FlakyReadiness {
  _RetryThenWaitingReadiness(this.onRetry)
    : super(InferenceCapability.speech, 1);

  final VoidCallback onRetry;
  final waiting = Completer<bool>();

  @override
  Future<bool> ready(InferenceCapability capability) async {
    if (capability != failing || failures == 0) return super.ready(capability);
    onRetry();
    return waiting.future;
  }
}

void main() {
  test('所有者退出后，等待的调度器自行接管并清除提示', () async {
    final home = await Directory.systemTemp.createTemp('nx-job-handoff-');
    final owner = await Notebook.open(home);
    final runtime = _Runtime();
    await owner.setSearchModelVersion(runtime.searchModelVersion);
    final record = await owner.saveText('同库接管恢复');
    final held = await owner.claimLocalJob(kinds: {JobKind.embedding});
    expect(held?.sourceId, record.id);
    final standby = await Notebook.open(home);
    final tasks = BackgroundTasks(standby, runtime);
    try {
      final deadline = DateTime.now().add(const Duration(seconds: 5));
      while (standby.backgroundNotice == null &&
          DateTime.now().isBefore(deadline)) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      expect(standby.backgroundNotice, contains('另一实例占用'));
      expect(runtime.embeddings, 0);
      await owner.close();
      while (DateTime.now().isBefore(deadline) &&
          (standby.backgroundNotice != null ||
              (await standby.get(record.id))?.vectorRevision == null)) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      expect((await standby.get(record.id))?.vectorRevision, 1);
      expect(standby.backgroundNotice, isNull);
      expect(runtime.embeddings, 1);
    } finally {
      tasks.dispose();
      runtime.dispose();
      await standby.close();
      await owner.close();
      await home.delete(recursive: true);
    }
  });

  test('连续资料通知不会推迟已安排的任务', () async {
    final home = await Directory.systemTemp.createTemp('nx-job-burst-');
    final book = await Notebook.open(home);
    final runtime = _Runtime();
    await book.setSearchModelVersion(runtime.searchModelVersion);
    final record = await book.saveText('连续通知期间等待索引');
    final tasks = BackgroundTasks(book, runtime);
    var notifications = 0;
    final busy = Timer.periodic(const Duration(milliseconds: 25), (_) {
      notifications++;
      book.changed(content: false);
    });
    try {
      final deadline = DateTime.now().add(const Duration(seconds: 3));
      while ((await book.get(record.id))?.vectorRevision == null &&
          DateTime.now().isBefore(deadline)) {
        await Future<void>.delayed(const Duration(milliseconds: 15));
      }
      expect(notifications, greaterThan(3));
      expect((await book.get(record.id))?.vectorRevision, 1);
      expect(runtime.embeddings, 1);
    } finally {
      busy.cancel();
      tasks.dispose();
      runtime.dispose();
      await book.close();
      await home.delete(recursive: true);
    }
  });

  test('任务库没有待处理行时，释放空间仍自动醒来', () async {
    final home = await Directory.systemTemp.createTemp('nx-job-space-');
    final book = await Notebook.open(home);
    final runtime = _Runtime();
    final cache = sqlite3.open('${home.path}/jobs.sqlite');
    await book.setSearchModelVersion(runtime.searchModelVersion);
    final record = await book.saveText('等待缓存空间恢复');
    BackgroundTasks? tasks;
    try {
      cache.execute('PRAGMA page_size=512');
      cache.execute('PRAGMA application_id=${0x4e584a42}');
      cache.execute('PRAGMA user_version=1');
      cache.execute('PRAGMA busy_timeout=1000');
      expect(await book.repository.localJobsAvailable, isTrue);
      cache.execute('CREATE TABLE fill(payload BLOB)');
      cache.execute('''CREATE TRIGGER full_budget BEFORE INSERT ON jobs BEGIN
        INSERT INTO fill VALUES (zeroblob(9437184)); END''');
      tasks = BackgroundTasks(book, runtime);
      final deadline = DateTime.now().add(const Duration(seconds: 4));
      while (book.backgroundNotice == null &&
          DateTime.now().isBefore(deadline)) {
        await Future<void>.delayed(const Duration(milliseconds: 15));
      }
      expect(book.backgroundNotice, contains('存储空间不足'));
      // Let the wake from publishing the notice pass while still out of space.
      await Future<void>.delayed(const Duration(milliseconds: 650));
      expect(cache.select('SELECT key FROM jobs'), isEmpty);
      expect(runtime.embeddings, 0);
      cache.execute('DROP TRIGGER full_budget');
      while (DateTime.now().isBefore(deadline) &&
          (book.backgroundNotice != null ||
              (await book.get(record.id))?.vectorRevision == null)) {
        await Future<void>.delayed(const Duration(milliseconds: 15));
      }
      expect((await book.get(record.id))?.vectorRevision, 1);
      expect(runtime.embeddings, 1);
      expect(book.backgroundNotice, isNull);
    } finally {
      tasks?.dispose();
      cache.close();
      runtime.dispose();
      await book.close();
      await home.delete(recursive: true);
    }
  });

  for (final failing in InferenceCapability.values) {
    test('模型就绪异常后无通知也能处理正文任务（${failing.name}）', () async {
      final home = await Directory.systemTemp.createTemp('nx-job-ready-');
      final book = await Notebook.open(home);
      final diagnostics = LocalDiagnostics(
        Directory('${home.path}/diagnostics'),
      );
      final runtime = _FlakyReadiness(
        failing,
        failing == InferenceCapability.speech ? 100 : 1,
      );
      await book.setSearchModelVersion(runtime.searchModelVersion);
      final record = await book.saveText('合成模型就绪恢复');
      final tasks = BackgroundTasks(book, runtime, diagnostics: diagnostics);
      try {
        final deadline = DateTime.now().add(const Duration(seconds: 4));
        while ((await book.get(record.id))?.vectorRevision == null &&
            DateTime.now().isBefore(deadline)) {
          await Future<void>.delayed(const Duration(milliseconds: 20));
        }
        expect((await book.get(record.id))?.vectorRevision, 1);
        expect(runtime.failures, 1);
        expect(runtime.embeddings, 1);
        final report = await diagnostics.export();
        final rows = (await report.readAsLines())
            .skip(1)
            .map((line) => jsonDecode(line) as Map<String, dynamic>);
        expect(
          rows.where(
            (row) =>
                row['phase'] == 'prepare' &&
                row['result'] == 'deferred' &&
                row['errorCode'] == 'ioFailure' &&
                row['kind'] ==
                    (failing == InferenceCapability.semantic
                        ? 'embedding'
                        : 'transcription'),
          ),
          hasLength(1),
        );
        expect(
          await report.readAsString(),
          isNot(contains('synthetic model check failure')),
        );
      } finally {
        tasks.dispose();
        runtime.dispose();
        await book.close();
        await diagnostics.close();
        await home.delete(recursive: true);
      }
    });
  }

  for (final waiting in InferenceCapability.values) {
    test('模型检查挂起时另一类任务仍提交，检查返回后接续（${waiting.name}）', () async {
      final home = await Directory.systemTemp.createTemp('nx-job-ready-wait-');
      final book = await Notebook.open(home);
      final runtime = _WaitingReadiness(waiting);
      await book.setSearchModelVersion(runtime.searchModelVersion);
      final note = await book.saveText('模型检查等待期间仍可处理');
      final draft = await book.beginCapture();
      await writeWave(draft.path);
      final audio = await book.finishCapture(draft);
      final tasks = BackgroundTasks(book, runtime);
      Future<bool> indexed() async =>
          (await book.get(note.id))?.vectorRevision == 1;
      Future<bool> transcribed() async =>
          (await book.get(audio.id))?.transcript == '替换实现的转写';
      Future<void> waitForCommit(Future<bool> Function() predicate) async {
        final deadline = Stopwatch()..start();
        while (!await predicate() &&
            deadline.elapsed < const Duration(seconds: 3)) {
          await Future<void>.delayed(const Duration(milliseconds: 20));
        }
        expect(
          await predicate(),
          isTrue,
          reason: 'SQLite result has not committed',
        );
      }

      try {
        await runtime.entered.future.timeout(const Duration(seconds: 3));
        if (waiting == InferenceCapability.speech) {
          await waitForCommit(indexed);
          expect(await transcribed(), isFalse);
        } else {
          await waitForCommit(transcribed);
          expect(await indexed(), isFalse);
        }
        expect(runtime.waitingChecks, 1);
        runtime.release.complete(true);
        await waitForCommit(
          waiting == InferenceCapability.speech ? transcribed : indexed,
        );
      } finally {
        tasks.dispose();
        if (!runtime.release.isCompleted) runtime.release.complete(false);
        runtime.dispose();
        await book.close();
        await home.delete(recursive: true);
      }
    });
  }

  test('旧一轮模型就绪返回成功时不能解锁已变为不可用的转写', () async {
    final home = await Directory.systemTemp.createTemp('nx-job-old-ready-');
    final book = await Notebook.open(home);
    final runtime = _WaitingReadiness(InferenceCapability.speech);
    final draft = await book.beginCapture();
    await writeWave(draft.path);
    final audio = await book.finishCapture(draft);
    final tasks = BackgroundTasks(book, runtime);
    try {
      await runtime.entered.future.timeout(const Duration(seconds: 3));
      runtime.reportReadiness(false);
      runtime.release.complete(true);
      await runtime.refreshed.future.timeout(const Duration(seconds: 3));
      await Future<void>.delayed(const Duration(milliseconds: 350));
      expect(runtime.priorities, isEmpty);
      expect((await book.get(audio.id))?.transcript, isNull);

      runtime.reportReadiness(true);
      final deadline = Stopwatch()..start();
      while ((await book.get(audio.id))?.transcript == null &&
          deadline.elapsed < const Duration(seconds: 3)) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      expect((await book.get(audio.id))?.transcript, '替换实现的转写');
    } finally {
      tasks.dispose();
      if (!runtime.release.isCompleted) runtime.release.complete(false);
      runtime.dispose();
      await book.close();
      await home.delete(recursive: true);
    }
  });

  test('领取期间同版本模型变为不可用，归还租约后可以继续', () async {
    final home = await Directory.systemTemp.createTemp('nx-claim-readiness-');
    final book = await Notebook.open(home);
    final runtime = _ChangingReadiness();
    await book.setSearchModelVersion(runtime.searchModelVersion);
    final source = await book.saveText('等待模型恢复后建立索引');
    expect(await book.repository.localJobsAvailable, isTrue);
    final unavailable = Completer<void>();
    runtime.onSpeechVersion = () {
      runtime.onSpeechVersion = null;
      scheduleMicrotask(() {
        runtime.setSemanticReady(false);
        unavailable.complete();
      });
    };
    final db = sqlite3.open('${home.path}/jobs.sqlite');
    db.execute('PRAGMA busy_timeout=1000');
    db.execute('CREATE TABLE lease_outcomes (state TEXT, attempt INTEGER)');
    db.execute('''
      CREATE TRIGGER observe_lease_outcome AFTER UPDATE ON jobs
      WHEN OLD.state='running' AND NEW.state!='running'
      BEGIN
        INSERT INTO lease_outcomes VALUES (NEW.state, NEW.attempt);
      END
    ''');
    final tasks = BackgroundTasks(book, runtime);
    try {
      await unavailable.future.timeout(const Duration(seconds: 3));
      final deadline = Stopwatch()..start();
      while (true) {
        final rows = db.select('SELECT state,attempt FROM lease_outcomes');
        if (rows.isNotEmpty) {
          expect(rows.single['state'], 'pending');
          expect(rows.single['attempt'], 0);
          break;
        }
        expect(deadline.elapsed, lessThan(const Duration(seconds: 3)));
        await Future<void>.delayed(const Duration(milliseconds: 15));
      }
      expect(runtime.blockedAttempts, 0);
      runtime.setSemanticReady(true);
      deadline.reset();
      while ((await book.get(source.id))?.vectorRevision == null &&
          deadline.elapsed < const Duration(seconds: 3)) {
        await Future<void>.delayed(const Duration(milliseconds: 15));
      }
      expect((await book.get(source.id))?.vectorRevision, source.revision);
      expect(runtime.embeddings, 1);
    } finally {
      tasks.dispose();
      db.close();
      runtime.dispose();
      await book.close();
      await home.delete(recursive: true);
    }
  });

  test('语音就绪退避不会重复发现已查空的语义任务', () async {
    final home = await Directory.systemTemp.createTemp('nx-idle-readiness-');
    final book = await Notebook.open(home);
    final source = await book.saveText('语音重试期间保持语义队列空闲');
    final retried = Completer<void>();
    final runtime = _RetryThenWaitingReadiness(() {
      if (retried.isCompleted) return;
      // Create a discoverable revision without the normal Notebook event.
      StorageProbe(book).execute(
        'UPDATE records SET revision=revision+1 WHERE id=?',
        [source.id],
      );
      retried.complete();
    });
    await book.setSearchModelVersion(runtime.searchModelVersion);
    expect(
      await book.repository.embedding(source.id, source.revision, [1, 0]),
      isTrue,
    );
    final tasks = BackgroundTasks(book, runtime);
    try {
      await retried.future.timeout(const Duration(seconds: 4));
      await Future<void>.delayed(const Duration(milliseconds: 350));
      expect(runtime.embeddings, 0);
      runtime.waiting.complete(false);
      await Future<void>.delayed(const Duration(milliseconds: 350));
      expect(runtime.embeddings, 0);

      book.changed(content: false);
      final deadline = Stopwatch()..start();
      while ((await book.get(source.id))?.vectorRevision !=
              source.revision + 1 &&
          deadline.elapsed < const Duration(seconds: 3)) {
        await Future<void>.delayed(const Duration(milliseconds: 15));
      }
      expect((await book.get(source.id))?.vectorRevision, source.revision + 1);
      expect(runtime.embeddings, 1);
    } finally {
      tasks.dispose();
      if (!runtime.waiting.isCompleted) runtime.waiting.complete(false);
      runtime.dispose();
      await book.close();
      await home.delete(recursive: true);
    }
  });

  test('领取期间开始采集不消耗失败重试额度，停止后继续', () async {
    final home = await Directory.systemTemp.createTemp('nx-claim-capture-');
    final book = await Notebook.open(home);
    final runtime = _Runtime();
    final paused = Completer<void>();
    runtime.onSpeechVersion = () {
      if (paused.isCompleted) return;
      book.captureActive = true;
      paused.complete();
    };
    final source = await book.saveText('合成待建索引正文');
    expect(await book.repository.localJobsAvailable, isTrue);
    final tasks = BackgroundTasks(book, runtime);
    try {
      await paused.future.timeout(const Duration(seconds: 3));
      final db = sqlite3.open('${home.path}/jobs.sqlite');
      try {
        db.execute('PRAGMA busy_timeout=1000');
        final deadline = DateTime.now().add(const Duration(seconds: 3));
        while (true) {
          final rows = db.select(
            "SELECT attempt,next_attempt_at FROM jobs WHERE source_id=? AND state='pending'",
            [source.id],
          );
          if (rows.isNotEmpty) {
            expect(rows.single['attempt'], 0);
            break;
          }
          expect(DateTime.now().isBefore(deadline), isTrue);
          await Future<void>.delayed(const Duration(milliseconds: 15));
        }
      } finally {
        db.close();
      }
      expect(runtime.embeddings, 0);
      book.captureActive = false;
      final deadline = DateTime.now().add(const Duration(seconds: 3));
      while ((await book.get(source.id))?.vectorRevision == null) {
        expect(DateTime.now().isBefore(deadline), isTrue);
        await Future<void>.delayed(const Duration(milliseconds: 15));
      }
      expect(runtime.embeddings, 1);
    } finally {
      tasks.dispose();
      runtime.dispose();
      await book.close();
      await home.delete(recursive: true);
    }
  });

  test('索引推理期间更换Adapter代际，旧结果从未进入资料库', () async {
    final home = await Directory.systemTemp.createTemp('nx-switching-job-');
    final book = await Notebook.open(home);
    final diagnostics = LocalDiagnostics(Directory('${home.path}/diagnostics'));
    final runtime = _SwitchingRuntime();
    final source = await book.saveText('合成可检索记录');
    final probe = StorageProbe(book);
    var sawOldCommit = false;
    final completed = Completer<void>();
    book.addListener(() {
      if (runtime.version != 'new-model') return;
      final rows = probe.select(
        'SELECT model_version FROM record_embeddings WHERE record_id=?',
        [source.id],
      );
      if (rows.isEmpty) return;
      if (rows.single['model_version'] == 'old-model') sawOldCommit = true;
      if (rows.single['model_version'] == 'new-model' &&
          !completed.isCompleted) {
        completed.complete();
      }
    });
    final tasks = BackgroundTasks(book, runtime, diagnostics: diagnostics);
    try {
      await runtime.oldStarted.future.timeout(const Duration(seconds: 3));
      runtime.switchModel();
      runtime.releaseOld.complete();
      await completed.future.timeout(const Duration(seconds: 4));
      expect(sawOldCommit, isFalse);
      expect((await book.get(source.id))?.vectorRevision, source.revision);
      final report = await diagnostics.export();
      final events = (await report.readAsLines())
          .skip(1)
          .map((line) => jsonDecode(line) as Map<String, dynamic>);
      final stale = events.singleWhere(
        (e) => e['kind'] == 'embedding' && e['result'] == 'stale',
      );
      expect(
        events
            .where(
              (e) =>
                  e['kind'] == 'embedding' &&
                  e['modelGeneration'] == stale['modelGeneration'],
            )
            .map((e) => e['result']),
        ['stale'],
      );
      expect(await report.readAsString(), isNot(contains(source.id)));
    } finally {
      tasks.dispose();
      runtime.dispose();
      await book.close();
      await diagnostics.close();
      await home.delete(recursive: true);
    }
  });

  test('后台转写期间切换语音模型，只提交新代际正文', () async {
    final home = await Directory.systemTemp.createTemp('nx-switch-speech-');
    final book = await Notebook.open(home);
    final runtime = _SwitchingSpeech();
    final draft = await book.beginCapture();
    await writeWave(draft.path);
    final source = await book.finishCapture(draft);
    final probe = StorageProbe(book);
    var sawOldCommit = false;
    final completed = Completer<void>();
    book.addListener(() {
      if (runtime.version != 'new-speech') return;
      final body = probe.select('SELECT body FROM records WHERE id=?', [
        source.id,
      ]).single['body'];
      if (body == '旧代际合成转写') sawOldCommit = true;
      if (body is String && body.isNotEmpty && !completed.isCompleted) {
        completed.complete();
      }
    });
    final tasks = BackgroundTasks(book, runtime);
    try {
      await runtime.oldStarted.future.timeout(const Duration(seconds: 3));
      runtime.switchModel();
      runtime.releaseOld.complete();
      await completed.future.timeout(const Duration(seconds: 4));
      expect(sawOldCommit, isFalse);
      final actual = (await book.get(source.id))!;
      expect(actual.body, '新代际合成转写');
      expect(actual.transcript, actual.body);
      expect(actual.revision, source.revision + 1);
    } finally {
      tasks.dispose();
      runtime.dispose();
      await book.close();
      await home.delete(recursive: true);
    }
  });

  test('推理期间释放调度器，同代际的替换调度器仍可接手', () async {
    final home = await Directory.systemTemp.createTemp('nx-replace-jobs-');
    final book = await Notebook.open(home);
    final old = _SwitchingRuntime();
    final replacement = _SwitchingRuntime()..releaseOld.complete();
    final note = await book.saveText('应由替换调度器继续处理');
    final first = BackgroundTasks(book, old);
    BackgroundTasks? second;
    try {
      await old.oldStarted.future.timeout(const Duration(seconds: 3));
      first.dispose();
      old.releaseOld.complete();
      final db = sqlite3.open('${home.path}/jobs.sqlite');
      try {
        db.execute('PRAGMA busy_timeout=1000');
        final deadline = DateTime.now().add(const Duration(seconds: 3));
        while (true) {
          final row = db.select(
            'SELECT state,attempt FROM jobs WHERE source_id=?',
            [note.id],
          ).single;
          if (row['state'] != 'running') {
            expect(row['state'], 'pending');
            expect(row['attempt'], 0);
            break;
          }
          expect(DateTime.now().isBefore(deadline), isTrue);
          await Future<void>.delayed(const Duration(milliseconds: 15));
        }
      } finally {
        db.close();
      }
      second = BackgroundTasks(book, replacement);
      await replacement.oldStarted.future.timeout(const Duration(seconds: 3));
      final deadline = DateTime.now().add(const Duration(seconds: 3));
      while ((await book.get(note.id))?.vectorRevision == null) {
        expect(DateTime.now().isBefore(deadline), isTrue);
        await Future<void>.delayed(const Duration(milliseconds: 15));
      }
    } finally {
      second?.dispose();
      first.dispose();
      replacement.dispose();
      old.dispose();
      await book.close();
      await home.delete(recursive: true);
    }
  });

  test('等待存储代际期间切换Adapter时保留已有的当前索引', () async {
    final home = await Directory.systemTemp.createTemp(
      'nx-keep-current-index-',
    );
    final book = await Notebook.open(home);
    final runtime = _SwitchingRuntime();
    final seed = _Runtime();
    final source = await book.saveText('已经按当前代际索引');
    await book.setSearchModelVersion('new-model');
    expect(await book.index(source.id, seed), isTrue);
    final probe = StorageProbe(book);
    var sawIndexDropped = false;
    book.addListener(() {
      if (probe.select(
        'SELECT 1 FROM record_embeddings WHERE record_id=? AND model_version=?',
        [source.id, 'new-model'],
      ).isEmpty) {
        sawIndexDropped = true;
      }
    });
    var reads = 0;
    final rechecked = Completer<void>();
    runtime.onSearchVersion = () {
      if (++reads == 1) {
        scheduleMicrotask(runtime.switchModel);
      } else if (!rechecked.isCompleted) {
        rechecked.complete();
      }
    };
    final tasks = BackgroundTasks(book, runtime);
    try {
      await rechecked.future.timeout(const Duration(seconds: 3));
      expect(sawIndexDropped, isFalse);
      expect(await book.repository.indexModelVersion, 'new-model');
      expect((await book.get(source.id))?.vectorRevision, source.revision);
    } finally {
      tasks.dispose();
      runtime.dispose();
      seed.dispose();
      await book.close();
      await home.delete(recursive: true);
    }
  });

  test('采集中暂停后台任务，停止采集后无需修改记录即可继续', () async {
    final home = await Directory.systemTemp.createTemp('nx-paused-jobs-');
    final book = await Notebook.open(home);
    final runtime = _Runtime();
    BackgroundTasks? tasks;
    try {
      final saved = await book.saveText('synthetic paused indexing');
      book.captureActive = true;
      tasks = BackgroundTasks(book, runtime);
      await Future<void>.delayed(const Duration(milliseconds: 400));
      expect((await book.get(saved.id))!.vectorRevision, isNull);
      book.captureActive = false;
      final until = DateTime.now().add(const Duration(seconds: 1));
      while (DateTime.now().isBefore(until) &&
          (await book.get(saved.id))!.vectorRevision == null) {
        await Future<void>.delayed(const Duration(milliseconds: 25));
      }
      expect((await book.get(saved.id))!.vectorRevision, 1);
    } finally {
      tasks?.dispose();
      runtime.dispose();
      await book.close();
      await home.delete(recursive: true);
    }
  });

  test(
    'future job cache surfaces a recoverable notice without hiding source',
    () async {
      final home = await Directory.systemTemp.createTemp('nx-job-notice-');
      final book = await Notebook.open(home);
      final runtime = _Runtime();
      BackgroundTasks? tasks;
      try {
        final saved = await book.saveText('synthetic retained source');
        final db = sqlite3.open('${home.path}/jobs.sqlite');
        db.execute('PRAGMA application_id=${0x4e584a42}');
        db.execute('PRAGMA user_version=2');
        db.close();
        tasks = BackgroundTasks(book, runtime);
        final until = DateTime.now().add(const Duration(seconds: 2));
        while (book.backgroundNotice == null &&
            DateTime.now().isBefore(until)) {
          await Future<void>.delayed(const Duration(milliseconds: 20));
        }
        expect(book.backgroundNotice, isNotNull);
        expect((await book.get(saved.id))!.body, 'synthetic retained source');
      } finally {
        tasks?.dispose();
        runtime.dispose();
        await book.close();
        await home.delete(recursive: true);
      }
    },
  );
  test('调度器可替换推理Adapter，真实SQLite落地转写与索引', () async {
    final home = await Directory.systemTemp.createTemp('nianxia-runtime-');
    final book = await Notebook.open(home);
    final runtime = _Runtime();
    BackgroundTasks? tasks;
    try {
      final draft = await book.beginCapture();
      await writeWave(draft.path);
      final saved = await book.finishCapture(draft);
      final completed = Completer<void>();
      book.addListener(() async {
        final r = (await book.get(saved.id))!;
        if (!completed.isCompleted && r.vectorRevision == r.revision) {
          completed.complete();
        }
      });
      tasks = BackgroundTasks(book, runtime);
      await completed.future.timeout(const Duration(seconds: 3));
      final actual = (await book.get(saved.id))!;
      expect(actual.body, '替换实现的转写');
      expect(actual.transcript, '替换实现的转写');
      expect(actual.vectorRevision, actual.revision);
      expect(runtime.priorities, [false]);
    } finally {
      tasks?.dispose();
      runtime.dispose();
      await book.close();
      await home.delete(recursive: true);
    }
  });
}
