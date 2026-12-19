import 'package:flutter_test/flutter_test.dart';
import 'package:nianxia/domain/search_semantic_evidence.dart';

void main() {
  test('refundable charge and advance are distinct from rent or balance', () {
    for (final (question, covered, other) in [
      ('租那套画具押金多少？', '画具交了 120 块押金，租金要等退的时候结。', '画具租金 120 块，押金退的时候再算。'),
      ('租那套画具租金多少钱？', '画具日租 35 元，押金归还后走原渠道退。', '租画具押金是 500 元，最后再算租金。'),
      ('借滑板要交多少押金', '滑板抵押两百，收回检查后押金会退。头盔要另记。', '借滑板日租五十，押金明天再问。'),
      ('定制桌布收了多少订金？', '桌布预付款收了九十，尾款取货再付。', '桌布尾款 90 元。之前的订金记不清了。'),
      ('毕业照相册尾款多少', '相册上回定金 80 元，今天付了 150 元尾款。', '拍照相册定金八十元，尾款下周才知道。'),
      ('租脚架要交多少保证金', '脚架交了三百保证金，归还时会退。灯也做了登记。', '脚架租金三百，保证金要单独算。'),
      ('租用帐篷押金是多少', '押金和租金各是五十，帐篷当晚要还。', '压了一百是炉具的押金，帐篷只登记。'),
    ]) {
      final filter = semanticEvidenceFor(question);
      expect(
        filter?.call(covered, .82),
        isTrue,
        reason: '$question — $covered',
      );
      expect(filter?.call(other, .82), isFalse, reason: '$question — $other');
    }
  });

  test('an unrelated free item or another deposit does not settle the requested amount', () {
    for (final (q, body) in [
      ('借汽油灯押金是多少？', '汽油灯租金二十元，营地免运费。押金要单独问。'),
      ('借汽油灯押金是多少？', '汽油灯可免费用，押金还没有定。'),
      ('汽油灯押金多少钱？', '玻璃灯免押金，汽油灯下次再问。'),
      ('汽油灯租金多少？', '汽油灯免押金，灯芯套装免费送。'),
      ('机器尾款是多少？', '机器订金 8,000 元，包安装，免费配送。尾款下次谈。'),
      ('帐篷押金是几块钱？', '脚垫押金 50，帐篷押金我没记。'),
    ]) {
      expect(
        semanticEvidenceFor(q)?.call(body, .86),
        isFalse,
        reason: '$q — $body',
      );
    }
  });

  test('do not reject shared and omitted labels, currency-free shorthand or a zero deposit', () {
    for (final (q, source) in [
      ('棋盘借用押金要多少钱', '棋盘不用交押金。借用一天要二十元。'),
      ('骑马头盔租金多少', '骑马头盔一天三十，保证金两百。'),
      ('练琴室押金是多少钱', '练琴室给了两百，等还钥匙就退。'),
      ('影棚租金多少', '影棚：300 元。押金还没退。'),
      ('订凉席定金多少钱', '定金 50，剩下的到货再交。'),
      ('做书套尾款是多少', '做书套预付三十。另外还要给 50。'),
      ('录音棚的押金多少', '录音棚日租四百，押金同价。'),
      ('滑雪板押金几块钱', '租金是 60。押金是 300。'),
    ]) {
      expect(
        semanticEvidenceFor(q)?.call(source, .85),
        isTrue,
        reason: '$q — $source',
      );
    }
  });
}
