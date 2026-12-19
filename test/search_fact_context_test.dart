import 'dart:io';
import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:nianxia/app/notebook.dart';
import 'package:nianxia/domain/ports.dart';
import 'package:nianxia/domain/search_page.dart';

class _AtScore implements Embedder {
  const _AtScore(this.score);
  final double score;

  @override
  Future<List<double>> embed(String text, {required bool query}) async =>
      query ? [1, 0] : [score, math.sqrt(1 - score * score)];
}

void main() {
  late Directory home;
  late Notebook book;
  final day = DateTime.utc(2026, 6, 8, 9);
  const vectors = _AtScore(.615);
  setUp(() async {
    home = await Directory.systemTemp.createTemp('nx-fact-context-');
    book = await Notebook.open(home, clock: () => day, deferMaintenance: true);
  });
  tearDown(() async {
    await book.close();
    await home.delete(recursive: true);
  });

  Future<String> add(String text, {Embedder embedder = vectors}) async {
    final id = (await book.saveText(text)).id;
    expect(await book.index(id, embedder), isTrue);
    return id;
  }

  test(
    'a weak score and a price by themselves cannot establish the topic',
    () async {
      const text = '上次在南城给儿童配眼镜总共收了多少？';
      final wrong = await add('西郊店的落地镜修框只收 80 元。');
      final right = await add('南城的孩子配镜花费210元。');
      final literal = await add('下次查查$text');
      await book.repository.waitForSearchIndex();
      for (final range in [null, day]) {
        final q = SearchQuery(text: text, from: range, to: range);
        final page = await book.searchPage(q, embedder: vectors, limit: 1);
        expect(page.entries.single.id, literal);
        expect(page.knownTotal, 2);
        final last = await book.searchPage(q, after: page.next!, limit: 1);
        expect(last.entries.single.id, right);
        expect(last.next, isNull);
      }
      final related = await book.searchPage(
        SearchQuery(text: text, matchMode: SearchMatchMode.related),
        embedder: vectors,
      );
      expect(related.entries.map((hit) => hit.id), contains(wrong));
    },
  );

  test(
    'known aliases, short questions, and strong paraphrases still work',
    () async {
      final fruit = await add('菜场西红柿单价6块一斤。');
      final clinic = await add('牙医改在周三下午两点钟。');
      final strong = await add(
        '夜里开锁有一笔出勤费，另算50元。',
        embedder: const _AtScore(.74),
      );
      final general = await add('在工作台第三层，找不到就拉开抽屉。');
      await book.repository.waitForSearchIndex();
      for (final (q, id) in [
        ('周末买的那袋番茄一斤多少钱？', fruit),
        ('看牙约的是几点？', clinic),
        ('晚上找师傅来家里修门要另外付多少钱？', strong),
        ('储物间备用配件放哪里了？', general),
      ]) {
        final results = await book.searchPage(
          SearchQuery(text: q),
          embedder: vectors,
        );
        expect(results.entries.map((e) => e.id), contains(id), reason: q);
      }
    },
  );
}
