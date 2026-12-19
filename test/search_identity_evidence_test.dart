import 'dart:io';
import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:nianxia/app/notebook.dart';
import 'package:nianxia/domain/ports.dart';
import 'package:nianxia/domain/search_page.dart';
import 'package:nianxia/domain/search_semantic_evidence.dart';

class _Vectors implements Embedder {
  const _Vectors(this.score);
  final double score;
  @override
  Future<List<double>> embed(String text, {required bool query}) async =>
      query ? [1, 0] : [score, math.sqrt(1 - score * score)];
}

void main() {
  test('explicit variants conflict even outside price questions', () {
    for (final (q, correct, conflict) in [
      ('r560pro 随身机旋钮是哪笔费用', '修了 R-560 Pro 的音量钮。', 'R-560 Plus 换了新旋钮。'),
      ('a77 mini 的电池收到哪了', 'Ａ７７　Ｍｉｎｉ 电池放左侧。', 'Ａ７７－Ｐｒｏ 放在桌上抽屉里。'),
      ('t8 mk 2 独脚架有什么问题', 'T-8 二代卡扣松动。', 'T-8 III 脚架的螺丝生锈。'),
      ('b19 plus 按键是哪个人换的', 'B19 Plus 是张师傅换的。', 'B19 lite 换键，王师傅接的单。'),
      ('那本《星辰归处》是谁翻译的', '借的《星辰归处》译者是张老师。', '《春暖花开》由何老师翻译。'),
      ('《math 101》作者是谁', '《ＭＡＴＨ　１０１》是刘老师的新书。', '报名了《英语对话》。'),
    ]) {
      final filter = semanticEvidenceFor(q);
      expect(filter?.call(conflict, .91), isFalse, reason: q);
      expect(filter?.call(correct, .68), isTrue, reason: correct);
    }
  });

  test('an abbreviation, a shared part or an explicit comparison stays discoverable', () {
    for (final (q, body) in [
      ('返程乘坐哪一列车？', '返程票买的高铁直达。'),
      ('座位还剩多少？', '剧场票只剩下3张了。'),
      ('x10 mk ii 存储卡放在哪？', 'X-10 二代的卡就在相机包里。'),
      ('x10 pro 维修记录', 'X-10 电池故障。'),
      ('x10 系列维修记录', 'X10 Pro 坏了。'),
      ('x10 pro 续航怎么样', 'Pro 版续航还行。'),
      ('x10 pro 维修记录', 'X10 Plus 没送修，后来改成 X10 Pro。'),
      ('x10 pro 跟其他版本有什么区别', 'X10 Plus 的内存翻倍。'),
      ('x10 pro 备用充电头', 'X10 Plus 的也能给全系通用。'),
      ('《好天气》作者是谁', '写这本书的是王老师。'),
      ('《好天气》作者是谁', '《好天气与小猫》是新书。'),
      ('《好天气》作者是谁', '《晴日记》又名好天气，作者是王老师。'),
      ('《晴日记》和《好天气》哪个更早', '书架上那本《好天气》是初版。'),
      ('《红楼梦》借到了吗', '红楼梦拿到了，旁边还有《边城》。'),
    ]) {
      expect(
        semanticEvidenceFor(q)?.call(body, .84) ?? true,
        isTrue,
        reason: q,
      );
    }
  });

  test('a distinct requested unit is not satisfied by an arbitrary number', () {
    for (final (q, right, wrong) in [
      ('做果干温度选多少℃', '烘干设为55度。', '分两层，每轮18分钟。'),
      ('花盆打算换多大口径', '买盆口18公分的。', '浇花每次30毫升。'),
      ('表格里从第几列读金额', '取 B 列。', '每页读取15行。'),
      ('取件通知里那趟车座位号是多少', '二等座07车厢5A。', '开车是7点半，一号站台。'),
      ('自习室测到多少分贝', '读数约42 dB。', '早上8点刚开门。'),
    ]) {
      final filter = semanticEvidenceFor(q);
      expect(filter?.call(wrong, .76), isFalse, reason: q);
      expect(filter?.call(right, .72), isTrue, reason: right);
    }
  });

  test('a stronger score for the other variant cannot displace the right recording', () async {
    final dir = await Directory.systemTemp.createTemp('nx-variants-');
    final book = await Notebook.open(dir, deferMaintenance: true);
    try {
      Future<String> add(String note, double score) async {
        final id = (await book.saveText(note)).id;
        expect(await book.index(id, _Vectors(score)), isTrue);
        return id;
      }

      final yes = await add('R-560 Pro 的旋钮已经修过了，小票在桌上。', .64);
      final other = await add('R560 Plus 换旋钮，收了60元。', .73);
      await book.repository.waitForSearchIndex();
      const text = 'Ｒ５６０Ｐｒｏ 修旋钮是哪笔费用？';
      Future<List<String>> find(SearchQuery query) async =>
          (await book.searchPage(
            query,
            embedder: const _Vectors(.7),
          )).entries.map((hit) => hit.id).toList();
      expect(await find(SearchQuery(text: text)), [yes]);
      expect(
        await find(SearchQuery(text: text, matchMode: SearchMatchMode.related)),
        [other, yes],
      );
      expect((await find(SearchQuery(text: 'R560 Plus'))).first, other);
    } finally {
      await book.close();
      await dir.delete(recursive: true);
    }
  });
}
