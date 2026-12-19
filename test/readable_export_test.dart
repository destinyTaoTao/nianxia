import 'dart:io';
import 'dart:convert';
import 'dart:isolate';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nianxia/app/notebook.dart';
import 'package:nianxia/app/backup.dart';
import 'package:nianxia/data/backup_codec.dart'
    show estimateBackupSpace, runBackupCodec;

import 'recording_search_test.dart' show writeWave;
import 'support/storage_probe.dart';

void changePcm(File audio) {
  final bytes = audio.readAsBytesSync();
  bytes[bytes.length - 1] ^= 1;
  audio.writeAsBytesSync(bytes, flush: true);
  audio.setLastModifiedSync(DateTime.utc(2020));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('可读导出保留追加关系并只为共用原音预留一份空间', () async {
    final home = await Directory.systemTemp.createTemp('nx-readable-');
    final book = await Notebook.open(home);
    try {
      final parent = await book.saveText('synthetic parent');
      await book.saveText('synthetic child', parentId: parent.id);
      final draft = await book.beginCapture(parentId: parent.id);
      await writeWave(draft.path);
      final audioNote = await book.finishCapture(draft);
      StorageProbe(book).execute(
        'UPDATE records SET audio=?,duration_ms=? WHERE id=?',
        [audioNote.audio, audioNote.durationMs, parent.id],
      );
      StorageProbe(book).execute('DROP INDEX IF EXISTS records_audio');
      final media = File(book.audioPath(audioNote));
      final snapshot = '${home.path}/space-check.sqlite';
      await book.repository.snapshotTo(snapshot);
      final oneCopyBudget =
          await estimateBackupSpace(snapshot, home.path) - await media.length();
      final service = BackupService(
        book,
        availableBytes: (_) async => oneCopyBudget,
      );
      await expectLater(service.export(), throwsA(isA<NotebookException>()));
      final output = await service.exportReadable();
      final bytes = await output.readAsBytes();
      final audioPaths = ZipDirectory()
          .headers(InputMemoryStream(bytes), verify: true, files: false)
          .map((header) => header.filename)
          .where((name) => name.startsWith('audio/'))
          .toList();
      expect(audioPaths, ['audio/${audioNote.audio}']);
      final zip = ZipDecoder().decodeBytes(bytes, verify: true);
      for (final note in [parent, audioNote]) {
        final text = zip.findFile('notes/${note.id}.txt')!;
        expect(
          utf8.decode(text.content),
          contains('../audio/${audioNote.audio}'),
        );
      }
      expect(
        zip.findFile(audioPaths.single)!.content,
        await media.readAsBytes(),
      );
      expect(
        zip.files.any(
          (f) =>
              f.name == 'manifest.json' ||
              f.name.endsWith('.sqlite') ||
              f.name.endsWith('.json'),
        ),
        isFalse,
      );
      expect(
        zip.files
            .where(
              (f) => f.name.startsWith('notes/') && f.name.endsWith('.txt'),
            )
            .length,
        3,
      );
      final text = zip.files
          .where((f) => f.name.endsWith('.txt'))
          .map((f) => utf8.decode(f.content))
          .join('\n');
      expect(text, contains('synthetic child'));
      expect(text, contains(parent.id));
      expect(text, contains('未加密'));
      expect(text, contains('不用于完整恢复'));
    } finally {
      await book.close();
      await home.delete(recursive: true);
    }
  });

  for (final readable in [false, true]) {
    for (final (target, linkedVault, duringExport) in [
      ('链接原音', false, false),
      ('链接媒体库', true, false),
      ('空间估算之后替换的链接原音', false, true),
    ]) {
      test('${readable ? '可读导出' : '完整备份'}拒绝$target', () async {
        final fixture = await Directory.systemTemp.createTemp(
          'nx-linked-media-',
        );
        final book = await Notebook.open(Directory('${fixture.path}/library'));
        try {
          final draft = await book.beginCapture();
          await writeWave(draft.path);
          final note = await book.finishCapture(draft);
          final original = File(book.audioPath(note));
          final vault = original.parent;
          final external = await Directory('${fixture.path}/outside').create();
          final externalAudio = '${external.path}/${note.audio}';
          final bytes = await original.readAsBytes();
          Future<void> installLink() async {
            if (linkedVault) {
              await original.copy(externalAudio);
              await vault.rename('${fixture.path}/original-audio');
              await Link(vault.path).create(external.path);
            } else {
              await original.rename(externalAudio);
              await Link(original.path).create(externalAudio);
            }
          }

          if (!duringExport) await installLink();
          var spaceChecks = 0;
          final service = BackupService(
            book,
            availableBytes: (_) async {
              if (++spaceChecks == 2 && duringExport) await installLink();
              return null;
            },
          );
          await expectLater(
            readable ? service.exportReadable() : service.export(),
            throwsA(isA<NotebookException>()),
          );
          expect(
            await Directory('${book.home.path}/exports').list().isEmpty,
            isTrue,
          );
          expect(await File(externalAudio).readAsBytes(), bytes);
          expect((await book.get(note.id))?.audio, note.audio);
        } finally {
          await book.close();
          await fixture.delete(recursive: true);
        }
      });
    }
  }

  for (final restore in [false, true]) {
    test('${restore ? '恢复' : '导出'}拒绝链接暂存根目录', () async {
      final fixture = await Directory.systemTemp.createTemp('nx-linked-work-');
      final book = await Notebook.open(Directory('${fixture.path}/library'));
      try {
        final record = await book.saveText('合成记录');
        final service = BackupService(book, availableBytes: (_) async => null);
        final source = restore ? await service.export() : null;
        final external = await Directory('${fixture.path}/outside').create();
        final sentinel = await File('${external.path}/保留.txt')
            .writeAsString('保留');
        final root = restore ? 'imports' : 'exports';
        await Link('${book.home.path}/$root').create(external.path);
        await expectLater(
          restore ? service.restore(source!) : service.export(),
          throwsA(isA<NotebookException>()),
        );
        expect(await external.list().map((entry) => entry.path).toList(), [
          sentinel.path,
        ]);
        expect(await sentinel.readAsString(), '保留');
        expect((await book.get(record.id))?.body, '合成记录');
      } finally {
        await book.close();
        await fixture.delete(recursive: true);
      }
    });
  }

  for (final close in [false, true]) {
    test('${close ? '关闭资料库' : '取消导出'}后不继续快照和空间估算', () async {
      final fixture = await Directory.systemTemp.createTemp(
        'nx-export-preflight-',
      );
      final book = await Notebook.open(fixture);
      Future<void>? closing;
      try {
        final record = await book.saveText('合成原文');
        var spaceChecks = 0;
        late BackupService service;
        service = BackupService(
          book,
          availableBytes: (_) async {
            if (++spaceChecks == 1) {
              if (close) {
                closing = book.close();
              } else {
                service.cancelled = true;
              }
            }
            return null;
          },
        );
        await expectLater(
          service.exportReadable(),
          throwsA(isA<NotebookException>()),
        );
        expect(spaceChecks, 1);
        expect(
          await Directory('${book.home.path}/exports').list().isEmpty,
          isTrue,
        );
        await (closing ?? book.close());
        final reopened = await Notebook.open(fixture);
        try {
          expect((await reopened.get(record.id))?.body, '合成原文');
        } finally {
          await reopened.close();
        }
      } finally {
        await book.close();
        await fixture.delete(recursive: true);
      }
    });
  }

  test('空间检查返回时暂存根变成链接则不写入快照或发布', () async {
    final fixture = await Directory.systemTemp.createTemp('nx-work-switch-');
    final book = await Notebook.open(Directory('${fixture.path}/library'));
    try {
      await book.saveText('合成记录');
      final outside = '${fixture.path}/moved-exports';
      final root = Directory('${book.home.path}/exports');
      var moved = false;
      final service = BackupService(
        book,
        availableBytes: (_) async {
          if (!moved) {
            await root.rename(outside);
            await Link(root.path).create(outside);
            moved = true;
          }
          return null;
        },
      );
      await expectLater(
        service.exportReadable(),
        throwsA(isA<NotebookException>()),
      );
      expect(
        await Directory(outside)
            .list(recursive: true)
            .where((e) => e is File)
            .isEmpty,
        isTrue,
      );
    } finally {
      await book.close();
      await fixture.delete(recursive: true);
    }
  });

  test('启动清理暂存目录链接时保留链接目标，也清理悬空链接', () async {
    final fixture = await Directory.systemTemp.createTemp(
      'nx-staging-recovery-',
    );
    final home = await Directory('${fixture.path}/library').create();
    final other = await Directory('${fixture.path}/outside').create();
    final sentinel = await File('${other.path}/保留.txt').writeAsString('保留');
    final dangling = '${fixture.path}/missing';
    await Link('${home.path}/imports').create(other.path);
    await Link('${home.path}/exports').create(dangling);
    final book = await Notebook.open(home);
    try {
      for (final name in ['imports', 'exports']) {
        expect(
          await FileSystemEntity.type('${home.path}/$name', followLinks: false),
          FileSystemEntityType.notFound,
        );
      }
      expect(await sentinel.readAsString(), '保留');
      expect(await Directory(dangling).exists(), isFalse);
      final output = await BackupService(
        book,
        availableBytes: (_) async => null,
      ).exportReadable();
      expect(await output.exists(), isTrue);
    } finally {
      await book.close();
      await fixture.delete(recursive: true);
    }
  });

  test('恢复录音时拒绝链接媒体库，并保留现有资料', () async {
    final fixture = await Directory.systemTemp.createTemp('nx-linked-restore-');
    final source = await Notebook.open(Directory('${fixture.path}/source'));
    final destination = await Notebook.open(
      Directory('${fixture.path}/destination'),
    );
    try {
      final draft = await source.beginCapture();
      await writeWave(draft.path);
      await source.finishCapture(draft);
      final archive = await BackupService(
        source,
        availableBytes: (_) async => null,
      ).export();
      final original = await destination.saveText('保留目标原文');
      final outside = await Directory('${fixture.path}/outside').create();
      final vault = Directory('${destination.home.path}/audio');
      await vault.rename('${fixture.path}/original-audio');
      await Link(vault.path).create(outside.path);
      await expectLater(
        BackupService(
          destination,
          availableBytes: (_) async => null,
        ).restore(archive),
        throwsA(isA<NotebookException>()),
      );
      expect(await outside.list().isEmpty, isTrue);
      expect((await destination.records).single.id, original.id);
    } finally {
      await destination.close();
      await source.close();
      await fixture.delete(recursive: true);
    }
  });

  for (final replace in [false, true]) {
    test('恢复发现已有原音${replace ? '在去重后变化' : '为链接'}时保留旧记录并恢复独立音频', () async {
      final fixture = await Directory.systemTemp.createTemp(
        'nx-restore-linked-reference-',
      );
      final source = await Notebook.open(Directory('${fixture.path}/source'));
      final destination = await Notebook.open(
        Directory('${fixture.path}/destination'),
      );
      try {
        final draft = await source.beginCapture();
        await writeWave(draft.path);
        await source.finishCapture(draft);
        final archive = await BackupService(
          source,
          availableBytes: (_) async => null,
        ).export();
        final service = BackupService(
          destination,
          availableBytes: (_) async => null,
        );
        expect((await service.restore(archive)).added, 1);
        final local = (await destination.records).single;
        final original = File(destination.audioPath(local));
        final bytes = await original.readAsBytes();
        final File? external;
        if (replace) {
          external = null;
        } else {
          external = await original.rename('${fixture.path}/outside.wav');
          await Link(original.path).create(external.path);
        }

        var changed = false;
        final result = await service.restore(
          archive,
          progress: (value) {
            if (replace && value == 1 && !changed) {
              changePcm(original);
              changed = true;
            }
          },
        );
        expect(result.added, 1);
        expect(result.conflicts, 1);
        if (external != null) {
          expect(await Link(original.path).exists(), isTrue);
          expect(await external.readAsBytes(), bytes);
        } else {
          expect(changed, isTrue);
          expect((await original.readAsBytes()).last, bytes.last ^ 1);
        }
        final records = await destination.records;
        expect(records, hasLength(2));
        final recovered = records.singleWhere((entry) => entry.id != local.id);
        expect(
          await File(destination.audioPath(recovered)).readAsBytes(),
          bytes,
        );
      } finally {
        await destination.close();
        await source.close();
        await fixture.delete(recursive: true);
      }
    });
  }

  for (final linked in [false, true]) {
    test('已校验的暂存原音${linked ? '被同内容链接替换' : '发生同长度改动'}时拒绝恢复', () async {
      final fixture = await Directory.systemTemp.createTemp(
        'nx-restore-staged-audio-',
      );
      final source = await Notebook.open(Directory('${fixture.path}/source'));
      final target = await Notebook.open(Directory('${fixture.path}/target'));
      final progress = ReceivePort();
      try {
        await source.saveText('随原音一起导入的文本');
        final draft = await source.beginCapture();
        await writeWave(draft.path);
        final recording = await source.finishCapture(draft);
        final original = File(source.audioPath(recording));
        final originalBytes = await original.readAsBytes();
        final archive = await BackupService(source).export();
        final local = await target.saveText('现有资料');
        final work = await Directory('${target.home.path}/imports/verified')
            .create(recursive: true);
        expect(
          await runBackupCodec([
            'decode',
            archive.path,
            work.path,
          ], progress.sendPort),
          2,
        );
        final wave = File('${work.path}/audio/${recording.audio}');
        expect(await wave.readAsBytes(), originalBytes);
        File? outside;
        if (linked) {
          outside = await wave.rename('${fixture.path}/outside.wav');
          await Link(wave.path).create(outside.path);
        } else {
          final modified = wave.lastModifiedSync();
          changePcm(wave);
          wave.setLastModifiedSync(modified);
          expect(await wave.length(), originalBytes.length);
        }

        await target.withMediaLease(() async {
          try {
            await expectLater(
              target.repository
                  .prepareRestore(work.path)
                  .then((_) => target.repository.mergeRestore(work.path)),
              throwsA(
                isA<NotebookException>().having(
                  (error) => error.message,
                  'reason',
                  contains(linked ? '原音文件缺失或位置无效' : '与备份校验不一致'),
                ),
              ),
            );
          } finally {
            expect(await target.repository.cleanupRestore(work.path), 0);
          }
        });
        expect((await target.records).single.id, local.id);
        expect(await target.repository.pendingMediaDeletions(), isEmpty);
        expect(await Directory('${target.home.path}/audio').list().length, 0);
        expect(await original.readAsBytes(), originalBytes);
        if (outside != null) expect(await outside.readAsBytes(), originalBytes);

        final retry = await BackupService(target).restore(archive);
        expect(retry.added, 2);
        expect(retry.conflicts, 0);
        final restored = (await target.get(recording.id))!;
        expect(
          await File(target.audioPath(restored)).readAsBytes(),
          originalBytes,
        );
      } finally {
        progress.close();
        await target.close();
        await source.close();
        await fixture.delete(recursive: true);
      }
    });
  }

  for (final mutation in ['移走', '修改', '用悬空链接替换']) {
    test('恢复提交前 $mutation 已准备音频会整批回滚', () async {
      final origin = await Directory.systemTemp.createTemp(
        'nx-restore-missing-prepared-',
      );
      final source = await Notebook.open(Directory('${origin.path}/source'));
      final destination = await Notebook.open(
        Directory('${origin.path}/destination'),
      );
      try {
        final text = await source.saveText('与录音一起恢复的文字');
        final draft = await source.beginCapture();
        await writeWave(draft.path);
        final audio = await source.finishCapture(draft);
        final fixture = StorageProbe(source);
        // Restore orders root rows by ID; fold a successful text insert into
        // the same transaction before it encounters the missing staged audio.
        fixture.execute('UPDATE records SET id=? WHERE id=?', [
          '00000000-0000-4000-8000-000000000001',
          text.id,
        ]);
        fixture.execute('UPDATE records SET id=? WHERE id=?', [
          '00000000-0000-4000-8000-000000000002',
          audio.id,
        ]);
        final archive = await BackupService(
          source,
          availableBytes: (_) async => null,
        ).export();
        final baseline = await destination.saveText('原文保持');
        final vault = Directory('${destination.home.path}/audio');
        var altered = false;
        await expectLater(
          BackupService(destination, availableBytes: (_) async => null).restore(
            archive,
            progress: (value) {
              if (value != 1 || altered) return;
              final prepared = vault.listSync().whereType<File>().single;
              switch (mutation) {
                case '修改':
                  final modified = prepared.lastModifiedSync();
                  changePcm(prepared);
                  prepared.setLastModifiedSync(modified);
                case '移走':
                  prepared.renameSync('${origin.path}/prepared.wav');
                case '用悬空链接替换':
                  prepared.deleteSync();
                  Link(prepared.path).createSync('${origin.path}/missing.wav');
              }
              altered = true;
            },
          ),
          throwsA(isA<NotebookException>()),
        );
        expect(altered, isTrue);
        expect((await destination.records).single.id, baseline.id);
        expect(await destination.repository.pendingMediaDeletions(), isEmpty);
        expect(await vault.list(followLinks: false).length, 0);
      } finally {
        await destination.close();
        await source.close();
        await origin.delete(recursive: true);
      }
    });
  }
}
