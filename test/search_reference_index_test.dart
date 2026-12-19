import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:nianxia/data/record_repository.dart';
import 'package:nianxia/data/record_search_store.dart';
import 'package:nianxia/data/search_index.dart';
import 'package:nianxia/data/search_paging_store.dart';
import 'package:nianxia/domain/record.dart';
import 'package:nianxia/domain/search_page.dart';
import 'package:sqlite3/sqlite3.dart';

void main() {
  late Directory home;
  late RecordRepository source;
  late SearchIndex index;
  const target = '工单号：ＡＢ‐３０１。收音机的拨轮在维修台。';
  const query = '工单AB301，收音机拨轮';
  void add(
    String id,
    String body,
    int order, {
    List<double> vector = const [1, 0],
  }) {
    source.insert(
      Record(
        id: id,
        body: body,
        createdAt: DateTime.utc(2026).add(Duration(seconds: order)),
        timezone: 'UTC',
        offsetMinutes: 0,
      ),
    );
    expect(source.embedding(id, 1, vector), isTrue);
  }

  setUp(() {
    home = Directory.systemTemp.createTempSync('nx-ref-');
    source = RecordRepository(home);
    index = SearchIndex(source, home);
    source.ensureIndexVersion('jobs');
    add('hit', target, 0);
  });
  tearDown(() async {
    await index.close();
    source.close();
    home.deleteSync(recursive: true);
  });
  test('large reference postings yield for cancellation and retry without duplicates', () async {
    source.transaction(() {
      for (var i = 0; i < 320; i++) {
        add('same-$i', '工单编号AB-301。收音机拨轮送到了工位。', i + 1);
      }
    });
    await index.waitForIndexing();
    final results = <String>[];
    Future<SearchResults> run({bool cancel = false}) => index.search(
      RecordSearchStore.normalize(query),
      null,
      null,
      [1, 0],
      'jobs',
      null,
      true,
      onRank: (id, _, _) => results.add(id),
      summariesOnly: true,
      cancelled: () => cancel && index.sourceRecordsRead > 128,
    );
    await expectLater(
      run(cancel: true),
      throwsA(
        isA<NotebookException>().having((e) => e.message, 'cancel', '查找已取消。'),
      ),
    );
    expect(results, isEmpty);
    expect(index.sourceRecordsRead, inInclusiveRange(129, 192));
    await run();
    expect(results, hasLength(128));
    expect(results.toSet(), hasLength(128));
    expect(results.first, 'same-319');
    expect(index.sourceRecordsRead, 321);
  });
  test(
    'dated ranking rejects explicit conflicts before the 1024 row cutoff',
    () async {
      source.transaction(() {
        for (var i = 0; i < 1040; i++) {
          add('different-$i', '工单编号AB-302。收音机拨轮送到了工位。', i + 1);
        }
      });
      await index.waitForIndexing();
      final pages = SearchPagingStore(source, index, home);
      try {
        final page = await pages.page(
          SearchQuery(text: '上次的$query', from: DateTime.utc(2026)),
          requestId: 'dated',
          vector: [1, 0],
          model: 'jobs',
          semanticRequested: true,
        );
        expect(page.fallbackReason, isNull);
        expect(page.semanticApproximate, isFalse);
        expect(page.knownTotal, 1);
        expect(page.entries.single.id, 'hit');
      } finally {
        pages.close();
      }
    },
  );
  test('fallback removes conflicting references before applying its semantic limit', () async {
    add('other', '工单 AB302，收音机拨轮', 1);
    Future<List<String>> scan(SearchMatchMode mode) async {
      final ids = <String>[];
      await RecordSearchStore(source).scan(
        RecordSearchStore.normalize(query),
        null,
        null,
        [1, 0],
        'jobs',
        'offline',
        true,
        semanticLimit: 1,
        matchMode: mode,
        onRank: (id, _, _) => ids.add(id),
      );
      return ids;
    }

    expect(await scan(SearchMatchMode.standard), ['hit']);
    expect(await scan(SearchMatchMode.related), ['other']);
  });
  test('v4 refreshes reference terms without touching source vectors or graph and removes old terms on edit and delete', () async {
    await index.waitForIndexing();
    await index.close();
    final file = '${home.path}/search-index.sqlite';
    final cache = sqlite3.open(file);
    final nodes = cache.select('SELECT * FROM nodes');
    final blocks = cache.select('SELECT * FROM vector_blocks');
    final original = source.db.select('SELECT * FROM records');
    final vectors = source.db.select('SELECT * FROM record_embeddings');
    try {
      cache.execute("""
      DELETE FROM postings WHERE term IN (SELECT id FROM terms WHERE term LIKE 'ref:%');
      DELETE FROM terms WHERE term LIKE 'ref:%';
      UPDATE metadata SET value='1' WHERE key='keyword_fold';
      CREATE TRIGGER fail_reference BEFORE INSERT ON terms WHEN new.term LIKE 'ref:%'
      BEGIN SELECT RAISE(ABORT, 'interrupted reference refresh'); END;
      """);
    } finally {
      cache.close();
    }
    index = SearchIndex(source, home);
    await expectLater(
      index.waitForIndexing(),
      throwsA(isA<NotebookException>()),
    );
    await index.close();
    final retry = sqlite3.open(file);
    try {
      expect(
        retry
            .select("SELECT value FROM metadata WHERE key='keyword_fold'")
            .single
            .values
            .single,
        '1',
      );
      retry.execute('DROP TRIGGER fail_reference');
    } finally {
      retry.close();
    }
    index = SearchIndex(source, home);
    await index.waitForIndexing();
    final current = sqlite3.open(file, mode: OpenMode.readOnly);
    List<String> keys() => current
        .select("SELECT term FROM terms WHERE term LIKE 'ref:%' ORDER BY term")
        .map((row) => row['term'] as String)
        .toList();
    try {
      expect(keys(), ['ref:工单:ab301']);
      expect(current.select('SELECT * FROM nodes'), nodes);
      expect(current.select('SELECT * FROM vector_blocks'), blocks);
      expect(source.db.select('SELECT * FROM records'), original);
      expect(source.db.select('SELECT * FROM record_embeddings'), vectors);
      source.edit('hit', '工单 AB302，收音机拨轮。工单号 AB-302。', 1);
      await index.waitForIndexing();
      expect(keys(), ['ref:工单:ab302']);
      source.delete('hit');
      await index.waitForIndexing();
      expect(keys(), isEmpty);
    } finally {
      current.close();
    }
  });
  test('a named posting still requires a current embedding and the usual cosine and answer checks', () async {
    add('low', '工单 AB301。收音机拨轮花了 73 元。', 1, vector: [0, 1]);
    add('stale', '工单 AB301。收音机拨轮花了 80 元。', 2);
    source.edit('stale', '工单 AB301。收音机拨轮花了 45 元。', 1);
    await index.waitForIndexing();
    final pages = SearchPagingStore(source, index, home);
    try {
      Future<SearchPage> find(String q, String id) => pages.page(
        SearchQuery(text: q),
        requestId: id,
        vector: [1, 0],
        model: 'jobs',
        semanticRequested: true,
      );
      final price = await find('工单AB301，收音机拨轮花了多少钱', 'price');
      expect(price.knownTotal, 0);
      expect(price.fallbackReason, isNull);
      final exact = await pages.page(
        SearchQuery(text: '工单 AB301。'),
        requestId: 'literal',
      );
      expect(exact.knownTotal, 2);
      expect(exact.entries.every((e) => e.kind == MatchKind.keyword), isTrue);
      final mixed = await find('工单 AB301。', 'mixed');
      expect(mixed.entries.map((e) => e.id), ['stale', 'low', 'hit']);
      expect(mixed.entries.map((e) => e.kind), [
        MatchKind.keyword,
        MatchKind.keyword,
        MatchKind.semantic,
      ]);
      final standard = await find(query, 'job');
      expect(standard.entries.single.id, 'hit');
      expect(standard.entries.single.kind, MatchKind.semantic);
    } finally {
      pages.close();
    }
  });
}
