import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:nianxia/data/record_repository.dart';
import 'package:nianxia/data/search_index.dart';
import 'package:nianxia/domain/record.dart';
import 'package:sqlite3/sqlite3.dart';

void main() {
  test(
    'concurrent keywords cannot bypass an unfinished overflow reconciliation',
    () async {
      final home = await Directory.systemTemp.createTemp(
        'nianxia-overflow-index-',
      );
      final source = RecordRepository(home);
      final index = SearchIndex(source, home);
      Record record(String id, String body) => Record(
        id: id,
        body: body,
        createdAt: DateTime.utc(2026),
        timezone: 'UTC',
        offsetMinutes: 0,
      );
      try {
        source.insert(record('initial', '已有索引'));
        await index.search('索引', null, null, null, 'unversioned', null, false);
        await index.waitForIndexing();
        source.transaction(() {
          for (var i = 0; i < 4500; i++) {
            source.insert(
              record('new-${i.toString().padLeft(5, '0')}', '批量导入 $i'),
            );
          }
          source.insert(record('zz-tail', '尾部独特目标'));
        });
        final rebuilding = index.search(
          '批量',
          null,
          null,
          null,
          'unversioned',
          null,
          false,
        );
        await Future<void>.delayed(Duration.zero);
        final concurrent = index.search(
          '独特目标',
          null,
          null,
          null,
          'unversioned',
          null,
          false,
        );
        expect((await concurrent).single.record.id, 'zz-tail');
        expect(await rebuilding, hasLength(4500));
        await index.waitForIndexing();
        final cache = sqlite3.open(
          '${home.path}/search-index.sqlite',
          mode: OpenMode.readOnly,
        );
        try {
          final plan = cache
              .select(
                'EXPLAIN QUERY PLAN SELECT d.id FROM docs d WHERE d.dimension=? AND d.vector_key IS NOT NULL AND d.day>=? AND d.day<=? LIMIT 1025',
                [64, '2020-01-01', '2020-12-31'],
              )
              .map((r) => r['detail'])
              .join(' ');
          expect(
            plan,
            contains('day>?'),
            reason: 'narrow/empty date windows must seek by date instead of scanning a whole embedding dimension',
          );
          final paging = cache
              .select(
                'EXPLAIN QUERY PLAN SELECT d.id,d.body,d.day FROM docs d INDEXED BY docs_keyword_date WHERE d.day<=? AND (d.day,d.id)>(?,?) ORDER BY d.day,d.id LIMIT 64',
                ['2026-01-01', '2026-01-01', 'new-04000'],
              )
              .map((r) => r['detail'])
              .join(' ');
          expect(
            paging,
            contains('(day,id)>'),
            reason: 'later pages seek past the tuple cursor instead of rescanning earlier rows of the same day',
          );
        } finally {
          cache.close();
        }
      } finally {
        await index.close();
        source.close();
        await home.delete(recursive: true);
      }
    },
  );
  for (final failure in ['ABORT', 'ROLLBACK']) {
    test(
      '$failure after earlier postings rolls back all keyword changes before retry',
      () async {
        final home = await Directory.systemTemp.createTemp(
          'nianxia-index-fault-',
        );
        final source = RecordRepository(home);
        final index = SearchIndex(source, home);
        Database? cache;
        try {
          source.insert(
            Record(
              id: 'r',
              body: '旧正文',
              createdAt: DateTime.utc(2026),
              timezone: 'UTC',
              offsetMinutes: 0,
            ),
          );
          await index.search('旧', null, null, null, 'unversioned', null, false);
          await index.waitForIndexing();
          cache = sqlite3.open('${home.path}/search-index.sqlite');
          const postings = 'SELECT term,doc FROM postings ORDER BY term,doc';
          const terms = 'SELECT id,term,count FROM terms ORDER BY id';
          final oldPostings = cache.select(postings).toList();
          final oldTerms = cache.select(terms).toList();
          cache.execute(
            """
            CREATE TRIGGER fail_posting BEFORE INSERT ON postings
            WHEN (SELECT term FROM terms WHERE id=NEW.term)='1:锚'
              AND (SELECT count(*) FROM postings WHERE doc=NEW.doc)>64
            BEGIN SELECT RAISE($failure,'fixture'); END
            """,
          );
          const edited =
              '新的正文涉及时区假期行程账单会议审批合同归档提醒收藏共享测试步骤离线备份权限校验锚';
          source.edit('r', edited, 1);
          final fallback = await index.search(
            '新的',
            null,
            null,
            null,
            'unversioned',
            null,
            false,
          );
          expect(fallback.single.record.body, edited);
          expect(fallback.fallbackReason, isNotNull);
          expect(cache.select(postings).toList(), oldPostings);
          expect(cache.select(terms).toList(), oldTerms);
          expect(cache.select('SELECT body FROM docs').single['body'], '旧正文');
          expect(source.get('r')?.body, edited);
          cache.execute('DROP TRIGGER fail_posting');
          await index.waitForIndexing();
          expect(cache.select(postings).length, greaterThan(64));
          expect(
            cache.select(
              'SELECT t.id FROM terms t LEFT JOIN postings p ON p.term=t.id GROUP BY t.id HAVING t.count<>count(p.doc)',
            ),
            isEmpty,
          );
          expect(cache.select('SELECT id FROM terms WHERE count<=0'), isEmpty);
          expect(
            (await index.search(
              '新的',
              null,
              null,
              null,
              'unversioned',
              null,
              false,
            )).single.record.id,
            'r',
          );
          expect(
            await index.search(
              '旧',
              null,
              null,
              null,
              'unversioned',
              null,
              false,
            ),
            isEmpty,
          );
        } finally {
          cache?.close();
          await index.close();
          source.close();
          await home.delete(recursive: true);
        }
      },
    );
  }
  test(
    'keyword terms preserve code points, embedded NUL and deduplication',
    () async {
      final home = await Directory.systemTemp.createTemp(
        'nianxia-index-runes-',
      );
      final source = RecordRepository(home);
      final index = SearchIndex(source, home);
      Database? cache;
      try {
        const body = '𠮷😀\u0000cafe\u0301𠮷😀';
        source.insert(
          Record(
            id: 'r',
            body: body,
            createdAt: DateTime.utc(2026),
            timezone: 'UTC',
            offsetMinutes: 0,
          ),
        );
        expect(
          (await index.search(
            '𠮷😀',
            null,
            null,
            null,
            'unversioned',
            null,
            false,
          )).single.record.id,
          'r',
        );
        await index.waitForIndexing();
        cache = sqlite3.open('${home.path}/search-index.sqlite');
        final runes = body.runes.toList();
        final expected = <String>{
          for (var at = 0; at < runes.length; at++)
            for (var n = 1; n <= 3 && at + n <= runes.length; n++)
              '$n:${String.fromCharCodes(runes, at, at + n)}',
        };
        final terms = cache.select('SELECT term,count FROM terms');
        expect(terms.map((row) => row['term']), unorderedEquals(expected));
        expect(terms.map((row) => row['count']), everyElement(1));
        expect(
          cache.select('SELECT count(*) AS n FROM postings').single['n'],
          expected.length,
        );
      } finally {
        cache?.close();
        await index.close();
        source.close();
        await home.delete(recursive: true);
      }
    },
  );
  test('a removed embedding can return to the same value without reusing a tombstone', () async {
    final home = await Directory.systemTemp.createTemp(
      'nianxia-index-replace-',
    );
    final source = RecordRepository(home);
    final index = SearchIndex(source, home);
    try {
      source.insert(
        Record(
          id: 'r',
          body: '记录',
          createdAt: DateTime.utc(2026),
          timezone: 'UTC',
          offsetMinutes: 0,
        ),
      );
      source.embedding('r', 1, [1, 0]);
      expect(
        await index.search(
          '不同表述',
          null,
          null,
          [1, 0],
          'unversioned',
          null,
          true,
        ),
        hasLength(1),
      );
      await index.waitForIndexing();
      source.db.execute('DELETE FROM record_embeddings WHERE record_id=?', [
        'r',
      ]);
      expect(
        await index.search(
          '不同表述',
          null,
          null,
          [1, 0],
          'unversioned',
          null,
          true,
        ),
        isEmpty,
      );
      source.embedding('r', 1, [1, 0]);
      expect(
        await index.search(
          '不同表述',
          null,
          null,
          [1, 0],
          'unversioned',
          null,
          true,
        ),
        hasLength(1),
      );
    } finally {
      await index.close();
      source.close();
      await home.delete(recursive: true);
    }
  });
  test('selective keyword lookup visits postings, not the entire library', () async {
    final home = await Directory.systemTemp.createTemp('nianxia-index-');
    final source = RecordRepository(home);
    final index = SearchIndex(source, home);
    try {
      source.transaction(() {
        for (var i = 0; i < 3000; i++) {
          source.insert(
            Record(
              id: '$i',
              body: i == 17 ? '独特检索：中文，ＡＢＣ！' : '普通想法 $i',
              createdAt: DateTime.utc(2026),
              timezone: 'UTC',
              offsetMinutes: 0,
            ),
          );
        }
      });
      var hits = await index.search(
        '中文',
        null,
        null,
        null,
        'unversioned',
        null,
        false,
      );
      expect(hits.map((h) => h.record.id), ['17']);
      await index.waitForIndexing();
      hits = await index.search(
        '中文',
        null,
        null,
        null,
        'unversioned',
        null,
        false,
      );
      expect(index.keywordCandidates, lessThan(30));
      expect(index.sourceRecordsRead, lessThan(30));
      final dated = await index.search(
        '普',
        DateTime(2026),
        DateTime(2026, 1, 1),
        null,
        'unversioned',
        null,
        false,
      );
      expect(
        dated.length,
        2999,
        reason:
            'date-priority keyset paging preserves every exact keyword result',
      );
      expect(
        await index.search(
          '普',
          DateTime(2020),
          DateTime(2020, 12, 31),
          null,
          'unversioned',
          null,
          false,
        ),
        isEmpty,
      );
      expect(
        index.keywordCandidates,
        0,
        reason:
            'an empty date range should not read common-character candidates',
      );
      hits = await index.search(
        'abc',
        null,
        null,
        null,
        'unversioned',
        null,
        false,
      );
      expect(hits.single.record.id, '17');
      expect(
        index.reconciledRecords,
        0,
        reason: 'warm query must not rescan source',
      );
      source.edit('17', '改成全新内容', 1);
      expect(
        await index.search('中文', null, null, null, 'unversioned', null, false),
        isEmpty,
      );
      expect(
        (await index.search(
          '全新',
          null,
          null,
          null,
          'unversioned',
          null,
          false,
        )).single.record.id,
        '17',
      );
      expect(index.reconciledRecords, lessThan(5));
    } finally {
      await index.close();
      source.close();
      await home.delete(recursive: true);
    }
  });
}
