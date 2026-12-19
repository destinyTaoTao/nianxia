import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:nianxia/data/capture_store.dart';
import 'package:nianxia/data/pcm_wave_writer.dart';

void main() {
  test('批量检查 960 个独立的 PCM 录音文件', () async {
    final home = await Directory.systemTemp.createTemp('nianxia-wave-probe-');
    addTearDown(() => home.delete(recursive: true));
    final path = '${home.path}/source.wav';
    final writer = await PcmWaveWriter.open(
      path,
      onLimit: () {},
      onFailure: () {},
    );
    writer.add(Uint8List(32000));
    await writer.close();
    final source = File(path);
    final files = [
      for (var i = 0; i < 960; i++) await source.copy('${home.path}/$i.wav'),
    ];
    final measurements = <int>[];
    for (var round = 0; round < 4; round++) {
      final watch = Stopwatch()..start();
      var durationMs = 0;
      for (final file in files) {
        durationMs += await validateWave(file);
      }
      if (round > 0) measurements.add(watch.elapsedMicroseconds);
      expect(durationMs, 960000);
    }
    // ignore: avoid_print
    print(jsonEncode({'files': files.length, 'microseconds': measurements}));
  });
}
