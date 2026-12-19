import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';
import 'package:uuid/uuid.dart';

import 'record_repository.dart';

typedef MediaCleanupPage = ({String? after, int warnings});

/// Processes durable cleanup intents in the SQLite-owning isolate.
class MediaCleanup {
  MediaCleanup(this.repository, this.home);
  final RecordRepository repository;
  final Directory home;
  static const pageSize = 64;
  static final _asciiLetter = RegExp('[a-zA-Z]');
  static final _rangePrefix = RegExp(r'^[\x20-\x7e]{4}');

  MediaCleanupPage cleanPage(String? after) => _clean(after: after);

  /// Confirms only durable intents named by this operation's staging rows.
  int cleanNamedBatch(List<String> names) {
    if (names.isEmpty) return 0;
    if (names.length > pageSize) {
      throw RangeError.range(names.length, 1, pageSize, 'names.length');
    }
    return _clean(names: names).warnings;
  }

  MediaCleanupPage _clean({String? after, List<String>? names}) {
    final db = repository.db;
    final vault = p.join(home.path, 'audio');
    String? next;
    var warnings = 0;
    try {
      return repository.transaction(() {
        // The write lock keeps another connection from adding a reference
        // between this check and unlinking the file.
        if (names == null &&
            after == null &&
            db.select('''
          SELECT 1 FROM pending_media_deletions WHERE audio IS NULL
          UNION ALL
          SELECT 1 FROM pending_media_deletions WHERE audio >= X'' LIMIT 1
        ''').isNotEmpty) {
          warnings++;
        }
        final filter = names != null
            ? 'AND p.audio IN (${List.filled(names.length, '?').join(',')})'
            : after == null
            ? ''
            : 'AND p.audio > ?';
        final page = db.select(
          '''
          SELECT p.audio, lower(p.audio) AS folded,
            EXISTS (SELECT 1 FROM records r WHERE r.audio = p.audio) AS used
          FROM pending_media_deletions p
          WHERE typeof(p.audio)='text'
          $filter ORDER BY p.audio LIMIT ?
        ''',
          [...?names, ?after, pageSize],
        );
        if (page.isEmpty) return (after: null, warnings: warnings);
        if (FileSystemEntity.typeSync(vault, followLinks: false) !=
            FileSystemEntityType.directory) {
          return (after: null, warnings: warnings + 1);
        }
        if (names == null && page.length == pageSize) {
          next = page.last['audio'] as String;
        }
        final complete = <String>[];
        Set<String>? aliasReferences;
        bool aliasReferenced(String name, String folded) {
          if (!_hasPhysicalCaseAlias(vault, name)) return false;
          final references = aliasReferences ??= _foldedReferences(
            page.map((row) => row['folded'] as String),
          );
          return references.contains(folded);
        }

        for (final row in page) {
          final name = row['audio'] as String;
          if (row['used'] == 1 ||
              _remove(vault, name, row['folded'] as String, aliasReferenced)) {
            complete.add(name);
          } else {
            warnings++;
          }
        }
        // Unlink always precedes acknowledgment. If this write or the commit
        // fails, retrying the retained intent also accepts an absent file.
        if (complete.isNotEmpty) {
          final parameters = List.filled(complete.length, '?').join(',');
          db.execute(
            'DELETE FROM pending_media_deletions WHERE audio IN ($parameters)',
            complete,
          );
        }
        return (after: next, warnings: warnings);
      });
    } on SqliteException {
      // The logical deletion has already committed. A failed cleanup batch
      // keeps its intents and leaves later pages eligible for this pass.
      return (after: next, warnings: warnings + 1);
    } on FileSystemException {
      return (after: next, warnings: warnings + 1);
    }
  }

  /// Returns the number of recovery warnings. A quarantined file still needs
  /// user recovery attention, even when the move succeeds.
  int quarantineUntracked(String name) {
    if (!_safeName(name)) return 1;
    final vault = p.join(home.path, 'audio');
    final quarantine = p.join(home.path, 'quarantine');
    final path = p.join(vault, name);
    final id = p.basenameWithoutExtension(name);
    final marker = p.join(home.path, 'drafts', '$id.json');
    try {
      return repository.transaction(() {
        if (repository.isAudioProtected(name) ||
            FileSystemEntity.typeSync(marker, followLinks: false) !=
                FileSystemEntityType.notFound ||
            !_isMissing(marker)) {
          return 0;
        }
        if (FileSystemEntity.typeSync(vault, followLinks: false) !=
                FileSystemEntityType.directory ||
            FileSystemEntity.typeSync(quarantine, followLinks: false) !=
                FileSystemEntityType.directory) {
          return 1;
        }
        if (FileSystemEntity.typeSync(path, followLinks: false) !=
                FileSystemEntityType.file ||
            _quarantineAliasProtected(vault, name)) {
          return 0;
        }
        final target = Directory(p.join(quarantine, const Uuid().v4()))
          ..createSync();
        File(path).renameSync(p.join(target.path, name));
        return 1;
      });
    } on FileSystemException {
      return 1;
    } on SqliteException {
      return 1;
    }
  }

  static bool _safeName(String name) =>
      name.isNotEmpty &&
      p.basename(name) == name &&
      name != '.' &&
      name != '..' &&
      !name.contains('\u0000') &&
      !name.contains('\\') &&
      !p.isAbsolute(name);

  static bool _remove(
    String vault,
    String name,
    String folded,
    bool Function(String, String) aliasReferenced,
  ) {
    if (!_safeName(name)) return false;
    final path = p.join(vault, name);
    try {
      switch (FileSystemEntity.typeSync(path, followLinks: false)) {
        case FileSystemEntityType.file:
          if (aliasReferenced(name, folded)) return true;
          File(path).deleteSync();
        case FileSystemEntityType.link:
          if (aliasReferenced(name, folded)) return true;
          Link(path).deleteSync();
        case FileSystemEntityType.notFound:
          return _isMissing(path);
        default:
          return false;
      }
      return true;
    } on FileSystemException {
      return false;
    }
  }

  // typeSync reports notFound on lookup errors as well. Only acknowledge an
  // absent path when a throwing filesystem lookup confirms the absence.
  static bool _isMissing(String path) {
    try {
      File(path).resolveSymbolicLinksSync();
      return false;
    } on FileSystemException catch (error) {
      if (_notFound(error)) return true;
      rethrow;
    }
  }

  static bool _hasPhysicalCaseAlias(String vault, String name) {
    final letter = _asciiLetter.firstMatch(name);
    if (letter == null) return false;
    final value = name.substring(letter.start, letter.end);
    final alternative = name.replaceRange(
      letter.start,
      letter.end,
      value == value.toLowerCase() ? value.toUpperCase() : value.toLowerCase(),
    );
    try {
      return FileSystemEntity.identicalSync(
        p.join(vault, name),
        p.join(vault, alternative),
      );
    } on FileSystemException catch (error) {
      if (_notFound(error)) return false;
      rethrow;
    }
  }

  Set<String> _foldedReferences(Iterable<String> candidates) {
    final db = repository.db;
    final values = candidates.toSet().toList();
    final useRanges =
        values.every(_rangePrefix.hasMatch) &&
        db.select('''
          SELECT 1 FROM sqlite_schema
          WHERE type='index' AND name='records_audio' AND tbl_name='records'
        ''').isNotEmpty;
    // SQLite folds ASCII only. Enumerate the spellings of each distinct
    // four-byte prefix, then seek each disjoint range in the BINARY index.
    // Compare the complete name after the seek and include damaged BLOB rows
    // because SQLite lower() also interprets those as text.
    final rows = useRanges
        ? db.select('''
          WITH RECURSIVE candidates(folded) AS (
            VALUES ${List.filled(values.length, '(?)').join(',')}
          ), prefixes(prefix, remaining) AS (
            SELECT DISTINCT '', substr(folded, 1, 4) FROM candidates
            UNION ALL
            SELECT prefix || substr(remaining, 1, 1), substr(remaining, 2)
            FROM prefixes WHERE remaining <> ''
            UNION ALL
            SELECT prefix || upper(substr(remaining, 1, 1)), substr(remaining, 2)
            FROM prefixes WHERE substr(remaining, 1, 1) BETWEEN 'a' AND 'z'
          )
          SELECT lower(r.audio) AS folded
          FROM prefixes p CROSS JOIN records r INDEXED BY records_audio
          WHERE p.remaining = '' AND r.audio IS NOT NULL
            AND r.audio >= p.prefix
            AND r.audio < substr(p.prefix, 1, 3) || char(unicode(substr(p.prefix, 4)) + 1)
            AND lower(r.audio) IN (SELECT folded FROM candidates)
          UNION
          SELECT lower(audio) FROM records INDEXED BY records_audio
          WHERE audio IS NOT NULL AND audio >= X''
            AND lower(audio) IN (SELECT folded FROM candidates)
        ''', values)
        : db.select('''
          SELECT DISTINCT lower(audio) AS folded
          FROM records WHERE audio IS NOT NULL
            AND lower(audio) IN (${List.filled(values.length, '?').join(',')})
        ''', values);
    return rows.map((row) => row['folded'] as String).toSet();
  }

  bool _quarantineAliasProtected(String vault, String name) {
    if (!_hasPhysicalCaseAlias(vault, name)) return false;
    return repository.db
        .select(
          '''
      SELECT 1 FROM records WHERE audio=? COLLATE NOCASE
      UNION ALL
      SELECT 1 FROM pending_media_deletions WHERE audio=? COLLATE NOCASE LIMIT 1
    ''',
          [name, name],
        )
        .isNotEmpty;
  }

  static bool _notFound(FileSystemException error) {
    final code = error.osError?.errorCode;
    // Dart's realpath and identity APIs can report ENOENT as a plain
    // FileSystemException. Windows also distinguishes file and path absence.
    return error is PathNotFoundException ||
        code == 2 ||
        (Platform.isWindows && code == 3);
  }
}
