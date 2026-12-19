import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nianxia/data/model_store.dart';
import 'package:nianxia/domain/semantic_vector.dart';
import 'package:nianxia/platform/local_models.dart';

final _leadingRequest = RegExp(r'^(?:请问|我想问一下|我想知道|想请问|想了解)[\s，,:：]*');
final _interrogative = RegExp(
  r'什么时候|什么时间|怎么|怎样|如何|为什么|哪一天|哪一(?:个|条|项|份|种)|'
  r'哪(?:个|天|里|边|种|位|年|月)|多少|几点|什么|是谁',
);
final _endingPunctuation = RegExp(r'[?？。！!…\s]+$');
final _endingParticle = RegExp(r'[吗呢呀啊]$');

Map<String, String> _forms(String original) {
  final stem = original
      .replaceFirst(_leadingRequest, '')
      .replaceFirst(_endingPunctuation, '')
      .replaceFirst(_endingParticle, '')
      .trim();
  final declarative = stem.replaceAll(_interrogative, '').trim();
  final interrogative = _interrogative.firstMatch(stem);
  final topic = interrogative == null
      ? ''
      : stem.substring(0, interrogative.start).trim();
  return {
    'original': original,
    if (declarative.runes.length >= 4 && declarative != original)
      'declarative': declarative,
    if (topic.runes.length >= 4 && topic != original) 'topic': topic,
  };
}

double _cosine(List<double> document, List<double> query) {
  var score = 0.0;
  for (var index = 0; index < document.length; index++) {
    score += document[index] * query[index];
  }
  return score.clamp(-1.0, 1.0);
}

void main() {
  test('用固定 BGE 对开发集或留出集回放原问句与提炼问句', () async {
    const fixture = String.fromEnvironment('NIANXIA_BGE_FIXTURE');
    const library = String.fromEnvironment('NIANXIA_BGE_DYLIB');
    const input = String.fromEnvironment('NIANXIA_QUESTION_INPUT');
    const destination = String.fromEnvironment('NIANXIA_QUESTION_OUTPUT');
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
    final embeddings = <String, List<double>>{};
    final variants = <String, Object>{};
    final timings = <String, List<int>>{};
    await HttpOverrides.runZoned(
      () async {
        expect(await store.ready('bge'), isTrue);
        await models.embed(scenarios.values.first.text, query: true);
        for (final document in documents.entries) {
          final raw = await models.embed(document.value, query: false);
          embeddings[document.key] = unitVector(
            Float32List.fromList(unitVector(raw)),
          );
        }
        for (final scenario in scenarios.entries) {
          final vectors = <String, List<double>>{};
          final forms = _forms(scenario.value.text);
          final scores = <String, Map<String, double>>{};
          for (final variant in forms.entries) {
            var query = vectors[variant.value];
            if (query == null) {
              final watch = Stopwatch()..start();
              query = unitVector(
                await models.embed(variant.value, query: true),
              );
              (timings[variant.key] ??= []).add(watch.elapsedMicroseconds);
              vectors[variant.value] = query;
            }
            scores[variant.key] = {
              for (final id in scenario.value.documents)
                id: _cosine(embeddings[id]!, query),
            };
          }
          variants[scenario.key] = scores;
        }
      },
      createHttpClient: (_) {
        httpAttempts++;
        throw StateError(
          'Unexpected HTTP client in the local query-form probe',
        );
      },
    );
    expect(httpAttempts, 0);
    await output.writeAsString(
      '${jsonEncode({
        'schemaVersion': 1,
        'corpusSha256': sha256.convert(bytes).toString(),
        'model': models.searchModelVersion,
        'modelFiles': {for (final file in spec.files) file.name: file.sha256},
        'onnxLibrarySha256': (await sha256.bind(File(library).openRead()).first).toString(),
        'references': documents.length,
        'querySamplesUs': timings,
        'variants': variants,
        'dartHttpAttempts': httpAttempts,
      })}\n',
    );
  }, timeout: const Timeout(Duration(minutes: 10)));
}
