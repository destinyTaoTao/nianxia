import 'package:flutter_test/flutter_test.dart';
import 'package:nianxia/domain/search_fact_context.dart';
import 'package:nianxia/domain/search_price_ownership.dart';
import 'package:nianxia/domain/search_semantic_evidence.dart';

void main() {
  test(
    'a named shop alone is insufficient support for a specific purchase',
    () {
      for (final (query, wrong, right) in [
        ('枫桥水果摊的奶油草莓多少钱一斤？', '枫桥水果摊，店主给我切了一盒西瓜，收了十五元。', '枫桥水果摊，草莓大果装每斤18元。'),
        ('湖滨烘焙店芝士餐包一个多少钱？', '湖滨烘焙店今天拿了牛角包，付了7块。', '湖滨烘焙店的全麦芝士小餐包6元。'),
        ('鼎丰早餐的菌菇肉饼一份是9元吗？', '鼎丰早餐铺，拿走两个大包子，刚好9块钱。', '鼎丰早餐的肉饼今天特价9元。'),
        ('山林五金店的黑色胶带怎么卖？', '山林五金店管钳一把18元，留着修水龙头。', '山林五金店，绝缘胶带每卷5元。'),
        ('西桥书摊的水彩动物教程卖多少元？', '西桥书摊，拿了绘本，老板收39元。', '西桥书摊的动物折纸和水彩教程，一样都是24块。'),
      ]) {
        final filter = semanticEvidenceFor(query);
        expect(filter?.call(wrong, .68), isFalse, reason: query);
        expect(filter?.call(right, .68), isTrue, reason: query);
      }
    },
  );

  test(
    'short queries, aliases, explanatory notes and shared bills stay eligible',
    () {
      for (final (q, body) in [
        ('荷花菜站那天一斤马蹄要六块八吗？', '荷花菜站买了荸荠，过秤每斤6块8。'),
        ('茉莉水果摊进口车厘子多少钱？', '茉莉水果摊，樱桃一斤38元。'),
        ('江南菜场新鲜洋柿子多少钱', '江南菜场，西红柿一袋八块。'),
        ('河滨杂货店的软毛清扫器多少钱？', '河滨杂货店，收据上简称鹿尾，写的是19元。'),
        ('西桥百货店家用保鲜盒怎么卖？', '西桥百货店，一起打包的东西合计47元。'),
        ('青叶果摊西瓜要几元？', '青叶果摊，黑美人6元一斤。'),
        ('海港果摊深紫提子多少钱？', '海港果摊，葡萄每斤12块。'),
        ('雨江面包店芝士餐包多少钱？', '雨江面包店，奶酪面包一只9元。'),
        ('青野杂货店绿色钢笔一支多少钱？', '青野杂货店，付款17元。'),
        ('青野杂货店绿色钢笔一支多少钱？', '青野杂货店，付款十七元。'),
        ('白马书店送书活动来了多少人？', '白马书店，报名费20元，最后8位读者赶到。'),
        ('桐林五金店配钥匙的工费是多少？', '桐林五金店，照着样子刻了一把，收8元。'),
        ('中关村的视力检查收费多少？', '中关村的眼科诊所，验光20元。'),
        ('青盛汽车店补漆和清洗都多少钱？', '青盛汽车店，打蜡120元。'),
        ('花间布店大红印花布多少钱？', '花间布店，收据写的是红底布18元，棉麻料28元。'),
      ]) {
        expect(
          SearchFactContext.forQuery(q, asksValue: true)?.permits(body, .67) ??
              true,
          isTrue,
          reason: q,
        );
      }
      expect(
        SearchFactContext.forQuery(
          '海湾水果摊奶油草莓多少钱？',
          asksValue: true,
        )?.permits('海湾水果摊，白桃19元。', .66),
        isFalse,
      );
      final filter = SearchFactContext.forQuery(
        '天禾香料店白色小茴香多少钱？',
        asksValue: true,
      )!;
      expect(filter.permits('天禾香料店，店员说用孜然代替。', .67), isTrue);
      expect(filter.permits('天禾香料店，豆蔻的标价8元。', .91), isTrue);
    },
  );

  test('a short receipt verb keeps the owner of a single charge', () {
    final dumpling = SearchPriceOwnership.forQuery('巷口小馆的煎饺要几块钱？')!;
    expect(dumpling.permits('小份红油抄手开了十四块八。'), isFalse);
    expect(dumpling.permits('馄饨收了12块。'), isFalse);
    expect(dumpling.permits('锅贴开了14元。'), isTrue);
    expect(dumpling.permits('馄饨和锅贴一起收了24块。'), isTrue);
    expect(dumpling.permits('馄饨旁边的那份小吃，开了14元。'), isTrue);
  });
}
