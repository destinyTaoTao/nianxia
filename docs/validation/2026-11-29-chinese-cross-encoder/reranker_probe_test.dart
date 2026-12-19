import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:onnxruntime/onnxruntime.dart' as ort;

void main() {
  test('锁定 INT8 交叉编码器对两个候选批次运行单线程 CPU 推理', () async {
    const corpus = String.fromEnvironment('NIANXIA_RERANK_CORPUS');
    const modelPath = String.fromEnvironment('NIANXIA_RERANK_MODEL');
    const libraryPath = String.fromEnvironment('NIANXIA_RERANK_DYLIB');
    const shortlist = bool.fromEnvironment('NIANXIA_RERANK_SHORTLIST');
    expect(corpus, isNotEmpty);
    expect(modelPath, isNotEmpty);
    expect(libraryPath, isNotEmpty);
    final output = File('$corpus/reranker.json');
    expect(await output.exists(), isFalse);
    final model = File(modelPath);
    expect(await model.length(), 279301077);
    final modelSha = (await sha256.bind(model.openRead()).first).toString();
    expect(
      modelSha,
      'dd98f3e67837d23210a6b7550c08cced4f61845b940ac45be3565840a10f3244',
    );
    final librarySha = await sha256.bind(File(libraryPath).openRead()).first;
    DynamicLibrary.open(libraryPath);
    final packedBytes = await File('$corpus/packed.json').readAsBytes();
    final packed = jsonDecode(utf8.decode(packedBytes)) as Map<String, dynamic>;
    if (shortlist) {
      expect(packed['modelSha256'], modelSha);
      expect(packed['librarySha256'], librarySha.toString());
    }
    final cases = (packed['queries'] as List).cast<Map<String, dynamic>>();
    expect(cases, hasLength(100));
    final baselineRss = ProcessInfo.currentRss;
    var sampledRss = baselineRss;
    final setup = Stopwatch()..start();
    final env = ort.OrtEnv.instance;
    env.init(level: ort.OrtLoggingLevel.error);
    addTearDown(env.release);
    final options = ort.OrtSessionOptions()
      ..setIntraOpNumThreads(1)
      ..setInterOpNumThreads(1);
    late final ort.OrtSession session;
    try {
      session = ort.OrtSession.fromFile(model, options);
    } finally {
      options.release();
    }
    setup.stop();
    addTearDown(session.release);
    expect(
      session.inputNames,
      unorderedEquals(['input_ids', 'attention_mask']),
    );
    expect(session.outputNames, ['logits']);
    sampledRss = math.max(sampledRss, ProcessInfo.currentRss);

    List<double> infer(Map<String, dynamic> batch) {
      final rows = (batch['ids'] as List).length;
      final width = batch['width'] as int;
      expect(rows, inInclusiveRange(shortlist ? 3 : 6, 10));
      expect(width, inInclusiveRange(1, 512));
      final inputs = <String, ort.OrtValue>{};
      final run = ort.OrtRunOptions();
      List<ort.OrtValue?>? out;
      try {
        for (final name in session.inputNames) {
          final numbers = (batch[name] as List).cast<int>();
          expect(numbers.length, rows * width);
          inputs[name] = ort.OrtValueTensor.createTensorWithDataList(
            Int64List.fromList(numbers),
            [rows, width],
          );
        }
        out = session.run(run, inputs);
        final values = (out.single!.value as List).cast<List<dynamic>>();
        final scores = values.map((v) => (v.single as num).toDouble()).toList();
        expect(scores.length, rows);
        expect(scores.every((v) => v.isFinite), isTrue);
        return scores;
      } finally {
        run.release();
        for (final tensor in inputs.values) {
          tensor.release();
        }
        for (final tensor in out ?? const <ort.OrtValue?>[]) {
          tensor?.release();
        }
      }
    }

    if (shortlist) {
      final measured = _measureShortlist(cases, infer);
      final probe = File(
        'docs/validation/2026-11-29-chinese-cross-encoder/reranker_probe_test.dart',
      );
      await output.writeAsString(
        '${jsonEncode({'packedSha256': sha256.convert(packedBytes).toString(), 'modelSha256': modelSha, 'librarySha256': librarySha.toString(), 'probeSha256': (await sha256.bind(probe.openRead()).first).toString(), 'queries': measured})}\n',
        flush: true,
      );
      return;
    }

    const modes = ['all', 'top6'];
    final warm = Stopwatch()..start();
    for (final mode in modes) {
      infer((cases.first['batches'] as Map)[mode] as Map<String, dynamic>);
    }
    warm.stop();
    final result = <Map<String, Object>>[];
    for (var i = 0; i < cases.length; i++) {
      final item = cases[i];
      final measured = <String, Object>{};
      for (final mode in i.isEven ? modes : modes.reversed) {
        final batch = (item['batches'] as Map)[mode] as Map<String, dynamic>;
        expect((batch['ids'] as List).length >= 6, isTrue);
        if (mode == 'top6') expect(batch['ids'], hasLength(6));
        final watch = Stopwatch()..start();
        final logits = infer(batch);
        watch.stop();
        sampledRss = math.max(sampledRss, ProcessInfo.currentRss);
        measured[mode] = {
          'logits': logits,
          'elapsedUs': watch.elapsedMicroseconds,
        };
      }
      result.add({'qid': item['qid'] as String, 'batches': measured});
    }
    await output.writeAsString(
      '${jsonEncode({'packedSha256': sha256.convert(packedBytes).toString(), 'modelSha256': modelSha, 'modelBytes': 279301077, 'librarySha256': librarySha.toString(), 'initUs': setup.elapsedMicroseconds, 'twoWarmupBatchesUs': warm.elapsedMicroseconds, 'sampledStartupRssBytes': baselineRss, 'sampledAfterCallMaxRssBytes': sampledRss, 'queries': result})}\n',
      flush: true,
    );
  }, timeout: const Timeout(Duration(minutes: 12)));
}

List<Map<String, Object>> _measureShortlist(
  List<Map<String, dynamic>> cases,
  List<double> Function(Map<String, dynamic>) infer,
) {
  const modes = ['baseline', 'singleBatch', 'lengthBuckets'];
  Map<String, Object> run(List<Map<String, dynamic>> batches) {
    final ids = <String>[];
    final logits = <double>[];
    var elapsed = 0;
    for (final batch in batches) {
      ids.addAll((batch['ids'] as List).cast<String>());
      final watch = Stopwatch()..start();
      final values = infer(batch);
      watch.stop();
      elapsed += watch.elapsedMicroseconds;
      logits.addAll(values);
    }
    return {'ids': ids, 'logits': logits, 'elapsedUs': elapsed};
  }

  List<Map<String, dynamic>> batches(Map<String, dynamic> row, String mode) =>
      ((row['batches'] as Map)[mode] as List).cast<Map<String, dynamic>>();

  for (final mode in modes) {
    run(batches(cases.first, mode));
  }
  final measurements = <Map<String, Object>>[];
  for (final (index, item) in cases.indexed) {
    final measured = <String, Object>{};
    final repeatedInputs = <String, Map<String, Object>>{};
    for (var offset = 0; offset < modes.length; offset++) {
      final mode = modes[(index + offset) % modes.length];
      final group = batches(item, mode);
      final bucketed = mode == 'lengthBuckets';
      expect(group, hasLength(bucketed ? 2 : 1));
      for (final input in group) {
        expect(input['ids'], hasLength(bucketed ? 3 : 6));
      }
      // Identical groups use one measurement and the very same logits.
      measured[mode] = repeatedInputs.putIfAbsent(
        jsonEncode(group),
        () => run(group),
      );
    }
    measurements.add({'qid': item['qid'] as String, 'batches': measured});
  }
  return measurements;
}
