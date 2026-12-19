import 'package:flutter_test/flutter_test.dart';
import 'package:nianxia/domain/search_semantic_evidence.dart';

void main() {
  test(
    'amounts marked for parts, travel and labour cannot pay for one another',
    () {
      for (final (q, yes, no) in [
        ('滨江的露营车一天租金要多少钱？', '露营车日租60，保证金压了两百。', '滨江借露营车，保证金压了两百。日租等选好车型再定。'),
        ('木门换锁芯的人工费有多少', '换锁芯工钱是60，材料费另算。', '木门上门费四十块，换锁芯的零件缺货，人工还没开单。'),
        ('修纱窗上门费是多少？', '纱窗师傅说不用收上门费。', '纱窗的材料费五十元，送到门口。上门费后算。'),
        ('修相机的配件费多少钱', '相机收据上写了配件费一百二十元。', '修相机开单是120元人工费，镜片缺货。'),
        ('做衣架工钱多少', '做衣架收80元工费，包送。', '做衣架先付材料费38块，工钱未定。'),
        ('装水管材料费要多少？', '装水管的材料费是九十，定位后再去买。', '装水管收了90元上门费，管子钱还在比价。'),
        ('台灯的运费多少钱？', '台灯收据里写了邮费是15元。', '台灯修理人工费是15元，回寄到付。'),
      ]) {
        final filter = semanticEvidenceFor(q);
        expect(filter?.call(no, .9), isFalse, reason: '$q — $no');
        expect(filter?.call(yes, .8), isTrue, reason: '$q — $yes');
      }
    },
  );

  test(
    'keep the same charge, combined bills, split payments and exemptions',
    () {
      for (final (q, yes) in [
        ('装窗帘工钱多少', '装窗帘先付订金 100，尾款 60。'),
        ('装窗帘工钱多少', '装窗帘人工费和材料费合计200，不拆。'),
        ('装窗帘工钱多少', '窗帘材料费两百，工钱免了。'),
        ('装窗帘人工费多少', '窗帘师傅说人工钱 120，来回跑了三趟。'),
        ('水槽工钱多少', '水槽材料费六十，另收三十。'),
        ('修电扇上门费多少', '上门费三十，工费十二。'),
        ('买琴凳的运费多少钱', '琴凳免运费，指定款限购。'),
        ('鸡蛋托的运费多少', '鸡蛋托的邮费不用付。'),
        ('换台面给多少定金', '台面的材料费定金先付 300 元。'),
        ('钢琴房押金多少', '钢琴房保证金压了五百，其他费用另收。'),
        ('修改衣服工费是多少', '改衣摊上说来改不用钱。'),
        ('手工课材料费多少', '上次交了二十五，收据还在。'),
      ]) {
        expect(
          semanticEvidenceFor(q)?.call(yes, .83),
          isTrue,
          reason: '$q — $yes',
        );
      }
    },
  );

  test('a repeated unit is not stronger than a different product on the next stall', () {
    for (final (q, wrong, yes) in [
      ('边上那摊小荔枝多少钱一斤？', '菜场买杨梅，摊上写着二十二一斤，讲到二十拿下。旁边的荔枝个头小。', '今天小荔枝每斤二十二，杨梅没买。'),
      ('市场紫薯多少钱一公斤', '市场地瓜八元一公斤，旁边的紫薯等补货。', '紫薯八元一公斤，市场人很多。'),
      ('那家铺子的鸭脖每斤卖多少钱', '卤味铺的鸡爪每斤收二十，隔壁鸭脖卖完了。', '那家铺子鸭脖一斤二十。'),
    ]) {
      final filter = semanticEvidenceFor(q);
      expect(filter?.call(wrong, .88), isFalse, reason: q);
      expect(filter?.call(yes, .8), isTrue, reason: yes);
    }
  });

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
      ('骑车租金多少钱', '取车时出车费三十元，租金按归还时间另算。'),
      ('借手表押金多少钱', '手表邮费二十元，押金还没问。'),
      ('租相机运费多少钱', '出租相机押金是500元，回头安排快递。'),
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
      ('修钟表工费多少钱', '修理费是50元，已经付掉。'),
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
