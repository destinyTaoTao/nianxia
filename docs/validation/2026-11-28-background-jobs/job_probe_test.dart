import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:nianxia/data/local_job_store.dart';
import 'package:nianxia/data/record_repository.dart';
import 'package:nianxia/domain/local_job.dart';
import 'package:nianxia/domain/record.dart';

void main() {
  test('replay 1200 ready indexing jobs with real SQLite', () async {
    final samples = <int>[];
    for (var trial = 0; trial < 3; trial++) {
      final home = await Directory.systemTemp.createTemp('nx-job-perf-');
      final repo = RecordRepository(home);
      final jobs = LocalJobStore(repo, home);
      try {
        const count = 1200;
        final now = DateTime.utc(2026);
        final body = '合成正文' * 256;
        repo.transaction(() {
          for (var i = 0; i < count; i++) {
            repo.insert(
              Record(
                id: i.toString().padLeft(6, '0'),
                body: body,
                createdAt: now,
                timezone: 'UTC',
                offsetMinutes: 0,
              ),
            );
          }
        });
        const kinds = {JobKind.embedding};
        expect(jobs.available, isTrue);
        final watch = Stopwatch()..start();
        for (var i = 0; i < count; i++) {
          final job = (await jobs.claim(kinds, 'probe-speech'))!;
          expect(
            repo.embedding(job.sourceId, job.sourceRevision, [
              1,
              0,
            ], modelVersion: job.modelGeneration),
            isTrue,
          );
          await jobs.finish(job, JobOutcome.succeeded);
        }
        expect(await jobs.claim(kinds, 'probe-speech'), isNull);
        watch.stop();
        samples.add(watch.elapsedMilliseconds);
      } finally {
        jobs.close();
        repo.close();
        await home.delete(recursive: true);
      }
    }
    final sorted = [...samples]..sort();
    // ignore: avoid_print
    print(
      jsonEncode({
        'sampleMillis': samples,
        'medianMillis': sorted[1],
        'records': 1200,
        'charactersPerRecord': 1024,
      }),
    );
  });
}
