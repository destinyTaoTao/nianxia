import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:nianxia/data/pcm_wave.dart';
import 'package:nianxia/data/pcm_wave_writer.dart';
import 'package:nianxia/domain/record.dart';
import 'package:nianxia/platform/playback_coordinator.dart';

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

  test('回听峰值按时间等分，保留负峰、静音和最后一个采样', () async {
    final bytes = await wave.readAsBytes();
    ByteData.sublistView(bytes)
      ..setInt16(44 + 16000, -8192, Endian.little)
      ..setInt16(bytes.length - 2, 16384, Endian.little);
    await wave.writeAsBytes(bytes);
    final levels = readWavePeaks(wave);
    expect(levels, hasLength(144));
    expect(levels.first, 1);
    expect(levels[72], 0.25);
    expect(levels.last, 0.5);
    expect(levels.where((v) => v != 0), hasLength(3));
    expect(await wave.readAsBytes(), bytes);
  });

  test('回放波形统一缩放整段峰值，保留强弱和静音，微弱底噪最多放大四倍', () async {
    final bytes = Uint8List(44 + 144 * 2)..setAll(0, pcmWaveHeader(144 * 2));
    final samples = ByteData.sublistView(bytes)
      ..setInt16(44, -16384, Endian.little)
      ..setInt16(44 + 68 * 2, 4096, Endian.little);
    await wave.writeAsBytes(bytes);
    final levels = (await playbackPeaks(wave.path))!;
    expect(levels.first, 1);
    expect(levels[68], .25);
    expect(levels.where((v) => v != 0), hasLength(2));
    expect(readWavePeaks(wave).first, .5);
    samples
      ..setInt16(44, 0, Endian.little)
      ..setInt16(44 + 68 * 2, -8, Endian.little);
    await wave.writeAsBytes(bytes);
    expect((await playbackPeaks(wave.path))![68], 32 / 32768);
    expect(await wave.readAsBytes(), bytes);
    samples.setInt16(44 + 68 * 2, 0, Endian.little);
    await wave.writeAsBytes(bytes);
    expect(await playbackPeaks(wave.path), everyElement(0));
  });

  test('极短和两分钟录音均有界读取，不捏造静音波形', () async {
    await wave.writeAsBytes([...pcmWaveHeader(2), 0, 0]);
    expect(readWavePeaks(wave), [0]);
    final file = await wave.open(mode: FileMode.write);
    await file.writeFrom(pcmWaveHeader(maxPcmDataBytes));
    await file.truncate(44 + maxPcmDataBytes);
    await file.setPosition(maxPcmDataBytes + 42);
    await file.writeFrom([0, 128]);
    await file.close();
    final levels = readWavePeaks(wave);
    expect(levels, hasLength(144));
    expect(levels.take(143), everyElement(0));
    expect(levels.last, 1);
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
    expect(readWavePeaks(wave).first, 1);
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
    expect(() => readWavePeaks(wave), throwsA(isA<NotebookException>()));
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
    expect(() => readWavePeaks(wave), throwsA(isA<NotebookException>()));
    expect(await wave.length(), maxWaveFileBytes + 1);
  });
}
