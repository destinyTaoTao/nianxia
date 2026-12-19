import 'package:flutter_test/flutter_test.dart';
import 'package:nianxia/domain/search_price_ownership.dart';

void main() {
  void permits(String query, String body, bool allowed) {
    final evidence = SearchPriceOwnership.forQuery(query);
    expect(evidence, isNotNull, reason: query);
    expect(evidence!.permits(body), allowed, reason: '$query — $body');
  }

  test(
    'an incidental mention after checkout cannot inherit a single charge',
    () {
      for (final (paid, seen, note) in [
        ('H 215 B', 'h215a', '取了 H-215B 的手柄，维修收 27 元。H215-A 的手柄也试了下。'),
        (
          'Kora 5 Lite',
          'Kora-5-Pro',
          'Kora5 Lite 的屏幕换完了，花了68元。Kora 5 Pro 也带过去量了尺寸。',
        ),
        ('B31 07 号', 'B31 08 号', '修好 B31-07 号箱的门扣，结了55元。B31-08 号箱的锁我带回去。'),
        ('右侧', '左手边', '右边的鞋架重装，交了45元。左边鞋架也问了问有没有货。'),
        ('蓝色', '米白', '深蓝椅套拆了重缝，花了14元。米白色的椅套带回家。'),
        ('一楼', '二楼', '一楼卷帘装回原位，付了 80 元。二楼的卷帘也比了一下。'),
        ('后轮', '前胎', '后胎补好，扫给老板22元。前轮还有点响。'),
      ]) {
        permits('$seen 那个维修花多少？', note, false);
        permits('$paid 那个维修花多少？', note, true);
      }
    },
  );

  test('a receipt can abbreviate the version of an identified product', () {
    const note = 'Ley 48 Max 和 Ley48 Mini 的电池都检测过了。付款45元，备注写的 Max 电池检测。';
    permits('LEY-48 MINI 的电池检测花多少钱？', note, false);
    permits('Ley48Max 的电池检测花多少钱？', note, true);
    permits('Ley48 的电池检测花多少钱？', note, true);
  });

  test('unresolved, shared, corrected or multiple charges keep both items', () {
    const query = 'E-12 Plus 显示器校色花多少钱？';
    for (final note in [
      'E12 MINI 和 E12 Plus 一起做校色，付了55元。',
      'E12 MINI 校色55元。E12 Plus 按相同的单价。',
      'E12 Mini 显示器校色收了55元。更正，那笔其实是 E12 Plus 的。',
      'E12 Mini 校色55元。E12 Plus 付了65元。',
      'E12 Mini 校色55元。E12 Plus 付了65。',
      'E12 校色55元。E12 Plus 的电源线带回家了。',
      'E12 Mini 拿回家了。E12 Plus 付了55元。',
      'E12 Plus 校色，原先备选 E12 Mini 的架子也拿来试了，收55元。',
    ]) {
      permits(query, note, true);
    }
    permits('右侧鞋柜装配多少钱？', '装鞋柜结了35元。先从左边进，右边放工具。', true);
    permits('前轮补胎多少钱？', '后轮和前轮一起补胎，收了25元。', true);
    permits('一楼门锁维修多少钱？', '1楼的门锁维修付了30元。一楼门锁周末再去取。', true);
    permits('二楼门锁维修多少钱？', '在一楼结账，缴费30元。修的就是二楼门锁。', true);
  });

  test('a price can follow an item as a shorthand or use its alias', () {
    for (final (query, note) in [
      ('泡沫箱的滑轮调平收多少工钱？', '泡沫箱的滑轮调平后顺多了。师傅收我 33 元。'),
      ('K10S 的柜门更换铰链花了多少？', 'K-10S 的铰链松了。换了新合页，这笔一共64元。'),
      ('菜场的鱼丸要多少钱？', '这边都管鱼丸叫鱼圆。新鲜鱼圆每份15元。'),
      ('小摊的菜团一份多少钱？', '小摊上的菜团，捞一份是五块五。'),
      ('那根铜轴的零售价多少钱？', '工具箱里的铜轴，长柄那根的零售价 25元。'),
      ('大门上面那张窗花是6.8元吗？', '窗花摊的样品。大门那张，6元8角。'),
      ('仓库的橡胶圈换新要多少钱？', '仓库用的橡胶圈老化了，换新圈付了23块。'),
    ]) {
      permits(query, note, true);
    }
    permits('胶带多少钱？', '胶带放回去。剪子也叫剪刀，买了剪刀17元。', false);
    permits('铜轴多少钱？', '铜轴先放回去了，旁边的钢轴实付17元。', false);
  });
}
