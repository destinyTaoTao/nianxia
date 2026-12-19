import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:nianxia/data/compact_graph_store.dart';
import 'package:nianxia/data/hnsw.dart';
import 'package:sqlite3/sqlite3.dart';

void main(List<String> args) {
  final root = Directory(args.single).resolveSymbolicLinksSync();
  final marker = jsonDecode(
    File('$root/synthetic-date-search.json').readAsStringSync(),
  ) as Map<String, dynamic>;
  if (marker['fixture'] != root ||
      marker['dimensions'] != 512 ||
      marker['records'] != 100000) {
    throw StateError('Expected the 100k synthetic date-search fixture');
  }
  final sidecar = '$root/search-index.sqlite';
  if (FileSystemEntity.typeSync(sidecar, followLinks: false) !=
      FileSystemEntityType.file) {
    throw StateError('Expected a local prebuilt search sidecar');
  }
  final queries = [
    Float64List(512)..[0] = 1,
    Float64List(512)..[1] = 1,
    Float64List(512)
      ..[0] = 1
      ..[1] = 1,
    Float64List(512)
      ..[0] = -0.8
      ..[1] = 1,
    Float64List(512)
      ..[0] = 0.8
      ..[1] = -1,
    Float64List(512)
      ..[0] = 0.4
      ..[1] = 0.8
      ..[200] = 0.3,
    Float64List(512)
      ..[0] = 0.9
      ..[1] = 0.7
      ..[430] = 0.8,
    Float64List(512)
      ..[0] = 0.3
      ..[1] = 0.9
      ..[300] = 0.2,
  ];
  final db = sqlite3.open(sidecar, mode: OpenMode.readOnly);
  try {
    db.execute('PRAGMA cache_size=-2048');
    final store = CompactGraphStore(db, 512);
    try {
      final index = HnswIndex(store);
      final results = [
        for (var i = 0; i < queries.length; i++)
          _fingerprint(i, index.search(queries[i], limit: 128, ef: 200)),
      ];
      stdout.writeln(jsonEncode(results));
    } finally {
      store.close();
    }
  } finally {
    db.close();
  }
}

Map<String, Object> _fingerprint(int query, HnswResult result) {
  final bits = ByteData(8);
  final entries = [
    for (final match in result.matches)
      [
        match.key,
        base64Encode(
          (bits..setFloat64(0, match.cosine, Endian.big)).buffer.asUint8List(),
        ),
      ],
  ];
  return {
    'query': query,
    'distanceEvaluations': result.distanceEvaluations,
    'matches': entries.length,
    'orderedKeysAndScoreBitsSha256': sha256
        .convert(utf8.encode(jsonEncode(entries)))
        .toString(),
  };
}
