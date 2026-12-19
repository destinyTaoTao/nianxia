import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:nianxia/data/record_repository.dart';
import 'package:nianxia/data/search_index.dart';
import 'package:nianxia/data/search_paging_store.dart';
import 'package:nianxia/domain/record.dart';
import 'package:nianxia/domain/search_page.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

import 'support/host_dart_executable.dart';

void main() {
  late Directory home;
  late RecordRepository source;
  late SearchIndex index;
  late SearchPagingStore pages;
  final query = SearchQuery(text: 'marker');

  Future<Object> outcome(Future<SearchPage> pending) async {
    try {
      return await pending;
    } catch (error) {
      return error;
    }
  }

  setUp(() async {
    home = Directory.systemTemp.createTempSync('nx-ranking-scratch-');
    source = RecordRepository(home);
    index = SearchIndex(source, home);
    pages = SearchPagingStore(source, index, home);
    final created = DateTime.utc(2026, 11, 14);
    source.transaction(() {
      for (var i = 0; i < 160; i++) {
        source.insert(
          Record(
            id: 'r${i.toString().padLeft(3, '0')}',
            body: 'marker $i',
            createdAt: created,
            timezone: 'UTC',
            offsetMinutes: 0,
          ),
        );
      }
      source.embedding('r000', 1, [0, 1]);
    });
    await index.waitForIndexing();
  });

  tearDown(() async {
    source.db.trace = null;
    pages.close();
    await index.close();
    source.close();
    home.deleteSync(recursive: true);
  });

  test('首次查找拒绝临时目录链接，保留目录外的资料', () async {
    final elsewhere = Directory('${home.path}/outside-scratch')..createSync();
    final orphan = Directory('${elsewhere.path}/session-other')..createSync();
    File('${orphan.path}/owner.json').writeAsStringSync(
      jsonEncode({
        'format': 'nianxia-search-pages',
        'version': 1,
        'pid': pid + 1,
      }),
    );
    File('${orphan.path}/owner.lock').createSync();
    final sentinel = File('${orphan.path}/retained.txt')
      ..writeAsStringSync('保留');
    Link('${home.path}/search-pages').createSync(elsewhere.path);
    await expectLater(
      pages.page(query, requestId: 'redirected-root'),
      throwsA(isA<NotebookException>()),
    );
    expect(sentinel.readAsStringSync(), '保留');
    expect(elsewhere.listSync().single.path, orphan.path);
    expect(source.get('r000')?.body, 'marker 0');
  });

  test('暂存路径替换会作废游标，重试后保留替换目录中的内容', () async {
    final first = await pages.page(query, requestId: 'before-swap', limit: 1);
    final root = Directory('${home.path}/search-pages');
    final active = root.listSync().whereType<Directory>().single;
    final displaced = active.renameSync(
      '${home.path}/displaced-search-session',
    );
    final replacement = Directory(active.path)..createSync();
    final sentinel = File('${replacement.path}/retained.txt')
      ..writeAsStringSync('外部资料');

    final stale = await pages.page(
      query,
      requestId: 'before-swap',
      after: first.next,
      limit: 1,
    );
    expect(stale.reset, isTrue);
    expect(stale.entries, isEmpty);
    final retry = await pages.page(query, requestId: 'after-swap', limit: 1);
    expect(retry.entries.single.id, 'r000');
    expect(retry.knownTotal, 160);
    pages.close();
    expect(sentinel.readAsStringSync(), '外部资料');
    expect(displaced.existsSync(), isTrue);
  });

  test('关闭时不沿替换的根目录链接删除同名目录', () async {
    await pages.page(query, requestId: 'before-close');
    final root = Directory('${home.path}/search-pages');
    final active = root.listSync().whereType<Directory>().single;
    final elsewhere = Directory('${home.path}/outside-scratch')..createSync();
    final other = Directory(p.join(elsewhere.path, p.basename(active.path)))
      ..createSync();
    final sentinel = File('${other.path}/retained.txt')
      ..writeAsStringSync('保留');
    root.renameSync('${home.path}/old-search-pages');
    Link(root.path).createSync(elsewhere.path);

    pages.close();
    expect(sentinel.readAsStringSync(), '保留');
  });

  test('复制所有者标记的同名目录不能冒充活动会话', () async {
    await pages.page(query, requestId: 'before-marker-copy');
    final root = Directory(p.join(home.path, 'search-pages'));
    final active = root.listSync().whereType<Directory>().single;
    final marker = File(p.join(active.path, 'owner.json')).readAsStringSync();
    active.renameSync(p.join(home.path, 'moved-owner'));
    final replacement = Directory(active.path)..createSync();
    File(p.join(replacement.path, 'owner.json')).writeAsStringSync(marker);
    File(p.join(replacement.path, 'owner.lock')).createSync();
    final retained = File(p.join(replacement.path, 'retained.txt'))
      ..writeAsStringSync('保留');
    pages.close();
    expect(retained.readAsStringSync(), '保留');
  });

  test('另一进程的活动会话不能通过替换锁文件被当成孤儿', () async {
    final root = Directory(p.join(home.path, 'search-pages'))..createSync();
    final foreign = Directory(p.join(root.path, 'session-foreign'))
      ..createSync();
    final lock = File(p.join(foreign.path, 'owner.lock'));
    final marker = File(p.join(foreign.path, 'owner.json'));
    final retained = File(p.join(foreign.path, 'retained.txt'))
      ..writeAsStringSync('保留');
    final locker = File(p.join(home.path, 'hold_rank_lock.dart'))
      ..writeAsStringSync('''
import 'dart:convert';
import 'dart:io';
Future<void> main(List<String> args) async {
  final lock = File(args[0]).openSync(mode: FileMode.write);
  lock.lockSync(FileLock.exclusive);
  final marker = jsonEncode({
    'format': 'nianxia-search-pages', 'version': 1, 'pid': pid, 'owner': 'fixture-owner',
  });
  lock.writeStringSync(marker);
  lock.flushSync();
  File(args[1]).writeAsStringSync(marker, flush: true);
  stdout.writeln('locked');
  await stdin.drain<void>();
  lock.closeSync();
}
''');
    final child = await Process.start(hostDartExecutable(), [
      locker.path,
      lock.path,
      marker.path,
    ]);
    try {
      expect(
        await child.stdout
            .transform(utf8.decoder)
            .transform(const LineSplitter())
            .first
            .timeout(const Duration(seconds: 5)),
        'locked',
      );
      expect(
        (await pages.page(query, requestId: 'foreign-active')).knownTotal,
        160,
      );
      expect(retained.readAsStringSync(), '保留');
      pages.close();
      pages = SearchPagingStore(source, index, home);
      lock.renameSync('${lock.path}.previous');
      lock.createSync();
      expect(
        (await pages.page(
          query,
          requestId: 'foreign-replaced-lock',
        )).knownTotal,
        160,
      );
      expect(retained.readAsStringSync(), '保留');
    } finally {
      await child.stdin.close();
      try {
        expect(await child.exitCode.timeout(const Duration(seconds: 5)), 0);
      } on TimeoutException {
        child.kill();
        await child.exitCode;
        rethrow;
      }
    }
    pages.close();
    pages = SearchPagingStore(source, index, home);
    lock.deleteSync();
    File('${lock.path}.previous').renameSync(lock.path);
    expect(
      (await pages.page(query, requestId: 'foreign-released')).knownTotal,
      160,
    );
    expect(foreign.existsSync(), isFalse);
  }, skip: Platform.isWindows ? '依赖 Unix 活动锁文件重命名' : false);

  test('关闭等待中的首次查找不会留下排名库或当前所有者', () async {
    final operation = pages.page(query, requestId: 'close-during-open');
    final assertion = expectLater(operation, throwsA(isA<NotebookException>()));
    pages.close();
    await assertion;
    expect(Directory('${home.path}/search-pages').listSync(), isEmpty);
    expect(source.get('r000')?.body, 'marker 0');
  });

  test('清理旧会话保留未来格式和标记链接', () async {
    final root = Directory('${home.path}/search-pages')..createSync();
    Directory session(String name) =>
        Directory(p.join(root.path, 'session-$name'))..createSync();
    String marker(int version) => jsonEncode({
      'format': 'nianxia-search-pages',
      'version': version,
      'pid': pid + 1,
    });
    final abandoned = session('abandoned');
    File(p.join(abandoned.path, 'owner.lock')).createSync();
    File(p.join(abandoned.path, 'owner.json')).writeAsStringSync(marker(1));
    final future = session('future');
    File(p.join(future.path, 'owner.lock')).createSync();
    File(p.join(future.path, 'owner.json')).writeAsStringSync(marker(2));
    final linked = session('linked-marker');
    File(p.join(linked.path, 'owner.lock')).createSync();
    final outside = File(p.join(home.path, 'outside-marker'))
      ..writeAsStringSync(marker(1));
    Link(p.join(linked.path, 'owner.json')).createSync(outside.path);

    expect((await pages.page(query, requestId: 'reap')).knownTotal, 160);
    expect(abandoned.existsSync(), isFalse);
    expect(future.existsSync(), isTrue);
    expect(linked.existsSync(), isTrue);
    expect(outside.readAsStringSync(), marker(1));
  });

  test('已有修复等待排名任务时，新查询加入同一次修复', () async {
    await pages.page(query, requestId: 'warm');
    final work = Directory('${home.path}/search-pages')
        .listSync()
        .whereType<Directory>()
        .single;
    final marker = File(p.join(work.path, 'owner.json'));
    final launched = Completer<List<Future<Object>>>();

    var scheduled = false;
    source.db.trace = SqliteTraceCallback(
      (event) {
        if (!scheduled &&
            event is SqliteTraceStatement &&
            event.sql?.contains('WHERE r.id IN (') == true) {
          scheduled = true;
          scheduleMicrotask(() {
            final held = marker.renameSync('${marker.path}.hold');
            final repair = outcome(pages.page(query, requestId: 'repair'));
            held.renameSync(marker.path);
            final concurrent = outcome(
              pages.page(query, requestId: 'concurrent'),
            );
            launched.complete([repair, concurrent]);
          });
        }
        return 0;
      },
      row: false,
      profile: false,
    );
    final first = outcome(
      pages.page(
        query,
        requestId: 'active',
        vector: [1, 0],
        semanticRequested: true,
      ),
    );
    final other = await launched.future.timeout(const Duration(seconds: 5));
    expect(await first, isA<NotebookException>());
    for (final result in await Future.wait(other)) {
      expect(
        result,
        isA<SearchPage>().having(
          (page) => page.knownTotal,
          'ranked records',
          160,
        ),
      );
    }
  });

  test('从首次打开恢复的请求也会等待新一轮修复', () async {
    final repairStarted = Completer<Future<Object>>();
    var scheduled = false;
    source.db.trace = SqliteTraceCallback(
      (event) {
        if (!scheduled &&
            event is SqliteTraceStatement &&
            event.sql == 'PRAGMA data_version') {
          scheduled = true;
          final work = Directory(p.join(home.path, 'search-pages'))
              .listSync()
              .whereType<Directory>()
              .single;
          final marker = File(p.join(work.path, 'owner.json'));
          final held = marker.renameSync('${marker.path}.hold');
          final repair = outcome(
            pages.page(query, requestId: 'repair-from-first-open'),
          );
          held.renameSync(marker.path);
          repairStarted.complete(repair);
        }
        return 0;
      },
      row: false,
      profile: false,
    );
    final first = outcome(pages.page(query, requestId: 'first-open'));
    final second = outcome(pages.page(query, requestId: 'wait-for-first-open'));
    final repair = await repairStarted.future.timeout(
      const Duration(seconds: 5),
    );
    expect(await first, isA<NotebookException>());
    for (final result in await Future.wait([second, repair])) {
      expect(
        result,
        isA<SearchPage>().having(
          (page) => page.knownTotal,
          'ranked records',
          160,
        ),
      );
    }
  });

  test('混合查询中途更新派生向量后，同一 ID 只保留重算分数', () async {
    var scheduled = false;
    source.db.trace = SqliteTraceCallback(
      (event) {
        if (!scheduled &&
            event is SqliteTraceStatement &&
            event.sql?.contains('WHERE r.id IN (') == true) {
          scheduled = true;
          // The first batch is visited synchronously before the index yields.
          scheduleMicrotask(() => source.embedding('r000', 1, [1, 0]));
        }
        return 0;
      },
      row: false,
      profile: false,
    );
    final first = await pages.page(
      query,
      requestId: 'mixed',
      vector: [1, 0],
      semanticRequested: true,
      limit: 1,
    );
    expect(scheduled, isTrue);
    expect(first.fallbackReason, isNotNull);
    expect(first.knownTotal, 160);
    expect(first.entries.single.id, 'r000');
    expect(first.next!.score, 3.0);
    final second = await pages.page(
      query,
      requestId: 'mixed',
      after: first.next,
      limit: 1,
    );
    expect(second.entries.single.id, 'r001');
  });

  test('排名写入失败只清理该查询，不把故障归给检索索引', () async {
    final first = await pages.page(query, requestId: 'keep', limit: 1);
    final owner = Directory('${home.path}/search-pages')
        .listSync()
        .whereType<Directory>()
        .single;
    final scratch = sqlite3.open('${owner.path}/ranks.sqlite');
    try {
      scratch.execute('''CREATE TRIGGER fail_rank_write BEFORE INSERT ON ranked
        WHEN NEW.query_id='fail' AND NEW.id='r070'
        BEGIN SELECT RAISE(ABORT, 'synthetic scratch failure'); END''');
      final statements = <String>[];
      source.db.trace = SqliteTraceCallback(
        (event) {
          if (event is SqliteTraceStatement && event.sql != null) {
            statements.add(event.sql!);
          }
          return 0;
        },
        row: false,
        profile: false,
      );
      await expectLater(
        pages.page(query, requestId: 'fail'),
        throwsA(isA<NotebookException>()),
      );
      expect(statements, isNotEmpty);
      expect(
        statements.where((s) => s.contains('ORDER BY r.id LIMIT 64')),
        isEmpty,
      );
      expect(
        scratch.select("SELECT id FROM ranked WHERE query_id='fail'"),
        isEmpty,
      );

      final next = await pages.page(
        query,
        requestId: 'keep',
        after: first.next,
      );
      expect(next.entries.first.id, 'r001');
      expect(next.knownTotal, 160);
      scratch.execute('DROP TRIGGER fail_rank_write');
      final retry = await pages.page(query, requestId: 'fail');
      expect(retry.knownTotal, 160);
      expect(retry.fallbackReason, isNull);
    } finally {
      scratch.close();
    }
  });
}
