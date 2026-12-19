// Synthetic-only benchmark. The create command requires an empty directory.
// The decode command accepts only a directory produced by this benchmark.
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:crypto/crypto.dart';
import 'package:nianxia/data/backup_codec.dart';
import 'package:nianxia/data/record_repository.dart';
import 'package:nianxia/domain/record.dart';

Future<void> main(List<String> args) async {
  if (args.length != 3 || !const ['create', 'decode'].contains(args[0])) {
    throw ArgumentError('Usage: create|decode <records> <fixture directory>');
  }
  final mode = args[0];
  final count = int.parse(args[1]);
  if (count < 1 || count > 100000) throw RangeError.range(count, 1, 100000);
  final home = Directory(args[2]);
  if (FileSystemEntity.typeSync(home.path, followLinks: false) !=
      FileSystemEntityType.directory) {
    throw ArgumentError('Fixture directory must exist and be a directory');
  }
  final archive = File('${home.path}/fixture.zip');
  final marker = File('${home.path}/SYNTHETIC_BACKUP_BENCHMARK');
  final port = ReceivePort()..listen((_) {});
  try {
    if (mode == 'create') {
      if (home.listSync(followLinks: false).isNotEmpty) {
        throw ArgumentError('Fixture directory must be empty');
      }
      final repository = RecordRepository(home);
      try {
        repository.transaction(() {
          for (var i = 0; i < count; i++) {
            final numeric = i.toRadixString(16).padLeft(12, '0');
            repository.insert(
              Record(
                id: '00000000-0000-4000-8000-$numeric',
                body: '合成手记 $i。${'本地检索、父子关系、原始资料归档和复验。' * 12}',
                parentId: i.isOdd
                    ? '00000000-0000-4000-8000-${(i - 1).toRadixString(16).padLeft(12, '0')}'
                    : null,
                createdAt: DateTime.utc(2026, 11).add(Duration(minutes: i)),
                timezone: 'UTC',
                offsetMinutes: 0,
              ),
            );
          }
        });
        final snapshot = '${home.path}/snapshot.sqlite';
        repository.snapshotTo(snapshot);
        final encoded = await encodeBackup(
          snapshot,
          home.path,
          home.path,
          archive.path,
          port.sendPort,
        );
        if (encoded != count) throw StateError('Wrong archive row count');
        await marker.writeAsString('$count\n');
        stdout.writeln(
          jsonEncode({
            'records': count,
            'bytes': await archive.length(),
            'sha256': await fileHash(archive),
          }),
        );
      } finally {
        repository.close();
      }
      return;
    }
    if (await marker.readAsString() != '$count\n' ||
        FileSystemEntity.typeSync(archive.path, followLinks: false) !=
            FileSystemEntityType.file) {
      throw ArgumentError('Fixture is missing or has a different row count');
    }
    final work = await home.createTemp('decode-');
    try {
      final watch = Stopwatch()..start();
      final decoded = await decodeBackup(
        archive.path,
        work.path,
        port.sendPort,
      );
      watch.stop();
      final stage = openIncoming(work.path);
      final ids = stage
          .select(
            'SELECT count(*) AS n, count(parent) AS children FROM incoming',
          )
          .single;
      if (decoded != count ||
          ids['n'] != count ||
          ids['children'] != count ~/ 2) {
        throw StateError('Wrong stage rows or relations');
      }
      final peak = ProcessInfo.maxRss;
      Iterable<List<int>> rows() sync* {
        final statement = stage.prepare('SELECT * FROM incoming ORDER BY id');
        try {
          final cursor = statement.selectCursor();
          while (cursor.moveNext()) {
            yield utf8.encode(
              '${jsonEncode(cursor.current.values.toList())}\n',
            );
          }
        } finally {
          statement.close();
        }
      }

      final stageDigest = await sha256.bind(Stream.fromIterable(rows())).first;
      stage.close();
      stdout.writeln(
        jsonEncode({
          'records': count,
          'decodeUs': watch.elapsedMicroseconds,
          'peakRssBytes': peak,
          'stageSha256': stageDigest.toString(),
          'archiveSha256': await fileHash(archive),
          'children': ids['children'],
        }),
      );
    } finally {
      await work.delete(recursive: true);
    }
  } finally {
    port.close();
  }
}
