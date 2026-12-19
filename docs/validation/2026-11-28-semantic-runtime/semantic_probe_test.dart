import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nianxia/data/model_store.dart';
import 'package:nianxia/domain/record.dart';
import 'package:nianxia/platform/bge_onnx_session.dart';
import 'package:nianxia/platform/local_models.dart';
import 'package:nianxia/platform/semantic_model.dart';
import 'package:onnxruntime/onnxruntime.dart' as ort;

class _CopiedVocabularyStore extends ModelStore {
  _CopiedVocabularyStore(super.home, super.models, this.vocabulary);

  final String vocabulary;

  @override
  String file(String id, String name) =>
      name == 'vocab.txt' ? vocabulary : super.file(id, name);
}

void main() {
  const fixture = String.fromEnvironment('NIANXIA_BGE_FIXTURE');
  const library = String.fromEnvironment('NIANXIA_BGE_DYLIB');
  setUpAll(() {
    if (library.isNotEmpty) DynamicLibrary.open(library);
  });
  test('已固定摘要的真实 BGE 模型，测量语义推理并校验输出', () async {
    expect(fixture, isNotEmpty, reason: '请提供单独准备的公开模型夹具目录');
    final manifest = ModelSpec.parse(
      await File('assets/models.json').readAsString(),
    );
    final spec = manifest.singleWhere((model) => model.id == 'bge');
    final samples = [
      (text: '数据库回滚', query: true),
      (text: '技术债与异步事务', query: true),
      (text: 'SQLite sparse index 更新', query: true),
      (text: '周末沿湖散步', query: true),
      (text: List.filled(54, '数据库查询与失败恢复。').join(), query: false),
    ];
    final timings = <List<int>>[];
    final digests = <String>[];
    for (var round = 0; round < 3; round++) {
      final store = ModelStore(Directory(fixture), [spec]);
      final models = LocalModels(store);
      try {
        expect(await store.ready('bge'), isTrue);
        final timingsThisRound = <int>[];
        for (final sample in samples) {
          final watch = Stopwatch()..start();
          final result = await models.embed(sample.text, query: sample.query);
          timingsThisRound.add(watch.elapsedMicroseconds);
          expect(result.length, 512);
          final norm2 = result.fold(0.0, (sum, value) => sum + value * value);
          expect(norm2, closeTo(1, 1e-12));
          final values = ByteData(result.length * 8);
          for (var i = 0; i < result.length; i++) {
            values.setFloat64(i * 8, result[i], Endian.little);
          }
          final digest = sha256.convert(values.buffer.asUint8List()).toString();
          if (round == 0) {
            digests.add(digest);
          } else {
            expect(digest, digests[timingsThisRound.length - 1]);
          }
        }
        timings.add(timingsThisRound);
      } finally {
        await models.close();
      }
    }
    // ignore: avoid_print
    print(
      jsonEncode({
        'model': spec.version,
        'vectors': digests,
        'microseconds': timings,
      }),
    );
  });

  test('损坏模型和错误张量返回原生错误，真实 BGE 保持可用', () async {
    expect(fixture, isNotEmpty);
    final spec = ModelSpec.parse(
      await File('assets/models.json').readAsString(),
    ).singleWhere((model) => model.id == 'bge');
    final store = ModelStore(Directory(fixture), [spec]);
    addTearDown(store.close);
    expect(await store.ready('bge'), isTrue);
    final temp = await Directory.systemTemp.createTemp('nianxia-bge-errors-');
    addTearDown(() => temp.delete(recursive: true));
    final invalid = await File('${temp.path}/broken.onnx').writeAsBytes([255]);
    expect(() => BgeOnnxSession.open(invalid.path), throwsA(isA<Exception>()));

    final session = BgeOnnxSession.open(store.file('bge', 'model.int8.onnx'));
    addTearDown(session.close);
    final inputs = <ort.OrtValue>[];
    try {
      for (final _ in session.inputNames) {
        inputs.add(
          ort.OrtValueTensor.createTensorWithDataList(Int64List(2), [2]),
        );
      }
      expect(
        () => session.runCls(inputs),
        throwsA(
          predicate<Exception>((error) => error.toString().contains('rank')),
        ),
      );
    } finally {
      for (final input in inputs) {
        input.release();
      }
    }
    inputs.clear();
    late Float32List output;
    try {
      for (final _ in session.inputNames) {
        inputs.add(
          ort.OrtValueTensor.createTensorWithDataList(Int64List(2), [1, 2]),
        );
      }
      output = session.runCls(inputs);
      expect(output, hasLength(512));
    } finally {
      for (final input in inputs) {
        input.release();
      }
    }
    final copied = output.toList();
    session.close();
    expect(output, copied);
    expect(() => session.runCls([]), throwsA(isA<NotebookException>()));
  });

  // ONNX IR 8/opset 13 Identity graphs. Their output exactly matches the
  // specified input type and shape, so the native run itself succeeds.
  const badOutputs = [
    (
      name: 'rank',
      shape: [1, 512],
      isInteger: false,
      bytes:
          'CAg6hAEKKQoKdGVzdF9pbnB1dBIRbGFzdF9oaWRkZW5fc3RhdGUiCElkZW50aXR5EhJv'
          'dXRwdXRfc2hhcGVfcHJvYmVaHQoKdGVzdF9pbnB1dBIPCg0IARIJCgIIAQoDCIAE'
          'YiQKEWxhc3RfaGlkZGVuX3N0YXRlEg8KDQgBEgkKAggBCgMIgARCAhAN',
      message: '向量模型输出契约不匹配。',
    ),
    (
      name: 'dtype',
      shape: [1, 1, 512],
      isInteger: true,
      bytes:
          'CAg6jAEKKQoKdGVzdF9pbnB1dBIRbGFzdF9oaWRkZW5fc3RhdGUiCElkZW50aXR5EhJv'
          'dXRwdXRfc2hhcGVfcHJvYmVaIQoKdGVzdF9pbnB1dBITChEIBxINCgIIAQoCCAEK'
          'AwiABGIoChFsYXN0X2hpZGRlbl9zdGF0ZRITChEIBxINCgIIAQoCCAEKAwiABEICEA0=',
      message: '向量模型输出契约不匹配。',
    ),
    (
      name: 'width',
      shape: [1, 1, 256],
      isInteger: false,
      bytes:
          'CAg6jAEKKQoKdGVzdF9pbnB1dBIRbGFzdF9oaWRkZW5fc3RhdGUiCElkZW50aXR5EhJv'
          'dXRwdXRfc2hhcGVfcHJvYmVaIQoKdGVzdF9pbnB1dBITChEIARINCgIIAQoCCAEK'
          'AwiAAmIoChFsYXN0X2hpZGRlbl9zdGF0ZRITChEIARINCgIIAQoCCAEKAwiAAkICEA0=',
      message: '向量模型输出维度不匹配。',
    ),
    (
      name: 'empty sequence',
      shape: [1, 0, 512],
      isInteger: false,
      bytes:
          'CAg6jAEKKQoKdGVzdF9pbnB1dBIRbGFzdF9oaWRkZW5fc3RhdGUiCElkZW50aXR5EhJv'
          'dXRwdXRfc2hhcGVfcHJvYmVaIQoKdGVzdF9pbnB1dBITChEIARINCgIIAQoCCAAK'
          'AwiABGIoChFsYXN0X2hpZGRlbl9zdGF0ZRITChEIARINCgIIAQoCCAAKAwiABEICEA0=',
      message: '向量模型输出维度不匹配。',
    ),
  ];
  for (final fixture in badOutputs) {
    test('拒绝 ONNX 输出的错误 ${fixture.name}', () async {
      final temp = await Directory.systemTemp.createTemp('nianxia-bge-output-');
      addTearDown(() => temp.delete(recursive: true));
      final model = await File('${temp.path}/identity.onnx')
          .writeAsBytes(base64Decode(fixture.bytes));
      final session = BgeOnnxSession.open(model.path);
      addTearDown(session.close);
      final elements = fixture.shape.fold(1, (count, dim) => count * dim);
      final input = ort.OrtValueTensor.createTensorWithDataList(
        fixture.isInteger ? Int64List(elements) : Float32List(elements),
        fixture.shape,
      );
      try {
        expect(
          () => session.runCls([input]),
          throwsA(
            isA<NotebookException>().having(
              (error) => error.toString(),
              'message',
              fixture.message,
            ),
          ),
        );
      } finally {
        input.release();
      }
    });
  }

  test('重复查询复用会话，内存压力、后台和空闲会清理', () async {
    expect(fixture, isNotEmpty);
    final spec = ModelSpec.parse(
      await File('assets/models.json').readAsString(),
    ).singleWhere((model) => model.id == 'bge');
    final home = Directory(fixture);
    final temp = await Directory.systemTemp.createTemp('nianxia-bge-vocab-');
    addTearDown(() => temp.delete(recursive: true));
    final sourceStore = ModelStore(home, [spec]);
    addTearDown(sourceStore.close);
    expect(await sourceStore.ready('bge'), isTrue);
    final original = File(sourceStore.file('bge', 'vocab.txt'));
    final copied = await original.copy('${temp.path}/vocab.txt');
    final models = LocalModels(
      _CopiedVocabularyStore(home, [spec], copied.path),
    );
    addTearDown(models.close);

    Future<List<double>> embed() => models.embed('数据库查询', query: true);
    final response = await embed();
    final first = response.toList();
    response[0] = 10;
    // This test-owned copy distinguishes cached inference from disk reloads.
    await copied.delete();
    expect(await embed(), first);
    final document = await models.embed('数据库查询', query: false);
    expect(document, isNot(equals(first)));
    expect(await embed(), first);

    await models.trimMemory();
    await expectLater(embed(), throwsA(isA<FileSystemException>()));
    await original.copy(copied.path);
    expect(await embed(), first);

    models.setAppForeground(false);
    expect(await embed(), first);
    await copied.delete();
    await expectLater(embed(), throwsA(isA<FileSystemException>()));

    await original.copy(copied.path);
    models.setAppForeground(true);
    expect(await embed(), first);
    await copied.delete();
    await Future<void>.delayed(const Duration(seconds: 13));
    await expectLater(embed(), throwsA(isA<FileSystemException>()));
    await original.copy(copied.path);
    expect(await embed(), first);
  });

  test('同一查询在模型代际改变后重新读取词表和计算向量', () async {
    expect(fixture, isNotEmpty);
    final spec = ModelSpec.parse(
      await File('assets/models.json').readAsString(),
    ).singleWhere((model) => model.id == 'bge');
    final store = ModelStore(Directory(fixture), [spec]);
    addTearDown(store.close);
    expect(await store.ready('bge'), isTrue);
    final temp = await Directory.systemTemp.createTemp(
      'nianxia-bge-generation-',
    );
    addTearDown(() => temp.delete(recursive: true));
    final vocabulary = await File(store.file('bge', 'vocab.txt'))
        .copy('${temp.path}/vocab.txt');
    final worker = SemanticModel();
    addTearDown(worker.close);
    final files = (
      model: store.file('bge', 'model.int8.onnx'),
      vocabulary: vocabulary.path,
      generation: 'fixture-a',
    );
    final first = await worker.embed(files, '数据库查询', true);
    expect(await worker.embed(files, '数据库查询', true), first);
    final words = await vocabulary.readAsLines();
    final database = words.indexOf('数');
    final alternative = words.indexOf('航');
    expect(database, greaterThanOrEqualTo(0));
    expect(alternative, greaterThanOrEqualTo(0));
    final originalToken = words[database];
    words[database] = words[alternative];
    words[alternative] = originalToken;
    await vocabulary.writeAsString('${words.join('\n')}\n');

    final replacement = (
      model: files.model,
      vocabulary: files.vocabulary,
      generation: 'fixture-b',
    );
    final updated = await worker.embed(replacement, '数据库查询', true);
    expect(updated, isNot(equals(first)));
    expect(await worker.embed(replacement, '数据库查询', true), updated);
  });
}
