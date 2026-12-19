import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nianxia/app/notebook.dart';
import 'package:nianxia/domain/local_job.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:uuid/uuid.dart';

import 'support/host_dart_executable.dart';
import 'support/local_job_crash_fixture.dart';

void main() {
  for (final version in [1, 2]) {
    test('强制终止留下热回滚日志时按已提交的任务库 v$version 处理', () async {
      final home = await Directory.systemTemp.createTemp('nx-job-crash-');
      Notebook? book;
      Process? child;
      try {
        book = await Notebook.open(home);
        final original = await book.saveText('强制终止前提交的原文');
        const kinds = {JobKind.embedding};
        final held = (await book.claimLocalJob(kinds: kinds))!;
        await book.close();
        book = null;
        final source = File('${home.path}/records.sqlite');
        final sourceDigest = sha256.convert(await source.readAsBytes());
        final cache = File('${home.path}/jobs.sqlite');
        final journal = File('${cache.path}-journal');
        final seed = sqlite3.open(cache.path);
        try {
          seed.execute('PRAGMA user_version=$version');
          seedJobCrashPages(seed);
        } finally {
          seed.close();
        }

        final nonce = const Uuid().v4();
        child = await Process.start(hostDartExecutable(), [
          '--packages=${File('.dart_tool/package_config.json').absolute.path}',
          File('test/support/local_job_crash_child.dart').absolute.path,
          home.path,
          nonce,
        ]);
        final errors = child.stderr.transform(utf8.decoder).join();
        final ready = await child.stdout
            .transform(utf8.decoder)
            .transform(const LineSplitter())
            .first
            .timeout(const Duration(seconds: 15));
        expect(ready, nonce);
        expect(child.kill(ProcessSignal.sigkill), isTrue);
        expect(await child.exitCode, -9);
        expect(await errors, isEmpty);
        child = null;

        expect(await journal.length(), greaterThan(512));
        final oldJournal = sha256.convert(await journal.readAsBytes());
        final mainBytes = await cache.readAsBytes();
        if (version == 2) {
          // The pager pins page one on some builds. Simulate a later crash
          // window with the new header visible while its real journal
          // still contains the committed version.
          ByteData.sublistView(mainBytes).setUint32(60, 1);
          await cache.writeAsBytes(mainBytes, flush: true);
        }
        final readOnly = sqlite3.open(cache.path, mode: OpenMode.readOnly);
        try {
          expect(
            () => readOnly.userVersion,
            throwsA(
              isA<SqliteException>().having(
                (error) => error.extendedResultCode,
                'extendedResultCode',
                SqlExtendedError.SQLITE_READONLY_ROLLBACK,
              ),
            ),
          );
        } finally {
          readOnly.close();
        }

        book = await Notebook.open(home);
        final resumed = await book.claimLocalJob(kinds: kinds);
        if (version == 1) {
          expect(resumed?.key, held.key);
          expect(resumed?.attempt, 2);
          expect(resumed?.leaseToken, isNot(held.leaseToken));
          expect(await journal.exists(), isFalse);
          await book.finishLocalJob(held, outcome: JobOutcome.failedPermanent);
          final check = sqlite3.open(cache.path, mode: OpenMode.readOnly);
          try {
            final row = check
                .select('SELECT state,lease_token FROM jobs')
                .single;
            expect(row['state'], 'running');
            expect(row['lease_token'], resumed?.leaseToken);
          } finally {
            check.close();
          }
        } else {
          expect(resumed, isNull);
          expect(
            (await book.repository.localJobSchedule(kinds)).availability,
            JobQueueAvailability.unavailable,
          );
          expect(
            sha256.convert(await cache.readAsBytes()),
            sha256.convert(mainBytes),
          );
          expect(sha256.convert(await journal.readAsBytes()), oldJournal);
          final probe = await home.createTemp('version-proof-');
          final copied = await cache.copy('${probe.path}/jobs.sqlite');
          await journal.copy('${copied.path}-journal');
          final committed = sqlite3.open(copied.path);
          try {
            expect(committed.userVersion, 2);
            expect(
              committed
                  .select('SELECT lease_token FROM jobs')
                  .single
                  .values
                  .single,
              held.leaseToken,
            );
          } finally {
            committed.close();
          }
        }
        expect((await book.get(original.id))?.body, original.body);
        await book.close();
        book = null;
        expect(sha256.convert(await source.readAsBytes()), sourceDigest);
      } finally {
        if (child != null) {
          child.kill(ProcessSignal.sigkill);
          await child.exitCode;
        }
        await book?.close();
        await home.delete(recursive: true);
      }
    }, skip: !(Platform.isMacOS || Platform.isLinux));
  }
}
