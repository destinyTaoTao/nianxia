/// Explicit material or operation on a priced item. The patterns describe
/// attributes of an item or job rather than names of products.
enum SearchPriceAttribute {
  ramie(r'(?:苎麻|苧麻)(?=.{0,6}(?:布|纺|料|纱|衣|帘|套|线))', _Material.fiber),
  flax(r'亚麻(?=.{0,6}(?:布|纺|料|纱|衣|帘|套|线))', _Material.fiber),
  polyester(r'(?:聚酯纤维|涤纶)(?=.{0,6}(?:布|纺|料|纱|衣|帘|套|线))', _Material.fiber),
  cotton(r'(?:纯棉|全棉|棉质|棉布)(?:.{0,4})', _Material.fiber),
  silk(r'(?:蚕丝|真丝)(?=.{0,6}(?:布|纺|料|纱|衣|帘|套|线|巾|缎))', _Material.fiber),
  acrylic(r'腈纶(?=.{0,6}(?:布|纺|料|纱|衣|帘|套|线))', _Material.fiber),
  wool(r'(?:羊毛|羊绒)(?=.{0,6}(?:布|纺|料|纱|衣|帘|套|线|巾))', _Material.fiber),
  acrylicSheet(r'亚克力|压克力|有机玻璃|PMMA', _Material.sheet),
  inorganicGlass(r'钢化玻璃|淬火玻璃|高硼硅玻璃|无机玻璃', _Material.sheet),
  replacePart(
    r'换件|换零件|(?:更换|替换|更新|换下|换新|换(?!气扇))[^，。；！？,;!?]{0,24}'
    r'(?:零件|零部件|配件|针舌|触控板|镜片|内胆|吹管|气管|软管|木柄|伞骨|电容|胶环|机械开关|[扣链锁簧轮轴盘杆钮带芯弦圈])|'
    r'(?:零件|零部件|配件|[扣链锁簧轮轴盘杆钮带芯弦圈])[^，。；！？,;!?]{0,12}'
    r'(?:拆下|取下)[^，。；！？,;!?]{0,8}(?:换新|换了新)',
  ),
  shorten(r'裁短|截短|改短|锯短|剪短|缩短|裁掉'),
  hang(r'安装|加装|挂装|墙(?:面|上)装|装在墙上|挂到墙上'),
  copyKey(
    r'(?:复配|复制|配)(?:了)?(?:一(?:把|枚))?(?:钥匙|锁匙)|'
    r'照.{0,12}(?:齿槽|锁齿).{0,8}刻',
  ),
  reupholster(
    r'重蒙|重新包覆|重新蒙皮|重新蒙面|换皮|重新包(?:了|上)?皮|重新裹皮|重新裹布|裹了新皮|重绷|重新绷.{0,6}(?:片|面|布|皮)',
  ),
  wash(
    r'清洗|洗涤|清洁|干洗|水洗|去污渍|除污渍|去黄渍|刷洗|拆洗|冲洗|洗完|洗净|各洗|'
    r'(?:除|去|清)[掉除去]?水垢|(?:扫|刷|擦)(?:干净|掉)灰|(?:灰|灰尘)(?:也)?(?:扫|刷|擦)掉|'
    r'清理(?=实付|实收|费|[^，。；！？,;!?]{0,8}(?:黏胶|残胶))|'
    r'(?:清|除|去)(?:过|除|去|了)?(?:绿锈|铜锈|残胶|黏胶)|除胶|清胶',
  ),
  refill(r'重新填.{0,8}绒|填进.{0,8}(?:蓬松料|绒)|填绒|充绒|补绒'),
  drill(
    r'(?:钻|打|冲|开)(?:排水|泄水|走线|过线|穿线|挂绳|螺丝)?孔|'
    r'(?:冲|钻|打)(?:了|上|出)?[一二两三四五六七八九十0-9]+(?:个|处|组)?(?:圆孔|眼孔|墙洞|孔)',
  ),
  sharpen(r'磨利|开刃|磨刀|修磨刃口'),
  weld(r'补焊|焊接|焊牢|焊好|点焊|(?:焊缝|焊点).{0,8}补'),
  paint(
    r'喷漆|上漆|补漆|喷涂|覆釉|补釉|去浮漆|喷了.{0,10}(?:漆|哑黑)|'
    r'(?:补涂|重涂|重刷|刷|涂|抹|上)[^，。；！？,;!?]{0,8}(?:清漆|罩面漆|灰漆|面漆|漆)',
  ),
  fill(r'补腻子|刮腻子|批腻子|用腻子找平|填补|刮平补洞|填平缺口|修墙粉堵平|(?:填|堵)平.{0,5}(?:孔|洞)'),
  polish(r'抛(?:了|过)?光|抛亮|磨抛|磨平|锉平|找平(?:活|工序)'),
  seal(r'封边蜡|封边油|涂边油|收边蜡|蜡封边|(?:封|封住)毛边'),
  adjust(r'调校|校正|校准|调直|矫正|调准'),
  lubricate(r'润滑|上润滑油|补润滑脂|加润滑油|注油保养'),
  resize(r'扩圈|缩圈|放圈|收圈|圈口.{0,5}撑大|按.{0,6}指围.{0,8}撑大'),
  surfaceWork(r'补面(?:那|这)(?:一)?(?:道|项|笔)|表面(?:这|那)(?:一)?道活'),
  deburr(r'去毛刺|(?:去|削|锉|磨)(?:掉|去)?[^，。；！？,;!?]{0,8}毛刺'),
  takeIn(r'收腰|腰(?:围|身|线).{0,5}(?:收窄|改小|往(?:内|里)(?:改|收))'),
  applyFilm(r'贴(?:了|上)?(?:隔热|防晒|磨砂|防窥)膜'),
  patchTire(r'补胎|补(?=了?[^，。；！？,;!?]{0,16}(?:钉眼|轮胎))');

  const SearchPriceAttribute(this._pattern, [this._material]);

  final String _pattern;
  final _Material? _material;
  bool get isMaterial => _material != null;

  static final _expressions = {
    for (final attribute in values)
      attribute: RegExp(attribute._pattern, caseSensitive: false),
  };

  bool appearsIn(String text) => _expressions[this]!.hasMatch(text);

  bool startsIn(String text) => _expressions[this]!.matchAsPrefix(text) != null;

  String withoutOperation(String text) =>
      text.replaceAll(_expressions[this]!, ' ');

  static Iterable<SearchPriceAttribute> operationsIn(String text) => values
      .where((attribute) => !attribute.isMaterial && attribute.appearsIn(text));

  static SearchPriceAttribute? uniqueIn(String text) {
    SearchPriceAttribute? attribute;
    for (final candidate in values) {
      if (!candidate.appearsIn(text)) continue;
      if (attribute != null) return null;
      attribute = candidate;
    }
    return attribute;
  }

  // These operation pairs describe different work when the amount is
  // explicitly scoped. Keep overlapping descriptions such as install/replace.
  static const _differentOperations = {
    (replacePart, shorten),
    (replacePart, reupholster),
    (replacePart, drill),
    (replacePart, sharpen),
    (replacePart, copyKey),
    (hang, copyKey),
    (hang, shorten),
    (wash, refill),
    (wash, copyKey),
    (drill, sharpen),
    (drill, copyKey),
    (weld, sharpen),
    (weld, copyKey),
    (weld, paint),
    (weld, replacePart),
    (drill, paint),
    (drill, fill),
    (paint, fill),
    (paint, polish),
    (paint, reupholster),
    (paint, seal),
    (wash, replacePart),
    (wash, seal),
    (wash, weld),
    (replacePart, seal),
    (replacePart, polish),
    (replacePart, lubricate),
    (weld, polish),
    (drill, polish),
    (paint, adjust),
    (drill, surfaceWork),
    (resize, surfaceWork),
    (resize, polish),
  };

  bool conflictsWith(SearchPriceAttribute other) =>
      _material != null && _material == other._material && this != other ||
      _differentOperations.contains((this, other)) ||
      _differentOperations.contains((other, this));
}

enum _Material { fiber, sheet }
