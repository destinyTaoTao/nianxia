import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nianxia/data/model_store.dart';
import 'package:nianxia/platform/local_models.dart';
import 'package:nianxia/domain/record.dart';

ModelSpec fixtureModel(Uri uri, {String weights = 'weights'}) => ModelSpec(
  id: 'test',
  version: 'v1',
  label: '测试模型',
  files: [
    ModelFile(
      name: 'model.onnx',
      url: uri,
      bytes: utf8.encode(weights).length,
      sha256: sha256.convert(utf8.encode(weights)).toString(),
    ),
  ],
);

void main() {
  test('缺失模型返回不可用，其他能力仍可检查', () async {
    final home = await Directory.systemTemp.createTemp('nianxia-no-model-');
    addTearDown(() => home.delete(recursive: true));
    final store = ModelStore(home, [fixtureModel(Uri())]);
    addTearDown(store.dispose);

    expect(await store.ready('absent'), isFalse);
    expect(await store.ready('test'), isFalse);
  });

  test('已校验文件改成同样大小后必须重新校验', () async {
    final home = await Directory.systemTemp.createTemp('nianxia-model-change-');
    addTearDown(() => home.delete(recursive: true));
    final model = fixtureModel(Uri());
    final store = ModelStore(home, [model]);
    addTearDown(store.dispose);
    final dir = await store.directory(model).create();
    await File('${dir.path}/.ready').writeAsString(model.version);
    final weights = File(store.file('test', 'model.onnx'));
    await weights.writeAsString('weights');
    expect(await store.ready('test'), isTrue);

    await weights.writeAsString('damaged');
    await weights.setLastModified(DateTime.utc(2020));
    expect(await store.ready('test'), isFalse);
  });

  test('同一路径更换预期摘要时不会沿用旧校验', () async {
    final home = await Directory.systemTemp.createTemp('nianxia-model-hash-');
    addTearDown(() => home.delete(recursive: true));
    final models = [fixtureModel(Uri())];
    final store = ModelStore(home, models);
    addTearDown(store.dispose);
    final dir = await store.directory(models.single).create();
    await File('${dir.path}/.ready').writeAsString(models.single.version);
    await File(store.file('test', 'model.onnx')).writeAsString('weights');
    expect(await store.ready('test'), isTrue);

    models[0] = fixtureModel(Uri(), weights: 'changed');
    expect(await store.ready('test'), isFalse);
  });

  group('从本机准备离线模型', () {
    late Directory home;
    late ModelSpec model;
    late ModelStore store;
    late File weights, tokens;

    setUp(() async {
      home = await Directory.systemTemp.createTemp('nianxia-model-import-');
      weights = await File('${home.path}/renamed.dat').writeAsString('weights');
      tokens = await File('${home.path}/extra.txt').writeAsString('abc');
      model = ModelSpec(
        id: 'test',
        version: 'v1',
        label: '测试模型',
        files: [
          fixtureModel(Uri()).files.single,
          ModelFile(
            name: 'tokens.txt',
            url: Uri(),
            bytes: 3,
            sha256: sha256.convert(utf8.encode('abc')).toString(),
          ),
        ],
      );
      store = ModelStore(Directory('${home.path}/models'), [model]);
    });
    tearDown(() async {
      await store.close();
      await home.delete(recursive: true);
    });

    test('允许乱序和改名，全程不建网络客户端，只按内置清单发布', () async {
      await HttpOverrides.runZoned(
        () => store.importFiles('test', [tokens, weights]),
        createHttpClient: (_) => throw StateError('不应联网'),
      );
      expect(await store.ready('test'), isTrue);
      expect(
        await File(store.file('test', 'model.onnx')).readAsString(),
        'weights',
      );
      expect(
        await File(store.file('test', 'tokens.txt')).readAsString(),
        'abc',
      );
      expect(await tokens.exists(), isTrue);
      expect(await weights.exists(), isTrue);
      expect(store.progress, isEmpty);
      expect(store.errors, isEmpty);
    });

    test('漏选、重复、多选和同大小错误内容均不发布，也不替换已用版本', () async {
      final bad = await File('${home.path}/invalid.txt').writeAsString('xyz');
      for (final files in [
        [weights],
        [tokens, tokens],
        [tokens, weights, bad],
        [weights, bad],
      ]) {
        await expectLater(
          store.importFiles('test', files),
          throwsA(isA<NotebookException>()),
        );
        expect(await store.ready('test'), isFalse);
        expect(
          await Directory('${store.directory(model).path}.partial').exists(),
          isFalse,
        );
        expect(store.errors['test'], isNot(contains(home.path)));
        expect(store.errors['test'], contains('文件'));
      }
      await store.importFiles('test', [weights, tokens]);
      await expectLater(
        store.importFiles('test', [weights, bad]),
        throwsA(isA<NotebookException>()),
      );
      expect(await store.ready('test'), isTrue);
      expect(
        await File(store.file('test', 'tokens.txt')).readAsString(),
        'abc',
      );
    });

    test('校验前取消会清除暂存，可重试，来源文件不受影响', () async {
      void cancelAtEnd() {
        if (store.progress['test'] == 1) store.cancel('test');
      }

      store.addListener(cancelAtEnd);
      await expectLater(
        store.importFiles('test', [weights, tokens]),
        throwsA(isA<NotebookException>()),
      );
      store.removeListener(cancelAtEnd);
      expect(store.errors['test'], contains('导入已取消'));
      expect(await store.ready('test'), isFalse);
      expect(
        await Directory('${store.directory(model).path}.partial').exists(),
        isFalse,
      );
      await store.importFiles('test', [weights, tokens]);
      expect(await store.ready('test'), isTrue);
      expect(store.errors, isEmpty);
    });

    test('导入和下载不能共享来自不同来源的成功结果', () async {
      final pending = store.importFiles('test', [weights, tokens]);
      await expectLater(
        store.download('test'),
        throwsA(isA<NotebookException>()),
      );
      await expectLater(
        store.importFiles('test', [tokens]),
        throwsA(isA<NotebookException>()),
      );
      await pending;
      expect(await store.ready('test'), isTrue);
    });
  });

  test('并发下载共享同一次校验与启用结果', () async {
    final home = await Directory.systemTemp.createTemp('nianxia-model-share-');
    addTearDown(() => home.delete(recursive: true));
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    final requested = Completer<void>();
    final respond = Completer<void>();
    var requests = 0;
    server.listen((req) async {
      requests++;
      if (!requested.isCompleted) requested.complete();
      await respond.future;
      await req.response.close();
    });
    final uri = Uri.parse('http://127.0.0.1:${server.port}/model');
    final store = ModelStore(home, [fixtureModel(uri)]);
    addTearDown(store.dispose);

    final first = expectLater(store.download('test'), throwsA(anything));
    await requested.future;
    final second = expectLater(store.download('test'), throwsA(anything));
    respond.complete();
    await Future.wait([first, second]);
    expect(requests, 1);
    expect(await store.ready('test'), isFalse);
  });

  test('最后一块进度后关闭时不启用模型，重开可重新下载', () async {
    final home = await Directory.systemTemp.createTemp('nianxia-model-stop-');
    addTearDown(() => home.delete(recursive: true));
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    server.listen((req) async {
      req.response.contentLength = 7;
      req.response.write('weights');
      await req.response.close();
    });
    final uri = Uri.parse('http://127.0.0.1:${server.port}/model');
    final model = fixtureModel(uri);
    final store = ModelStore(home, [model]);
    final stopped = Completer<void>();
    void onProgress() {
      if (store.progress['test'] != 1) return;
      // Let notifyListeners finish before disposing on the next microtask.
      scheduleMicrotask(() => stopped.complete(store.close()));
    }

    store.addListener(onProgress);

    final rejected = expectLater(
      store.download('test'),
      throwsA(isA<NotebookException>()),
    );
    await stopped.future;
    expect(await store.directory(model).exists(), isFalse);
    expect(await home.list().toList(), isEmpty);
    await rejected;

    final replacement = ModelStore(home, [model]);
    addTearDown(replacement.dispose);
    await replacement.download('test');
    expect(await replacement.ready('test'), isTrue);
  });

  test('同一目标的替换实例等待前一次清理，再开始下载', () async {
    final home = await Directory.systemTemp.createTemp('nianxia-model-reopen-');
    addTearDown(() => home.delete(recursive: true));
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    final firstRequested = Completer<void>();
    final secondRequested = Completer<void>();
    final finishFirst = Completer<void>();
    server.listen((req) async {
      if (!firstRequested.isCompleted) {
        firstRequested.complete();
        await finishFirst.future;
      } else {
        secondRequested.complete();
        req.response.write('weights');
      }
      await req.response.close();
    });
    final uri = Uri.parse('http://127.0.0.1:${server.port}/model');
    final first = ModelStore(home, [fixtureModel(uri)]);
    final second = ModelStore(home, [fixtureModel(uri)]);
    addTearDown(first.close);
    addTearDown(second.close);
    final failure = expectLater(first.download('test'), throwsA(anything));
    await firstRequested.future;
    final success = expectLater(second.download('test'), completes);
    final overlapped = await Future.any([
      secondRequested.future.then((_) => true),
      Future<bool>.delayed(const Duration(milliseconds: 350), () => false),
    ]);
    finishFirst.complete();

    await failure;
    await success;
    expect(overlapped, isFalse);
    expect(await second.ready('test'), isTrue);
  });

  test('识别引擎未就绪错误不承诺调用方音频的保留状态', () async {
    final home = await Directory.systemTemp.createTemp('nianxia-model-error-');
    final store = ModelStore(home, [
      const ModelSpec(
        id: 'sensevoice',
        version: 'test',
        label: 'test',
        files: [],
      ),
    ]);
    try {
      await expectLater(
        LocalModels(store).transcribe('caller-owned.wav'),
        throwsA(
          isA<NotebookException>()
              .having((e) => e.message, 'reason', contains('语音模型'))
              .having((e) => e.message, 'ownership', isNot(contains('保留'))),
        ),
      );
    } finally {
      store.dispose();
      await home.delete(recursive: true);
    }
  });

  test('下载文件大小及 SHA-256 都正确后才原子启用，损坏重试保留旧版本', () async {
    final home = await Directory.systemTemp.createTemp('nianxia-model-');
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    var corrupt = false;
    server.listen((req) async {
      req.response.add(utf8.encode(corrupt ? 'damaged' : 'weights'));
      await req.response.close();
    });
    final uri = Uri.parse('http://127.0.0.1:${server.port}/model');
    final good = fixtureModel(uri);
    final store = ModelStore(home, [good]);
    try {
      expect(await store.ready('test'), isFalse);
      await store.download('test');
      expect(await store.ready('test'), isTrue);
      corrupt = true;
      final update = ModelSpec(
        id: 'test',
        version: 'v2',
        label: '测试模型',
        files: good.files,
      );
      final next = ModelStore(home, [update]);
      await expectLater(next.download('test'), throwsA(anything));
      expect(await next.ready('test'), isFalse);
      expect(await store.ready('test'), isTrue);
      expect(
        await File('${store.directory(good).path}/model.onnx').readAsString(),
        'weights',
      );
    } finally {
      await server.close(force: true);
      await home.delete(recursive: true);
    }
  });
  test('BGE tokenizer 保留大小写，中文拆字，WordPiece 与特殊 token 对齐', () {
    final tok = BertTokenizer([
      '[PAD]',
      '[UNK]',
      '[CLS]',
      '[SEP]',
      '中',
      '文',
      'SQL',
      '##ite',
      '!',
    ]);
    expect(tok.encode('中文 SQLite!'), [2, 4, 5, 6, 7, 8, 3]);
    expect(tok.encode('sqlite'), [2, 1, 3]);
  });
  test('BERT 清理零宽控制字符，保持中文分词和原有大小写', () {
    final tok = BertTokenizer(['[PAD]', '[UNK]', '[CLS]', '[SEP]', '中', '文']);
    expect(tok.encode('中\u200b文'), [2, 4, 5, 3]);
  });
}
