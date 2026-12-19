// Checks the scores and order of the real paging ranks against a source scan.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:nianxia/data/record_repository.dart';
import 'package:nianxia/data/search_index.dart';
import 'package:nianxia/data/search_paging_store.dart';
import 'package:nianxia/domain/search_page.dart';
import 'package:nianxia/domain/semantic_vector.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

typedef _Rank = ({String id, int createdAt, double score});

const _model = 'synthetic-date-range-512-v1';

int _compare(_Rank a, _Rank b) {
  final score = b.score.compareTo(a.score);
  if (score != 0) return score;
  final time = b.createdAt.compareTo(a.createdAt);
  return time != 0 ? time : a.id.compareTo(b.id);
}

Uint8List _bits(double score) =>
    (ByteData(8)..setFloat64(0, score, Endian.big)).buffer.asUint8List();

Float64List _axis(int index) => Float64List(512)..[index] = 1;

Float64List _dense() {
  final values = Float64List(512);
  for (var i = 0; i < values.length; i++) {
    values[i] = (i.isEven ? 1 : -1) * (1 + (i * 73) % 89) / 4096;
  }
  values[0] = 0.15;
  values[1] = 1;
  return unitVector(values) as Float64List;
}

Future<void> main(List<String> args) async {
  final home = Directory(Directory(args.single).resolveSymbolicLinksSync());
  final marker = File(p.join(home.path, 'synthetic-date-search.json'));
  final mainDb = p.join(home.path, 'records.sqlite');
  if (!p.isWithin(Directory.systemTemp.resolveSymbolicLinksSync(), home.path) ||
      !p.basename(home.path).startsWith('nianxia-date-range-bench-') ||
      FileSystemEntity.typeSync(marker.path, followLinks: false) !=
          FileSystemEntityType.file ||
      marker.lengthSync() > 1024 ||
      FileSystemEntity.typeSync(mainDb, followLinks: false) !=
          FileSystemEntityType.file) {
    throw StateError('Refusing a non-fixture directory');
  }
  final facts = jsonDecode(marker.readAsStringSync()) as Map<String, dynamic>;
  final count = facts['records'];
  if (facts['fixture'] != home.path ||
      facts['dimensions'] != 512 ||
      count is! int ||
      count < 1000 ||
      count > 100000) {
    throw StateError('Unexpected fixture marker');
  }
  for (final (path, expected) in [
    ('records.sqlite-wal', FileSystemEntityType.file),
    ('records.sqlite-shm', FileSystemEntityType.file),
    ('search-index.sqlite', FileSystemEntityType.file),
    ('search-index.sqlite-wal', FileSystemEntityType.file),
    ('search-index.sqlite-shm', FileSystemEntityType.file),
    ('search-pages', FileSystemEntityType.directory),
  ]) {
    final type = FileSystemEntity.typeSync(
      p.join(home.path, path),
      followLinks: false,
    );
    if (type != FileSystemEntityType.notFound && type != expected) {
      throw StateError('Unsafe fixture path: $path');
    }
  }
  final preflight = sqlite3.open(mainDb, mode: OpenMode.readOnly);
  try {
    final models = preflight.select(
      "SELECT value FROM metadata WHERE key='search_model'",
    );
    if (models.singleOrNull?['value'] != _model) {
      throw StateError('Unexpected model');
    }
  } finally {
    preflight.close();
  }

  final from = DateTime.utc(2026, 11, 26);
  final through = DateTime.utc(2026, 11, 27);
  final cases = [
    (name: 'rangeNeedle', to: from, vector: _axis(0)),
    (name: 'rangeDense', to: from, vector: _axis(1)),
    (name: 'allDatesDense', to: through, vector: _axis(1)),
    (name: 'denseQuery', to: through, vector: _dense()),
  ];
  final source = RecordRepository(home);
  final index = SearchIndex(source, home);
  final pages = SearchPagingStore(source, index, home);
  try {
    if (source.indexModelVersion != _model) {
      throw StateError('Unexpected model');
    }
    await index.waitForIndexing();
    final gold = {for (final c in cases) c.name: <_Rank>[]};
    String? after;
    var recordsRead = 0;
    while (true) {
      final records = source.searchPage(after: after, includeVectors: true);
      if (records.isEmpty) break;
      for (final record in records) {
        recordsRead++;
        final local = record.recordedLocal;
        final day = DateTime.utc(local.year, local.month, local.day);
        final values = unitVector(record.vector!);
        for (final c in cases) {
          if (day.isBefore(from) || day.isAfter(c.to)) continue;
          var score = 0.0;
          for (var i = 0; i < values.length; i++) {
            score += values[i] * c.vector[i];
          }
          if (score < .60) continue;
          gold[c.name]!.add((
            id: record.id,
            createdAt: record.createdAt.microsecondsSinceEpoch,
            score: score,
          ));
        }
      }
      after = records.last.id;
    }
    if (recordsRead != count) throw StateError('Fixture row count');
    final receipts = <String, Object>{};
    for (final c in cases) {
      final query = SearchQuery(text: '同一主题的另一种表达', from: from, to: c.to);
      final page = await pages.page(
        query,
        requestId: c.name,
        vector: c.vector,
        semanticRequested: true,
      );
      final expected = (gold[c.name]!..sort(_compare)).take(1024).toList();
      if (page.reset ||
          page.semanticApproximate ||
          page.fallbackReason != null ||
          page.knownTotal != expected.length) {
        throw StateError('Unexpected result metadata for ${c.name}');
      }
      final session = Directory(p.join(home.path, 'search-pages'))
          .listSync(followLinks: false)
          .whereType<Directory>()
          .single;
      final scratch = sqlite3.open(
        p.join(session.path, 'ranks.sqlite'),
        mode: OpenMode.readOnly,
      );
      try {
        final ranked = scratch.select(
          '''SELECT id,-time_key AS time,-score_key AS score FROM ranked
          WHERE query_id=? ORDER BY score_key,time_key,id''',
          [c.name],
        );
        if (ranked.length != expected.length) throw StateError('Missing ranks');
        final digestInput = BytesBuilder(copy: false);
        for (var i = 0; i < ranked.length; i++) {
          final row = ranked[i], target = expected[i];
          final scoreBits = _bits((row['score'] as num).toDouble());
          if (row['id'] != target.id ||
              row['time'] != target.createdAt ||
              base64.encode(scoreBits) != base64.encode(_bits(target.score))) {
            throw StateError('Rank or score mismatch for ${c.name} at $i');
          }
          digestInput
            ..add(utf8.encode(target.id))
            ..addByte(0)
            ..add(scoreBits);
        }
        receipts[c.name] = {
          'ranksCompared': ranked.length,
          'rankAndScoreSha256': sha256
              .convert(digestInput.takeBytes())
              .toString(),
        };
      } finally {
        scratch.close();
      }
    }
    stdout.writeln(jsonEncode({'recordsRead': recordsRead, 'cases': receipts}));
  } finally {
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
}
