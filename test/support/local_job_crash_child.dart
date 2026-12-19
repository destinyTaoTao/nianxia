import 'dart:io';

import 'package:sqlite3/sqlite3.dart';

import 'local_job_crash_fixture.dart';

// Runs only against the synthetic directory created by the parent test. The
// parent kills this process after SQLite has spilled transaction pages.
Future<void> main(List<String> args) async {
  final home = args[0];
  final owner = sqlite3.open('$home/jobs-owner.sqlite');
  final db = sqlite3.open('$home/jobs.sqlite');
  owner.execute('BEGIN IMMEDIATE');
  for (final sql in jobCrashWrites()) {
    db.execute(sql);
  }
  stdout.writeln(args[1]);
  await stdout.flush();
  await Future<void>.delayed(const Duration(seconds: 20));
  exit(74);
}
