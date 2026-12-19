import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nianxia/platform/semantic_model.dart';

final _hexLine = RegExp(r'^\s*(?:0x[0-9a-f]{8} ){4}\s(.*)$');
final _totals = RegExp(r'(\d+) leaks? for (\d+) total leaked bytes');

Map<String, int> _matchingAllocations(String report, List<String> names) {
  final result = {for (final name in names) name: 0};
  for (final block in report.split('\nLeak: ').skip(1)) {
    final payload = block
        .split('\n')
        .map(_hexLine.firstMatch)
        .whereType<RegExpMatch>()
        .map((line) => line.group(1))
        .join();
    for (final name in names) {
      if (payload.startsWith(name)) result[name] = result[name]! + 1;
    }
  }
  return result;
}

void main() {
  const fixture = String.fromEnvironment('NIANXIA_MEMORY_FIXTURE');
  const output = String.fromEnvironment('NIANXIA_MEMORY_OUTPUT');
  const runs = int.fromEnvironment('NIANXIA_MEMORY_RUNS');
  const reopen = bool.fromEnvironment('NIANXIA_MEMORY_REOPEN');
  const library = String.fromEnvironment('NIANXIA_MEMORY_LIBRARY');
  test('real BGE releases native port names, model path and log tag', () async {
    expect(Platform.isMacOS, isTrue);
    expect(Platform.environment['MallocStackLogging'], '1');
    expect(runs, greaterThan(0));
    for (final path in [fixture, output, library]) {
      expect(path, isNotEmpty);
    }
    expect(await File(output).exists(), isFalse);
    DynamicLibrary.open(library);
    final files = (
      model: '$fixture/model.int8.onnx',
      vocabulary: '$fixture/vocab.txt',
      generation: 'public-bge-fixture',
    );
    final manifest = jsonDecode(
      await File('assets/models.json').readAsString(),
    );
    final spec = (manifest as List).cast<Map>().singleWhere(
      (item) => item['id'] == 'bge',
    );
    final digests = <String, String>{};
    for (final asset in (spec['files'] as List).cast<Map>()) {
      final name = asset['name'] as String;
      final digest = await sha256.bind(File('$fixture/$name').openRead()).first;
      expect(digest.toString(), asset['sha256']);
      digests[name] = digest.toString();
    }

    final model = SemanticModel();
    final watch = Stopwatch()..start();
    String? vectorDigest;
    try {
      for (var i = 0; i < runs; i++) {
        // Alternate raw keys that tokenize identically so every call reaches
        // native inference even when the session can reuse a query vector.
        final query = i.isEven ? '数据库回滚' : '数据库回滚 ';
        final vector = await model.embed(files, query, true, retain: !reopen);
        expect(vector, hasLength(512));
        final bytes = ByteData(vector.length * 8);
        for (var j = 0; j < vector.length; j++) {
          bytes.setFloat64(j * 8, vector[j], Endian.little);
        }
        final digest = sha256.convert(bytes.buffer.asUint8List()).toString();
        vectorDigest ??= digest;
        expect(digest, vectorDigest);
      }
    } finally {
      await model.close();
    }
    final elapsed = watch.elapsedMicroseconds;
    final report = await Process.run('/usr/bin/leaks', [
      '--list',
      '--hex',
      '$pid',
    ]);
    expect(report.exitCode, anyOf(0, 1));
    final text = report.stdout as String;
    final totals = _totals.firstMatch(text);
    expect(totals, isNotNull);
    final matching = _matchingAllocations(text, [
      'input_ids',
      'attention_mask',
      'token_type_ids',
      'last_hidden_state',
      'DartOnnxRuntime',
      files.model,
    ]);
    final modelPathCount = matching.remove(files.model)!;
    final receipt = {
      'calls': runs,
      'reopenEachCall': reopen,
      'modelFiles': digests,
      'onnxLibrarySha256': (await sha256.bind(File(library).openRead()).first)
          .toString(),
      'vectorSha256': vectorDigest,
      'elapsedUsWithAllocatorLogging': elapsed,
      'totalLeakBlocks': int.parse(totals!.group(1)!),
      'totalLeakedBytes': int.parse(totals.group(2)!),
      'embeddingAllocations': {...matching, 'modelPath': modelPathCount},
    };
    await File(output).writeAsString('${jsonEncode(receipt)}\n');
    expect(matching.values.followedBy([modelPathCount]), everyElement(0));
  }, timeout: const Timeout(Duration(minutes: 3)));
}
