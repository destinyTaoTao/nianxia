import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:nianxia/data/record_repository.dart';
import 'package:nianxia/data/record_search_store.dart';
import 'package:nianxia/data/search_index.dart';
import 'package:nianxia/data/search_paging_store.dart';
import 'package:nianxia/domain/record.dart';
import 'package:nianxia/domain/search_page.dart';
import 'package:nianxia/domain/semantic_vector.dart';
import 'package:sqlite3/sqlite3.dart';

void main() {
  test('日期查找只读取范围内尚未建图的向量', () async {
    final home = await Directory.systemTemp.createTemp('nianxia-date-pending-');
    final source = RecordRepository(home);
    final index = SearchIndex(source, home);
    final day = DateTime.utc(2026, 11, 28);
    try {
      for (final (id, date) in [
        ('inside', day),
        ('outside', day.add(const Duration(days: 1))),
      ]) {
        source.insert(
          Record(
            id: id,
            body: '记得买豆子',
            createdAt: date,
            timezone: 'UTC',
            offsetMinutes: 0,
          ),
        );
      }
      await index.waitForIndexing();
      expect(source.embedding('inside', 1, [1, 0]), isTrue);
      expect(source.embedding('outside', 1, [1, 0]), isTrue);
      final found = await index.search(
        '买杯热饮',
        day,
        day,
        [1, 0],
        source.indexModelVersion,
        null,
        true,
      );
      expect(found.single.record.id, 'inside');
      expect(found.pendingSemanticRecords, 1);
      expect(index.sourceRecordsRead, 1);
    } finally {
      await index.close();
      source.close();
      await home.delete(recursive: true);
    }
  });

  test('日期范围超过 1024 条时仍找回范围内的语义结果', () async {
    final home = await Directory.systemTemp.createTemp('nianxia-date-recall-');
    final source = RecordRepository(home);
    final index = SearchIndex(source, home);
    final pages = SearchPagingStore(source, index, home);
    final day = DateTime.utc(2026, 11, 28);
    void insert(
      String id,
      DateTime created,
      String body,
      List<double> vector, {
      int offsetMinutes = 0,
    }) {
      source.insert(
        Record(
          id: id,
          body: body,
          createdAt: created,
          timezone: offsetMinutes == 0 ? 'UTC' : 'Asia/Shanghai',
          offsetMinutes: offsetMinutes,
        ),
      );
      expect(source.embedding(id, 1, vector), isTrue);
    }

    try {
      source.transaction(() {
        for (var i = 0; i < 1025; i++) {
          insert('inside-$i', day, '其他内容', [0, 1]);
          insert('outside-$i', day.add(const Duration(days: 1)), '范围外近邻', [
            1,
            0,
          ]);
        }
        insert('literal', day, '咖啡安排', [0, 1]);
        insert('tea', day.subtract(const Duration(hours: 3)), '买杯热饮', [
          .8,
          .6,
        ], offsetMinutes: 480);
        insert('beans', day, '记得买豆子', [.65, .76]);
      });
      final query = SearchQuery(text: '咖啡', from: day, to: day);
      final fallbackStatements = <String>[];
      source.db.trace = SqliteTraceCallback(
        (event) {
          if (event is SqliteTraceStatement &&
              event.sql?.contains('ORDER BY r.id LIMIT 64') == true) {
            fallbackStatements.add(event.sql!);
          }
          return 0;
        },
        row: false,
        profile: false,
      );
      final cold = await pages.page(
        query,
        requestId: 'cold-range',
        vector: [1, 0],
        semanticRequested: true,
      );
      expect(cold.entries.map((hit) => hit.id), ['literal', 'tea', 'beans']);
      expect(cold.fallbackReason, isNotNull);
      expect(fallbackStatements, isNotEmpty);
      expect(fallbackStatements, everyElement(contains('NULL AS transcript')));
      source.db.trace = null;
      await index.waitForIndexing();

      final first = await pages.page(
        query,
        requestId: 'range',
        vector: [1, 0],
        semanticRequested: true,
        limit: 1,
      );
      expect(first.knownTotal, 3);
      expect(first.entries.single.id, 'literal');
      expect(first.entries.single.kind, MatchKind.keyword);
      expect(first.semanticApproximate, isFalse);
      expect(first.fallbackReason, isNull);
      final second = await pages.page(
        query,
        requestId: 'range',
        after: first.next,
      );
      expect(second.entries.map((hit) => hit.id), ['tea', 'beans']);
      expect(second.entries.map((hit) => hit.kind), [
        MatchKind.semantic,
        MatchKind.semantic,
      ]);
      expect(second.next, isNull);

      final upperOnly = await pages.page(
        SearchQuery(text: '咖啡', to: day),
        requestId: 'upper-only',
        vector: [1, 0],
      );
      expect(upperOnly.entries.map((hit) => hit.id), [
        'literal',
        'tea',
        'beans',
      ]);
      final lowerOnly = await pages.page(
        SearchQuery(text: '咖啡', from: day.add(const Duration(days: 1))),
        requestId: 'lower-only',
        vector: [1, 0],
      );
      expect(lowerOnly.knownTotal, 1024);
      expect(lowerOnly.semanticApproximate, isFalse);
      expect(lowerOnly.entries.take(3).map((hit) => hit.id), [
        'outside-0',
        'outside-1',
        'outside-10',
      ]);

      var scheduled = false;
      source.db.trace = SqliteTraceCallback(
        (event) {
          if (!scheduled &&
              event is SqliteTraceStatement &&
              event.sql?.contains('AS vector_payload') == true) {
            scheduled = true;
            scheduleMicrotask(() => pages.cancel('cancelled-date-range'));
          }
          return 0;
        },
        row: false,
        profile: false,
      );
      await expectLater(
        pages.page(
          SearchQuery(text: '不同表达', from: day, to: day),
          requestId: 'cancelled-date-range',
          vector: [0, 1],
        ),
        throwsA(isA<NotebookException>()),
      );
      expect(scheduled, isTrue);
      expect(index.sourceRecordsRead, inInclusiveRange(1, 64));

      var updated = false;
      source.db.trace = SqliteTraceCallback(
        (event) {
          if (!updated &&
              event is SqliteTraceStatement &&
              event.sql?.contains('AS vector_payload') == true) {
            updated = true;
            scheduleMicrotask(() => source.embedding('beans', 1, [0, 1]));
          }
          return 0;
        },
        row: false,
        profile: false,
      );
      final afterUpdate = await pages.page(
        SearchQuery(text: '不同表达', from: day, to: day),
        requestId: 'vector-changed',
        vector: [1, 0],
        semanticRequested: true,
      );
      expect(updated, isTrue);
      expect(afterUpdate.fallbackReason, isNotNull);
      expect(afterUpdate.knownTotal, 1);
      expect(afterUpdate.entries.single.id, 'tea');

      source.db.trace = null;
      final beforeSwitch = await pages.page(
        query,
        requestId: 'model-switch',
        vector: [1, 0],
        limit: 1,
      );
      expect(beforeSwitch.next, isNotNull);
      final oldModel = source.indexModelVersion;
      source.ensureIndexVersion('different-model');
      source.ensureIndexVersion(oldModel);
      final stalePage = await pages.page(
        query,
        requestId: 'model-switch',
        after: beforeSwitch.next,
      );
      expect(stalePage.reset, isTrue);
      expect(stalePage.entries, isEmpty);
      final afterSwitch = await pages.page(
        query,
        requestId: 'fresh-after-switch',
        vector: [1, 0],
        semanticRequested: true,
      );
      expect(afterSwitch.entries.single.id, 'literal');
      await index.waitForIndexing();
      expect(
        source.db.select('SELECT 1 FROM record_embeddings LIMIT 1'),
        isEmpty,
      );
    } finally {
      source.db.trace = null;
      pages.close();
      await index.close();
      source.close();
      await home.delete(recursive: true);
    }
  });

  test('10k persistent vectors: recall, selective postings, warm reopen', () async {
    const size = 10000, dimensions = 64;
    final home = await Directory.systemTemp.createTemp('nianxia-search-scale-');
    var source = RecordRepository(home);
    var index = SearchIndex(source, home);
    final random = Random(60261);
    List<double> noise() =>
        List.generate(dimensions, (_) => random.nextDouble() * 2 - 1);
    final centers = List.generate(40, (_) => unitVector(noise()));
    List<double> near(List<double> center) => unitVector([
      for (final v in center) v + (random.nextDouble() * 2 - 1) * .035,
    ]);
    final vectors = <List<double>>[];
    String id(int n) => n.toString().padLeft(6, '0');
    try {
      source.ensureIndexVersion('scale64-v1');
      source.transaction(() {
        for (var i = 0; i < size; i++) {
          final vector = near(centers[i % centers.length]);
          vectors.add(vector);
          source.insert(
            Record(
              id: id(i),
              body: i == 17 ? '特殊尾部灵感，中文关键词。' : '第$i条普通记录，保留本地灵感。',
              createdAt: DateTime.utc(2026, 1, 1),
              timezone: 'UTC',
              offsetMinutes: 0,
            ),
          );
          expect(source.embedding(id(i), 1, vector), isTrue);
        }
      });
      final cold = Stopwatch()..start();
      expect(
        (await index.search(
          '尾部灵感',
          null,
          null,
          null,
          'scale64-v1',
          null,
          false,
        )).single.record.id,
        id(17),
      );
      cold.stop();
      final graphBuild = Stopwatch()..start();
      var graphDone = false;
      final building = index.waitForIndexing().then((_) {
        graphDone = true;
      });
      await Future<void>.delayed(Duration.zero);
      final concurrent = await index.search(
        '尾部',
        null,
        null,
        null,
        'scale64-v1',
        null,
        false,
      );
      expect(concurrent.single.record.id, id(17));
      expect(
        graphDone,
        isFalse,
        reason: 'keyword query must not wait for graph construction',
      );
      await building;
      await index.waitForIndexing();
      graphBuild.stop();
      final linear = <int>[], indexed = <int>[];
      for (var trial = 0; trial < 10; trial++) {
        final q = trial.isEven ? '尾部' : '尾部灵感';
        var watch = Stopwatch()..start();
        final exact = await RecordSearchStore(source)
            .scan(q, null, null, null, 'scale64-v1', null, false);
        linear.add(watch.elapsedMicroseconds);
        watch = Stopwatch()..start();
        final found = await index.search(
          q,
          null,
          null,
          null,
          'scale64-v1',
          null,
          false,
        );
        indexed.add(watch.elapsedMicroseconds);
        expect(found.map((h) => h.record.id), exact.map((h) => h.record.id));
        expect(index.keywordCandidates, lessThan(size * .01));
        expect(index.sourceRecordsRead, lessThan(size * .01));
        expect(index.reconciledRecords, 0);
      }
      var recalled = 0, distances = 0;
      final semanticTimes = <int>[];
      for (var trial = 0; trial < 12; trial++) {
        final q = near(centers[(trial * 7) % centers.length]);
        double cosine(List<double> vector) {
          var sum = 0.0;
          for (var n = 0; n < dimensions; n++) {
            sum += q[n] * vector[n];
          }
          return sum;
        }

        final exact = List.generate(size, (i) => (id(i), cosine(vectors[i])))
          ..sort((a, b) => b.$2.compareTo(a.$2));
        final gold = exact.take(10).map((v) => v.$1).toSet();
        final watch = Stopwatch()..start();
        final found = await index.search(
          '另外一种含义',
          null,
          null,
          q,
          'scale64-v1',
          null,
          true,
        );
        semanticTimes.add(watch.elapsedMicroseconds);
        recalled += found
            .take(10)
            .where((h) => gold.contains(h.record.id))
            .length;
        distances += index.distanceEvaluations;
        expect(found.semanticUsed, isTrue);
        expect(found.semanticApproximate, isTrue);
        expect(found.fallbackReason, isNull);
        expect(found.length, lessThanOrEqualTo(128));
        expect(found.every((h) => h.record.vector == null), isTrue);
        expect(index.reconciledRecords, 0);
        expect(index.sourceRecordsRead, lessThanOrEqualTo(128));
      }
      expect(recalled / 120, greaterThanOrEqualTo(.95));
      expect(distances / 12, lessThan(size * .35));
      await index.close();
      source.close();
      source = RecordRepository(home);
      index = SearchIndex(source, home);
      final reopen = Stopwatch()..start();
      expect(
        (await index.search(
          '尾部',
          null,
          null,
          null,
          'scale64-v1',
          null,
          false,
        )).single.record.id,
        id(17),
      );
      reopen.stop();
      source.insert(
        Record(
          id: 'new',
          body: '新向量',
          createdAt: DateTime.utc(2026),
          timezone: 'UTC',
          offsetMinutes: 0,
        ),
      );
      source.embedding('new', 1, centers.first);
      expect(
        (await index.search(
          '新含义',
          null,
          null,
          centers.first,
          'scale64-v1',
          null,
          true,
        )).first.record.id,
        'new',
      );
      expect(index.reconciledRecords, lessThan(5));
      await index.close();
      var bytes = 0;
      await for (final file in home.list()) {
        if (file is File && file.path.contains('search-index.sqlite')) {
          bytes += await file.length();
        }
      }
      linear.sort();
      indexed.sort();
      semanticTimes.sort();
      // Synthetic host fixtures; neither device latency nor language quality.
      // ignore: avoid_print
      print(
        'Indexed search host 10k/64D: keyword cold=${cold.elapsedMilliseconds}ms, graph first=${graphBuild.elapsedMilliseconds}ms, reopen=${reopen.elapsedMilliseconds}ms, cache=$bytes bytes, keyword scan/index p95=${linear[9] / 1000}/${indexed[9] / 1000}ms, semantic p95=${semanticTimes[11] / 1000}ms, Recall@10=${recalled / 120}, mean distances=${distances / 12}',
      );
    } finally {
      await index.close();
      source.close();
      await home.delete(recursive: true);
    }
  }, timeout: const Timeout(Duration(minutes: 3)));
}
