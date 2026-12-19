import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:math' as math;

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nianxia/data/model_store.dart';
import 'package:nianxia/platform/local_models.dart';

void main() {
  test('固定真人普通话语料经产品 SenseVoice 路径转写', () async {
    const corpus = String.fromEnvironment('NIANXIA_ASR_CORPUS');
    const fixture = String.fromEnvironment('NIANXIA_SPEECH_FIXTURE');
    const library = String.fromEnvironment('NIANXIA_SHERPA_DYLIB');
    expect(corpus, isNotEmpty);
    expect(fixture, isNotEmpty);
    expect(library, isNotEmpty);
    DynamicLibrary.open(library);
    final librarySha = await sha256.bind(File(library).openRead()).first;
    final output = File('$corpus/local-transcriptions.json');
    if (await output.exists()) throw StateError('Run output already exists');
    final manifest = jsonDecode(
      await File('$corpus/manifest.json').readAsString(),
    ) as Map<String, dynamic>;
    final samples = (manifest['samples'] as List).cast<Map<String, dynamic>>();
    expect(samples, hasLength(60));
    for (final sample in samples) {
      final name = sample['file'] as String;
      expect(name, matches(RegExp(r'^BAC009S\d{4}W\d{4}\.wav$')));
      final digest = await sha256.bind(File('$corpus/$name').openRead()).first;
      expect(digest.toString(), sample['wavSha256']);
    }
    final specs = ModelSpec.parse(
      await File('assets/models.json').readAsString(),
    );
    final model = specs.singleWhere((spec) => spec.id == 'sensevoice');
    final store = ModelStore(Directory(fixture), [model]);
    final runtime = LocalModels(store);
    final results = <Map<String, Object>>[];
    final baselineRss = ProcessInfo.currentRss;
    var peakRss = baselineRss;
    final sampler = Timer.periodic(const Duration(milliseconds: 50), (_) {
      peakRss = math.max(peakRss, ProcessInfo.currentRss);
    });
    var httpAttempts = 0;
    try {
      await HttpOverrides.runZoned(
        () async {
          expect(await store.ready('sensevoice'), isTrue);
          for (final sample in samples) {
            final watch = Stopwatch()..start();
            final text = await runtime.transcribe('$corpus/${sample['file']}');
            watch.stop();
            results.add({
              'row': sample['row'] as int,
              'wavSha256': sample['wavSha256'] as String,
              'text': text,
              'elapsedUs': watch.elapsedMicroseconds,
            });
            peakRss = math.max(peakRss, ProcessInfo.currentRss);
          }
        },
        createHttpClient: (_) {
          httpAttempts++;
          throw StateError('Unexpected HTTP request in the local ASR probe');
        },
      );
      expect(httpAttempts, 0);
    } finally {
      sampler.cancel();
      await runtime.close();
    }
    final run = {
      'executionDate': DateTime.now().toUtc().toIso8601String(),
      'platform': Platform.operatingSystem,
      'model': model.version,
      'modelFiles': {for (final file in model.files) file.name: file.sha256},
      'sherpaLibrarySha256': librarySha.toString(),
      'sampledProcessBaselineRss': baselineRss,
      'sampledProcessPeakRss': peakRss,
      'dartHttpAttemptsInProbe': httpAttempts,
      'samples': results,
    };
    await output.writeAsString('${jsonEncode(run)}\n', flush: true);
  }, timeout: const Timeout(Duration(minutes: 4)));
}
