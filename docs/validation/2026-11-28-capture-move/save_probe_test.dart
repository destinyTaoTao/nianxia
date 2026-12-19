import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:nianxia/app/notebook.dart';
import 'package:nianxia/data/pcm_wave_writer.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'closed 120-second WAV save timing with verified move receipt',
    () async {
      final dir = await Directory.systemTemp.createTemp('nx-max-wave-bench-');
      addTearDown(() => dir.delete(recursive: true));
      final book = await Notebook.open(dir);
      addTearDown(book.close);
      final pcm = Uint8List(PcmWaveWriter.maxDataBytes);
      final results = <int>[];
      for (var i = 0; i < 10; i++) {
        final draft = await book.beginCapture();
        final writer = await PcmWaveWriter.open(
          draft.path,
          onLimit: () {},
          onFailure: () => fail('WAV write'),
        );
        writer.add(pcm);
        await writer.close();
        final watch = Stopwatch()..start();
        final record = await book.finishCapture(draft);
        watch.stop();
        expect(record.durationMs, 120000);
        expect(await File(book.audioPath(record)).length(), pcm.length + 44);
        if (i > 0) results.add(watch.elapsedMicroseconds);
      }
      final sorted = [...results]..sort();
      // ignore: avoid_print
      print(
        jsonEncode({
          'sampleMicros': results,
          'medianMicros': sorted[4],
          'maxMicros': sorted.last,
          'wavBytes': pcm.length + 44,
        }),
      );
    },
  );
}
