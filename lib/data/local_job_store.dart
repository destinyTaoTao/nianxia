import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';
import 'package:uuid/uuid.dart';

import '../domain/local_job.dart';
import 'record_repository.dart';

class _JobFilesChanged implements Exception {
  const _JobFilesChanged();
}

/// Owned by the storage isolate. Failure of this optional cache must never
/// prevent reading or writing originals. No two-file transaction is assumed.
class LocalJobStore {
  LocalJobStore(this.source, this.home);
  final RecordRepository source;
  final Directory home;
  final _clock = Stopwatch()..start();
  final _pendingFinishes = <String, ({LocalJob job, JobOutcome outcome})>{};
  Database? _db, _owner;
  String _pruneAfter = '';
  bool _failed = false;
  ({JobQueueAvailability reason, int atMs, int delayMs})? _recovery;
  bool get available =>
      schedule(const {}).availability == JobQueueAvailability.ready;
  bool get _waitingToRetry =>
      (_recovery?.atMs ?? 0) > _clock.elapsedMilliseconds;
  static const _jobsId = 0x4e584a42;
  static const _ownerId = 0x4e584a4f;
  static const _sqliteFiles = ['', '-wal', '-shm', '-journal'];

  static FileSystemEntityType _type(String path) =>
      FileSystemEntity.typeSync(path, followLinks: false);

  void _checkPaths(String jobs, String owner) {
    final sourcePath = p.join(home.path, 'records.sqlite');
    final seen = [
      for (final suffix in _sqliteFiles)
        if (_type('$sourcePath$suffix') == FileSystemEntityType.file)
          '$sourcePath$suffix',
    ];
    for (final path in [jobs, owner]) {
      for (final suffix in _sqliteFiles) {
        final candidate = '$path$suffix';
        final type = _type(candidate);
        if (type == FileSystemEntityType.notFound) continue;
        if (type != FileSystemEntityType.file) {
          throw const FormatException('Unsafe job database path');
        }
        for (final other in seen) {
          // Another SQLite connection may have removed a journal since stat.
          try {
            if (FileSystemEntity.identicalSync(candidate, other)) {
              throw const FormatException(
                'Job database files alias each other or originals',
              );
            }
          } on FileSystemException {
            if (_type(candidate) != FileSystemEntityType.notFound &&
                _type(other) != FileSystemEntityType.notFound) {
              rethrow;
            }
          }
        }
        seen.add(candidate);
      }
    }
  }

  static bool _needsInitialization(Database db, int expectedId) {
    final id = db.select('PRAGMA application_id').single.values.single;
    final version = db.userVersion;
    if (id == expectedId && version == 1) return false;
    if (id == 0 &&
        version == 0 &&
        db.select('SELECT 1 FROM sqlite_master LIMIT 1').isEmpty) {
      return true;
    }
    throw const FormatException('Unknown job database');
  }

  static bool _probeIdentity(
    String path,
    int expectedId, {
    bool deferRollback = false,
  }) {
    if (_type(path) != FileSystemEntityType.file) return false;
    try {
      _readIdentity(path, expectedId, OpenMode.readOnly);
    } on SqliteException catch (error) {
      if (deferRollback &&
          error.extendedResultCode == SqlExtendedError.SQLITE_READONLY_ROLLBACK) {
        return true;
      }
      rethrow;
    }
    return false;
  }

  static void _readIdentity(String path, int expectedId, OpenMode mode) {
    final db = sqlite3.open(path, mode: mode);
    try {
      _needsInitialization(db, expectedId);
    } finally {
      db.close();
    }
  }

  static ({int size, DateTime modified, DateTime changed}) _fileStamp(
    String path,
  ) {
    final type = _type(path);
    if (type == FileSystemEntityType.notFound) throw const _JobFilesChanged();
    if (type != FileSystemEntityType.file) {
      throw const FormatException('Unsafe job rollback path');
    }
    final info = FileStat.statSync(path);
    return (size: info.size, modified: info.modified, changed: info.changed);
  }

  static void _proveRollbackIdentity(String path, int expectedId) {
    final journalPath = '$path-journal';
    final mainStamp = _fileStamp(path);
    final journalStamp = _fileStamp(journalPath);
    final scratch = Directory.systemTemp.createTempSync('nx-job-rollback-');
    try {
      final copied = p.join(scratch.path, 'check.sqlite');
      File(path).copySync(copied);
      final journal = File(journalPath).copySync('$copied-journal');
      // This cache has no attached databases. Do not replay a journal whose
      // trailer could make SQLite access a super-journal outside the copy.
      // See readSuperJournal() in SQLite's pager.c.
      final reader = journal.openSync();
      try {
        const magic = [0xd9, 0xd5, 0x05, 0xf9, 0x20, 0xa1, 0x63, 0xd7];
        final size = reader.lengthSync();
        if (size < 16) throw const FormatException('Invalid job rollback journal');
        reader.setPositionSync(size - magic.length);
        final tail = reader.readSync(magic.length);
        if (tail.length != magic.length ||
            Iterable<int>.generate(
              magic.length,
            ).every((i) => tail[i] == magic[i])) {
          throw const FormatException('Unsupported job rollback journal trailer');
        }
      } finally {
        reader.closeSync();
      }
      // SQLite determines the committed identity by replaying the copy. The
      // live file header can already reflect an uncommitted version change.
      _readIdentity(copied, expectedId, OpenMode.readWrite);
      if (journal.existsSync()) {
        throw const FormatException('Job rollback journal was not replayed');
      }
      if (_fileStamp(path) != mainStamp ||
          _fileStamp(journalPath) != journalStamp) {
        throw const _JobFilesChanged();
      }
    } finally {
      scratch.deleteSync(recursive: true);
    }
  }

  static void _initializeIdentity(Database db, int appId) {
    db.execute('PRAGMA application_id=$appId');
    db.execute('PRAGMA user_version=1');
  }

  static JobQueueAvailability? _retryReason(SqliteException error) =>
      switch (error.resultCode) {
        SqlError.SQLITE_BUSY || SqlError.SQLITE_LOCKED =>
          JobQueueAvailability.busy,
        SqlError.SQLITE_FULL => JobQueueAvailability.spaceBlocked,
        _ => null,
      };

  void _deferRecovery(JobQueueAvailability reason) {
    final previous = _recovery;
    final delay = previous?.reason == reason
        ? (previous!.delayMs * 2).clamp(1000, 30000)
        : 1000;
    _recovery = (
      reason: reason,
      atMs: _clock.elapsedMilliseconds + delay,
      delayMs: delay,
    );
  }

  void _disable() {
    _failed = true;
    _recovery = null;
    _pendingFinishes.clear();
  }

  Database? _open() {
    if (_failed) return null;
    if (_db != null || _waitingToRetry) return _db;
    Database? db;
    try {
      final path = p.join(home.path, 'jobs.sqlite');
      final ownerPath = p.join(home.path, 'jobs-owner.sqlite');
      _checkPaths(path, ownerPath);
      final needsRollback = _probeIdentity(path, _jobsId, deferRollback: true);
      _probeIdentity(ownerPath, _ownerId);
      // SQLite's lock works between connections in the same process too;
      // POSIX file locks alone would not exclude another Dart isolate.
      final owner = _owner = sqlite3.open(ownerPath);
      owner.execute('PRAGMA busy_timeout=0');
      owner.execute('BEGIN IMMEDIATE');
      if (_needsInitialization(owner, _ownerId)) {
        _initializeIdentity(owner, _ownerId);
        owner.execute('COMMIT');
        owner.execute('BEGIN IMMEDIATE');
      }
      if (needsRollback) _proveRollbackIdentity(path, _jobsId);
      db = sqlite3.open(path);
      db.execute('PRAGMA cache_size=-512');
      db.execute('PRAGMA max_page_count=16384');
      db.execute('BEGIN IMMEDIATE');
      if (_needsInitialization(db, _jobsId)) {
        _initializeIdentity(db, _jobsId);
      }
      db.execute('''CREATE TABLE IF NOT EXISTS jobs (
        key TEXT PRIMARY KEY, kind TEXT NOT NULL, source_id TEXT NOT NULL,
        source_revision INTEGER NOT NULL, model_generation TEXT NOT NULL,
        state TEXT NOT NULL, attempt INTEGER NOT NULL, next_attempt_at INTEGER NOT NULL,
        lease_token TEXT NOT NULL, error_code TEXT)''');
      db.execute(
        'CREATE INDEX IF NOT EXISTS jobs_ready ON jobs(state,next_attempt_at,key)',
      );
      // A process death loses the lease, never the already committed source.
      db.execute(
        "UPDATE jobs SET state=CASE WHEN attempt<3 THEN 'pending' ELSE 'failed' END,lease_token='' WHERE state='running'",
      );
      db.execute('COMMIT');
      _recovery = null;
      return _db = db;
    } on SqliteException catch (error) {
      final reason = _retryReason(error);
      if (reason == null) {
        _disable();
      } else {
        _deferRecovery(reason);
      }
      return null;
    } on _JobFilesChanged {
      _deferRecovery(JobQueueAvailability.busy);
      return null;
    } on FileSystemException catch (error) {
      // POSIX ENOSPC and Windows ERROR_DISK_FULL from the temporary copy.
      if (error.osError?.errorCode == (Platform.isWindows ? 112 : 28)) {
        _deferRecovery(JobQueueAvailability.spaceBlocked);
      } else {
        _disable();
      }
      return null;
    } catch (_) {
      _disable();
      return null;
    } finally {
      if (_db == null) {
        try {
          db?.close();
        } finally {
          final owner = _owner;
          _owner = null;
          owner?.close();
        }
      }
    }
  }

  LocalJob _read(Row r) => LocalJob(
    key: r['key'] as String,
    kind: JobKind.values.byName(r['kind'] as String),
    sourceId: r['source_id'] as String,
    sourceRevision: r['source_revision'] as int,
    modelGeneration: r['model_generation'] as String,
    state: JobState.values.byName(r['state'] as String),
    attempt: r['attempt'] as int,
    nextAttemptAt: DateTime.fromMillisecondsSinceEpoch(
      r['next_attempt_at'] as int,
      isUtc: true,
    ),
    leaseToken: r['lease_token'] as String,
    errorCode: r['error_code'] as String?,
  );

  bool _needed(LocalJob job, String speech) {
    final r = source.get(job.sourceId);
    if (r == null || r.revision != job.sourceRevision) return false;
    if (job.kind == JobKind.transcription) {
      return job.modelGeneration == speech &&
          r.audio != null &&
          (r.transcription == 'pending' ||
              r.transcription == 'failed' ||
              r.transcription == 'running');
    }
    return job.modelGeneration == source.indexModelVersion &&
        r.body.isNotEmpty &&
        r.vectorRevision != r.revision;
  }

  // Reclaim completed and obsolete metadata, never a current failure marker
  // or a running lease. Only source identity/revision is read, not user bodies
  // or vectors. Each turn examines at most 256 rows and holds no transaction
  // while yielding to foreground storage requests.
  String _pruneBatch(Database db, String after, String? speech) {
    final rows = db.select(
      "SELECT key,kind,source_id,source_revision,model_generation,state FROM jobs WHERE key>? AND state!='running' ORDER BY key LIMIT 256",
      [after],
    );
    final generation = source.indexModelVersion;
    db.execute('SAVEPOINT prune_jobs');
    try {
      for (final row in rows) {
        final current = source.db.select(
          'SELECT revision FROM records WHERE id=?',
          [row['source_id']],
        );
        final obsolete =
            row['state'] == 'succeeded' ||
            current.isEmpty ||
            current.single['revision'] != row['source_revision'] ||
            (row['kind'] == 'embedding' &&
                row['model_generation'] != generation) ||
            (row['kind'] == 'transcription' &&
                speech != null &&
                row['model_generation'] != speech);
        if (obsolete) {
          db.execute("DELETE FROM jobs WHERE key=? AND state!='running'", [
            row['key'],
          ]);
        }
      }
      db.execute('RELEASE prune_jobs');
    } catch (_) {
      if (!db.autocommit) {
        db.execute('ROLLBACK TO prune_jobs');
        db.execute('RELEASE prune_jobs');
      }
      rethrow;
    }
    return rows.length < 256 ? '' : rows.last['key'] as String;
  }

  Future<void> _reclaimSpace(Database db, String? speech) async {
    var after = '';
    do {
      after = _pruneBatch(db, after, speech);
      await Future<void>.delayed(Duration.zero);
    } while (after.isNotEmpty);
  }

  Future<LocalJob?> claim(Set<JobKind> kinds, String speech) async {
    if (_waitingToRetry || kinds.isEmpty || speech.length > 256) return null;
    final db = _open();
    if (db == null) return null;
    final speechGeneration = kinds.contains(JobKind.transcription)
        ? speech
        : null;
    return _writeWithSpaceRecovery(db, speechGeneration, () {
      _flushFinishes(db);
      _pruneAfter = _pruneBatch(db, _pruneAfter, speechGeneration);
      return _claim(db, kinds, speech);
    });
  }

  Future<T?> _writeWithSpaceRecovery<T>(
    Database db,
    String? speech,
    FutureOr<T?> Function() write,
  ) async {
    for (var attempt = 0; attempt < 2; attempt++) {
      try {
        // Give obsolete queue rows one chance to make room before backing off.
        if (attempt != 0) await _reclaimSpace(db, speech);
        final result = await write();
        _recovery = null;
        return result;
      } on SqliteException catch (error) {
        final reason = _retryReason(error);
        if (reason == JobQueueAvailability.spaceBlocked) continue;
        if (reason != null) {
          _deferRecovery(reason);
          return null;
        }
      } catch (_) {}
      _disable();
      return null;
    }
    _deferRecovery(JobQueueAvailability.spaceBlocked);
    return null;
  }

  Future<LocalJob?> _claim(
    Database db,
    Set<JobKind> kinds,
    String speech,
  ) async {
    for (final kind in kinds) {
      var after = '';
      while (true) {
        final ready = db.select(
          "SELECT * FROM jobs WHERE state='pending' AND kind=? AND next_attempt_at<=? ORDER BY next_attempt_at,key LIMIT 32",
          [kind.name, DateTime.now().toUtc().millisecondsSinceEpoch],
        );
        for (final row in ready) {
          final job = _read(row);
          if (!_needed(job, speech)) {
            db.execute(
              "UPDATE jobs SET state='stale',lease_token='' WHERE key=?",
              [job.key],
            );
            continue;
          }
          final lease = const Uuid().v4();
          db.execute(
            "UPDATE jobs SET state='running',attempt=attempt+1,lease_token=? WHERE key=? AND state='pending'",
            [lease, job.key],
          );
          return _read(
            db.select('SELECT * FROM jobs WHERE key=?', [job.key]).single,
          );
        }
        if (ready.length < 32) {
          final batch = source.pendingJobSources(
            transcription: kind == JobKind.transcription,
            after: after,
          );
          if (batch.isEmpty) break;
          _enqueue(
            db,
            batch,
            kind,
            kind == JobKind.transcription ? speech : source.indexModelVersion,
          );
          after = batch.last.id;
        }
        // At most 32 source rows per turn; source mutations and foreground
        // requests can run between turns, without holding either transaction.
        await Future<void>.delayed(Duration.zero);
      }
    }
    return null;
  }

  void _enqueue(
    Database db,
    List<({String id, int revision})> batch,
    JobKind kind,
    String generation,
  ) {
    db.execute('SAVEPOINT enqueue_jobs');
    try {
      for (final record in batch) {
        final key = sha256
            .convert(
              utf8.encode(
                jsonEncode([kind.name, record.id, record.revision, generation]),
              ),
            )
            .toString();
        db.execute(
          "INSERT OR IGNORE INTO jobs VALUES (?,?,?,?,?,'pending',0,0,'',NULL)",
          [key, kind.name, record.id, record.revision, generation],
        );
      }
      db.execute('RELEASE enqueue_jobs');
    } catch (_) {
      if (!db.autocommit) {
        db.execute('ROLLBACK TO enqueue_jobs');
        db.execute('RELEASE enqueue_jobs');
      }
      rethrow;
    }
  }

  Future<void> finish(LocalJob job, JobOutcome outcome) async {
    final db = _open();
    if (db == null) return;
    // Keep the outcome for each unfinished lease until SQLite can accept it.
    _pendingFinishes.putIfAbsent(
      job.leaseToken,
      () => (job: job, outcome: outcome),
    );
    if (_waitingToRetry) return;
    await _writeWithSpaceRecovery(db, null, () {
      _flushFinishes(db);
      return true;
    });
  }

  void _flushFinishes(Database db) {
    while (_pendingFinishes.isNotEmpty) {
      final entry = _pendingFinishes.entries.first;
      _finish(db, entry.value.job, entry.value.outcome);
      _pendingFinishes.remove(entry.key);
    }
  }

  void _finish(Database db, LocalJob job, JobOutcome outcome) {
    final rows = db.select(
      "SELECT * FROM jobs WHERE key=? AND state='running' AND lease_token=?",
      [job.key, job.leaseToken],
    );
    if (rows.isEmpty) return;
    final actual = _read(rows.single);
    final r = source.get(actual.sourceId);
    var state = switch (outcome) {
      JobOutcome.succeeded => 'succeeded',
      JobOutcome.failedTransient => actual.attempt < 3 ? 'pending' : 'failed',
      JobOutcome.failedPermanent => 'failed',
      JobOutcome.stale => 'stale',
      JobOutcome.cancelled => 'cancelled',
      JobOutcome.deferred => 'pending',
    };
    // Transcription commit itself increments revision. Success is accepted
    // only when the source result exists; all other late leases are stale.
    final committed =
        r != null &&
        (actual.kind == JobKind.transcription
            ? r.transcription == 'done' &&
                  r.revision == actual.sourceRevision + 1
            : r.revision == actual.sourceRevision &&
                  r.vectorRevision == r.revision &&
                  actual.modelGeneration == source.indexModelVersion);
    if (committed) {
      state = 'succeeded';
    } else if (r == null ||
        r.revision != actual.sourceRevision ||
        outcome == JobOutcome.succeeded) {
      state = 'stale';
    }
    if (state == 'succeeded') {
      db.execute('DELETE FROM jobs WHERE key=? AND lease_token=?', [
        actual.key,
        actual.leaseToken,
      ]);
      return;
    }
    final delay = actual.attempt == 1 ? 1000 : 5000;
    final deferred = state == 'pending' && outcome == JobOutcome.deferred;
    db.execute(
      'UPDATE jobs SET state=?,attempt=?,next_attempt_at=?,lease_token=?,error_code=? WHERE key=? AND lease_token=?',
      [
        state,
        deferred ? actual.attempt - 1 : actual.attempt,
        deferred
            ? actual.nextAttemptAt.millisecondsSinceEpoch
            : DateTime.now().toUtc().millisecondsSinceEpoch + delay,
        '',
        deferred
            ? actual.errorCode
            : outcome == JobOutcome.failedTransient
            ? 'transient'
            : outcome == JobOutcome.failedPermanent
            ? 'permanent'
            : null,
        actual.key,
        actual.leaseToken,
      ],
    );
  }

  DateTime? nextAttempt(Set<JobKind> kinds) =>
      kinds.isEmpty ? null : schedule(kinds).nextAttempt;

  JobQueueSchedule schedule(Set<JobKind> kinds) {
    try {
      // Report an outstanding retry even once it's due. Only a claim should
      // consume that wakeup and reopen the database to discover new work.
      final db = _recovery == null ? _open() : null;
      final recovery = _recovery;
      if (recovery != null) {
        return (
          availability: recovery.reason,
          nextAttempt: kinds.isEmpty
              ? null
              : DateTime.now().toUtc().add(
                  Duration(
                    milliseconds: recovery.atMs - _clock.elapsedMilliseconds,
                  ),
                ),
        );
      }
      if (db == null) {
        return (availability: JobQueueAvailability.unavailable, nextAttempt: null);
      }
      if (kinds.isEmpty) {
        return (availability: JobQueueAvailability.ready, nextAttempt: null);
      }
      final row = db
          .select(
            "SELECT MIN(next_attempt_at) AS n FROM jobs WHERE state='pending' AND kind IN (${kinds.map((_) => '?').join(',')})",
            kinds.map((k) => k.name).toList(),
          )
          .single;
      final n = row['n'] as int?;
      return (
        availability: JobQueueAvailability.ready,
        nextAttempt: n == null
            ? null
            : DateTime.fromMillisecondsSinceEpoch(n, isUtc: true),
      );
    } catch (_) {
      return (availability: JobQueueAvailability.unavailable, nextAttempt: null);
    }
  }

  void close() {
    _disable();
    final db = _db;
    final owner = _owner;
    _db = null;
    _owner = null;
    try {
      db?.close();
    } finally {
      owner?.close();
    }
  }
}
