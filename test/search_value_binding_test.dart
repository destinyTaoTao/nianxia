import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:nianxia/app/notebook.dart';
import 'package:nianxia/domain/ports.dart';
import 'package:nianxia/domain/search_page.dart';
import 'package:nianxia/domain/search_price_ownership.dart';
import 'package:nianxia/domain/search_value_binding.dart';
import 'package:nianxia/domain/search_value_claim.dart';

class _EqualVectors implements Embedder {
  @override
  Future<List<double>> embed(String text, {required bool query}) async => [
    1,
    0,
  ];
}

void main() {
  test('元 inside a noun cannot create a claim about a payment', () {
    for (final q in ['三元素指什么？', '二元组怎么存？', '一元二次方程的系数是多少？', '多元函数和二元函数的区别？']) {
      expect(SearchValueClaim.forQuery(q), isNull, reason: q);
    }
    expect(SearchValueClaim.forQuery('车票是五十元吗？'), isNotNull);
  });

  late Directory home;
  late Notebook book;
  final model = _EqualVectors();
  final day = DateTime.utc(2026, 5, 16, 13);

  setUp(() async {
    home = await Directory.systemTemp.createTemp('nx-value-binding-');
    book = await Notebook.open(home, clock: () => day, deferMaintenance: true);
  });

  tearDown(() async {
    await book.close();
    await home.delete(recursive: true);
  });

  Future<String> add(String body) async {
    final record = await book.saveText(body);
    expect(await book.index(record.id, model), isTrue);
    return record.id;
  }

  test(
    'a later finish does not inherit the previous operation charge',
    () async {
      final filled = await add('收银台面的缺口刮平补腻子，腻子偏白。账单上这道填补总共九十五元。台面后来刷了一遍罩面漆。');
      final polished = await add('给树脂棋马用细砂做表面抛光，加工结算四十二元；尾上退色处抹了一点灰漆。');
      final painted = await add('修了收银台面，重新补涂一层清漆。只这一道在工单上实收80元。');
      await book.repository.waitForSearchIndex();
      final page = await book.searchPage(
        SearchQuery(text: '给收银台面涂罩面漆那一遍收多少加工费？', from: day, to: day),
        embedder: model,
      );
      expect(page.entries.map((hit) => hit.id), [painted]);
      final related = await book.searchPage(
        SearchQuery(
          text: '给收银台面涂罩面漆那一遍收多少加工费？',
          matchMode: SearchMatchMode.related,
        ),
        embedder: model,
      );
      expect(
        related.entries.map((hit) => hit.id),
        containsAll([filled, polished]),
      );
    },
  );

  test('a cleaning charge belongs to the named workpiece', () {
    final price = SearchPriceOwnership.forQuery('把那副百叶片一条条刷洗掉灰，整副收费多少钱？')!;
    expect(
      price.permits('百叶店把窗帘的拉绳扣卸下，换成塑胶扣。手机收到这道换件的收据，配件加手工共五十八元。叶片后来各洗了一遍。'),
      isFalse,
    );
    expect(price.permits('藤编矮凳的可拆洗坐兜，洗完在单上记二十一元。'), isFalse);
    expect(price.permits('百叶帘从窗顶拆了下来，拆洗洗净后在单上记二十一元。'), isTrue);
  });

  test('the same work on two objects keeps its own billed amount', () {
    const cases = [
      (
        '给自行车行李架补焊要多少工费？',
        '园艺铁架有两处角接缝断了，夹好后重新点焊。完工单写铁架焊接费，这一栏标七十四元。自行车尾架松动的细管也替我补焊了。',
        '给花园铁架把角上的裂缝焊牢多少钱？',
      ),
      (
        '带铃铛的银手镯内侧去掉毛刺要多少？',
        '店员给刻了水纹的戒指去掉内圈毛刺。分饰品登记，戒指那一栏的工钱合计二十六元。带铃铛的银镯内缘也打磨去毛刺了。',
        '把水纹银指环上扎手的地方磨掉要多少人工？',
      ),
      (
        '米白那件夹克把袖口裁短多少钱？',
        '米白夹克袖口也截短了。深蓝夹克袖口裁短两指，账单上深蓝夹克这道剪短的工钱是五十元。',
        '那件深蓝外套把袖口改短花多少钱？',
      ),
      (
        'Z17 型打印机更换齿轮要多少钱？',
        '账单上写 Z12 打印机更换送纸齿轮工费六十元。Z17 打印机也换了同规格的齿轮。',
        'z12 那台印表机换进纸轮花多少钱？',
      ),
      (
        '右边那扇木门上清漆多少钱？',
        '左边那扇木门先补刷了一层清漆。取件扫了六十元。右侧的木门也涂了清漆。',
        '左侧木门补涂一遍罩面漆是什么价？',
      ),
      (
        '浅白小外搭的腰围往内改一圈多少钱？',
        '把苔绿连衣裙腰身收窄，收了三十二元六角，比上午自己别的地方松一点。浅白坎肩的腰线也往里收了一点。',
        '苔绿色裙子腰线收进去要多少钱？',
      ),
    ];
    for (final (other, note, requested) in cases) {
      expect(
        SearchPriceOwnership.forQuery(other)?.permits(note),
        isFalse,
        reason: other,
      );
      final price = SearchPriceOwnership.forQuery(requested);
      expect(price == null || price.permits(note), isTrue, reason: requested);
    }
  });

  test('part changes, dusting and filling name the work being paid', () {
    const cases = [
      (
        '给口风琴把键盘里的灰扫掉多少钱？',
        '给学生口风琴换了一节软吹管。这台琴换吹管连材料16.5元。键缝里的干灰也刷掉了。',
        '学生口风琴更换进气的软管多少钱？',
      ),
      (
        '新电视架上打两组墙洞，手工多少钱？',
        '旧电视架拆了，原来四个螺丝孔用修墙粉堵平工费57元。新架靠左又打了两组孔。',
        '旧电视架留下的螺钉孔填平多少钱？',
      ),
      ('换手摇铃的木柄工料是24元吗？', '铜片手摇铃清过绿锈，清理实付24元。木握杆也换成了新柄。', '小铜铃清除表面铜锈花多少钱？'),
    ];
    for (final (other, note, requested) in cases) {
      expect(
        SearchPriceOwnership.forQuery(other)?.permits(note),
        isFalse,
        reason: other,
      );
      final price = SearchPriceOwnership.forQuery(requested);
      expect(price == null || price.permits(note), isTrue, reason: requested);
    }
  });

  test('joint or ambiguous workpiece prices remain discoverable', () {
    final z17 = SearchPriceOwnership.forQuery('Z17 打印机更换齿轮多少钱？')!;
    const notes = [
      'Z12 和 Z17 两台打印机一起更换齿轮，实付六十元。',
      'Z12 打印机的齿轮换新收了六十元，Z17 换轮也是一个价。',
      '用 Z12 打印机的备用轮给 Z17 打印机更换齿轮，实付六十元。',
      '给 Z12 打印机换齿轮六十元。更正，这笔款是 Z17 的。',
      'Z12 是小票抬头，店里给 Z17 印表机更换走纸轮工费60元。',
    ];
    for (final note in notes) {
      expect(z17.permits(note), isTrue, reason: note);
    }
    final door = SearchPriceOwnership.forQuery('右侧木门上清漆多少钱？')!;
    expect(door.permits('给木门刷清漆收六十元。先从左边搬进来，放到右边等晾干。'), isTrue);
  });

  test(
    'a named model variant keeps its own receipt across spelling changes',
    () {
      const note = 'M-250 Plus 音乐播放器的音量旋钮寄回维修，明细单上写实收61元。';
      for (final query in [
        'm250 plus 随身听修调音转盘多少钱？',
        'M250Plus 掌上播放器修音量拨轮收了几块？',
      ]) {
        expect(
          SearchPriceOwnership.forQuery(query)?.permits(note),
          isTrue,
          reason: query,
        );
      }
      final other = SearchPriceOwnership.forQuery('M250 Max 调音旋钮维修付了多少钱？')!;
      expect(other.permits(note), isFalse);
      expect(
        SearchPriceOwnership.forQuery('M-250 播放器修旋钮要多少钱？')!
            .permits('M-250 Plus 播放器修旋钮实收61元。'),
        isTrue,
      );
      expect(other.permits('M-250 Plus 音乐播放器维修收了61元，M250 Max 也按同价。'), isTrue);
      expect(other.permits('M-250 播放器寄回修音量旋钮，小票收61元。'), isTrue);
      expect(other.permits('M-250 Plus 报修。核对是 M250 Max，最后维修花61元。'), isTrue);
    },
  );

  test('a receipt can select one object after the same work on two', () {
    const cases = [
      (
        '蓝色折叠车的坐垫重新包皮多少钱？',
        '红色公路车的坐垫和蓝色折叠车的坐垫都重新包了皮。小票只写了红车座，实付68元。',
        '红色公路车车座换皮花了多少钱？',
      ),
      (
        '灰色长柄雨伞换伞骨收了多少？',
        '灰色长柄雨伞和海蓝折叠伞都换了伞骨。灰伞已取。店主另外发了海蓝那把的收款单，换骨付了18元。',
        '海蓝折伞换撑条是18元吗？',
      ),
      (
        'KM-308咖啡机更换密封圈收费多少？',
        'KM-510和KM-308两台咖啡机都换了密封圈。扫码付了74元。回家看了一眼小票，机器型号写的510。',
        'KM-510换密封胶环花了多少钱？',
      ),
      (
        '厨房的推拉窗贴隔热膜花多少钱？',
        '厨房推拉窗贴了隔热膜，客厅落地窗也贴了。收据上房间标的是客厅，贴隔热膜收126元。',
        '客厅落地窗贴防晒膜多少钱？',
      ),
      ('左后轮补胎那张小票是多少？', '补了右后轮和左后轮的钉眼。修车铺给右后那只单独开了票，收40元。', '右后边的轮胎补钉眼花了多少钱？'),
      (
        'K87机械键盘换轴收了22元吗？',
        'K68和K87两块机械键盘都换了一颗轴。收据上写着K68，换轴22元。',
        'K68 换机械开关是多少钱？',
      ),
      (
        '面包车左前门更换锁胆的工钱是多少？',
        '面包车左前门和尾门都换了锁芯。尾门的锁胆单结，工钱90元。',
        '面包车后部尾门更新锁芯花了多少钱？',
      ),
      (
        '标签机清理胶辊上的黏胶那单是不是30元？',
        '标签机和塑封机的胶辊都做了除胶清洁。转账一共30元。聊天里说这是塑封机清胶那单。',
        '塑封机的滚筒去残胶多少钱？',
      ),
      (
        '循扇更换启动电容是多少钱？',
        '浴室排风扇（票上写排扇）和落地循环扇（写循扇）都换了启动电容。排扇那行填36元。',
        '卫生间换气扇更换起动电容花了多少？',
      ),
    ];
    final incorrect = <String>[];
    for (final (other, note, requested) in cases) {
      if (SearchPriceOwnership.forQuery(other)?.permits(note) != false) {
        incorrect.add(other);
      }
      if (SearchPriceOwnership.forQuery(requested)?.permits(note) == false) {
        incorrect.add(requested);
      }
    }
    expect(incorrect, isEmpty);
  });

  test(
    'an explicit receipt still identifies unfamiliar work and bare amounts',
    () {
      const cases = [
        (
          '木头竖笛的管节重塞软木收了几块？',
          '黑管和木竖笛的管节软木都让琴行换过。收据：黑管 上节软木 65。',
          '单簧管上节木塞处理花多少钱？',
        ),
        (
          '旧糖罐开排水眼多少钱一回？',
          '长陶花盆和闲置的糖罐都在底部钻了孔。小票仅一行：长陶盆 底孔×2 18.00。',
          '长方陶盆底部开泄水眼是多少钱？',
        ),
        (
          '鱼池循环泵重新装防漏油封要多少工钱？',
          '鱼池循环泵和菜地抽水泵都换了轴封。给机修铺转了55，老板说这笔是菜地泵的油封工钱。',
          '菜园水泵的密封圈更换花了多少钱？',
        ),
        (
          '送餐的保温包重新压接缝多少钱？',
          '电动车雨披和外卖保温包都过了一遍热封机。微信付的28块，备注是绿雨披缝口。',
          '电瓶车防雨斗篷把缝压严花了多少钱？',
        ),
        (
          '露营保冷箱外壳补一遍哑光黑多少钱？',
          '摩托车尾箱外壳和露营保冷箱都补喷了哑光黑。付款明细里有一笔115，他说那笔对应的是摩托后箱壳的喷漆。',
          '机车后备箱外壳补黑色消光漆多少钱？',
        ),
      ];
      final lost = <String>[];
      for (final (other, note, requested) in cases) {
        if (SearchPriceOwnership.forQuery(other)?.permits(note) != false) {
          lost.add(other);
        }
        if (SearchPriceOwnership.forQuery(requested)?.permits(note) == false) {
          lost.add(requested);
        }
      }
      expect(lost, isEmpty);
    },
  );

  test('a named billing line binds aliases and following payments', () {
    final drill = SearchPriceOwnership.forQuery('陶盆重新钻排水孔手工多少钱？')!;
    expect(drill.permits('盆底先重钻两个排水孔。下午重新覆釉。补面那笔收28元。'), isFalse);
    expect(drill.permits('在花盆底新打了两个排水孔。开孔这项花28。'), isTrue);
    final strings = SearchPriceOwnership.forQuery('木吉他整套换弦是55元吗？')!;
    expect(strings.permits('木吉他送去换了一套弦。师傅后来把凸出来的品丝磨平。这个找平活收55元。'), isFalse);
    expect(strings.permits('琴身先打磨过。师傅后给整把琴更换琴弦，工钱55元。'), isTrue);
    final ring = SearchPriceOwnership.forQuery('老戒指扩圈的工费是多少？')!;
    expect(ring.permits('照指围把圈口撑大了。取件前改做哑面，表面这道活花35。'), isFalse);
    expect(ring.permits('戒指最先磨成哑样，另按指围把圈口撑大。调整圈口那项花35。'), isTrue);
    final coffee = SearchPriceOwnership.forQuery('手压咖啡机除水垢多少钱一回？')!;
    expect(coffee.permits('旧咖啡机漏水，送去换了密封胶圈，取机扫了49块。'), isFalse);
    expect(coffee.permits('手压咖啡机先换了胶圈，后把积垢做了清洗。取机扫了49块。'), isTrue);
  });

  test('an unresolved or shared price still supports the possible work', () {
    final paint = SearchPriceOwnership.forQuery('木架涂一遍清漆多少钱？')!;
    expect(paint.permits('木架补腻子并补刷了漆，两项合收95元。'), isTrue);
    expect(paint.permits('木架抛光42元；台脚后来补涂灰漆，另付12整。'), isTrue);
    expect(paint.permits('42元算上清漆。原先做的是抛光。'), isTrue);
    expect(paint.permits('木架先砂纸抛光。收了42元的那个其实是后面的补漆。'), isTrue);
    expect(paint.permits('木架抛光42元，另外一笔是台脚。'), isTrue);
    expect(paint.permits('木架抛光，付了42元。这笔钱算到刷漆上。'), isTrue);
    final wash = SearchPriceOwnership.forQuery('拆洗百叶片多少钱？')!;
    expect(wash.permits('桌边是凳套，叶扇已经拆洗，收费21元。'), isTrue);
    final blanket = SearchPriceOwnership.forQuery('毛毯清洗多少钱？')!;
    expect(blanket.permits('工位上还放着床单，绒毯洗净收了60元。'), isTrue);
    final lamp = SearchPriceOwnership.forQuery('台灯换件多少钱？')!;
    expect(lamp.permits('用吸顶灯的备用开关给桌面灯换件，工费30元。'), isTrue);
    final weld = SearchPriceOwnership.forQuery('铁架补焊多少钱？')!;
    expect(weld.permits('铁架补焊跟桌腿换件同样收费。桌腿换件实付40元。'), isTrue);
    expect(weld.permits('桌腿换件实付40元。铁架补焊给了五十现金。'), isTrue);
    final filling = SearchPriceOwnership.forQuery('用腻子找平缺口收了多少钱？')!;
    expect(
      filling.permits('台面的缺口先刮平补腻子，腻子颜色发白。账单上这道填补总共九十五元。台面后来还刷了一遍罩面漆。'),
      isTrue,
    );
    expect(
      SearchPriceOwnership.forQuery('杉巷修理台面用腻子找平缺口收了多少钱？')!
          .permits('杉巷修理台面的缺口先刮平补腻子，腻子颜色发白。账单上这道填补总共九十五元。台面后来还刷了一遍罩面漆。'),
      isTrue,
    );
  });

  test(
    'an unknown textile or service requires compatible priced evidence',
    () async {
      final poly = await add('织料坊买的是蓝白细纹聚酯纤维布，二十一元一米，裁了三米。');
      final ramie = await add('织料坊的苧麻交错斜纹布，单价三十八元一米。');
      final trim = await add('灯杉裁缝把牛仔下装裁短两指，再沿边锁线。这次收20块。');
      final zipper = await add('灯杉裁缝给旧外套更换拉锁，工钱28元。');
      await book.repository.waitForSearchIndex();
      final textile = await book.searchPage(
        SearchQuery(text: '苎麻斜纹布一米也是21块吗？'),
        embedder: model,
      );
      expect(textile.entries.map((e) => e.id), isNot(contains(poly)));
      expect(textile.entries.map((e) => e.id), contains(ramie));
      final operation = await book.searchPage(
        SearchQuery(text: '换外套拉链收多少人工？', from: day, to: day),
        embedder: model,
      );
      expect(operation.entries.map((e) => e.id), isNot(contains(trim)));
      expect(operation.entries.map((e) => e.id), contains(zipper));
    },
  );

  test(
    'charged operations use their local context and keep compatible aliases',
    () {
      final wheel = SearchPriceOwnership.forQuery('换那把书桌椅的脚轮收多少钱一个？')!;
      expect(wheel.permits('书桌旁那把坐具的人造革起泡，拆了旧表面，重新蒙皮。上门完工扫了130块。'), isFalse);
      expect(wheel.permits('椅子底下替换了滚动小轮，工费90元。'), isTrue);
      final mirror = SearchPriceOwnership.forQuery('给墙上装挂镜要多少钱？')!;
      expect(mirror.permits('师傅照旧铜片的齿槽新刻了一枚，给了9元。'), isFalse);
      expect(mirror.permits('在过道墙面安装穿衣镜，实收90元。'), isTrue);
      final cloth = SearchPriceOwnership.forQuery('苎麻布多少钱一米？')!;
      expect(cloth.permits('苧麻和涤纶混纺这一款，实收18元一米。'), isTrue);
      expect(cloth.permits('涤纶制柜帘20元 苧麻制柜帘28元。'), isTrue);
      expect(cloth.permits('坐下先问过棉布。后面老板补说这是39元。'), isTrue);
      final bench = SearchPriceOwnership.forQuery('琴凳重蒙多少钱？')!;
      expect(bench.permits('琴凳去年换过锁扣，今年坐垫重新裹布，实付180元。'), isTrue);
      expect(bench.permits('琴凳坐垫裹了新皮。去年换过锁扣。完工实付180元。'), isTrue);
      expect(bench.permits('琴凳重新贴了层皮，不用换锁扣，实付180元。'), isTrue);
      expect(bench.permits('换锁扣收费20元，琴凳重新裹皮另付180整。'), isTrue);
      final curtain = SearchPriceOwnership.forQuery('亚麻窗帘多少钱？')!;
      expect(curtain.permits('店里用涤纶布给柜台遮灰，linen窗帘售价80元。'), isTrue);
      final filling = SearchPriceOwnership.forQuery('清洗完重新塞羽绒多少钱？')!;
      expect(filling.permits('羽绒被填绒实付80元。'), isTrue);
    },
  );

  test(
    'an absent known product cannot borrow a different receipt price',
    () async {
      final pastry = await add('百乐早餐店拿了一份豆沙烧饼，付款6.8元。打包用蓝夹子。');
      final steamer = await add('厨具架上有竹蒸格和木铲。选的是矮脚蒸格，结账五十三块。');
      final tomato = await add('菜市场小票：西红柿每斤6元。');
      await book.repository.waitForSearchIndex();
      final missing = await book.searchPage(
        SearchQuery(text: '香蕉糯米包多少钱一份'),
        embedder: model,
      );
      expect(missing.entries.map((hit) => hit.id), isNot(contains(pastry)));
      expect(missing.entries.map((hit) => hit.id), isNot(contains(steamer)));
      expect(missing.entries, isEmpty);
      final alias = await book.searchPage(
        SearchQuery(text: '番茄的单价多少'),
        embedder: model,
      );
      expect(alias.entries.map((hit) => hit.id), contains(tomato));
    },
  );

  test(
    'the paid service or item stays distinct without matching characters',
    () {
      for (final (query, body) in [
        ('给细框镜架换转轴要多少钱？', '银边眼镜的鼻托换成软胶，人工加材料十八元。'),
        ('除毛滚筒多少钱？', '日用品：木柄衣刷17元，刷毛偏硬。'),
        ('装新的空调挡风板一次收25块吗？', '把白色落地扇送上四楼，师傅上楼费收二十五块。'),
        ('菠萝角和卷挨着放的那款什么价？', '面包窗口的咸奶酪卷趁热放进纸筒里，一支九块五。'),
        ('洗蓝色餐布一条是多少钱？', '送洗了奶黄色床单，清洗和烘干合收32元。'),
      ]) {
        final price = SearchPriceOwnership.forQuery(query);
        expect(price?.permits(body), isFalse, reason: query);
      }
    },
  );

  test('clearly different cover materials and work have separate prices', () {
    final cover = SearchPriceOwnership.forQuery('边长40厘米的钢化玻璃防尘罩也卖62吗？');
    expect(cover?.permits('模型罩是压克力板拼的，边长25厘米。一只62块。'), isFalse);
    final acrylic = SearchPriceOwnership.forQuery('亚克力陈列罩多少钱？')!;
    expect(acrylic.permits('压克力拼的透明罩，一只62块。'), isTrue);
    expect(acrylic.permits('有机玻璃罩一只62元。'), isTrue);
    final weld = SearchPriceOwnership.forQuery('把栏板开裂的焊缝补起来要多少钱？')!;
    expect(weld.permits('给楼道栏板去了浮漆、喷了一遍哑黑。这道表面活开了210元。'), isFalse);
    expect(weld.permits('栏板原先裂的位置做了补焊，完工实付54元。'), isTrue);
    final holes = SearchPriceOwnership.forQuery('矮柜重新开走线孔的手工费要多少？')!;
    expect(holes.permits('矮柜门的坏铰链拆下来换新的。付了54块。'), isFalse);
  });

  test('standalone unknown items and mixed charges stay discoverable', () {
    final tomato = SearchPriceOwnership.forQuery('番茄多少钱')!;
    expect(tomato.permits('菜市买了西红柿，每斤6元。'), isTrue);
    expect(tomato.permits('小票写的是红果，每斤6元。'), isTrue);
    expect(tomato.permits('菜摊那种红果和土豆合收8元。'), isTrue);
    expect(tomato.permits('红果和土豆一起拿，付款8元。'), isTrue);
    expect(tomato.permits('8元的东西结完账再把马铃薯装上。'), isTrue);
    expect(tomato.permits('土豆旁边那袋红果8元。'), isTrue);
    expect(tomato.permits('马铃薯4元 红果6元。'), isTrue);
    expect(tomato.permits('菜市挑了马铃薯，实付8元。'), isFalse);
    final apple = SearchPriceOwnership.forQuery('苹果多少钱')!;
    expect(apple.permits('比香蕉还甜的蛇果8元一斤。'), isTrue);
    expect(apple.permits('蛇果、香蕉合计10元。'), isTrue);
    final sweetPotato = SearchPriceOwnership.forQuery('红薯多少钱')!;
    expect(sweetPotato.permits('今天只买了白薯，土豆没买，结账6元。'), isTrue);
    final fries = SearchPriceOwnership.forQuery('买番茄时顺手买的薯条多少钱')!;
    expect(fries.permits('炸土豆条8元一袋。'), isTrue);
  });

  test('a rate follows the named item across a comma', () {
    const receipt = '果蔬摊靠里面一筐粉皮西红柿，当天每斤四块九毛。';
    expect(
      SearchPriceOwnership.forQuery('洋葱每斤要四块九吗？')?.permits(receipt),
      isFalse,
    );
    expect(
      SearchPriceOwnership.forQuery('番茄每斤要四块九吗？')?.permits(receipt),
      isTrue,
    );
    final sweetPotato = SearchPriceOwnership.forQuery('带泥的蜜薯是3.6一斤吗？');
    expect(sweetPotato?.permits('称了一袋浅黄皮土豆，价签每斤3元6角。'), isFalse);
    final beanCurd = SearchPriceOwnership.forQuery('豆腐干一袋什么价？');
    expect(beanCurd?.permits('拿了一瓶现磨豆乳，6.5元。'), isFalse);
  });

  test('a selected item can inherit a nearby receipt field', () {
    final price = SearchPriceOwnership.forQuery('秤杆右手那只铜砣实付54.6块对吗？')!;
    expect(price.permits('两个小铜砣表面一样。取走的是秤杆右边那个，备注的实收写伍拾肆元陆角整。'), isTrue);
  });

  test('a matching labor charge can be recorded separately from the item', () {
    final price = SearchPriceOwnership.forQuery('桥头打孔器的人工收6.5元吗？')!;
    expect(price.permits('桥头修打孔器。拿掉外壳看了齿轮，拆洗的人工最后按六元半入账。'), isTrue);
  });

  test('receipt aliases and prices before an item stay discoverable', () {
    expect(
      SearchPriceOwnership.forQuery('番茄多少钱')!.permits('菜市场小票，西红柿6元。'),
      isTrue,
    );
    final pastry = SearchPriceOwnership.forQuery('绿豆酥多少钱')!;
    expect(pastry.permits('售价：45元，绿豆酥一盒。'), isTrue);
    expect(pastry.permits('绿豆酥拿了一盒，老板算我40元。'), isTrue);
    final coffee = SearchPriceOwnership.forQuery('挂耳咖啡多少钱')!;
    expect(coffee.permits('挂耳咖啡下午补货。茶叶卖了六袋。咖啡一袋三十整。'), isTrue);
  });

  test('placeholders link to the right item without borrowing its price', () {
    const note = '榆堤买窗帘，最后挑的是深蓝遮光帘，阿妈说像夜车。那一幅是139元；透明帘挂到窗边才发现太薄。';
    expect(
      SearchPriceOwnership.forQuery('夜车那件窗帘是139块吗？')!.permits(note),
      isTrue,
    );
    expect(SearchPriceOwnership.forQuery('透明窗帘多少钱？')!.permits(note), isFalse);
    final tray = SearchPriceOwnership.forQuery('长花盆托盘九块五一个吗？')!;
    expect(tray.permits('长盆托盘\n单价：￥９.５\n陶土花牌用毛笔写名字。'), isTrue);
  });

  test('package references and rates can carry the requested price', () {
    final crisp = SearchPriceOwnership.forQuery('那袋番茄锅巴八块六一份吗？')!;
    expect(crisp.permits('今天拿了番茄味锅巴，扁塑料袋那款一份八元六角。'), isTrue);
    final piano = SearchPriceOwnership.forQuery('钟点租用立式琴要62块吗？')!;
    expect(piano.permits('房里用立式钢琴，每小时收62元。'), isTrue);
    final seeds = SearchPriceOwnership.forQuery('印了两片叶子的，多少钱？')!;
    expect(seeds.permits('罗勒那袋有两片叶子图样。种子袋外标的是七块整。'), isTrue);
  });

  test('a quantity-only continuation leaves the prior item as the owner', () {
    final price = SearchPriceOwnership.forQuery('辣圆串每份是十三块五吗？')!;
    expect(price.permits('摊上把明太子土豆串写成辣圆串，点了一份，¥13.5。海苔盒在拐角。'), isTrue);
  });

  test('bill fields, totals and unit-price sharing retain correct prices', () {
    for (final (query, body) in [
      ('米黄色那床单花三十二块吗？', '送洗了家里那条奶黄色床单，清洗和烘干合收32元。'),
      ('给球拍柄缠一层新手胶收多少工钱？', '给拍柄换防滑手胶，包工收了十六元。'),
      ('第二栏课表打孔是4.9吗？', '第一栏是复印，第二栏是替那本旧课表打孔，后面格里写的工费四元九角。'),
      ('没纸条那只壶套加肩绳也是6.2块吗？', '两个水壶套加肩绳，店员说两套收费同一个单价，纸条在沥青灰那只里，打了一行每个六块二。'),
      ('刚拿的洋红袋短杆六角，总付二十一元吗？', '并排放三款内六角。刚带走的是洋红封口那袋公制短杆，一袋装了两把，扫码总额21元。'),
    ]) {
      final price = SearchPriceOwnership.forQuery(query);
      expect(price == null || price.permits(body), isTrue, reason: query);
    }
  });

  test('price words and units after the item do not become the item', () {
    final rent = SearchPriceOwnership.forQuery('透明骰盅，要付租金多少钱？')!;
    expect(rent.permits('拿了两只透明骰盅给我们用。角落那张长桌每小时收二十九元。'), isFalse);
    final plum = SearchPriceOwnership.forQuery('盐水青梅，整盒多钱？')!;
    expect(plum.permits('一小筒盐渍青梅，圆筒拧着绿盖。柠檬姜片整袋13.80元。'), isFalse);
  });

  test(
    'a price belongs to its item even without a missing-price hint',
    () async {
      final breakfast = await add('槐巷早点。皮蛋粥卖九块五，油条从右边窗口取。');
      final receipt = await add('槐巷早点小票：皮蛋粥 9.5 元/碗。');
      final correct = await add('槐巷早点。刚出锅的油条一根卖三元。');
      await book.repository.waitForSearchIndex();
      for (final date in [null, day]) {
        final page = await book.searchPage(
          SearchQuery(text: '槐巷那根油条多少钱', from: date, to: date),
          embedder: model,
        );
        expect(page.entries.map((hit) => hit.id), [correct]);
        expect(page.knownTotal, 1);
      }
      final porridge = await book.searchPage(
        SearchQuery(text: '早上那碗皮蛋粥的售价是多少'),
        embedder: model,
      );
      expect(
        porridge.entries.map((hit) => hit.id),
        containsAll([breakfast, receipt]),
      );
      final related = await book.searchPage(
        SearchQuery(text: '槐巷那根油条多少钱', matchMode: SearchMatchMode.related),
        embedder: model,
      );
      expect(
        related.entries.map((hit) => hit.id),
        containsAll([breakfast, receipt]),
      );
    },
  );

  test(
    'an amount proposed without a currency unit still needs the right item',
    () async {
      final wrong = await add('渔桥修箱摊。修脚轮收了30元。伸缩拉杆还有点卡，师傅叫我换根短的。');
      final actual = await add('渔桥店换伸缩拉杆，最后只收了28元。');
      await book.repository.waitForSearchIndex();
      for (final query in ['伸缩拉杆换一支要多少钱', '渔桥伸缩拉杆要30吗？']) {
        final result = await book.searchPage(
          SearchQuery(text: query),
          embedder: model,
        );
        expect(result.entries.map((hit) => hit.id), [actual], reason: query);
      }
      final wheel = await book.searchPage(
        SearchQuery(text: '渔桥换箱子底轮是多少钱'),
        embedder: model,
      );
      expect(wheel.entries.map((hit) => hit.id), contains(wrong));
    },
  );

  test(
    'a different item price cannot stand in for the oil-stick price',
    () async {
      final otherPrice = await add('早点收了皮蛋粥九块五，油条另外算。');
      await add('南门早餐。米粥：8元；油条：2根。');
      final correct = await add('这回油条卖两块五一根，从窗口取。');
      await book.repository.waitForSearchIndex();
      for (final date in [null, day]) {
        final page = await book.searchPage(
          SearchQuery(text: '早餐那根油条单价多少', from: date, to: date),
          embedder: model,
        );
        expect(page.entries.map((hit) => hit.id), [correct]);
        expect(page.knownTotal, 1);
      }
      final related = await book.searchPage(
        SearchQuery(text: '早餐那根油条单价多少', matchMode: SearchMatchMode.related),
        embedder: model,
      );
      expect(related.entries.map((hit) => hit.id), contains(otherPrice));
    },
  );

  test('implicit, amended and multi-item prices retain their source', () async {
    final shorthand = await add('收据已发。拉坯补一节一百二，周日随到随练。');
    final later = await add('皮蛋粥九块五，油条另算，老板后来补说三块一根。');
    final both = await add('上回皮蛋粥九块五，油条另计。');
    await book.repository.waitForSearchIndex();
    for (final (question, id) in [
      ('拉坯补课一堂多少钱', shorthand),
      ('油条的售价是多少', later),
      ('皮蛋粥和油条多少钱', both),
    ]) {
      final page = await book.searchPage(
        SearchQuery(text: question),
        embedder: model,
      );
      expect(page.entries.map((hit) => hit.id), contains(id), reason: question);
    }
  });

  test(
    'a retry count or a batch size cannot answer a duration in milliseconds',
    () async {
      await add('失败消息最多 6 回，超过交给人工队列。');
      await add('回灌每批 500 条，间隔沿用上一稿。');
      final timed = await add('这次消息重放间隔设为250，字段是 retryDelayMs。');
      await book.repository.waitForSearchIndex();
      final page = await book.searchPage(
        SearchQuery(text: '重放之间要等多少毫秒'),
        embedder: model,
      );
      expect(page.entries.map((hit) => hit.id), [timed]);
      expect(page.knownTotal, 1);
    },
  );

  test('a weekday closure cannot borrow a different day’s timetable', () async {
    await add('青竹线通告：工作日西桥口末班 22:35，东场口 21:55。周六班次等场馆通知。');
    final correct = await add('补记，周六西桥口最晚那趟安排在晚上九点十分。');
    await book.repository.waitForSearchIndex();
    final page = await book.searchPage(
      SearchQuery(text: '青竹线周六从西桥口最后一班几点开'),
      embedder: model,
    );
    expect(page.entries.single.id, correct);
  });

  test('two prices in a receipt cannot answer the postponed item', () async {
    await add('周末买手冲的东西。滤纸 16，分享壶 52，陶瓷滤杯先留柜上，准备去试。');
    final correct = await add('单据补了一笔陶瓷滤杯，最后付四十，手感比旧的好。');
    await book.repository.waitForSearchIndex();
    final page = await book.searchPage(
      SearchQuery(text: '陶瓷滤杯那一件多少钱'),
      embedder: model,
    );
    expect(page.entries.single.id, correct);
  });

  test('shared price still supplies a value for the other item', () {
    final binding = SearchValueBinding.forQuery('绿茶多少钱')!;
    expect(binding.permits('绿茶1杯，红茶和它同价12元。'), isTrue);
  });

  test('a separate requested field can be answered by the same note', () {
    expect(SearchValueBinding.forQuery('发布会几点开始，蓝区门票多少钱'), isNull);
    expect(SearchValueBinding.forQuery('银色手机壳多少钱，蓝色手机壳多少钱'), isNull);
  });

  test('a shortened price label can refer to the requested item', () {
    final binding = SearchValueBinding.forQuery('银色手机壳多少钱')!;
    expect(binding.permits('银色手机壳未标价，手机壳10元。'), isTrue);
  });

  test('equivalent duration words and unitless timing keys still qualify', () {
    final binding = SearchValueBinding.forQuery('发酵大约多少分钟')!;
    expect(binding.permits('揉面两轮，发酵一刻钟再整形。'), isTrue);
    expect(binding.permits('面团翻折2次，waitMs=6000，盖布。'), isTrue);
    expect(binding.permits('发酵前试了3次。${'a' * 15000}'), isFalse);
  });

  test('inherited or amended clocks preserve the requested weekday', () {
    final inherited = SearchValueBinding.forQuery('周五公开课几点')!;
    expect(inherited.permits('周五公开课时间待定。周四彩排十点开始，次日公开课同一时间。'), isTrue);
    final amended = SearchValueBinding.forQuery('周二公开课几点')!;
    expect(amended.permits('周二公开课原先待定，现改到19时开始。周三彩排20点。'), isTrue);
  });

  test('a proposed amount keeps its original owner', () async {
    final other = await add('黄铜门牌一块收70元；不锈钢号牌等师傅量完再报。');
    final correction = await add('补单上不锈钢号牌收了95元一块。');
    await book.repository.waitForSearchIndex();
    const question = '不锈钢号牌每块也是70元吗？';
    final page = await book.searchPage(
      SearchQuery(text: question),
      embedder: model,
    );
    expect(page.entries.map((hit) => hit.id), [correction]);
    final related = await book.searchPage(
      SearchQuery(text: question, matchMode: SearchMatchMode.related),
      embedder: model,
    );
    expect(related.entries.map((hit) => hit.id), contains(other));
  });

  test(
    'a proposed duration cannot borrow time spent on a different task',
    () async {
      await add('浅蓝海报导出耗时18分钟；贴纸转码没掐表。');
      final correct = await add('贴纸转码这一批实际22分钟。');
      await book.repository.waitForSearchIndex();
      final page = await book.searchPage(
        SearchQuery(text: '贴纸转码实耗了18分钟吗？', from: day, to: day),
        embedder: model,
      );
      expect(page.entries.map((hit) => hit.id), [correct]);
    },
  );

  test('unpriced fees and spelled-out amounts keep separate owners', () {
    final claim = SearchValueClaim.forQuery('蜂窝纸灯的押运费确认是90块了吗？')!;
    expect(claim.permits('蜂窝纸灯寄存结账。钢架存放收九十块，店员把押运费留空了。'), isFalse);
    final another = SearchValueClaim.forQuery('四色试印是不是三百二十块？')!;
    expect(another.permits('每个烫银版的制版费落在３２０元，四色试印另开单，尚未给价。'), isFalse);
  });

  test('a later price or clock in different notation supplies evidence', () {
    final fee = SearchValueClaim.forQuery('不锈钢号牌是70元吗？')!;
    expect(fee.permits('不锈钢号牌价格原先留空。黄铜门牌70元。号牌最终￥95/块。'), isTrue);
    final clock = SearchValueClaim.forQuery('牙科复诊是09:30吗？')!;
    expect(clock.permits('牙科复诊时间原先待定。理疗09:30。复诊九点四十五开始。'), isTrue);
  });

  test('a different numbered hall cannot mark the requested hall pending', () {
    final clock = SearchValueClaim.forQuery('三楼放映厅是09:30吗？')!;
    expect(clock.permits('二楼放映厅时间待定。三楼厅09:45开场。理疗09:30。'), isTrue);
  });

  test('an unpriced item does not inherit a matching suffix', () {
    for (final (question, note) in [
      ('定影液的价是不是42一瓶？', '显影液按42元一瓶开单，定影液有货但价签还空着。'),
      ('铜把手标价28吧？', '铁把手每只28元。铜把手已经拍照，还等算成本。'),
      ('蓝雨伞标价是40元吗？', '红雨伞40元，蓝雨伞价格还没填。'),
      ('素肉松报价36吗？', '海苔肉松36元，素肉松价格待定。'),
    ]) {
      expect(
        SearchValueClaim.forQuery(question)?.permits(note),
        isFalse,
        reason: question,
      );
    }
    final price = SearchValueClaim.forQuery('铜把手标价是28吗？')!;
    for (final note in [
      '把手28元，铜把手价格原先待定。',
      '铁把手28元。铜把手没标价，后来把手只卖24元。',
      '铁把手28元，铜把手价格待定。铜把手最终收了26元。',
      '铁把手28元，铜把手价格待定。店员说同价。',
      '铜把手28元，铁把手的价签没填。',
      '铜把手价格原先留空。把手报价三十。',
    ]) {
      expect(price.permits(note), isTrue, reason: note);
    }
  });

  test('an item mentioned as a comparison does not own the missing price', () {
    final price = SearchValueClaim.forQuery('体验店那根弯吸管折后是十二块九吗？')!;
    expect(
      price.permits('体验店挑的弯头玻璃吸管，标签折后价12.9元。搅拌勺有自己的码，和吸管是两笔，纸签没写金额。'),
      isTrue,
    );
  });

  test(
    'short item labels and equivalent prices still show separate ownership',
    () {
      final film = SearchValueClaim.forQuery('这份册样的覆膜单独收二十二元吗？')!;
      expect(film.permits('胶装结账是22元，覆膜单独计费，报价还没发来。'), isFalse);
      expect(film.permits('胶装结账是22元，覆膜当时没报价，现定为￥25。'), isTrue);
      final food = SearchValueClaim.forQuery('葱油饼是11.5元一张吗？')!;
      expect(food.permits('虾仁小笼十一块五一屉，葱油饼换了大小，袋上还没印单价。'), isFalse);
    },
  );
}
