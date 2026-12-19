import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:nianxia/app/notebook.dart';
import 'package:nianxia/domain/ports.dart';
import 'package:nianxia/domain/search_page.dart';
import 'package:sqlite3/sqlite3.dart';

import 'support/storage_probe.dart';

class _TwoEncodings implements UnpromptedQueryEmbedder {
  _TwoEncodings({
    this.original = const [1, 0, 0, 0],
    this.alternate = const [0, 1, 0, 0],
    this.onAlternate,
  });

  final List<double> original, alternate;
  final Future<void> Function()? onAlternate;
  int confirmations = 0;

  @override
  Future<List<double>> embed(String text, {required bool query}) async =>
      original;

  @override
  Future<List<double>> embedUnpromptedQuery(
    String text, {
    SearchCancellation? cancellation,
  }) async {
    confirmations++;
    await onAlternate?.call();
    cancellation?.throwIfRequested();
    return alternate;
  }
}

void main() {
  late Directory home;
  late Notebook book;
  late Record answer;

  setUp(() async {
    home = await Directory.systemTemp.createTemp('nx-confirm-search-');
    book = await Notebook.open(home, deferMaintenance: true);
    answer = await book.saveText('备用轴承放在工作台第三个抽屉。');
    final other = await book.saveText('洗衣袋晾在外廊。');
    await book.index(
      answer.id,
      _TwoEncodings(original: [.56, math.sqrt(1 - .56 * .56), 0, 0]),
    );
    await book.index(
      other.id,
      _TwoEncodings(original: [.54, 0, math.sqrt(1 - .54 * .54), 0]),
    );
    await book.repository.waitForSearchIndex();
  });

  tearDown(() async {
    await book.close();
    await home.delete(recursive: true);
  });

  test(
    'empty standard search confirms one matching source and its excerpt',
    () async {
      final models = _TwoEncodings();
      final day = answer.recordedLocal;
      for (final query in [
        SearchQuery(text: '配件收在哪儿'),
        SearchQuery(text: '配件收在哪儿', from: day, to: day),
      ]) {
        final result = await book.searchPage(query, embedder: models);
        expect(result.entries.map((hit) => hit.id), [answer.id]);
        expect(answer.body, contains(result.entries.single.snippet));
        expect(result.entries.single.kind, MatchKind.semantic);
        expect(result.knownTotal, 1);
        expect(result.next, isNull);
      }
      expect(models.confirmations, 2);
    },
  );

  test(
    'disagreement and close alternate scores keep an empty result',
    () async {
      for (final alternate in [
        const [0.0, 0.0, 1.0, 0.0],
        [.50, math.sqrt(.375), math.sqrt(.375), 0.0],
      ]) {
        final models = _TwoEncodings(alternate: alternate);
        final result = await book.searchPage(
          SearchQuery(text: '配件收在哪儿'),
          embedder: models,
        );
        expect(result.entries, isEmpty);
        expect(models.confirmations, 1);
      }
    },
  );

  test(
    'existing hits, weak originals and manual related skip confirmation',
    () async {
      final models = _TwoEncodings();
      final literal = await book.searchPage(
        SearchQuery(text: '备用轴承'),
        embedder: models,
      );
      expect(literal.entries.single.id, answer.id);
      final related = await book.searchPage(
        SearchQuery(text: '配件收在哪儿', matchMode: SearchMatchMode.related),
        embedder: models,
      );
      expect(related.entries.first.id, answer.id);
      expect(models.confirmations, 0);

      final weak = _TwoEncodings(original: const [0, 0, 0, 1]);
      final result = await book.searchPage(
        SearchQuery(text: '完全无关'),
        embedder: weak,
      );
      expect(result.entries, isEmpty);
      expect(weak.confirmations, 0);

      final veryLong = await book.searchPage(
        SearchQuery(text: '配' * 501),
        embedder: models,
      );
      expect(veryLong.entries, isEmpty);
      expect(models.confirmations, 0);
    },
  );

  test(
    'editing the source during alternate inference invalidates the result',
    () async {
      final models = _TwoEncodings(
        onAlternate: () async {
          await book.edit(
            answer.id,
            '已经换地方。',
            expectedRevision: answer.revision,
          );
        },
      );
      final result = await book.searchPage(
        SearchQuery(text: '配件收在哪儿'),
        embedder: models,
      );
      expect(result.entries, isEmpty);
      expect(result.reset, isTrue);
    },
  );

  test('cancellation does not wait for a pending alternate encoding', () async {
    final started = Completer<void>();
    final release = Completer<void>();
    final models = _TwoEncodings(
      onAlternate: () {
        started.complete();
        return release.future;
      },
    );
    final cancellation = SearchCancellation();
    final result = book.searchPage(
      SearchQuery(text: '配件收在哪儿'),
      embedder: models,
      cancellation: cancellation,
    );
    final rejected = expectLater(
      result,
      throwsA(same(SearchCancellation.error)),
    );
    try {
      await started.future.timeout(const Duration(seconds: 3));
      cancellation.cancel();
      await rejected.timeout(const Duration(seconds: 3));
    } finally {
      release.complete();
    }
  });

  test('an alternate match cannot bypass the requested value check', () async {
    final models = _TwoEncodings();
    final result = await book.searchPage(
      SearchQuery(text: '备用轴承需要预热多久'),
      embedder: models,
    );
    expect(models.confirmations, 0);
    expect(result.entries, isEmpty);
    expect(result.knownTotal, 0);
  });

  test(
    'a library above the confirmation budget keeps the standard path',
    () async {
      withFixtureRepository(book, (repository) {
        repository.db.execute('''
        WITH RECURSIVE ids(n) AS (VALUES(1) UNION ALL SELECT n+1 FROM ids WHERE n<9999)
        INSERT INTO records (id,body,created_at,timezone,offset_minutes,revision,favorite,duration_ms,transcription)
        SELECT printf('%036d',n),'合成测试','2026-01-01T00:00:00Z','UTC',0,1,0,0,'none'
        FROM ids
      ''');
      });
      await book.repository.waitForSearchIndex();
      final models = _TwoEncodings();
      final result = await book.searchPage(
        SearchQuery(text: '配件收在哪儿'),
        embedder: models,
      );
      expect(result.fallbackReason, isNull);
      expect(result.entries, isEmpty);
      expect(models.confirmations, 0);
    },
  );

  test(
    'a runner-up omitted from the graph still vetoes a close match',
    () async {
      final other = await book.saveText('另一件配件已装袋。');
      await book.index(
        other.id,
        _TwoEncodings(original: [.50, .82, math.sqrt(1 - .25 - .82 * .82), 0]),
      );
      await book.repository.waitForSearchIndex();
      final sidecar = sqlite3.open('${home.path}/search-index.sqlite');
      try {
        sidecar.execute('UPDATE docs SET vector_key=NULL WHERE id=?', [
          other.id,
        ]);
      } finally {
        sidecar.close();
      }
      final models = _TwoEncodings();
      final result = await book.searchPage(
        SearchQuery(text: '配件收在哪儿'),
        embedder: models,
      );
      expect(models.confirmations, 1);
      expect(result.entries, isEmpty);
    },
  );

  test(
    'a vector published during alternate inference resets the old empty page',
    () async {
      final other = await book.saveText('新到的配件暂放走廊。');
      await book.repository.waitForSearchIndex();
      final models = _TwoEncodings(
        onAlternate: () async {
          await book.index(
            other.id,
            _TwoEncodings(original: [.62, 0, math.sqrt(1 - .62 * .62), 0]),
          );
          await book.repository.waitForSearchIndex();
        },
      );
      final result = await book.searchPage(
        SearchQuery(text: '配件收在哪儿'),
        embedder: models,
      );
      expect(result.entries, isEmpty);
      expect(result.reset, isTrue);
    },
  );
}
