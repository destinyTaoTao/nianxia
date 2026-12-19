import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nianxia/data/model_store.dart';
import 'package:nianxia/domain/semantic_vector.dart';
import 'package:nianxia/platform/local_models.dart';

final _sentence = RegExp(r'[^。！？!?；;\r\n]+[。！？!?；;]*');

List<String> _segments(String body) => {
  for (final match in _sentence.allMatches(body))
    if (match.group(0)!.trim().runes.length >= 8) match.group(0)!.trim(),
}.where((part) => part != body.trim()).toList();

double _cosine(List<double> document, List<double> query) {
  var score = 0.0;
  for (var i = 0; i < document.length; i++) {
    score += document[i] * query[i];
  }
  return score.clamp(-1.0, 1.0);
}

int _percentile(List<int> samples, double fraction) =>
    samples.isEmpty ? 0 : samples[(samples.length * fraction).ceil() - 1];

void main() {
  test('按句向量离线重放，保留整条记录分数作为对照', () async {
    const fixture = String.fromEnvironment('NIANXIA_BGE_FIXTURE');
    const library = String.fromEnvironment('NIANXIA_BGE_DYLIB');
    const input = String.fromEnvironment('NIANXIA_SEGMENT_INPUT');
    const destination = String.fromEnvironment('NIANXIA_SEGMENT_PROBE_OUT');
    for (final path in [fixture, library, input, destination]) {
      expect(path, isNotEmpty);
    }
    final output = File(destination);
    expect(await output.exists(), isFalse);

    final bytes = await File(input).readAsBytes();
    final corpus = jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
    final Map<String, String> documents;
    final Map<String, ({String text, Iterable<String> documents})> scenarios;
    if (corpus.containsKey('notes')) {
      documents = {
        for (final row in (corpus['notes'] as List).cast<List>())
          row[0] as String: row[1] as String,
      };
      scenarios = {
        for (final row in (corpus['queries'] as List).cast<List>())
          row[0] as String: (text: row[1] as String, documents: documents.keys),
      };
    } else {
      documents = (corpus['documents'] as Map).cast<String, String>();
      scenarios = {
        for (final row in (corpus['cases'] as List).cast<Map>())
          row['qid'] as String: (
            text: row['query'] as String,
            documents: (row['judgments'] as Map).keys.cast<String>(),
          ),
      };
    }

    DynamicLibrary.open(library);
    final spec = ModelSpec.parse(
      await File('assets/models.json').readAsString(),
    ).singleWhere((model) => model.id == 'bge');
    final store = ModelStore(Directory(fixture), [spec]);
    final models = LocalModels(store)..setAppForeground(true);
    addTearDown(models.close);
    var httpAttempts = 0;
    final timings = <int>[];
    final vectors = <String, List<double>>{};
    final parts = documents.map((id, body) => MapEntry(id, _segments(body)));
    final results = await HttpOverrides.runZoned(
      () async {
        expect(await store.ready('bge'), isTrue);
        // Load and warm the same model before recording per-fragment cost.
        await models.embed(scenarios.values.first.text, query: true);
        for (final part in parts.values.expand((parts) => parts).toSet()) {
          final watch = Stopwatch()..start();
          final raw = await models.embed(part, query: false);
          timings.add(watch.elapsedMicroseconds);
          vectors[part] = unitVector(Float32List.fromList(unitVector(raw)));
        }
        final results = <String, Map<String, double>>{};
        for (final entry in scenarios.entries) {
          final query = unitVector(
            await models.embed(entry.value.text, query: true),
          );
          results[entry.key] = {
            for (final id in entry.value.documents)
              if (parts[id]!.isNotEmpty)
                id: parts[id]!
                    .map((part) => _cosine(vectors[part]!, query))
                    .reduce((a, b) => a >= b ? a : b),
          };
        }
        return results;
      },
      createHttpClient: (_) {
        httpAttempts++;
        throw StateError('Unexpected HTTP client in the local segment probe');
      },
    );
    expect(httpAttempts, 0);
    timings.sort();
    final result = {
      'schemaVersion': 1,
      'corpusSha256': sha256.convert(bytes).toString(),
      'model': models.searchModelVersion,
      'modelFiles': {for (final file in spec.files) file.name: file.sha256},
      'onnxLibrarySha256': (await sha256.bind(File(library).openRead()).first)
          .toString(),
      'platform': Platform.operatingSystem,
      'documents': documents.length,
      'segmentVectors': parts.values.fold(
        0,
        (int n, parts) => n + parts.length,
      ),
      'uniqueSegmentInferences': vectors.length,
      'segmentInferenceP50Us': _percentile(timings, .50),
      'segmentInferenceP95Us': _percentile(timings, .95),
      'segmentInferenceTotalUs': timings.fold(0, (a, b) => a + b),
      'segmentCosines': results,
      'dartHttpAttempts': httpAttempts,
    };
    await output.writeAsString('${jsonEncode(result)}\n');
  }, timeout: const Timeout(Duration(minutes: 10)));
}
