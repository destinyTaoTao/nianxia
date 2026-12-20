import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:nianxia/app/notebook.dart';
import 'package:nianxia/domain/ports.dart';
import 'package:nianxia/domain/search_answer_evidence.dart';
import 'package:nianxia/domain/search_event_time.dart';
import 'package:nianxia/domain/search_semantic_evidence.dart';
import 'package:nianxia/domain/search_page.dart';

class _SameTheme implements Embedder {
  @override
  Future<List<double>> embed(String text, {required bool query}) async => [
    1,
    0,
  ];
}

void main() {
  void check(String query, String source, bool expected) {
    final evidence = SearchEventTime.forQuery(
      query,
      shape: SearchAnswerEvidence.forQuery(query),
    );
    expect(evidence, isNotNull, reason: query);
    expect(evidence!.permits(source), expected, reason: '$query — $source');
  }

  test('bare numbers and travel dates are still calendar questions', () {
    for (final q in [
      '培训约在几号？',
      '高铁改到几号出发？',
      '聚餐定在几号',
      '安排在几号到货？',
      '高铁几号出发？',
      '高铁定在几号车票我来买',
    ]) {
      check(q, '培训和聚餐改在了十月九号，高铁和货也是那天到。', true);
      check(q, '只知道三号柜，十七号车厢。', false);
    }
  });

  test('time zone, period and era questions have no implicit clock claim', () {
    for (final q in ['新分部在哪一时区？', '老宅是哪一时期建的？', '哪一时代开始的？']) {
      expect(SearchEventTime.forQuery(q, shape: null), isNull, reason: q);
    }
    check('送货在下午一时吗？', '送货没有准确时间。', false);
  });

  test('date facts can precede a named event or share an explicit period', () {
    check('第一座桥哪一年建成？', '老桥修于1863年，同年第一座桥建成。', true);
    check('矿区哪一年复工？', '矿区复工是在2018年，复工后增加了值班人员。', true);
    check('哪一月份出生的是双鱼座？', '出生日期大致从2月下旬到3月下旬，这个星座叫双鱼座。', true);
    check('茶树哪一月份发芽？', '发芽日期有记录，一般是三月到四月，茶树受气温影响。', true);
    check('老台灯哪一年购入？', '1992年（壬申年），在家具店购入我的老台灯。', true);
    check('教堂哪一年修建？', '教堂修建时间约为公元十五世纪。', true);
    check('服务站哪一年恢复运营？', '停车场去年开门，服务站恢复运营还没定。', false);
    check('门诊哪一年开业？', '医院新楼刚用满三年。', false);
  });

  test('month questions need a calendar month and an explicit morning needs more than 早上', () {
    for (final (question, valid, wrong) in [
      ('图书室哪个月重新开门？', '图书室三月开。', '装修还得一个月。'),
      ('哪个月份入学？', '通知写了 2027-09-01。', '从开学到现在过了两周。'),
      ('预约在几月份？', '定在下个月。', '一年只能预约一次。'),
      ('演出定在哪一个月？', '演出在腊月。', '演出有两场，连开几天。'),
      ('健身房上午几点开？', '上午九点。', '健身房上午上团课。'),
      ('美术班晚上几点下课？', '晚上 19:30 下课。', '晚上下课记得接孩子。'),
      ('商店早上几点开门？', '早上六点半开门。', '早上去买了点东西。'),
    ]) {
      check(question, wrong, false);
      check(question, valid, true);
    }
    check('集市几点收摊？', '说是傍晚收摊。', true);
    check('明天上午几点开会？', '上午饭后开会。', true);
  });

  test('expiry accepts declared warranty lengths and anchored periods', () {
    const query = '暖气保修什么时候到期？';
    for (final fact in [
      '暖气保修从装完算两年，记得留好凭证。',
      '保修从收货起算三年。',
      '自签收之日起算18个月。',
      '整机两年保修。',
      '厂家承诺质保 36 个月。',
      '保修是三年。',
    ]) {
      check(query, fact, true);
    }
    check('健身房次卡什么时候失效？', '次卡从开通起可用十个月。', true);
    for (final unrelated in [
      '暖气装完已经用了两年。',
      '我打算两年后把暖气换掉。',
      '孩子满三年级才搬家。',
      '暖气的保修期没定，等通知。',
    ]) {
      check(query, unrelated, false);
    }
  });

  test(
    'calendar years and expiration dates require a time clue, grades do not',
    () {
      for (final (query, wrong, valid) in [
        ('老家通高铁是哪一年？', '车站已经通车，不记得具体日期了。', '高铁是 2019 年通的。'),
        ('邮局的这套纪念邮票哪一年发行的', '邮票发行那会儿正好读四年级。', '邮票是去年发行的。'),
        ('县图书馆是哪一年建成的？', '建设整整用了15年。', '图书馆落成于 1997 年。'),
        ('哪年重修的石桥？', '维修持续了十二年。', '修石桥是二〇二四年。'),
        ('泳池年卡什么时候到期？', '泳池会员卡开通需要去前台。', '到期日是今年 11 月 3 日。'),
        ('车棚租约何时终止？', '车棚的费用要找物业。', '本月底就结束。'),
        ('保险优惠什么时候失效', '优惠活动按地区安排。', '激活七天后失效。'),
        ('访客卡的有效期何时结束？', '只给了我访客卡。', '访客卡长期有效。'),
        ('工作证什么时候过期？', '一直没办好工作证。', '发证满一年后过期。'),
      ]) {
        check(query, wrong, false);
        check(query, valid, true);
      }
      for (final topic in [
        '科学营是哪年级报名',
        '哪一年级的孩子需要接送？',
        '什么时候有空帮我找下图纸',
        '上次交了多少年的物业费',
      ]) {
        expect(
          SearchEventTime.forQuery(topic, shape: null),
          isNull,
          reason: topic,
        );
      }
    },
  );
  test('a bystander time is not an additional opening or closing clock', () {
    for (final (question, wrong) in [
      ('东郊市集周日几点关门', '东郊市集周日早上七点开门，逛到快中午我就回家了。'),
      ('那场茶会到几点结束？', '茶会在小书吧，周六下午四点才开场，我三点过去帮忙。'),
      ('青年宫几点开门？', '青年宫每天晚上九点关门，我七点刚到门口。'),
      ('晚班车几点到站？', '晚班车六点发车，我五点半去买票。'),
      ('风筝节几点结束？', '风筝节下午两点报到，傍晚放飞。具体闭幕时间以现场为准。'),
      ('乒乓球赛几点开场', '上午十点我去领票，开场时间还没通知。'),
    ]) {
      check(question, wrong, false);
    }
    for (final (question, right) in [
      ('展馆几点关门', '我八点开门，九点关门才回家。'),
      ('印刷课几点结束', '八点前我到门口。九点开课，时长两小时。'),
      ('印刷课几点结束', '印刷课 9:00 开课，11:00。'),
      ('班车几点到站', '班车六点发车，我七点到站。'),
      ('下午露天展几点结束', '上午十点开幕。我一点回家。预计五点结束，以现场为准。'),
      ('影展几点结束', '九点开场，十一点闭幕。'),
      ('音乐会几点散场', '九点开场，我十点离开，最后定到十一点半。'),
      ('印刷课几点开始', '我先去帮忙，活动上午 10 点。'),
      ('彩排要几点收工？', '明天晚上八点收工，我九点才回家。'),
    ]) {
      check(question, right, true);
    }
  });

  test('duration for a separate preparation step cannot time the requested operation', () {
    for (final (question, wrong) in [
      ('清洁机洗完一轮要多久', '清洁机先预热五分钟，等指示灯亮了再启动清洗。'),
      ('这次烧杯子升温用了几小时？', '开窑后晾了两小时再碰杯子，这次烧到1180℃，釉色比之前淡。'),
      ('加热牛奶用了几分钟？', '牛奶取下来放凉五分钟，前面加热时没看表。'),
      ('面糊要静置多久', '面糊里放了水和鸡蛋，一面煎一分钟。'),
      ('贴纸机正常工作一轮多久', '贴纸机暖机3分钟，才能工作。'),
      ('打印机预热需要多久', '打印机运行十五分钟，然后小心取件。'),
    ]) {
      check(question, wrong, false);
    }
    for (final (question, right) in [
      ('清洁机预热多久？', '预热五分钟。'),
      ('清洁机洗完一轮要多久？', '清洗一轮15分钟。另加两分钟预热。'),
      ('煮好后静置多久？', '煮好后先静置十分钟，再看颜色。'),
      ('贴纸机正常工作一轮多久', '机器全程5分钟，含预热。'),
      ('烧窑升温用了多久', '升温用了2小时，关窑后晾2天。'),
      ('面糊静置多久？', '静置十分钟再摊开煎。'),
      ('清洗一轮要多久？', '十五分钟。'),
      ('面饼静置时间要多久？', '面饼放半个小时，等面团醒好。'),
      ('烤箱要预热多久？', '烤箱先加热五分钟，再放果干。'),
      ('蒸饺需要几分钟？', '蒸之前预热结束再加水，煮沸后15分钟起锅。'),
    ]) {
      check(question, right, true);
    }
  });

  test('the only clock on a ticket can refer to the opposite endpoint', () {
    for (final (q, source) in [
      ('集市几点收摊', '集市九点开门。那里停车每小时收费5元。'),
      ('去车站几点到达', '司机说八点出发，等了他二十分钟。'),
      ('体育场几点关门', '体育场早上九点开门。回家车程半小时。'),
      ('艺术馆几点闭馆', '艺术馆上午九点开门，门口可以寄包。'),
      ('临时游乐场几点开门', '游乐场周六晚上8点半关门。'),
      ('周六的园艺课几点下课', '园艺课 14:30 开始，记得自带工具。'),
      ('夜跑开场是几点？', '夜跑十点结束，坐末班车来得及。'),
      ('社团聚餐几点结束', '这次聚餐晚上七点开场。桌号在群里。'),
      ('首班船几点离港', '首班船到港时间是08:40。'),
      ('亲子车下车到站几点？', '亲子车在西门上车，9 点出发。'),
      ('上午的航班几点起飞？', '航班到达当地的时间是早上十一点。'),
    ]) {
      check(q, source, false);
    }
  });

  test('preserve both endpoints, ranges, offsets and unnamed appointments', () {
    for (final (q, source) in [
      ('小火车几点到站？', '车站通知，九点发车，全程耗时四十分钟。'),
      ('滑冰课几点下课？', '滑冰课 13:00 开课，持续一个半小时。'),
      ('讲座几点结束', '讲座九点开始，时长90分钟。'),
      ('茶饮店几点打烊', '今天开门营业到晚上九点。'),
      ('健身房几点关门', '健身房营业时间截至21:00。'),
      ('书店几点打烊？', '营业时间 10:00~21:00。'),
      ('返程车几点到达？', '6点发车，车程预计一个小时。'),
      ('小组讨论几点结束？', '讨论定在 9:30–11:00，组长八点就到了。'),
      ('青年馆几点打烊？', '青年馆早 9 点开门到下午 5 点。'),
      ('馆里几点关门？', '门牌上写着开门时间九到十七点。'),
      ('市民活动几点结束', '活动上午十点开场，两个小时后结束。'),
      ('书店几点开门？', '书店九点半开始营业，晚上八点关门。'),
      ('去北岛的渡轮几点出发？', '渡轮七点半离港，八点一刻到岛。'),
      ('讲座几点开始？', '周五晚 19:30，找三楼报告厅。'),
      ('司机几点到达？', '车子 13:00 开，14:30 到。'),
      ('开幕式几点开始？', '开幕式通知，晚上七点正式开始。'),
      ('开幕式几点结束？', '开幕式晚上九点结束。'),
    ]) {
      check(q, source, true);
    }
  });

  test('ordinal dates and weeks keep their own lookup path', () {
    for (final source in ['第２３天', '第 ３ 周的安排', '第二十一周', '第2个月', '第八分钟']) {
      expect(
        SearchAnswerEvidence.duration.hasValue(source),
        isFalse,
        reason: source,
      );
    }
    expect(
      semanticEvidenceFor('训练的第几天去湖边')?.call('训练第三天去湖边。', .87),
      isNot(false),
    );
    expect(semanticEvidenceFor('保修到了第二年吗')?.call('保修到第二年。', .87), isNot(false));
    expect(
      semanticEvidenceFor('训练安排在第 23 天吗')?.call('确实是安排在第 23 天去训练。', .87),
      isNot(false),
    );
    expect(
      SearchAnswerEvidence.forQuery('手册最后的目录是在第几页'),
      SearchAnswerEvidence.pages,
    );
    expect(SearchAnswerEvidence.duration.hasValue('持续到第三天才恢复'), isTrue);
    expect(SearchAnswerEvidence.duration.hasValue('第三天延迟只有50ms'), isTrue);
  });

  test('the number of a day in a program is not a duration', () {
    for (final (q, source) in [
      ('甜点培训酥皮要烤几分钟', '培训第一天 8:10 开课，先讲酥皮。'),
      ('培训每次练口语多长时间', '英语第 ２３ 天，练了口语。'),
      ('编程课一节课时长是多久', '周记，今天是第二十一周的编程课。'),
      ('体育节跳绳要跳几秒', '第三天下午安排的是跳绳。'),
    ]) {
      check(q, source, false);
    }
    check('军训持续几天？', '军训一共五天。第三天进行拉练。', true);
    check('每天背单词要背几分钟？', '挑战第一天，背单词 35 分钟。', true);
    check('马拉松要跑多久', '从第二小时开始加速，一共跑了四个小时。', true);
  });

  test(
    'a time from a different named task does not resolve an unmeasured task',
    () {
      for (final (wanted, billed, note) in [
        ('车站雨棚检修是周日吗？', '排水施工是星期六吗？', '车站通知。排水施工定周日，雨棚检修的排期还空着。'),
        ('旧书义卖几月几号开场？', '社团招新是五月九号吗？', '社团招新在5月8日。旧书义卖等下次开会再定。'),
        ('台灯换线安排在礼拜几？', '维修摊焊格栅是周一吗？', '维修摊设备间星期一焊格栅，台灯换线在另外的工单。'),
        ('正式答辩要几点开始？', '答辩彩排几点开始？', '答辩彩排9:30开始，正式答辩由秘书通知。'),
        ('开幕式什么时候结束？', '开幕式是10点钟开始吗？', '上午10点开幕式开始。结束时间还没给。'),
        ('艺术节装箱是17:20吗？', '艺术节调光约17:20吗？', '艺术节调光在下午五点二十，装箱只登记了联系人。'),
        ('热压保温需要三十分钟吗？', '机器预热需要多久？', '机器预热用了30分钟。热压保温时间没记录。'),
        ('红纸上胶后晾了多久？', '红纸裁切用了多少分钟？', '红纸裁切用了十二分钟。上胶以后拿到阳台晾着，忘了计时。'),
        ('展柜换灯用了一小时四十分吗？', '给展柜重新装玻璃花了多久？', '展柜装玻璃用了1小时40分钟，换灯只拍了照片。'),
        ('去会议中心的返程车几点开？', '会议中心去程车几点开？', '会议中心去程车09:25发车。返程车等开完会再挑。'),
      ]) {
        check(wanted, note, false);
        check(billed, note, true);
      }
    },
  );

  test('an ambiguous scrap or total is not an individual event timestamp', () {
    check('喷涂这步用了18分钟吗？', '喷涂和清洗分开测的。纸上只有18分钟，想不起对应哪一步。', false);
    check('招新周四开场吗？', '招新与迎新分两页。抄到一句周四开始，抬头没写。', false);
    check('开场表演单这一项是20分钟吗？', '布景和开场表演一共20分钟，分项用时还没给。', false);
    check('布景和开场表演加起来20分钟吗？', '布景和开场表演一共20分钟，分项用时还没给。', true);
    check('开场表演单这一项是20分钟吗？', '布景和开场表演一共40分钟，其中开场表演20分钟。', true);
    check('婚礼答谢宴什么时候开始？', '等宾客到齐后开席。', true);
    check('正式演讲是周六吗？', '周六试话筒，正式演讲另行通知。', false);
    check('茶叶预热完之后烘几分钟？', '茶叶烘干，机器预热5分钟。投料后看颜色再停。', false);
    check('茶叶预热完之后烘几分钟？', '机器预热5分钟。投料后小火烘12分钟。', true);
    check('周五回来的车要赶几点？', '周五去程09:30出发，返程等展览结束再定。', false);
    check('调试是4月7号吗？', '调试原定 2026.04.07，已改到周三。', true);
    check('调试是4月7号吗？', '调试设备报价 4.7 元。', false);
    for (final query in [
      '纸杯小一点的可以吗？',
      '柚子那袋标价4.9吗？',
      '手套半小时租金十元？',
      '把数值改小一点好吗？',
    ]) {
      expect(
        SearchEventTime.forQuery(
          query,
          shape: SearchAnswerEvidence.forQuery(query),
        ),
        isNull,
        reason: query,
      );
    }
  });

  test(
    'date qualifiers in other questions do not impose a date requirement',
    () {
      expect(semanticEvidenceFor('周四那趟班车车票是36块吗？')!('班车票刚涨到37元。', .75), isTrue);
      expect(semanticEvidenceFor('产品线的选型结论'), isNull);
    },
  );

  test('dates, calendar days and durations have distinct evidence', () {
    check('哪天交报名表？', '报名表编号 XY-930，左下角贴照片。', false);
    check('这家书店哪年开张的？', '书店门牌108号，电话在前台。', false);
    check('周末那场比赛约了几号？', '比赛用球型号是 WG-710。', false);
    check('紫苏要晾10分钟吗？', '试着晾紫苏，按了一下12:30的闹钟。', false);
    for (final note in [
      '改在下周一交。',
      '截止 2026-08-11。',
      '表格明早拿来。',
      '十月三号交。',
      '改到 12/31。',
      '后天交。',
    ]) {
      check('哪天交表？', note, true);
    }
    check('书店哪年开张的？', '书店前年开业。', true);
  });

  test('corrections, implied schedules and references can share a time', () {
    for (final (query, note) in [
      ('视力检查安排在几点？', '十点半，带上孩子去做视力检查。'),
      ('扫描仪校准是周三吗？', '周三是预报的时间，更正，扫描仪校准改到周五。'),
      ('金工培训几点开始？', '焊接班周六09:00开始，金工培训也同一时间。'),
      ('手提箱换锁得多久？', '店员说二十分钟。这是给手提箱换锁的估计时长。'),
      ('画布刷胶后等多久？', '画布刷胶后等十分钟，再刷一层，最后的晾干时间没记。'),
      ('面包静置是不是90分钟？', '面包成形以后放一个半小时。'),
      ('开车到机场是30分钟吗？', '开车去机场只需半小时，上午七点出门。'),
      ('办签约几点去？', '上午10点到银行，签约时记得带合同。'),
      ('签约几点去银行？', '上午10点到银行，签约时记得带合同。'),
      ('清洗滤网要用几小时？', '估计一刻钟就行，明天在家自己清洗滤网。'),
      ('室外展映周几放？', '星期三。露天电影场次改在运动场。'),
    ]) {
      check(query, note, true);
    }
    for (final query in [
      '五月三号集合的地点在哪里？',
      '这几天工作进度',
      '周四订的桌子多长？',
      '门牌是几号？',
      '一周食谱',
      '先讲几点注意事项',
    ]) {
      expect(
        SearchEventTime.forQuery(
          query,
          shape: SearchAnswerEvidence.forQuery(query),
        ),
        isNull,
        reason: query,
      );
    }
  });

  test(
    'standard search verifies a schedule with and without date bounds',
    () async {
      final home = await Directory.systemTemp.createTemp('nx-time-');
      final day = DateTime.utc(2026, 4, 9, 11);
      final book = await Notebook.open(
        home,
        clock: () => day,
        deferMaintenance: true,
      );
      final vector = _SameTheme();
      try {
        Future<String> add(String note) async {
          final id = (await book.saveText(note)).id;
          expect(await book.index(id, vector), isTrue);
          return id;
        }

        const text = '摄影棚撤景是周日吗？';
        final right = await add('摄影棚撤景挪到周三。');
        final unrelated = await add('摄影棚照明验收是周日。撤景要等群里通知。');
        final exact = await add(text);
        await book.repository.waitForSearchIndex();
        for (final range in [null, day]) {
          final query = SearchQuery(text: text, from: range, to: range);
          final page = await book.searchPage(query, embedder: vector);
          expect(page.entries.map((e) => e.id), [exact, right]);
        }
        final related = await book.searchPage(
          SearchQuery(text: text, matchMode: SearchMatchMode.related),
          embedder: vector,
        );
        expect(related.entries.map((e) => e.id), contains(unrelated));
      } finally {
        await book.close();
        await home.delete(recursive: true);
      }
    },
  );
}
