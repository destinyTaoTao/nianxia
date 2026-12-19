import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nianxia/app/notebook.dart';
import 'package:nianxia/data/model_store.dart';
import 'package:nianxia/data/record_repository.dart';
import 'package:nianxia/domain/ports.dart';
import 'package:nianxia/domain/search_page.dart';
import 'package:nianxia/domain/semantic_vector.dart';
import 'package:nianxia/platform/local_models.dart';

class _SharedDocumentEmbeddings implements Embedder {
  _SharedDocumentEmbeddings(this.runtime);

  final LocalModels runtime;
  final vectors = <String, List<double>>{};
  List<double>? lastQueryVector;

  @override
  Future<List<double>> embed(String text, {required bool query}) async {
    if (query) return lastQueryVector = await runtime.embed(text, query: true);
    return vectors[text] ??= await runtime.embed(text, query: false);
  }
}

DateTime _poolDate(int index) => DateTime.utc(2025, 1, index + 1);

void main() {
  test('NoMIRACL 中文人工标注经念匣的关键词和 BGE 分页入口', () async {
    const corpus = String.fromEnvironment('NIANXIA_RETRIEVAL_CORPUS');
    const fixture = String.fromEnvironment('NIANXIA_BGE_FIXTURE');
    const library = String.fromEnvironment('NIANXIA_BGE_DYLIB');
    const rankingTrial = bool.fromEnvironment('NIANXIA_RETRIEVAL_RANK_TRIAL');
    expect(corpus, isNotEmpty);
    expect(fixture, isNotEmpty);
    expect(library, isNotEmpty);
    final output = File('$corpus/local-retrieval.json');
    if (await output.exists()) throw StateError('Run output already exists');
    DynamicLibrary.open(library);
    final manifestBytes = await File('$corpus/manifest.json').readAsBytes();
    final manifest =
        jsonDecode(utf8.decode(manifestBytes)) as Map<String, dynamic>;
    final docs = (manifest['documents'] as Map).cast<String, String>();
    final cases = (manifest['cases'] as List).cast<Map<String, dynamic>>();
    final positive = cases.where((row) => row['subset'] == 'relevant').toList();
    expect(cases, hasLength(rankingTrial ? 100 : 60));
    expect(positive, hasLength(rankingTrial ? 60 : 36));
    final spec = ModelSpec.parse(
      await File('assets/models.json').readAsString(),
    ).singleWhere((m) => m.id == 'bge');
    final store = ModelStore(Directory(fixture), [spec]);
    final models = LocalModels(store)..setAppForeground(true);
    final embedded = _SharedDocumentEmbeddings(models);
    final home = await Directory.systemTemp.createTemp(
      'nx-nomiracl-benchmark-',
    );
    addTearDown(() => home.delete(recursive: true));
    addTearDown(models.close);
    final samplerStart = ProcessInfo.currentRss;
    var sampledPeak = samplerStart;
    final sampler = Timer.periodic(const Duration(milliseconds: 50), (_) {
      sampledPeak = math.max(sampledPeak, ProcessInfo.currentRss);
    });
    addTearDown(sampler.cancel);
    var httpAttempts = 0;
    final poolCosines = <String, Map<String, double>>{};
    final withoutInstruction = <String, Map<String, double>>{};

    Future<Map<String, Object>> runLibrary({required bool shared}) async {
      final dir = Directory('${home.path}/${shared ? 'shared' : 'pools'}')
        ..createSync();
      final source = RecordRepository(dir);
      final docByRecord = <String, String>{};
      final addRecords = Stopwatch()..start();
      try {
        void insert(String docid, DateTime created) {
          final id = 'sample-${docByRecord.length.toString().padLeft(4, '0')}';
          source.insert(
            Record(
              id: id,
              body: docs[docid]!,
              createdAt: created,
              timezone: 'UTC',
              offsetMinutes: 0,
            ),
          );
          docByRecord[id] = docid;
        }

        source.transaction(() {
          if (shared) {
            for (final docid in docs.keys) {
              insert(docid, _poolDate(0));
            }
          } else {
            for (var i = 0; i < cases.length; i++) {
              for (final docid
                  in (cases[i]['judgments'] as Map).keys.cast<String>()) {
                insert(docid, _poolDate(i));
              }
            }
          }
        });
      } finally {
        source.close();
      }
      final book = await Notebook.open(dir, deferMaintenance: true);
      try {
        await book.setSearchModelVersion(models.searchModelVersion!);
        for (final id in docByRecord.keys) {
          expect(await book.index(id, embedded), isTrue, reason: id);
        }
        await book.repository.waitForSearchIndex();
        addRecords.stop();
        final results = <Map<String, Object>>[];
        final topics = shared ? positive : cases;
        for (var i = 0; i < topics.length; i++) {
          final topic = topics[i];
          final day = shared ? null : _poolDate(i);
          final query = SearchQuery(
            text: topic['query'] as String,
            from: day,
            to: day,
          );

          Future<Map<String, Object>> search({required bool bge}) async {
            final watch = Stopwatch()..start();
            final page = await book.searchPage(
              query,
              limit: 3,
              embedder: bge ? embedded : null,
            );
            watch.stop();
            expect(page.reset, isFalse, reason: topic['qid'] as String);
            expect(page.fallbackReason, isNull, reason: topic['qid'] as String);
            expect(page.semanticApproximate, bge && shared);
            expect(page.knownTotal, isNotNull);
            return {
              'total': page.knownTotal!,
              'elapsedUs': watch.elapsedMicroseconds,
              'approximate': page.semanticApproximate,
              'hits': [
                for (final hit in page.entries)
                  {'docid': docByRecord[hit.id]!, 'kind': hit.kind.name},
              ],
            };
          }

          final qid = topic['qid'] as String;
          final keyword = await search(bge: false);
          final bge = await search(bge: true);
          results.add({'qid': qid, 'keyword': keyword, 'bge': bge});
          if (!shared) {
            // Reconstruct the production cosine for the judged date window
            // from the real vectors, including the stored Float32 round trip.
            final queryVector = unitVector(embedded.lastQueryVector!);
            // These short topics fit the first model window, so document
            // mode input here differs only by the missing query instruction.
            if (rankingTrial) expect(query.text.length, lessThanOrEqualTo(160));
            final unprompted = rankingTrial
                ? unitVector(await models.embed(query.text, query: false))
                : null;
            final scores = <String, double>{};
            final plainScores = <String, double>{};
            for (final docid
                in (topic['judgments'] as Map).keys.cast<String>()) {
              final raw = embedded.vectors[docs[docid]!]!;
              final stored = unitVector(Float32List.fromList(unitVector(raw)));
              var cosine = 0.0, plainCosine = 0.0;
              for (var j = 0; j < stored.length; j++) {
                cosine += stored[j] * queryVector[j];
                if (unprompted != null) {
                  plainCosine += stored[j] * unprompted[j];
                }
              }
              scores[docid] = cosine.clamp(-1.0, 1.0);
              if (unprompted != null) {
                plainScores[docid] = plainCosine.clamp(-1.0, 1.0);
              }
            }
            poolCosines[qid] = scores;
            if (rankingTrial) withoutInstruction[qid] = plainScores;
          }
        }
        return {
          'records': docByRecord.length,
          'prepareUs': addRecords.elapsedMicroseconds,
          'queries': results,
        };
      } finally {
        await book.close();
      }
    }

    final result = await HttpOverrides.runZoned(
      () async {
        expect(await store.ready('bge'), isTrue);
        final pools = await runLibrary(shared: false);
        if (rankingTrial) {
          return {
            'judgedPools': pools.remove('queries')!,
            'judgedPoolsPreparation': pools,
          };
        }
        final shared = await runLibrary(shared: true);
        return {
          'judgedPools': pools.remove('queries')!,
          'sharedLibrary': shared.remove('queries')!,
          'judgedPoolsPreparation': pools,
          'sharedLibraryPreparation': shared,
        };
      },
      createHttpClient: (_) {
        httpAttempts++;
        throw StateError('Unexpected HTTP request in local retrieval probe');
      },
    );
    expect(httpAttempts, 0);
    final librarySha = await sha256.bind(File(library).openRead()).first;
    final run = {
      ...result,
      'executionDate': DateTime.now().toUtc().toIso8601String(),
      'platform': Platform.operatingSystem,
      'manifestSha256': sha256.convert(manifestBytes).toString(),
      'model': models.searchModelVersion!,
      'modelFiles': {for (final file in spec.files) file.name: file.sha256},
      'onnxLibrarySha256': librarySha.toString(),
      'documentInferenceCalls': embedded.vectors.length,
      'poolCosines': poolCosines,
      if (rankingTrial) 'poolCosinesWithoutInstruction': withoutInstruction,
      'sampledProcessBaselineRss': samplerStart,
      'sampledProcessPeakRss': sampledPeak,
      'dartHttpAttemptsInProbe': httpAttempts,
    };
    await output.writeAsString('${jsonEncode(run)}\n', flush: true);
  }, timeout: const Timeout(Duration(minutes: 8)));
}
