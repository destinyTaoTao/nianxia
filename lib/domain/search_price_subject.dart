/// Item families whose alternate names can be recognized in a price entry.
/// Groups are deliberately broad where ordinary names overlap.
enum SearchPriceSubject {
  tomato(['番茄', '西红柿', '洋柿子']),
  potato(['土豆', '马铃薯', '洋芋']),
  yam(['山药', '淮山', '薯蓣']),
  pumpkin(['南瓜', '倭瓜', '金瓜']),
  cucumber(['黄瓜', '青瓜']),
  corn(['玉米', '苞米', '苞谷']),
  carrot(['胡萝卜', '红萝卜']),
  aubergine(['茄子', '茄瓜']),
  cauliflower(['花椰菜', '菜花', '花菜']),
  lettuce(['生菜', '莴苣', '油麦菜', '莴笋']),
  coriander(['香菜', '芫荽']),
  scallion(['小葱', '香葱', '青葱', '大葱']),
  garlic(['大蒜', '蒜头']),
  onion(['洋葱', '葱头', '圆葱']),
  sweetPotato(['红薯', '地瓜', '番薯', '白薯', '蜜薯']),
  pineapple(['菠萝', '凤梨']),
  cherry(['樱桃', '车厘子']),
  waterChestnut(['荸荠', '马蹄']),
  grape(['葡萄', '提子']),
  kiwi(['猕猴桃', '奇异果']),
  pomegranate(['石榴']),
  mandarin(['橘子', '桔子', '柑橘', '砂糖橘']),
  apple(['苹果', '红富士']),
  banana(['香蕉', '芭蕉']),
  oyster(['生蚝', '海蛎子', '牡蛎']),
  mussel(['青口贝', '贻贝', '淡菜']),
  clam(['花蛤', '蛤蜊', '沙白']),
  shrimp(['虾仁', '大虾', '基围虾', '明虾']),
  riceSnack(['糯米包', '糯米团子', '紫米团子', '糯米饭团']),
  bakedFlatbread(['烧饼', '烤饼', '豆沙饼']),
  pineapplePastry(['菠萝角', '凤梨角', '菠萝包', '凤梨包']),
  cheeseBread(['芝士餐包', '奶酪面包', '起司面包', '奶酪餐包']),
  cheeseRoll(['奶酪卷', '芝士卷', '起司卷']),
  fritter(['油条', '油炸鬼', '果子棒']),
  porridge(['皮蛋瘦肉粥', '皮蛋粥', '米粥', '白粥', '稀饭']),
  soyMilk(['豆浆', '豆乳']),
  beanCurd(['豆腐', '豆腐干', '豆干', '香干']),
  steamedDumpling(['小笼包', '灌汤包', '汤包']),
  flourNoodles(['面条', '汤面', '拌面']),
  riceNoodles(['米粉', '米线', '河粉', '粿条']),
  dumpling(['饺子', '水饺', '煎饺', '锅贴']),
  wonton(['馄饨', '云吞', '抄手']),
  milkTea(['奶茶', '珍珠奶茶']),
  coffee(['咖啡', '美式', '意式浓缩', '拿铁']),
  tea(['红茶', '绿茶', '乌龙茶', '龙井']),
  steamer(['蒸格', '蒸屉', '蒸篦', '蒸笼', '蒸架']),
  lintRoller(['除毛滚筒', '粘毛滚筒', '粘毛器', '粘尘滚筒']),
  clothesBrush(['衣刷', '衣物刷', '刷衣刷', '衣服刷']),
  bedLinen(['床单', '被单', '床笠']),
  blanket(['毛毯', '毯子', '盖毯']),
  tableLinen(['餐布', '餐桌布', '餐巾', '桌布']),
  towel(['毛巾', '面巾', '浴巾']),
  trivet(['锅垫', '隔热垫', '锅托']),
  cushion(['靠枕', '抱枕', '靠垫', '凳套', '坐兜', '坐垫', '椅垫', '凳垫', '椅套']),
  windowCovering(['百叶片', '百叶窗', '百叶帘', '窗帘', '窗幔']),
  nosePad(['鼻托', '鼻垫']),
  hinge(['转轴', '铰链', '合页']),
  airDeflector(['挡风板', '导风板', '挡风罩']),
  floorFan(['落地扇', '落地风扇', '立式风扇']),
  upstairsDelivery(['上楼费', '搬楼费', '搬运上楼', '搬上楼']),
  battery(['电池', '蓄电池', '电瓶']),
  screenProtector(['贴膜', '钢化膜', '玻璃膜', '保护膜']),
  zipper(['拉链', '拉锁']),
  button(['纽扣', '钮扣', '扣子']),
  umbrella(['雨伞', '晴雨伞', '折叠伞']),
  rainwear(['雨衣', '雨披']),
  rainBoot(['雨鞋', '雨靴', '胶鞋', '水鞋', '胶靴']),
  slippers(['拖鞋', '浴拖', '凉拖']),
  scarf(['围巾', '围脖']),
  cardigan(['开衫', '针织外搭', '针织衫', '毛衣']),
  trousers(['长裤', '裤子', '裤装']),
  socks(['袜子', '短袜', '船袜']),
  tap(['水龙头', '水喉', '水嘴']),
  toilet(['坐便器', '座便器', '马桶']),
  touchpad(['触控板', '触摸板']),
  tableLamp(['台灯', '桌灯']),
  ceilingLight(['吊灯', '吸顶灯']),
  earphones(['耳机', '耳麦']),
  heel(['鞋跟', '后跟']),
  sole(['鞋底', '大底']);

  const SearchPriceSubject(this._names);
  final List<String> _names;

  static final _byName = {
    for (final subject in values)
      for (final name in subject._names) name: subject,
  };
  // Match compounds before contained names, for example 菠萝包 before 菠萝.
  static final _expression = RegExp(
    (_byName.keys.toList()..sort((a, b) => b.length.compareTo(a.length)))
        .map(RegExp.escape)
        .join('|'),
  );

  static SearchPriceSubject? atEndOf(String label) {
    final match = _expression.allMatches(label).lastOrNull;
    return match != null && match.end == label.length
        ? _byName[match[0]]
        : null;
  }

  static Set<SearchPriceSubject> inText(String text) => {
    for (final match in _expression.allMatches(text)) _byName[match[0]]!,
  };
}
