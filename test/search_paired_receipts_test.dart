import 'package:flutter_test/flutter_test.dart';
import 'package:nianxia/domain/search_semantic_evidence.dart';

void main() {
  void check(String q, String body, bool expected) {
    expect(
      semanticEvidenceFor(q)?.call(body, .92) ?? true,
      expected,
      reason: '$q → $body',
    );
  }

  for (final (paid, other, body) in [
    ('黑色机身', '银色机身', '银色和黑色两台相机都换过电池。收据写着“黑机 电池 85”。'),
    ('右边机柜', '左边机柜', '左边和右边的机柜都修完了。小票写着“右边 35”。'),
    ('门厅矮柜', '卧室书架', '门厅矮柜和卧室书架都重新抛光了。小票最下面一行是门厅矮柜抛光 70 元。'),
    ('手提琴盒', '电吉他包', '手提琴盒和电吉他包都修好了。付了 62 元，项目名称写的是手提琴盒修理。'),
    ('洗衣机', '烘干机', '洗衣机和烘干机都送去检修了。付款 120 元，备注是洗衣机检修。'),
    ('照相机', '平板电脑', '照相机和平板电脑都维修了。收据：照相机 120。两件都收进了柜子。'),
    ('打印机', '扫描仪', '打印机和扫描仪都拆开保养。商品明细写着打印机保养，付了80元。'),
    ('儿童车', '购物车', '儿童车和购物车都换过轮子。对账时付了48元，这笔对应的是儿童车。'),
  ]) {
    test('explicit receipt distinguishes $paid and $other', () {
      for (final ending in [
        '修理花多少钱？',
        '维修，工钱给了多少？',
        '维修，当时交了多少？',
        '维修，价格记的是多少？',
      ]) {
        check('$paid$ending', body, true);
        check('$other$ending', body, false);
      }
    });
  }
  test(
    'common shop terms for the same article stay linked to the billed item',
    () {
      for (final (paid, other, body) in [
        ('除湿机', '冷气机', '抽湿机和空调都做了保养。收据写的是除湿器保养 75 元。'),
        ('太阳镜', '老花镜', '墨镜和老花眼镜都送修了。收费单上写着太阳镜修理 40 元。'),
        ('单簧管', '长笛', '黑管和长笛都换过垫子。小票上写了单簧管维修 120 元。'),
        ('笔记本电脑', '台式电脑', '笔电和台式机都拿去维修。转账 85，付款备注是笔记本清灰。'),
        ('打印机', '文档扫描仪', '家里的彩喷和书桌上的扫描器都做了保养。商品明细写的是打印机保养，收了65元。'),
      ]) {
        check('$paid维修多少钱？', body, true);
        check('$other维修多少钱？', body, false);
      }
    },
  );

  test('a shared part alone cannot identify which item was invoiced', () {
    const body = '床头柜和写字台的抽屉都整修过。收据：床头柜 整修 65。都收进了卧室。';
    check('床边小柜修抽屉收了多少？', body, true);
    check('那张写字台修抽屉收了多少？', body, false);
    check('抽屉修了多少钱？', body, true);
    const other = '路由器和网络硬盘的电源线都修了。明细上写路由器检修 40 元。';
    check('家里那台网关修电源线多少钱？', other, true);
    check('网络硬盘电源线多少钱？', other, false);
  });

  test('no single receipt owner for shared, corrected, multiple and unknown charges', () {
    for (final body in [
      '银色和黑色两台相机都修过。小票写着“黑机 35，银机 40”。',
      '银色和黑色两台相机都修过。小票写黑机35元，后来改成银色的了。',
      '银色和黑色两台相机都修过。小票写着相机 35 元。',
      '银色和黑色两台相机都修过。小票写着黑机 35 元，两台都收一样的价钱。',
      '银色机身是型号，平时我也叫它黑机。维修收35元。',
      '黑色相机和银色镜头一起修理，付了70元，小票背面是取件日期。',
      '银色机身和黑色机身都修过。小票写着黑机 35 元，两台实付一样。',
    ]) {
      check('银色机身修理花多少钱？', body, true);
    }
    check('两台相机一共收多少？', '银色和黑色两台相机都修过。小票写黑机 35 元。', false);
    check('两台相机一共收多少？', '银色和黑色两台相机都修过。小票写两台合计 90 元。', true);
  });
}
