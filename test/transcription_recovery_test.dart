import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:nianxia/app/notebook.dart';
import 'package:nianxia/domain/ports.dart';

import 'recording_search_test.dart' show writeWave;
import 'support/storage_probe.dart';

class _Engine implements Transcriber {
  _Engine(this.result);
  final Future<String> Function() result;
  int calls = 0;
  @override
  Future<String> transcribe(String path) {
    calls++;
    return result();
  }
}

void main() {
  late Directory home;
  late Notebook book;
  late Record audio;
  setUp(() async {
    home = await Directory.systemTemp.createTemp('nx-transcribe-retry-');
    book = await Notebook.open(home);
    final draft = await book.beginCapture();
    await writeWave(draft.path);
    audio = await book.finishCapture(draft);
  });
  tearDown(() async {
    await book.close();
    await home.delete(recursive: true);
  });
  test('相同转写不制造新修订或使手写正文的整理和向量失效', () async {
    Future<bool> run(String value) =>
        book.transcribe(audio.id, _Engine(() async => value));
    expect(await run('第一次识别'), isTrue);
    final first = (await book.get(audio.id))!;
    expect(first.revision, audio.revision + 1);
    expect(first.body, '第一次识别');
    await book.edit(audio.id, '手写正文', expectedRevision: first.revision);
    final edited = (await book.get(audio.id))!;
    await book.setSearchModelVersion('retry-v1');
    expect(
      await book.repository.embedding(audio.id, edited.revision, [1, 0]),
      isTrue,
    );
    expect(
      await book.repository.derived(audio.id, edited.revision, {
        'title': '手写标题',
        'points': [],
        'tasks': [],
      }),
      isTrue,
    );
    expect(await run('  第一次识别\n'), isTrue);
    final retry = (await book.repository.all(includeVectors: true)).single;
    expect(retry.revision, edited.revision);
    expect(retry.transcription, 'done');
    expect(retry.transcript, '第一次识别');
    expect(retry.body, edited.body);
    expect(retry.vectorRevision, edited.revision);
    expect(retry.vector, [1, 0]);
    expect(retry.organization?['title'], '手写标题');
    expect(retry.organizationStale, isFalse);
    expect(await run('第二次识别有新内容'), isTrue);
    final changed = (await book.get(audio.id))!;
    expect(changed.revision, edited.revision + 1);
    expect(changed.transcript, '第二次识别有新内容');
    expect(changed.body, edited.body);
    expect(changed.organizationStale, isTrue);
  });

  for (final action in ['编辑', '删除']) {
    test('相同转写在推理期间发生$action仍拒绝过期写回', () async {
      expect(
        await book.transcribe(audio.id, _Engine(() async => '原文')),
        isTrue,
      );
      final stored = (await book.get(audio.id))!;
      final engine = _Engine(() async {
        if (action == '编辑') {
          await book.edit(audio.id, '新正文', expectedRevision: stored.revision);
        } else {
          await book.delete(audio.id);
        }
        return '原文';
      });
      expect(await book.transcribe(audio.id, engine), isFalse);
      final current = await book.get(audio.id);
      if (action == '编辑') {
        expect(current!.body, '新正文');
        expect(current.revision, stored.revision + 1);
        expect(current.transcription, 'stale');
      } else {
        expect(current, isNull);
      }
    });
  }

  test('running写入失败后释放在途标记，原音和正文保留，同会话可再转写', () async {
    final engine = _Engine(() async => '真实重试的转写');
    StorageProbe(book).execute(
      "CREATE TRIGGER reject_running BEFORE UPDATE OF transcription ON records WHEN NEW.transcription='running' BEGIN SELECT RAISE(ABORT,'controlled running failure'); END",
    );
    await expectLater(
      book.transcribe(audio.id, engine),
      throwsA(isA<NotebookException>()),
    );
    expect(engine.calls, 0);
    expect(await File(book.audioPath(audio)).length(), greaterThan(44));
    StorageProbe(book).execute('DROP TRIGGER reject_running');
    await book.edit(audio.id, '用户保留的正文', expectedRevision: audio.revision);
    expect(await book.transcribe(audio.id, engine), isTrue);
    expect(engine.calls, 1);
    final current = (await book.get(audio.id))!;
    expect(current.body, '用户保留的正文');
    expect(current.transcript, '真实重试的转写');
    expect(current.transcription, 'done');
  });
  test('失败状态写入也失败时保留推理原始错误，之后仍能重试', () async {
    const failure = FileSystemException('controlled inference failure');
    final engine = _Engine(() async => throw failure);
    StorageProbe(book).execute(
      "CREATE TRIGGER reject_failure BEFORE UPDATE OF transcription ON records WHEN NEW.transcription='failed' BEGIN SELECT RAISE(ABORT,'controlled failure-state failure'); END",
    );
    await expectLater(
      book.transcribe(audio.id, engine),
      throwsA(same(failure)),
    );
    expect(await File(book.audioPath(audio)).exists(), isTrue);
    StorageProbe(book).execute('DROP TRIGGER reject_failure');
    expect(
      await book.transcribe(audio.id, _Engine(() async => '恢复后的转写')),
      isTrue,
    );
    expect((await book.get(audio.id))!.transcript, '恢复后的转写');
  });
}
