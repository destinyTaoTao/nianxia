import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:uuid/uuid.dart';

import '../domain/record.dart';
import '../domain/capture_session.dart';

import 'pcm_wave.dart';

export 'pcm_wave.dart' show validateWave;

typedef CaptureAudioStamp = ({
  int size,
  int mode,
  DateTime modified,
  DateTime changed,
});

/// Written after WAV validation and before moving it into the library.
class LocalCaptureMove {
  const LocalCaptureMove._(this.bytes, this.digest, this.standalone);
  final int bytes;
  final String digest;
  final bool standalone;
  static final _digestPattern = RegExp(r'^[0-9a-f]{64}$');

  static LocalCaptureMove? fromJournal(Map<String, dynamic> journal) {
    if (!journal.containsKey('localMove')) return null;
    final value = journal['localMove'];
    if (journal['localCaptureVersion'] != 1 ||
        value is! Map<String, dynamic> ||
        value.length != 3 ||
        value['bytes'] is! int ||
        value['sha256'] is! String ||
        value['standalone'] is! bool) {
      throw const FormatException('录音移动凭据格式无法识别。');
    }
    final bytes = value['bytes'] as int;
    final digest = value['sha256'] as String;
    if (bytes < 46 ||
        bytes > maxWaveFileBytes ||
        !_digestPattern.hasMatch(digest)) {
      throw const FormatException('录音移动凭据内容无效。');
    }
    return LocalCaptureMove._(bytes, digest, value['standalone'] as bool);
  }

  static Future<String> _digest(File file, int bytes) async =>
      (await sha256.bind(file.openRead(0, bytes + 1)).first).toString();

  Future<bool> matches(File file) async =>
      await file.length() == bytes && await _digest(file, bytes) == digest;

  Map<String, Object> toJson() => {
    'bytes': bytes,
    'sha256': digest,
    'standalone': standalone,
  };
}

class CaptureDraft {
  const CaptureDraft({
    required this.id,
    required this.path,
    required this.createdAt,
    required this.timezone,
    required this.offsetMinutes,
    this.parentId,
    this.query = false,
    this.nativePcmBytes,
  });
  final String id, path, timezone;
  final String? parentId;
  final DateTime createdAt;
  final int offsetMinutes;
  final bool query;
  final int? nativePcmBytes;
  Map<String, dynamic> toJson() => {
    'id': id,
    'createdAt': createdAt.toUtc().toIso8601String(),
    'timezone': timezone,
    'offsetMinutes': offsetMinutes,
    'parentId': parentId,
    if (nativePcmBytes != null) ...{
      'nativeCaptureVersion': 1,
      'pcmBytes': nativePcmBytes,
    },
  };
}

class CaptureStore {
  CaptureStore(this.home);
  final Directory home;
  String audio(String name) => p.join(home.path, 'audio', name);
  String draftAudio(String id) => p.join(home.path, 'drafts', '$id.wav');
  File marker(String id) => File(p.join(home.path, 'drafts', '$id.json'));

  static const commitAudioChanged = NotebookException(
    '录音文件状态发生变化，记录未保存，请核对恢复资料。',
  );

  /// The verified vault entry must still be present when SQLite records it.
  CaptureAudioStamp? vaultStamp(String id) {
    validateCaptureId(id);
    final file = File(audio('$id.wav'));
    final vault = file.parent;
    try {
      if (FileSystemEntity.typeSync(vault.path, followLinks: false) !=
              FileSystemEntityType.directory ||
          FileSystemEntity.typeSync(file.path, followLinks: false) !=
              FileSystemEntityType.file ||
          vault.resolveSymbolicLinksSync() !=
              p.join(home.resolveSymbolicLinksSync(), 'audio')) {
        return null;
      }
      final stat = file.statSync();
      return stat.type == FileSystemEntityType.file
          ? (
              size: stat.size,
              mode: stat.mode,
              modified: stat.modified,
              changed: stat.changed,
            )
          : null;
    } on FileSystemException {
      return null;
    }
  }

  Future<bool> isManagedPath(String path, FileSystemEntityType type) async {
    if (!p.isWithin(home.path, path) ||
        await FileSystemEntity.type(path, followLinks: false) != type) {
      return false;
    }
    final entity = type == FileSystemEntityType.directory
        ? Directory(path)
        : File(path);
    return await entity.resolveSymbolicLinks() ==
        p.join(
          await home.resolveSymbolicLinks(),
          p.relative(path, from: home.path),
        );
  }

  Future<Map<String, dynamic>> readJournal(String id) async {
    validateCaptureId(id);
    final file = marker(id);
    if (!await isManagedPath(file.path, FileSystemEntityType.file)) {
      throw const FormatException('录音标记路径无法核验。');
    }
    final handle = await file.open();
    try {
      const limit = 65536;
      final bytes = await handle.read(limit + 1);
      if (bytes.length > limit) throw const FormatException('录音标记过大。');
      final value = jsonDecode(utf8.decode(bytes));
      if (value is! Map<String, dynamic>) {
        throw const FormatException('录音标记格式无法识别。');
      }
      final discarded = value['discarded'] == true;
      final native = value.containsKey('nativeCaptureVersion');
      final local = value.containsKey('localCaptureVersion');
      if ((value['id'] != id && !(discarded && !value.containsKey('id'))) ||
          (native && value['nativeCaptureVersion'] != 1) ||
          (local && (native || value['localCaptureVersion'] != 1))) {
        throw const FormatException('录音标记格式无法识别。');
      }
      LocalCaptureMove.fromJournal(value);
      return value;
    } finally {
      await handle.close();
    }
  }

  Future<void> markLocalDiscard(
    String id,
    Map<String, dynamic> journal, {
    required bool keepVaultAudio,
  }) => _writeJournal(id, {
    'discarded': true,
    if (keepVaultAudio) 'keepVaultAudio': true,
    if (journal['localCaptureVersion'] == 1) 'localCaptureVersion': 1,
    if (journal.containsKey('localMove')) 'localMove': journal['localMove'],
  });

  Future<LocalCaptureMove> prepareLocalMove(
    CaptureDraft draft,
    Map<String, dynamic> journal,
    File validatedWave, {
    required LocalCaptureMove? previous,
    required bool standalone,
  }) async {
    final bytes = previous?.bytes ?? await validatedWave.length();
    if (bytes < 46 || bytes > maxWaveFileBytes) {
      throw const NotebookException('录音长度已变化，原文件保留。');
    }
    final digest =
        previous?.digest ??
        await LocalCaptureMove._digest(validatedWave, bytes);
    final move = LocalCaptureMove._(
      bytes,
      digest,
      standalone || previous?.standalone == true,
    );
    await _writeJournal(draft.id, {
      ...journal,
      ...draft.toJson(),
      'localCaptureVersion': 1,
      'localMove': move.toJson(),
    });
    return move;
  }

  Future<void> _writeJournal(String id, Map<String, dynamic> fields) async {
    validateCaptureId(id);
    final target = marker(id);
    if (!await isManagedPath(
      target.parent.path,
      FileSystemEntityType.directory,
    )) {
      throw const NotebookException('录音日志目录无法核验。');
    }
    final temporary = File('${target.path}.${const Uuid().v4()}.partial');
    try {
      await temporary.writeAsString(jsonEncode(fields), flush: true);
      await temporary.rename(target.path);
    } finally {
      if (await temporary.exists()) await temporary.delete();
    }
  }

  Future<void> cleanupLocalDiscard(
    String id, {
    required bool keepVaultAudio,
  }) async {
    for (final path in [
      draftAudio(id),
      if (!keepVaultAudio) audio('$id.wav'),
    ]) {
      if (await FileSystemEntity.type(path, followLinks: false) ==
          FileSystemEntityType.notFound) {
        continue;
      }
      if (!await isManagedPath(path, FileSystemEntityType.file)) {
        throw const NotebookException('清理路径无法核验，原始文件保留。');
      }
      await File(path).delete();
    }
    await marker(id).delete();
  }

  CaptureDraft nativeDraft(FinalizedCapture clip) {
    final request = clip.snapshot.request;
    if (request.mode != CaptureMode.record) {
      throw const NotebookException('查询不能保存为记录。');
    }
    return CaptureDraft(
      id: request.sessionId,
      path: p.join(home.path, 'native-captures', '${request.sessionId}.wav'),
      createdAt: request.createdAtUtc,
      timezone: request.timezone,
      offsetMinutes: request.offsetMinutes,
      parentId: request.parentId,
      nativePcmBytes: clip.snapshot.pcmBytes,
    );
  }

  Future<void> persistNative(FinalizedCapture clip) =>
      persist(nativeDraft(clip));
  Future<void> persist(CaptureDraft draft) async {
    if (!draft.query) {
      await _writeJournal(draft.id, {
        ...draft.toJson(),
        if (draft.nativePcmBytes == null) 'localCaptureVersion': 1,
      });
    }
  }

  Future<void> discardQuery(CaptureDraft draft) async {
    if (!draft.query) throw ArgumentError('仅清理语音查询音频。');
    final file = File(draft.path);
    if (await file.exists()) await file.delete();
  }
}
