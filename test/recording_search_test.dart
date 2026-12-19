import 'dart:io';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:nianxia/app/diagnostics.dart';
import 'package:nianxia/app/notebook.dart';
import 'package:nianxia/domain/diagnostic_event.dart';
import 'package:nianxia/domain/ports.dart';
import 'package:nianxia/data/capture_store.dart';

import 'support/storage_probe.dart';

Future<void> writeWave(String path, {bool interrupted = false}) async {
  final b = ByteData(32044);
  void tag(int at, String s) {
    for (var i = 0; i < s.length; i++) {
      b.setUint8(at + i, s.codeUnitAt(i));
    }
  }

  tag(0, 'RIFF');
  b.setUint32(4, interrupted ? 0 : 32036, Endian.little);
  tag(8, 'WAVE');
  tag(12, 'fmt ');
  b.setUint32(16, 16, Endian.little);
  b.setUint16(20, 1, Endian.little);
  b.setUint16(22, 1, Endian.little);
  b.setUint32(24, 16000, Endian.little);
  b.setUint32(28, 32000, Endian.little);
  b.setUint16(32, 2, Endian.little);
  b.setUint16(34, 16, Endian.little);
  tag(36, 'data');
  b.setUint32(40, interrupted ? 0 : 32000, Endian.little);
  await File(path).writeAsBytes(b.buffer.asUint8List(), flush: true);
}

class TextTranscriber implements Transcriber {
  TextTranscriber(this.text);
  final Future<String> text;
  @override
  Future<String> transcribe(String path) => text;
}

class UnitEmbedder implements Embedder {
  @override
  Future<List<double>> embed(String text, {required bool query}) async => [
    1,
    ...List<double>.filled(511, 0),
  ];
}

class UnavailableEmbedder implements Embedder {
  @override
  Future<List<double>> embed(String text, {required bool query}) async {
    throw const NotebookException('未就绪');
  }
}

class _BeforeCommitDiagnostics extends LocalDiagnostics {
  _BeforeCommitDiagnostics(super.directory);

  Future<void> Function()? beforeCommit;

  @override
  Future<T> trace<T>(
    DiagnosticKind kind,
    Future<T> Function() action, {
    DiagnosticPhase phase = DiagnosticPhase.run,
    int? sourceRevision,
    int modelGeneration = 0,
    int attempt = 0,
    DiagnosticResult Function(T)? resultOf,
    DiagnosticResult Function(Object)? failureResultOf,
  }) async {
    if (kind == DiagnosticKind.sourceWrite) {
      final inject = beforeCommit;
      beforeCommit = null;
      await inject?.call();
    }
    return super.trace(
      kind,
      action,
      phase: phase,
      sourceRevision: sourceRevision,
      modelGeneration: modelGeneration,
      attempt: attempt,
      resultOf: resultOf,
      failureResultOf: failureResultOf,
    );
  }
}

final class _AfterAudioMove extends IOOverrides {
  _AfterAudioMove(this.source, this.mutate);
  final String source;
  final Future<void> Function(File) mutate;

  @override
  File createFile(String path) {
    final file = super.createFile(path);
    return path == source ? _ObservedMove(file, mutate) : file;
  }
}

class _ObservedMove implements File {
  _ObservedMove(this.file, this.mutate);
  final File file;
  final Future<void> Function(File) mutate;

  @override
  String get path => file.path;
  @override
  Future<bool> exists() => file.exists();
  @override
  Future<int> length() => file.length();
  @override
  Future<RandomAccessFile> open({FileMode mode = FileMode.read}) =>
      file.open(mode: mode);
  @override
  Stream<List<int>> openRead([int? start, int? end]) =>
      file.openRead(start, end);
  @override
  Future<String> resolveSymbolicLinks() => file.resolveSymbolicLinks();
  @override
  Future<File> rename(String newPath) async {
    final moved = await file.rename(newPath);
    await mutate(moved);
    return moved;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  late Directory home;
  late Notebook book;
  setUp(() async {
    home = await Directory.systemTemp.createTemp('nianxia-record-test-');
    book = await Notebook.open(home);
  });
  tearDown(() async {
    await book.close();
    await home.delete(recursive: true);
  });

  test('移动凭据写成后改写的音频不会通过最终内容核验', () async {
    final draft = await book.beginCapture();
    await writeWave(draft.path);
    final original = await File(draft.path).readAsBytes();
    final rewritten = Uint8List.fromList(original)..[100] = 0x42;
    var changed = false;
    await expectLater(
      IOOverrides.runWithIOOverrides(
        () => book.finishCapture(draft),
        _AfterAudioMove(draft.path, (moved) async {
          expect(await moved.readAsBytes(), original);
          await moved.writeAsBytes(rewritten, flush: true);
          changed = true;
        }),
      ),
      throwsA(isA<NotebookException>()),
    );
    expect(changed, isTrue);
    expect(await book.get(draft.id), isNull);
    expect(
      await File(book.captures.audio('${draft.id}.wav')).readAsBytes(),
      rewritten,
    );
    expect((await book.recoveryPage()).entries.single.id, 'd:${draft.id}');
  });

  test('移动完成后同长度音频被改写时拒绝提交，复原后只保存一次', () async {
    await book.close();
    final diagnostics = _BeforeCommitDiagnostics(
      Directory('${home.path}/diagnostics'),
    );
    addTearDown(diagnostics.close);
    book = await Notebook.open(home, diagnostics: diagnostics);
    final parent = await book.saveText('已存在的合成记录');
    final draft = await book.beginCapture(parentId: parent.id);
    await writeWave(draft.path);
    final original = await File(draft.path).readAsBytes();
    final replacement = Uint8List.fromList(original)..[100] = 0x21;
    final target = File(book.captures.audio('${draft.id}.wav'));
    diagnostics.beforeCommit = () async {
      expect(await target.readAsBytes(), original);
      final modified = await target.lastModified();
      await Future<void>.delayed(const Duration(milliseconds: 30));
      await target.writeAsBytes(replacement, flush: true);
      await target.setLastModified(modified);
    };
    await expectLater(
      book.finishCapture(draft),
      throwsA(
        isA<NotebookException>().having(
          (error) => error.message,
          'save status',
          contains('记录未保存'),
        ),
      ),
    );
    expect((await book.records).single.id, parent.id);
    expect(await target.readAsBytes(), replacement);
    final receipt = LocalCaptureMove.fromJournal(
      await book.captures.readJournal(draft.id),
    );
    expect(receipt, isNotNull);
    expect(await receipt!.matches(target), isFalse);

    await target.writeAsBytes(original, flush: true);
    final saved = await book.finishCapture(draft);
    expect(saved.id, draft.id);
    expect(saved.parentId, parent.id);
    expect((await book.finishCapture(draft)).id, draft.id);
    expect(await book.records, hasLength(2));
    expect(await target.readAsBytes(), original);
    expect(book.captures.marker(draft.id).existsSync(), isFalse);
  });
  test('录音先验证落盘，转写不覆盖并发编辑，删除后不复活', () async {
    final draft = await book.beginCapture();
    await writeWave(draft.path);
    final r = await book.finishCapture(draft);
    expect(r.durationMs, 1000);
    expect(File(book.audioPath(r)).existsSync(), isTrue);
    final task = book.transcribe(
      r.id,
      TextTranscriber(
        Future.delayed(const Duration(milliseconds: 20), () => '识别结果'),
      ),
    );
    await book.edit(r.id, '用户修订', expectedRevision: r.revision);
    expect(await task, isFalse);
    expect((await book.get(r.id))!.body, '用户修订');
    final retry = book.transcribe(
      r.id,
      TextTranscriber(
        Future.delayed(const Duration(milliseconds: 20), () => '迟到结果'),
      ),
    );
    await book.delete(r.id);
    expect(await retry, isFalse);
    expect((await book.records), isEmpty);
    expect(await File(book.audioPath(r)).exists(), isFalse);
  });
  test('重启恢复中断的有效 WAV，取消及查询不会产生记录', () async {
    final draft = await book.beginCapture();
    await writeWave(draft.path, interrupted: true);
    await book.close();
    book = await Notebook.open(home);
    expect((await book.records).single.durationMs, 1000);
    expect(book.recoveredCount, 1);
    expect(
      await validateWave(File(book.audioPath((await book.records).single))),
      1000,
    );
    final query = await book.beginCapture(query: true);
    await writeWave(query.path);
    expect(
      await book.transcribeQuery(query, TextTranscriber(Future.value('产品想法'))),
      '产品想法',
    );
    expect(await File(query.path).exists(), isFalse);
    final cancel = await book.beginCapture();
    await writeWave(cancel.path);
    await book.cancelCapture(cancel);
    expect((await book.records).length, 1);
  });
  test('已封口、旧日志和非标准 WAV 的奇数尾部保留原字节供核对', () async {
    final originals = <String, Uint8List>{};
    for (final kind in ['finalized', 'legacy', 'unknownHeader']) {
      final draft = await book.beginCapture();
      final file = File(draft.path);
      await writeWave(file.path, interrupted: kind != 'finalized');
      final data = await file.readAsBytes();
      if (kind == 'legacy') {
        // Canonical open header with an old journal that cannot prove ownership.
        ByteData.sublistView(data).setUint32(4, 36, Endian.little);
        final marker = book.captures.marker(draft.id);
        final journal = await book.captures.readJournal(draft.id);
        journal.remove('localCaptureVersion');
        await marker.writeAsString(jsonEncode(journal), flush: true);
      }
      final odd = Uint8List.fromList([...data, 0xd7]);
      await file.writeAsBytes(odd, flush: true);
      originals[draft.id] = odd;
    }
    await book.close();
    book = await Notebook.open(home);
    expect(await book.records, isEmpty);
    expect(
      book.recoveryDrafts.map((draft) => draft.id),
      unorderedEquals(originals.keys),
    );
    for (final entry in originals.entries) {
      expect(
        await File(book.captures.draftAudio(entry.key)).readAsBytes(),
        entry.value,
      );
      expect(book.captures.marker(entry.key).existsSync(), isTrue);
    }
  });
  test('同名目标与草稿同时存在时，保存和启动恢复都保留两份音频', () async {
    final draft = await book.beginCapture();
    await writeWave(draft.path);
    final source = File(draft.path);
    final original = await source.readAsBytes();
    final other = Uint8List.fromList(original)..last = 42;
    final target = File(book.captures.audio('${draft.id}.wav'));
    await target.writeAsBytes(other);
    await expectLater(
      book.finishCapture(draft),
      throwsA(isA<NotebookException>()),
    );
    await book.close();
    book = await Notebook.open(home);

    expect(await book.get(draft.id), isNull);
    expect(await source.readAsBytes(), original);
    expect(await target.readAsBytes(), other);
    expect((await book.recoveryPage()).entries.single.id, 'd:${draft.id}');
  });

  test('明确丢弃后拒绝迟到保存，且重启后保留冲突目标', () async {
    final draft = await book.beginCapture();
    await writeWave(draft.path);
    final target = File(book.captures.audio('${draft.id}.wav'));
    await writeWave(target.path);
    final other = await target.readAsBytes()
      ..last = 71;
    await target.writeAsBytes(other);
    await book.requestLocalCaptureDiscard(draft);
    await expectLater(
      book.finishCapture(draft),
      throwsA(isA<NotebookException>()),
    );
    await File(draft.path).delete(); // Simulate interruption during cleanup.
    await book.close();
    book = await Notebook.open(home, deferMaintenance: true);
    await book.cancelCapture(draft);

    expect(await book.get(draft.id), isNull);
    expect(await target.readAsBytes(), other);
    expect(await book.captures.marker(draft.id).exists(), isFalse);
  });

  test('启动恢复保留内容标识与文件名不一致的日志和音频', () async {
    final draft = await book.beginCapture();
    await writeWave(draft.path);
    final other = await book.beginCapture();
    final misplaced = book.captures.marker(other.id);
    final original = await book.captures.marker(draft.id).readAsBytes();
    await misplaced.writeAsBytes(original);
    await book.captures.marker(draft.id).delete();
    await book.close();
    book = await Notebook.open(home);

    expect(await book.records, isEmpty);
    expect(await misplaced.readAsBytes(), original);
    expect(await File(draft.path).exists(), isTrue);
    expect(book.recoveryWarnings, greaterThan(0));
  });

  test('启动恢复不会通过链接修复或导入外部 WAV', () async {
    final draft = await book.beginCapture();
    final outside = await Directory.systemTemp.createTemp(
      'nx-capture-outside-',
    );
    addTearDown(() => outside.delete(recursive: true));
    final raw = File('${outside.path}/synthetic.wav');
    await writeWave(raw.path, interrupted: true);
    final original = await raw.readAsBytes();
    await Link(draft.path).create(raw.path);
    await book.close();
    book = await Notebook.open(home);

    expect(await book.get(draft.id), isNull);
    expect(await raw.readAsBytes(), original);
    expect(await Link(draft.path).exists(), isTrue);
    expect(await book.captures.marker(draft.id).exists(), isTrue);
  }, skip: Platform.isWindows);

  test('旧丢弃日志清理时保留其他记录引用的同名音频', () async {
    final draft = await book.beginCapture();
    final name = '${draft.id}.wav';
    final target = File(book.captures.audio(name));
    await writeWave(target.path);
    final original = await target.readAsBytes();
    final other = await book.saveText('同一原音的其他记录');
    StorageProbe(book).execute(
      'UPDATE records SET audio=?,duration_ms=1000 WHERE id=?',
      [name, other.id],
    );
    await book.captures
        .marker(draft.id)
        .writeAsString('{"discarded":true}', flush: true);
    await book.close();
    book = await Notebook.open(home);

    expect(await target.readAsBytes(), original);
    expect((await book.get(other.id))?.audio, name);
    expect(await book.get(draft.id), isNull);
    expect(await book.captures.marker(draft.id).exists(), isFalse);
  });

  test('音频已移动但写库失败时，重启恢复且只落一条记录', () async {
    final draft = await book.beginCapture();
    await writeWave(draft.path);
    final original = await File(draft.path).readAsBytes();
    final probe = StorageProbe(book);
    probe.execute(
      "CREATE TRIGGER fail_capture BEFORE INSERT ON records BEGIN SELECT RAISE(ABORT,'capture fixture'); END",
    );
    await expectLater(
      book.finishCapture(draft),
      throwsA(isA<NotebookException>()),
    );
    expect(await File(draft.path).exists(), isFalse);
    final marker = book.captures.marker(draft.id);
    final pending = await marker.readAsBytes();
    probe.execute('DROP TRIGGER fail_capture');
    await book.close();
    book = await Notebook.open(home);

    final recovered = (await book.records).single;
    expect(recovered.id, draft.id);
    expect(await File(book.audioPath(recovered)).readAsBytes(), original);
    expect(await marker.exists(), isFalse);
    await marker.writeAsBytes(pending);
    await book.close();
    book = await Notebook.open(home);
    expect((await book.records).single.id, recovered.id);
    expect(book.recoveredCount, 0);
    expect(await marker.exists(), isFalse);
  });

  test('新日志没有移动凭据时不接管或删除同名目标', () async {
    final draft = await book.beginCapture();
    final target = File(book.captures.audio('${draft.id}.wav'));
    await writeWave(target.path);
    final bytes = await target.readAsBytes();
    await book.close();
    book = await Notebook.open(home, deferMaintenance: true);

    expect(await book.get(draft.id), isNull);
    expect((await book.recoveryPage()).entries.single.id, 'd:${draft.id}');
    await book.cancelCapture(draft);
    expect(await target.readAsBytes(), bytes);
    expect(await book.captures.marker(draft.id).exists(), isFalse);
  });

  test('写库失败后被替换的同长度 WAV 不会通过恢复或丢弃核验', () async {
    final draft = await book.beginCapture();
    await writeWave(draft.path);
    final probe = StorageProbe(book);
    probe.execute(
      "CREATE TRIGGER fail_capture BEFORE INSERT ON records BEGIN SELECT RAISE(ABORT,'capture fixture'); END",
    );
    await expectLater(
      book.finishCapture(draft),
      throwsA(isA<NotebookException>()),
    );
    final target = File(book.captures.audio('${draft.id}.wav'));
    final replacement = await target.readAsBytes()
      ..last = 42;
    await target.writeAsBytes(replacement);
    probe.execute('DROP TRIGGER fail_capture');
    await book.close();
    book = await Notebook.open(home, deferMaintenance: true);

    expect(await book.get(draft.id), isNull);
    await book.cancelCapture(draft);
    expect(await target.readAsBytes(), replacement);
  });

  test('移动凭据写入后仍留在草稿目录的 WAV 可以恢复', () async {
    final draft = await book.beginCapture();
    await writeWave(draft.path);
    final original = await File(draft.path).readAsBytes();
    final probe = StorageProbe(book);
    probe.execute(
      "CREATE TRIGGER fail_capture BEFORE INSERT ON records BEGIN SELECT RAISE(ABORT,'capture fixture'); END",
    );
    await expectLater(
      book.finishCapture(draft),
      throwsA(isA<NotebookException>()),
    );
    await File(book.captures.audio('${draft.id}.wav')).rename(draft.path);
    probe.execute('DROP TRIGGER fail_capture');
    await book.close();
    book = await Notebook.open(home);

    final recovered = (await book.records).single;
    expect(recovered.id, draft.id);
    expect(await File(book.audioPath(recovered)).readAsBytes(), original);
  });

  test('独立保存的确认在写库失败与重启后仍有效', () async {
    final parent = await book.saveText('将被删除的来源');
    final draft = await book.beginCapture(parentId: parent.id);
    await writeWave(draft.path);
    await book.delete(parent.id);
    await expectLater(
      book.finishCapture(draft),
      throwsA(isA<NotebookException>()),
    );
    final probe = StorageProbe(book);
    probe.execute(
      "CREATE TRIGGER fail_capture BEFORE INSERT ON records BEGIN SELECT RAISE(ABORT,'capture fixture'); END",
    );
    await expectLater(
      book.finishCapture(draft, standalone: true),
      throwsA(isA<NotebookException>()),
    );
    probe.execute('DROP TRIGGER fail_capture');
    await book.close();
    book = await Notebook.open(home);

    final recovered = (await book.records).single;
    expect(recovered.id, draft.id);
    expect(recovered.parentId, isNull);
  });

  test('记录标识被其他记录占用时不冒认已保存，并保留恢复日志', () async {
    final draft = await book.beginCapture();
    await writeWave(draft.path);
    final marker = book.captures.marker(draft.id);
    final original = await marker.readAsBytes();
    await book.repository.insert(
      Record(
        id: draft.id,
        body: '同标识的既有记录',
        createdAt: draft.createdAt,
        timezone: draft.timezone,
        offsetMinutes: draft.offsetMinutes,
      ),
    );

    await expectLater(
      book.finishCapture(draft),
      throwsA(isA<NotebookException>()),
    );
    await book.close();
    book = await Notebook.open(home);
    expect((await book.records).single.body, '同标识的既有记录');
    expect(await marker.readAsBytes(), original);
    expect((await book.recoveryPage()).entries.single.id, 'd:${draft.id}');
  });

  test('写库失败后有匹配凭据的音频可以显式丢弃', () async {
    final draft = await book.beginCapture();
    await writeWave(draft.path);
    final probe = StorageProbe(book);
    probe.execute(
      "CREATE TRIGGER fail_capture BEFORE INSERT ON records BEGIN SELECT RAISE(ABORT,'capture fixture'); END",
    );
    await expectLater(
      book.finishCapture(draft),
      throwsA(isA<NotebookException>()),
    );
    final target = File(book.captures.audio('${draft.id}.wav'));
    expect(await target.exists(), isTrue);
    await book.cancelCapture(draft);
    expect(await target.exists(), isFalse);
    expect(await book.captures.marker(draft.id).exists(), isFalse);
  });

  test('没有移动凭据的旧日志仍可恢复已移动音频', () async {
    final draft = await book.beginCapture();
    await writeWave(draft.path);
    final original = await File(draft.path).readAsBytes();
    await book.captures
        .marker(draft.id)
        .writeAsString(jsonEncode(draft.toJson()));
    await File(draft.path).rename(book.captures.audio('${draft.id}.wav'));
    await book.close();
    book = await Notebook.open(home);

    final recovered = (await book.records).single;
    expect(recovered.id, draft.id);
    expect(await File(book.audioPath(recovered)).readAsBytes(), original);
  });

  test('已移动的旧日志可以持久化独立保存确认', () async {
    final parent = await book.saveText('旧录音来源');
    final draft = await book.beginCapture(parentId: parent.id);
    await writeWave(draft.path);
    await book.captures
        .marker(draft.id)
        .writeAsString(
          jsonEncode({
            ...draft.toJson(),
            'createdAt': draft.createdAt.toIso8601String().replaceFirst(
              'Z',
              '+00:00',
            ),
          }),
        );
    await File(draft.path).rename(book.captures.audio('${draft.id}.wav'));
    await book.delete(parent.id);
    final probe = StorageProbe(book);
    probe.execute(
      "CREATE TRIGGER fail_capture BEFORE INSERT ON records BEGIN SELECT RAISE(ABORT,'capture fixture'); END",
    );
    await expectLater(
      book.finishCapture(draft, standalone: true),
      throwsA(isA<NotebookException>()),
    );
    probe.execute('DROP TRIGGER fail_capture');
    await book.close();
    book = await Notebook.open(home);
    expect((await book.records).single.id, draft.id);
    expect((await book.get(draft.id))?.parentId, isNull);
  });

  test('已有记录的旧日志在音频损坏时保留，重复保存不误报成功', () async {
    final draft = await book.beginCapture();
    await writeWave(draft.path);
    final saved = await book.finishCapture(draft);
    final marker = book.captures.marker(draft.id);
    await marker.writeAsString(jsonEncode(draft.toJson()));
    final invalid = [1, 2, 3, 4];
    final audio = File(book.audioPath(saved));
    await audio.writeAsBytes(invalid);

    await expectLater(
      book.finishCapture(draft),
      throwsA(isA<NotebookException>()),
    );
    await book.close();
    book = await Notebook.open(home);
    expect((await book.records).single.id, draft.id);
    expect(await marker.exists(), isTrue);
    expect(await audio.readAsBytes(), invalid);
  });
  test('追加可查，日期可筛选，编辑删除与收藏持久一致', () async {
    final parent = await book.saveText('不要自动上传');
    final child = await book.saveText('ＳＱＬｉｔｅ 与中文检索', parentId: parent.id);
    await book.favorite(parent.id, true);
    expect((await book.search('sqlite')).single.record.id, child.id);
    expect((await book.search('中文')).single.record.parentId, parent.id);
    expect(await book.search('不存在'), isEmpty);
    expect(await book.search('中文', from: DateTime(2100)), isEmpty);
    await book.edit(child.id, '改用本地数据库', expectedRevision: child.revision);
    expect(await book.search('sqlite'), isEmpty);
    expect((await book.get(parent.id))!.favorite, isTrue);
    await book.delete(parent.id);
    expect(await book.search('数据库'), isEmpty);
    expect((await book.records), isEmpty);
  });
  test('损坏录音不显示成功，空白正文与过期修订被拒绝', () async {
    final draft = await book.beginCapture();
    await File(draft.path).writeAsString('not audio');
    await expectLater(
      book.finishCapture(draft),
      throwsA(isA<NotebookException>()),
    );
    expect((await book.records), isEmpty);
    await book.cancelCapture(draft);
    await expectLater(book.saveText('  '), throwsA(isA<NotebookException>()));
    final r = await book.saveText('原文');
    await book.edit(r.id, '修改', expectedRevision: r.revision);
    await expectLater(
      book.edit(r.id, '旧页面', expectedRevision: r.revision),
      throwsA(isA<NotebookException>()),
    );
    expect((await book.get(r.id))!.body, '修改');
  });
  test('平台 WAV 的额外 chunk 不会误判损坏，恢复后可再次校验', () async {
    final draft = await book.beginCapture();
    await writeWave(draft.path);
    final old = await File(draft.path).readAsBytes();
    final bytes = Uint8List(old.length + 16);
    bytes.setRange(0, 36, old.sublist(0, 36));
    bytes.setRange(36, 40, 'JUNK'.codeUnits);
    ByteData.sublistView(bytes).setUint32(40, 8, Endian.little);
    bytes.setRange(52, bytes.length, old.sublist(36));
    ByteData.sublistView(bytes).setUint32(4, bytes.length - 8, Endian.little);
    await File(draft.path).writeAsBytes(bytes);
    final saved = await book.finishCapture(draft);
    expect(saved.durationMs, 1000);
    expect(await validateWave(File(book.audioPath(saved))), 1000);
  });

  test('迟到的取消不能删除已提交记录的原音频', () async {
    final draft = await book.beginCapture();
    await writeWave(draft.path);
    final saved = await book.finishCapture(draft);
    await expectLater(
      book.cancelCapture(draft),
      throwsA(isA<NotebookException>()),
    );
    expect((await book.get(saved.id)), isNotNull);
    expect(await File(book.audioPath(saved)).exists(), isTrue);
  });

  test('语义推理失败仍返回关键词结果，并明确报告降级', () async {
    await book.saveText('本地关键词查找');
    final result = await book.search('关键词', embedder: UnavailableEmbedder());
    expect(result.single.record.body, '本地关键词查找');
    expect(result.semanticUsed, isFalse);
    expect(result.fallbackReason, contains('语义'));
  });
  test('模型或索引算法版本改变后旧向量被重建，同版重启保留', () async {
    await book.setSearchModelVersion('bge-v1');
    final r = await book.saveText('原始正文');
    await book.index(r.id, UnitEmbedder());
    expect(
      (await book.search('另一种说法', embedder: UnitEmbedder())).single.record.id,
      r.id,
    );
    await book.close();
    book = await Notebook.open(home);
    await book.setSearchModelVersion('bge-v1');
    expect(
      (await book.search('另一种说法', embedder: UnitEmbedder())).single.record.id,
      r.id,
    );
    await book.setSearchModelVersion('bge-v2');
    expect(await book.search('另一种说法', embedder: UnitEmbedder()), isEmpty);
  });

  test('缓存清理失败不把成功的原始编辑或转写误报成失败', () async {
    final draft = await book.beginCapture();
    await writeWave(draft.path);
    final r = await book.finishCapture(draft);
    await book.edit(r.id, '原始正文', expectedRevision: r.revision);
    await book.index(r.id, UnitEmbedder());
    StorageProbe(book).execute(
      "CREATE TRIGGER fail_cache_delete BEFORE DELETE ON record_embeddings BEGIN SELECT RAISE(ABORT,'cache failure'); END",
    );
    await book.edit(
      r.id,
      '用户修订',
      expectedRevision: (await book.get(r.id))!.revision,
    );
    expect((await book.get(r.id))!.body, '用户修订');
    expect(await book.search('另一种说法', embedder: UnitEmbedder()), isEmpty);
    expect(
      await book.transcribe(r.id, TextTranscriber(Future.value('原始识别'))),
      isTrue,
    );
    expect((await book.get(r.id))!.body, '用户修订');
    expect((await book.get(r.id))!.transcript, '原始识别');
    expect((await book.get(r.id))!.transcription, 'done');
  });
}
