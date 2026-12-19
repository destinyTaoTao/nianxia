import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:nianxia/app/notebook.dart';
import 'package:nianxia/data/record_repository.dart';
import 'package:nianxia/domain/ports.dart';
import 'package:nianxia/domain/search_page.dart';

import 'timing_distribution.dart';

/// One thousand near-duplicates, with only one combination of job number
/// and model matching each question. Unlike the keyword load test, every
/// source document gets its own encoding and no literal occurrence can win.
Future<Map<String, int>> measureCrowdedSearch(
  Embedder models,
  String version,
) async {
  final home = await Directory.systemTemp.createTemp('nx-crowded-');
  try {
    final book = await Notebook.open(home);
    try {
      await book.setSearchModelVersion(version);
      final index = Stopwatch()..start();
      await _fixtures(home, models);
      await book.repository.waitForSearchIndex();
      index.stop();
      Future<SearchPage> find(
        int job, {
        bool related = false,
        bool dated = false,
      }) async {
        final query = SearchQuery(
          text: '工单$job那台 R560Pro 收音机更换调谐旋钮花了多少钱？',
          from: dated ? DateTime.utc(2026) : null,
          to: dated ? DateTime.utc(2026) : null,
          matchMode: related
              ? SearchMatchMode.related
              : SearchMatchMode.standard,
        );
        return book.searchPage(query, embedder: models);
      }

      final first = Stopwatch()..start();
      final cold = await find(240);
      first.stop();
      _expectJob(cold, 240);
      final warm = <int>[];
      for (var i = 0; i < 20; i++) {
        final job = 241 + 23 * i;
        final timer = Stopwatch()..start();
        final result = await find(job);
        timer.stop();
        warm.add(timer.elapsedMicroseconds);
        _expectJob(result, job);
        final exact = await find(job, dated: true);
        expect(exact.semanticApproximate, isFalse);
        _expectJob(exact, job);
      }
      final missing = await find(930);
      expect(missing.semanticUsed, isTrue);
      expect(missing.fallbackReason, isNull);
      expect(missing.knownTotal, 0);
      expect(missing.entries, isEmpty);
      final related = await find(240, related: true);
      expect(related.semanticApproximate, isTrue);
      expect(related.knownTotal, 128);
      final all = await find(240, related: true, dated: true);
      expect(all.semanticApproximate, isFalse);
      expect(all.knownTotal, 1000);
      expect(all.entries, hasLength(40));
      expect(all.next, isNotNull);
      // The keyword scope must still return both literal job variants
      // without pulling in the other 998 near-duplicates.
      final original = await book.searchPage(
        SearchQuery(text: '工单240', matchMode: SearchMatchMode.keyword),
        embedder: models,
      );
      expect(original.semanticUsed, isFalse);
      expect(original.fallbackReason, isNull);
      expect(original.knownTotal, 2);
      expect(
        original.entries.map((e) => e.id),
        unorderedEquals(['work-240-Pro', 'work-240-Plus']),
      );
      expect(
        original.entries.map((e) => e.kind),
        everyElement(MatchKind.keyword),
      );
      return {
        'crowdedSourceRows': 1000,
        'crowdedKeyword': original.knownTotal!,
        'crowdedRelated': all.knownTotal!,
        'crowdedSamples': warm.length,
        'crowdedMissing': missing.knownTotal!,
        'crowdedPrepareUs': index.elapsedMicroseconds,
        'crowdedInitialUs': first.elapsedMicroseconds,
        ...timingDistribution('warmCrowded', warm),
      };
    } finally {
      await book.close();
    }
  } finally {
    await home.delete(recursive: true);
  }
}

void _expectJob(SearchPage page, int job) {
  expect(page.semanticUsed, isTrue);
  expect(page.fallbackReason, isNull);
  expect(page.knownTotal, 1, reason: 'work order $job');
  expect(page.entries.single.id, 'work-$job-Pro');
  expect(page.entries.single.kind, MatchKind.semantic);
  expect(page.next, isNull);
}

Future<void> _fixtures(Directory home, Embedder models) async {
  final source = RecordRepository(home);
  try {
    // Keep the batch bounded. Do not hold a SQLite transaction across inference.
    for (var offset = 0; offset < 1000; offset += 50) {
      final batch = <(Record, List<double>)>[];
      for (var i = offset; i < offset + 50; i++) {
        final job = 240 + i ~/ 2;
        final model = i.isEven ? 'Pro' : 'Plus';
        final record = Record(
          id: 'work-$job-$model',
          body: '工单$job。便携收音机 R-560 $model 左侧拨轮松了，更换调谐旋钮，实付 ${40 + i % 80} 元。',
          createdAt: DateTime.utc(2026).add(Duration(seconds: i)),
          timezone: 'UTC',
          offsetMinutes: 0,
        );
        batch.add((record, await models.embed(record.body, query: false)));
      }
      source.transaction(() {
        for (final (entry, vector) in batch) {
          source.insert(entry);
          expect(source.embedding(entry.id, 1, vector), isTrue);
        }
      });
    }
  } finally {
    source.close();
  }
}
