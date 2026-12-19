import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:nianxia/app/notebook.dart';
import 'package:nianxia/domain/search_page.dart';
import 'package:nianxia/domain/ports.dart';

import 'support/storage_probe.dart';

class PagingEmbedder implements Embedder {
  int calls = 0;
  @override
  Future<List<double>> embed(String text, {required bool query}) async {
    calls++;
    return [1, 0];
  }
}

class PendingPagingEmbedder implements Embedder {
  final started = Completer<void>();
  final result = Completer<List<double>>();

  @override
  Future<List<double>> embed(String text, {required bool query}) {
    started.complete();
    return result.future;
  }
}

class PendingCancellablePagingEmbedder extends PendingPagingEmbedder
    implements CancellableQueryEmbedder {
  SearchCancellation? receivedCancellation;

  @override
  Future<List<double>> embedQuery(
    String text, {
    required SearchCancellation cancellation,
  }) {
    receivedCancellation = cancellation;
    return embed(text, query: true);
  }
}

Future<void> seedPaging(Notebook book, int count, {bool long = false}) async {
  withFixtureRepository(book, (repository) {
    final probe = repository.db;
    probe.execute('BEGIN');
    try {
      for (var i = 0; i < count; i++) {
        final id = '00000000-0000-4000-8000-${i.toString().padLeft(12, '0')}';
        final body = 'marker $i ${long ? List.filled(600, '长🔒').join() : ''}';
        probe.execute(
          'INSERT INTO records(id,parent_id,body,created_at,timezone,offset_minutes,revision,favorite,audio,duration_ms,transcript,transcription) VALUES(?,NULL,?,?,\'UTC\',0,1,0,NULL,0,NULL,\'none\')',
          [id, body, '2026-11-14T00:00:00.000Z'],
        );
      }
      probe.execute('COMMIT');
    } catch (_) {
      probe.execute('ROLLBACK');
      rethrow;
    }
  });
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory home;
  late Notebook book;
  setUp(() async {
    home = await Directory.systemTemp.createTemp('nx-search-paging-');
    book = await Notebook.open(home);
  });
  tearDown(() async {
    await book.close();
    await home.delete(recursive: true);
  });
  test('分页与完整搜索从带前导空白的原始正文摘出同一关键词证据', () async {
    final record = await book.saveText('占位');
    final original = '${'　 \n' * 90}${'🔒' * 80}x数据库复盘${'尾部' * 70}';
    StorageProbe(book)
        .execute('UPDATE records SET body=? WHERE id=?', [original, record.id]);
    await book.repository.waitForSearchIndex();

    final page = await book.searchPage(SearchQuery(text: '数据库复盘'));
    final complete = await book.search('数据库复盘');
    expect(page.entries.single.snippet, contains('数据库复盘'));
    expect(complete.single.snippet, page.entries.single.snippet);
    expect(original, contains(page.entries.single.snippet));
    expect(page.entries.single.snippet.runes.length, lessThanOrEqualTo(150));
  });

  test('完整与分页搜索在关键词前后裁切时保留有效的 Unicode 字符', () async {
    final record = await book.saveText('${'🔒' * 80}x数据库复盘${'🔒' * 90}');
    await book.repository.waitForSearchIndex();

    final page = await book.searchPage(SearchQuery(text: '数据库复盘'));
    final complete = await book.search('数据库复盘');
    expect(
      utf8.decode(utf8.encode(complete.single.snippet)),
      complete.single.snippet,
    );
    expect(complete.single.snippet, page.entries.single.snippet);
    expect(record.body, contains(page.entries.single.snippet));
  });
  test(
    'tiePagesNoDuplicates and wideMatchesStayBounded for 10001 real rows',
    () async {
      await seedPaging(book, 10001, long: true);
      final query = SearchQuery(text: 'marker');
      SearchCursor? cursor;
      final ids = <String>[];
      var pages = 0;
      do {
        final page = await book.searchPage(query, after: cursor);
        expect(page.reset, isFalse);
        expect(page.entries.length, lessThanOrEqualTo(40));
        expect(utf8.encode(jsonEncode(page.toMap())).length, lessThan(70000));
        ids.addAll(page.entries.map((e) => e.id));
        cursor = page.next;
        pages++;
      } while (cursor != null);
      expect(ids.length, 10001);
      expect(ids.toSet().length, ids.length);
      expect(ids, [...ids]..sort());
      expect(pages, 251);
    },
    timeout: const Timeout(Duration(minutes: 2)),
  );
  test(
    'editDeleteModelChangeResetsCursor and inference runs once per query',
    () async {
      await seedPaging(book, 90);
      final embedder = PagingEmbedder();
      final query = SearchQuery(text: 'marker');
      final first = await book.searchPage(query, embedder: embedder);
      expect(first.next, isNotNull);
      final second = await book.searchPage(
        query,
        after: first.next,
        embedder: embedder,
      );
      expect(second.entries, isNotEmpty);
      expect(embedder.calls, 1);
      await book.edit(
        first.entries.first.id,
        'edited marker',
        expectedRevision: 1,
      );
      expect(
        (await book.searchPage(
          query,
          after: second.next,
          embedder: embedder,
        )).reset,
        isTrue,
      );
      final again = await book.searchPage(query);
      await book.setSearchModelVersion('test-model-v2');
      expect((await book.searchPage(query, after: again.next)).reset, isTrue);
    },
  );
  test('cancelStopsFurtherPages without invoking inference again', () async {
    await seedPaging(book, 90);
    final token = SearchCancellation();
    final query = SearchQuery(text: 'marker');
    final first = await book.searchPage(query, cancellation: token);
    token.cancel();
    await expectLater(
      book.searchPage(query, after: first.next, cancellation: token),
      throwsA(isA<NotebookException>()),
    );
  });

  test('取消首屏查找无需等嵌入返回，迟到的失败不会影响下次查找', () async {
    final note = await book.saveText('取消后仍能查找这条记录');
    final embedder = PendingPagingEmbedder();
    final token = SearchCancellation();
    final query = SearchQuery(text: '查找这条记录');
    final operation = book.searchPage(
      query,
      embedder: embedder,
      cancellation: token,
    );
    try {
      await embedder.started.future;
      final outcome = expectLater(
        operation.timeout(const Duration(milliseconds: 300)),
        throwsA(
          isA<NotebookException>().having(
            (error) => error.toString(),
            'message',
            contains('查找已取消'),
          ),
        ),
      );
      token.cancel();
      await outcome;
    } finally {
      embedder.result.completeError(StateError('late embedding failure'));
      await operation.then<void>((_) {}, onError: (Object _) {});
    }
    final next = await book.searchPage(query);
    expect(next.entries.single.id, note.id);
  });

  test('支持取消的适配器仍在等待时，查找请求可以先结束', () async {
    final token = SearchCancellation();
    final embedder = PendingCancellablePagingEmbedder();
    final operation = book.searchPage(
      SearchQuery(text: '等待适配器收尾'),
      embedder: embedder,
      cancellation: token,
    );
    try {
      await embedder.started.future;
      final outcome = expectLater(
        operation.timeout(const Duration(milliseconds: 300)),
        throwsA(same(SearchCancellation.error)),
      );
      token.cancel();
      await outcome;
      expect(embedder.receivedCancellation?.requested, isTrue);
    } finally {
      embedder.result.complete([1, 0]);
      await operation.then<void>((_) {}, onError: (Object _) {});
    }
  });

  test('资料库关闭只撤销自己的推理请求，调用者令牌仍可复用', () async {
    final token = SearchCancellation();
    final embedder = PendingCancellablePagingEmbedder();
    final operation = book.searchPage(
      SearchQuery(text: '等待资料库关闭'),
      embedder: embedder,
      cancellation: token,
    );
    try {
      await embedder.started.future;
      await book.close();
      expect((await operation).entries, isEmpty);
      expect(embedder.receivedCancellation?.requested, isTrue);
      expect(token.requested, isFalse);
    } finally {
      embedder.result.complete([1, 0]);
    }
  });

  test('原词模式从第一页起跳过模型，关键词可翻页且游标区分范围', () async {
    await book.setSearchModelVersion('literal-only-v1');
    final saved = [
      await book.saveText('水杯蓝色'),
      await book.saveText('水杯红色'),
      await book.saveText('茶缸白色'),
    ];
    for (final row in saved) {
      await book.repository.embedding(row.id, row.revision, [1, 0]);
    }
    await book.repository.waitForSearchIndex();
    final model = PagingEmbedder();
    final only = SearchQuery(text: '水杯', matchMode: SearchMatchMode.keyword);
    final normal = SearchQuery(text: '水杯');
    final first = await book.searchPage(only, embedder: model, limit: 1);
    expect(first.knownTotal, 2);
    expect(first.next, isNotNull);
    final more = await book.searchPage(
      only,
      after: first.next,
      embedder: model,
      limit: 1,
    );
    expect(more.next, isNull);
    expect([
      first.entries.single.id,
      more.entries.single.id,
    ], unorderedEquals(saved.take(2).map((s) => s.id)));
    for (final page in [first, more]) {
      expect(page.entries.single.kind, MatchKind.keyword);
      expect(page.fallbackReason, isNull);
      expect(page.semanticUsed, isFalse);
    }
    expect(model.calls, 0);
    // A stale vector or availability flag supplied by another caller must
    // never broaden a text-only result or advertise a model failure.
    final raw = await book.repository.searchPage(
      only,
      requestId: '75bcff18-beb6-428d-a771-841bbe859118',
      vector: [1, 0],
      model: 'literal-only-v1',
      semanticRequested: true,
      collectConfirmation: true,
      fallback: '语义查找不可用',
    );
    expect(raw.entries.length, 2);
    expect(raw.semanticUsed, isFalse);
    expect(raw.canConfirmEmpty, isFalse);
    expect(raw.fallbackReason, isNull);
    final standard = await book.searchPage(normal, embedder: model, limit: 1);
    expect(standard.knownTotal, 3);
    expect(
      (await book.searchPage(
        only,
        after: standard.next,
        embedder: model,
      )).reset,
      isTrue,
    );
    expect(model.calls, 1);
  });

  test('相近查找分数有界，续页不能混用默认查找的范围', () async {
    await book.setSearchModelVersion('related-page-v1');
    final records = [
      await book.saveText('缓存手记甲'),
      await book.saveText('缓存手记乙'),
      await book.saveText('无关出处'),
    ];
    for (var i = 0; i < records.length; i++) {
      final score = i == 2 ? 0.49 : 0.55;
      expect(
        await book.repository.embedding(records[i].id, records[i].revision, [
          score,
          i == 2 ? 0.872 : 0.835,
        ]),
        isTrue,
      );
    }
    await book.repository.waitForSearchIndex();
    final model = PagingEmbedder();
    final standard = SearchQuery(text: '断网处置');
    final related = SearchQuery(
      text: standard.text,
      matchMode: SearchMatchMode.related,
    );
    final strict = await book.searchPage(standard, embedder: model);
    expect(strict.entries, isEmpty);
    expect(strict.semanticUsed, isTrue);
    final first = await book.searchPage(related, embedder: model, limit: 1);
    expect(first.knownTotal, 2);
    expect(first.next, isNotNull);
    final second = await book.searchPage(
      related,
      after: first.next,
      embedder: model,
      limit: 1,
    );
    expect(second.reset, isFalse);
    expect(second.next, isNull);
    expect([
      first.entries.single.id,
      second.entries.single.id,
    ], unorderedEquals(records.take(2).map((r) => r.id)));
    expect(model.calls, 2);
    expect((await book.searchPage(standard, after: first.next)).reset, isTrue);

    final futureDay = DateTime.utc(2090);
    final outside = await book.searchPage(
      SearchQuery(text: standard.text, from: futureDay, to: futureDay),
      embedder: model,
    );
    expect(outside.entries, isEmpty);
    expect(outside.semanticUsed, isFalse);
    expect(outside.fallbackReason, isNull);
  });
  test(
    'cursor sorts mixed millisecond and microsecond timestamps chronologically',
    () async {
      await seedPaging(book, 3);
      final probe = StorageProbe(book);
      final times = [
        '2026-11-14T00:00:00.123Z',
        '2026-11-14T00:00:00.123001Z',
        '2026-11-14T00:00:00.122999Z',
      ];
      for (var i = 0; i < 3; i++) {
        probe.execute('UPDATE records SET created_at=? WHERE id=?', [
          times[i],
          '00000000-0000-4000-8000-${i.toString().padLeft(12, '0')}',
        ]);
      }
      final first = await book.searchPage(
        SearchQuery(text: 'marker'),
        limit: 1,
      );
      expect(first.entries.single.id, endsWith('000000000001'));
      final second = await book.searchPage(
        SearchQuery(text: 'marker'),
        after: first.next,
        limit: 1,
      );
      expect(second.entries.single.id, endsWith('000000000000'));
    },
  );
  test(
    'another notebook cannot delete an active search scratch owner',
    () async {
      await seedPaging(book, 90);
      await book.searchPage(SearchQuery(text: 'marker'));
      final active = (await Directory(
        '${home.path}/search-pages',
      ).list().toList()).whereType<Directory>().single;
      final second = await Notebook.open(home);
      try {
        await second.searchPage(SearchQuery(text: 'marker'));
        expect(await active.exists(), isTrue);
      } finally {
        await second.close();
      }
    },
  );
  test(
    'cancellation interrupts an in-flight worker and releases ranked rows',
    () async {
      await seedPaging(book, 5000, long: true);
      final token = SearchCancellation();
      final operation = book.searchPage(
        SearchQuery(text: 'marker'),
        cancellation: token,
      );
      final assertion = expectLater(
        operation,
        throwsA(isA<NotebookException>()),
      );
      await Future<void>.delayed(const Duration(milliseconds: 10));
      token.cancel();
      await assertion;
      final retry = await book.searchPage(
        SearchQuery(text: 'marker'),
        limit: 1,
      );
      expect(retry.entries.length, 1);
    },
  );
  test('delete and changed query identity invalidate a prior cursor', () async {
    await seedPaging(book, 90);
    final query = SearchQuery(text: 'marker');
    final first = await book.searchPage(query);
    expect(
      (await book.searchPage(
        SearchQuery(text: 'other'),
        after: first.next,
      )).reset,
      isTrue,
    );
    final again = await book.searchPage(query);
    await book.delete(again.entries.first.id);
    expect((await book.searchPage(query, after: again.next)).reset, isTrue);
  });
  test(
    'semantic and keyword scoring reuse the legacy matching rules',
    () async {
      final keyword = await book.saveText('marker keyword');
      final semantic = await book.saveText('unrelated synthetic');
      final embedder = PagingEmbedder();
      await book.index(keyword.id, embedder);
      await book.index(semantic.id, embedder);
      final legacy = await book.search('marker', embedder: embedder);
      expect(legacy.map((e) => e.score), [3.0, 1.0]);
      final first = await book.searchPage(
        SearchQuery(text: 'marker'),
        embedder: embedder,
        limit: 1,
      );
      final calls = embedder.calls;
      final second = await book.searchPage(
        SearchQuery(text: 'marker'),
        embedder: embedder,
        after: first.next,
        limit: 1,
      );
      expect(first.entries.single.id, keyword.id);
      expect(first.entries.single.kind, MatchKind.keyword);
      expect(second.entries.single.id, semantic.id);
      expect(second.entries.single.kind, MatchKind.semantic);
      expect(embedder.calls, calls);
    },
  );
  test(
    'damaged rebuildable index still serves bounded source summaries',
    () async {
      await seedPaging(book, 90);
      await book.repository.waitForSearchIndex();
      await book.close();
      await File('${home.path}/search-index.sqlite')
          .writeAsString('synthetic damaged index');
      book = await Notebook.open(home);
      final page = await book.searchPage(SearchQuery(text: 'marker'));
      expect(page.entries.length, 40);
      expect(page.fallbackReason, isNotNull);
      expect((await book.records).length, 90);
    },
  );
  test('unavailable paging scratch is an understandable error and source remains readable', () async {
    await seedPaging(book, 10);
    await File('${home.path}/search-pages')
        .writeAsString('synthetic blocked scratch');
    await expectLater(
      book.searchPage(SearchQuery(text: 'marker')),
      throwsA(
        isA<NotebookException>().having(
          (e) => e.message,
          'safe query message',
          contains('查找暂不可用'),
        ),
      ),
    );
    expect((await book.records).length, 10);
    expect((await book.search('marker')).length, 10);
  });
}
