import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:nianxia/data/pcm_wave.dart';
import 'package:nianxia/data/pcm_wave_writer.dart';
import 'package:nianxia/domain/record.dart';

void main() {
  late Directory home;
  late File wave;
  const extrema = [-32768, -1, 0, 1, 32767];
  const expected = [-1.0, -1 / 32768, 0.0, 1 / 32768, 32767 / 32768];

  setUp(() async {
    home = await Directory.systemTemp.createTemp('nianxia-wave-layout-');
    addTearDown(() => home.delete(recursive: true));
    wave = File('${home.path}/clip.wav');
    final writer = await PcmWaveWriter.open(
      wave.path,
      onLimit: () {},
      onFailure: () {},
    );
    final bytes = ByteData(32000);
    for (var i = 0; i < extrema.length; i++) {
      bytes.setInt16(i * 2, extrema[i], Endian.little);
    }
    writer.add(bytes.buffer.asUint8List());
    await writer.close();
  });

  test('兼容带奇数字节元数据的 PCM，并保留有符号采样精度', () async {
    final original = await wave.readAsBytes();
    final padded = Uint8List.fromList([
      ...original.sublist(0, 36),
      ...'JUNK'.codeUnits,
      3,
      0,
      0,
      0,
      1,
      2,
      3,
      0,
      ...original.sublist(36),
    ]);
    ByteData.sublistView(padded).setUint32(4, padded.length - 8, Endian.little);
    await wave.writeAsBytes(padded);

    expect(await validateWave(wave), 1000);
    final samples = readSpeechSamples(wave);
    expect(samples.length, 16000);
    expect(samples.take(extrema.length), expected);
    expect(samples.skip(extrema.length), everyElement(0));
  });

  test('未封口只在显式恢复时修复，转写保持只读', () async {
    final interrupted = await wave.readAsBytes();
    ByteData.sublistView(interrupted)
      ..setUint32(4, 36, Endian.little)
      ..setUint32(40, 0, Endian.little);
    await wave.writeAsBytes(interrupted);

    expect(() => readSpeechSamples(wave), throwsA(isA<NotebookException>()));
    await expectLater(validateWave(wave), throwsA(isA<NotebookException>()));
    expect(await wave.readAsBytes(), interrupted);

    expect(await validateWave(wave, repair: true), 1000);
    expect(await validateWave(wave), 1000);
    expect(readSpeechSamples(wave).take(extrema.length), expected);
  });

  test('拒绝超过录音上限的文件，保留原文件长度', () async {
    final file = await wave.open(mode: FileMode.append);
    await file.truncate(maxWaveFileBytes + 1);
    await file.close();

    expect(() => readSpeechSamples(wave), throwsA(isA<NotebookException>()));
    expect(await wave.length(), maxWaveFileBytes + 1);
  });
}
