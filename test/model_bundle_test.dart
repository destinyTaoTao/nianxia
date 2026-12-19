import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:nianxia/data/model_store.dart';
import 'package:nianxia/domain/record.dart';

import 'support/model_bundle_fixture.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory home;
  late ModelStore store;

  setUp(() async {
    home = await Directory.systemTemp.createTemp('nx-model-bundle-');
    store = ModelStore(Directory('${home.path}/models'), bundleModels());
  });

  tearDown(() async {
    await store.close();
    await home.delete(recursive: true);
  });

  const delivery = String.fromEnvironment('NIANXIA_MODEL_BUNDLE');
  if (delivery.isNotEmpty) {
    test('交付 ZIP 用应用清单离线核验，重开仍可用', () async {
      final models = ModelSpec.parse(
        await File('assets/models.json').readAsString(),
      );
      final first = ModelStore(store.home, models);
      final reopened = ModelStore(store.home, models);
      addTearDown(first.close);
      addTearDown(reopened.close);
      var attempts = 0;
      await HttpOverrides.runZoned(
        () async {
          await first.importBundle(File(delivery));
          await first.close();
          for (final id in ['sensevoice', 'bge']) {
            expect(await reopened.ready(id), isTrue);
          }
        },
        createHttpClient: (_) {
          attempts++;
          throw StateError('unexpected HTTP client');
        },
      );
      expect(attempts, 0);
    }, timeout: const Timeout(Duration(minutes: 2)));
  }

  test('关闭与预检并发时不再开始安装，也不发布半成品', () async {
    final zip = await writeModelBundle(home);
    final pending = store.importBundle(zip);
    final failure = expectLater(pending, throwsStateError);
    await store.close();
    await failure;
    expect(store.home.existsSync(), isFalse);
    expect(store.progress, isEmpty);
  });

  test('本地头与目录不一致的模型包无法通过预检', () async {
    final zip = await writeModelBundle(home);
    final bytes = await zip.readAsBytes();
    for (final offset in [6, 8, 14, 18, 22, 30]) {
      final bad = [...bytes];
      bad[offset] ^= 1;
      await zip.writeAsBytes(bad);
      await expectLater(
        store.importBundle(zip),
        throwsA(isA<NotebookException>()),
      );
      expect(store.home.existsSync(), isFalse);
    }
  });

  test('离线包按公开文件名取字节，再按内置清单校验两套模型', () async {
    final zip = await writeModelBundle(home);
    final transfers = <String>{};
    store.addListener(() {
      for (final id in store.progress.keys) {
        expect(store.importing(id), isTrue);
        transfers.add(id);
      }
    });
    await HttpOverrides.runZoned(
      () => store.importBundle(zip),
      createHttpClient: (_) => throw StateError('must remain offline'),
    );
    expect(transfers, {'sensevoice', 'bge'});
    expect(await store.ready('bge'), isTrue);
    expect(await store.ready('sensevoice'), isTrue);
    expect(await File(store.file('bge', 'model.int8.onnx')).readAsBytes(), [
      5,
      6,
      7,
    ]);
    expect(
      await File(store.file('sensevoice', 'model.int8.onnx')).readAsBytes(),
      [1, 2, 3],
    );
    expect(await zip.exists(), isTrue);
    expect(store.errors, isEmpty);
    expect(store.progress, isEmpty);
    expect(
      await store.home.list(recursive: true).where((f) => f is File).length,
      6,
    );
  });

  test('一套摘要不对时继续保留另一套，重试只补尚未就绪的模型', () async {
    final bad = await writeModelBundle(
      home,
      change: (entries) {
        entries['按意思查找/model_int8.onnx'] = [1, 2, 3];
      },
    );
    await expectLater(
      store.importBundle(bad),
      throwsA(isA<NotebookException>()),
    );
    expect(await store.ready('bge'), isFalse);
    expect(await store.ready('sensevoice'), isTrue);
    expect(store.errors.keys, ['bge']);
    final again = <String>{};
    store.addListener(() => again.addAll(store.progress.keys));
    await store.importBundle(await writeModelBundle(home));
    expect(again, {'bge'});
    expect(store.errors, isEmpty);
    expect(await store.ready('bge'), isTrue);
    expect(await store.ready('sensevoice'), isTrue);
    expect(
      store.home.listSync().any((e) => e.path.endsWith('.partial')),
      isFalse,
    );
  });

  test('不完整、冒名、夹带额外路径、压缩和截断的 ZIP 均在写入前拒绝', () async {
    for (final change in <void Function(Map<String, List<int>>)>[
      (files) => files.remove('语音转文字/tokens.txt'),
      (files) => files['按意思查找/vocab.txt'] = [1],
      (files) => files['../escape'] = [9],
      (files) => files['语音转文字/other.txt'] = files.remove('语音转文字/tokens.txt')!,
      (files) => files.remove('来源与许可/models.json'),
    ]) {
      final file = await writeModelBundle(home, change: change);
      await expectLater(
        store.importBundle(file),
        throwsA(isA<NotebookException>()),
      );
    }
    final compressed = await writeModelBundle(home, deflate: true);
    await expectLater(
      store.importBundle(compressed),
      throwsA(isA<NotebookException>()),
    );
    final truncated = await writeModelBundle(home);
    final bytes = await truncated.readAsBytes();
    await truncated.writeAsBytes(bytes.sublist(0, bytes.length - 26));
    await expectLater(
      store.importBundle(truncated),
      throwsA(isA<NotebookException>()),
    );
    expect(await store.home.exists(), isFalse);
    expect(await File('${home.path}/escape').exists(), isFalse);
    expect(store.progress, isEmpty);
  });

  test('单独取消语音模型后不影响语义查找，两个任务结束后才返回', () async {
    final zip = await writeModelBundle(home);
    store.addListener(() {
      if (store.progress.containsKey('sensevoice')) store.cancel('sensevoice');
    });
    await expectLater(
      store.importBundle(zip),
      throwsA(isA<NotebookException>()),
    );
    expect(store.progress, isEmpty);
    expect(store.errors['sensevoice'], contains('取消'));
    expect(await store.ready('sensevoice'), isFalse);
    expect(await store.ready('bge'), isTrue);
    expect(
      store.home.listSync().any((e) => e.path.endsWith('.partial')),
      isFalse,
    );
  });
}
