import 'dart:io';
import 'dart:convert';
import 'dart:async';

import 'package:crypto/crypto.dart';

import '../domain/capture_session.dart';
import '../domain/local_job.dart';
import '../domain/recovery_entry.dart';
import '../data/recovery_catalog.dart';
import '../domain/search_page.dart';
import '../domain/deletion_scope.dart';
export '../domain/deletion_scope.dart';

import '../domain/ports.dart';
import '../data/capture_store.dart';
export '../data/capture_store.dart' show CaptureDraft;

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:uuid/uuid.dart';

import '../data/storage.dart';
import '../domain/record_page.dart';
export '../domain/record_page.dart';
import '../domain/record.dart';
import '../domain/semantic_vector.dart';
import '../domain/organization.dart';
import 'record_search.dart';
import 'diagnostics.dart';
import '../domain/diagnostic_event.dart';
export '../domain/record.dart';

/// A single local text-save intention. Its immutable identity survives retries;
/// successful results remain settled even if the record is later deleted.
class TextSubmission {
  TextSubmission._(this._book, this._record);
  final Notebook _book;
  final Record _record;
  String get id => _record.id;
  String get text => _record.body;
  Future<Record>? _pending;
  Record? _saved;
}

class Notebook extends ChangeNotifier {
  Notebook._(this.home, this.repository, this.clock, this.diagnostics);
  static Future<Notebook> open(
    Directory home, {
    DateTime Function()? clock,
    bool deferMaintenance = false,
    LocalDiagnostics? diagnostics,
  }) async {
    await home.create(recursive: true);
    await Directory(p.join(home.path, 'audio')).create();
    await Directory(p.join(home.path, 'drafts')).create();
    final book = Notebook._(
      home,
      await Storage.open(home),
      clock ?? DateTime.now,
      diagnostics,
    );
    try {
      final appearance = await book.repository.appearance;
      book._themeMode = appearance.mode;
      book._themePalette = appearance.palette;
      await book._recover();
      if (!deferMaintenance) await book.runMaintenance();
      return book;
    } catch (_) {
      await book.close();
      rethrow;
    }
  }

  final Directory home;
  final Storage repository;
  final LocalDiagnostics? diagnostics;
  final DateTime Function() clock;
  String? _backgroundNotice;
  String? get backgroundNotice => _backgroundNotice;
  void setBackgroundNotice(String? value) {
    if (_closed || value == _backgroundNotice) return;
    _backgroundNotice = value;
    changed(content: false);
  }

  String? _themePalette;
  String? get themePalette => _themePalette;
  Future<void> saveThemePalette(String name) => _operation(() async {
    await repository.saveThemePalette(name);
    _themePalette = name;
  });

  String? _themeMode;
  String? get themeMode => _themeMode;
  Future<void> saveThemeMode(String mode) => _operation(() async {
    await repository.saveThemeMode(mode);
    _themeMode = mode;
  });
  Future<LocalJob?> claimLocalJob({
    Set<JobKind> kinds = const {JobKind.transcription, JobKind.embedding},
    String speechModelVersion = 'unversioned',
  }) => repository.claimLocalJob(
    kinds: kinds,
    speechModelVersion: speechModelVersion,
  );
  Future<void> finishLocalJob(LocalJob job, {required JobOutcome outcome}) =>
      repository.finishLocalJob(job, outcome: outcome);
  Future<List<Record>> get records => repository.all();
  Future<Record?> get(String id) => repository.get(id);
  Future<RecordPage> page({
    RecordCursor? after,
    int? generation,
    bool favorites = false,
  }) => repository.page(
    after: after,
    generation: generation,
    favorites: favorites,
  );
  Future<TimelineUpdate?> timelineUpdate(int since, {bool favorites = false}) =>
      repository.timelineUpdate(since, favorites: favorites);
  Future<RecordDetail?> detail(
    String id, {
    RecordCursor? after,
    RecordCursor? before,
    String? aroundId,
    int? generation,
  }) => repository.detail(
    id,
    after: after,
    before: before,
    aroundId: aroundId,
    generation: generation,
  );
  Future<int> childCount(String id) => repository.childCount(id);
  Future<List<Record>> children(String id) => repository.children(id);
  TextSubmission prepareText(String text, {String? parentId}) {
    if (text.trim().isEmpty || text.length > 100000) {
      throw const NotebookException('请输入 1–100,000 字的正文。');
    }
    final now = clock();
    return TextSubmission._(
      this,
      Record(
        id: const Uuid().v4(),
        body: text.trim(),
        parentId: parentId,
        createdAt: now.toUtc(),
        timezone: now.timeZoneName,
        offsetMinutes: now.timeZoneOffset.inMinutes,
      ),
    );
  }

  Future<Record> saveText(String text, {String? parentId}) async =>
      saveTextSubmission(prepareText(text, parentId: parentId));

  Future<Record> saveTextSubmission(
    TextSubmission submission, {
    bool standalone = false,
  }) {
    if (!identical(submission._book, this)) {
      return Future.error(const NotebookException('保存意图不属于当前资料库。'));
    }
    final saved = submission._saved;
    if (saved != null) return Future.value(saved);
    final pending = submission._pending;
    if (pending != null) return pending;
    final work = _write(() async {
      final record = await repository.insertText(
        submission._record,
        standalone: standalone,
      );
      submission._saved = record;
      changed();
      return record;
    }, sourceRevision: submission._record.revision);
    submission._pending = work;
    void settled() {
      if (identical(submission._pending, work)) submission._pending = null;
    }

    unawaited(
      work.then<void>(
        (_) => settled(),
        onError: (Object _, StackTrace _) => settled(),
      ),
    );
    return work;
  }

  Future<void> edit(String id, String text, {required int expectedRevision}) =>
      _write(() async {
        if (text.trim().isEmpty || text.length > 100000) {
          throw const NotebookException('请输入 1–100,000 字的正文。');
        }
        await repository.edit(id, text.trim(), expectedRevision);
        changed();
      }, sourceRevision: expectedRevision + 1);

  Future<void> favorite(String id, bool value) => _write(() async {
    await repository.favorite(id, value);
    changed();
  });

  Future<DeletionScope> deletionScope(String id) =>
      _operation(() => repository.deletionScope(id));

  Future<void> delete(String id, {DeletionScope? scope}) {
    final deletion = _write(() async {
      if (_mediaLeases > 0) {
        throw const NotebookException('正在备份或恢复，请完成后再删除记录。');
      }
      await repository.delete(id, scope: scope);
      changed();
      await _drainMediaDeletions();
    });
    // Register the whole operation before its first async reply. An archive
    // lease cannot start preparing media in the SQL-to-cleanup gap.
    final previous = _mediaMutation;
    final barrier = Future.wait<void>([
      ?previous,
      deletion.then<void>((_) {}, onError: (Object _, StackTrace _) {}),
    ]).then<void>((_) {});
    _mediaMutation = barrier;
    unawaited(
      barrier.then((_) {
        if (identical(_mediaMutation, barrier)) _mediaMutation = null;
      }),
    );
    return deletion;
  }

  final contentChanges = ValueNotifier<int>(0);
  void changed({bool content = true}) {
    if (!_closed) {
      if (content) contentChanges.value++;
      notifyListeners();
    }
  }

  Future<void> setSearchModelVersion(String version) => _operation(() async {
    await repository.ensureIndexVersion(version);
    changed(content: false);
  });

  final captureChanges = ValueNotifier<bool>(false);
  bool _captureActive = false;
  bool get captureActive => _captureActive;
  set captureActive(bool active) {
    if (_captureActive == active || _closed) return;
    _captureActive = active;
    captureChanges.value = active;
  }

  int recoveredCount = 0;
  final List<CaptureDraft> recoveryDrafts = [];
  final Set<String> _transcribing = {};
  bool _closed = false;
  bool get isClosed => _closed;
  int _mediaLeases = 0;
  Future<void>? _mediaMutation;
  final Map<String, Future<void>> _captureOperations = {};
  late final _search = RecordSearch(repository, isClosed: () => _closed);

  // Save and discard share a single seam. Checking SQLite before asynchronous
  // file I/O alone cannot protect a recording from a concurrent discard.
  Future<T> _withCapture<T>(String id, Future<T> Function() action) =>
      _operation(() async {
        final previous = _captureOperations[id];
        final released = Completer<void>();
        _captureOperations[id] = released.future;
        try {
          await previous;
          if (_closed) throw const NotebookException('本地资料库已关闭。');
          return await action();
        } finally {
          released.complete();
          if (identical(_captureOperations[id], released.future)) {
            _captureOperations.remove(id);
          }
        }
      });

  /// Keeps immutable media referenced by an archive snapshot alive. Edits and
  /// new captures remain available; each archive owns its snapshot of metadata.
  Future<T> withMediaLease<T>(Future<T> Function() action) async {
    if (_closed) {
      throw const NotebookException('本地资料库已关闭。');
    }
    _mediaLeases++;
    try {
      await _mediaMutation;
      await _mediaCleanup;
      return await action();
    } finally {
      _mediaLeases--;
      if (_mediaLeases == 0 && _mediaIdle != null && !_mediaIdle!.isCompleted) {
        _mediaIdle!.complete();
      }
    }
  }

  CaptureStore get captures => CaptureStore(home);
  String audioPath(Record r) => captures.audio(r.audio!);
  Future<CaptureDraft> beginCapture({String? parentId, bool query = false}) =>
      _operation(() async {
        if (parentId != null && await get(parentId) == null) {
          throw const NotebookException('原记录已删除。');
        }
        final now = clock();
        final id = const Uuid().v4();
        final draft = CaptureDraft(
          id: id,
          path: p.join(home.path, query ? 'queries' : 'drafts', '$id.wav'),
          createdAt: now.toUtc(),
          timezone: now.timeZoneName,
          offsetMinutes: now.timeZoneOffset.inMinutes,
          parentId: parentId,
          query: query,
        );
        await File(draft.path).parent.create(recursive: true);
        await captures.persist(draft);
        return draft;
      });

  Future<Record> finishCapture(
    CaptureDraft draft, {
    bool recovering = false,
    bool standalone = false,
  }) => _withCapture(
    draft.id,
    () => _finishCapture(draft, recovering: recovering, standalone: standalone),
  );

  late final _recoveryCatalog = RecoveryCatalog(home);
  Future<RecoveryPage> recoveryPage({String? after, int limit = 40}) =>
      _recoveryCatalog.page(after: after, limit: limit);
  Future<File> exportRecoveryEntry(String id) => _withCapture(
    id.substring(id.indexOf(':') + 1),
    () => withMediaLease(
      () async => _recoveryCatalog.export(await _recoveryCatalog.resolve(id)),
    ),
  );
  Future<File> previewRecoveryAudio(String id) => _withCapture(
    id.substring(id.indexOf(':') + 1),
    () => withMediaLease(
      () async => _recoveryCatalog.export(
        await _recoveryCatalog.resolve(id),
        audioOnly: true,
      ),
    ),
  );
  File _nativeDiscardFlag(String id) {
    validateCaptureId(id);
    return File(p.join(home.path, 'drafts', '$id.discard'));
  }

  /// Durable cancellation intent shared with recovery and native handoff.
  Future<void> requestNativeDiscard(String id) => _withCapture(id, () async {
    if (await get(id) != null) {
      throw const NotebookException('录音已经保存，请从记录详情删除。');
    }
    if (await nativeCaptureDiscarded(id)) return;
    final flag = _nativeDiscardFlag(id);
    if (!await captures.isManagedPath(
      flag.parent.path,
      FileSystemEntityType.directory,
    )) {
      throw const NotebookException('原生录音标记目录无法核验。');
    }
    final stage = File('${flag.path}.${const Uuid().v4()}.partial');
    try {
      await stage.writeAsString('v1', flush: true);
      await stage.rename(flag.path);
    } finally {
      if (await stage.exists()) await stage.delete();
    }
  });

  Future<bool> nativeCaptureDiscarded(String id) async {
    final file = _nativeDiscardFlag(id);
    final type = await FileSystemEntity.type(file.path, followLinks: false);
    if (type == FileSystemEntityType.notFound) return false;
    if (!await captures.isManagedPath(file.path, FileSystemEntityType.file) ||
        await file.length() > 16 ||
        await file.readAsString() != 'v1') {
      throw const NotebookException('丢弃标记无法识别，原始片段已保留。');
    }
    return true;
  }

  Future<void> discardRecoveryEntry(String id) =>
      _withCapture(id.substring(id.indexOf(':') + 1), () async {
        if (captureActive) throw const NotebookException('正在录音，请停止后再管理待恢复片段。');
        if (_mediaLeases > 0) throw const NotebookException('正在备份或导出，请完成后再丢弃。');
        final item = await _recoveryCatalog.resolve(id);
        if (!item.entry.canDiscard) {
          throw const NotebookException('未知格式只能保留或导出，不能在此丢弃。');
        }
        if (id.startsWith('d:') && await get(id.substring(2)) != null) {
          throw const NotebookException('此录音已经保存，请从记录详情操作。');
        }
        if (item.native) {
          final flag = _nativeDiscardFlag(id.substring(2));
          if (!await nativeCaptureDiscarded(id.substring(2))) {
            final stage = File('${flag.path}.${const Uuid().v4()}.partial');
            await stage.writeAsString('v1', flush: true);
            await stage.rename(flag.path);
          }
          await _deleteNativeRecoveryAudio(item, id.substring(2));
        } else if (item.draft != null) {
          await _discardLocalCapture(item.draft!.id);
        } else {
          for (final f in item.files) {
            await f.$1.delete();
          }
          if (id.startsWith('q:')) {
            await Directory(p.join(home.path, 'quarantine', id.substring(2)))
                .delete();
          }
        }
        recoveryDrafts.removeWhere((d) => d.id == id.substring(2));
        changed(content: false);
      });
  Future<List<String>> pendingNativeDiscards({String? after}) async {
    final ids = <String>[];
    await for (final f in Directory(
      p.join(home.path, 'drafts'),
    ).list(followLinks: false)) {
      if (f is! File || !f.path.endsWith('.discard')) continue;
      final id = p.basename(f.path).replaceFirst(RegExp(r'\.discard$'), '');
      try {
        if ((after == null || id.compareTo(after) > 0) &&
            await nativeCaptureDiscarded(id)) {
          ids.add(id);
          ids.sort();
          if (ids.length > 32) ids.removeLast();
        }
      } catch (_) {
        recoveryWarnings++;
      }
    }
    return ids;
  }

  Future<bool> nativeDiscardRequiresCancel(String id) async {
    if (!await captures.marker(id).exists()) return true;
    return (await _recoveryCatalog.resolve('d:$id')).nativeFailure;
  }

  Future<void> retainFailedNative(CaptureSnapshot value) =>
      _withCapture(value.sessionId, () async {
        if (value.request.mode != CaptureMode.record ||
            value.phase != NativeCapturePhase.failed) {
          throw const NotebookException('此片段不属于失败录音。');
        }
        if (await get(value.sessionId) != null ||
            await nativeCaptureDiscarded(value.sessionId)) {
          return;
        }
        final marker = captures.marker(value.sessionId);
        if (!await captures.isManagedPath(
          marker.parent.path,
          FileSystemEntityType.directory,
        )) {
          throw const NotebookException('原生录音标记目录无法核验。');
        }
        if (await marker.exists()) {
          return; // Unknown/newer recovery metadata is never overwritten.
        }
        final request = value.request;
        final data = {
          'id': request.sessionId,
          'createdAt': request.createdAtUtc.toIso8601String(),
          'timezone': request.timezone,
          'offsetMinutes': request.offsetMinutes,
          'parentId': request.parentId,
          'nativeCaptureVersion': 1,
          'pcmBytes': value.pcmBytes,
          'nativeRecoveryFailed': true,
        };
        final stage = File('${marker.path}.${const Uuid().v4()}.partial');
        try {
          await stage.writeAsString(jsonEncode(data), flush: true);
          await stage.rename(marker.path);
        } finally {
          if (await stage.exists()) await stage.delete();
        }
        recoveryWarnings++;
        changed(content: false);
      });

  Future<void> completeNativeDiscard(String id) => _withCapture(id, () async {
    if (!await nativeCaptureDiscarded(id)) return;
    if (await get(id) != null) throw const NotebookException('片段已成为记录，不能继续丢弃。');
    final marker = captures.marker(id);
    if (await marker.exists()) {
      final item = await _recoveryCatalog.resolve('d:$id');
      if (!item.native || !item.entry.canDiscard) {
        throw const NotebookException('恢复标记格式已变化，未清理原文件。');
      }
      await _deleteNativeRecoveryAudio(item, id);
      await marker.delete();
    } else {
      // Native acknowledgement already succeeded. Finish an interrupted Dart
      // cleanup without requiring the marker that was just removed.
      final keepVault = await repository.audioProtected('$id.wav');
      for (final root in ['native-captures', if (!keepVault) 'audio']) {
        final path = p.join(home.path, root, '$id.wav');
        final type = await FileSystemEntity.type(path, followLinks: false);
        if (type == FileSystemEntityType.notFound) continue;
        if (type != FileSystemEntityType.file ||
            await File(path).resolveSymbolicLinks() !=
                p.join(await home.resolveSymbolicLinks(), root, '$id.wav')) {
          throw const NotebookException('清理路径无法核验，原始文件保留。');
        }
        await File(path).delete();
      }
    }
    await _nativeDiscardFlag(id).delete();
  });

  Future<void> _deleteNativeRecoveryAudio(RecoveryItem item, String id) async {
    final name = '$id.wav';
    final vault = captures.audio(name);
    final keepVault = await repository.audioProtected(name);
    for (final (file, archiveName) in item.files) {
      if (archiveName == 'capture.json' || keepVault && file.path == vault) {
        continue;
      }
      await file.delete();
    }
  }

  Future<Record> acceptNativeCapture(
    FinalizedCapture clip, {
    bool standalone = false,
  }) {
    final draft = captures.nativeDraft(clip);
    return _withCapture(
      draft.id,
      () => withMediaLease(() async {
        if (await nativeCaptureDiscarded(draft.id)) {
          throw const NotebookException('此待恢复片段已被丢弃。');
        }
        if (await get(draft.id) == null) {
          await _prepareNativeJournal(draft);
        }
        return _finishCapture(draft, standalone: standalone);
      }),
    );
  }

  Future<void> _prepareNativeJournal(CaptureDraft draft) async {
    final path = captures.marker(draft.id).path;
    if (await FileSystemEntity.type(path, followLinks: false) ==
        FileSystemEntityType.notFound) {
      await captures.persist(draft);
      return;
    }
    try {
      final existing = await captures.readJournal(draft.id);
      final expected = draft.toJson();
      if (existing.length == expected.length &&
          expected.entries.every(
            (entry) => existing[entry.key] == entry.value,
          )) {
        return;
      }
    } on FormatException {
      // Leave unknown versions and linked paths intact.
    }
    throw const NotebookException('已有录音日志与原生回执不一致，原始资料保留。');
  }

  Future<Record> _finishCapture(
    CaptureDraft draft, {
    bool recovering = false,
    bool standalone = false,
  }) async {
    if (draft.query) {
      throw const NotebookException('查询不能保存为记录。');
    }
    final existing = await get(draft.id);
    if (existing != null) {
      if (existing.audio != '${draft.id}.wav' ||
          existing.createdAt != draft.createdAt ||
          existing.timezone != draft.timezone ||
          existing.offsetMinutes != draft.offsetMinutes ||
          existing.parentId != draft.parentId && existing.parentId != null) {
        throw const NotebookException('录音来源与已有记录不一致，原文件保留。');
      }
      if (draft.nativePcmBytes == null) {
        await _confirmExistingLocalCapture(draft, existing);
      } else {
        if (existing.durationMs != draft.nativePcmBytes! * 1000 ~/ 32000) {
          throw const NotebookException('录音来源与已有记录不一致，原文件保留。');
        }
        final destination = File(audioPath(existing));
        await _validateNativeWave(destination, draft.nativePcmBytes!);
        final source = File(draft.path);
        if (await source.exists()) {
          await _validateNativeWave(source, draft.nativePcmBytes!);
          if ((await sha256.bind(source.openRead()).first) !=
              (await sha256.bind(destination.openRead()).first)) {
            throw const NotebookException('录音与已有音频不一致，原文件保留。');
          }
        }
      }
      return existing;
    }
    final name = '${draft.id}.wav';
    final dest = File(captures.audio(name));
    final source = File(draft.path);
    final journal = draft.nativePcmBytes == null
        ? await _readLocalCaptureJournal(draft)
        : null;
    var move = journal == null ? null : LocalCaptureMove.fromJournal(journal);
    final hasSource =
        await FileSystemEntity.type(source.path, followLinks: false) !=
        FileSystemEntityType.notFound;
    final hasDestination =
        await FileSystemEntity.type(dest.path, followLinks: false) !=
        FileSystemEntityType.notFound;
    if (hasSource && hasDestination || await repository.audioProtected(name)) {
      throw const NotebookException('目标音频已存在，原文件保留，请核对恢复资料。');
    }
    if (!hasSource && journal?['localCaptureVersion'] == 1 && move == null) {
      throw const NotebookException('缺少音频移动凭据，同名文件已保留供核对。');
    }
    final src = hasSource ? source : dest;
    if (!await captures.isManagedPath(src.path, FileSystemEntityType.file) ||
        !await captures.isManagedPath(
          dest.parent.path,
          FileSystemEntityType.directory,
        )) {
      throw const NotebookException('录音路径无法核验，原始文件保留。');
    }
    final int duration;
    if (draft.nativePcmBytes != null) {
      if (!standalone &&
          draft.parentId != null &&
          await get(draft.parentId!) == null) {
        throw const NotebookException('原记录已删除，请确认是否保存为独立记录。');
      }
      duration = await _validateNativeWave(src, draft.nativePcmBytes!);
    } else {
      if (hasSource && move != null && !await move.matches(src)) {
        throw const NotebookException('音频与移动凭据不一致，原文件保留。');
      }
      duration = await validateWave(
        src,
        repair: recovering && move == null,
        allowIncompleteLocalSample:
            journal?['localCaptureVersion'] == 1 &&
            hasSource &&
            source.path == captures.draftAudio(draft.id),
      );
      if (hasSource && move == null || standalone && move?.standalone != true) {
        move = await captures.prepareLocalMove(
          draft,
          journal!,
          src,
          previous: move,
          standalone: standalone,
        );
      }
    }
    if (hasSource) {
      if (await FileSystemEntity.type(dest.path, followLinks: false) !=
          FileSystemEntityType.notFound) {
        throw const NotebookException('目标音频已出现，原文件保留，请核对恢复资料。');
      }
      await src.rename(dest.path);
    }
    final stamp = captures.vaultStamp(draft.id);
    if (stamp == null) throw CaptureStore.commitAudioChanged;
    final finalDuration = draft.nativePcmBytes == null
        ? await validateWave(dest)
        : await _validateNativeWave(dest, draft.nativePcmBytes!);
    if (finalDuration != duration ||
        (move != null && !await move.matches(dest)) ||
        captures.vaultStamp(draft.id) != stamp) {
      throw CaptureStore.commitAudioChanged;
    }
    final r = Record(
      id: draft.id,
      body: '',
      parentId: standalone || move?.standalone == true ? null : draft.parentId,
      createdAt: draft.createdAt,
      timezone: draft.timezone,
      offsetMinutes: draft.offsetMinutes,
      audio: name,
      durationMs: duration,
      transcription: 'pending',
    );
    await _traceWrite(
      () => repository.insertCapture(r, stamp),
      sourceRevision: r.revision,
    );
    await _clearCommittedCaptureJournal(draft.id);
    if (!_closed) {
      changed();
    }
    return r;
  }

  Future<Map<String, dynamic>> _readLocalCaptureJournal(
    CaptureDraft draft,
  ) async {
    final journal = await captures.readJournal(draft.id);
    if (journal['discarded'] == true) {
      throw const NotebookException('此待恢复片段已被丢弃。');
    }
    if (journal.containsKey('nativeCaptureVersion') ||
        journal['localCaptureVersion'] == 1 &&
            !draft.toJson().entries.every(
              (entry) => journal[entry.key] == entry.value,
            )) {
      throw const NotebookException('录音日志与当前采集不一致，原始资料保留。');
    }
    return journal;
  }

  Future<void> _confirmExistingLocalCapture(
    CaptureDraft draft,
    Record existing,
  ) async {
    final destination = File(audioPath(existing));
    if (!await captures.isManagedPath(
          destination.path,
          FileSystemEntityType.file,
        ) ||
        await FileSystemEntity.type(draft.path, followLinks: false) !=
            FileSystemEntityType.notFound) {
      throw const NotebookException('已有录音文件无法核验，原始资料保留。');
    }
    if (await validateWave(destination) != existing.durationMs) {
      throw const NotebookException('已有录音时长与记录不一致，原始资料保留。');
    }
    final marker = captures.marker(draft.id);
    if (await FileSystemEntity.type(marker.path, followLinks: false) ==
        FileSystemEntityType.notFound) {
      return;
    }
    final journal = await _readLocalCaptureJournal(draft);
    if (journal['localCaptureVersion'] == 1) {
      final move = LocalCaptureMove.fromJournal(journal);
      if (move == null ||
          existing.parentId != (move.standalone ? null : draft.parentId) ||
          !await move.matches(destination)) {
        throw const NotebookException('已有录音与移动凭据不一致，原始资料保留。');
      }
    }
    await _clearCommittedCaptureJournal(draft.id);
  }

  Future<void> _clearCommittedCaptureJournal(String id) async {
    final marker = captures.marker(id);
    // The SQLite commit is the save boundary. A cleanup failure must not turn
    // a committed recording into an apparent draft that can be discarded.
    try {
      if (await marker.exists()) {
        await marker.delete();
      }
    } catch (_) {
      recoveryWarnings++;
    }
    recoveryDrafts.removeWhere((d) => d.id == id);
  }

  Future<int> _validateNativeWave(File file, int bytes) async {
    if (bytes <= 0 ||
        bytes > 3840000 ||
        bytes.isOdd ||
        !await captures.isManagedPath(file.path, FileSystemEntityType.file) ||
        await file.length() != bytes + 44) {
      throw const NotebookException('原生录音文件不完整或路径无效，原文件保留。');
    }
    return validateWave(file);
  }

  /// Records a discard decision before the recorder closes its WAV writer.
  Future<void> requestLocalCaptureDiscard(CaptureDraft draft) =>
      _withCapture(draft.id, () async {
        await _markLocalCaptureDiscard(draft.id);
      });

  Future<bool> _keepLocalVaultAudio(
    String id,
    Map<String, dynamic> journal,
  ) async {
    final name = '$id.wav';
    final vault = captures.audio(name);
    if (await repository.audioProtected(name) ||
        (await FileSystemEntity.type(
                  captures.draftAudio(id),
                  followLinks: false,
                ) !=
                FileSystemEntityType.notFound &&
            await FileSystemEntity.type(vault, followLinks: false) !=
                FileSystemEntityType.notFound)) {
      return true;
    }
    if (journal['localCaptureVersion'] != 1) return false;
    final move = LocalCaptureMove.fromJournal(journal);
    return move == null ||
        !await captures.isManagedPath(vault, FileSystemEntityType.file) ||
        !await move.matches(File(vault));
  }

  Future<bool?> _markLocalCaptureDiscard(String id) async {
    if (await get(id) != null) {
      throw const NotebookException('录音已经保存。若要删除，请从记录详情操作。');
    }
    if (await FileSystemEntity.type(
              captures.marker(id).path,
              followLinks: false,
            ) ==
            FileSystemEntityType.notFound &&
        await FileSystemEntity.type(
              captures.draftAudio(id),
              followLinks: false,
            ) ==
            FileSystemEntityType.notFound) {
      return null; // Cleanup has already removed this draft.
    }
    final journal = await captures.readJournal(id);
    if (journal.containsKey('nativeCaptureVersion')) {
      throw const NotebookException('此片段需要通过原生录音恢复入口处理。');
    }
    final keep =
        journal['keepVaultAudio'] == true ||
        await _keepLocalVaultAudio(id, journal);
    if (journal['discarded'] != true ||
        keep && journal['keepVaultAudio'] != true) {
      await captures.markLocalDiscard(id, journal, keepVaultAudio: keep);
    }
    return keep;
  }

  Future<void> _discardLocalCapture(String id) async {
    final keep = await _markLocalCaptureDiscard(id);
    if (keep != null) {
      await captures.cleanupLocalDiscard(id, keepVaultAudio: keep);
    }
  }

  Future<void> cancelCapture(CaptureDraft draft) {
    if (draft.nativePcmBytes != null) {
      return discardRecoveryEntry('d:${draft.id}');
    }
    return _withCapture(draft.id, () async {
      if (draft.query) {
        await captures.discardQuery(draft);
      } else {
        await _discardLocalCapture(draft.id);
      }
      recoveryDrafts.removeWhere((d) => d.id == draft.id);
      if (!_closed) {
        changed(content: !draft.query);
      }
    });
  }

  Future<void> _recover() async {
    for (final name in ['imports', 'exports']) {
      final temporary = Directory(p.join(home.path, name));
      try {
        final type = await FileSystemEntity.type(
          temporary.path,
          followLinks: false,
        );
        if (type == FileSystemEntityType.directory) {
          await temporary.delete(recursive: true);
        } else if (type == FileSystemEntityType.link) {
          await Link(temporary.path).delete();
        }
      } on FileSystemException {
        recoveryWarnings++;
      }
    }
    final queries = Directory(p.join(home.path, 'queries'));
    if (await queries.exists()) {
      try {
        await queries.delete(recursive: true);
      } on FileSystemException {
        recoveryWarnings++;
      }
    }
    final drafts = Directory(p.join(home.path, 'drafts'));
    await for (final file in drafts.list(followLinks: false)) {
      if (file is! File || !file.path.endsWith('.json')) {
        continue;
      }
      try {
        final id = p.basenameWithoutExtension(file.path);
        final j = await captures.readJournal(id);
        if (j['discarded'] == true) {
          if (await get(id) != null) {
            await file.delete();
            continue;
          }
          await _discardLocalCapture(id);
          continue;
        }
        final native = j['nativeCaptureVersion'] == 1;
        if (native) {
          validateCaptureId(id);
          if (await nativeCaptureDiscarded(id)) continue;
        }
        final draft = CaptureDraft(
          id: id,
          path: p.join(
            home.path,
            native ? 'native-captures' : 'drafts',
            '$id.wav',
          ),
          createdAt: DateTime.parse(j['createdAt'] as String),
          timezone: j['timezone'] as String,
          offsetMinutes: j['offsetMinutes'] as int,
          parentId: j['parentId'] as String?,
          nativePcmBytes: native ? j['pcmBytes'] as int : null,
        );
        if (native && j['nativeRecoveryFailed'] == true) {
          recoveryDrafts.add(draft);
          continue;
        }
        final alreadyCommitted = !native && await get(id) != null;
        try {
          await finishCapture(draft, recovering: true);
          if (!alreadyCommitted) recoveredCount++;
        } catch (_) {
          recoveryDrafts.add(draft);
        }
      } catch (_) {
        // Keep an unreadable journal for explicit recovery, never log its data.
        recoveryWarnings++;
      }
    }
  }

  Future<void>? _maintenance;

  /// Optional full scan runs after startup. Every move shares capture's lock
  /// and a media barrier; reference checks are fresh, never an old snapshot.
  Future<void> runMaintenance() => _maintenance ??=
      _operation(() async {
        if (_mediaLeases > 0 || captureActive) return;
        final vault = Directory(p.join(home.path, 'audio'));
        if (!await captures.isManagedPath(
          vault.path,
          FileSystemEntityType.directory,
        )) {
          recoveryWarnings++;
          return;
        }
        if (_closed || _mediaLeases > 0 || captureActive) return;
        await _drainMediaDeletions();
        await for (final file in vault.list(followLinks: false)) {
          if (_closed) break;
          if (file is! File) continue;
          final id = p.basenameWithoutExtension(file.path);
          await _withCapture(id, () async {
            if (_closed || _mediaLeases > 0 || captureActive) return;
            final previous = _mediaMutation;
            final complete = Completer<void>();
            _mediaMutation = complete.future;
            try {
              await previous;
              if (_closed ||
                  _mediaLeases > 0 ||
                  captureActive ||
                  await repository.audioProtected(p.basename(file.path)) ||
                  await captures.marker(id).exists()) {
                return;
              }
              try {
                final quarantineRoot = await Directory(
                  p.join(home.path, 'quarantine'),
                ).create();
                if (!await captures.isManagedPath(
                  quarantineRoot.path,
                  FileSystemEntityType.directory,
                )) {
                  recoveryWarnings++;
                  return;
                }
                recoveryWarnings += await repository.quarantineUntrackedMedia(
                  p.basename(file.path),
                );
              } on FileSystemException {
                recoveryWarnings++;
              }
            } finally {
              complete.complete();
              if (identical(_mediaMutation, complete.future)) {
                _mediaMutation = null;
              }
            }
          });
          await Future<void>.delayed(Duration.zero);
        }
      }).whenComplete(() {
        _maintenance = null;
        changed(content: false);
      });

  int recoveryWarnings = 0;
  Future<void>? _mediaCleanup;
  bool _mediaCleanupRequested = false;

  Future<void> _drainMediaDeletions() {
    if (_closed) return Future.value();
    _mediaCleanupRequested = true;
    return _mediaCleanup ??= _cleanDeletedMedia();
  }

  Future<void> _cleanDeletedMedia() async {
    try {
      while (!_closed && _mediaCleanupRequested) {
        _mediaCleanupRequested = false;
        String? after;
        do {
          final page = await repository.cleanupMediaPage(after);
          recoveryWarnings += page.warnings;
          after = page.after;
        } while (!_closed && after != null);
        // Deletions accepted during this pass can sort before the cursor.
      }
    } on NotebookException {
      if (!_closed) recoveryWarnings++;
    } finally {
      _mediaCleanup = null;
    }
  }

  Future<bool> transcribe(
    String id,
    Transcriber engine, {
    int? expectedRevision,
    bool Function()? canPublish,
  }) => _operation(() async {
    final r = await get(id);
    if (r == null ||
        r.audio == null ||
        expectedRevision != null && r.revision != expectedRevision ||
        canPublish?.call() == false ||
        !_transcribing.add(id)) {
      return false;
    }
    try {
      if (!await repository.transcriptionState(
        id,
        'running',
        expectedRevision: r.revision,
      )) {
        return false;
      }
      changed();
      if (_closed) return false;
      if (canPublish?.call() == false) {
        await _settleUncommittedTranscription(r, 'pending');
        return false;
      }
      final result = await _untilClosed(engine.transcribe(audioPath(r)));
      final text = result?.trim() ?? '';
      if (_closed) {
        return false;
      }
      if (canPublish?.call() == false) {
        await _settleUncommittedTranscription(r, 'pending');
        return false;
      }
      if (text.isEmpty) {
        throw const NotebookException('未识别到语音，音频已保留，可重试或编辑正文。');
      }
      if (text.length > 100000) {
        throw const NotebookException('转写超过 100,000 字，未写入正文，音频已保留，可重试。');
      }
      // Identical retries only finish the job. Keep the revision used by
      // editors, derived data and backups unless the content actually changes.
      final unchanged = r.body.isNotEmpty && r.transcript == text;
      final accepted = unchanged
          ? await repository.transcriptionState(
              id,
              'done',
              expectedRevision: r.revision,
              expectedState: 'running',
            )
          : await repository.transcript(id, r.revision, text);
      if (!accepted) {
        await repository.transcriptionState(
          id,
          'stale',
          expectedState: 'running',
        );
      }
      changed();
      return accepted;
    } catch (_) {
      if (!_closed) {
        try {
          final superseded = canPublish?.call() == false;
          await _settleUncommittedTranscription(
            r,
            superseded ? 'pending' : 'failed',
          );
          if (superseded) return false;
        } catch (_) {
          // Reporting failure is best effort; the original operation error
          // and the retry guard must survive an unavailable status store.
        }
      }
      rethrow;
    } finally {
      _transcribing.remove(id);
    }
  });

  Future<void> _settleUncommittedTranscription(
    Record source,
    String state,
  ) async {
    if (!await repository.transcriptionState(
      source.id,
      state,
      expectedRevision: source.revision,
      expectedState: 'running',
    )) {
      await repository.transcriptionState(
        source.id,
        'stale',
        expectedState: 'running',
      );
    }
    changed();
  }

  Future<String> transcribeQuery(CaptureDraft draft, Transcriber engine) =>
      _operation(() async {
        if (!draft.query) {
          throw const NotebookException('不是语音查询。');
        }
        try {
          await validateWave(File(draft.path));
          if (_closed) throw const NotebookException('本地资料库已关闭。');
          final result = await _untilClosed(engine.transcribe(draft.path));
          if (result == null) throw const NotebookException('查询已结束。');
          return result;
        } finally {
          await captures.discardQuery(draft);
        }
      });

  static String normalize(String text) => RecordSearch.normalize(text);
  Future<T> _traceSearch<T>(
    Future<T> Function() action, {
    SearchCancellation? cancellation,
  }) {
    Future<T> trace() =>
        diagnostics?.trace(
          DiagnosticKind.search,
          action,
          resultOf: (value) => _closed || value is SearchPage && value.reset
              ? DiagnosticResult.stale
              : DiagnosticResult.succeeded,
          failureResultOf: (_) => cancellation?.requested == true
              ? DiagnosticResult.cancelled
              : _closed
              ? DiagnosticResult.stale
              : DiagnosticResult.failed,
        ) ??
        action();
    return _closed ? trace() : _operation(trace);
  }

  Future<SearchPage> searchPage(
    SearchQuery query, {
    SearchCursor? after,
    Embedder? embedder,
    SearchCancellation? cancellation,
    int limit = 40,
  }) => _traceSearch(
    () async {
      final workerCancellation = SearchCancellation();
      final detach = cancellation?.listen(workerCancellation.cancel);
      try {
        final page = await _untilClosed(
          _search.searchPage(
            query,
            after: after,
            embedder: embedder,
            cancellation: workerCancellation,
            limit: limit,
          ),
        );
        if (page != null) return page;
        workerCancellation.cancel();
        return SearchPage([]);
      } finally {
        detach?.call();
      }
    },
    cancellation: cancellation,
  );

  Future<SearchResults> search(
    String query, {
    DateTime? from,
    DateTime? to,
    Embedder? embedder,
  }) => _traceSearch(
    () async =>
        await _untilClosed(
          _search.search(query, from: from, to: to, embedder: embedder),
        ) ??
        SearchResults([]),
  );

  Future<bool> index(
    String id,
    Embedder embedder, {
    int? expectedRevision,
    String? expectedModelVersion,
    bool Function()? canPublish,
  }) => _operation(() async {
    final modelVersion = await repository.indexModelVersion;
    final r = await get(id);
    if (_closed ||
        r == null ||
        r.body.isEmpty ||
        expectedRevision != null && r.revision != expectedRevision ||
        expectedModelVersion != null && modelVersion != expectedModelVersion ||
        canPublish?.call() == false) {
      return false;
    }
    final result = await _untilClosed(embedder.embed(r.body, query: false));
    if (result == null || _closed || canPublish?.call() == false) return false;
    final vector = unitVector(result);
    final ok = await repository.embedding(
      id,
      r.revision,
      vector,
      modelVersion: modelVersion,
    );
    changed(content: false);
    return ok;
  });

  final Set<String> _organizing = {};
  // Weak keys keep this notebook's issued/spent markers without retaining the
  // consent snapshots after their callers are done with them.
  final _organizationConsents = Expando<bool>();
  Future<OrganizationConsent> prepareOrganization(String id) =>
      _operation(() async {
        final r = await get(id);
        if (r == null || r.body.trim().isEmpty || r.body.length > 8000) {
          throw const NotebookException('请选择 1–8,000 字的单条正文。');
        }
        final consent = OrganizationConsent(r.id, r.revision, r.body);
        _organizationConsents[consent] = false;
        return consent;
      });

  Future<bool> organize(OrganizationConsent consent, Organizer organizer) =>
      _operation(() async {
        // Capture the generation as the first accepted storage request, before
        // asynchronous record reads can yield to a model replacement.
        final model = await repository.organizationModelVersion;
        final r = await get(consent.recordId);
        if (r == null ||
            r.revision != consent.revision ||
            r.body != consent.text) {
          throw const NotebookException('正文已改变，请重新核对发送内容。');
        }
        if (_closed) return false;
        if (_organizationConsents[consent] != false) {
          throw const NotebookException('请重新核对正文并确认发送。');
        }
        if (!_organizing.add(r.id)) {
          throw const NotebookException('正在整理，请勿重复发送。');
        }
        _organizationConsents[consent] = true;
        try {
          final result = await _untilClosed(organizer.organize(consent.text));
          if (_closed || result == null) {
            return false;
          }
          Map<String, dynamic> validated;
          try {
            validated = validateOrganization(result, consent.text);
          } on FormatException {
            throw const NotebookException('整理结果无效，原文已保留。');
          }
          final ok = await repository.derived(
            r.id,
            r.revision,
            validated,
            modelVersion: model,
          );
          changed(content: false);
          return ok;
        } finally {
          _organizing.remove(r.id);
        }
      });

  final _closeWaiters = <void Function()>{};
  int _operations = 0;
  Completer<void>? _idle, _mediaIdle;
  Future<void>? _closeFuture;
  bool _notifierDisposed = false;

  Future<T> _traceWrite<T>(
    Future<T> Function() action, {
    int? sourceRevision,
  }) =>
      diagnostics?.trace(
        DiagnosticKind.sourceWrite,
        action,
        phase: DiagnosticPhase.commit,
        sourceRevision: sourceRevision,
      ) ??
      action();

  Future<T> _write<T>(Future<T> Function() action, {int? sourceRevision}) =>
      _operation(() => _traceWrite(action, sourceRevision: sourceRevision));

  Future<T> _operation<T>(Future<T> Function() action) async {
    if (_closed) throw const NotebookException('本地资料库已关闭。');
    _operations++;
    try {
      return await action();
    } finally {
      _operations--;
      if (_operations == 0 && _idle != null && !_idle!.isCompleted) {
        _idle!.complete();
      }
    }
  }

  Future<T?> _untilClosed<T>(Future<T> work) {
    // A completed operation must detach from the long-lived notebook. Racing
    // every result against one closing Future retains those results until close.
    final result = Completer<T?>();
    void closed() {
      if (!result.isCompleted) result.complete(null);
    }

    if (_closed) {
      closed();
    } else {
      _closeWaiters.add(closed);
    }
    unawaited(
      work.then<void>(
        (value) {
          _closeWaiters.remove(closed);
          if (!result.isCompleted) result.complete(value);
        },
        onError: (Object error, StackTrace stack) {
          _closeWaiters.remove(closed);
          if (!result.isCompleted) result.completeError(error, stack);
        },
      ),
    );
    return result.future;
  }

  Future<void> close() {
    if (_closeFuture != null) return _closeFuture!;
    _closed = true;
    for (final listener in _closeWaiters.toList(growable: false)) {
      listener();
    }
    _closeWaiters.clear();
    _closeFuture = _finishClose();
    dispose();
    return _closeFuture!;
  }

  Future<void> _finishClose() async {
    if (_operations > 0) {
      _idle = Completer<void>();
      await _idle!.future;
    }
    if (_mediaLeases > 0) {
      _mediaIdle = Completer<void>();
      await _mediaIdle!.future;
    }
    await repository.close();
  }

  @override
  void dispose() {
    if (_notifierDisposed) return;
    _notifierDisposed = true;
    contentChanges.dispose();
    captureChanges.dispose();
    super.dispose();
    unawaited(close());
  }
}

class OrganizationConsent {
  const OrganizationConsent(this.recordId, this.revision, this.text);
  final String recordId, text;
  final int revision;
}
