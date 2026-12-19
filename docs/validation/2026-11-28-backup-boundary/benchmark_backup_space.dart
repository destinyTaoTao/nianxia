import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:nianxia/data/backup_codec.dart';
import 'package:nianxia/data/pcm_wave_writer.dart';
import 'package:nianxia/data/record_repository.dart';
import 'package:nianxia/domain/record.dart';
import 'package:sqlite3/sqlite3.dart';

Future<int> previousEstimate(String file, String home, bool unique) =>
    Isolate.run(() async {
      final db = sqlite3.open(file, mode: OpenMode.readOnly);
      final statement = db.prepare(
        unique
            ? 'SELECT DISTINCT audio FROM records WHERE audio IS NOT NULL ORDER BY audio'
            : 'SELECT audio FROM records WHERE audio IS NOT NULL',
      );
      try {
        var size = await File(file).length() * 8 + 32 * 1024 * 1024;
        final rows = statement.selectCursor();
        while (rows.moveNext()) {
          size += await File('$home/audio/${rows.current['audio']}').length();
        }
        return size;
      } finally {
        statement.close();
        db.close();
      }
    });

String id(int i) => '00000000-0000-4000-8000-${i.toString().padLeft(12, '0')}';

Future<void> main() async {
  final results = <Map<String, Object?>>[];
  for (final (rows, audioFiles) in [(10000, 1), (1000, 1000)]) {
    final home = await Directory.systemTemp.createTemp(
      'nx-export-estimate-fixture-',
    );
    try {
      final audio = await Directory('${home.path}/audio').create();
      final first = '${audio.path}/${id(0)}.wav';
      final writer = await PcmWaveWriter.open(
        first,
        onLimit: () {},
        onFailure: () {},
      );
      writer.add(Uint8List(32000));
      await writer.close();
      for (var i = 1; i < audioFiles; i++) {
        await File(first).copy('${audio.path}/${id(i)}.wav');
      }
      final raw = RecordRepository(home);
      try {
        raw.transaction(() {
          for (var i = 0; i < rows; i++) {
            raw.insert(
              Record(
                id: id(i),
                body: '合成录音',
                createdAt: DateTime.utc(2026),
                timezone: 'UTC',
                offsetMinutes: 0,
                audio: '${id(i % audioFiles)}.wav',
                durationMs: 1000,
              ),
            );
          }
        });
        raw.db.execute('PRAGMA wal_checkpoint(TRUNCATE)');
      } finally {
        raw.close();
      }
      final database = File('${home.path}/records.sqlite');
      final work = await Directory('${home.path}/work').create();
      final before = await fileHash(database);
      final audioHash = await fileHash(File(first));
      for (final unique in [false, true]) {
        final baseline = <int>[], current = <int>[];
        var result = 0;
        for (var sample = 0; sample < 5; sample++) {
          final watch = Stopwatch()..start();
          final expected = await previousEstimate(
            database.path,
            home.path,
            unique,
          );
          baseline.add(watch.elapsedMicroseconds);
          watch.reset();
          result = await estimateBackupSpace(
            database.path,
            home.path,
            distinctAudio: unique,
            cancelDirectory: work.path,
          );
          current.add(watch.elapsedMicroseconds);
          if (result != expected) throw StateError('Space budgets differ');
        }
        baseline.sort();
        current.sort();
        final after = await fileHash(database);
        final afterAudio = await fileHash(File(first));
        if (after != before || afterAudio != audioHash) {
          throw StateError('Fixture changed');
        }
        results.add({
          'sourceRows': rows,
          'uniqueAudio': audioFiles,
          'readable': unique,
          'samples': 5,
          'estimatedBytes': result,
          'beforeMedianUs': baseline[2],
          'afterMedianUs': current[2],
          'snapshotSha256': before,
          'sampleAudioSha256': audioHash,
        });
      }
    } finally {
      await home.delete(recursive: true);
    }
  }
  stdout.writeln(
    const JsonEncoder.withIndent('  ').convert({
      'platform': Platform.operatingSystem,
      'sqlite': sqlite3.version.libVersion,
      'scenarios': results,
    }),
  );
}
