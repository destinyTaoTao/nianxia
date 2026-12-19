import 'dart:convert';
import 'dart:async';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';
import 'package:uuid/uuid.dart';

import '../domain/record.dart';
import '../domain/search_answer_evidence.dart';
import '../domain/search_fact_context.dart';
import '../domain/search_page.dart';
import '../domain/search_payment_evidence.dart';
import '../domain/search_price_ownership.dart';
import '../domain/search_value_binding.dart';
import '../domain/search_value_claim.dart';
import 'record_repository.dart';
import 'record_search_store.dart';
import 'search_index.dart';

typedef _Confirmation = ({String id, List<double> vector, int generation});

class _RankedQuery {
  _RankedQuery(
    this.id,
    this.identity,
    this.sourceVersion,
    this.generation,
    this.model,
  );
  final String id, identity, model;
  final Object sourceVersion;
  final int generation;
  final Stopwatch idle = Stopwatch()..start();
  bool cancelled = false,
      ready = false,
      semanticUsed = false,
      approximate = false;
  int total = 0;
  String? fallback;
  _Confirmation? confirmation;
}

/// Only IDs/scores/times survive candidate visitation. Source bodies, transcripts,
/// organization and vectors are never accumulated as an all-results collection.
class SearchPagingStore {
  SearchPagingStore(this.source, this.index, this.home) {
    // Project each source independently inside the storage worker. The SQLite
    // result never accumulates a page of full bodies before truncation.
    source.db.createFunction(
      functionName: 'nianxia_search_excerpt_v1',
      argumentCount: const AllowedArgumentCount(2),
      deterministic: true,
      function: (arguments) =>
          _excerpt(arguments[0] as String, arguments[1] as String),
    );
  }

  static String _excerpt(String body, String query) {
    final excerpt = RecordSearchStore.excerpt(body, query);
    final trimmed = body.trim();
    final newline = trimmed.indexOf('\n');
    final first = newline < 0 ? trimmed : trimmed.substring(0, newline);
    return jsonEncode([
      String.fromCharCodes(first.runes.take(120)),
      excerpt.text,
      excerpt.keyword,
    ]);
  }

  final RecordRepository source;
  final SearchIndex index;
  final Directory home;
  late final _root = Directory(p.join(home.path, 'search-pages'));
  static const _scratchFormat = 'nianxia-search-pages';
  static const _maxMarkerBytes = 1024;
  static const _invalidScratch = NotebookException(
    '查找暂不可用，暂存目录位置无效，请重试。原始资料未被更改。',
  );
  static const _rankBatchSize = 64;
  static const _confirmationRecordLimit = 10000;
  final Map<String, _RankedQuery> _queries = {};
  final Set<Completer<void>> _builders = {};
  final Set<String> _cancelledRequests = {};
  Database? _db;
  Future<void>? _opening;
  Directory? _work;
  String? _ownerMarker;
  FileStat? _ownerLockStamp;
  RandomAccessFile? _ownerLock;
  PreparedStatement? _insert;
  bool _closed = false;

  static String _insertRanksSql(int count) {
    // Query ID and mixed-query flag are shared by every row in this batch.
    final rows = List.filled(count, '(?1,?2,?,?,?)').join(',');
    return 'INSERT OR REPLACE INTO ranked VALUES $rows';
  }

  void _requireOpen() {
    if (_closed) throw const NotebookException('本地资料库已关闭。');
  }

  static FileSystemEntityType _type(String path) =>
      FileSystemEntity.typeSync(path, followLinks: false);

  bool get _validRoot =>
      _type(home.path) == FileSystemEntityType.directory &&
      _type(_root.path) == FileSystemEntityType.directory;

  bool _validWork(Directory work) =>
      _validRoot && _type(work.path) == FileSystemEntityType.directory;

  static String? _readMarker(Directory work) {
    final file = File(p.join(work.path, 'owner.json'));
    if (_type(file.path) != FileSystemEntityType.file) return null;
    final handle = file.openSync();
    try {
      return _readOwnerData(handle);
    } finally {
      handle.closeSync();
    }
  }

  static String? _readOwnerData(RandomAccessFile handle) {
    final bytes = handle.readSync(_maxMarkerBytes + 1);
    return bytes.length <= _maxMarkerBytes ? utf8.decode(bytes) : null;
  }

  bool _sameLock(Directory work) {
    final expected = _ownerLockStamp;
    final path = p.join(work.path, 'owner.lock');
    if (expected == null || _type(path) != FileSystemEntityType.file) {
      return false;
    }
    // Do not open a second handle to our own Unix process lock.
    final actual = FileStat.statSync(path);
    return actual.type == FileSystemEntityType.file &&
        actual.size == expected.size &&
        actual.modified == expected.modified &&
        actual.changed == expected.changed;
  }

  bool _ownsWork(Directory work) =>
      _ownerMarker != null &&
      _validWork(work) &&
      _sameLock(work) &&
      _readMarker(work) == _ownerMarker;

  bool _healthyScratch() {
    final work = _work;
    try {
      return work != null &&
          _ownsWork(work) &&
          _type(p.join(work.path, 'ranks.sqlite')) == FileSystemEntityType.file;
    } on FileSystemException {
      return false;
    } on FormatException {
      return false;
    }
  }

  void _requireScratch() {
    _requireOpen();
    if (_opening != null || !_healthyScratch()) throw _invalidScratch;
  }

  Future<void>? _pendingScratch() {
    _requireOpen();
    final opening = _opening;
    if (opening != null) return opening;
    if (_db != null && _healthyScratch()) return null;
    return _opening = _repairScratch().whenComplete(() => _opening = null);
  }

  Future<void> _repairScratch() async {
    if (_db != null) {
      for (final query in _queries.values) {
        query.cancelled = true;
      }
      await Future.wait(_builders.map((builder) => builder.future));
      _requireOpen();
      _closeScratch();
    }
    await _createScratch();
  }

  void _reap(Directory entry) {
    try {
      if (!_validWork(entry) ||
          !p.basename(entry.path).startsWith('session-')) {
        return;
      }
      final marker = _readMarker(entry);
      if (marker == null) return;
      final data = jsonDecode(marker);
      if (data is! Map ||
          data['format'] != _scratchFormat ||
          data['version'] != 1 ||
          data['pid'] is! int ||
          (data['pid'] as int) <= 0 ||
          data['pid'] == pid) {
        return;
      }
      final owner = File(p.join(entry.path, 'owner.lock'));
      if (_type(owner.path) != FileSystemEntityType.file) return;
      final lock = owner.openSync(mode: FileMode.append);
      try {
        lock.lockSync(FileLock.exclusive);
        lock.setPositionSync(0);
        final token = data['owner'];
        final hasProof = data.containsKey('owner')
            ? token is String &&
                  token.isNotEmpty &&
                  _readOwnerData(lock) == marker
            : lock.lengthSync() == 0;
        if (hasProof && _validWork(entry) && _readMarker(entry) == marker) {
          entry.deleteSync(recursive: true);
        }
      } finally {
        lock.closeSync();
      }
    } on FileSystemException {
      // Another owner or a stale path leaves this candidate untouched.
    } on FormatException {
      // An unrecognized marker stays on disk.
    }
  }

  Future<void> _createScratch() async {
    _requireOpen();
    if (_type(home.path) != FileSystemEntityType.directory) {
      throw _invalidScratch;
    }
    if (_type(_root.path) == FileSystemEntityType.notFound) _root.createSync();
    if (!_validRoot) throw _invalidScratch;
    // Only identified owners of the current format can be removed.
    await for (final entry in _root.list(followLinks: false).take(16)) {
      _requireOpen();
      if (!_validRoot) throw _invalidScratch;
      if (entry is Directory) _reap(entry);
    }
    _requireOpen();
    if (!_validRoot) throw _invalidScratch;
    final work = _root.createTempSync('session-');
    _work = work;
    Database? opening;
    try {
      final lockPath = p.join(work.path, 'owner.lock');
      final lock = File(lockPath).openSync(mode: FileMode.write);
      _ownerLock = lock;
      lock.lockSync(FileLock.exclusive);
      final marker = jsonEncode({
        'format': _scratchFormat,
        'version': 1,
        'pid': pid,
        'owner': const Uuid().v4(),
      });
      lock.writeStringSync(marker);
      lock.flushSync();
      _ownerLockStamp = FileStat.statSync(lockPath);
      File(p.join(work.path, 'owner.json'))
          .writeAsStringSync(marker, flush: true);
      _ownerMarker = marker;
      if (!_ownsWork(work)) throw _invalidScratch;
      final db = sqlite3.open(p.join(work.path, 'ranks.sqlite'));
      opening = db;
      db.execute('PRAGMA cache_size=-2048');
      // Keep statement rollback available for a full disk or other write error.
      db.execute('PRAGMA journal_mode=MEMORY');
      db.execute('PRAGMA synchronous=OFF');
      final size = db.select('PRAGMA page_size').first.values.first as int;
      db.execute('PRAGMA max_page_count=${256 * 1024 * 1024 ~/ size}');
      db.execute('''
        CREATE TABLE ranked(
          query_id TEXT NOT NULL, mixed INTEGER NOT NULL, id TEXT NOT NULL,
          score_key REAL NOT NULL, time_key INTEGER NOT NULL,
          PRIMARY KEY(query_id,score_key,time_key,id)
        ) WITHOUT ROWID;
        CREATE UNIQUE INDEX ranked_mixed_id ON ranked(query_id,id) WHERE mixed=1;
      ''');
      _insert = db.prepare(_insertRanksSql(_rankBatchSize));
      _db = db;
    } catch (_) {
      try {
        opening?.close();
      } finally {
        // No await follows createTemp before the marker is published.
        _releaseScratch(incomplete: _ownerMarker == null);
      }
      rethrow;
    }
  }

  void _releaseScratch({bool incomplete = false}) {
    final lock = _ownerLock;
    final work = _work;
    try {
      if (Platform.isWindows) lock?.closeSync();
      if (work != null && (incomplete ? _validWork(work) : _ownsWork(work))) {
        work.deleteSync(recursive: true);
      }
    } catch (_) {
      /* Identified leftovers only. */
    } finally {
      try {
        if (!Platform.isWindows) lock?.closeSync();
      } catch (_) {
        /* A later process can retry disposing of the directory. */
      }
      _ownerLock = null;
      _ownerLockStamp = null;
      _work = null;
      _ownerMarker = null;
    }
  }

  void cancel(String id) {
    final query = _queries[id];
    if (query != null) {
      query.cancelled = true;
    } else {
      _cancelledRequests.add(id);
      if (_cancelledRequests.length > 256) {
        _cancelledRequests.remove(_cancelledRequests.first);
      }
    }
  }

  void _drop(String id) {
    _queries.remove(id)?.cancelled = true;
    _db?.execute('DELETE FROM ranked WHERE query_id=?', [id]);
  }

  bool _invalid(_RankedQuery query) =>
      _closed ||
      query.cancelled ||
      query.sourceVersion != source.searchSourceVersion;

  static NotebookException _sqliteFailure(SqliteException error) =>
      NotebookException(
        error.resultCode == 13
            ? '查找临时空间不足，请缩小范围或释放空间后重试。原始资料未被更改。'
            : '查找暂不可用，请重试。原始资料未被更改。',
      );

  Set<String> _withAnswerEvidence(
    Map<String, double?> scores,
    bool Function(String, double?) permits,
  ) {
    if (scores.isEmpty) return const {};
    final ids = scores.keys.toList();
    final rows = source.db.select(
      'SELECT id,body FROM records WHERE id IN (${List.filled(ids.length, '?').join(',')})',
      ids,
    );
    return {
      for (final row in rows)
        if (permits(row['body'] as String, scores[row['id']]))
          row['id'] as String,
    };
  }

  static bool Function(String, double?)? _answerEvidence(String normalized) {
    final shape = SearchAnswerEvidence.forQuery(normalized);
    final binding = SearchValueBinding.forQuery(normalized);
    final claim = SearchValueClaim.forQuery(normalized);
    final price = SearchPriceOwnership.forQuery(normalized);
    final payment = SearchPaymentEvidence.forQuery(normalized);
    final asksValue =
        shape != null ||
        binding != null ||
        claim != null ||
        price != null ||
        payment != null;
    final context = SearchFactContext.forQuery(
      normalized,
      asksValue: asksValue,
    );
    if (!asksValue && context == null) return null;
    return (body, score) =>
        (score == null || context == null || context.permits(body, score)) &&
        (shape == null || shape.hasValue(body, question: normalized)) &&
        (binding == null || binding.permits(body)) &&
        (claim == null || claim.permits(body)) &&
        (payment == null || payment.permits(body)) &&
        (price == null || price.permits(body));
  }

  Future<SearchPage> page(
    SearchQuery query, {
    required String requestId,
    SearchCursor? after,
    List<double>? vector,
    String? model,
    String? fallback,
    bool semanticRequested = false,
    int limit = 40,
    bool collectConfirmation = false,
    bool confirmEmpty = false,
  }) async {
    try {
      return await _page(
        query,
        requestId: requestId,
        after: after,
        vector: vector,
        model: model,
        fallback: fallback,
        semanticRequested: semanticRequested,
        limit: limit,
        collectConfirmation: collectConfirmation,
        confirmEmpty: confirmEmpty,
      );
    } on SqliteException catch (error) {
      throw _sqliteFailure(error);
    } on FileSystemException {
      throw const NotebookException('查找暂不可用，请检查可用空间后重试。原始资料未被更改。');
    }
  }

  Future<SearchPage> _page(
    SearchQuery query, {
    required String requestId,
    SearchCursor? after,
    List<double>? vector,
    String? model,
    String? fallback,
    bool semanticRequested = false,
    int limit = 40,
    required bool collectConfirmation,
    required bool confirmEmpty,
  }) async {
    _requireOpen();
    if (limit < 1 || limit > 40) throw const NotebookException('查找分页大小无效。');
    final normalized = RecordSearchStore.normalize(query.text);
    if (normalized.isEmpty) return SearchPage([]);
    final evidence =
        after == null &&
            vector != null &&
            query.matchMode == SearchMatchMode.standard
        ? _answerEvidence(normalized)
        : null;
    for (
      var opening = _pendingScratch();
      opening != null;
      opening = _pendingScratch()
    ) {
      await opening;
    }
    for (final old in _queries.values.toList()) {
      if (old.idle.elapsed > const Duration(minutes: 5) || old.cancelled) {
        _drop(old.id);
      }
    }
    _RankedQuery? state;
    if (confirmEmpty) {
      state = _queries[requestId];
      if (state == null ||
          state.identity != query.identity ||
          _invalid(state)) {
        return SearchPage([], reset: true);
      }
      final pending = state.confirmation;
      if (vector != null && pending != null) {
        state.confirmation = null;
        final active = state;
        bool current() =>
            !_invalid(active) &&
            pending.generation == index.sourceUpdateGeneration;
        final winner = await RecordSearchStore(source).confirmCandidate(
          query,
          pending.id,
          pending.vector,
          vector,
          current: current,
        );
        if (!current()) return SearchPage([], reset: true);
        if (winner != null &&
            (evidence == null ||
                _withAnswerEvidence({
                  pending.id: winner.score,
                }, evidence).isNotEmpty)) {
          _requireScratch();
          _db!.execute(_insertRanksSql(1), [
            state.id,
            1,
            pending.id,
            -winner.score,
            -winner.createdAt,
          ]);
          state.total = 1;
        }
      }
    } else if (after != null) {
      state = _queries[after.queryId];
      if (state == null ||
          !state.ready ||
          state.identity != query.identity ||
          _invalid(state) ||
          after.generation != state.generation ||
          after.model != state.model ||
          !after.score.isFinite ||
          after.id.length > 36 ||
          after.createdAt < -8640000000000000000 ||
          after.createdAt > 8640000000000000000) {
        if (state != null) _drop(state.id);
        return SearchPage([], reset: true);
      }
    } else {
      while (_queries.length >= 2) {
        _drop(_queries.keys.first);
      }
      while (_builders.length >= 2) {
        await Future.any(_builders.map((builder) => builder.future));
        for (
          var opening = _pendingScratch();
          opening != null;
          opening = _pendingScratch()
        ) {
          await opening;
        }
      }
      if (_closed || _cancelledRequests.remove(requestId)) {
        throw const NotebookException('查找已取消。');
      }
      // Recheck the context bound after yielding for a builder slot.
      while (_queries.length >= 2) {
        _drop(_queries.keys.first);
      }
      state = _RankedQuery(
        requestId,
        query.identity,
        source.searchSourceVersion,
        source.contentGeneration,
        source.indexModelVersion,
      );
      if (_opening != null) throw const NotebookException('查找已取消。');
      _queries[state.id] = state;
      final active = state;
      final completion = Completer<void>();
      _builders.add(completion);
      final updateGeneration = index.sourceUpdateGeneration;
      String? candidate;
      var candidateScore = 0.0;
      void consider(String id, int _, double score) {
        if (score > candidateScore) {
          candidate = id;
          candidateScore = score;
        }
      }

      // Keyword-only ranks have a fixed score. An unchanged source emits the
      // same key on a retry. Mixed queries can replace a score for the same ID.
      final bindings = <Object>[active.id, vector == null ? 0 : 1];
      bool isSemantic(int at) =>
          (bindings[at + 1] as double) > -RecordSearchStore.keywordScore;
      void flush() {
        if (bindings.length == 2) return;
        try {
          if (evidence != null) {
            final supporting = _withAnswerEvidence({
              for (var i = 2; i < bindings.length; i += 3)
                if (isSemantic(i))
                  bindings[i] as String: -(bindings[i + 1] as double),
            }, evidence);
            // Work backwards so each remaining row keeps its rank and cursor.
            for (var i = bindings.length - 3; i >= 2; i -= 3) {
              if (isSemantic(i) && !supporting.contains(bindings[i])) {
                bindings.removeRange(i, i + 3);
              }
            }
          }
          final count = (bindings.length - 2) ~/ 3;
          if (count == 0) return;
          if (count == _rankBatchSize) {
            _insert!.execute(bindings);
          } else {
            _db!.execute(_insertRanksSql(count), bindings);
          }
        } on SqliteException catch (error) {
          // Neither a source read failure nor a scratch write failure means
          // the search sidecar is corrupt.
          throw _sqliteFailure(error);
        }
        bindings.removeRange(2, bindings.length);
      }

      void record(String id, int createdAt, double score) {
        if (active.cancelled || _closed) {
          throw const NotebookException('查找已取消。');
        }
        bindings.add(id);
        bindings.add(-score);
        bindings.add(-createdAt);
        if (bindings.length == 2 + 3 * _rankBatchSize) flush();
      }

      try {
        final result = await index.search(
          normalized,
          query.from,
          query.to,
          vector,
          model ?? state.model,
          fallback,
          semanticRequested,
          matchMode: query.matchMode,
          onRank: record,
          onConfirmationCandidate:
              collectConfirmation && query.matchMode == SearchMatchMode.standard
              ? consider
              : null,
          summariesOnly: true,
          cancelled: () => active.cancelled || _closed,
        );
        for (final hit in result) {
          record(
            hit.record.id,
            hit.record.createdAt.microsecondsSinceEpoch,
            hit.score,
          );
        }
        if (_invalid(active)) {
          final stopped = active.cancelled || _closed;
          _drop(active.id);
          if (stopped) throw const NotebookException('查找已取消。');
          return SearchPage([], reset: true);
        }
        _requireScratch();
        flush();
        state.ready = true;
        state.semanticUsed = result.semanticUsed;
        state.approximate = result.semanticApproximate;
        state.fallback = result.fallbackReason;
        state.total =
            _db!.select('SELECT count(*) n FROM ranked WHERE query_id=?', [
                  state.id,
                ]).single['n']
                as int;
        final nominated = candidate;
        if (state.total == 0 &&
            state.fallback == null &&
            vector != null &&
            nominated != null &&
            updateGeneration == index.sourceUpdateGeneration &&
            (evidence == null ||
                // The alternate encoding determines the score, if confirmed.
                _withAnswerEvidence({nominated: null}, evidence).isNotEmpty) &&
            source.db
                .select(
                  'SELECT 1 FROM records LIMIT 1 OFFSET $_confirmationRecordLimit',
                )
                .isEmpty) {
          state.confirmation = (
            id: nominated,
            vector: vector,
            generation: updateGeneration,
          );
        }
      } catch (_) {
        _drop(active.id);
        rethrow;
      } finally {
        _builders.remove(completion);
        completion.complete();
        _cancelledRequests.remove(active.id);
      }
    }
    if (state.cancelled) throw const NotebookException('查找已取消。');
    state.idle.reset();
    final rows = _db!.select(
      "SELECT id,score_key,time_key FROM ranked WHERE query_id=? ${after == null ? '' : 'AND (score_key,time_key,id)>(?,?,?)'} ORDER BY score_key,time_key,id LIMIT ?",
      [
        state.id,
        if (after != null) ...[-after.score, -after.createdAt, after.id],
        limit + 1,
      ],
    );
    final selected = rows.take(limit).toList();
    final byId = <String, SearchHitSummary>{};
    if (selected.isNotEmpty) {
      final records = source.db.select(
        '''SELECT r.id,nianxia_search_excerpt_v1(r.body,?) AS excerpt,
        r.created_at,r.timezone,r.offset_minutes,r.parent_id,r.audio IS NOT NULL AS has_audio,r.duration_ms,
        parent.id AS parent_exists,substr(trim(parent.body),1,120) AS parent_title
        FROM records r LEFT JOIN records parent ON parent.id=r.parent_id
        WHERE r.id IN (${List.filled(selected.length, '?').join(',')})''',
        [normalized, ...selected.map((r) => r['id'])],
      );
      for (final row in records) {
        final excerpt = jsonDecode(row['excerpt'] as String) as List<dynamic>;
        final parentTitle = (row['parent_title'] as String?)
            ?.trim()
            .split('\n')
            .first;
        byId[row['id'] as String] = SearchHitSummary(
          id: row['id'] as String,
          title: excerpt[0] as String,
          snippet: excerpt[1] as String,
          createdAt: DateTime.parse(row['created_at'] as String).toUtc(),
          timezone: row['timezone'] as String,
          offsetMinutes: row['offset_minutes'] as int,
          parentId: row['parent_id'] as String?,
          parentTitle: row['parent_exists'] == null
              ? null
              : parentTitle == null || parentTitle.isEmpty
              ? '语音记录'
              : parentTitle,
          hasAudio: row['has_audio'] == 1,
          durationMs: row['duration_ms'] as int,
          kind: excerpt[2] == true ? MatchKind.keyword : MatchKind.semantic,
        );
      }
    }
    if (_invalid(state)) {
      _drop(state.id);
      return SearchPage([], reset: true);
    }
    final entries = selected
        .map((r) => byId[r['id']])
        .whereType<SearchHitSummary>()
        .toList();
    final tail = selected.lastOrNull;
    final next = rows.length > limit && tail != null
        ? SearchCursor(
            queryId: state.id,
            score: -(tail['score_key'] as num).toDouble(),
            createdAt: -(tail['time_key'] as int),
            id: tail['id'] as String,
            generation: state.generation,
            model: state.model,
          )
        : null;
    return SearchPage(
      entries,
      next: next,
      semanticUsed: state.semanticUsed,
      semanticApproximate: state.approximate,
      fallbackReason: state.fallback,
      knownTotal: state.total,
      canConfirmEmpty: state.confirmation != null,
    );
  }

  void close() {
    _closed = true;
    for (final state in _queries.values) {
      state.cancelled = true;
    }
    _closeScratch();
  }

  void _closeScratch() {
    _queries.clear();
    try {
      _insert?.close();
    } finally {
      _insert = null;
      try {
        _db?.close();
      } finally {
        _db = null;
        _releaseScratch();
      }
    }
  }
}
