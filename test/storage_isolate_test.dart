import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter_test/flutter_test.dart';
import 'package:nianxia/data/record_repository.dart';
import 'package:nianxia/data/storage.dart';
import 'package:nianxia/domain/record.dart';
import 'package:sqlite3/sqlite3.dart';

Future<void> _moveRecordDuringRead(String directory) => Isolate.run(() {
  final check = Stopwatch()..start();
  while (!File('$directory/allow-write').existsSync()) {
    if (check.elapsed > const Duration(seconds: 5)) {
      throw StateError('Timeline read did not reach its query');
    }
    sleep(const Duration(milliseconds: 5));
  }
  final db = sqlite3.open('$directory/records.sqlite');
  try {
    db.execute(
      "UPDATE records SET created_at='2027-01-01T00:00:00.000Z' WHERE id='older'",
    );
  } finally {
    db.close();
  }
  File('$directory/write-complete').createSync();
});

void main() {
  late Directory home;
  setUp(
    () async => home = await Directory.systemTemp.createTemp('storage-actor-'),
  );
  tearDown(() async => home.delete(recursive: true));

  test('首页游标在相同时间下不重不漏，仅返回有界摘要和准确追加数', () async {
    final raw = RecordRepository(home);
    raw.transaction(() {
      for (var i = 0; i < 85; i++) {
        raw.insert(
          Record(
            id: 'note-${i.toString().padLeft(3, '0')}',
            body: '正文' * 1000,
            createdAt: DateTime.utc(2026),
            timezone: 'UTC',
            offsetMinutes: 0,
            favorite: i == 0,
          ),
        );
      }
      raw.insert(
        Record(
          id: 'child',
          parentId: 'note-000',
          body: '追加',
          createdAt: DateTime.utc(2026),
          timezone: 'UTC',
          offsetMinutes: 0,
        ),
      );
    });
    raw.close();
    final storage = await Storage.open(home);
    try {
      var page = await storage.page();
      expect(page.entries.length, 40);
      expect(page.entries.first.record.id, 'note-000');
      expect(page.entries.first.appendCount, 1);
      expect(page.entries.first.record.body.length, lessThanOrEqualTo(600));
      expect((await storage.get('note-000'))!.body.length, 2000);
      final ids = page.entries.map((e) => e.record.id).toList();
      while (page.next != null) {
        page = await storage.page(
          after: page.next,
          generation: page.generation,
        );
        ids.addAll(page.entries.map((e) => e.record.id));
      }
      expect(ids.length, 85);
      expect(ids.toSet().length, 85);
      expect(
        (await storage.page(favorites: true)).entries.single.record.id,
        'note-000',
      );
    } finally {
      await storage.close();
    }
  });

  test('游标跨原文变更时返回重置页，不拼接两代列表', () async {
    final storage = await Storage.open(home);
    try {
      for (var i = 0; i < 41; i++) {
        await storage.insert(
          Record(
            id: '$i',
            body: '原文',
            createdAt: DateTime.utc(2026),
            timezone: 'UTC',
            offsetMinutes: 0,
          ),
        );
      }
      final first = await storage.page();
      await storage.delete(first.entries.first.record.id);
      final next = await storage.page(
        after: first.next,
        generation: first.generation,
      );
      expect(next.reset, isTrue);
      expect(next.entries.length, 40);
      expect(
        next.entries.any((e) => e.record.id == first.entries.first.record.id),
        isFalse,
      );
    } finally {
      await storage.close();
    }
  });

  test('首页和收藏跨时间边界续页按时间和标识索引定位', () {
    final raw = RecordRepository(home);
    addTearDown(raw.close);
    for (var i = 0; i < 12; i++) {
      raw.insert(
        Record(
          id: 'note-${i.toString().padLeft(2, '0')}',
          body: '正文',
          createdAt: DateTime.utc(2026, 1, 1, 0, 0, i ~/ 4),
          timezone: 'UTC',
          offsetMinutes: 0,
          favorite: i.isEven,
        ),
      );
    }
    raw.insert(
      Record(
        id: 'child',
        parentId: 'note-08',
        body: '收藏的追加',
        createdAt: DateTime.utc(2026, 1, 1, 0, 0, 1),
        timezone: 'UTC',
        offsetMinutes: 0,
        favorite: true,
      ),
    );
    for (final favorites in [false, true]) {
      final first = raw.page(limit: 1, favorites: favorites);
      expect(first.entries.single.record.id, 'note-08');
      expect(first.entries.single.appendCount, 1);
      final sql = <String>[];
      raw.db.trace = SqliteTraceCallback(
        (trace) {
          if (trace is SqliteTraceStatement && trace.sql != null) {
            sql.add(trace.sql!);
          }
          return 0;
        },
        row: false,
        profile: false,
      );
      final second = raw.page(
        after: first.next,
        generation: first.generation,
        limit: 5,
        favorites: favorites,
      );
      raw.db.trace = null;
      expect(
        second.entries.map((entry) => entry.record.id),
        favorites
            ? ['note-10', 'child', 'note-04', 'note-06', 'note-00']
            : ['note-09', 'note-10', 'note-11', 'note-04', 'note-05'],
      );
      expect(second.next, isNotNull);
      final plans = sql
          .expand(
            (statement) => raw.db.select(
              'EXPLAIN QUERY PLAN $statement',
              List<Object?>.filled('?'.allMatches(statement).length, ''),
            ),
          )
          .map((row) => row['detail'] as String)
          .toList();
      final index = favorites
          ? 'records_favorite_timeline'
          : 'records_timeline';
      final accessPaths = plans.where((line) => line.contains(index));
      expect(
        accessPaths.any((line) => line.contains('created_at<?')),
        isTrue,
        reason: plans.join('\n'),
      );
      expect(
        accessPaths.any((line) => line.contains('created_at=? AND id>?')),
        isTrue,
        reason: plans.join('\n'),
      );
    }
  });

  test('时间线局部更新合并同一行的变化，续页保持同一窗口', () async {
    final raw = RecordRepository(home);
    raw.transaction(() {
      for (var i = 0; i < 45; i++) {
        raw.insert(
          Record(
            id: 'note-${i.toString().padLeft(2, '0')}',
            body: '原正文',
            createdAt: DateTime.utc(2026),
            timezone: 'UTC',
            offsetMinutes: 0,
            favorite: true,
          ),
        );
      }
    });
    raw.close();
    final storage = await Storage.open(home);
    addTearDown(storage.close);
    final original = await storage.page();
    final followed = await storage.page(favorites: true);
    await storage.edit('note-10', '正' * 800, 1);
    await storage.transcriptionState('note-10', 'running', expectedRevision: 2);
    expect(
      (await storage.timelineUpdate(
        followed.generation,
        favorites: true,
      ))!.entries.single.record.transcription,
      'running',
    );
    expect(await storage.transcript('note-10', 2, '原始转写'), isTrue);
    await storage.favorite('note-10', false);
    expect(
      await storage.timelineUpdate(followed.generation, favorites: true),
      isNull,
    );

    final patch = (await storage.timelineUpdate(original.generation))!;
    final record = patch.entries.single.record;
    expect(record.id, 'note-10');
    expect(record.body.length, 600);
    expect(record.revision, 3);
    expect(record.transcription, 'done');
    expect(record.transcript, isNull);
    expect(record.favorite, isFalse);
    final next = await storage.page(
      after: original.next,
      generation: patch.generation,
    );
    expect(next.reset, isFalse);
    expect(next.entries.map((entry) => entry.record.id), [
      'note-40',
      'note-41',
      'note-42',
      'note-43',
      'note-44',
    ]);
  });

  test('时间线历史过期、追加、删除和外部写入后请求新窗口', () {
    final raw = RecordRepository(home);
    addTearDown(raw.close);
    raw.insert(
      Record(
        id: 'parent',
        body: '正文',
        createdAt: DateTime.utc(2026),
        timezone: 'UTC',
        offsetMinutes: 0,
      ),
    );
    final initial = raw.page().generation;
    for (var i = 0; i < 128; i++) {
      raw.favorite('parent', i.isEven);
    }
    expect(
      raw.timelineUpdate(initial)!.entries.single.record.favorite,
      isFalse,
    );
    raw.favorite('parent', true);
    expect(raw.timelineUpdate(initial), isNull);

    var before = raw.page().generation;
    raw.insert(
      Record(
        id: 'child',
        parentId: 'parent',
        body: '追加',
        createdAt: DateTime.utc(2026),
        timezone: 'UTC',
        offsetMinutes: 0,
      ),
    );
    expect(raw.timelineUpdate(before), isNull);
    final withChild = raw.page();
    expect(withChild.entries.single.appendCount, 1);
    raw.delete('child');
    expect(raw.timelineUpdate(withChild.generation), isNull);
    final afterDelete = raw.page();
    expect(afterDelete.entries.single.appendCount, 0);
    before = afterDelete.generation;

    final external = sqlite3.open('${home.path}/records.sqlite');
    try {
      external.execute("UPDATE records SET body='另一连接提交' WHERE id='parent'");
    } finally {
      external.close();
    }
    expect(raw.timelineUpdate(before), isNull);
    expect(raw.page().entries.single.record.body, '另一连接提交');
  });

  test('外部提交发生在版本检查与续页读取之间时不返回混合窗口', () async {
    final raw = RecordRepository(home);
    addTearDown(raw.close);
    for (final (id, year) in [('older', 2025), ('newer', 2026)]) {
      raw.insert(
        Record(
          id: id,
          body: '正文',
          createdAt: DateTime.utc(year),
          timezone: 'UTC',
          offsetMinutes: 0,
        ),
      );
    }
    final first = raw.page(limit: 1);
    expect(first.entries.single.record.id, 'newer');
    final writer = _moveRecordDuringRead(home.path);
    final allowWrite = File('${home.path}/allow-write');
    final complete = File('${home.path}/write-complete');
    raw.db.trace = SqliteTraceCallback(
      (event) {
        if (event is SqliteTraceStatement &&
            event.sql?.contains('append_count') == true) {
          allowWrite.createSync();
          // A different isolate owns the writer connection. The reader is paused
          // after checking its generation and before executing its page query.
          final elapsed = Stopwatch()..start();
          while (!complete.existsSync() &&
              elapsed.elapsed < const Duration(seconds: 5)) {
            sleep(const Duration(milliseconds: 5));
          }
        }
        return 0;
      },
      row: false,
      profile: false,
    );
    try {
      expect(
        () =>
            raw.page(after: first.next, generation: first.generation, limit: 1),
        throwsA(isA<NotebookException>()),
      );
      expect(complete.existsSync(), isTrue);
    } finally {
      raw.db.trace = null;
      await writer;
    }
    final retry = raw.page(
      after: first.next,
      generation: first.generation,
      limit: 1,
    );
    expect(retry.reset, isTrue);
    expect(retry.entries.single.record.id, 'older');
  });

  test('关闭排空已接收写入，幂等释放，并拒绝新请求', () async {
    final storage = await Storage.open(home);
    final write = storage.insert(
      Record(
        id: 'kept',
        body: '保留内容',
        createdAt: DateTime.utc(2026),
        timezone: 'UTC',
        offsetMinutes: 0,
      ),
    );
    final closing = storage.close();
    await write;
    await closing;
    await storage.close();
    await expectLater(storage.get('kept'), throwsA(isA<NotebookException>()));
    final reopened = await Storage.open(home);
    try {
      expect((await reopened.get('kept'))!.body, '保留内容');
    } finally {
      await reopened.close();
    }
  });

  test('数据库快照在专用isolate执行，调用方定时器可继续运行', () async {
    final raw = RecordRepository(home);
    raw.transaction(() {
      for (var i = 0; i < 20000; i++) {
        raw.insert(
          Record(
            id: '$i',
            body: '资料' * 100,
            createdAt: DateTime.utc(2026),
            timezone: 'UTC',
            offsetMinutes: 0,
          ),
        );
      }
    });
    raw.close();
    final storage = await Storage.open(home);
    var ticks = 0;
    final pulse = Timer.periodic(
      const Duration(milliseconds: 1),
      (_) => ticks++,
    );
    try {
      await storage.snapshotTo('${home.path}/snapshot.sqlite');
      expect(ticks, greaterThan(0));
      expect(
        await File('${home.path}/snapshot.sqlite').length(),
        greaterThan(1000000),
      );
    } finally {
      pulse.cancel();
      await storage.close();
    }
  });
}
