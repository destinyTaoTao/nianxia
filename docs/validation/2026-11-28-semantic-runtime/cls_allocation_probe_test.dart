import 'dart:convert';
import 'dart:developer' as developer;
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nianxia/platform/semantic_model.dart';

Future<Map<String, dynamic>> _rpc(
  Uri service,
  String method, [
  Map<String, Object> parameters = const {},
]) async {
  final socket = await WebSocket.connect(service.toString());
  try {
    final reply = socket.first.timeout(const Duration(seconds: 10));
    socket.add(
      jsonEncode({
        'jsonrpc': '2.0',
        'id': 1,
        'method': method,
        'params': parameters,
      }),
    );
    final data = jsonDecode(await reply as String) as Map<String, dynamic>;
    final result = data['result'];
    if (data['id'] != 1 || result is! Map<String, dynamic>) {
      throw StateError('VM service request failed for $method.');
    }
    return result;
  } finally {
    await socket.close();
  }
}

int _boxedDoubles(Map<String, dynamic> profile) {
  final members = (profile['members'] as List).cast<Map>();
  final doubles = members.singleWhere(
    (member) => (member['class'] as Map)['name'] == '_Double',
  );
  return doubles['instancesAccumulated'] as int;
}

String _vectorHash(List<double> vector) {
  final bytes = ByteData(vector.length * 8);
  for (var index = 0; index < vector.length; index++) {
    bytes.setFloat64(index * 8, vector[index], Endian.little);
  }
  return sha256.convert(bytes.buffer.asUint8List()).toString();
}

void main() {
  const fixture = String.fromEnvironment('NIANXIA_MEMORY_FIXTURE');
  const library = String.fromEnvironment('NIANXIA_MEMORY_LIBRARY');
  const destination = String.fromEnvironment('NIANXIA_CLS_PROBE_OUT');
  const requireQueryReuse = bool.fromEnvironment('NIANXIA_ASSERT_QUERY_REUSE');
  const repetitions = 12;
  test('BGE 跨窗口输出只产生有界的 Dart double 对象', () async {
    for (final path in [fixture, library, destination]) {
      expect(path, isNotEmpty);
    }
    final output = File(destination);
    expect(await output.exists(), isFalse);
    final service = (await developer.Service.getInfo()).serverWebSocketUri!;
    DynamicLibrary.open(library);
    final files = (
      model: '$fixture/model.int8.onnx',
      vocabulary: '$fixture/vocab.txt',
      generation: 'public-bge-fixture',
    );
    final manifest = jsonDecode(
      await File('assets/models.json').readAsString(),
    );
    final bge = (manifest as List).cast<Map>().singleWhere(
      (entry) => entry['id'] == 'bge',
    );
    final verified = <String, String>{};
    for (final asset in (bge['files'] as List).cast<Map>()) {
      final name = asset['name'] as String;
      final digest = await sha256.bind(File('$fixture/$name').openRead()).first;
      expect(digest.toString(), asset['sha256']);
      verified[name] = digest.toString();
    }
    final model = SemanticModel();
    addTearDown(model.close);
    final samples = [
      (name: 'shortQuery', text: '数据库回滚', query: true, repeatText: false),
      (name: 'repeatedQuery', text: '数据库回滚', query: true, repeatText: true),
      (
        name: 'multiWindow',
        text: List.filled(54, '数据库查询与失败恢复。').join(),
        query: false,
        repeatText: true,
      ),
    ];
    for (final sample in samples) {
      await model.embed(files, sample.text, sample.query);
      await model.embed(files, sample.text, sample.query);
    }
    final vm = await _rpc(service, 'getVM');
    final worker = (vm['isolates'] as List).cast<Map>().singleWhere(
      (isolate) => isolate['name'] == 'nianxia-bge',
    );
    final results = <String, Object>{};
    for (final sample in samples) {
      await model.embed(files, sample.text, sample.query);
      final isolate = {'isolateId': worker['id'] as String};
      await _rpc(service, 'getAllocationProfile', {...isolate, 'reset': true});
      final elapsed = <int>[];
      String? digest;
      for (var index = 0; index < repetitions; index++) {
        // A trailing space preserves the model input tokens but changes the
        // raw query key. Keep the short-query control on the inference path.
        final text = !sample.repeatText && index.isEven
            ? '${sample.text} '
            : sample.text;
        final watch = Stopwatch()..start();
        final vector = await model.embed(files, text, sample.query);
        elapsed.add(watch.elapsedMicroseconds);
        expect(vector, hasLength(512));
        final hash = _vectorHash(vector);
        digest ??= hash;
        expect(hash, digest);
      }
      final profile = await _rpc(service, 'getAllocationProfile', isolate);
      results[sample.name] = {
        'vectorSha256': digest!,
        'elapsedUs': elapsed,
        'boxedDoubles': _boxedDoubles(profile),
      };
    }
    await output.writeAsString(
      '${jsonEncode({'callsPerScenario': repetitions, 'modelFiles': verified, 'onnxLibrarySha256': (await sha256.bind(File(library).openRead()).first).toString(), 'scenarios': results})}\n',
    );
    final crossWindow = results['multiWindow']! as Map;
    expect(crossWindow['boxedDoubles'], greaterThan(0));
    expect(crossWindow['boxedDoubles'], lessThan(repetitions * 4096));
    final nativeQuery = results['shortQuery']! as Map;
    final repeatedQuery = results['repeatedQuery']! as Map;
    expect(repeatedQuery['vectorSha256'], nativeQuery['vectorSha256']);
    if (requireQueryReuse) {
      expect(nativeQuery['boxedDoubles'], greaterThan(0));
      expect(
        repeatedQuery['boxedDoubles'],
        lessThan((nativeQuery['boxedDoubles'] as int) ~/ 4),
      );
    }
  });
}
