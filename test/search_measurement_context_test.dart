import 'package:flutter_test/flutter_test.dart';
import 'package:nianxia/domain/search_semantic_evidence.dart';

void main() {
  test(
    'one machine setting may apply to the following load in the same note',
    () {
      for (final (question, covered, unrelated) in [
        ('烘苹果干用多少度', '干燥箱我设成了六十度，最上层是苹果干，下面放梨片。', '橘皮六十度，苹果干还没烘。'),
        ('烤榛子仁的温度是多少？', '烤箱提前预热到150℃，榛子仁摊开铺满一盘。', '烤箱预热到 120 度烤南瓜。榛子仁的温度我忘记了。'),
        (
          '实验里的绿豆芽在几度培养？',
          '把恒温箱调到 28 度。里面留给绿豆芽，外层还有一盘黄豆。',
          '把恒温箱调到 28 度发黄豆。绿豆芽要另设温度。',
        ),
        ('烘掉水分的香菇片温度定多少', '风炉温度设为45℃，放入香菇片。', '两条线单独分区加热，先把萝卜那台调到四十度。香菇片用另一台。'),
      ]) {
        final filter = semanticEvidenceFor(question);
        expect(
          filter?.call(covered, .78),
          isTrue,
          reason: '$question — $covered',
        );
        expect(
          filter?.call(unrelated, .78),
          isFalse,
          reason: '$question — $unrelated',
        );
      }
    },
  );

  test('weak matches need more than a shared unit and thermal action', () {
    for (final (question, covered, other) in [
      ('做奶皮那锅最后煮到多少度？', '牛奶在小锅里煮到 82℃，关掉火。', '卤水煮到95度就关火。'),
      ('那批瓷盘胚最终烧到多少度', '盘子有裂痕，后来还是烧到了 1250℃。', '热水器烧到六十度。'),
      ('外层布套消毒水要加热到多少度', '处理棉布的水加热到80度。', '加热到70度的是上次的咖啡。'),
    ]) {
      final filter = semanticEvidenceFor(question);
      expect(
        filter?.call(covered, .62),
        isTrue,
        reason: '$question — $covered',
      );
      expect(filter?.call(other, .62), isFalse, reason: '$question — $other');
    }
  });

  test('short questions and explicit shared amounts stay eligible', () {
    for (final (q, body) in [
      ('水煮到多少度？', '煮到九十度，冒小泡就行。'),
      ('冻到多少度？', '冻到零下二十度。'),
      ('拌面加几勺芝麻酱', '花生酱两勺，芝麻酱也用同样的量。'),
      ('拌饭要加几勺蛋黄酱', '蛋黄酱，先舀一大勺。'),
      ('煮姜茶用几杯水', '姜茶需要两杯水。'),
      ('准备几杯美式', '给客人准备了三杯美式。'),
    ]) {
      expect(
        semanticEvidenceFor(q)?.call(body, .62),
        isTrue,
        reason: '$q — $body',
      );
    }
  });

  test('a spoonful or cup is not a time, jar or another ingredient', () {
    for (final (question, covered, unrelated) in [
      ('调凉菜的汁水要放几勺麻酱', '调汁放了两大勺麻酱。', '柜子里剩半瓶芝麻油。今天做凉菜，先把麻酱化开。'),
      ('做可可饮料加多少茶匙白糖？', '可可粉放一勺，白糖加半小匙。', '可可粉两茶匙，白糖加多少还没决定。'),
      ('捏饭团拌了几勺肉松？', '饭团里肉松一勺半。', '蛋黄酱两勺，肉松搁一边。'),
      ('调汤的时候盐放几勺？', '调汤不用放盐，酱里有。', '调汤放点盐，先等它煮五分钟。'),
      ('炖饭要加几杯高汤', '高汤两杯，慢慢煮。', '炖饭加了洋葱，倒进去一锅高汤。'),
      ('这锅汤倒几汤匙米酒', '米酒和醋都是两勺。', '米酒放在旁边，胡椒粉加了一小勺。'),
      ('烘焙要用几勺杏仁粉', '杏仁粉，先放三勺，看看稠度。', '杏仁粉还有三袋，在橱柜里。'),
    ]) {
      final filter = semanticEvidenceFor(question);
      expect(
        filter?.call(covered, .85),
        isTrue,
        reason: '$question — $covered',
      );
      expect(
        filter?.call(unrelated, .85),
        isFalse,
        reason: '$question — $unrelated',
      );
    }
  });
}
