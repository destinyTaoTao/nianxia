import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nianxia/data/model_store.dart';

Future<Map<String, int>> measure(Future<bool> Function() check) async {
  final clock = Stopwatch()..start();
  var last = 0;
  var largestGap = 0;
  var samples = 0;
  void observe() {
    final now = clock.elapsedMicroseconds;
    final gap = now - last;
    if (gap > largestGap) largestGap = gap;
    last = now;
    samples++;
  }

  final timer = Timer.periodic(
    const Duration(milliseconds: 2),
    (_) => observe(),
  );
  try {
    expect(await check(), isTrue);
    observe();
    return {
      'elapsedUs': clock.elapsedMicroseconds,
      'maxTimerGapUs': largestGap,
      'samples': samples,
    };
  } finally {
    timer.cancel();
  }
}

void main() {
  test('冷校验合成模型时主 isolate 的定时器间隔', () async {
    final home = await Directory.systemTemp.createTemp('nianxia-hash-probe-');
    addTearDown(() => home.delete(recursive: true));
    const name = 'synthetic.onnx';
    const bytes = 239233841;
    final dir = await Directory('${home.path}/sensevoice-fixture').create();
    final file = File('${dir.path}/$name');
    final output = await file.open(mode: FileMode.write);
    final block = Uint8List(1024 * 1024);
    try {
      for (var remaining = bytes; remaining > 0; remaining -= block.length) {
        await output.writeFrom(block, 0, remaining.clamp(0, block.length));
      }
    } finally {
      await output.close();
    }
    final expected = (await sha256.bind(file.openRead()).first).toString();
    final marker = await File('${dir.path}/.ready').writeAsString('fixture');
    final spec = ModelSpec(
      id: 'sensevoice',
      version: 'fixture',
      label: '合成模型',
      files: [
        ModelFile(name: name, url: Uri(), bytes: bytes, sha256: expected),
      ],
    );
    final before = <Map<String, int>>[];
    final after = <Map<String, int>>[];
    for (var i = 0; i < 3; i++) {
      before.add(
        await measure(() async {
          // Cold path before the change, with verification on the caller isolate.
          return await marker.exists() &&
              await file.exists() &&
              await file.length() == bytes &&
              (await sha256.bind(file.openRead()).first).toString() == expected;
        }),
      );
      final store = ModelStore(home, [spec]);
      try {
        after.add(await measure(() => store.ready(spec.id)));
      } finally {
        await store.close();
      }
    }
    // Keep this observational. Host load and timer resolution vary.
    // ignore: avoid_print
    print(jsonEncode({'bytes': bytes, 'before': before, 'after': after}));
  });
}
