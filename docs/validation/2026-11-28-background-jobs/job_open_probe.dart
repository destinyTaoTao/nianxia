import 'dart:convert';
import 'dart:io';

import 'package:nianxia/data/local_job_store.dart';
import 'package:nianxia/data/record_repository.dart';
import 'package:nianxia/domain/local_job.dart';
import 'package:nianxia/domain/record.dart';

Future<void> main() async {
  final createMicros = <int>[], reopenMicros = <int>[];
  for (var i = 0; i < 30; i++) {
    final home = await Directory.systemTemp.createTemp('nx-job-open-probe-');
    final source = RecordRepository(home);
    try {
      source.insert(
        Record(
          id: 'fixture',
          body: 'synthetic startup probe',
          createdAt: DateTime.utc(2026, 11),
          timezone: 'UTC',
          offsetMinutes: 0,
        ),
      );
      for (final samples in [createMicros, reopenMicros]) {
        final jobs = LocalJobStore(source, home);
        try {
          final watch = Stopwatch()..start();
          final ready = jobs.available;
          watch.stop();
          if (!ready) throw StateError('Jobs store did not open');
          samples.add(watch.elapsedMicroseconds);
          if (samples == reopenMicros) {
            final job = await jobs.claim({
              JobKind.embedding,
            }, 'synthetic-speech');
            if (job?.sourceId != 'fixture' || job?.attempt != 1) {
              throw StateError('Unexpected job sidecar recovery');
            }
          }
        } finally {
          jobs.close();
        }
      }
      if (source.get('fixture')?.body != 'synthetic startup probe') {
        throw StateError('Original changed');
      }
    } finally {
      source.close();
      await home.delete(recursive: true);
    }
  }
  stdout.writeln(
    jsonEncode({
      'createMicros': createMicros,
      'reopenMicros': reopenMicros,
      'iterations': 30,
    }),
  );
}
