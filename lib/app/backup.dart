import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:uuid/uuid.dart';

import 'notebook.dart';
import '../data/backup_codec.dart';
import '../data/readable_export.dart';
import '../domain/backup_operation.dart';
import '../platform/backup_cipher.dart';
import 'diagnostics.dart';
import '../domain/diagnostic_event.dart';

export '../domain/restore_report.dart';
import '../domain/restore_report.dart';

class BackupService {
  BackupService(
    this.book, {
    this.cipher,
    this.diagnostics,
    Future<int?> Function(String path)? availableBytes,
  }) : availableBytes = availableBytes ?? _availableStorage;
  final Notebook book;
  final BackupCipher? cipher;
  final LocalDiagnostics? diagnostics;
  final Future<int?> Function(String path) availableBytes;
  bool _cancelled = false;
  Directory? _work;
  Completer<Uint8List?>? _waitingForPassword;
  bool get cancelled => _cancelled || book.isClosed;
  set cancelled(bool value) {
    _cancelled = value;
    if (value) _signalCancel();
  }

  void _signalCancel() {
    final waiting = _waitingForPassword;
    if (waiting != null && !waiting.isCompleted) waiting.complete(null);
    final work = _work;
    if (work == null) return;
    try {
      if (!_isPrivateWork(work)) return;
      final marker = p.join(work.path, 'cancel');
      if (FileSystemEntity.typeSync(marker, followLinks: false) ==
          FileSystemEntityType.notFound) {
        File(marker).writeAsStringSync('cancel');
      }
    } on FileSystemException {
      /* Commit guard remains authoritative. */
    }
  }

  static final _busy = Expando<bool>();
  // Frozen legacy-reader budgets. Version 2 has bounded chunks and entries,
  // rather than a whole-library size or record-count limit.
  static const maxBytes = 512 * 1024 * 1024;
  static const maxRecords = 10000;
  static Future<int?> _availableStorage(String path) async {
    try {
      return await const MethodChannel('app.nianxia/system')
          .invokeMethod<int>('availableStorageBytes', {'path': path});
    } on MissingPluginException {
      return null;
    }
  }

  void _check() {
    if (cancelled) throw const NotebookException('操作已取消，原有记录保持不变。');
  }

  Future<void> _space(int needed) async {
    _check();
    final free = await availableBytes(book.home.path);
    _check();
    if (free != null && free < needed) {
      throw const NotebookException('可用空间不足，请释放空间后重试。原有记录保持不变。');
    }
  }

  Directory _createWork(String folder, String prefix) {
    _check();
    final root = Directory(p.join(book.home.path, folder));
    final type = FileSystemEntity.typeSync(root.path, followLinks: false);
    if (type == FileSystemEntityType.notFound) {
      root.createSync();
    } else if (type != FileSystemEntityType.directory) {
      throw const NotebookException('备份暂存目录位置无效，无法继续。');
    }
    return root.createTempSync(prefix);
  }

  bool _isPrivateWork(Directory work) =>
      FileSystemEntity.typeSync(work.parent.path, followLinks: false) ==
          FileSystemEntityType.directory &&
      FileSystemEntity.typeSync(work.path, followLinks: false) ==
          FileSystemEntityType.directory;

  void _checkWork(Directory work) {
    _check();
    if (!_isPrivateWork(work)) {
      throw const NotebookException('备份暂存目录位置已变化，操作未完成。');
    }
  }

  Future<T> _exclusive<T>(
    Future<T> Function() work, {
    DiagnosticKind kind = DiagnosticKind.backup,
  }) async {
    if (_busy[book] == true) throw const NotebookException('已有备份操作正在执行。');
    _busy[book] = true;
    _cancelled = false;
    final cancellation = Timer.periodic(const Duration(milliseconds: 10), (_) {
      if (cancelled) _signalCancel();
    });
    try {
      Future<T> action() => book.withMediaLease(work);
      return await (diagnostics?.trace(kind, action) ?? action());
    } on NotebookException {
      rethrow;
    } on BackupCipherFailure {
      rethrow;
    } on BackupPasswordRequired {
      rethrow;
    } catch (_) {
      throw const NotebookException('备份无效、损坏或空间不足，原有记录保持不变。');
    } finally {
      cancellation.cancel();
      _work = null;
      _busy[book] = false;
    }
  }

  Future<int> _worker(
    List<String> arguments,
    void Function(double)? progress,
  ) async {
    final updates = ReceivePort();
    Object? progressError;
    StackTrace? progressStack;
    final subscription = updates.listen((value) {
      if (progressError != null) return;
      try {
        progress?.call(value as double);
      } catch (error, stack) {
        progressError = error;
        progressStack = stack;
      }
    });
    final timer = Timer.periodic(const Duration(milliseconds: 10), (_) {
      if (cancelled || progressError != null) _signalCancel();
    });
    try {
      final result = await (arguments.first == 'readable'
          ? runReadableExport(arguments, updates.sendPort)
          : runBackupCodec(arguments, updates.sendPort));
      await Future<void>.delayed(Duration.zero);
      final error = progressError;
      if (error != null) Error.throwWithStackTrace(error, progressStack!);
      _check();
      return result;
    } finally {
      timer.cancel();
      await subscription.cancel();
      updates.close();
    }
  }

  Future<File> export({void Function(double)? progress}) =>
      _exclusive(() => _export(progress));

  Future<File> _export(
    void Function(double)? progress, {
    bool readable = false,
    Uint8List? passwordUtf8,
  }) async {
    final encrypted = passwordUtf8 != null;
    if (encrypted && cipher == null) {
      throw const NotebookException('密码备份适配器尚未完成验收。');
    }
    final work = _createWork('exports', 'backup-');
    _work = work;
    try {
      await _space(32 * 1024 * 1024);
      _checkWork(work);
      final snapshot = p.join(work.path, 'snapshot.sqlite');
      await book.repository.snapshotTo(snapshot);
      _checkWork(work);
      final home = book.home.path, workPath = work.path;
      final estimated = await estimateBackupSpace(
        snapshot,
        home,
        distinctAudio: readable,
        cancelDirectory: workPath,
      );
      await _space(encrypted ? estimated * 2 + 32 * 1024 * 1024 : estimated);
      _checkWork(work);
      final partial = p.join(work.path, 'backup.partial');
      await _worker(
        [readable ? 'readable' : 'encode', snapshot, home, workPath, partial],
        encrypted && progress != null
            ? (value) => progress(value * .5)
            : progress,
      );

      var ready = partial;
      if (passwordUtf8 != null) {
        _checkWork(work);
        // Keep both files in the operation directory until the cipher returns.
        ready = p.join(work.path, 'archive.age');
        await _convertCipher(
          partial,
          ready,
          passwordUtf8,
          encrypt: true,
          progress: progress == null
              ? null
              : (value) => progress(.5 + value * .5),
        );
      }
      _checkWork(work);
      if (FileSystemEntity.typeSync(ready, followLinks: false) !=
          FileSystemEntityType.file) {
        throw const NotebookException('备份成品位置无效，无法发布。');
      }
      final extension = encrypted ? 'zip.age' : 'zip';
      final output = p.join(
        work.parent.path,
        'nianxia-${const Uuid().v4()}.$extension',
      );
      // The final cancellation check and publication are one commit point on
      // this isolate. Renaming inside the private exports directory is atomic.
      return File(ready).renameSync(output);
    } finally {
      // No cancellable worker remains. Stop writing the cancel marker
      // before recursive deletion can enumerate/remove this directory.
      _work = null;
      await _cleanWork(work);
    }
  }

  Future<File> exportReadable({void Function(double)? progress}) =>
      _exclusive(() => _export(progress, readable: true));

  Future<void> _convertCipher(
    String input,
    String output,
    Uint8List password, {
    required bool encrypt,
    void Function(double)? progress,
  }) async {
    final adapter = cipher;
    if (adapter == null) throw const NotebookException('密码备份适配器尚未完成验收。');
    _check();
    final cancel = BackupCancel();
    final timer = Timer.periodic(const Duration(milliseconds: 10), (_) {
      if (cancelled) cancel.cancel();
    });
    try {
      if (encrypt) {
        await adapter.encrypt(
          inputPath: input,
          outputPath: output,
          passwordUtf8: password,
          policy: KdfPolicy(),
          cancel: cancel,
          progress: progress,
        );
      } else {
        await adapter.decrypt(
          inputPath: input,
          outputPath: output,
          passwordUtf8: password,
          policy: KdfPolicy(),
          cancel: cancel,
          progress: progress,
        );
      }
    } finally {
      timer.cancel();
    }
    _check();
  }

  Future<File> exportEncrypted({
    required Uint8List passwordUtf8,
    void Function(double)? progress,
  }) => _exclusive(() => _export(progress, passwordUtf8: passwordUtf8));

  static const _changedInput = NotebookException(
    '所选备份已变化，请重新选择文件后重试。原有记录保持不变。',
  );

  Future<void> _requireSameInput(
    File selected,
    File source,
    FileStat before,
    RandomAccessFile reader,
  ) async {
    final String resolved;
    try {
      resolved = await selected.resolveSymbolicLinks();
    } on FileSystemException {
      throw _changedInput;
    }
    final after = await source.stat();
    if (resolved != source.path ||
        after.type != FileSystemEntityType.file ||
        after.size != before.size ||
        after.modified != before.modified ||
        after.changed != before.changed ||
        await reader.length() != before.size) {
      throw _changedInput;
    }
  }

  Future<({File file, bool encrypted})> _captureRestoreInput(
    File selected,
    Directory work, {
    required bool canGetPassword,
  }) async {
    final source = File(await selected.resolveSymbolicLinks());
    final before = await source.stat();
    if (before.type != FileSystemEntityType.file) {
      throw const NotebookException('无法读取所选文件，请先将备份保存到设备后重试。');
    }
    final reader = await source.open();
    try {
      final encrypted = String.fromCharCodes(await reader.read(20))
          .startsWith('age-encryption.org/');
      await _space(before.size * (encrypted ? 12 : 3) + 64 * 1024 * 1024);
      await _requireSameInput(selected, source, before, reader);
      _checkWork(work);
      if (encrypted) {
        if (!canGetPassword) throw const BackupPasswordRequired();
        if (cipher == null) {
          throw const NotebookException('此版本暂未启用密码备份恢复，请保留文件，使用已支持的版本恢复。');
        }
      }

      final file = File(
        p.join(
          work.path,
          encrypted ? 'encrypted-input.age' : 'selected-input.zip',
        ),
      );
      await reader.setPosition(0);
      _checkWork(work);
      final writer = await file.open(mode: FileMode.writeOnly);
      try {
        var remaining = before.size;
        while (remaining > 0) {
          _check();
          final bytes = await reader.read(math.min(remaining, 1024 * 1024));
          if (bytes.isEmpty) throw _changedInput;
          await writer.writeFrom(bytes);
          remaining -= bytes.length;
        }
      } finally {
        await writer.close();
      }
      await _requireSameInput(selected, source, before, reader);
      _checkWork(work);
      return (file: file, encrypted: encrypted);
    } finally {
      await reader.close();
    }
  }

  Future<Uint8List?> _askRestorePassword(
    Future<Uint8List?> Function() request,
  ) async {
    final waiting = Completer<Uint8List?>();
    _waitingForPassword = waiting;
    unawaited(
      Future<Uint8List?>.sync(request).then<void>(
        (password) {
          if (waiting.isCompleted) {
            password?.fillRange(0, password.length, 0);
          } else {
            waiting.complete(password);
          }
        },
        onError: (Object error, StackTrace stack) {
          if (!waiting.isCompleted) waiting.completeError(error, stack);
        },
      ),
    );
    try {
      return await waiting.future;
    } finally {
      _waitingForPassword = null;
    }
  }

  /// [requestPassword] transfers ownership of a writable buffer to this operation.
  /// The operation wipes that buffer after use or cancellation.
  Future<RestoreReport> restore(
    File source, {
    Uint8List? passwordUtf8,
    Future<Uint8List?> Function()? requestPassword,
    void Function(double)? progress,
  }) => _exclusive(() async {
    final work = _createWork('imports', 'restore-${const Uuid().v4()}-');
    _work = work;
    try {
      final input = await _captureRestoreInput(
        source,
        work,
        canGetPassword: passwordUtf8 != null || requestPassword != null,
      );
      _checkWork(work);
      var payload = input.file;
      if (input.encrypted) {
        payload = File(p.join(work.path, 'authenticated.zip'));
        final prompted = passwordUtf8 == null
            ? await _askRestorePassword(requestPassword!)
            : null;
        try {
          _checkWork(work);
          final password = passwordUtf8 ?? prompted;
          if (password == null) {
            throw const NotebookException('已取消恢复，原有记录保持不变。');
          }
          await _convertCipher(
            input.file.path,
            payload.path,
            password,
            encrypt: false,
          );
        } finally {
          prompted?.fillRange(0, prompted.length, 0);
        }
        _checkWork(work);
        await input.file.delete();
        _checkWork(work);
      }
      await _worker([
        'decode',
        payload.path,
        work.path,
      ], progress == null ? null : (value) => progress(value * 0.5));
      _checkWork(work);
      await payload.delete();
      _checkWork(work);
      await book.repository.prepareRestore(
        work.path,
        progress: (value) {
          try {
            progress?.call(0.5 + value * 0.5);
          } catch (_) {
            cancelled = true;
            rethrow;
          }
        },
      );
      // Deliver progress/cancellation before granting the worker permission to
      // enter the final atomic transaction. After COMMIT a late cancel cannot
      // turn a successful restore into an apparent rollback.
      progress?.call(1);
      await Future<void>.delayed(Duration.zero);
      _checkWork(work);
      final report = await book.repository.mergeRestore(work.path);
      book.changed();
      return report;
    } finally {
      _work = null;
      if (_isPrivateWork(work) &&
          await File(p.join(work.path, 'incoming.sqlite')).exists()) {
        try {
          book.recoveryWarnings += await book.repository.cleanupRestore(
            work.path,
          );
        } catch (_) {
          book.recoveryWarnings++;
        }
      }
      await _cleanWork(work);
    }
  }, kind: DiagnosticKind.restore);
  Future<void> _cleanWork(Directory work) async {
    try {
      if (_isPrivateWork(work)) {
        await work.delete(recursive: true);
      } else {
        book.recoveryWarnings++;
      }
    } on FileSystemException {
      // Keep a valid committed archive/import successful; startup retries the
      // task-owned directory cleanup without resetting the original notebook.
      book.recoveryWarnings++;
    }
  }
}
