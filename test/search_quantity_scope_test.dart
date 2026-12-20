import 'package:flutter_test/flutter_test.dart';
import 'package:nianxia/domain/search_semantic_evidence.dart';

void main() {
  test('area units keep their squared exponent and metric prefix', () {
    for (final (q, note) in [
      ('水库多大面积？', '水库占地四十多平方公里。'),
      ('湖区面积多大？', '湖区占地 18.3 km²，春天可以坐船。'),
      ('丝网的面积是多少？', '丝网面积 30 cm²。'),
      ('仓库多大面积？', '仓库占地１２３ｍ²。'),
      ('自然保护地有多少km²？', '保护地面积120平方公里。'),
    ]) {
      final check = semanticEvidenceFor(q);
      expect(check?.call(note, .82), isTrue, reason: q);
      expect(check?.call('沿湖道路长18 km，旁边的仓库高五米。', .82), isFalse);
    }
    expect(semanticEvidenceFor('铜线有多少厘米？')?.call('截面积 5 cm²。', .8), isFalse);
  });

  test(
    'counts can be written with 個 and can use the name of the institution',
    () {
      for (final (q, source) in [
        ('签到了多少个小组？', '現場簽到了六個小組。'),
        ('旧城有多少个网点？', '上季度新設55個網點。'),
        ('岛上有多少个灯塔？', '岛上共有十五座灯塔。'),
        ('登记了多少家机构？', '登记的服务机构七十八个。'),
        ('有多少家商户？', '云港注册商户38个。'),
      ]) {
        final check = semanticEvidenceFor(q);
        expect(check?.call(source, .85), isTrue, reason: source);
        expect(check?.call('参观登记有四天，机构和商户还没统计。', .85), isFalse);
      }
    },
  );

  test(
    'an overall principal balance is money even next to a total-count cue',
    () {
      const q = '车贷一共要还多少本金？';
      final filter = semanticEvidenceFor(q);
      expect(filter?.call('总的本金还欠六万。', .85), isTrue);
      expect(filter?.call('合同有三本，先保管好。', .85), isFalse);
      final books = semanticEvidenceFor('书架一共多少本金融教材？');
      expect(books?.call('书架合计八本。', .85), isTrue);
      expect(books?.call('书架有三层。', .85), isFalse);
    },
  );

  test(
    'spoken approximate business and household counts still carry a value',
    () {
      for (final (question, values) in [
        ('小吃街有多少家摊贩？', ['十几家', '二十来家', '好几十家', '百余家', '若干家', '有 20 几家']),
        ('村里有几户？', ['十几户', '一两户', '几十户', '一百零几户', '几百个家庭']),
      ]) {
        final evidence = semanticEvidenceFor(question);
        expect(evidence, isNotNull);
        for (final value in values) {
          expect(evidence!.call('听说是$value。', .85), isTrue, reason: value);
        }
        for (final body in ['商家还没填。', '有几家？', '有几户？', '店里展出了两件家用电器。']) {
          expect(evidence!.call(body, .85), isFalse, reason: body);
        }
      }
    },
  );

  test(
    'rate and household queries ignore unrelated codes, dates and headcounts',
    () {
      for (final (query, wrong, source) in [
        ('联合社贷款利率是多少？', '联合社三年期贷款刚办好。', '联合社按年息三厘算。'),
        ('信用卡手续费率是多少？', '信用卡五年前办的。', '信用卡手续费率百分之一点八。'),
        ('这一批合格率有多少？', '合格率由两家机构检测。', '检测合格率为98.5%。'),
        ('周转金公积账户利率多少？', '确认下午四点去办手续。', '周转金年化 3.1 。'),
        ('新学期的录取成功率是多少？', '年级是四年级。', '当时说 85 个百分点。'),
        ('沿河一共多少户？', '每户三个人，沿河住的大多是老人。', '沿河二十户。'),
        ('押金账户年化收益率有多少？', '有了第六个押金账户。', '押金账户收益率 2.8%。'),
        ('库存周转合格率是多少？', '五号场上月的记录没写。', '本月合格率 0.87。'),
        ('线上商店退款率有多少？', '上次退了400元。', '千分之十二，是旺季水平。'),
        ('那笔借款的年利率是多少？', '借款金额合计三千。', '家人借的钱不收利息。'),
        ('试跑结果成功率多少？', '说好了下周试跑。', '全都成功了。'),
        ('学区里有多少户家庭？', '学区里一共有六个社区。', '学区里约三百多户。'),
        ('河岸社区有几户？', '河岸社区招了十二名志愿者。', '河岸社区总共二十个家庭。'),
        ('上周去了几家店？', '上周逛街买了六个橙子。', '逛了三家店。'),
        ('新开的快递网点共多少家？', '大楼有五层，网点刚开张。', '新开设了 7 个网点。'),
      ]) {
        final filter = semanticEvidenceFor(query);
        expect(filter?.call(wrong, .85), isFalse, reason: query);
        expect(filter?.call(source, .85), isTrue, reason: source);
      }
      for (final query in ['前几家店的口碑', '有多少家乡特产', '挑哪几户送礼']) {
        expect(
          semanticEvidenceFor(query)?.call('这里有好吃的。', .94) ?? true,
          isTrue,
          reason: query,
        );
      }
    },
  );
  test('a trailing question mark cannot turn a count into a date check', () {
    for (final topic in ['五号仓库', '4月8号', '周三', '春节后']) {
      for (final suffix in ['', '？', '?']) {
        final q = '$topic到货几件$suffix';
        final filter = semanticEvidenceFor(q);
        expect(filter?.call('$topic师傅已经去检查，没写件数。', .83), isFalse, reason: q);
        expect(filter?.call('$topic收到了六件样品。', .85), isTrue, reason: q);
      }
    }
    expect(semanticEvidenceFor('周三到货吗？')?.call('周三收到六个。', .84), isTrue);
    expect(semanticEvidenceFor('安排在几号到货？')?.call('收到五件。', .84), isFalse);
  });

  test('a consignment count does not assign a number to a separate uncounted subset', () {
    for (final (q, wrong, right) in [
      ('图书角这周挑出了几本破损的书', '图书角这周收了 48 本，破损的挑出来放门口箱子里。', '图书角收了48本，破损的挑出了三本。'),
      ('五号仓线缆里不合格的数量有几捆？', '五号仓今天共送来26捆线缆，质检拿了两捆，瑕疵数还在核。', '五号仓验出两捆线缆不合格。'),
      ('工具箱查出几件次品', '工具箱到货二十件，次品另外装箱，改天再数。', '上周工具箱有四件瑕疵品，数量已登记。'),
      ('市场收来的破损鸡蛋有几个', '市场拿货一百个鸡蛋，破损的已挑出。', '市场一百个鸡蛋，挑出来的破损蛋有六枚。'),
      ('餐厅退回几只损坏的盘子', '餐厅收货12只盘子，磕坏的先单独放。', '这次退回两只盘子，盘沿磕坏了。'),
    ]) {
      final match = semanticEvidenceFor(q);
      expect(match?.call(wrong, .83), isFalse, reason: wrong);
      expect(match?.call(right, .79), isTrue, reason: right);
    }
  });

  test('a known fraction, zero, a bare follow-up count or a total still supplies evidence', () {
    for (final (q, right) in [
      ('筛掉了几个次品', '共进了一百个，次品占一半，另外装箱退回。'),
      ('损坏的杯子有几只？', '杯子无一损坏，包装非常好。'),
      ('破损的样书有几本', '全部完好，没看到破损。'),
      ('坏掉的花盆有几个？', '花盆12个，破损的挑出了另放，一共三个。'),
      ('线缆瑕疵品几捆', '线缆里筛出四捆，都是次品。'),
      ('线缆总共到货几捆？', '总共送来26捆，瑕疵数另算。'),
      ('破损画册到了几本？', '收到的二十本画册，全部破损，挑出来放门口。'),
      ('缺货之后发来几件衣服', '总共来了五件衣服，瑕疵的挑出来。'),
    ]) {
      expect(semanticEvidenceFor(q)?.call(right, .86), isTrue, reason: right);
    }
  });

  test(
    'an earlier measurement does not carry over to a different unfinished item',
    () {
      for (final (query, yes, no) in [
        ('书脊有多厚？', '书脊有8毫米，记得找人打样。', '页边离裁线8毫米。书脊厚度等纸样再填。'),
        ('珍珠岩原来一袋多少升？', '珍珠岩是12升一袋。', '泥炭土买了5升。珍珠岩是邻居匀的，外包装没留。'),
        ('北边的木柜里相对湿度是多少？', '北边木柜，昨天测的62%。', '南边的柜子湿度58%。北边木柜打不开，改天看。'),
        ('刻刀有多长？', '刀柄和刻刀长度一样，都是12厘米。', '钢尺30厘米，小号的刻刀忘记量了。'),
        ('东屋面粉有多少克', '东屋面粉，称下来320克。', '白糖称了80克。东屋面粉还没上秤。'),
        ('星期五退给仓库几箱棉布', '周五的棉布退回3箱。', '周二退了6箱棉布。周五那张单还没找到。'),
        ('第二条支线施工多少公里？', '第二条支线施工里程改成3公里。', '第一条支线完成5公里。第二条支线还没开工。'),
        ('图书室访谈抄了几页', '外出抄访谈，图书室那本一共15页。', '街道服务站8页。图书室只剩宣传手册，访谈还没整理。'),
        ('沿海步道的离线地图包有多大？', '西边12 MB，沿海步道还要 72 MB。', '市区离线地图包为232 MB，沿海步道还没生成。'),
        ('样书点胶要重复几轮？', '总共两轮。下一轮等干了再点。', '每次等10秒再点下一轮。'),
        ('第一组领到的彩纸有几张？', '第一组领了8张，第二组没有拿到。', '第二组领了6张。第一组的彩纸还没发。'),
        ('手工纸放在几号柜？', '蓝色手工纸改放8号柜。', '浆糊2号柜，纸刀放5号柜。手工纸还在桌上，交接时再定。'),
        ('水池最后挖多深', '水池宽4米，深1米5。', '水池宽4米，深度周末再量。'),
      ]) {
        final filter = semanticEvidenceFor(query);
        expect(filter?.call(yes, .81), isTrue, reason: '$query — $yes');
        expect(filter?.call(no, .81), isFalse, reason: '$query — $no');
      }
    },
  );
  test('count questions accept equivalent units and ignore prices and single group quantities', () {
    for (final (q, yes, no) in [
      ('这次做展板借了几支笔', '这次借笔两盒，共十二根。', '借笔押金20块。'),
      ('一天要拷多少组照片', '照片一天拷四组。', '照片单组48张，等晚上一块儿拷。'),
      ('活动领了几个胸牌？', '活动发了三张胸牌。', '活动领了两个臂章。胸牌到现场再拿。'),
      ('这壶茶加了几片叶子', '茶里一共5片嫩叶。', '这里面抓了一把叶子。'),
      ('要补多少组相片', '一共3组。', '第一组相片拍了32张。'),
      ('南楼这次查了多少个点位', '南楼本轮有15处。', '北楼巡视17个点位。南楼拍了23张照片，点位表还在他手上。'),
      ('录音时拿了几个毛套', '有6个毛套和2个夹子。', '领走两个夹子，毛套在器材架上。笔记纸我留了一份。'),
      ('领走几条反光袖带', '领走两个反光袖带和三件雨衣。', '袖带周末再取，周日见。'),
      ('剩几片真叶可以打顶', '一对真叶就能打顶。', '打顶会分叉，记得多浇水。'),
      ('新版本给多少人试用', '首批试用放给5%的用户。', '试用要持续15天。'),
    ]) {
      final filter = semanticEvidenceFor(q);
      expect(filter?.call(yes, .86), isTrue, reason: q);
      expect(filter?.call(no, .86), isFalse, reason: '$q — $no');
    }
  });

  test('context after an answer, corrections and shared measurements remain visible', () {
    for (final (q, body) in [
      ('厨房东墙的空位有多宽', '先记个81厘米。这个是厨房东墙的空位。'),
      ('活动志愿者领了几个蓝色手环', '领了3个蓝色手环，都是志愿者物料。挂牌周五再拿。'),
      ('海报用了几张照片', '照片在桌上，一共八张。标签是3张。'),
      ('换了几支铅笔', '铅笔换了一打。'),
      ('第一批发了多少个果子', '发了大概四十来个。'),
      ('快递员有几个人', '来了3个，一起上楼。'),
      ('临时加了几条注释', '注释加了8。'),
      ('第二次打样有多厚', '第二稿0.5厘米。上次忘了记。'),
      ('储物柜门高度多少', '已经量过两扇门，宽61厘米，高度一样。上面柜门高1米。'),
      ('药盘还得转几次', '只用再转一次。'),
      ('蓝色的袋子多少克', '米白的每袋一百克，蓝色的袋子一样。'),
      ('刻刀有多长', '刻刀13厘米，钢尺30厘米。刻刀明天还给师傅。'),
      ('周二厂里退了多少箱布', '退布的单找到了，周二和周四都是5箱。'),
      ('周五发了多少箱？', '周五发货。上次数字不算，改成七箱。'),
      ('拍摄用了几支麦', '没有用外接麦，全靠手机。'),
      ('套装里有几个杯子', '杯子一共6。盘子是赠的。'),
    ]) {
      expect(
        semanticEvidenceFor(q)?.call(body, .93) ?? true,
        isTrue,
        reason: q,
      );
    }
    for (final query in [
      '哪几个颜色好看',
      '前几个人的意见',
      '那几张画',
      '这几组记录的差异',
      '最近几天怎么安排',
      '有几个问题想问',
      '密码取几位',
      '小数点多留几位数字',
      '第几名值得奖励',
      '我想记几件事',
      '那几份纸样的备注',
    ]) {
      expect(
        semanticEvidenceFor(query)?.call('没有明细。', .93) ?? true,
        isTrue,
        reason: query,
      );
    }
  });
}
