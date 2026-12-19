import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nianxia/data/model_store.dart';
import 'package:nianxia/data/pcm_wave.dart';
import 'package:nianxia/domain/record.dart';
import 'package:nianxia/platform/local_models.dart';
import 'package:sherpa_onnx/sherpa_onnx.dart' as sherpa;

void main() {
  const fixture = String.fromEnvironment('NIANXIA_SPEECH_FIXTURE');
  const library = String.fromEnvironment('NIANXIA_SHERPA_DYLIB');
  setUpAll(() {
    if (library.isNotEmpty) DynamicLibrary.open(library);
  });
  test('固定 SenseVoice 模型与合成录音的速度和文本指纹', () async {
    expect(fixture, isNotEmpty);
    final specs = ModelSpec.parse(
      await File('assets/models.json').readAsString(),
    );
    final spec = specs.singleWhere((model) => model.id == 'sensevoice');
    final files = ['$fixture/note.wav', '$fixture/query.wav'];
    final sampleDigests = <String>[];
    for (final path in files) {
      sampleDigests.add(
        (await sha256.bind(File(path).openRead()).first).toString(),
      );
    }
    final timings = <List<int>>[];
    final rssAfterEach = <List<int>>[];
    final digests = <String>[];
    for (var round = 0; round < 3; round++) {
      final store = ModelStore(Directory(fixture), [spec]);
      final runtime = LocalModels(store);
      try {
        expect(await store.ready('sensevoice'), isTrue);
        final times = <int>[];
        final rss = [ProcessInfo.currentRss];
        for (var i = 0; i < 4; i++) {
          final watch = Stopwatch()..start();
          final text = await runtime.transcribe(files[i % files.length]);
          times.add(watch.elapsedMicroseconds);
          rss.add(ProcessInfo.currentRss);
          expect(text, contains('数据库'));
          final digest = sha256.convert(utf8.encode(text)).toString();
          if (round == 0 && i < files.length) digests.add(digest);
          expect(digest, digests[i % files.length]);
        }
        timings.add(times);
        rssAfterEach.add(rss);
      } finally {
        await runtime.close();
      }
      rssAfterEach.last.add(ProcessInfo.currentRss);
    }
    // ignore: avoid_print
    print(
      jsonEncode({
        'model': spec.version,
        'audioDigests': sampleDigests,
        'textDigests': digests,
        'microseconds': timings,
        'rssBytes': rssAfterEach,
      }),
    );
  });

  test('两个合成录音的新旧 PCM 解码逐样本相等', () {
    expect(fixture, isNotEmpty);
    sherpa.initBindings();
    for (final name in ['note.wav', 'query.wav']) {
      final path = '$fixture/$name';
      final native = sherpa.readWave(path);
      expect(native.sampleRate, pcmSampleRate);
      expect(readSpeechSamples(File(path)), native.samples);
    }
  });

  test('RIFF 容器长度不符时拒绝转写，保留调用者的原文件', () async {
    expect(fixture, isNotEmpty);
    final home = await Directory.systemTemp.createTemp('nianxia-speech-wave-');
    addTearDown(() => home.delete(recursive: true));
    final buffer = await File('$fixture/note.wav').readAsBytes();
    ByteData.sublistView(buffer).setUint32(4, 0, Endian.little);
    final file = await File('${home.path}/invalid.wav').writeAsBytes(buffer);
    final specs = ModelSpec.parse(
      await File('assets/models.json').readAsString(),
    );
    final runtime = LocalModels(ModelStore(Directory(fixture), specs));
    addTearDown(runtime.close);

    await expectLater(
      runtime.transcribe(file.path),
      throwsA(isA<NotebookException>()),
    );
    expect(await file.readAsBytes(), buffer);
  });
}
