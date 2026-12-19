// Measures an isolated, generated fixture with the real SQLite paging path.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:nianxia/data/record_repository.dart';
import 'package:nianxia/data/search_index.dart';
import 'package:nianxia/data/search_paging_store.dart';
import 'package:nianxia/domain/record.dart';
import 'package:nianxia/domain/search_page.dart';
import 'package:nianxia/domain/semantic_vector.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

const _fixturePrefix = 'nianxia-date-range-bench-';
const _marker = 'synthetic-date-search.json';
const _dimension = 512;
const _model = 'synthetic-date-range-512-v1';
final _inside = DateTime.utc(2026, 11, 26);
final _outside = DateTime.utc(2026, 11, 27);

typedef _Fixture = ({Directory home, int records});
typedef _Scenario = ({String name, int axis, DateTime? from, DateTime? to});

List<_Scenario> _scenarios() => [
  (name: 'rangeNeedle', axis: 0, from: _inside, to: _inside),
  (name: 'rangeDense', axis: 1, from: _inside, to: _inside),
  (name: 'allDatesDense', axis: 1, from: _inside, to: _outside),
  (name: 'unfilteredControl', axis: 0, from: null, to: null),
];

Future<void> main(List<String> args) async {
  final Map<String, Object?> report;
  switch (args) {
    case ['prepare', final count]:
      await _prepare(int.parse(count));
      return;
    case ['measure', final folder]:
      report = await _measure(await _fixture(folder), 'mixed');
    case ['measure-isolated', final folder, final group]:
      report = await _measureIsolated(await _fixture(folder), group);
    case ['_oracle', final folder]:
      report = await _oracle(await _fixture(folder));
    case ['_query', final folder, final group, final encodedGold]:
      report = await _measure(
        await _fixture(folder),
        group,
        gold: (jsonDecode(encodedGold) as Map<String, dynamic>).map(
          (name, ids) => MapEntry(name, (ids as List).cast<String>().toSet()),
        ),
      );
    default:
      throw ArgumentError(
        'Use prepare RECORDS, measure FIXTURE, or '
        'measure-isolated FIXTURE mixed|dated|ann',
      );
  }
  stdout.writeln(jsonEncode(report));
}

Future<void> _prepare(int count) async {
  if (count < 1000 || count > 100000) {
    throw RangeError.range(count, 1000, 100000);
  }
  final home = await Directory.systemTemp.createTemp(_fixturePrefix);
  final fixture = home.resolveSymbolicLinksSync();
  final random = Random(281126);
  final source = RecordRepository(home);
  final index = SearchIndex(source, home);
  final setup = Stopwatch()..start();
  try {
    source.ensureIndexVersion(_model);
    source.transaction(() {
      for (var i = 0; i < count; i++) {
        final inside = i < count * 0.38;
        final id = '00000000-0000-4000-8000-${i.toString().padLeft(12, '0')}';
        final vector = Float32List(_dimension);
        final x = inside ? (i % 127 == 0 ? .70 + (i % 11) * .02 : 0.04) : .98;
        vector[0] = x;
        vector[1] = sqrt(1 - x * x);
        for (var j = 2; j < _dimension; j++) {
          vector[j] = (random.nextDouble() - .5) * .04;
        }
        source.insert(
          Record(
            id: id,
            body: '第$i条记录，${'保留这次讨论的上下文和行动。' * 7}',
            createdAt: (inside ? _inside : _outside).add(
              Duration(microseconds: i),
            ),
            timezone: 'Asia/Shanghai',
            offsetMinutes: 480,
          ),
        );
        if (!source.embedding(id, 1, vector)) {
          throw StateError('Could not seed fixture embedding');
        }
      }
    });
    await index.waitForIndexing();
    await File(p.join(fixture, _marker)).writeAsString(
      jsonEncode({
        'fixture': fixture,
        'records': count,
        'dimensions': _dimension,
      }),
      flush: true,
    );
    stdout.writeln(
      jsonEncode({'fixture': fixture, 'prepareMs': setup.elapsedMilliseconds}),
    );
  } finally {
    await index.close();
    source.close();
  }
}

Future<_Fixture> _fixture(String folder) async {
  final home = Directory(Directory(folder).resolveSymbolicLinksSync());
  final marker = File(p.join(home.path, _marker));
  if (!p.isWithin(Directory.systemTemp.resolveSymbolicLinksSync(), home.path) ||
      !p.basename(home.path).startsWith(_fixturePrefix) ||
      FileSystemEntity.typeSync(marker.path, followLinks: false) !=
          FileSystemEntityType.file ||
      marker.lengthSync() > 1024 ||
      FileSystemEntity.typeSync(
            p.join(home.path, 'records.sqlite'),
            followLinks: false,
          ) !=
          FileSystemEntityType.file) {
    throw StateError(
      'Refusing a directory outside the generated fixture scope',
    );
  }
  for (final name in [
    'records.sqlite-wal',
    'records.sqlite-shm',
    'search-index.sqlite-wal',
    'search-index.sqlite-shm',
  ]) {
    _requirePath(home, name, FileSystemEntityType.file);
  }
  _requirePath(home, 'search-pages', FileSystemEntityType.directory);
  final facts = jsonDecode(await marker.readAsString()) as Map<String, dynamic>;
  final records = facts['records'];
  if (facts['fixture'] != home.path ||
      facts['dimensions'] != _dimension ||
      records is! int ||
      records < 1000 ||
      records > 100000) {
    throw StateError('Invalid fixture marker');
  }
  return (home: home, records: records);
}

void _requirePath(Directory home, String name, FileSystemEntityType expected) {
  final type = FileSystemEntity.typeSync(
    p.join(home.path, name),
    followLinks: false,
  );
  if (type != FileSystemEntityType.notFound && type != expected) {
    throw StateError('Unsafe generated fixture path: $name');
  }
}

void _requireReadyGraph(_Fixture fixture) {
  final path = p.join(fixture.home.path, 'search-index.sqlite');
  if (FileSystemEntity.typeSync(path, followLinks: false) !=
      FileSystemEntityType.file) {
    throw StateError('An already built index is required for isolation');
  }
  final db = sqlite3.open(path, mode: OpenMode.readOnly);
  try {
    final count = db.select(
      'SELECT count(*) AS total, '
      'sum(dimension=? AND vector_key IS NOT NULL) AS ready FROM docs',
      [_dimension],
    ).single;
    final model = db.select("SELECT value FROM metadata WHERE key='model'");
    if (count['total'] != fixture.records ||
        count['ready'] != fixture.records ||
        model.singleOrNull?['value'] != _model ||
        db.select('SELECT 1 FROM pending_vectors LIMIT 1').isNotEmpty) {
      throw StateError('A completed index is required for isolation');
    }
  } finally {
    db.close();
  }
}

List<_Scenario> _workload(String group) {
  final cases = _scenarios();
  return switch (group) {
    'mixed' => cases,
    'dated' => cases.where((c) => c.from != null).toList(),
    'ann' => cases.where((c) => c.from == null).toList(),
    _ => throw ArgumentError.value(group, 'group', 'Use mixed, dated or ann'),
  };
}

Map<String, Object> _memory() => {
  'rssBytes': ProcessInfo.currentRss,
  'peakRssBytes': ProcessInfo.maxRss,
};

Future<String> _sourceHash(Directory home) async =>
    (await sha256
            .bind(File(p.join(home.path, 'records.sqlite')).openRead())
            .first)
        .toString();

Future<String> _closedSourceHash(Directory home) {
  final wal = File(p.join(home.path, 'records.sqlite-wal'));
  final type = FileSystemEntity.typeSync(wal.path, followLinks: false);
  if (type != FileSystemEntityType.notFound &&
      (type != FileSystemEntityType.file || wal.lengthSync() != 0)) {
    throw StateError('The generated fixture must be closed and checkpointed');
  }
  return _sourceHash(home);
}

Map<String, Set<String>> _collectGold(RecordRepository source, int expected) {
  if (source.indexModelVersion != _model) {
    throw StateError('Unexpected source model');
  }
  final cases = _scenarios();
  final gold = {for (final c in cases) c.name: <(String, double)>[]};
  String? after;
  var total = 0;
  while (true) {
    final records = source.searchPage(after: after, includeVectors: true);
    if (records.isEmpty) break;
    for (final record in records) {
      total++;
      final day = searchDayKey(record.recordedLocal);
      final vector = unitVector(record.vector!);
      for (final c in cases) {
        if (c.from != null && day < searchDayKey(c.from!) ||
            c.to != null && day > searchDayKey(c.to!)) {
          continue;
        }
        final score = vector[c.axis];
        if (score < .60) continue;
        final best = gold[c.name]!;
        if (best.length == 10 && score <= best.last.$2) continue;
        if (best.length == 10) best.removeLast();
        best.add((record.id, score));
        best.sort((a, b) => b.$2.compareTo(a.$2));
      }
    }
    after = records.last.id;
  }
  if (total != expected) throw StateError('Unexpected source row count');
  return gold.map(
    (name, best) => MapEntry(name, best.map((v) => v.$1).toSet()),
  );
}

Future<Map<String, Object>> _oracle(_Fixture fixture) async {
  final source = RecordRepository(fixture.home);
  final Map<String, Set<String>> gold;
  try {
    gold = _collectGold(source, fixture.records);
  } finally {
    source.close();
  }
  return {
    'pid': pid,
    'records': fixture.records,
    'gold': gold.map((name, ids) => MapEntry(name, ids.toList())),
    'memoryAfterClose': _memory(),
  };
}

Future<Map<String, dynamic>> _worker(List<String> args) async {
  final result = await Process.run(Platform.resolvedExecutable, [
    if (Platform.script.path.endsWith('.dart')) ...[
      'run',
      Platform.script.toFilePath(),
    ],
    ...args,
  ]);
  if (result.exitCode != 0) {
    throw StateError('Benchmark worker ${args.first} failed: ${result.stderr}');
  }
  final report = jsonDecode(result.stdout as String) as Map<String, dynamic>;
  if (report['pid'] == pid || report['pid'] is! int) {
    throw StateError('Expected results from a separate benchmark process');
  }
  return report;
}

Future<Map<String, Object?>> _measureIsolated(
  _Fixture fixture,
  String group,
) async {
  _workload(group);
  final before = await _closedSourceHash(fixture.home);
  _requireReadyGraph(fixture);
  final oracle = await _worker(['_oracle', fixture.home.path]);
  final query = await _worker([
    '_query',
    fixture.home.path,
    group,
    jsonEncode(oracle['gold']),
  ]);
  final after = await _closedSourceHash(fixture.home);
  if (before != after ||
      oracle['records'] != fixture.records ||
      query['records'] != fixture.records) {
    throw StateError('Source fixture changed across benchmark workers');
  }
  return {
    ...query,
    'controllerPid': pid,
    'sourceSha256Before': before,
    'sourceSha256After': after,
    'oraclePid': oracle['pid'],
    'oracleMemoryAfterClose': oracle['memoryAfterClose'],
  };
}

Future<Map<String, Object?>> _measure(
  _Fixture fixture,
  String group, {
  Map<String, Set<String>>? gold,
}) async {
  final cases = _workload(group);
  final isolated = gold != null;
  final phaseMemory = {'beforeOpen': _memory()};
  final source = RecordRepository(fixture.home);
  final index = SearchIndex(source, fixture.home);
  final pages = SearchPagingStore(source, index, fixture.home);
  final results = {for (final c in cases) c.name: <Map<String, Object?>>[]};
  final vectors = {
    for (final c in cases) c.name: Float64List(_dimension)..[c.axis] = 1,
  };
  Timer? rssSampler;
  final Map<String, Object?> report;
  try {
    if (source.indexModelVersion != _model) {
      throw StateError('Unexpected source model');
    }
    await index.waitForIndexing();
    phaseMemory['indexReady'] = _memory();
    String? before;
    if (!isolated) {
      source.db.execute('PRAGMA wal_checkpoint(TRUNCATE)');
      before = await _sourceHash(fixture.home);
    }
    final expected = gold ?? _collectGold(source, fixture.records);
    if (cases.any((c) => !expected.containsKey(c.name))) {
      throw StateError('Missing exact-match reference');
    }
    phaseMemory['beforeQueries'] = _memory();
    final baseline = ProcessInfo.currentRss;
    var peak = baseline;
    rssSampler = Timer.periodic(const Duration(milliseconds: 10), (_) {
      peak = max(peak, ProcessInfo.currentRss);
    });
    for (var i = 0; i < 20; i++) {
      for (final c in cases) {
        final q = SearchQuery(text: '同一主题的另一种表达', from: c.from, to: c.to);
        final watch = Stopwatch()..start();
        final result = await pages.page(
          q,
          requestId: '${c.name}-$i',
          vector: vectors[c.name],
          semanticRequested: true,
        );
        watch.stop();
        if (result.reset || result.fallbackReason != null) {
          throw StateError('Expected ready, unmodified index');
        }
        final ids = result.entries.take(10).map((hit) => hit.id).toList();
        final reference = expected[c.name]!;
        results[c.name]!.add({
          'elapsedUs': watch.elapsedMicroseconds,
          'knownTotal': result.knownTotal,
          'top10Ids': ids,
          'recallHitsAt10': ids.where(reference.contains).length,
          'goldAt10': reference.length,
          'approximate': result.semanticApproximate,
          'sourceRecordsRead': index.sourceRecordsRead,
          'annDistanceEvaluations': index.distanceEvaluations,
        });
      }
    }
    rssSampler.cancel();
    phaseMemory['afterQueries'] = _memory();
    if (!isolated) {
      source.db.execute('PRAGMA wal_checkpoint(TRUNCATE)');
      if (before != await _sourceHash(fixture.home)) {
        throw StateError('Source database changed');
      }
      phaseMemory['afterSourceHash'] = _memory();
    }
    report = {
      'pid': pid,
      'harness': isolated ? 'isolated' : 'coupled',
      'workload': group,
      'mode': const bool.fromEnvironment('dart.vm.product') ? 'AOT' : 'JIT',
      'platform': Platform.operatingSystem,
      'records': fixture.records,
      'dimensions': _dimension,
      'sqlite': source.db
          .select('SELECT sqlite_version()')
          .single
          .values
          .single,
      if (before != null) ...{
        'sourceSha256Before': before,
        'sourceSha256After': before,
      },
      'rssBeforeSamples': baseline,
      'rssSampledMax': peak,
      'phaseMemory': phaseMemory,
      'scenarios': results,
    };
  } finally {
    rssSampler?.cancel();
    try {
      pages.close();
    } finally {
      try {
        await index.close();
      } finally {
        source.close();
      }
    }
  }
  phaseMemory['afterClose'] = _memory();
  return report;
}
