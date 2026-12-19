import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nianxia/app/notebook.dart';
import 'package:nianxia/app/backup.dart';
import 'package:nianxia/data/backup_codec.dart'
    show openIncoming, runBackupCodec;
import 'package:nianxia/data/restore_store.dart';

import 'recording_search_test.dart' show TextTranscriber, writeWave;
import 'support/media_cleanup_fixture.dart';
import 'support/storage_probe.dart';

Future<File> storedZip(Directory dir, Map<String, List<int>> files) async {
  final archive = Archive();
  for (final e in files.entries) {
    archive.add(
      ArchiveFile.bytes(e.key, e.value)..compression = CompressionType.none,
    );
  }
  return File('${dir.path}/fixture.zip')
      .writeAsBytes(ZipEncoder().encode(archive));
}

Map<String, dynamic> legacyRow({
  String id = '10000000-0000-4000-8000-000000000000',
}) => {
  'id': id,
  'parentId': null,
  'body': '旧版原始正文',
  'createdAt': '2026-01-01T00:00:00.000Z',
  'timezone': 'UTC',
  'offsetMinutes': 0,
  'revision': 1,
  'favorite': true,
  'audio': null,
  'durationMs': 0,
  'transcript': null,
  'transcription': 'none',
  'organization': {'old': '派生缓存'},
  'organizationRevision': 1,
};
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory home, other;
  late Notebook book, source;
  setUp(() async {
    home = await Directory.systemTemp.createTemp('backup-v2-');
    other = await Directory.systemTemp.createTemp('backup-v2-src-');
    book = await Notebook.open(home);
    source = await Notebook.open(other);
  });
  tearDown(() async {
    await book.close();
    await source.close();
    await home.delete(recursive: true);
    await other.delete(recursive: true);
  });
  test('共用原音的记录可恢复，重新导出后重复导入也保持幂等', () async {
    final draft = await source.beginCapture();
    await writeWave(draft.path);
    final parent = await source.finishCapture(draft);
    final child = await source.saveText('追加说明', parentId: parent.id);
    StorageProbe(source).execute(
      'UPDATE records SET audio=?,duration_ms=? WHERE id=?',
      [parent.audio, parent.durationMs, child.id],
    );
    // The extra owner sorts before both captured records. Removing it changes
    // which remaining record keeps the original name in the next archive.
    const extraOwner = '00000000-0000-0000-0000-000000000000';
    await source.repository.insert(
      Record.fromJson({
        ...parent.toJson(),
        'id': extraOwner,
        'body': '另一条共用原音的独立记录',
      }),
    );
    final original = await File(source.audioPath(parent)).readAsBytes();
    await book.repository.insert(
      Record(
        id: parent.id,
        body: '同一标识的本地正文',
        createdAt: DateTime.utc(2026),
        timezone: 'UTC',
        offsetMinutes: 0,
      ),
    );

    final export = BackupService(source);
    final restore = BackupService(book);
    final first = await restore.restore(await export.export());
    expect(first.added, 3);
    expect(first.conflicts, 1);
    final records = await book.records;
    final importedChild = records.singleWhere((row) => row.body == child.body);
    final importedParent = records.singleWhere(
      (row) => row.id == importedChild.parentId,
    );
    expect(importedParent.id, isNot(parent.id));
    expect((await book.get(parent.id))?.body, '同一标识的本地正文');
    for (final row in [importedParent, importedChild]) {
      expect(await File(book.audioPath(row)).readAsBytes(), original);
    }

    StorageProbe(source).execute(
      "UPDATE records SET transcription='running' WHERE id=?",
      [parent.id],
    );
    final repeat = await restore.restore(await export.export());
    expect(repeat.added, 0);
    expect(repeat.skipped, 3);
    await source.delete(extraOwner);
    final afterRemoval = await restore.restore(await export.export());
    expect(afterRemoval.added, 0);
    expect(afterRemoval.skipped, 2);
    expect(await book.records, hasLength(4));
    expect((await source.get(child.id))?.audio, parent.audio);
    expect(await Directory('${other.path}/audio').list().length, 1);
  });
  test('归档别名避开尚未写入的真实音频名，保留不同的原音', () async {
    const first = '10000000-0000-4000-8000-000000000000';
    const second = '20000000-0000-4000-8000-000000000000';
    const third = '30000000-0000-4000-8000-000000000000';
    const shared = '$first.wav';
    // Independent UUIDv5 of nianxia:backup-v2:audio:<second>:0 under URL.
    const reserved = 'c6a563a1-2dfc-585b-9b7e-b70533ee218b.wav';
    final original = File('${other.path}/audio/$shared');
    await writeWave(original.path);
    final separate = await original.readAsBytes()
      ..last = 42;
    await File('${other.path}/audio/$reserved').writeAsBytes(separate);
    for (final (id, name) in [
      (first, shared),
      (second, shared),
      (third, reserved),
    ]) {
      await source.repository.insert(
        Record(
          id: id,
          body: id,
          createdAt: DateTime.utc(2026),
          timezone: 'UTC',
          offsetMinutes: 0,
          audio: name,
          durationMs: 1000,
        ),
      );
    }
    StorageProbe(source).execute('DROP INDEX IF EXISTS records_audio');

    final file = await BackupService(source).export();
    final bytes = await file.readAsBytes();
    final mediaEntries = ZipDirectory()
        .headers(InputMemoryStream(bytes), verify: true, files: false)
        .where((header) => header.filename.startsWith('audio/'))
        .map((header) => header.filename)
        .toList();
    expect(mediaEntries, hasLength(3));
    expect(mediaEntries.toSet(), hasLength(3));
    expect(mediaEntries, containsAll(['audio/$shared', 'audio/$reserved']));
    final zip = ZipDecoder().decodeBytes(bytes, verify: true);
    expect(zip.findFile('audio/$reserved')!.content, separate);
    expect((await BackupService(book).restore(file)).added, 3);
    expect(
      await File(book.audioPath((await book.get(second))!)).readAsBytes(),
      await original.readAsBytes(),
    );
    expect(
      await File(book.audioPath((await book.get(third))!)).readAsBytes(),
      separate,
    );
  });
  test('v2 等价 JSON 使用同一恢复副本并兼容已有指纹', () async {
    final incoming = await source.saveText('要保留的备份原文');
    final properties = incoming.toJson()
      ..remove('organization')
      ..remove('organizationRevision');
    final alternate = Map.fromEntries(properties.entries.toList().reversed)
      ..['createdAt'] = incoming.createdAt
          .toUtc()
          .toIso8601String()
          .replaceFirst('Z', '+00:00');
    final records = utf8.encode(
      jsonEncode([
        {'record': alternate, 'audio': null},
      ]),
    );
    final view = utf8.encode(incoming.body);
    final manifest = utf8.encode(
      jsonEncode({
        'format': 'nianxia',
        'version': 2,
        'minimumReader': 2,
        'records': 1,
        'audio': 0,
        'chunks': [
          {
            'path': 'chunks/00000000.json',
            'bytes': records.length,
            'sha256': sha256.convert(records).toString(),
            'records': 1,
            'text': {
              'path': 'text/00000000.txt',
              'bytes': view.length,
              'sha256': sha256.convert(view).toString(),
            },
          },
        ],
      }),
    );
    final variant = await storedZip(other, {
      'manifest.json': manifest,
      'chunks/00000000.json': records,
      'text/00000000.txt': view,
    });
    await book.repository.insert(
      Record.fromJson({...incoming.toJson(), 'body': '本地同标识冲突'}),
    );

    final restore = BackupService(book);
    final exported = await BackupService(source).export();
    expect((await restore.restore(exported)).conflicts, 1);
    final imported = (await book.records).singleWhere(
      (r) => r.body == incoming.body,
    );
    expect((await restore.restore(variant)).skipped, 1);
    expect(await book.records, hasLength(2));
    expect((await book.get(imported.id))?.createdAt, incoming.createdAt);

    // A previously mapped copy can diverge after an edit. The alternate
    // fingerprint may still point to an intact copy from the older reader.
    final probe = StorageProbe(book);
    probe.execute('UPDATE restored SET record_id=?', [incoming.id]);
    final oldFingerprint = sha256
        .convert(utf8.encode('${jsonEncode(alternate)}null'))
        .toString();
    probe.execute('UPDATE restored SET record_id=? WHERE fingerprint=?', [
      imported.id,
      oldFingerprint,
    ]);
    expect(probe.restoredId(oldFingerprint), imported.id);
    expect((await restore.restore(variant)).skipped, 1);
    expect(await book.records, hasLength(2));
  });
  Future<Record> voice({String? parent}) async {
    final draft = await source.beginCapture(parentId: parent);
    await writeWave(draft.path);
    return source.finishCapture(draft);
  }

  Future<void> transcribe(String id, String body) async {
    expect(
      await book.transcribe(id, TextTranscriber(Future.value(body))),
      isTrue,
    );
  }

  test('相同转写在旧版重复识别后只差修订号，恢复跳过整棵追加树', () async {
    final root = await voice();
    await source.transcribe(root.id, TextTranscriber(Future.value('原始转写')));
    final child = await source.saveText('追加内容', parentId: root.id);
    final backup = await BackupService(source).export();
    expect((await BackupService(book).restore(backup)).added, 2);
    // Older clients bumped the revision on every recognition, even for
    // byte-identical results. The local version counter must not roll back.
    StorageProbe(
      book,
    ).execute('UPDATE records SET revision=revision+2 WHERE id=?', [root.id]);
    await book.close();
    book = await Notebook.open(home);
    final local = (await book.get(root.id))!;
    final service = BackupService(book);
    final report = await service.restore(backup);
    expect((report.added, report.skipped, report.conflicts), (0, 2, 0));
    expect((await book.get(root.id))!.canonical, local.canonical);
    expect((await book.get(child.id))!.parentId, local.id);
    expect(await Directory('${home.path}/audio').list().length, 1);
    expect(await book.repository.pendingMediaDeletions(), isEmpty);
    final newer = await service.export();
    final reverse = await BackupService(source).restore(newer);
    expect((reverse.added, reverse.skipped, reverse.conflicts), (0, 2, 0));
    expect((await source.get(root.id))!.revision, root.revision + 1);
  });

  for (final kind in ['正文', '收藏', '原音', '原始转写', '转写失败']) {
    test('相同转写历史的修订号不同且$kind有变，保留冲突和正确的追加关系', () async {
      final root = await voice();
      await source.transcribe(root.id, TextTranscriber(Future.value('原始转写')));
      final child = await source.saveText('追加内容', parentId: root.id);
      final backup = await BackupService(source).export();
      final service = BackupService(book);
      await service.restore(backup);
      StorageProbe(
        book,
      ).execute('UPDATE records SET revision=revision+1 WHERE id=?', [root.id]);
      final local = (await book.get(root.id))!;
      switch (kind) {
        case '正文':
          await book.edit(local.id, '本地正文', expectedRevision: local.revision);
        case '收藏':
          await book.favorite(local.id, true);
        case '原音':
          final file = File(book.audioPath(local));
          final bytes = await file.readAsBytes();
          bytes[48] ^= 1;
          await file.writeAsBytes(bytes, flush: true);
        case '原始转写':
          await transcribe(local.id, '另一次识别结果');
        case '转写失败':
          await book.repository.transcriptionState(local.id, 'failed');
      }
      final before = (await book.get(root.id))!;
      final result = await service.restore(backup);
      expect((result.added, result.skipped, result.conflicts), (2, 0, 1));
      expect((await book.get(root.id))!.canonical, before.canonical);
      final rows = await book.records;
      final copy = rows.singleWhere((r) => r.audio != null && r.id != root.id);
      expect(rows.singleWhere((r) => r.parentId == copy.id).body, child.body);
      expect((await book.get(child.id))!.parentId, root.id);
      expect((await service.restore(backup)).skipped, 2);
      expect(await book.records, hasLength(4));
    });
  }

  test('待转写备份在本地识别后重复恢复，音频与追加树不复制，编辑后仍保留冲突版本', () async {
    final root = await voice();
    await source.favorite(root.id, true);
    final child = await source.saveText('文字追加', parentId: root.id);
    final otherRoot = await source.saveText('另一条');
    final backup = await BackupService(source).export();
    final service = BackupService(book);
    expect((await service.restore(backup)).added, 3);
    await transcribe(root.id, '保留转写和收藏');
    final recognized = (await book.get(root.id))!;
    final next = await service.restore(backup);
    expect((next.added, next.skipped, next.conflicts), (0, 3, 0));
    expect((await book.get(root.id))!.canonical, recognized.canonical);
    expect((await book.get(child.id))!.parentId, root.id);
    expect((await book.get(otherRoot.id))!.body, '另一条');
    expect(await Directory('${home.path}/audio').list().length, 1);
    expect(await book.repository.pendingMediaDeletions(), isEmpty);

    await book.edit(root.id, '手写修订', expectedRevision: recognized.revision);
    final conflict = await service.restore(backup);
    expect((conflict.added, conflict.skipped, conflict.conflicts), (2, 1, 1));
    expect((await book.get(root.id))!.body, '手写修订');
    final all = await book.records;
    final copy = all.singleWhere((r) => r.audio != null && r.id != root.id);
    expect(all.singleWhere((r) => r.parentId == copy.id).body, child.body);
    await transcribe(copy.id, '这次的转写');
    final repeated = await service.restore(backup);
    expect((repeated.added, repeated.skipped, repeated.conflicts), (0, 3, 0));
    expect(await book.records, hasLength(5));
    expect(await Directory('${home.path}/audio').list().length, 2);
  });

  test('运行中的语音追加恢复后完成识别，保留转写前已编辑的正文', () async {
    final root = await source.saveText('父记录');
    final child = await voice(parent: root.id);
    await source.edit(child.id, '先写的正文', expectedRevision: child.revision);
    await source.repository.transcriptionState(child.id, 'running');
    final backup = await BackupService(source).export();
    final service = BackupService(book);
    await service.restore(backup);
    await transcribe(child.id, '音频识别结果');
    await book.close();
    book = await Notebook.open(home);
    final repeated = await BackupService(book).restore(backup);
    expect((repeated.added, repeated.skipped, repeated.conflicts), (0, 2, 0));
    final stored = (await book.get(child.id))!;
    expect(stored.parentId, root.id);
    expect(stored.body, '先写的正文');
    expect(stored.transcript, '音频识别结果');
  });

  for (final kind in ['收藏改变', '原音不同', '修订号不同', '已有原文重新转写']) {
    test('恢复不能把$kind误判成仅完成了一次待处理转写', () async {
      final root = await voice();
      if (kind == '已有原文重新转写') {
        await source.transcribe(root.id, TextTranscriber(Future.value('旧转写')));
      }
      final backup = await BackupService(source).export();
      final service = BackupService(book);
      await service.restore(backup);
      await transcribe(root.id, '本地转写');
      final stored = (await book.get(root.id))!;
      if (kind == '收藏改变') {
        await book.favorite(root.id, true);
      } else if (kind == '原音不同') {
        final file = File(book.audioPath(stored));
        final bytes = await file.readAsBytes();
        bytes[48] = 1;
        await file.writeAsBytes(bytes, flush: true);
      } else if (kind == '修订号不同') {
        await book.edit(root.id, '先修改', expectedRevision: stored.revision);
        await book.edit(
          root.id,
          stored.body,
          expectedRevision: stored.revision + 1,
        );
      }
      final conflict = await service.restore(backup);
      expect((conflict.added, conflict.conflicts), (1, 1));
      expect((await book.get(root.id))!.transcript, '本地转写');
      expect((await service.restore(backup)).skipped, 1);
      expect(await book.records, hasLength(2));
    });
  }

  test('本地音频丢失仍可恢复有效备份，保留旧行并恢复带音频的副本', () async {
    final draft = await source.beginCapture();
    await writeWave(draft.path);
    final original = await source.finishCapture(draft);
    final backup = await BackupService(source).export();
    await BackupService(book).restore(backup);
    await File(book.audioPath((await book.get(original.id))!)).delete();
    final report = await BackupService(book).restore(backup);
    expect(report.added, 1);
    expect(report.conflicts, 1);
    expect((await book.records), hasLength(2));
    expect((await book.get(original.id)), isNotNull);
    final copy = (await book.records).singleWhere((r) => r.id != original.id);
    expect(
      await File(book.audioPath(copy)).readAsBytes(),
      await File(source.audioPath(original)).readAsBytes(),
    );
    final again = await BackupService(book).restore(backup);
    expect(again.skipped, 1);
    expect((await book.records), hasLength(2));
  });

  test('冻结v1读取保留原始字段并兼容已有restored指纹别名', () async {
    final row = legacyRow();
    final local = Record.fromJson({
      ...row,
      'id': '20000000-0000-4000-8000-000000000000',
    });
    (await book.repository.insert(local));
    final fingerprint = sha256
        .convert(utf8.encode('${jsonEncode(row)}null'))
        .toString();
    StorageProbe(book).execute('INSERT OR REPLACE INTO restored VALUES(?,?)', [
      fingerprint,
      local.id,
    ]);
    final file = await storedZip(other, {
      'manifest.json': utf8.encode(
        jsonEncode({
          'format': 'nianxia',
          'version': 1,
          'records': [row],
          'audio': {},
        }),
      ),
    });
    final report = await BackupService(book).restore(file);
    expect(report.skipped, 1);
    expect(report.added, 0);
    expect((await book.records).single.id, local.id);
    expect((await book.records).single.favorite, isTrue);
  });
  test('新版导出只包含原始DTO，损坏派生缓存不影响备份', () async {
    final r = await source.saveText('原始正文');
    StorageProbe(source).execute(
      "INSERT INTO record_organizations(record_id,source_revision,format_version,model_version,payload) VALUES(?,1,1,'organization-v1','bad-json')",
      [r.id],
    );
    final file = await BackupService(source).export();
    final archive = ZipDecoder().decodeBytes(
      await file.readAsBytes(),
      verify: true,
    );
    final manifest = jsonDecode(
      utf8.decode(archive.findFile('manifest.json')!.content),
    );
    expect(manifest['version'], 2);
    expect(archive.files.any((f) => f.name.contains('sqlite')), isFalse);
    final report = await BackupService(book).restore(file);
    expect(report.added, 1);
    expect((await book.get(r.id))!.body, '原始正文');
  });
  test('未知版本与chunk校验失败不改变已有记录', () async {
    await book.saveText('已有内容');
    await source.saveText('待导入');
    final good = await BackupService(source).export();
    final archive = ZipDecoder().decodeBytes(await good.readAsBytes());
    final original = {
      for (final f in archive.files) f.name: List<int>.from(f.content),
    };
    for (final unknown in [true, false]) {
      final files = Map<String, List<int>>.from(original);
      if (unknown) {
        final m = jsonDecode(utf8.decode(files['manifest.json']!));
        m['version'] = 999;
        files['manifest.json'] = utf8.encode(jsonEncode(m));
      } else {
        final chunk = files.keys.firstWhere((n) => n.startsWith('chunks/'));
        files[chunk] = utf8.encode(
          utf8.decode(files[chunk]!).replaceFirst('待导入', '坏内容'),
        );
      }
      final bad = await storedZip(other, files);
      await expectLater(
        BackupService(book).restore(bad),
        throwsA(isA<NotebookException>()),
      );
      expect((await book.records).single.body, '已有内容');
      expect(await Directory('${home.path}/audio').list().length, 0);
    }
  });
  test('单条字段及未引用条目资源预算仍被拒绝', () async {
    for (final oversized in [true, false]) {
      final row = legacyRow();
      if (oversized) row['body'] = '记' * 100001;
      final f = await storedZip(other, {
        'manifest.json': utf8.encode(
          jsonEncode({
            'format': 'nianxia',
            'version': 1,
            'records': [row],
            'audio': {},
          }),
        ),
        if (!oversized) 'text/00000000.txt': [1],
      });
      await expectLater(
        BackupService(book).restore(f),
        throwsA(isA<NotebookException>()),
      );
      expect((await book.records), isEmpty);
    }
  });
  test('空间不足提前拒绝导入和导出，原件与已有记录不变', () async {
    await book.saveText('已有内容');
    await source.saveText('待导入');
    final good = await BackupService(source).export();
    final service = BackupService(book, availableBytes: (_) => Future.value(1));
    await expectLater(service.restore(good), throwsA(isA<NotebookException>()));
    await expectLater(service.export(), throwsA(isA<NotebookException>()));
    expect((await book.records).single.body, '已有内容');
    expect(await good.exists(), isTrue);
  });
  test('最终SQL事务失败整体回滚原始库', () async {
    await book.saveText('已有内容');
    await source.saveText('待导入');
    final good = await BackupService(source).export();
    StorageProbe(book).execute(
      "CREATE TRIGGER fail_restore BEFORE INSERT ON records BEGIN SELECT RAISE(ABORT,'test'); END",
    );
    await expectLater(
      BackupService(book).restore(good),
      throwsA(isA<NotebookException>()),
    );
    expect((await book.records).single.body, '已有内容');
    expect(StorageProbe(book).select('SELECT * FROM restored'), isEmpty);
    expect(await Directory('${home.path}/imports').list().length, 0);
  });
  test('有效STORE包的CRC损坏仍被拒绝', () async {
    await book.saveText('已有内容');
    await source.saveText('unique-CRC-payload');
    final good = await BackupService(source).export();
    final bytes = await good.readAsBytes();
    final marker = utf8.encode('unique-CRC-payload');
    var at = -1;
    for (var i = 0; i <= bytes.length - marker.length; i++) {
      if (List.generate(
        marker.length,
        (j) => bytes[i + j] == marker[j],
      ).every((b) => b)) {
        at = i;
        break;
      }
    }
    expect(at, greaterThanOrEqualTo(0));
    bytes[at] = bytes[at] ^ 1;
    final bad = await File('${other.path}/crc-broken.zip').writeAsBytes(bytes);
    await expectLater(
      BackupService(book).restore(bad),
      throwsA(isA<NotebookException>()),
    );
    expect((await book.records).single.body, '已有内容');
  });
  test('导出持有一致快照和媒体租约，允许编辑并拒绝删除', () async {
    final row = await source.saveText('快照中的原文');
    final pending = <Future<void>>[];
    var changed = false;
    final good = await BackupService(source).export(
      progress: (_) {
        if (changed) return;
        changed = true;
        pending.add(
          expectLater(source.delete(row.id), throwsA(isA<NotebookException>())),
        );
        pending.add(
          source.edit(row.id, '导出期间编辑', expectedRevision: row.revision),
        );
        pending.add(source.saveText('快照之后新增').then((_) {}));
      },
    );
    await Future.wait(pending);
    expect((await source.get(row.id))!.body, '导出期间编辑');
    final report = await BackupService(book).restore(good);
    expect(report.added, 1);
    expect((await book.get(row.id))!.body, '快照中的原文');
    await source.delete(row.id);
    expect((await source.get(row.id)), isNull);
  });
  test('导出取消不留下成功包且释放媒体租约', () async {
    final row = await source.saveText('原文');
    final service = BackupService(source);
    await expectLater(
      service.export(progress: (_) => service.cancelled = true),
      throwsA(isA<NotebookException>()),
    );
    expect(await Directory('${other.path}/exports').list().length, 0);
    expect((await source.get(row.id))!.body, '原文');
    await source.delete(row.id);
    expect((await source.get(row.id)), isNull);
  });

  test('进度回调异常归入本次失败，不留下成功包或泄漏租约', () async {
    final r = await source.saveText('原文');
    await expectLater(
      BackupService(source)
          .export(progress: (_) => throw StateError('callback')),
      throwsA(isA<NotebookException>()),
    );
    expect(await Directory('${other.path}/exports').list().length, 0);
    await source.delete(r.id);
    expect((await source.records), isEmpty);
  });

  for (final invalidDuration in [false, true]) {
    test('CRC 正常但 WAV ${invalidDuration ? '时长' : '摘要'}不一致时拒绝恢复', () async {
      final draft = await source.beginCapture();
      await writeWave(draft.path);
      final original = await source.finishCapture(draft);
      final local = await book.saveText('原有资料');
      final exported = await BackupService(source).export();
      if (!invalidDuration) {
        // Reject a broken archive even if its declared record and digest
        // already have a matching local copy.
        expect((await BackupService(book).restore(exported)).added, 1);
      }
      final zip = ZipDecoder().decodeBytes(await exported.readAsBytes());
      final files = <String, List<int>>{
        for (final entry in zip.files) entry.name: entry.content,
      };
      if (invalidDuration) {
        final manifest =
            jsonDecode(utf8.decode(files['manifest.json']!)) as Map;
        final chunk = (manifest['chunks'] as List).single as Map;
        final path = chunk['path'] as String;
        final rows = jsonDecode(utf8.decode(files[path]!)) as List;
        final row = (rows.single as Map)['record'] as Map;
        row['durationMs'] = original.durationMs + 1;
        final bytes = utf8.encode(jsonEncode(rows));
        chunk['bytes'] = bytes.length;
        chunk['sha256'] = sha256.convert(bytes).toString();
        files[path] = bytes;
        files['manifest.json'] = utf8.encode(jsonEncode(manifest));
      } else {
        final path = 'audio/${original.audio}';
        final bytes = files[path]!.toList();
        bytes[bytes.length - 1] ^= 1;
        files[path] = bytes;
      }
      final bad = await storedZip(other, files);
      await expectLater(
        BackupService(book).restore(bad),
        throwsA(isA<NotebookException>()),
      );
      expect(
        (await book.records).map((record) => record.id),
        unorderedEquals([local.id, if (!invalidDuration) original.id]),
      );
      expect(await book.repository.pendingMediaDeletions(), isEmpty);
      expect(
        await Directory('${home.path}/audio').list().length,
        invalidDuration ? 0 : 1,
      );
      if (!invalidDuration) {
        final saved = (await book.get(original.id))!;
        expect(
          await File(book.audioPath(saved)).readAsBytes(),
          await File(source.audioPath(original)).readAsBytes(),
        );
      }
    });
  }

  test('空间预检时替换选中的 ZIP 不会导入替换内容', () async {
    final original = await source.saveText('最初选中的备份');
    final selected = await BackupService(source).export();
    await source.saveText('替换包才有的内容');
    final replacement = await BackupService(source).export();
    final local = await book.saveText('本地已有记录');
    var replaced = false;
    final service = BackupService(
      book,
      availableBytes: (_) async {
        await selected.rename('${selected.path}.original');
        await replacement.copy(selected.path);
        replaced = true;
        return null;
      },
    );
    await expectLater(
      service.restore(selected),
      throwsA(
        isA<NotebookException>().having(
          (error) => error.message,
          'reason',
          contains('所选备份已变化'),
        ),
      ),
    );
    expect(replaced, isTrue);
    expect((await book.records).single.id, local.id);
    expect(await Directory('${home.path}/imports').list().isEmpty, isTrue);
    final alias = await Link('${selected.path}.alias')
        .create('${selected.path}.original');
    expect((await BackupService(book).restore(File(alias.path))).added, 1);
    expect((await book.get(original.id))?.body, original.body);
  });

  test('恢复中的运行态转写会排队恢复，而不永久停留在running', () async {
    final draft = await source.beginCapture();
    await writeWave(draft.path);
    final r = await source.finishCapture(draft);
    (await source.repository.transcriptionState(r.id, 'running'));
    await BackupService(book).restore(await BackupService(source).export());
    expect((await book.get(r.id))!.transcription, 'pending');
    expect(
      await File(book.audioPath((await book.get(r.id))!)).exists(),
      isTrue,
    );
  });

  test('恢复副本在提交前有持久清理意图，取消后移除副本与清理日志', () async {
    final draft = await source.beginCapture();
    await writeWave(draft.path);
    await source.finishCapture(draft);
    final backup = await BackupService(source).export();
    final service = BackupService(book);
    List<String>? pendingAtCopy;
    await expectLater(
      service.restore(
        backup,
        progress: (value) {
          if (value == 1) {
            pendingAtCopy = StorageProbe(book)
                .select('SELECT audio FROM pending_media_deletions')
                .map((r) => r['audio'] as String)
                .toList();
            service.cancelled = true;
          }
        },
      ),
      throwsA(isA<NotebookException>()),
    );
    expect(pendingAtCopy, hasLength(1));
    expect((await book.repository.pendingMediaDeletions()), isEmpty);
    expect(await Directory('${home.path}/audio').list().length, 0);
  });

  test('恢复收尾批量确认媒体清理意图', () async {
    await verifyRestoreCleanupWal(book);
  });

  test('恢复收尾只处理该批已登记的安全路径，保留现存引用', () async {
    final imports = await Directory('${home.path}/imports').create();
    final work = await imports.createTemp('current-');
    final otherWork = await imports.createTemp('different-');
    String name(String id) => RestoreStore.preparedMediaName(work.path, id);
    final foreignName = RestoreStore.preparedMediaName(otherWork.path, 'other');
    final vault = Directory('${home.path}/audio');
    final outside = await File('${home.path}/keep.wav')
        .writeAsString('outside');
    final unowned = await File('${vault.path}/${name('unowned')}')
        .writeAsString('unowned original');
    final unrelated = await File('${vault.path}/$foreignName')
        .writeAsString('different work');
    final owned = await File('${vault.path}/${name('owned')}')
        .writeAsString('staged');
    final draft = await book.beginCapture();
    await writeWave(draft.path);
    final record = await book.finishCapture(draft);
    final original = await File(book.audioPath(record))
        .rename('${vault.path}/${name(record.id)}');
    final originalBytes = await original.readAsBytes();
    final probe = StorageProbe(book);
    probe.execute('UPDATE records SET audio=? WHERE id=?', [
      name(record.id),
      record.id,
    ]);
    probe.execute(
      'INSERT INTO pending_media_deletions(audio) VALUES(?),(?),(?),(?)',
      ['../keep.wav', foreignName, name('owned'), name(record.id)],
    );
    seedRestoreCleanupStage(work, [
      ('outside', '../keep.wav'),
      ('unowned', name('unowned')),
      ('owned', name('owned')),
      (record.id, name(record.id)),
      ('other', foreignName),
    ]);

    final warnings = await book.repository.cleanupRestore(work.path);
    expect(await outside.readAsString(), 'outside');
    expect(await unowned.readAsString(), 'unowned original');
    expect(await unrelated.readAsString(), 'different work');
    expect(await owned.exists(), isFalse);
    expect(await original.readAsBytes(), originalBytes);
    expect((await book.get(record.id))?.audio, name(record.id));
    expect(warnings, 2);
    expect(await book.repository.pendingMediaDeletions(), [
      '../keep.wav',
      foreignName,
    ]);
  });

  test('恢复准备不认领已存在的文件或意图，合并拒绝其他任务的文件名', () async {
    final draft = await source.beginCapture();
    await writeWave(draft.path);
    final remote = await source.finishCapture(draft);
    final backup = await BackupService(source).export();
    final imports = await Directory('${home.path}/imports').create();
    final work = await imports.createTemp('current-');
    final otherWork = await imports.createTemp('other-');
    final name = RestoreStore.preparedMediaName(work.path, remote.id);
    final foreignName = RestoreStore.preparedMediaName(
      otherWork.path,
      remote.id,
    );
    final destination = File('${home.path}/audio/$name');
    final probe = StorageProbe(book);
    final progress = ReceivePort();
    try {
      expect(
        await runBackupCodec([
          'decode',
          backup.path,
          work.path,
        ], progress.sendPort),
        1,
      );
      await book.withMediaLease(() async {
        final occupied = throwsA(
          isA<NotebookException>().having(
            (error) => error.message,
            'reason',
            contains('已占用'),
          ),
        );
        await destination.writeAsString('existing original');
        await expectLater(book.repository.prepareRestore(work.path), occupied);
        expect(await book.repository.cleanupRestore(work.path), 0);
        expect(await destination.readAsString(), 'existing original');
        await destination.delete();

        probe.execute('INSERT INTO pending_media_deletions(audio) VALUES(?)', [
          name,
        ]);
        await expectLater(book.repository.prepareRestore(work.path), occupied);
        expect(await book.repository.cleanupRestore(work.path), 0);
        expect(await destination.exists(), isFalse);
        expect(await book.repository.pendingMediaDeletions(), [name]);
        probe.execute('DELETE FROM pending_media_deletions WHERE audio=?', [
          name,
        ]);

        await book.repository.prepareRestore(work.path);
        final stage = openIncoming(work.path);
        try {
          stage.execute('UPDATE incoming SET new_audio=?', [foreignName]);
          await expectLater(
            book.repository.mergeRestore(work.path),
            throwsA(isA<NotebookException>()),
          );
          expect(await book.records, isEmpty);
          expect(await book.repository.cleanupRestore(work.path), 1);
          expect(await destination.exists(), isTrue);
          stage.execute('UPDATE incoming SET new_audio=?', [name]);
        } finally {
          stage.close();
        }
        expect(await book.repository.cleanupRestore(work.path), 0);
        expect(await destination.exists(), isFalse);
      });
      expect(await book.repository.pendingMediaDeletions(), isEmpty);
    } finally {
      progress.close();
    }
  });
}
