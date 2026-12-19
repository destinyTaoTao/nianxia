import 'dart:convert';
import 'dart:io';

import 'package:nianxia/data/local_job_store.dart';
import 'package:nianxia/data/record_repository.dart';
import 'package:nianxia/domain/local_job.dart';
import 'package:nianxia/domain/record.dart';

Future<void> main() async {
  const count = 1200;
  const kinds = {JobKind.embedding};
  final samples = <int>[];
  for (var trial = 0; trial < 4; trial++) {
    final home = await Directory.systemTemp.createTemp('nx-job-aot-');
    final repo = RecordRepository(home);
    final jobs = LocalJobStore(repo, home);
    try {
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
      if (!jobs.available) throw StateError('Queue not ready');
      final watch = Stopwatch()..start();
      for (var i = 0; i < count; i++) {
        final job = (await jobs.claim(kinds, 'probe-speech'))!;
        if (!repo.embedding(job.sourceId, job.sourceRevision, [
          1,
          0,
        ], modelVersion: job.modelGeneration)) {
          throw StateError('Vector was not written');
        }
        await jobs.finish(job, JobOutcome.succeeded);
      }
      if (await jobs.claim(kinds, 'probe-speech') != null) {
        throw StateError('Unexpected work after finishing all jobs');
      }
      watch.stop();
      final embedded = repo.db
          .select('SELECT count(*) AS n FROM record_embeddings')
          .single['n'];
      if (embedded != count || repo.get('000000')!.body != body) {
        throw StateError('Source or vectors changed unexpectedly');
      }
      samples.add(watch.elapsedMicroseconds);
    } finally {
      jobs.close();
      repo.close();
      await home.delete(recursive: true);
    }
  }
  stdout.writeln(
    jsonEncode({
      'records': count,
      'charactersPerRecord': 1024,
      'sampleMicros': samples,
    }),
  );
}
