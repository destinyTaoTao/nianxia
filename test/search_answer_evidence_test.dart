import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:nianxia/app/notebook.dart';
import 'package:nianxia/domain/ports.dart';
import 'package:nianxia/domain/search_answer_evidence.dart';
import 'package:nianxia/domain/search_page.dart';

class _EqualVectors implements Embedder {
  @override
  Future<List<double>> embed(String text, {required bool query}) async => [
    1,
    0,
  ];
}

void main() {
  late Directory home;
  late Notebook book;
  final vectors = _EqualVectors();
  final date = DateTime.utc(2026, 5, 16, 13);
  late DateTime now;

  setUp(() async {
    home = await Directory.systemTemp.createTemp('nx-answer-evidence-');
    now = date;
    book = await Notebook.open(home, clock: () => now, deferMaintenance: true);
  });

  tearDown(() async {
    await book.close();
    await home.delete(recursive: true);
  });

  Future<String> add(String body) async {
    final record = await book.saveText(body);
    expect(await book.index(record.id, vectors), isTrue);
    return record.id;
  }

  test('duration question keeps the note with a value in ordinary and dated search', () async {
    final withDuration = await add('窗纱都换新，胶晾二十五分钟。');
    await add('只换厨房纱窗，第三块样板留下，窗框没坏。');
    await book.repository.waitForSearchIndex();
    for (final day in [null, date]) {
      final page = await book.searchPage(
        SearchQuery(text: '换纱窗的胶晾了多久', from: day, to: day),
        limit: 1,
        embedder: vectors,
      );
      expect(page.entries.map((hit) => hit.id), [withDuration]);
      expect(page.knownTotal, 1);
      expect(page.next, isNull);
      expect(page.entries.single.kind, MatchKind.semantic);
      expect(page.entries.single.snippet, contains('二十五分钟'));
    }
  });

  test('a per-group allocation is not a reported total', () async {
    final grouping = await add('材料只够试做，准备每组发一个纸盒。');
    await book.repository.waitForSearchIndex();
    const query = '活动结束一共发出去几个';
    final standard = await book.searchPage(
      SearchQuery(text: query),
      embedder: vectors,
    );
    expect(standard.entries, isEmpty);
    expect(standard.knownTotal, 0);
    final related = await book.searchPage(
      SearchQuery(text: query, matchMode: SearchMatchMode.related),
      embedder: vectors,
    );
    expect(related.entries.single.id, grouping);
  });

  test('literal keywords and an explicit free price stay visible', () async {
    final free = await add('会场领纸只要报名，免费。');
    const query = '报名展览多少钱';
    final literal = await add('$query，回头核对一下');
    await book.repository.waitForSearchIndex();
    final semantic = await book.searchPage(
      SearchQuery(text: query),
      embedder: vectors,
    );
    expect(semantic.entries.map((hit) => hit.id), [literal, free]);
    expect(semantic.entries.first.kind, MatchKind.keyword);
    final keywordOnly = await book.searchPage(SearchQuery(text: query));
    expect(keywordOnly.entries.single.id, literal);
  });

  test(
    'common shorthand and list questions keep their semantic answers',
    () async {
      final list = await add('备份前先断网，核对文件后再覆盖。');
      final call = await add('铁路人工客服拨打12306，然后按0转人工。');
      final price = await add('早餐那摊豆浆三块五，油条两块。');
      await book.repository.waitForSearchIndex();
      for (final (question, target) in [
        ('备份时有哪几点注意事项', list),
        ('铁路人工客服电话号码是多少', call),
        ('早餐摊的豆浆多少钱', price),
      ]) {
        final page = await book.searchPage(
          SearchQuery(text: question),
          embedder: vectors,
        );
        expect(
          page.entries.map((hit) => hit.id),
          contains(target),
          reason: question,
        );
      }
    },
  );

  test('labels followed by long blank regions do not supply a value', () {
    final spaces = ' ' * 99000;
    expect(SearchAnswerEvidence.totalCount.hasValue('合计$spaces 待定'), isFalse);
  });

  test(
    'explicit payment and price changes can omit the currency unit',
    () async {
      final first = await add('场地方说搬器材上门另付六十，运费另算。');
      final later = await add('场地押金涨到二十二，旧单据照原价退。');
      await book.repository.waitForSearchIndex();
      for (final (query, id) in [
        ('搬器材上门那笔是几块钱', first),
        ('场地最新押金要多少钱', later),
      ]) {
        final result = await book.searchPage(
          SearchQuery(text: query),
          embedder: vectors,
        );
        expect(
          result.entries.map((hit) => hit.id),
          contains(id),
          reason: query,
        );
      }
    },
  );

  test(
    'a fully rejected batch does not hide later pages with answers',
    () async {
      final older = await add('前次换纱窗，等胶干用了十五分钟。');
      now = now.add(const Duration(minutes: 1));
      final newer = await add('后次换纱窗，等胶干用了二十分钟。');
      for (var i = 0; i < 64; i++) {
        now = now.add(const Duration(minutes: 1));
        await add('换纱窗施工记录，窗框保留，进度编号 $i。');
      }
      await book.repository.waitForSearchIndex();
      final query = SearchQuery(text: '换纱窗的胶晾了多久');
      final first = await book.searchPage(query, limit: 1, embedder: vectors);
      expect(first.knownTotal, 2);
      expect(first.entries.single.id, newer);
      expect(first.next, isNotNull);
      final second = await book.searchPage(query, after: first.next, limit: 1);
      expect(second.knownTotal, 2);
      expect(second.entries.single.id, older);
      expect(second.next, isNull);
    },
  );
}
