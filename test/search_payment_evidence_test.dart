import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:nianxia/app/notebook.dart';
import 'package:nianxia/domain/ports.dart';
import 'package:nianxia/domain/search_page.dart';
import 'package:nianxia/domain/search_semantic_evidence.dart';
import 'package:nianxia/domain/search_payment_evidence.dart';

class _ConstantVector implements Embedder {
  @override
  Future<List<double>> embed(String text, {required bool query}) async => [
    1,
    0,
  ];
}

void main() {
  test('a hidden fee is not identified by a summary label', () {
    final filter = semanticEvidenceFor('上月寄异地合同，快递保价单独花了几块？')!;
    expect(
      filter(
        '上个月快递费用，异地寄合同 17 元，同城寄样品 11 元，代买纸箱 5 元。发件时勾了保价，手机上的订单摘要没展开保价的那一栏。',
        .91,
      ),
      isFalse,
    );
    expect(filter('异地合同寄件 17 元，纸箱 5 元。保价那一栏单列 3 元。', .81), isTrue);
    expect(filter('明细上只有 6 元。摘要：合同快递保价。', .82), isTrue);
  });

  test('item counts and rotational speed cannot pay a bill', () {
    for (final (q, wrong, right) in [
      ('垫屏幕的塑料板花了多少？', '切下三块塑料板垫着屏幕。', '切下三块塑料板，收了十块。'),
      ('抛光机买成多少钱？', '抛光机的转速一万转每分钟。', '抛光机到手价一千。'),
      ('电钻卖多少钱？', '电钻转速标的是 8000 转/分。', '电钻花了 150，能开到 2000 转/分。'),
      ('车位最后付的押金多少钱？', '临时车位租一天 30 元。', '临时车位租一天 30 元，押 100。'),
      ('单算那次上色花了多少？', '除锈和上色打包收费 260。', '打包收 260，单子上色 180，除锈 80。'),
    ]) {
      final pay = SearchPaymentEvidence.forQuery(q);
      expect(pay?.permits(wrong), isFalse, reason: q);
      expect(pay?.permits(right), isTrue, reason: q);
    }
    final pay = SearchPaymentEvidence.forQuery('那笔订金最后付了多少？')!;
    expect(pay.permits('两千转给店主当订金。'), isTrue);
  });

  test('another product does not inherit a tagged unit price', () {
    for (final (q, noPrice, answer) in [
      ('小超市试吃的玉米片一盒多少钱？', '小超市红薯干，16元一袋。玉米片只拿了试吃装。', '小超市玉米片定价16元一盒。'),
      ('樱桃挞一盒多少钱？', '新出的芝麻卷二十元一袋。樱桃挞换了盒子。', '樱桃挞，每盒二十元。'),
      ('大卷胶带一米多少？', '图文店拿了绒布一米 35 元。大卷胶带试了下粘性。', '35 元一米。商品名称是大卷胶带。'),
      ('陶瓷花盆标价68吧？', '左边的树脂花盆标价68，右边陶瓷花盆有裂痕。', '标签标了 68，品名写陶瓷花盆。'),
      ('白色灯罩多少钱？', '蓝灯带每米28元。白色灯罩还没拆封。', '灯带每米28元。白色灯罩每个 45 元。'),
      ('洗衣液多少钱一瓶？', '洗发水一瓶35元。洗衣液只有袋装。', '手洗液 35 元一袋，洗衣液与它同价。'),
      ('抛光的费用多少？', '打蜡每次六十。抛光需要预约。', '每次六十。事项：车门抛光。'),
    ]) {
      final filter = semanticEvidenceFor(q);
      expect(filter?.call(noPrice, .92), isFalse, reason: q);
      expect(filter?.call(answer, .83), isTrue, reason: q);
    }
  });

  test('a shared noun and receipt fields cannot move the payment', () {
    for (final (q, answer) in [
      ('进门左手边鞋柜的抽屉导轨更换花了多少？', '入户左边的鞋柜刚把抽屉滑轨换好，付了 85 元。临走前也量了下右边鞋柜的抽屉尺寸。'),
      ('小超市试吃的玉米片一盒多少钱？', '小超市的小吃，16元一盒。品名写的玉米片。'),
      ('换进水软管花了多少？', '水暖柜台\n￥75\n事项：进水软管更换。'),
      ('棕色包带一米多少？', '收了 19 元一米，买的是棕色包带。'),
      ('红花茶每罐多少钱？', '红花茶购入一罐38元。红花茶的铁罐可以回收。'),
    ]) {
      expect(semanticEvidenceFor(q)?.call(answer, .87), isTrue, reason: q);
    }
  });

  test('corners of a page and fractions of a yuan are different', () {
    final price = SearchPaymentEvidence.forQuery('展牌的价格是多少？')!;
    for (final note in ['展牌留一角印号码。', '纸板缺了一角。', '折起一角，明天再看。']) {
      expect(price.permits(note), isFalse, reason: note);
    }
    for (final note in ['展牌每张一角。', '还收了一角钱。', '展牌 ¥0.1。', '一角，邮费不算。']) {
      expect(price.permits(note), isTrue, reason: note);
    }
  });

  test('a proposed price per unit still needs a monetary clue', () {
    for (final (q, noPrice, answer) in [
      ('那块防滑毡垫是268元一份吗？', '折扇展架的蓝纸标签留在工位。', '防滑毡垫每份定价 250 元。'),
      ('零售的芋圆是九块钱一碗吗？', '芋圆装了两碗，送到办公室。', '芋圆大碗九块，带汤。'),
      ('上门测量要付80元每次吗', '上门测量安排在星期四下午。', '上门测量只收了六十块。'),
      ('线缆标价是七块五一米吗？', '线缆手头有五米，暂时够用。', '线缆 7.5/米。'),
      ('黑糖粉多少一斤？', '黑糖粉分装成两袋。', '黑糖粉一斤十八。'),
      ('密封条一米多少？', '密封条只剩半米了。', '密封条按米卖，六元。'),
      ('贴纸标价28吧？', '贴纸是 A4 大小的。', '贴纸原价三十。'),
    ]) {
      final filter = semanticEvidenceFor(q);
      expect(filter?.call(noPrice, .89), isFalse, reason: q);
      expect(filter?.call(answer, .81), isTrue, reason: q);
    }
    for (final other in [
      '面团的用盐量每份多少？',
      '牛奶每盒多少？',
      '调料包每袋多少？',
      '补课一小时多少？',
      '铜线重量每米多少？',
      '每米多少毫米？',
      '烘焙纸每盒多少张？',
      '黄豆一斤多少克？',
      '那两块木板能用吗？',
      '点心一份几块？',
      '要在 400 元以内选哪一款？',
      '一天多少次测量？',
      '甜品十五元一份，门店几点关门？',
    ]) {
      expect(SearchPaymentEvidence.forQuery(other), isNull, reason: other);
    }
  });

  test('a quoted price without a purchase cannot confirm money spent', () {
    final paid = SearchPaymentEvidence.forQuery('换车座花了多少钱？')!;
    expect(paid.permits('换车座报价八十，考虑之后没下单。'), isFalse);
    expect(paid.permits('换车座报价八十，当时没下单。后来付了六十。'), isTrue);
    expect(paid.permits('换车座报价八十。'), isTrue);
    expect(
      SearchPaymentEvidence.forQuery('换车座要花多少钱？')!.permits('报价八十，还在考虑。'),
      isTrue,
    );
  });

  test('monetary nouns keep their meaning after 多少', () {
    for (final (question, wrong, right) in [
      ('装修贷款还欠多少本金？', '装修贷款降到年息 3.5%。', '装修贷的本金还欠六万。'),
      ('借款还有多少本金没还？', '借款的利率还在谈。', '借款拖着三千。'),
      ('社团还有多少本钱？', '社团刚成立。', '社团还有本钱四百。'),
      ('店里发多少奖金？', '店里月薪4200。', '店里奖金发了五百。'),
      ('销售员季度奖是多少？', '销售员年薪12万。', '季度奖 850 元。'),
      ('司机的全勤奖有多少？', '司机日薪二百五。', '每月全勤奖两百元。'),
      ('学贷利率谈到多少了？', '学贷有两万尾款。', '学贷现在是年化 2.1%。'),
      ('存款利率降到多少？', '这笔存款还剩 8000。', '存款最新年利率1.8%。'),
    ]) {
      final evidence = semanticEvidenceFor(question);
      expect(evidence?.call(wrong, .82), isFalse, reason: question);
      expect(evidence?.call(right, .82), isTrue, reason: right);
    }
    const book = '这批订了多少本金融教材？';
    expect(SearchPaymentEvidence.forQuery(book), isNull);
    expect(semanticEvidenceFor(book)?.call('这批有七本。', .9), isTrue);
  });

  test('keep price stages, waivers and quantities with their own item', () {
    for (final (question, wrong, right) in [
      ('窗框的木料费要付多少？', '窗框要付三百工钱。', '木料费两百。'),
      ('跑鞋原价多少？', '跑鞋折后价三百。', '跑鞋吊牌价600，折后300。'),
      ('试戴手表时开价多少钱？', '约在上午九时三十。', '试戴时八百。'),
      ('师傅的工钱多少钱？', '工时 95，先排到下周。', '工时费 95。'),
      ('维修的工钱多少钱？', '拆机耗时 35。', '拆机工时 80 元。'),
      ('换链条要多少钱？', '换链条用时 45。', '换链条用时 40，工费60。'),
      ('冬天检修多少钱？', '当时在外地，车子计时 12。', '当时收了 120。'),
      ('手表的原价是多少钱？', '手表打完折 450，标签丢了。', '手表当时八百。'),
      ('相机折后价是多少？', '相机原价 6000。', '相机打完折 4800。'),
      ('写字台实际成交价是多少？', '写字台标价一千二，还要考虑。', '标价1500，成交价1200。'),
      ('配套耳机卖多少钱？', '播放器免费，耳机要单买。', '播放器免费，耳机另收三十。'),
      ('快递盒收费多少？', '打包免费，快递盒单收。', '快递盒免费，泡沫另算。'),
      ('老楼装修花了多少钱？', '老楼装修涉及百来户。', '老楼装修大概五六万。'),
      ('铺子一个月多少租金？', '铺子就六平，门口是停车场。', '铺子九平，月租一千。'),
      ('充电宝买成多少钱？', '充电宝容量一万毫安时。', '一万毫安时的充电宝花了85元。'),
      ('小风扇多少钱？', '小风扇 20 瓦。', '20瓦的小风扇，柜台卖 58。'),
    ]) {
      final price = SearchPaymentEvidence.forQuery(question);
      expect(price?.permits(wrong), isFalse, reason: question);
      expect(price?.permits(right), isTrue, reason: right);
    }
  });

  test('digits in the repeated topic are not an unlabelled price', () {
    for (final (q, body, valid) in [
      ('二手音箱原价多少？', '那对二手音箱放到前台。', '二手音箱原价550。'),
      ('百花园的车票收多少钱？', '百花园那班车改线了。', '百花园 35，单程。'),
      ('三元桥附近午饭要花多少钱？', '三元桥附近有个新饭馆。', '三元桥午饭30元。'),
      ('八角亭的维修要多少钱？', '八角亭需要重新上漆。', '刷八角亭预估五千。'),
      ('六和塔的门票多少元？', '六和塔周末不开放。', '六和塔门票六元。'),
      ('四季青的拿货价多少钱？', '去四季青得提前讲。', '四季青报价八十起。'),
      ('同事借款的本金是多少？', '同事只还了利息，约好年息 2.5%。', '同事借款本金一万。'),
    ]) {
      final evidence = SearchPaymentEvidence.forQuery(q);
      expect(evidence?.permits(body), isFalse, reason: q);
      expect(evidence?.permits(valid), isTrue, reason: valid);
    }
    for (final (q, body) in [
      ('公交车票三块钱吗？', '车票三块钱一张。'),
      ('拿货多少钱？', '标的是三块五。'),
      ('洗车多少钱？', '收三十，会员半价。'),
      ('三元桥修理店的补胎多少钱？', '补胎一辆三元钱。'),
      ('笔多少钱？', '三块五所以我就买了。'),
      ('补卡费收多少？', '收了十块所以留了发票。'),
      ('这碗面多少钱？', '十五所以还有零钱。'),
      ('七角钱吗？', '七角钱一张。'),
      ('三元钱够不够，笔多少钱？', '三元钱一支。'),
      ('五彩色卡要花多少钱？', '这款五彩色卡五块。'),
    ]) {
      expect(
        SearchPaymentEvidence.forQuery(q)?.permits(body),
        isTrue,
        reason: q,
      );
    }
  });

  test(
    'specific wage periods, bonuses and service fees need compatible evidence',
    () {
      for (final (q, body, valid) in [
        ('培训师月薪是多少？', '培训师时薪三十，周末双休。', '培训师工资 5200。'),
        ('代驾的时薪有多少？', '代驾日薪 280。', '代驾每小时工资是 25。'),
        ('项目负责人奖金有多少？', '项目负责人月薪一万。', '项目负责人年终奖一万。'),
        ('翻译的年薪有多少？', '月薪是 1.5 万，视情况上调。', '年薪十八万。'),
        ('技术员月薪是多少？', '技术员年终奖 8 千。', '月薪 1万2。'),
        ('技术员的年薪有多少？', '技术员奖金2万。', '技术员的年薪 24 万。'),
        ('大堂保安的日薪多少钱？', '大堂保安月工资4500。', '大堂保安工钱一百八。'),
        ('健身卡年费收多少？', '健身卡补卡费全免。', '健身卡会费五百。'),
        ('停车卡补办费多少？', '免收年费。', '年费两百，补卡费免了。'),
        ('找教练办卡会员费多少钱？', '教练说补办费是十块。', '教练说会员费这次 170。'),
      ]) {
        final evidence = SearchPaymentEvidence.forQuery(q);
        expect(evidence?.permits(body), isFalse, reason: q);
        expect(evidence?.permits(valid), isTrue, reason: valid);
      }
      for (final (q, body) in [
        ('老师的工资有多少？', '老师的月薪是五千。'),
        ('这份工作的月薪多少？', '时薪先给 36，转正月薪 6000。'),
        ('店里的时薪多少钱？', '日薪 200，兼职 30 元一小时。'),
        ('公司奖金有多少？', '2 万元的奖金，月薪六千。'),
        ('会费是多少？', '办卡免费。'),
        ('这份兼职日薪多少？', '谈到最后是180。'),
      ]) {
        expect(
          SearchPaymentEvidence.forQuery(q)?.permits(body),
          isTrue,
          reason: q,
        );
      }
    },
  );

  test('commercial words do not supply prices, even with Chinese numerals', () {
    for (final (query, source) in [
      ('工业品零售店收了多少？', '零售店这次只看了货。'),
      ('物流费多少', '物流公司寄回了零配件，还在等报价。'),
      ('设备零部件的均价多少钱？', '说的是零部件采购流程。'),
      ('零食柜退了多少钱？', '他们去看了新款零食柜，没说价格。'),
      ('维修点的工资是多少？', '维修点现在还在招聘。'),
      ('西区新盘的成交均价是多少？', '西区一些二手房最近没有成交。'),
      ('这批机器的总价多少万元？', '设备放在库房，尚未报价。'),
      ('营收是多少亿元？', '营业额本季度没有达标。'),
    ]) {
      expect(
        SearchPaymentEvidence.forQuery(query)?.permits(source),
        isFalse,
        reason: query,
      );
    }
    for (final (query, source) in [
      ('零食柜的价格多少？', '最后定价零元。'),
      ('这家店零售价多少？', '小店批发价 3 块，零售 8 块。'),
      ('销售员工资多少？', '试用期 7300。'),
      ('快递退款退了多少？', '运费原路全额退回。'),
      ('总价多少万元？', '合同写明一百七十万元。'),
      ('日薪多少钱？', '昨天工钱贰佰。'),
    ]) {
      expect(
        SearchPaymentEvidence.forQuery(query)?.permits(source),
        isTrue,
        reason: query,
      );
    }
  });
  test(
    'returning goods without a payment word is not necessarily a refund',
    () {
      expect(SearchPaymentEvidence.forQuery('那批样品最后退了多少？'), isNull);
    },
  );
  test('money questions need payment evidence, not counts or identifiers', () {
    for (final (query, body) in [
      ('调谐旋钮维修多少钱？', '工单号：ＡＢ‐３０１。收音机的拨轮在维修台。'),
      ('洗衣机的运费多少？', '运单 88320953，洗衣机已出库。'),
      ('补寄发票花了多少钱？', '发票号码001235。补寄一份。'),
      ('订单怎么收费？', '订单号AB-10_233，明细另寄。'),
      ('露营灯换支架花了多少钱？', '给 3 个露营灯换了支架。都能亮了。'),
      ('客栈储物柜每小时怎么收费？', '住在 503 上铺，储物柜在三楼。'),
      ('我给活动交多少报名费？', '周六上午八点半集合，十二月六日那场。'),
      ('这副钢丝网一扇多少工钱？', '304 不锈钢网，阳台换了三扇。'),
      ('竹筒的具体金额写的多少？', '收到了竹筒工坊寄过来的收据，编号 A-203。'),
      ('那块泡棉一平米多少钱？', '灰色泡棉一块板，长 2 米宽 70 cm。'),
      ('换烟道阀收了28元吗？', '烟道口 28 cm，周一换上的。'),
      ('月票押金是几块钱来着？', '月票登记在东门，号码C120。'),
      ('给猫买的冻干多少钱？', '这包写着 ２０ 克，里面还有 1 小袋干燥剂。'),
      ('换点心礼盒外面的腰封收了多少？', '昨天买了一块花生糕，装礼盒要另问。'),
      ('小区停车月租多少钱？', '车牌号 A-677，车位 32 号。'),
      ('那回花生糕多少钱？', '昨天在摊子上买了一块花生糕，还给小孩拿了一包纸巾。'),
      ('电表安装费多少？', '电表型号 Q-32，预设显示 384 度。'),
      ('园区停车每小时收多少？', '停车入口17:30以后关门。'),
      ('修拉链的费用有记下来吗？', '拉链更换长度 12.5 厘米。'),
    ]) {
      expect(
        SearchPaymentEvidence.forQuery(query)?.permits(body),
        isFalse,
        reason: query,
      );
    }
  });

  test('cash shorthand, spoken amounts and explicit zero remain visible', () {
    final price = SearchPaymentEvidence.forQuery('这个当时多少钱？')!;
    for (final body in [
      '工单 320 元。',
      '订单 240 美元。',
      '工单编号 240。维修费 90。',
      '发票号AB-391，补寄收了十元。',
      '工单 123.50 元。',
      '订单 320CNY。',
      '订单 320 CNY。',
      '材料自带，免费做。',
      '小朋友免票。',
      '费用全免。',
      '没花钱。',
      '按次算 5 分钱。',
      '这次没收钱。',
      '不要钱，活动赠品。',
      '打车叁拾伍元。',
      '四块五一碗。',
      '每件七角五分。',
      '两毛，没用券。',
      '¥ ３２．５ ／ 件',
      '按袋卖，零售六十。',
      '保险杠修好服务费：315。',
      'A6 彩页 8，A4 双面 5。',
      '第一份是二百四，退了一半。',
      '烘焙试做。\n蛋挞 17.50／个',
      '买第二套，押一百，月底退。',
      '最后报价一万五。',
      '场地涨到二十二。',
      '每份 8 一杯。',
      '一把十八，打包带回。',
      '发票 #12，实付零。',
      '折后每周收5。',
    ]) {
      expect(price.permits(body), isTrue, reason: body);
    }
    for (final query in [
      '收了多少份材料',
      '电费单显示这个月用了多少度电',
      '报名费交给谁，名单上有多少人',
      '预算300元以内的礼品先看哪一个',
      '多长时间花在整理上',
      '几个小时能到',
      '总结了几点',
      '报销需要哪张发票',
      '体验课几点开始、多少钱？',
    ]) {
      expect(SearchPaymentEvidence.forQuery(query), isNull, reason: query);
    }
  });

  test(
    'a follow-up item does not inherit the amounts from a finished list',
    () {
      for (final (question, note) in [
        ('取景器去灰多少钱？', '价单：换卡扣 20，擦镜片 58。取景器去灰要等下周再问。'),
        ('冬天那件羽绒服送去洗收多少？', '回单，羊绒衫 39，夹克 27。羽绒服也送去了，等电话。'),
        ('小店的塑料收纳盒一个多少钱？', '储物架 148，带轮子再加 50。还看了塑料收纳盒，下周到货。'),
        ('桌脚换螺丝多少钱？', '上门修换气扇花了五十五元。桌脚的螺丝也顺便看了下。'),
        ('重新印胸牌多少钱？', '打字门店 桌牌 3 个 42，易拉宝 50，胸牌只登记了人数。'),
      ]) {
        expect(
          SearchPaymentEvidence.forQuery(question)?.permits(note),
          isFalse,
          reason: question,
        );
      }
      for (final (question, note) in [
        ('羽绒服送洗多少钱？', '羽绒服 35，衬衫 18。刚取回的是羽绒服。'),
        ('木凳喷漆实际付多少？', '柜台报账 88 元，票上项目是木凳喷漆。拿回去先晾干。'),
        ('书柜补漆工钱是多少？', '补漆先付50，尾款60。备注写着书柜补漆。'),
        ('塑料盒一个多少钱？', '货架标价 148。塑料盒拿了三个，实付 27。'),
        ('酸奶多少钱？', '小面包四块，果汁7元。店里还说酸奶按果汁同价。'),
        ('手套怎么收费？', '打包价 95，最后卖了82。里面也包括手套。'),
        ('外套多少钱？', '买的两件标 90 和 45。后者是外套。'),
        ('胸牌多少钱？', '先登记了姓名。10 元，是一枚胸牌的钱。'),
        ('饺子多少钱？', '锅贴 20，饮料 8。回家才知道锅贴也叫煎饺子。'),
        ('饭盒多少钱？', '饭盒 31，水杯 27。买饭盒时还试了手感。'),
      ]) {
        expect(
          SearchPaymentEvidence.forQuery(question)?.permits(note),
          isTrue,
          reason: question,
        );
      }
    },
  );

  test('an estimate alone is not an actual payment or an itemized bill', () {
    final paid = SearchPaymentEvidence.forQuery('买窗帘实际付了多少钱？')!;
    expect(paid.permits('商家先预估420元，还没下单。'), isFalse);
    expect(paid.permits('先预估420元，昨天实际付了390元。'), isTrue);
    expect(paid.permits('估计要330，后来免单了。'), isTrue);
    expect(paid.permits('结账420。'), isTrue);
    final one = SearchPaymentEvidence.forQuery('修窗帘单这一件收多少钱？')!;
    expect(one.permits('窗帘和坐垫放在一张单里，打包价 130 元。'), isFalse);
    expect(one.permits('打包价130元。明细里窗帘按100元算，坐垫30元。'), isTrue);
    expect(one.permits('两个共90元，窗帘单价50。'), isTrue);
  });

  test(
    'filter before pagination, while exact words and related remain available',
    () async {
      final home = await Directory.systemTemp.createTemp('nx-payment-');
      final day = DateTime.utc(2026, 6, 8, 10);
      final book = await Notebook.open(
        home,
        clock: () => day,
        deferMaintenance: true,
      );
      final model = _ConstantVector();
      try {
        Future<String> add(String note) async {
          final id = (await book.saveText(note)).id;
          expect(await book.index(id, model), isTrue);
          return id;
        }

        const text = '猫砂那次花了多少钱？';
        final missing = await add('猫砂买了三袋，八升一袋。');
        final paid = await add('猫砂小票：88。');
        final literal = await add('待核实：$text');
        await book.repository.waitForSearchIndex();
        for (final boundary in [day, null]) {
          final query = SearchQuery(text: text, from: boundary, to: boundary);
          final hits = await book.searchPage(query, embedder: model);
          expect(hits.knownTotal, 2);
          expect(hits.entries.map((e) => e.id), [literal, paid]);
        }
        final all = await book.searchPage(
          SearchQuery(text: text, matchMode: SearchMatchMode.related),
          embedder: model,
        );
        expect(all.entries.map((e) => e.id), contains(missing));
      } finally {
        await book.close();
        await home.delete(recursive: true);
      }
    },
  );
}
