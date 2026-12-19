import 'dart:collection';
import 'dart:math' as math;
import 'dart:typed_data';

import '../domain/record.dart';
import '../domain/search_identity.dart';
import '../domain/search_page.dart';
import '../domain/search_text.dart';
import '../domain/semantic_vector.dart';
import 'derived_store.dart';
import 'record_repository.dart';

typedef SearchRankVisitor = void Function(
  String id,
  int createdAt,
  double score,
);

typedef _SemanticRank = ({
  String id,
  int createdAt,
  double score,
  SearchHit? hit,
});
typedef _LegacyRank = ({Record record, double score});

/// Bounds semantic ranking and holds only keys when a page will read excerpts.
class SemanticRanks {
  SemanticRanks(
    this.query,
    this.limit,
    this.visitor, {
    this.preserveTiedOrder = false,
    required SearchMatchMode matchMode,
  }) : reference = visitor != null && matchMode == SearchMatchMode.standard
           ? SearchIdentity.forReferenceQuery(query)
           : null;

  // Conflicting receipts must not evict the requested one from a bounded
  // heap. Literal ranks bypass this heap. Related and legacy searches are
  // deliberately unchanged.
  final SearchIdentity? reference;
  final String query;
  final int? limit;
  final SearchRankVisitor? visitor;
  final bool preserveTiedOrder;
  final _ranks = SplayTreeSet<_SemanticRank>(_compare);
  final _legacyRanks = <_LegacyRank>[];

  static int _compare(_SemanticRank a, _SemanticRank b) {
    final score = b.score.compareTo(a.score);
    if (score != 0) return score;
    final date = b.createdAt.compareTo(a.createdAt);
    return date == 0 ? a.id.compareTo(b.id) : date;
  }

  static int _compareLegacy(_LegacyRank a, _LegacyRank b) =>
      RecordSearchStore._compareLegacyRank(
        a.score,
        a.record.createdAt,
        b.score,
        b.record.createdAt,
      );

  void add(Record record, double score, {String? folded}) {
    final max = limit;
    if (max == 0 || reference?.permits(record.body) == false) return;
    if (preserveTiedOrder) {
      // Unfiltered full-record search has a frozen order for ANN ties.
      final candidate = (record: record, score: score);
      if (max == null) {
        _legacyRanks.add((record: record.withoutVector, score: score));
      } else if (_legacyRanks.length < max ||
          _compareLegacy(candidate, _legacyRanks.last) < 0) {
        if (_legacyRanks.length == max) _legacyRanks.removeLast();
        _legacyRanks.add((record: record.withoutVector, score: score));
        _legacyRanks.sort(_compareLegacy);
      }
      return;
    }
    SearchHit hit() => SearchHit(
      record.withoutVector,
      RecordSearchStore._semanticSnippet(record.body, query, folded),
      score,
    );
    _addKey(
      record.id,
      record.createdAt.microsecondsSinceEpoch,
      score,
      visitor == null ? hit : null,
    );
  }

  void addKey(String id, int createdAt, double score, {required String? body}) {
    assert(visitor != null && !preserveTiedOrder);
    if (body != null && reference?.permits(body) == false) return;
    _addKey(id, createdAt, score, null);
  }

  void _addKey(
    String id,
    int createdAt,
    double score,
    SearchHit Function()? hit,
  ) {
    final max = limit;
    if (max == 0) return;
    final key = (id: id, createdAt: createdAt, score: score, hit: null);
    if (max != null &&
        _ranks.length >= max &&
        _compare(key, _ranks.last) >= 0) {
      return;
    }
    _ranks.add((id: id, createdAt: createdAt, score: score, hit: hit?.call()));
    if (max != null && _ranks.length > max) _ranks.remove(_ranks.last);
  }

  void clear() {
    _ranks.clear();
    _legacyRanks.clear();
  }

  void appendTo(List<SearchHit> hits) {
    if (preserveTiedOrder) {
      for (final rank in _legacyRanks) {
        hits.add(
          SearchHit(
            rank.record,
            RecordSearchStore._semanticSnippet(rank.record.body, query),
            rank.score,
          ),
        );
      }
      return;
    }
    final emit = visitor;
    if (emit == null) {
      hits.addAll(_ranks.map((rank) => rank.hit!));
    } else {
      for (final rank in _ranks) {
        emit(rank.id, rank.createdAt, rank.score);
      }
    }
  }
}

class RecordSearchStore {
  RecordSearchStore(this.repository);
  final RecordRepository repository;
  static const keywordScore = 2.0;
  static const confirmationCandidateFloor = 0.52;
  static const _confirmationScoreFloor = 0.63;
  static const _confirmationMargin = 0.03;

  /// Verify both encodings over the same raw vectors. An ANN shortlist can
  /// nominate a candidate but cannot prove that a close runner-up is absent.
  Future<({int createdAt, double score})?> confirmCandidate(
    SearchQuery query,
    String candidateId,
    List<double> original,
    List<double> alternate, {
    required bool Function() current,
  }) async {
    if (original.length != alternate.length) return null;
    final prompted = Float64List.fromList(original);
    final plain = Float64List.fromList(alternate);
    final workspace = Float64List(prompted.length);
    final from = query.from, to = query.to;
    final start = from == null ? null : searchDayKey(from);
    final end = to == null ? null : searchDayKey(to);
    var otherPrompted = -1.0, otherPlain = -1.0;
    double? candidatePrompted;
    ({int createdAt, double score})? candidate;
    String? after;
    while (current()) {
      final rows = repository.searchVectorPage(after, prompted.length);
      if (rows.isEmpty) break;
      for (final row in rows) {
        DateTime? created;
        if (start != null || end != null) {
          created = DateTime.parse(row['created_at'] as String);
          final recorded = created.toUtc().add(
            Duration(minutes: row['offset_minutes'] as int),
          );
          final day = searchDayKey(recorded);
          if (start != null && day < start || end != null && day > end) {
            continue;
          }
        }
        final payload = row['vector_payload'];
        final score = storedCosine(payload, prompted, workspace);
        if (score == null) continue;
        // Finding a normal match in the raw source makes the ANN empty result
        // insufficient evidence to promote a below-threshold candidate.
        if (score >= SearchMatchMode.standard.minimumCosine) return null;
        final plainScore = storedCosine(
          payload,
          plain,
          workspace,
        )!.clamp(-1.0, 1.0);
        if (row['id'] == candidateId) {
          created ??= DateTime.parse(row['created_at'] as String);
          candidatePrompted = score;
          candidate = (
            createdAt: created.microsecondsSinceEpoch,
            score: plainScore,
          );
        } else {
          otherPrompted = math.max(otherPrompted, score);
          otherPlain = math.max(otherPlain, plainScore);
        }
      }
      after = rows.last['id'] as String;
      await Future<void>.delayed(Duration.zero);
    }
    if (!current() ||
        candidatePrompted == null ||
        candidate == null ||
        candidatePrompted < confirmationCandidateFloor ||
        candidatePrompted <= otherPrompted ||
        candidate.score < _confirmationScoreFloor ||
        candidate.score - otherPlain < _confirmationMargin) {
      return null;
    }
    return candidate;
  }

  static double? storedCosine(
    Object? payload,
    Float64List query,
    Float64List workspace,
  ) {
    final dimension = query.length;
    if (payload is! Uint8List ||
        dimension == 0 ||
        dimension > DerivedCodec.maxDimensions ||
        payload.length != dimension * 4) {
      return null;
    }
    // The little-endian aligned view is consumed synchronously and never
    // mutated. The owned decoder handles other alignments and host byte order.
    final stored =
        Endian.host == Endian.little && payload.offsetInBytes % 4 == 0
        ? payload.buffer.asFloat32List(payload.offsetInBytes, dimension)
        : DerivedCodec.vector(payload, dimension);
    if (stored == null) return null;
    assert(workspace.length == dimension);
    // IEEE-754 Float32 magnitude bits are ordered once the sign is removed.
    // The maximum therefore detects both all-zero and any nonfinite component.
    // Both views use host byte order, including the decoded fallback.
    final words = stored.buffer.asUint32List(stored.offsetInBytes, dimension);
    var maxMagnitude = 0;
    var largestIndex = 0;
    for (var i = 0; i < dimension; i++) {
      final magnitude = words[i] & 0x7fffffff;
      if (magnitude > maxMagnitude) {
        maxMagnitude = magnitude;
        largestIndex = i;
      }
    }
    if (maxMagnitude == 0 || maxMagnitude >= 0x7f800000) return null;
    final scale = stored[largestIndex].abs();
    // Preserve unitVector's operation order. Keeping this loop on typed
    // buffers avoids generic list access and a normalized allocation per row.
    var squared = 0.0;
    for (var i = 0; i < dimension; i++) {
      final scaled = stored[i] / scale;
      workspace[i] = scaled;
      squared += scaled * scaled;
    }
    final norm = math.sqrt(squared);
    var dot = 0.0;
    for (var i = 0; i < dimension; i++) {
      dot += (workspace[i] / norm) * query[i];
    }
    return dot;
  }

  static String normalize(String text) => foldSearchText(text).trim();

  /// A literal occurrence of these characters survives case and width folding.
  /// A literal miss must still be checked against the folded body.
  static bool canVerifyKeywordLiterally(String query) {
    for (final unit in query.codeUnits) {
      final stableAscii = unit <= 0x7f && (unit < 0x41 || unit > 0x5a);
      final han = unit >= 0x4e00 && unit <= 0x9fff;
      if (!stableAscii && !han) return false;
    }
    return true;
  }

  static int compareHits(SearchHit a, SearchHit b) {
    final precedence = compareLegacyHits(a, b);
    return precedence == 0 ? a.record.id.compareTo(b.record.id) : precedence;
  }

  static int compareLegacyHits(SearchHit a, SearchHit b) => _compareLegacyRank(
    a.score,
    a.record.createdAt,
    b.score,
    b.record.createdAt,
  );

  static int _compareLegacyRank(
    double aScore,
    DateTime aDate,
    double bScore,
    DateTime bDate,
  ) => aScore != bScore ? bScore.compareTo(aScore) : bDate.compareTo(aDate);

  // Keep the source whitespace so the match is relative to the raw body.
  // The pinned Dart case mapping preserves UTF-16 length. Map the offset
  // explicitly if a future runtime expands or contracts individual runes.
  static int keywordOffset(String body, String normalizedQuery) {
    final folded = foldSearchText(body);
    return _sourceOffset(body, folded, folded.indexOf(normalizedQuery));
  }

  static int _sourceOffset(String body, String folded, int match) {
    if (match <= 0 || body.length == folded.length) return match;
    var foldedOffset = 0;
    var sourceOffset = 0;
    for (final rune in body.runes) {
      foldedOffset += String.fromCharCode(foldSearchCodePoint(rune))
          .toLowerCase()
          .length;
      if (foldedOffset > match) return sourceOffset;
      sourceOffset += rune > 0xffff ? 2 : 1;
    }
    return -1;
  }

  static final _clueRuns = RegExp(r'\p{Script=Han}+|[a-z0-9_]+', unicode: true);
  static const _maxClueProbes = 48;
  static const _maxHanClueLength = 12;

  // Pack four UTF-16 units without slicing the source for each candidate.
  static int _hanSeed(String text, int start) =>
      (text.codeUnitAt(start) << 48) |
      (text.codeUnitAt(start + 1) << 32) |
      (text.codeUnitAt(start + 2) << 16) |
      text.codeUnitAt(start + 3);

  static bool _identifierUnit(int unit) =>
      unit >= 97 && unit <= 122 || unit >= 48 && unit <= 57 || unit == 95;

  // The query runs consist only of complete Han scalars.
  static int _hanWidth(String query, int at) {
    final unit = query.codeUnitAt(at);
    return unit >= 0xd800 && unit <= 0xdbff ? 2 : 1;
  }

  static int _clueOffset(String body, String query) {
    final identifiers = <String>{};
    final initials = <int>{};
    final seeds = <int, List<({int start, int units, int characters})>>{};
    var count = 0;
    for (final run in _clueRuns.allMatches(query)) {
      if (count == _maxClueProbes) break;
      final first = query.codeUnitAt(run.start);
      final length = run.end - run.start;
      if (length < 4) continue;
      if (first < 128) {
        if ((first == 95 || first >= 97 && first <= 122) &&
            length <= 64 &&
            identifiers.add(query.substring(run.start, run.end))) {
          count++;
        }
        continue;
      }
      for (
        var start = run.start;
        start + 4 <= run.end && count < _maxClueProbes;
        start += _hanWidth(query, start)
      ) {
        var end = start;
        var characters = 0;
        while (end < run.end && characters < _maxHanClueLength) {
          end += _hanWidth(query, end);
          characters++;
        }
        if (characters < 4) break;
        final key = _hanSeed(query, start);
        initials.add(query.codeUnitAt(start));
        (seeds[key] ??= []).add((
          start: start,
          units: end - start,
          characters: characters,
        ));
        count++;
      }
    }
    if (count == 0) return -1;

    var best = -1;
    var bestLength = 0;
    for (var at = 0; at < body.length; at++) {
      if (identifiers.isEmpty &&
          (seeds.isEmpty || bestLength >= _maxHanClueLength)) {
        break;
      }
      final unit = body.codeUnitAt(at);
      if (identifiers.isNotEmpty && _identifierUnit(unit)) {
        var end = at + 1;
        while (end < body.length && _identifierUnit(body.codeUnitAt(end))) {
          end++;
        }
        final length = end - at;
        if (length >= 4 &&
            length > bestLength &&
            length <= 64 &&
            identifiers.remove(body.substring(at, end))) {
          best = at;
          bestLength = length;
        }
        at = end - 1;
        continue;
      }
      if (bestLength >= _maxHanClueLength ||
          !initials.contains(unit) ||
          at + 4 > body.length) {
        continue;
      }
      final seed = _hanSeed(body, at);
      final clues = seeds[seed];
      if (clues == null) continue;
      for (var i = clues.length - 1; i >= 0; i--) {
        final clue = clues[i];
        if (clue.characters <= bestLength) {
          clues.removeAt(i);
          continue;
        }
        final bound = math.min(clue.units, body.length - at);
        var span = 4;
        while (span < bound &&
            body.codeUnitAt(at + span) == query.codeUnitAt(clue.start + span)) {
          span++;
        }
        var characters = span;
        if (clue.characters != clue.units) {
          characters = 0;
          var offset = 0;
          while (offset < span) {
            offset += _hanWidth(query, clue.start + offset);
            if (offset <= span) characters++;
          }
        }
        if (characters >= 4 && characters > bestLength) {
          best = at;
          bestLength = characters;
        }
        // Later copies of this clue can only tie once its full length matched.
        if (span == clue.units) clues.removeAt(i);
      }
      if (clues.isEmpty) seeds.remove(seed);
    }
    return best;
  }

  static ({String text, bool keyword}) excerpt(
    String body,
    String normalizedQuery,
  ) {
    final folded = foldSearchText(body);
    final exact = folded.indexOf(normalizedQuery);
    return (
      text: exact >= 0
          ? snippet(body, _sourceOffset(body, folded, exact))
          : _semanticSnippet(body, normalizedQuery, folded),
      keyword: exact >= 0,
    );
  }

  static String _semanticSnippet(String body, String query, [String? folded]) {
    if (body.length <= 150 || body.runes.skip(150).isEmpty) {
      return snippet(body, -1);
    }
    final normalized = folded ?? foldSearchText(body);
    return snippet(
      body,
      _sourceOffset(body, normalized, _clueOffset(normalized, query)),
    );
  }

  static String snippet(String body, int matchOffset) {
    var start = matchOffset < 0 ? 0 : matchOffset;
    if (start > 0 && start < body.length) {
      final before = body.codeUnitAt(start - 1);
      final after = body.codeUnitAt(start);
      if (before >= 0xd800 &&
          before <= 0xdbff &&
          after >= 0xdc00 &&
          after <= 0xdfff) {
        start--;
      }
    }
    final window = RuneIterator.at(body, start);
    for (var i = 0; i < 30 && window.movePrevious(); i++) {
      start = window.rawIndex;
    }
    window.reset(start);
    var end = start;
    for (var i = 0; i < 150 && window.moveNext(); i++) {
      end = window.rawIndex + window.currentSize;
    }
    return body.substring(start, end);
  }

  Future<SearchResults> scan(
    String q,
    DateTime? from,
    DateTime? to,
    List<double>? vector,
    String model,
    String? fallback,
    bool semanticRequested, {
    SearchMatchMode matchMode = SearchMatchMode.standard,
    int? semanticLimit,
    bool indexingPending = false,
    Object Function()? sourceGeneration,
    SearchRankVisitor? onRank,
    bool Function()? cancelled,
  }) async {
    final hits = <SearchHit>[];
    final legacyOrder = from == null && to == null && onRank == null;
    final semanticRanks = SemanticRanks(
      q,
      semanticLimit,
      onRank,
      matchMode: matchMode,
      preserveTiedOrder: legacyOrder,
    );
    Object version() =>
        sourceGeneration?.call() ?? repository.searchSourceVersion;
    var generation = version();
    var semanticUsed = false;
    var pending = 0;
    String? after;
    final start = from == null ? null : searchDayKey(from);
    final end = to == null ? null : searchDayKey(to);
    while (true) {
      if (cancelled?.call() == true) throw const NotebookException('查找已取消。');
      if (generation != version()) {
        hits.clear();
        semanticRanks.clear();
        pending = 0;
        after = null;
        semanticUsed = false;
        generation = version();
      }
      if (vector != null && model != repository.indexModelVersion) {
        // Earlier pages may contain scores from the old generation. Restart
        // once as keyword-only rather than mix two embedding spaces.
        return scan(
          q,
          from,
          to,
          null,
          model,
          '语义模型已切换，已使用关键词查找。',
          semanticRequested,
          matchMode: matchMode,
          semanticLimit: semanticLimit,
          indexingPending: indexingPending,
          sourceGeneration: sourceGeneration,
          onRank: onRank,
          cancelled: cancelled,
        );
      }
      final page = repository.searchPage(
        after: after,
        includeVectors: vector != null,
        includeTranscript: onRank == null,
      );
      if (page.isEmpty) break;
      for (final r in page) {
        if (start != null || end != null) {
          final date = searchDayKey(r.recordedLocal);
          if (start != null && date < start || end != null && date > end) {
            continue;
          }
        }
        final folded = foldSearchText(r.body);
        final offset = _sourceOffset(r.body, folded, folded.indexOf(q));
        final exact = offset >= 0;
        var score = exact ? keywordScore : 0.0;
        if (vector != null &&
            r.vectorRevision == r.revision &&
            r.vector?.length == vector.length) {
          try {
            final document = unitVector(r.vector!);
            semanticUsed = true;
            pending++;
            var cosine = 0.0;
            for (var i = 0; i < document.length; i++) {
              cosine += document[i] * vector[i];
            }
            if (cosine >= matchMode.minimumCosine) {
              score += cosine.clamp(-1.0, 1.0);
            }
          } on NotebookException {
            // Invalid derived data cannot prevent keyword retrieval.
          }
        }
        if (score <= 0) continue;
        if (exact && onRank != null) {
          onRank(r.id, r.createdAt.microsecondsSinceEpoch, score);
        } else if (exact || legacyOrder && semanticLimit == null) {
          hits.add(
            SearchHit(
              r.withoutVector,
              exact
                  ? snippet(r.body, offset)
                  : _semanticSnippet(r.body, q, folded),
              score,
            ),
          );
        } else {
          semanticRanks.add(r, score, folded: folded);
        }
      }
      after = page.last.id;
      // Let capture, cancellation, edits and lifecycle events run between pages.
      await Future<void>.delayed(Duration.zero);
    }
    semanticRanks.appendTo(hits);
    hits.sort(legacyOrder ? compareLegacyHits : compareHits);
    return SearchResults(
      hits,
      semanticUsed: semanticUsed,
      pendingSemanticRecords: indexingPending ? pending : 0,
      fallbackReason:
          fallback ??
          (semanticRequested && !semanticUsed ? '语义索引尚未就绪，显示关键词结果。' : null),
    );
  }
}
