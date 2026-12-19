import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nianxia/data/model_store.dart';
import 'package:nianxia/platform/local_models.dart';

void main() {
  test(
    'transcribe only the synthetic spoken holdout in a fresh output directory',
    () async {
      const corpus = String.fromEnvironment('NIANXIA_SPOKEN_FIXTURE');
      const fixture = String.fromEnvironment('NIANXIA_SPEECH_FIXTURE');
      const library = String.fromEnvironment('NIANXIA_SHERPA_DYLIB');
      expect(corpus, isNotEmpty);
      expect(fixture, isNotEmpty);
      expect(library, isNotEmpty);
      final spec = ModelSpec.parse(
        await File('assets/models.json').readAsString(),
      ).singleWhere((item) => item.id == 'sensevoice');
      final store = ModelStore(Directory(fixture), [spec]);
      final bytes = await File('$corpus/audio.json').readAsBytes();
      final manifest = jsonDecode(utf8.decode(bytes)) as Map;
      const counts = {
        'e43da6550dabf0fbbe6ad35fa3f4ab40c737b734fdf365f6230f42abfde35617':
            58 + 113,
        'd30b422ec7609a6215d841a8baf3cd047da7edfdca31c2c1f59db8c267a5f40f':
            50 + 95,
        '6a93ff0f6f519594e18e64272d59cfaf4571de9b2569926c7ad40a228796d2be':
            44 + 85,
      };
      const expected = String.fromEnvironment('NIANXIA_SPOKEN_SET');
      expect(counts, contains(expected));
      expect(manifest['corpusSha256'], expected);
      final samples = manifest['audio'] as List;
      expect(samples, hasLength(counts[expected]!));
      final output = File('$corpus/recognized.json');
      expect(await output.exists(), isFalse);
      DynamicLibrary.open(library);
      final models = LocalModels(store);
      addTearDown(models.close);
      final results = <String>[];
      var attempts = 0;
      await HttpOverrides.runZoned(
        () async {
          expect(await store.ready('sensevoice'), isTrue);
          for (var i = 0; i < samples.length; i++) {
            final input = File('$corpus/$i.wav');
            final digest = await sha256.bind(input.openRead()).first;
            expect(digest.toString(), samples[i]['sha256'], reason: 'audio $i');
            final text = await models.transcribe(input.path);
            expect(
              text.trim(),
              isNotEmpty,
              reason: 'empty transcription at row $i',
            );
            results.add(text);
          }
        },
        createHttpClient: (_) {
          attempts++;
          throw StateError('Unexpected network request');
        },
      );
      expect(attempts, 0);
      await output.create(exclusive: true);
      await output.writeAsString(
        jsonEncode({
          'manifestSha256': sha256.convert(bytes).toString(),
          'model': spec.version,
          'modelFiles': {for (final f in spec.files) f.name: f.sha256},
          'sherpaLibrarySha256':
              (await sha256.bind(File(library).openRead()).first).toString(),
          'dartHttpAttempts': attempts,
          'transcripts': results,
        }),
      );
    },
    timeout: const Timeout(Duration(minutes: 15)),
  );
}
