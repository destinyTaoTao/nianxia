import 'package:flutter_test/flutter_test.dart';
import 'package:nianxia/domain/search_semantic_evidence.dart';

void main() {
  void check(String question, String answer, bool ok) {
    final evidence = semanticEvidenceFor(question);
    expect(
      evidence?.call(answer, .94) ?? true,
      ok,
      reason: '$question / $answer',
    );
  }

  test('ordinal pieces, business names and approximate durations do not supply payments', () {
    for (final (question, wrong) in [
      ('浴室最终选的样板多少钱？', '浴室拿了第三块，花纹最浅的。'),
      ('台面用的砖，单价多少？', '台面那块砖是第 12 块。'),
      ('门锁在五金铺买的，花了多少钱？', '五金铺卖的门锁有 4 个螺丝，两把钥匙。'),
      ('旧桌卖多少钱？', '去二手市场给桌子拍了张照片。'),
      ('游船收多少一小时', '游船排队二十来分钟，往返四十分钟。'),
      ('打印这套教材是怎么收费的', '两家打印铺都能当日取。'),
    ]) {
      check(question, wrong, false);
    }
    for (final body in [
      '样板三块五。',
      '第三块是七块钱。',
      '八十来块钱。',
      '五金柜台报了二十。',
      '第二次买的门锁，实付 12。',
      '二手市场开价35。',
      '坐船一小时是九十。',
      '五金城锁芯按个算，18。',
      '按小时算，一小时10元。',
      '船票不用付钱。',
    ]) {
      check('当时多少钱？', body, true);
    }
  });
  test(
    'preparation and a late arrival cannot stand in for the requested timing',
    () {
      for (final (q, no, yes) in [
        ('培训请假最迟提前几小时申请？', '培训请假要发邮件。', '请假至少提前半天。'),
        ('儿童课得提前几分钟报到', '儿童课迟到15分钟就取消名额。', '先提前十分钟报到。迟到一刻钟不能入内。'),
        ('预烤以后还要烤几分钟', '空模具预烤8分钟就行。', '模具先预热8分钟，再烤25分钟。'),
        ('加料进去还要烤几分钟？', '烤箱先预热10分钟，然后倒料。', '加完料再进烤箱十五分钟。'),
        ('开机自检要几分钟？', '同一晚把几台都开机试了一遍。', '自检差不多要一刻钟。'),
        ('灌溉切换到高档后间隔多少秒？', '低档每隔120秒开一次，高档用另一套设置。', '高档间隔一分钟，低档120秒。'),
      ]) {
        check(q, no, false);
        check(q, yes, true);
      }
      check('前几天记的录音在哪儿？', '录音放进了灵感夹。', true);
      check('烘烤开始前预热几分钟？', '烤箱空载预热五分钟。', true);
      check('早高峰几分钟一班？', '早晚高峰都一样，低峰等6分钟，高峰3分钟。', true);
      check('租期多长时间？', '租赁合同一年。', true);
      check('高位模式下每隔多久采集？', '低水位每隔5秒记录。高位没有测。', false);
      check('高档下设了几分钟？', '低挡十分钟，高挡五分钟。', true);
      check('露营住了多久？', '在营地住了一晚。', true);
    },
  );
  test(
    'ingredient amounts may be approximate but cannot come from a timer',
    () {
      for (final (q, no, yes) in [
        ('面团里一共加多少黄油', '醒面三十分钟，黄油提前拿出来。', '面团先放黄油，三十五克。'),
        ('糯米粥放了多少白糖？', '煮了二十分钟，记得别把糖熬焦。', '白糖只用一小撮。'),
        ('做青梅汁用了多少冰糖', '第一批加了60克盐，第二批冰糖还没有称。', '青梅汁里冰糖没放，用的代糖。'),
        ('泡茶那次要用多少水？', '水开后泡了三分钟。', '茶和水按1:35。'),
      ]) {
        check(q, no, false);
        check(q, yes, true);
      }
      for (final answer in [
        '糖按口味加。',
        '糖不用加。',
        '糖和面一比二。',
        '半勺。',
        '少许。',
        '糖 25。',
        '糖减半。',
        '按上次的量。',
        '一小把冰糖。',
      ]) {
        check('加多少糖？', answer, true);
      }
      check('煮粥加多少水？', '砂锅里要焖半个小时。', false);
      check('这个流程用多少个页面？', '按上次定的，用三个。', true);
      check('用多少水费？', '账上是80元。', true);
    },
  );
}
