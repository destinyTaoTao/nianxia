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
