import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:nianxia/app/notebook.dart';
import 'package:nianxia/data/model_store.dart';
import 'package:nianxia/domain/search_page.dart';
import 'package:nianxia/platform/local_models.dart';

void main() {
  test('Measure the complete standard-to-related search on the 36-note holdout', () async {
    const input =
        'docs/validation/2026-11-29-notebook-retrieval/notebook-holdout.json';
    const fixture = String.fromEnvironment('NIANXIA_BGE_FIXTURE');
    const library = String.fromEnvironment('NIANXIA_BGE_DYLIB');
    const output = String.fromEnvironment('NIANXIA_PAGE_COMPARE_OUT');
    for (final path in [fixture, library, output]) {
      expect(path, isNotEmpty);
    }
    expect(await File(output).exists(), isFalse);
    DynamicLibrary.open(library);
    final specs = ModelSpec.parse(
      await File('assets/models.json').readAsString(),
    );
    final store = ModelStore(Directory(fixture), [
      specs.singleWhere((model) => model.id == 'bge'),
    ]);
    final models = LocalModels(store);
    final home = Directory.systemTemp.createTempSync(
      'nx-related-page-latency-',
    );
    addTearDown(() => home.delete(recursive: true));
    addTearDown(models.close);
    final corpus =
        jsonDecode(await File(input).readAsString()) as Map<String, dynamic>;
    final cases = {
      for (final row in (corpus['queries'] as List).cast<List>())
        if (['q12', 'c03', 'c04'].contains(row[0]))
          row[0] as String: row[1] as String,
    };
    final book = await Notebook.open(home, deferMaintenance: true);
    addTearDown(book.close);
    final samples = {'hit': <int>[], 'miss': <int>[]};
    var networkAttempts = 0;
    await HttpOverrides.runZoned(
      () async {
        expect(await store.ready('bge'), isTrue);
        await book.setSearchModelVersion(models.searchModelVersion!);
        for (final row in (corpus['notes'] as List).cast<List>()) {
          final note = await book.saveText(row[1] as String);
          expect(await book.index(note.id, models), isTrue);
        }
        await book.repository.waitForSearchIndex();

        for (final query in cases.values) {
          (int?, List<(String, MatchKind, String)>)? previousSignature;
          for (var round = 0; round < 13; round++) {
            for (final reuse
                in (round.isEven ? [false, true] : [true, false])) {
              final standard = await book.searchPage(
                SearchQuery(text: query),
                embedder: models,
                cancellation: SearchCancellation(),
                limit: 3,
              );
              expect(standard.reset, isFalse);
              expect(standard.semanticUsed, isTrue);
              final watch = Stopwatch()..start();
              final related = await book.searchPage(
                SearchQuery(
                  text: reuse ? query : '$query ',
                  matchMode: SearchMatchMode.related,
                ),
                embedder: models,
                cancellation: SearchCancellation(),
                limit: 3,
              );
              watch.stop();
              expect(related.reset, isFalse);
              expect(related.fallbackReason, isNull);
              final signature = (
                related.knownTotal,
                related.entries
                    .map((row) => (row.id, row.kind, row.snippet))
                    .toList(),
              );
              previousSignature ??= signature;
              expect(signature.$1, previousSignature.$1);
              expect(signature.$2, previousSignature.$2);
              if (round > 0) {
                samples[reuse ? 'hit' : 'miss']!.add(watch.elapsedMicroseconds);
              }
            }
          }
        }
      },
      createHttpClient: (_) {
        networkAttempts++;
        throw StateError('No HTTP in local comparison');
      },
    );
    expect(networkAttempts, 0);
    await File(output).writeAsString(
      '${jsonEncode({'measurement': 'Notebook.searchPage response with either an exact key or a trailing-space cache miss', 'queries': cases.keys.toList(), 'notes': (corpus['notes'] as List).length, 'resultsIdentical': true, 'dartHttpAttempts': networkAttempts, 'samplesUs': samples})}\n',
    );
  });
}
