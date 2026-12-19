import 'package:sqlite3/sqlite3.dart';

void seedJobCrashPages(Database db) {
  db.execute('CREATE TABLE crash_fixture(id INTEGER PRIMARY KEY,payload BLOB)');
  db.execute('''WITH RECURSIVE seq(n) AS (
    SELECT 1 UNION ALL SELECT n+1 FROM seq WHERE n<64
  ) INSERT INTO crash_fixture SELECT n,zeroblob(4096) FROM seq''');
}

Iterable<String> jobCrashWrites() sync* {
  yield 'PRAGMA journal_mode=DELETE';
  yield 'PRAGMA synchronous=FULL';
  yield 'PRAGMA cache_size=3';
  yield 'PRAGMA cache_spill=1';
  yield 'BEGIN IMMEDIATE';
  yield 'PRAGMA user_version=1';
  yield "UPDATE jobs SET state='failed', attempt=3, lease_token=''";
  // Small separate writes force dirty pages to spill before COMMIT.
  for (var id = 1; id <= 64; id++) {
    yield 'UPDATE crash_fixture SET payload=randomblob(4096) WHERE id=$id';
  }
}
