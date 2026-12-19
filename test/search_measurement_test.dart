import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:nianxia/app/notebook.dart';
import 'package:nianxia/domain/ports.dart';
import 'package:nianxia/domain/search_answer_evidence.dart';
import 'package:nianxia/domain/search_page.dart';

class _SameTopic implements Embedder {
  @override
  Future<List<double>> embed(String text, {required bool query}) async => [
    1,
    0,
  ];
}

void main() {
  test('area, power and battery capacity do not borrow other dimensions', () {
    for (final (query, valid, invalid) in [
      ('新房子的面积有多大？', '套内七十六平。', '层高三米。'),
      ('花圃有多大面积？', '量了 85 平方米。', '那块地好小。'),
      ('实验室总共多少平米？', '估算约 72m²。', '最宽的地方才10米。'),
      ('新租的地方几平方？', '合同是 45 ㎡。', '房租每月两千。'),
      ('门厅占地面积是多少？', '入口大概 3 米乘 4 米。', '门厅有两排座位。'),
      ('后山林地面积多少？', '一共二十二亩。', '明后天再问面积。'),
      ('电热水壶多少瓦？', '铭牌上是两千瓦。', '额定 220V。'),
      ('插线板能带多大功率？', '额定 2.5kW。', '总长只有两米。'),
      ('感应设备功率是多少？', '说明上说 35w。', '检测成功率 89。'),
      ('灯泡的额定功率是多少？', '写了功率 45。', '只试了 5 分钟。'),
      ('移动电源的输出几瓦？', '最大输出 65 W。', '电芯 74Wh。'),
      ('露营电源的功率有多大？', '逆变器是三千瓦。', '电量有六千瓦时。'),
      ('手机电池的容量多大？', '五千毫安时，能用两天。', '能亮屏整整八小时。'),
      ('电动自行车电池容量是多少？', '说明书是 20Ah。', '充电器 220V。'),
      ('充电宝有多少毫安时？', '换了个 10,000 mAh 的。', '充电头 35 瓦。'),
      ('后备电池的容量有多大？', '额定两度电。', '换了电池才 90 元。'),
      ('旅行用的移动电源容量是多少？', '标签有 96 瓦时。', '标着 24 瓦输出。'),
    ]) {
      final evidence = SearchAnswerEvidence.forQuery(query);
      expect(evidence, isNotNull, reason: query);
      expect(evidence!.hasValue(valid), isTrue, reason: valid);
      expect(evidence.hasValue(invalid), isFalse, reason: invalid);
    }
    for (final general in [
      '电池外壳有多大？',
      '仓库每平方米多少钱？',
      '功率因数是多少？',
      '怎么换电瓶？',
      '灯泡多少瓦，花了多少钱？',
      '闪光灯功率和面积各是多少？',
    ]) {
      expect(SearchAnswerEvidence.forQuery(general), isNull, reason: general);
    }
  });

  test('the requested measurement, not just another number, is present', () {
    for (final (question, yes, no) in [
      ('步道总共走了几公里', '山路差不多 850 米。', '走了两段，花了 18 分钟。'),
      ('花盆有多深', '到盆底大概一掌深。', '盆底三个洞，盆土四升。'),
      ('甜豆用多少克', '甜豌豆半斤。', '甜豆放烤箱15分钟。'),
      ('背包称重多少', '称出来 2.4 kg。', '容量写了 25 L。'),
      ('一瓶有多少毫升', '每瓶 1.5L。', '玻璃瓶一盒十只。'),
      ('试用占百分之几', '暂时放量到８％。', '试用持续10天。'),
      ('帧率设成多少', '导出定为 30 fps。', '画面宽 720 px。'),
      ('音频采样率多少', '立体声，48kHz。', '立体声，24 bit。'),
      ('图片输出多少像素宽', '宽度按 800px 导出。', '滤镜强度80%。'),
      ('自动重试几回', '超时最多重试三遍。', '超时以后等 10 秒。'),
      ('开头留了几小节', '留 8 小节空拍。', '前奏 12 秒。'),
      ('运了多少箱', '运了二十箱。', '司机 2 点到，车费 80 元。'),
      ('相册有多少页', '照片一共30页。', '照片洗了 5 张。'),
      ('一本能借几天', '借阅期限两周。', '斑马那本放在第3排。'),
      ('超时设多少毫秒', '超时设为 330，单位毫秒。', '超时设置为了下次重试 5 次。'),
      ('排队大概要多久', '不到半晌。', '排队买票，票价十五元。'),
      ('断开后重连需要多少毫秒', '重连等待调到 590，数值单位为毫秒。', '执行次数 12 次。'),
      ('声音延迟了多少毫秒', '音轨偏移 0.5 s。', '音轨大小 8 MB。'),
      ('这次回调前等多久', '试了两次，waitMs=600。', '只有第3次执行失败。'),
      ('传感器时间窗有多长', '窗口 90 ms。', '导线拉长 2 米。'),
      ('租约改完多长', '改成 12 个小时。', '端口改成 8000。'),
      ('曝光时长上限设成多少', '最高曝光 80 毫秒。', '照片一共 80 张。'),
    ]) {
      final evidence = SearchAnswerEvidence.forQuery(question);
      expect(evidence, isNotNull, reason: question);
      expect(evidence!.hasValue(yes), isTrue, reason: '$question — $yes');
      expect(evidence.hasValue(no), isFalse, reason: '$question — $no');
    }
  });

  test(
    'a different dimension or a separately measured ingredient cannot answer',
    () {
      for (final (question, right, wrong) in [
        ('那个白瓷杯有多高？', '杯高9厘米，口径6厘米。', '白瓷杯口径6厘米，带去拍摄。'),
        ('碗口多宽？', '实测口沿直径十一厘米。', '碗高约7厘米。'),
        ('窗帘到底有多宽', '窗帘宽一米六。', '窗帘下摆离地4厘米。'),
        ('木桌桌板有多厚', '桌板长宽各80厘米，厚3厘米。', '木桌宽度80厘米。'),
        ('盒子直径多少毫米', '盒子也按18厘米买的。', '盒子深度只有3厘米。'),
        ('做吐司要加几克水？', '吐司，糖称了5克。另加水150克。', '吐司的水温用38度。糖放了5克，揉匀。'),
        ('要加多少毫升牛奶？', '牛奶先煮开。用量150毫升。', '牛奶开了以后放凉。香草精倒了2毫升。'),
        ('洗照片要多少克显影粉？', '显影粉在柜里。下一行补记，五十克。', '显影粉要最后放。清水加了500克。'),
      ]) {
        final shape = SearchAnswerEvidence.forQuery(question)!;
        expect(
          shape.hasValue(right, question: question),
          isTrue,
          reason: question,
        );
        expect(
          shape.hasValue(wrong, question: question),
          isFalse,
          reason: question,
        );
      }
    },
  );

  test('questions about a sum of money do not require item counts', () {
    for (final question in [
      '打印东西一共花了多少',
      '补漆人工总共付多少',
      '上次买的柑橘整箱一共多少',
      '工费是多少钱，贴了几张纸',
      '周日徒步走了多少公里，花了几小时？',
      '列出哪几点需要核实',
      '前几天讨论的录音方案',
      '那几次会议改了什么',
      '最近几个月跟进的产品方向',
      '帮我找上次的前几页内容',
      '这几天都去过什么地方',
    ]) {
      expect(SearchAnswerEvidence.forQuery(question), isNull, reason: question);
    }
    expect(
      SearchAnswerEvidence.forQuery('一共给几个人发了奖品'),
      SearchAnswerEvidence.totalCount,
    );
    expect(SearchAnswerEvidence.totalCount.hasValue('每队给一个'), isFalse);
  });

  test(
    'short numeric phrases and technical spelling survive both search paths',
    () async {
      final home = await Directory.systemTemp.createTemp('nx-quantity-');
      final day = DateTime.utc(2026, 6, 8, 12);
      final book = await Notebook.open(
        home,
        clock: () => day,
        deferMaintenance: true,
      );
      final model = _SameTopic();
      try {
        Future<String> add(String content) async {
          final id = (await book.saveText(content)).id;
          expect(await book.index(id, model), isTrue);
          return id;
        }

        const q = '输入结束后延迟多久再刷屏';
        final first = await add('停止输入 120ms 以后重绘。');
        final second = await add('键盘试验延迟 ８０ 毫秒才刷新。');
        final other = await add('屏幕尺寸 12 英寸。');
        final literal = await add(q);
        await book.repository.waitForSearchIndex();
        for (final range in [null, day]) {
          final query = SearchQuery(text: q, from: range, to: range);
          final results = await book.searchPage(query, embedder: model);
          expect(results.knownTotal, 3);
          expect(results.entries.first.id, literal);
          expect(
            results.entries.map((e) => e.id),
            containsAll([first, second]),
          );
        }
        final expanded = await book.searchPage(
          SearchQuery(text: q, matchMode: SearchMatchMode.related),
          embedder: model,
        );
        expect(expanded.entries.map((e) => e.id), contains(other));
        final offline = await book.searchPage(SearchQuery(text: q));
        expect(offline.entries.single.id, literal);
      } finally {
        await book.close();
        await home.delete(recursive: true);
      }
    },
  );
}
