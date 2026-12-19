// Synthetic SQLite fixtures only. Run from the project root with `dart run`.
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:nianxia/data/record_repository.dart';
import 'package:nianxia/domain/record.dart';
import 'package:nianxia/domain/record_page.dart';
import 'package:sqlite3/sqlite3.dart';

Future<void> main(List<String> args) async {
  final options = [...args];
  final compareRefresh = options.remove('--refresh');
  final count = options.isEmpty ? 100000 : int.parse(options.single);
  if (count < 100) throw ArgumentError.value(count, 'records', 'at least 100');
  final scenarios = <Map<String, Object?>>[];
  for (final tied in [false, if (!compareRefresh) true]) {
    final home = await Directory.systemTemp.createTemp(
      'nx-timeline-synthetic-',
    );
    final source = RecordRepository(home);
    try {
      source.transaction(() {
        for (var i = 0; i < count; i++) {
          source.insert(
            Record(
              id: i.toString().padLeft(8, '0'),
              body: '合成便笺\n${'用于检验时间线组成。' * 24}',
              createdAt: DateTime.utc(2026)
                  .add(Duration(seconds: tied ? 0 : i ~/ 8)),
              timezone: 'UTC',
              offsetMinutes: 0,
              favorite: i % 4 == 0,
            ),
          );
        }
      });
      if (compareRefresh) {
        scenarios.addAll(benchmarkRefresh(source, count));
        continue;
      }
      source.db.execute('PRAGMA wal_checkpoint(TRUNCATE)');
      final file = File('${home.path}/records.sqlite');
      final before = await sha256.bind(file.openRead()).first;
      for (final favorites in [false, true]) {
        final expected = source.db.select('''SELECT id,created_at FROM records
          WHERE ${favorites ? 'favorite=1' : 'parent_id IS NULL'}
          ORDER BY created_at DESC,id''');
        final anchor = expected[(expected.length * 0.9).floor()];
        final deep = RecordCursor(
          anchor['created_at'] as String,
          anchor['id'] as String,
        );
        final plans = <String>[];
        final statements = <String>[];
        source.db.trace = SqliteTraceCallback(
          (event) {
            if (event is SqliteTraceStatement && event.sql != null) {
              statements.add(event.sql!);
            }
            return 0;
          },
          row: false,
          profile: false,
        );
        source.page(after: deep, favorites: favorites);
        source.db.trace = null;
        for (final sql in statements) {
          final placeholders = '?'.allMatches(sql).length;
          plans.addAll(
            source.db
                .select(
                  'EXPLAIN QUERY PLAN $sql',
                  List<Object?>.filled(placeholders, ''),
                )
                .map((row) => row['detail'] as String),
          );
        }

        int medianPageUs(RecordCursor? after) {
          final samples = <int>[];
          for (var run = 0; run < 21; run++) {
            final watch = Stopwatch()..start();
            source.page(after: after, favorites: favorites);
            samples.add(watch.elapsedMicroseconds);
          }
          samples.sort();
          return samples[samples.length ~/ 2];
        }

        final firstUs = medianPageUs(null);
        final deepUs = medianPageUs(deep);
        final watch = Stopwatch()..start();
        var returned = 0, pages = 0;
        RecordCursor? after;
        do {
          final page = source.page(after: after, favorites: favorites);
          if (page.reset) throw StateError('Stable fixture reset');
          for (final entry in page.entries) {
            if (entry.record.id != expected[returned++]['id']) {
              throw StateError('Unexpected page order or duplicate row');
            }
          }
          pages++;
          after = page.next;
        } while (after != null);
        watch.stop();
        if (returned != expected.length) {
          throw StateError('Incomplete traversal');
        }
        final afterHash = await sha256.bind(file.openRead()).first;
        if (before != afterHash) throw StateError('Source database changed');

        scenarios.add({
          'allTimestampsTied': tied,
          'favoritesOnly': favorites,
          'rows': returned,
          'pages': pages,
          'medianFirstPageUs': firstUs,
          'medianDeepPageUs': deepUs,
          'traversalMs': watch.elapsedMilliseconds,
          'sourceSha256': before.toString(),
          'deepPageQueryPlan': plans,
        });
      }
    } finally {
      source.close();
      await home.delete(recursive: true);
    }
  }
  stdout.writeln(
    const JsonEncoder.withIndent('  ').convert({
      'platform': Platform.operatingSystem,
      'sqlite': sqlite3.version.libVersion,
      'syntheticRecords': count,
      'scenarios': scenarios,
    }),
  );
}

List<Map<String, Object?>> benchmarkRefresh(
  RecordRepository source,
  int count,
) {
  const samples = 7;
  final results = <Map<String, Object?>>[];
  for (final depth in {400, 10000, count}.where((value) => value <= count)) {
    final row = source.db
        .select(
          '''SELECT id FROM records WHERE parent_id IS NULL
      ORDER BY created_at DESC,id LIMIT 1 OFFSET ?''',
          [depth ~/ 2],
        )
        .single;
    final id = row['id'] as String;
    final fullSamples = <int>[], updateSamples = <int>[];
    var pages = 0, fullEntries = 0;
    for (var run = 0; run < samples; run++) {
      final oldGeneration = source.page(limit: 1).generation;
      final newBody = '第 ${run + 1} 次合成编辑';
      source.edit(id, newBody, source.get(id)!.revision);

      final updateWatch = Stopwatch()..start();
      final update = source.timelineUpdate(oldGeneration)!;
      updateSamples.add(updateWatch.elapsedMicroseconds);

      final fullWatch = Stopwatch()..start();
      pages = 0;
      fullEntries = 0;
      RecordCursor? after;
      int? generation;
      Record? refreshed;
      do {
        final page = source.page(after: after, generation: generation);
        if (page.reset) throw StateError('Stable fixture reset');
        for (final entry in page.entries) {
          if (entry.record.id == id) refreshed = entry.record;
        }
        pages++;
        fullEntries += page.entries.length;
        generation = page.generation;
        after = page.next;
      } while (fullEntries < depth && after != null);
      fullSamples.add(fullWatch.elapsedMicroseconds);

      final patched = update.entries.single.record;
      if (patched.id != id ||
          patched.body != newBody ||
          refreshed?.revision != patched.revision ||
          refreshed?.body != patched.body ||
          generation != update.generation) {
        throw StateError('Localized update differs from a full window read');
      }
    }
    fullSamples.sort();
    updateSamples.sort();
    results.add({
      'requestedWindowRows': depth,
      'fullRefreshPageRequests': pages,
      'fullRefreshReadRows': fullEntries,
      'localUpdateRequests': 1,
      'localUpdateReadRows': 1,
      'fullRefreshMedianUs': fullSamples[samples ~/ 2],
      'localUpdateMedianUs': updateSamples[samples ~/ 2],
      'samples': samples,
    });
  }
  return results;
}
