import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:nianxia/data/media_cleanup.dart';
import 'package:nianxia/data/pcm_wave.dart' show pcmWaveHeader;
import 'package:nianxia/data/record_repository.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

const candidatesPerRun = 320;
const identifierSuffix = '-0000-4000-8000-000000000000.wav';

Uint8List sampleWave(int sample) {
  const pcmBytes = 32000;
  final header = pcmWaveHeader(pcmBytes);
  final bytes = Uint8List(header.length + pcmBytes);
  bytes.setAll(0, header);
  bytes.buffer.asByteData().setInt16(header.length, sample, Endian.little);
  return bytes;
}

void seed(Directory library, int references, List<String> names) {
  final repository = RecordRepository(library);
  try {
    repository.transaction(() {
      repository.db.execute(
        '''
        WITH RECURSIVE entries(n) AS (
          SELECT 1 UNION ALL SELECT n+1 FROM entries WHERE n<?
        ) INSERT INTO records (
          id,body,created_at,timezone,offset_minutes,revision,favorite,audio,
          duration_ms,transcription
        ) SELECT 'fixture-'||n,'','2026-03-01T00:00:00Z','UTC',0,1,0,
          printf('%08x-a001-4000-8000-000000000000.wav',(214013*n+2531011)&4294967295),
          1000,'done' FROM entries
      ''',
        [references - names.length ~/ 4],
      );
      for (final (i, name) in names.indexed) {
        if (i % 4 == 0) {
          repository.db.execute(
            '''
            INSERT INTO records (
              id,body,created_at,timezone,offset_minutes,revision,favorite,audio,
              duration_ms,transcription
            ) VALUES (?,'','2026-03-01T00:00:00Z','UTC',0,1,0,?,1000,'done')
          ''',
            ['physical-$i', name.toUpperCase()],
          );
        }
        if (!repository.reserveMediaForCleanup(name)) {
          throw StateError('fixture collision');
        }
      }
    });
  } finally {
    repository.close();
  }
}

String digestAudioReferences(RecordRepository repository) {
  final rows = repository.db.select('''
    SELECT group_concat(audio, char(10)) AS audio
    FROM (SELECT audio FROM records ORDER BY id)
  ''');
  return sha256.convert(utf8.encode(rows.single['audio'] as String)).toString();
}

void main(List<String> args) {
  final references = int.parse(args.single);
  if (references <= candidatesPerRun ~/ 4) {
    throw ArgumentError.value(references, 'references', 'Too few references');
  }
  final root = Directory.systemTemp.createTempSync('nx-alias-real-wav-');
  final names = <String>[];
  final rng = Random(17);
  for (var i = 0; i < candidatesPerRun; i++) {
    final prefix = rng.nextInt(1 << 31).toRadixString(16).padLeft(8, '0');
    names.add('$prefix$identifierSuffix');
  }
  try {
    final seedDir = Directory(p.join(root.path, 'seed'))..createSync();
    seed(seedDir, references, names);
    final samples = <double>[];
    for (var trial = 0; trial < 6; trial++) {
      final library = Directory(p.join(root.path, 'trial-$trial'))
        ..createSync();
      final vault = Directory(p.join(library.path, 'audio'))..createSync();
      File(p.join(seedDir.path, 'records.sqlite'))
          .copySync(p.join(library.path, 'records.sqlite'));
      for (final (i, name) in names.indexed) {
        File(p.join(vault.path, name)).writeAsBytesSync(sampleWave(i));
      }
      final physical = names.firstWhere((name) => name != name.toUpperCase());
      if (!File(p.join(vault.path, physical.toUpperCase())).existsSync()) {
        throw StateError('Case-insensitive volume required');
      }
      final repository = RecordRepository(library);
      try {
        final before = digestAudioReferences(repository);
        final cleanup = MediaCleanup(repository, library);
        final watch = Stopwatch()..start();
        for (
          var offset = 0;
          offset < names.length;
          offset += MediaCleanup.pageSize
        ) {
          if (cleanup.cleanNamedBatch(
                names.sublist(offset, offset + MediaCleanup.pageSize),
              ) !=
              0) {
            throw StateError('cleanup warnings');
          }
        }
        watch.stop();
        if (before != digestAudioReferences(repository) ||
            repository.pendingMediaDeletions().isNotEmpty) {
          throw StateError('unexpected original data or pending intents');
        }
        for (final (i, name) in names.indexed) {
          final file = File(p.join(vault.path, name));
          if (i % 4 == 0) {
            if (sha256.convert(file.readAsBytesSync()) !=
                sha256.convert(sampleWave(i))) {
              throw StateError('damaged referenced WAV');
            }
          } else if (file.existsSync()) {
            throw StateError('orphan WAV retained');
          }
        }
        if (trial > 0) samples.add(watch.elapsedMicroseconds / 1000);
      } finally {
        repository.close();
      }
      library.deleteSync(recursive: true);
    }
    stdout.writeln(
      jsonEncode({
        'sqlite': sqlite3.version.libVersion,
        'libraryReferences': references,
        'physicalCandidates': names.length,
        'retainedWavs': names.length ~/ 4,
        'removedWavs': names.length - names.length ~/ 4,
        'wavBytes': sampleWave(0).length,
        'samplesMs': samples,
      }),
    );
  } finally {
    root.deleteSync(recursive: true);
  }
}
