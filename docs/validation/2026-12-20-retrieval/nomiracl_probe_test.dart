// Evaluate only the passages judged for this exact question. The full app
// embedder also supplies unprompted confirmation when the product requests it.
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:math' show min;

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nianxia/app/notebook.dart';
import 'package:nianxia/data/model_store.dart';
import 'package:nianxia/data/record_repository.dart';
import 'package:nianxia/domain/search_page.dart';
import 'package:nianxia/platform/local_models.dart';

typedef _Row = Map<String, dynamic>;

DateTime _day(int i) => DateTime.utc(2024, 1, i + 1);

Future<void> _batch(
  List<_Row> rows,
  Map<String, String> docs,
  LocalModels models,
  List<_Row> results,
) async {
  final dir = await Directory.systemTemp.createTemp('nx-judged-');
  try {
    final ids = <String, String>{};
    final source = RecordRepository(dir);
    try {
      source.transaction(() {
        for (final (i, row) in rows.indexed) {
          for (final key in (row['judgments'] as Map).keys.cast<String>()) {
            final id = 'item-${ids.length.toString().padLeft(5, '0')}';
            source.insert(
              Record(
                id: id,
                body: docs[key]!,
                createdAt: _day(i),
                timezone: 'UTC',
                offsetMinutes: 0,
              ),
            );
            ids[id] = key;
          }
        }
      });
    } finally {
      source.close();
    }

    final book = await Notebook.open(dir, deferMaintenance: true);
    try {
      await book.setSearchModelVersion(models.searchModelVersion!);
      for (final key in ids.keys) {
        expect(await book.index(key, models), isTrue);
      }
      await book.repository.waitForSearchIndex();
      for (final (i, row) in rows.indexed) {
        final query = SearchQuery(
          text: row['query'] as String,
          from: _day(i),
          to: _day(i),
        );
        final pool = row['judgments'] as Map;
        final page = await book.searchPage(
          query,
          limit: 3,
          embedder: models,
          cancellation: SearchCancellation(),
        );
        final qid = row['qid'] as String;
        expect(page.reset, isFalse, reason: qid);
        expect(page.fallbackReason, isNull, reason: qid);
        expect(page.semanticApproximate, isFalse, reason: qid);
        final total = page.knownTotal!;
        expect(total, inInclusiveRange(0, pool.length), reason: qid);
        final hits = [for (final hit in page.entries) ids[hit.id]!];
        expect(hits.toSet(), hasLength(min(3, total)), reason: qid);
        expect(hits.every(pool.containsKey), isTrue, reason: qid);
        results.add({'qid': qid, 'total': total, 'top3': hits});
      }
    } finally {
      await book.close();
    }
  } finally {
    await dir.delete(recursive: true);
  }
}

void main() {
  test('人工标注候选池 · 默认查找与空结果复核', () async {
    final input = File(const String.fromEnvironment('NIANXIA_JUDGED_INPUT'));
    final output = File(const String.fromEnvironment('NIANXIA_JUDGED_OUT'));
    const library = String.fromEnvironment('NIANXIA_BGE_DYLIB');
    const fixture = String.fromEnvironment('NIANXIA_BGE_FIXTURE');
    const revision = String.fromEnvironment('NIANXIA_JUDGED_REVISION');
    expect(output.existsSync(), isFalse);
    final bytes = await input.readAsBytes();
    final manifest = jsonDecode(utf8.decode(bytes)) as _Row;
    final rows = (manifest['cases'] as List).cast<_Row>();
    final docs = (manifest['documents'] as Map).cast<String, String>();
    DynamicLibrary.open(library);
    final spec = ModelSpec.parse(
      await File('assets/models.json').readAsString(),
    ).singleWhere((m) => m.id == 'bge');
    final store = ModelStore(Directory(fixture), [spec]);
    final models = LocalModels(store)..setAppForeground(true);
    addTearDown(models.close);
    var http = 0;
    final results = <_Row>[];
    const size = 80;
    await HttpOverrides.runZoned(
      () async {
        expect(await store.ready('bge'), isTrue);
        for (var i = 0; i < rows.length; i += size) {
          await _batch(
            rows.sublist(i, min(i + size, rows.length)),
            docs,
            models,
            results,
          );
          stdout.writeln('Judged ${results.length}/${rows.length}');
        }
      },
      createHttpClient: (_) {
        http++;
        throw StateError('Unexpected HTTP client in offline probe');
      },
    );
    expect(http, 0);
    expect(results, hasLength(rows.length));
    final data = {
      'revision': revision,
      'input': sha256.convert(bytes).toString(),
      'model': models.searchModelVersion!,
      'modelFiles': {for (final f in spec.files) f.name: f.sha256},
      'onnxLibrarySha256': (await sha256.bind(File(library).openRead()).first)
          .toString(),
      'platform': Platform.operatingSystem,
      'dartHttpAttempts': http,
      'results': results,
    };
    await output.create(exclusive: true);
    await output.writeAsString('${jsonEncode(data)}\n', flush: true);
  }, timeout: const Timeout(Duration(hours: 2)));
}
