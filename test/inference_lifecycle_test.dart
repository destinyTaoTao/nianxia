import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:nianxia/app/notebook.dart' show Notebook;
import 'package:nianxia/data/model_store.dart';
import 'package:nianxia/domain/record.dart';
import 'package:nianxia/domain/search_page.dart';
import 'package:nianxia/platform/local_models.dart';
import 'package:nianxia/platform/semantic_model.dart';

class _WaitingForReadiness extends ModelStore {
  _WaitingForReadiness(Directory home, String id)
    : super(home, [
        ModelSpec(id: id, version: 'test', label: 'test', files: []),
      ]);

  final entered = Completer<void>();
  final release = Completer<bool>();
  var fileLookups = 0;

  @override
  Future<bool> ready(String id) {
    entered.complete();
    return release.future;
  }

  @override
  String file(String id, String name) {
    fileLookups++;
    throw StateError('an abandoned request should never acquire a model path');
  }
}

void main() {
  for (final id in ['sensevoice', 'bge']) {
    test('$id 检查模型文件期间关闭时不会启动原生推理', () async {
      final home = await Directory.systemTemp.createTemp(
        'nianxia-close-ready-',
      );
      addTearDown(() => home.delete(recursive: true));
      final store = _WaitingForReadiness(home, id);
      final runtime = LocalModels(store);
      final work = id == 'sensevoice'
          ? runtime.transcribe('fixture.wav')
          : runtime.embed('查询', query: true);
      final rejected = expectLater(work, throwsA(isA<NotebookException>()));
      await store.entered.future;
      final closing = runtime.close();
      store.release.complete(true);
      await Future.wait([rejected, closing]);
      expect(store.fileLookups, 0);
    });
  }
  test('查找取消贯通模型就绪检查，校验完成后不再读取模型路径', () async {
    final home = await Directory.systemTemp.createTemp('nianxia-cancel-ready-');
    addTearDown(() => home.delete(recursive: true));
    final book = await Notebook.open(home);
    addTearDown(book.close);
    final store = _WaitingForReadiness(home, 'bge');
    final runtime = LocalModels(store);
    addTearDown(() async {
      if (!store.release.isCompleted) store.release.complete(false);
      await runtime.close();
    });

    final token = SearchCancellation();
    final request = book.searchPage(
      SearchQuery(text: '本地查找'),
      embedder: runtime,
      cancellation: token,
    );
    await store.entered.future;
    final cancelled = expectLater(
      request.timeout(const Duration(milliseconds: 300)),
      throwsA(same(SearchCancellation.error)),
    );
    token.cancel();
    await cancelled;

    final drained = runtime.queue.run(() async {});
    store.release.complete(true);
    await drained;
    expect(store.fileLookups, 0);
  });

  test('关闭未启动的语义 worker 时立即拒绝后续请求', () async {
    final semantic = SemanticModel();
    final closing = semantic.close();
    await expectLater(
      semantic.embed((model: '', vocabulary: '', generation: ''), '查找', true),
      throwsA(isA<NotebookException>()),
    );
    await closing;
  });
  test(
    'closeWaitsForNativeRelease even after pending caller is rejected',
    () async {
      final queue = InferenceQueue();
      final entered = Completer<void>();
      final release = Completer<void>();
      var freed = false;
      final active = queue.run(() async {
        entered.complete();
        try {
          await release.future;
          return 1;
        } finally {
          freed = true;
        }
      });
      final rejection = expectLater(active, throwsA(isA<NotebookException>()));
      await entered.future;
      var closed = false;
      final closing = queue.close().then((_) => closed = true);
      await Future<void>.delayed(Duration.zero);
      expect(closed, isFalse);
      expect(freed, isFalse);
      release.complete();
      await closing;
      await rejection;
      expect(freed, isTrue);
    },
  );
  test('capturePriorityPausesQueuedWork and preserves foreground ordering on resume', () async {
    final queue = InferenceQueue();
    queue.paused = true;
    final order = <int>[];
    final background = queue.run(() async => order.add(2), foreground: false);
    final foreground = queue.run(() async => order.add(1));
    await Future<void>.delayed(Duration.zero);
    expect(order, isEmpty);
    queue.paused = false;
    await Future.wait([foreground, background]);
    expect(order, [1, 2]);
    await queue.close();
  });
}
