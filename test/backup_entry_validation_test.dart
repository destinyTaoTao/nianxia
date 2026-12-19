import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:archive/archive.dart' show ArchiveChecksumException;
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nianxia/data/backup_codec.dart';
import 'package:nianxia/domain/record.dart';

import 'backup_v2_test.dart' show storedZip, legacyRow;
import 'recording_search_test.dart' show writeWave;

void main() {
  test('逐条读取仍校验旧版正文CRC，篡改正文不得被导入', () async {
    final home = await Directory.systemTemp.createTemp('nianxia-entry-crc-');
    final work = await Directory('${home.path}/work').create();
    final progress = ReceivePort()..listen((_) {});
    try {
      final file = await storedZip(home, {
        'manifest.json': utf8.encode(
          jsonEncode({
            'format': 'nianxia',
            'version': 1,
            'records': [
              {...legacyRow(), 'body': 'original body'},
            ],
            'audio': {},
          }),
        ),
      });
      final bytes = await file.readAsBytes();
      final at = latin1.decode(bytes).indexOf('original body');
      expect(at, greaterThan(0));
      bytes[at] = 'O'.codeUnitAt(0);
      await file.writeAsBytes(bytes);
      await expectLater(
        decodeBackup(file.path, work.path, progress.sendPort),
        throwsA(isA<ArchiveChecksumException>()),
      );
    } finally {
      progress.close();
      await home.delete(recursive: true);
    }
  });

  for (final version in [2, 999]) {
    test('格式 $version 的无引用条目在写入音频前拒绝', () async {
      final home = await Directory.systemTemp.createTemp('nianxia-entry-');
      final work = await Directory('${home.path}/work').create();
      final progress = ReceivePort()..listen((_) {});
      try {
        final file = await storedZip(home, {
          'audio/10000000-0000-4000-8000-000000000000.wav': [1, 2, 3],
          'manifest.json': utf8.encode(
            jsonEncode({
              'format': 'nianxia',
              'version': version,
              'minimumReader': 2,
              'records': 0,
              'audio': 0,
              'chunks': [],
            }),
          ),
        });
        await expectLater(
          decodeBackup(file.path, work.path, progress.sendPort),
          throwsA(isA<NotebookException>()),
        );
        expect(await Directory('${work.path}/audio').exists(), isFalse);
      } finally {
        progress.close();
        await home.delete(recursive: true);
      }
    });
  }

  for (final version in [1, 2]) {
    for (final missingParent in [true, false]) {
      test(
        '格式 $version 在解包原音前拒绝${missingParent ? '缺失父记录' : '错误原音大小'}',
        () async {
          final home = await Directory.systemTemp.createTemp('nianxia-entry-');
          final work = await Directory('${home.path}/work').create();
          final progress = ReceivePort()..listen((_) {});
          try {
            const audio = '10000000-0000-4000-8000-000000000000.wav';
            final wave = File('${home.path}/sample.wav');
            await writeWave(wave.path);
            final bytes = await wave.readAsBytes();
            final row = {
              ...legacyRow(),
              'audio': audio,
              'durationMs': 1000,
              if (missingParent)
                'parentId': '20000000-0000-4000-8000-000000000000',
            };
            final media = {
              'bytes': bytes.length + (missingParent ? 0 : 1),
              'sha256': sha256.convert(bytes).toString(),
            };
            const chunkPath = 'chunks/00000000.json';
            const textPath = 'text/00000000.txt';
            final files = <String, List<int>>{'audio/$audio': bytes};
            final manifest = <String, Object?>{
              'format': 'nianxia',
              'version': version,
            };
            if (version == 1) {
              manifest['records'] = [row];
              manifest['audio'] = {audio: media};
            } else {
              row
                ..remove('organization')
                ..remove('organizationRevision');
              final chunk = utf8.encode(
                jsonEncode([
                  {
                    'record': row,
                    'audio': {'name': audio, ...media},
                  },
                ]),
              );
              final text = utf8.encode('合成夹具');
              files[chunkPath] = chunk;
              files[textPath] = text;
              manifest.addAll({
                'minimumReader': 2,
                'records': 1,
                'audio': 1,
                'chunks': [
                  {
                    'path': chunkPath,
                    'bytes': chunk.length,
                    'sha256': sha256.convert(chunk).toString(),
                    'records': 1,
                    'text': {
                      'path': textPath,
                      'bytes': text.length,
                      'sha256': sha256.convert(text).toString(),
                    },
                  },
                ],
              });
            }
            files['manifest.json'] = utf8.encode(jsonEncode(manifest));
            final zip = await storedZip(home, files);
            await expectLater(
              decodeBackup(zip.path, work.path, progress.sendPort),
              throwsA(isA<NotebookException>()),
            );
            expect(await Directory('${work.path}/audio').exists(), isFalse);
            expect(await File('${work.path}/incoming.sqlite').exists(), isFalse);
          } finally {
            progress.close();
            await home.delete(recursive: true);
          }
        },
      );
    }
  }

  test('WAV 的 ZIP CRC 校验失败时不发布已分批暂存的记录', () async {
    final home = await Directory.systemTemp.createTemp('nianxia-audio-crc-');
    final work = await Directory('${home.path}/work').create();
    final progress = ReceivePort()..listen((_) {});
    try {
      const audio = '10000000-0000-4000-8000-000000000000.wav';
      final wave = File('${home.path}/sample.wav');
      await writeWave(wave.path);
      final pcm = await wave.readAsBytes();
      final file = await storedZip(home, {
        'audio/$audio': pcm,
        'manifest.json': utf8.encode(
          jsonEncode({
            'format': 'nianxia',
            'version': 1,
            'records': [
              for (var i = 0; i < 1024; i++)
                legacyRow(
                  id: '20000000-0000-4000-8000-${i.toRadixString(16).padLeft(12, '0')}',
                ),
              {...legacyRow(), 'audio': audio, 'durationMs': 1000},
            ],
            'audio': {
              audio: {
                'bytes': pcm.length,
                'sha256': sha256.convert(pcm).toString(),
              },
            },
          }),
        ),
      });
      final zip = await file.readAsBytes();
      final payloadAt = latin1.decode(zip).indexOf(latin1.decode(pcm));
      expect(payloadAt, greaterThan(0));
      zip[payloadAt + 44] ^= 1;
      await file.writeAsBytes(zip);
      await expectLater(
        decodeBackup(file.path, work.path, progress.sendPort),
        throwsA(isA<ArchiveChecksumException>()),
      );
      expect(await File('${work.path}/incoming.sqlite').exists(), isFalse);
    } finally {
      progress.close();
      await home.delete(recursive: true);
    }
  });

  test('解包目标已有链接时保留链接外的原文件', () async {
    final home = await Directory.systemTemp.createTemp('nianxia-entry-link-');
    final work = await Directory('${home.path}/work').create();
    final progress = ReceivePort()..listen((_) {});
    try {
      final original = await File('${home.path}/original.txt')
          .writeAsString('已有文件');
      await Link('${work.path}/records.txt').create(original.path);
      final zip = await storedZip(home, {
        'manifest.json': utf8.encode(
          jsonEncode({
            'format': 'nianxia',
            'version': 1,
            'records': [],
            'audio': {},
          }),
        ),
        'records.txt': utf8.encode('归档夹具内容'),
      });
      await expectLater(
        decodeBackup(zip.path, work.path, progress.sendPort),
        throwsA(isA<NotebookException>()),
      );
      expect(await original.readAsString(), '已有文件');
      expect(await File('${work.path}/incoming.sqlite').exists(), isFalse);
    } finally {
      progress.close();
      await home.delete(recursive: true);
    }
  });
}
