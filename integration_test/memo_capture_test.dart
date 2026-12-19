import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nianxia/app/notebook.dart';
import 'package:nianxia/data/pcm_wave.dart';
import 'package:nianxia/platform/capture_controller.dart';
import 'package:nianxia/ui/app.dart';

import 'support/isolated_validation.dart';

class _Sample {
  final timer = Stopwatch();
  int? firstPcmUs;
  int bytes = 0;
  int segments = 0;
}

// Measure the first real stream callback. Do not replace, delay, store or
// synthesize any sample, permission response or device lifecycle transition.
class _MeasuredMicrophone extends DeviceMicrophone {
  _MeasuredMicrophone(this.sample);
  final _Sample sample;

  @override
  _MeasuredMicrophone nextSegment() => _MeasuredMicrophone(sample);

  @override
  Future<Stream<Uint8List>> start() async {
    final stream = await super.start();
    sample.segments++;
    return stream.map((block) {
      if (block.isNotEmpty) {
        sample.firstPcmUs ??= sample.timer.elapsedMicroseconds;
        sample.bytes += block.length;
      }
      return block;
    });
  }
}

Map<String, int> _distribution(String name, List<int> values) {
  final sorted = values.toList()..sort();
  int percentile(double p) => sorted[(p * sorted.length).ceil() - 1];
  return {
    '${name}FirstUs': values.first,
    '${name}P50Us': percentile(.50),
    '${name}P95Us': percentile(.95),
    '${name}MaxUs': sorted.last,
  };
}

void main() {
  final binding = initializeIsolatedValidation();
  testWidgets(
    'foreground memo tap to PCM, stop to feedback and compact resume',
    (tester) async {
      final identity = await requireIsolatedValidation();
      if (!Platform.isAndroid ||
          const String.fromEnvironment('VALIDATION_CASE') != 'memo-capture') {
        throw StateError('Requires guarded Android memo-capture validation');
      }
      final source = await Directory(identity['cacheRoot'] as String)
          .createTemp('memo-capture-');
      final book = await Notebook.open(source);
      const samples = 20;
      final startUs = <int>[], saveUs = <int>[];
      final saved = <String>{};

      Future<void> waitFor(bool Function() ready, String stage) async {
        final deadline = Stopwatch()..start();
        while (!ready()) {
          if (deadline.elapsed > const Duration(seconds: 10)) {
            throw StateError('Timed out at $stage');
          }
          await tester.pump(const Duration(milliseconds: 10));
        }
      }

      try {
        for (var i = 0; i <= samples; i++) {
          // The compact/pause case is independent of the ordinary latency series.
          final compact = i == samples;
          final sample = _Sample();
          await tester.pumpWidget(
            NianxiaApp(
              key: ValueKey(i),
              book: book,
              captureMicrophone: _MeasuredMicrophone(sample),
            ),
          );
          await tester.pumpAndSettle();
          await waitForCaptureWindow(tester);
          final record = find.byKey(const Key('home-mode-voice'));
          expect(record.hitTestable(), findsOneWidget);
          expect(find.textContaining('音频已保存'), findsNothing);
          sample.timer.start();
          await tester.tap(record);
          await waitFor(
            () =>
                sample.bytes >= 16000 &&
                find.text('停止并保存').hitTestable().evaluate().isNotEmpty,
            'PCM',
          );
          expect(sample.firstPcmUs, isNotNull);
          if (compact) {
            await tester.drag(find.text('正在录音'), const Offset(0, 90));
            await waitFor(
              () => find.byTooltip('暂停录音').hitTestable().evaluate().isNotEmpty,
              'compact',
            );
            await tester.tap(find.byTooltip('暂停录音'));
            await waitFor(
              () => find.byTooltip('继续录音').hitTestable().evaluate().isNotEmpty,
              'pause',
            );
            final before = sample.bytes;
            await tester.pump(const Duration(milliseconds: 500));
            expect(sample.bytes, before);
            await tester.tap(find.byTooltip('继续录音'));
            await waitFor(() => sample.bytes >= before + 16000, 'resume');
            expect(sample.segments, 2);
          }
          final stop = compact ? find.byTooltip('停止并保存') : find.text('停止并保存');
          expect(stop.hitTestable(), findsOneWidget);
          final stopWatch = Stopwatch()..start();
          await tester.tap(stop);
          await waitFor(
            () => find
                .textContaining('音频已保存')
                .hitTestable()
                .evaluate()
                .isNotEmpty,
            'save feedback',
          );
          stopWatch.stop();
          expect(book.captureActive, isFalse);
          final rows = await book.records;
          expect(rows, hasLength(i + 1));
          final row = rows.singleWhere((r) => !saved.contains(r.id));
          expect(row.audio, isNotNull);
          final file = File(book.audioPath(row));
          expect(await validateWave(file), row.durationMs);
          expect(row.durationMs, greaterThanOrEqualTo(compact ? 1000 : 500));
          expect(await file.length(), lessThanOrEqualTo(44 + sample.bytes));
          saved.add(row.id);
          if (!compact) {
            expect(sample.segments, 1);
            startUs.add(sample.firstPcmUs!);
            saveUs.add(stopWatch.elapsedMicroseconds);
          }
          expect(tester.takeException(), isNull);
        }
        binding.reportData = validationResult(
          passed: true,
          metrics: {
            'samples': samples,
            'validatedWavs': saved.length,
            'compactPauseResume': 1,
            ..._distribution('tapToFirstPcm', startUs),
            ..._distribution('stopToVisibleSave', saveUs),
          },
        );
      } catch (_) {
        binding.reportData = validationResult(passed: false);
        rethrow;
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        await book.close();
        await source.delete(recursive: true);
      }
    },
    timeout: const Timeout(Duration(minutes: 3)),
  );
}
