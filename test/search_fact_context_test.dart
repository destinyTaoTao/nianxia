import 'dart:io';
import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:nianxia/app/notebook.dart';
import 'package:nianxia/domain/ports.dart';
import 'package:nianxia/domain/search_fact_context.dart';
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
    'a shared heating verb needs the subject in both search paths',
    () async {
      const text = '那批粗陶碗最后烧到多少度';
      final expected = await add('碗沿上有气泡，烧到了 1150℃，开窑看看。');
      final wrong = await add('热水器直接烧到 65 度，有人用水时才开。');
      final exact = await add('查一下$text。');
      await book.repository.waitForSearchIndex();
      for (final range in [null, day]) {
        final result = await book.searchPage(
          SearchQuery(text: text, from: range, to: range),
          embedder: vectors,
        );
        expect(result.entries.map((entry) => entry.id), [exact, expected]);
        expect(result.knownTotal, 2);
      }
      final related = await book.searchPage(
        SearchQuery(text: text, matchMode: SearchMatchMode.related),
        embedder: vectors,
      );
      expect(related.entries.map((entry) => entry.id), contains(wrong));
    },
  );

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

  test('shared measures and payment language do not identify a weak match', () {
    for (final (q, bad, good) in [
      ('工厂水位下去时，记录仪隔几秒测一回？', '玻璃针孔仪第二轮记录，曝光降到37毫秒，回来再看。', '工厂水位下降时设成12秒。'),
      ('书房百叶帘换掉拉绳连件加人工花多少钱？', '花剪换新，估人工三十二块。', '书房那扇窗帘换拉绳，配件加人工80元。'),
      (
        '江亭针织外套开线的地方补好付了四十二块八吗？',
        '柜子膨胀的地方刨掉一点，小票写三十四点八。',
        '江亭那件外套拿回来了，微信付42.8。',
      ),
      ('啄木厂的棕色棉布标签一卷12块5？', '北岸材料店报价，青灰色布纹窗纸29元一卷。', '啄木厂做的那批标签卷，12.5元。'),
      ('什么时候打开工业传感器才能提前几分钟预热', '我出门的时候再等五分钟。', '传感器上电提前3分钟。'),
    ]) {
      final context = SearchFactContext.forQuery(q, asksValue: true)!;
      expect(context.permits(bad, .61), isFalse, reason: q);
      expect(context.permits(good, .61), isTrue, reason: q);
      expect(context.permits(bad, .78), isTrue, reason: q);
    }
    final ai = SearchFactContext.forQuery('上次讨论人工智能课程报销多少？', asksValue: true)!;
    expect(ai.permits('人工智能培训，报账280元。', .61), isTrue);
  });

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
