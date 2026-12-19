import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:nianxia/app/notebook.dart';
import 'package:nianxia/data/record_repository.dart';
import 'package:nianxia/data/record_search_store.dart';
import 'package:nianxia/data/search_index.dart';
import 'package:nianxia/data/search_paging_store.dart';
import 'package:nianxia/domain/search_page.dart';
import 'package:sqlite3/sqlite3.dart';

void main() {
  test('关键词折叠保留 Unicode 匹配和原始 UTF-16 偏移', () {
    final cases = <(String, String, int)>[
      ('　数据库 MARKER🔒', 'marker', 5),
      ('🔒前文　ＭａＲｋｅｒ', 'marker', 5),
      ('Σς sql 𐐀', '𐐨', 7),
      (
        String.fromCharCodes([0xD800, 0x41, 0xDC00]),
        String.fromCharCodes([0xD800, 0x61, 0xDC00]),
        0,
      ),
      ('🔒空\u0000格', '\u0000格', 3),
      ('🔒工单 ＫＢ\u2011５１２\u00a0３\u202f０００', 'kb-512 3 000', 5),
      ('编号 KB\u2010512\u2007已归档', 'kb-512 已归档', 3),
    ];
    for (final (body, query, offset) in cases) {
      expect(RecordSearchStore.keywordOffset(body, query), offset);
    }
    expect(RecordSearchStore.normalize('　ＤＡＴＡ\u0000库　'), 'data\u0000库');
    expect(
      RecordSearchStore.normalize('ＫＢ\u2011５１２\u00a0３\u202f０００'),
      'kb-512 3 000',
    );
    expect(RecordSearchStore.keywordOffset('温度 −5，范围 3–7', '-5'), -1);
    expect(RecordSearchStore.keywordOffset('温度 −5，范围 3–7', '3-7'), -1);
  });

  test('v3 关键词词项中断后重试，保留原文引用和向量图', () async {
    final root = Directory.systemTemp.createTempSync(
      'nx-keyword-fold-upgrade-',
    );
    final source = RecordRepository(root);
    var index = SearchIndex(source, root);
    SearchPagingStore? pages;
    final sidecar = '${root.path}/search-index.sqlite';
    try {
      const body = '🔒工单 ＫＢ\u2011５１２\u00a0３\u202f０００';
      const legacyFolded = '🔒工单 kb\u2011512\u00a03\u202f000';
      const query = 'kb-512 3 000';
      final date = DateTime.utc(2026, 11, 29);
      source.insert(
        Record(
          id: 'ticket',
          body: body,
          createdAt: date,
          timezone: 'UTC',
          offsetMinutes: 0,
        ),
      );
      expect(source.embedding('ticket', 1, [1, 0]), isTrue);
      await index.waitForIndexing();
      await index.close();

      final original = source.db.select('SELECT * FROM records');
      final embedding = source.db.select('SELECT * FROM record_embeddings');
      final cache = sqlite3.open(sidecar);
      final graph = cache.select('SELECT * FROM nodes');
      final blocks = cache.select('SELECT * FROM vector_blocks');
      final vectorKey = cache.select('SELECT vector_key FROM docs').single;
      final rowId = cache
          .select('SELECT source_rowid FROM docs')
          .single
          .values
          .single;
      final chars = legacyFolded.runes.toList();
      final grams = <String>{
        for (var i = 0; i < chars.length; i++)
          for (var n = 1; n <= 3 && i + n <= chars.length; n++)
            '$n:${String.fromCharCodes(chars.sublist(i, i + n))}',
      };
      try {
        cache.execute('''
          PRAGMA user_version=3;
          DELETE FROM postings;
          DELETE FROM terms;
        ''');
        cache.execute('UPDATE docs SET body=?', [legacyFolded]);
        for (final gram in grams) {
          cache.execute('INSERT INTO terms(term,count) VALUES (?,1)', [gram]);
          cache.execute('INSERT INTO postings VALUES (last_insert_rowid(),?)', [
            rowId,
          ]);
        }
        cache.execute('''
          CREATE TRIGGER reject_keyword_upgrade BEFORE UPDATE OF body ON docs
          BEGIN SELECT RAISE(ABORT, 'interrupted keyword update'); END;
        ''');
      } finally {
        cache.close();
      }

      index = SearchIndex(source, root);
      await expectLater(
        index.waitForIndexing(),
        throwsA(isA<NotebookException>()),
      );
      final fallback = await index.search(
        query,
        null,
        null,
        null,
        'unversioned',
        null,
        false,
      );
      expect(fallback.single.record.body, body);
      expect(fallback.fallbackReason, isNotNull);
      final retry = sqlite3.open(sidecar);
      try {
        expect(
          retry.select("SELECT value FROM metadata WHERE key='keyword_fold'"),
          isEmpty,
        );
        expect(
          retry.select('SELECT body FROM docs').single.values.single,
          legacyFolded,
        );
        expect(
          retry.select('SELECT count(*) FROM postings').single.values.single,
          grams.length,
        );
        retry.execute('DROP TRIGGER reject_keyword_upgrade');
      } finally {
        retry.close();
      }
      await index.close();
      index = SearchIndex(source, root);
      await index.waitForIndexing();
      pages = SearchPagingStore(source, index, root);
      final page = await pages.page(
        SearchQuery(text: query, from: date, to: date),
        requestId: 'upgraded-ticket',
      );
      expect(page.fallbackReason, isNull);
      expect(page.knownTotal, 1);
      expect(page.entries.single.id, 'ticket');
      expect(page.entries.single.kind, MatchKind.keyword);
      expect(page.entries.single.snippet, body);
      final checked = sqlite3.open(sidecar, mode: OpenMode.readOnly);
      try {
        expect(checked.userVersion, 4);
        expect(
          checked
              .select("SELECT value FROM metadata WHERE key='keyword_fold'")
              .single
              .values
              .single,
          '1',
        );
        expect(checked.select('SELECT * FROM nodes'), graph);
        expect(checked.select('SELECT * FROM vector_blocks'), blocks);
        expect(checked.select('SELECT vector_key FROM docs').single, vectorKey);
      } finally {
        checked.close();
      }
      expect(source.db.select('SELECT * FROM records'), original);
      expect(source.db.select('SELECT * FROM record_embeddings'), embedding);
    } finally {
      pages?.close();
      await index.close();
      source.close();
      root.deleteSync(recursive: true);
    }
  });

  test('语义摘录用完整标识符定位并保留全文匹配优先级', () {
    final prefix = 'marker_key_old 是旧字段\n${'🔒说明' * 60}\n';
    const query = '请核对 marker_key 的结果';
    const clue = 'ＭＡＲＫＥＲ＿ＫＥＹ 对应的记录';
    final body = '$prefix$clue\n${'🔑正文' * 60}';
    final semantic = RecordSearchStore.excerpt(body, query);
    expect(semantic.keyword, isFalse);
    expect(semantic.text, contains(clue));
    expect(body, contains(semantic.text));
    final exact = RecordSearchStore.excerpt('$body\n$query', query);
    expect(exact.keyword, isTrue);
    expect(exact.text, contains(query));
    expect(exact.text, isNot(contains(clue)));
    final short = '${'🔒' * 90}$clue';
    expect(RecordSearchStore.excerpt(short, query).text, short);
  });

  test('语义线索支持下划线开头的标识符和增补区汉字', () {
    final lead = '${'开场说明🔒' * 65}\n';
    for (final (query, clue) in [
      ('为什么 _readlinks 会报错', '修正 _readLinks 的层数解析。'),
      ('请留意张𠮷远先生的要求', '确认张𠮷远先生改用邮件回复。'),
    ]) {
      final body = '$lead$clue';
      final excerpt = RecordSearchStore.excerpt(body, query);
      expect(excerpt.keyword, isFalse);
      expect(excerpt.text, contains(clue));
      expect(body, contains(excerpt.text));
      expect(utf8.decode(utf8.encode(excerpt.text)), excerpt.text);
    }
    // 两个增补区汉字占四个 UTF-16 单元，仍不足四个字符。
    final body = '$lead𠮷𠮷记于周末。';
    expect(
      RecordSearchStore.excerpt(body, '查𠮷𠮷的地址').text,
      RecordSearchStore.snippet(body, -1),
    );
  });

  test('长手记的语义摘要定位到最完整的原文线索', () async {
    final root = Directory.systemTemp.createTempSync('nx-semantic-excerpt-');
    final source = RecordRepository(root);
    final index = SearchIndex(source, root);
    final pages = SearchPagingStore(source, index, root);
    try {
      final day = DateTime.utc(2026, 11, 29);
      const query = '自动恢复清理记录有没有复核结果';
      final lead = '自动恢复的一般说明\n${'设置说明🔒' * 60}';
      const evidence = '自动恢复清理记录复核通过。';
      final matching = '$lead\n🧪$evidence';
      final unmatched = '声音相关的无词面笔记\n${'正文' * 100}';
      for (final (id, body, time) in [
        ('evidence', matching, day),
        ('context', unmatched, day.subtract(const Duration(hours: 1))),
      ]) {
        source.insert(
          Record(
            id: id,
            body: body,
            createdAt: time,
            timezone: 'UTC',
            offsetMinutes: 0,
          ),
        );
        expect(source.embedding(id, 1, [1, 0]), isTrue);
      }
      await index.waitForIndexing();
      final first = await pages.page(
        SearchQuery(text: query),
        requestId: 'semantic-excerpt',
        vector: [1, 0],
        semanticRequested: true,
        limit: 1,
      );
      expect(first.knownTotal, 2);
      expect(first.entries.single.id, 'evidence');
      expect(first.entries.single.kind, MatchKind.semantic);
      expect(first.entries.single.snippet, contains(evidence));
      expect(matching, contains(first.entries.single.snippet));
      expect(
        utf8.decode(utf8.encode(first.entries.single.snippet)),
        first.entries.single.snippet,
      );
      expect(first.entries.single.snippet.runes.length, lessThanOrEqualTo(150));

      final next = await pages.page(
        SearchQuery(text: query),
        requestId: 'semantic-excerpt',
        after: first.next,
        limit: 1,
      );
      expect(
        next.entries.single.snippet,
        RecordSearchStore.snippet(unmatched, -1),
      );
      final exact = await pages.page(
        SearchQuery(text: query, from: day),
        requestId: 'semantic-excerpt-dated',
        vector: [1, 0],
        semanticRequested: true,
      );
      expect(exact.entries.single.snippet, first.entries.single.snippet);
      final full = await index.search(
        query,
        null,
        null,
        [1, 0],
        source.indexModelVersion,
        null,
        true,
      );
      expect(full.first.snippet, first.entries.single.snippet);
    } finally {
      pages.close();
      await index.close();
      source.close();
      root.deleteSync(recursive: true);
    }
  });

  test('关键词分页使用原记录排名，不读取嵌入或完整记录', () async {
    final root = Directory.systemTemp.createTempSync('nx-keyword-projection-');
    final source = RecordRepository(root);
    final index = SearchIndex(source, root);
    final pages = SearchPagingStore(source, index, root);
    try {
      final base = DateTime.utc(2026, 11, 14, 15, 59, 59);
      final times = [
        base,
        base,
        base,
        base.add(const Duration(microseconds: 1)),
        base,
      ];
      final offsets = [480, 480, 481, 480, 480];
      final ids = ['a', 'b', 'c', 'd', 'e'];
      for (var i = 0; i < ids.length; i++) {
        source.insert(
          Record(
            id: ids[i],
            body: switch (ids[i]) {
              'e' => 'mar ark rke ker',
              'd' => '　 前文 ＭＡＲＫＥＲ 检索🔒\u0000格${'后文' * 100}later marker',
              _ => '　 前文 ＭＡＲＫＥＲ 检索🔒\u0000格',
            },
            createdAt: times[i],
            timezone: 'UTC',
            offsetMinutes: offsets[i],
            transcript: '单独存储的原始转写',
          ),
        );
        source.embedding(ids[i], 1, [1, 0]);
      }
      await index.waitForIndexing();
      // Leave the sidecar structurally valid but nominate two false hits.
      final cache = sqlite3.open('${root.path}/search-index.sqlite');
      try {
        cache.execute("UPDATE docs SET day='2026-11-14' WHERE id='c'");
        cache.execute("UPDATE docs SET body='marker' WHERE id='e'");
      } finally {
        cache.close();
      }
      final sql = <String>[];
      source.db.trace = SqliteTraceCallback(
        (event) {
          if (event is SqliteTraceStatement && event.sql != null) {
            sql.add(event.sql!);
          }
          return 0;
        },
        row: false,
        profile: false,
      );
      final query = SearchQuery(
        text: 'marker',
        from: DateTime(2026, 11, 14),
        to: DateTime(2026, 11, 14),
      );
      final first = await pages.page(query, requestId: 'text', limit: 2);
      expect(index.keywordCandidates, 5);
      expect(first.knownTotal, 3);
      expect(first.entries.map((entry) => entry.id), ['d', 'a']);
      expect(first.entries.first.snippet, contains('ＭＡＲＫＥＲ'));
      expect(first.entries.first.snippet, isNot(contains('later marker')));
      expect(first.next, isNotNull);
      final next = await pages.page(
        query,
        requestId: 'text',
        after: first.next,
      );
      expect(next.entries.map((entry) => entry.id), ['b']);
      expect(next.next, isNull);
      expect(sql, isNotEmpty);
      expect(sql.where((s) => s.contains('record_embeddings')), isEmpty);
      expect(sql.where((s) => s.contains('transcript')), isEmpty);
      final binary = await pages.page(
        SearchQuery(text: '🔒\u0000格'),
        requestId: 'embedded-nul',
      );
      expect(binary.entries.map((entry) => entry.id), ['d', 'a', 'b', 'c']);
    } finally {
      source.db.trace = null;
      pages.close();
      await index.close();
      source.close();
      root.deleteSync(recursive: true);
    }
  });

  test('全命中关键词跨候选批次时仍按原记录微秒和 ID 分页', () async {
    final root = Directory.systemTemp.createTempSync('nx-dense-keyword-');
    final source = RecordRepository(root);
    final index = SearchIndex(source, root);
    final pages = SearchPagingStore(source, index, root);
    try {
      final start = DateTime.utc(2026, 11, 29);
      final notes = [
        for (var i = 0; i < 137; i++)
          Record(
            id: 'note-${i.toString().padLeft(3, '0')}',
            body: i.isEven ? '已处理 工单' : '工单 已归档',
            createdAt: start.add(Duration(microseconds: i % 5)),
            timezone: i.isEven ? 'America/Los_Angeles' : 'Asia/Shanghai',
            offsetMinutes: i.isEven ? -480 : 480,
          ),
      ];
      for (final note in notes.reversed) {
        source.insert(note);
      }
      await index.waitForIndexing();
      notes.sort((left, right) {
        final time = right.createdAt.compareTo(left.createdAt);
        return time == 0 ? left.id.compareTo(right.id) : time;
      });
      final found = <String>[];
      final query = SearchQuery(text: '工单');
      SearchCursor? cursor;
      do {
        final page = await pages.page(
          query,
          requestId: 'dense-keyword',
          after: cursor,
          limit: 13,
        );
        expect(page.reset, isFalse);
        expect(page.knownTotal, notes.length);
        expect(
          page.entries.map((entry) => entry.kind),
          everyElement(MatchKind.keyword),
        );
        found.addAll(page.entries.map((entry) => entry.id));
        cursor = page.next;
      } while (cursor != null);
      expect(found, notes.map((note) => note.id));
    } finally {
      pages.close();
      await index.close();
      source.close();
      root.deleteSync(recursive: true);
    }
  });

  test('同页父摘要与命中片段有界，不改变分页排名和完整原文', () async {
    final root = await Directory.systemTemp.createTemp('nx-origin-projection-');
    final book = await Notebook.open(root);
    try {
      final parent = await book.saveText('${'原' * 300}\n${'文' * 80000}');
      for (var i = 0; i < 95; i++) {
        await book.saveText('标记$i ${'宽' * 6000}', parentId: parent.id);
      }
      final first = await book.searchPage(SearchQuery(text: '标记'));
      expect(first.entries, hasLength(40));
      expect(first.next, isNotNull);
      expect(first.entries.first.toMap()['parentTitle'], isNotNull);
      final ids = <String>[];
      var page = first;
      while (true) {
        for (final hit in page.entries) {
          final map = hit.toMap();
          ids.add(hit.id);
          expect(
            (map['parentTitle'] as String).runes.length,
            lessThanOrEqualTo(120),
          );
          expect(hit.title.runes.length, lessThanOrEqualTo(120));
          expect(hit.snippet.runes.length, lessThanOrEqualTo(150));
          expect(map.containsKey('body'), isFalse);
          expect(map.containsKey('audio'), isFalse);
        }
        expect(utf8.encode(jsonEncode(page.toMap())).length, lessThan(100000));
        if (page.next == null) break;
        page = await book.searchPage(SearchQuery(text: '标记'), after: page.next);
      }
      expect(ids.toSet(), hasLength(95));
      expect((await book.get(parent.id))!.body, parent.body);
    } finally {
      await book.close();
      await root.delete(recursive: true);
    }
  });

  test('原文回退与索引都按记录当地日比较日期', () async {
    final root = Directory.systemTemp.createTempSync('nx-search-civil-day-');
    final source = RecordRepository(root);
    final index = SearchIndex(source, root);
    final pages = SearchPagingStore(source, index, root);
    try {
      for (final day in [29, 30, 31]) {
        source.insert(
          Record(
            id: 'r$day',
            body: '日期标记',
            createdAt: DateTime.utc(2011, 12, day),
            timezone: 'UTC',
            offsetMinutes: 0,
          ),
        );
      }
      // Pacific/Apia skipped 30 December 2011. The records used UTC, so a
      // query using calendar components must still distinguish all three days.
      final day = DateTime.utc(2011, 12, 30);
      final query = SearchQuery(text: '日期标记', from: day, to: day);
      final cold = await pages.page(query, requestId: 'cold');
      expect(cold.entries.map((hit) => hit.id), ['r30']);
      await index.waitForIndexing();
      final warm = await pages.page(query, requestId: 'warm');
      expect(warm.entries.map((hit) => hit.id), ['r30']);
      expect(
        () => SearchQuery(
          text: '日期标记',
          from: DateTime.utc(2011, 12, 31),
          to: day,
        ),
        throwsA(isA<NotebookException>()),
      );
    } finally {
      pages.close();
      await index.close();
      source.close();
      root.deleteSync(recursive: true);
    }
  });

  test('日期语义分页只读取评分字段，仍复核原记录的日期和精确词', () async {
    final root = Directory.systemTemp.createTempSync('nx-dated-projection-');
    final source = RecordRepository(root);
    final index = SearchIndex(source, root);
    final pages = SearchPagingStore(source, index, root);
    try {
      final day = DateTime.utc(2026, 11, 29);
      for (final (id, body, offset, vector) in [
        ('exact', 'ＭＡＲＫＥＲ与语音记录', 0, [0.0, 1.0]),
        ('semantic', '本地笔记', 0, [1.0, 0.0]),
        ('other-day', 'marker 与其他记录', -1, [1.0, 0.0]),
        ('decoy', '误配的记录', -1, [1.0, 0.0]),
      ]) {
        source.insert(
          Record(
            id: id,
            body: body,
            createdAt: day,
            timezone: 'UTC',
            offsetMinutes: offset,
            transcript: '原始转写',
          ),
        );
        expect(source.embedding(id, 1, vector), isTrue);
      }
      await index.waitForIndexing();
      final cache = sqlite3.open('${root.path}/search-index.sqlite');
      try {
        cache.execute("UPDATE docs SET day='2026-11-29' WHERE id='other-day'");
      } finally {
        cache.close();
      }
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
      final query = SearchQuery(text: 'marker', from: day, to: day);
      final page = await pages.page(
        query,
        requestId: 'dated-projection',
        vector: [1, 0],
        semanticRequested: true,
        limit: 1,
      );
      expect(page.knownTotal, 2);
      expect(page.entries.single.id, 'exact');
      expect(page.entries.single.kind, MatchKind.keyword);
      expect(page.next!.score, 2);
      final rest = await pages.page(
        query,
        requestId: 'dated-projection',
        after: page.next,
      );
      expect(rest.entries.single.id, 'semantic');
      expect(rest.entries.single.kind, MatchKind.semantic);
      final candidateSql = statements.where(
        (s) => s.contains('record_embeddings'),
      );
      expect(candidateSql, isNotEmpty);
      expect(
        candidateSql.every((s) => !s.contains('record_organizations')),
        isTrue,
      );
      expect(candidateSql.every((s) => !s.contains('transcript')), isTrue);
      expect(candidateSql.any((s) => s.contains('r.rowid IN')), isTrue);
      final semanticRowId =
          source.db
                  .select("SELECT rowid FROM records WHERE id='semantic'")
                  .single['rowid']
              as int;
      final projected = source
          .searchRankRowsByRowId(
            {semanticRowId: 'semantic'},
            2,
            requiredHan: '语',
          )
          .single;
      expect(projected['body'], isNull);
      expect(projected['vector_payload'], isNotNull);
      final mixed = await pages.page(
        SearchQuery(text: 'marker与语音', from: day, to: day),
        requestId: 'dated-projection-mixed',
        vector: [1, 0],
      );
      expect(mixed.entries.map((hit) => hit.id), ['exact', 'semantic']);
      expect(mixed.entries.map((hit) => hit.kind), [
        MatchKind.keyword,
        MatchKind.semantic,
      ]);
      final decoyRowId = source.db
          .select("SELECT rowid FROM records WHERE id='decoy'")
          .single['rowid'];
      final damaged = sqlite3.open('${root.path}/search-index.sqlite');
      try {
        damaged.execute("UPDATE docs SET source_rowid=999999 WHERE id='decoy'");
        damaged.execute("UPDATE docs SET source_rowid=? WHERE id='semantic'", [
          decoyRowId,
        ]);
      } finally {
        damaged.close();
      }
      final recovered = await pages.page(
        query,
        requestId: 'dated-projection-stale-rowid',
        vector: [1, 0],
      );
      expect(recovered.entries.map((hit) => hit.id), ['exact', 'semantic']);

      final malformed = sqlite3.open('${root.path}/search-index.sqlite');
      try {
        malformed.execute('''
          BEGIN;
          CREATE TABLE malformed_docs AS SELECT * FROM docs;
          DROP TABLE docs;
          ALTER TABLE malformed_docs RENAME TO docs;
          CREATE INDEX docs_keyword_date ON docs(day,id);
          UPDATE docs SET source_rowid=(
            SELECT source_rowid FROM docs WHERE id='exact'
          ) WHERE id='semantic';
          COMMIT;
        ''');
      } finally {
        malformed.close();
      }
      final duplicate = await pages.page(
        SearchQuery(text: '无字面重叠的检索', from: day, to: day),
        requestId: 'dated-projection-duplicate-rowid',
        vector: [0.7071067811865476, 0.7071067811865476],
      );
      expect(duplicate.entries.map((hit) => hit.id), ['exact', 'semantic']);
      expect(duplicate.fallbackReason, contains('索引需重建'));
    } finally {
      source.db.trace = null;
      pages.close();
      await index.close();
      source.close();
      root.deleteSync(recursive: true);
    }
  });
}
