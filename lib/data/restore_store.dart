import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';
import 'package:uuid/uuid.dart';

import '../domain/record.dart';
import '../domain/restore_report.dart';
import 'backup_codec.dart';
import 'media_cleanup.dart';
import 'pcm_wave.dart' show validateWave;
import 'record_repository.dart';

/// Runs only in the database-owning isolate. Preparation yields for file I/O;
/// the final original-data transaction is synchronous and indivisible there.
class RestoreStore {
  RestoreStore(this.repository, this.home);
  final RecordRepository repository;
  final Directory home;

  // The app creates a distinct work directory for every restore. The vault
  // name can be recomputed without trusting the scratch SQLite file.
  static String preparedMediaName(String work, String id) {
    final key = jsonEncode([p.normalize(p.absolute(work)), id]);
    return '${const Uuid().v5(Namespace.url.value, 'nianxia:restore:audio:$key')}.wav';
  }

  Future<void> prepare(String work, void Function(double)? progress) async {
    final stage = openIncoming(work);
    final count =
        stage.select('SELECT count(*) n FROM incoming').single['n'] as int;
    try {
      stage.execute(
        'CREATE TABLE IF NOT EXISTS local_audio(name TEXT PRIMARY KEY,hash TEXT NOT NULL,stamp TEXT NOT NULL)',
      );
      // Hash local originals only when they may be duplicates. The incoming
      // table owns destination names so cleanup can stream the same rows.
      var prepared = 0;
      for (final row in incomingPages(stage)) {
        checkBackupCancel(work);
        final audio = row['audio'] as String?;
        if (audio != null) {
          final staged = backupAudioFile(work, audio);
          final bytes = row['audio_bytes'] as int?;
          if (bytes == null ||
              bytes > backupAudioBytes ||
              staged.lengthSync() != bytes) {
            invalidBackup();
          }
          final vault = backupAudioDirectory(home.path);
          final name = preparedMediaName(work, row['id'] as String);
          final destination = p.join(vault, name);
          // Persist cleanup intent before copying into the media vault. An
          // existing reservation or filesystem entry belongs to someone else.
          if (FileSystemEntity.typeSync(destination, followLinks: false) !=
                  FileSystemEntityType.notFound ||
              !repository.reserveMediaForCleanup(name)) {
            throw const NotebookException('原音目标位置已占用，恢复未提交。');
          }
          stage.execute('UPDATE incoming SET new_audio=? WHERE id=?', [
            name,
            row['id'],
          ]);
          await staged.copy(destination);
          final prepared = backupAudioFile(home.path, name);
          final stamp = _audioStamp(prepared, expectedBytes: bytes);
          if (await validateWave(prepared) != row['duration_ms']) {
            invalidBackup();
          }
          // Record the commit stamp only after checking the vault copy
          // against the digest expected by the archive.
          final hash = await fileHash(prepared);
          if (hash != row['hash'] ||
              _audioStamp(backupAudioFile(home.path, name)) != stamp) {
            throw const NotebookException('准备好的原音与备份校验不一致，恢复未提交。');
          }
          stage.execute('UPDATE incoming SET new_audio_stamp=? WHERE id=?', [
            stamp,
            row['id'],
          ]);
          checkBackupCancel(work);
          // Only incoming audio can match local audio. The media lease keeps
          // existing file contents stable while asynchronous reads yield.
          for (final hash in incomingFingerprints(row)) {
            final mapped = repository.restoredId(hash);
            if (mapped != null) await _localAudioHash(stage, mapped);
          }
          await _localAudioHash(stage, row['id'] as String);
        }
        prepared++;
        progress?.call(count == 0 ? 1 : prepared / count);
        // Yield even for text-only libraries so cancellation and UI edits are
        // observed before the final synchronous transaction begins.
        if (prepared % 64 == 0) await Future<void>.delayed(Duration.zero);
      }
      await Future<void>.delayed(Duration.zero);
      checkBackupCancel(work);
    } finally {
      stage.close();
    }
  }

  // Mirror the one revision written by RecordRepository.transcript. This
  // only recognizes completion of a first pending transcription. User edits,
  // existing transcripts and other changes are outside this transition.
  static bool _completedPending(Record local, Map<String, dynamic> incoming) {
    if (local.audio == null ||
        local.transcription != 'done' ||
        local.transcript == null ||
        local.transcript!.trim().isEmpty ||
        incoming['transcript'] != null ||
        (incoming['transcription'] != 'pending' &&
            incoming['transcription'] != 'running') ||
        local.revision != (incoming['revision'] as int) + 1) {
      return false;
    }
    final body = incoming['body'] as String;
    return local.body == (body.isEmpty ? local.transcript : body);
  }

  RestoreReport merge(String work) {
    final stage = openIncoming(work);
    try {
      bool same(
        Record local,
        Map<String, dynamic> remote,
        String? parent,
        String? audioHash,
      ) {
        if (local.parentId != parent ||
            (local.audio == null) != (remote['audio'] == null)) {
          return false;
        }
        final left = rawJson(local), right = Map<String, dynamic>.of(remote);
        if (_completedPending(local, remote)) {
          // Normalize only the comparison copy. The original row, incoming
          // fingerprint, parent remapping and WAV hash/stamp checks are intact.
          right['body'] = local.body;
          right['transcript'] = local.transcript;
          right['revision'] = local.revision;
        } else if (local.audio != null &&
            local.transcription == 'done' &&
            remote['transcription'] == 'done' &&
            local.transcript?.trim().isNotEmpty == true &&
            local.transcript == remote['transcript']) {
          // Old clients counted repeat recognition as an edit. Ignore just
          // the counter for completed, identical transcripts. All other raw
          // fields and the actual audio still have to match below.
          right['revision'] = local.revision;
        }
        for (final key in ['id', 'parentId', 'audio', 'transcription']) {
          left.remove(key);
          right.remove(key);
        }
        if (jsonEncode(left) != jsonEncode(right)) return false;
        if (local.audio != null) {
          final rows = stage.select(
            'SELECT hash,stamp FROM local_audio WHERE name=?',
            [local.audio],
          );
          if (rows.isEmpty || rows.first['hash'] != audioHash) return false;
          try {
            final current = backupAudioFile(home.path, local.audio!);
            return _audioStamp(current) == rows.first['stamp'];
          } on NotebookException {
            return false;
          }
        }
        return true;
      }

      return repository.transaction(() {
        var processed = 0;
        checkBackupCancel(work);
        var added = 0, skipped = 0, conflicts = 0;
        for (final roots in [true, false]) {
          for (final row in incomingPages(
            stage,
            rootsOnly: roots,
            childrenOnly: !roots,
          )) {
            if (++processed % 64 == 0) checkBackupCancel(work);
            final j = jsonDecode(row['json'] as String) as Map<String, dynamic>;
            final audio = row['new_audio'];
            final id = row['id'] as String, parent = row['parent'] as String?;
            if (j['audio'] != null) {
              if (audio is! String || audio != preparedMediaName(work, id)) {
                invalidBackup();
              }
              final file = backupAudioFile(home.path, audio);
              if (_audioStamp(file) != row['new_audio_stamp']) {
                throw const NotebookException('准备好的原音已变化，恢复未提交。');
              }
            } else if (audio != null) {
              invalidBackup();
            }
            final parentRows = parent == null
                ? null
                : stage.select('SELECT mapped FROM incoming WHERE id=?', [
                    parent,
                  ]);
            final expectedParent = parentRows?.first['mapped'] as String?;
            final existing = repository.get(id);
            final fingerprints = incomingFingerprints(row);
            final candidatesById = <String, Record>{};
            for (final hash in fingerprints) {
              final mapped = repository.restoredId(hash);
              if (mapped == null || candidatesById.containsKey(mapped)) {
                continue;
              }
              final restored = mapped == existing?.id
                  ? existing
                  : repository.get(mapped);
              if (restored != null) candidatesById[mapped] = restored;
            }
            if (existing != null) candidatesById[existing.id] = existing;
            final candidates = candidatesById.values;
            final matching = candidates
                .where(
                  (r) => same(r, j, expectedParent, row['hash'] as String?),
                )
                .firstOrNull;
            String mapped;
            var insert = false;
            if (matching != null) {
              mapped = matching.id;
              skipped++;
            } else {
              final parentChanged = parent != null && parent != expectedParent;
              mapped = candidates.isNotEmpty || parentChanged
                  ? const Uuid().v4()
                  : id;
              if (candidates.any(
                    (r) => !same(r, j, r.parentId, row['hash'] as String?),
                  ) ||
                  (!parentChanged &&
                      candidates.any((r) => r.parentId != expectedParent))) {
                conflicts++;
              }
              insert = true;
              added++;
            }
            stage.execute(
              'UPDATE incoming SET mapped=?,insert_row=? WHERE id=?',
              [mapped, insert ? 1 : 0, id],
            );
            if (insert) {
              final raw = {
                ...j,
                'id': mapped,
                'parentId': expectedParent,
                'audio': audio,
                'transcription': j['transcription'] == 'running'
                    ? 'pending'
                    : j['transcription'],
              };
              repository.insert(rawRecord(raw));
            }
            for (final hash in fingerprints) {
              repository.markRestored(hash, mapped);
            }
          }
        }
        checkBackupCancel(work);
        return RestoreReport(added, skipped, conflicts);
      });
    } finally {
      stage.close();
    }
  }

  Future<int> cleanup(String work) async {
    final stage = openIncoming(work);
    final cleanup = MediaCleanup(repository, home);
    var warnings = 0;
    var after = '';
    try {
      while (true) {
        final page = stage.select(
          '''
          SELECT id, new_audio FROM incoming
          WHERE id > ? AND new_audio IS NOT NULL ORDER BY id LIMIT ?
        ''',
          [after, MediaCleanup.pageSize],
        );
        final names = <String>[];
        for (final row in page) {
          final name = row['new_audio'];
          if (name is String &&
              name == preparedMediaName(work, row['id'] as String)) {
            names.add(name);
          } else {
            warnings++;
          }
        }
        warnings += cleanup.cleanNamedBatch(names);
        if (page.length < MediaCleanup.pageSize) return warnings;
        after = page.last['id'] as String;
        await Future<void>.delayed(Duration.zero);
      }
    } finally {
      stage.close();
    }
  }

  Future<void> _localAudioHash(Database stage, String id) async {
    final name =
        repository.db.select('SELECT audio FROM records WHERE id=?', [
              id,
            ]).firstOrNull?['audio']
            as String?;
    if (name == null ||
        stage.select('SELECT 1 FROM local_audio WHERE name=?', [
          name,
        ]).isNotEmpty) {
      return;
    }
    try {
      final file = backupAudioFile(home.path, name);
      final stamp = _audioStamp(file);
      final hash = await fileHash(file);
      final current = backupAudioFile(home.path, name);
      if (_audioStamp(current) != stamp) return;
      stage.execute('INSERT INTO local_audio VALUES(?,?,?)', [
        name,
        hash,
        stamp,
      ]);
    } on NotebookException {
      // A missing or invalid original cannot establish duplicate media.
      // Retain the local row and allow restore to make a complete copy.
      return;
    } on FileSystemException {
      return;
    }
  }

  String _audioStamp(File audio, {int? expectedBytes}) {
    final stat = audio.statSync();
    if (stat.type != FileSystemEntityType.file ||
        expectedBytes != null && stat.size != expectedBytes) {
      invalidBackup();
    }
    return '${stat.size}:${stat.mode}:${stat.modified.microsecondsSinceEpoch}:'
        '${stat.changed.microsecondsSinceEpoch}';
  }
}
