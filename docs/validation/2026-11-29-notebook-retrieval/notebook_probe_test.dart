import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nianxia/app/notebook.dart';
import 'package:nianxia/data/model_store.dart';
import 'package:nianxia/data/record_repository.dart';
import 'package:nianxia/data/record_search_store.dart';
import 'package:nianxia/domain/ports.dart';
import 'package:nianxia/domain/search_page.dart';
import 'package:nianxia/domain/semantic_vector.dart';
import 'package:nianxia/platform/local_models.dart';

class _RecordedEmbedding implements Embedder {
  const _RecordedEmbedding(this.values);
  final List<double> values;

  @override
  Future<List<double>> embed(String text, {required bool query}) async =>
      values;
}

typedef _Scenario = ({String id, String query, Set<String> expected});
typedef _Score = ({String id, double cosine});

const _corpus = 'docs/validation/2026-11-29-notebook-retrieval/corpus.json';
const _cutoff = 0.60;
const _measureAnswerEvidence = bool.fromEnvironment(
  'NIANXIA_MEASURE_ANSWER_EVIDENCE',
);

double _cosine(List<double> document, List<double> query) {
  var score = 0.0;
  for (var i = 0; i < document.length; i++) {
    score += document[i] * query[i];
  }
  return score.clamp(-1.0, 1.0);
}

int _compare(_Score a, _Score b, Map<String, DateTime> dates) {
  final score = b.cosine.compareTo(a.cosine);
  return score != 0 ? score : dates[b.id]!.compareTo(dates[a.id]!);
}

void main() {
  test('真实离线 BGE 在同一份手记库里找回、拒绝和呈现冲突原文', () async {
    const fixture = String.fromEnvironment('NIANXIA_BGE_FIXTURE');
    const library = String.fromEnvironment('NIANXIA_BGE_DYLIB');
    const destination = String.fromEnvironment('NIANXIA_NOTEBOOK_PROBE_OUT');
    const input = String.fromEnvironment(
      'NIANXIA_NOTEBOOK_PROBE_INPUT',
      defaultValue: _corpus,
    );
    expect(fixture, isNotEmpty);
    expect(library, isNotEmpty);
    expect(destination, isNotEmpty);
    final output = File(destination);
    expect(await output.exists(), isFalse);

    final bytes = await File(input).readAsBytes();
    final corpus = jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
    final rows = (corpus['notes'] as List).cast<List>();
    final notes = {for (final row in rows) row[0] as String: row[1] as String};
    expect(notes, hasLength(rows.length));
    final queries = [
      for (final row in (corpus['queries'] as List).cast<List>())
        (
          id: row[0] as String,
          query: row[1] as String,
          expected: (row[2] as List).cast<String>().toSet(),
        ),
    ];
    expect(queries.map((q) => q.id).toSet(), hasLength(queries.length));
    for (final q in queries) {
      expect(q.expected.every(notes.containsKey), isTrue, reason: q.id);
      expect(q.expected.length, switch (q.id[0]) {
        'q' => 1,
        'n' => 0,
        'c' => 2,
        _ => throw StateError('Unknown scenario type'),
      });
    }

    DynamicLibrary.open(library);
    final spec = ModelSpec.parse(
      await File('assets/models.json').readAsString(),
    ).singleWhere((model) => model.id == 'bge');
    final store = ModelStore(Directory(fixture), [spec]);
    final models = LocalModels(store)..setAppForeground(true);
    final home = await Directory.systemTemp.createTemp('nx-notebook-probe-');
    addTearDown(() => home.delete(recursive: true));
    addTearDown(models.close);
    final day = DateTime.utc(2025, 2, 17);
    final dates = <String, DateTime>{};
    var minute = 0;
    final repository = RecordRepository(home);
    try {
      repository.transaction(() {
        for (final note in notes.entries) {
          final created = day.add(Duration(minutes: minute++));
          dates[note.key] = created;
          repository.insert(
            Record(
              id: note.key,
              body: note.value,
              createdAt: created,
              timezone: 'UTC',
              offsetMinutes: 0,
            ),
          );
        }
      });
    } finally {
      repository.close();
    }
    var httpAttempts = 0;
    final runs = await HttpOverrides.runZoned(
      () async {
        expect(await store.ready('bge'), isTrue);
        final book = await Notebook.open(home, deferMaintenance: true);
        try {
          await book.setSearchModelVersion(models.searchModelVersion!);
          final vectors = <String, List<double>>{};
          for (final note in notes.entries) {
            final raw = await models.embed(note.value, query: false);
            expect(await book.index(note.key, _RecordedEmbedding(raw)), isTrue);
            vectors[note.key] = unitVector(
              Float32List.fromList(unitVector(raw)),
            );
          }
          await book.repository.waitForSearchIndex();
          return [
            for (final q in queries)
              await _search(q, book, models, notes, vectors, dates, day),
          ];
        } finally {
          await book.close();
        }
      },
      createHttpClient: (_) {
        httpAttempts++;
        throw StateError('Unexpected HTTP client in the local notebook probe');
      },
    );
    expect(httpAttempts, 0);
    final result = {
      'schemaVersion': 1,
      'corpusSha256': sha256.convert(bytes).toString(),
      'model': models.searchModelVersion,
      'modelFiles': {for (final file in spec.files) file.name: file.sha256},
      'onnxLibrarySha256': (await sha256.bind(File(library).openRead()).first)
          .toString(),
      'platform': Platform.operatingSystem,
      'notes': notes.length,
      'queries': runs,
      'dartHttpAttempts': httpAttempts,
    };
    await output.writeAsString(
      '${const JsonEncoder.withIndent('  ').convert(result)}\n',
    );
  }, timeout: const Timeout(Duration(minutes: 3)));
}

Future<Map<String, Object>> _search(
  _Scenario q,
  Notebook book,
  LocalModels models,
  Map<String, String> notes,
  Map<String, List<double>> vectors,
  Map<String, DateTime> dates,
  DateTime day,
) async {
  final raw = await models.embed(q.query, query: true);
  final embedder = _RecordedEmbedding(raw);
  final query = unitVector(raw);
  final normalized = RecordSearchStore.normalize(q.query);
  final scores = <_Score>[];
  for (final note in notes.entries) {
    // The fixed corpus exercises paraphrases, so the cosine-only cutoff
    // diagnostic requires no full-query literal matches.
    expect(
      RecordSearchStore.keywordOffset(note.value, normalized),
      -1,
      reason: q.id,
    );
    scores.add((id: note.key, cosine: _cosine(vectors[note.key]!, query)));
  }
  scores.sort((a, b) => _compare(a, b, dates));
  final accepted = scores.where((s) => s.cosine >= _cutoff).toList();
  final pages = <String, SearchPage>{
    'unfiltered': await book.searchPage(
      SearchQuery(text: q.query),
      limit: 3,
      embedder: embedder,
      cancellation: SearchCancellation(),
    ),
    'dateExact': await book.searchPage(
      SearchQuery(text: q.query, from: day, to: day),
      limit: 3,
      embedder: embedder,
    ),
  };
  final exact = pages['dateExact']!;
  if (!_measureAnswerEvidence) {
    expect(exact.knownTotal, accepted.length, reason: q.id);
    expect(
      exact.entries.map((hit) => hit.id),
      accepted.take(3).map((s) => s.id),
      reason: q.id,
    );
  }
  if (const bool.fromEnvironment('NIANXIA_VERIFY_DEFAULT_CONFIRMATION')) {
    pages['confirmedUnfiltered'] = await book.searchPage(
      SearchQuery(text: q.query),
      limit: 3,
      embedder: models,
      cancellation: SearchCancellation(),
    );
    pages['confirmedDateExact'] = await book.searchPage(
      SearchQuery(text: q.query, from: day, to: day),
      limit: 3,
      embedder: models,
    );
    expect(
      pages['confirmedUnfiltered']!.entries.map((hit) => hit.id),
      pages['confirmedDateExact']!.entries.map((hit) => hit.id),
      reason: q.id,
    );
  }
  const relatedForAll = bool.fromEnvironment(
    'NIANXIA_VALIDATE_RELATED_FOR_ALL',
  );
  if (relatedForAll ||
      const bool.fromEnvironment('NIANXIA_VALIDATE_RELATED_SEARCH') &&
          pages['unfiltered']!.entries.isEmpty) {
    final related = await book.searchPage(
      SearchQuery(text: q.query, matchMode: SearchMatchMode.related),
      limit: 3,
      embedder: const bool.fromEnvironment('NIANXIA_VALIDATE_RELATED_BGE')
          ? models
          : embedder,
    );
    final neighbors = scores.where((s) => s.cosine >= 0.50).toList();
    expect(related.knownTotal, neighbors.length, reason: q.id);
    expect(
      related.entries.map((hit) => hit.id),
      neighbors.take(3).map((s) => s.id),
      reason: q.id,
    );
    pages[relatedForAll ? 'related' : 'relatedWhenEmpty'] = related;
  }
  for (final entry in pages.entries) {
    expect(entry.value.reset, isFalse, reason: q.id);
    expect(entry.value.fallbackReason, isNull, reason: q.id);
    expect(
      entry.value.semanticApproximate,
      entry.key != 'dateExact' && entry.key != 'confirmedDateExact',
      reason: q.id,
    );
    for (final hit in entry.value.entries) {
      expect(hit.snippet, isNotEmpty, reason: '${q.id}: ${hit.id}');
      expect(
        notes[hit.id],
        contains(hit.snippet),
        reason: '${q.id}: ${hit.id}',
      );
    }
  }
  final result = <String, Object>{
    'id': q.id,
    'expected': q.expected.toList(),
    for (final entry in pages.entries)
      entry.key: {
        'top3': [for (final hit in entry.value.entries) hit.id],
        'total': entry.value.knownTotal!,
      },
    'unthresholdedTop3': [
      for (final candidate in scores.take(3))
        {'id': candidate.id, 'cosine': candidate.cosine},
    ],
    'expectedCosines': {
      for (final score in scores)
        if (q.expected.contains(score.id)) score.id: score.cosine,
    },
  };
  if (const bool.fromEnvironment('NIANXIA_NOTEBOOK_QUERY_FORMS')) {
    final plainRaw = await models.embed(q.query, query: false);
    final plain = unitVector(plainRaw);
    final plainScores = [
      for (final entry in vectors.entries)
        (id: entry.key, cosine: _cosine(entry.value, plain)),
    ]..sort((a, b) => _compare(a, b, dates));
    if (!_measureAnswerEvidence) {
      final plainAccepted = plainScores.where((item) => item.cosine >= _cutoff);
      final plainExact = await book.searchPage(
        SearchQuery(text: q.query, from: day, to: day),
        limit: 3,
        embedder: _RecordedEmbedding(plainRaw),
      );
      expect(plainExact.reset, isFalse, reason: q.id);
      expect(plainExact.knownTotal, plainAccepted.length, reason: q.id);
      expect(
        plainExact.entries.map((hit) => hit.id),
        plainAccepted.take(3).map((item) => item.id),
        reason: q.id,
      );
    }
    result['queryForms'] = {
      'prompt': {for (final item in scores) item.id: item.cosine},
      'noPrompt': {for (final item in plainScores) item.id: item.cosine},
    };
  }
  return result;
}
