import 'search_answer_evidence.dart';
import 'search_identity.dart';
import 'search_price_workpiece.dart';

/// Test whether a short note could supply the requested payment. A price can
/// be written without a currency, but a room number, time or count is not one.
class SearchPaymentEvidence {
  const SearchPaymentEvidence._(
    this._query,
    this._settled,
    this._itemized,
    this._refund,
    this._topics,
    this._charge,
  );

  final String _query;
  final bool _settled;
  final bool _itemized;
  final bool _refund;
  final List<String> _topics;
  final _Charge? _charge;

  static const _digits = r'[0-9０-９]{1,15}(?:[.．][0-9０-９]{1,6})?';
  static const _number =
      '$_digits|'
      r'[零〇一二三四五六七八九十百千万亿两半壹贰叁肆伍陆柒捌玖拾佰仟]{1,16}';
  static const _per = r'(?:每|一)(?:千克|公斤|平米|小时|分钟|[斤克米份个次杯瓶碗袋张件包对只盒套条本桶箱罐卷枚])';
  static final _ask = RegExp(
    r'(?:收|付|算|卖|要|租)多少(?:钱)?(?:一|每)(?:小时|天|晚|分钟|次|趟|米|斤|公斤|份|张|个)|'
    r'多少钱|多钱|怎么卖|怎么算钱|怎么收费|什么价|哪档价|'
    r'(?:多少|几)(?:[万亿千百]?元|块钱|个钱|工钱|价款|[㐀-鿿]{0,4}费|租金|押金|保证金|定金|订金|预付款?|尾款|余款|滞纳金|'
    '${SearchAnswerEvidence.principalNoun}|奖金|(?:季度|全勤|绩效|年终)奖)|'
    r'(?:单价|售价|要价|原价|标价|底价|进价|折后价|价格|价钱|报价|均价|总价|成交价|对价|工资|薪资|薪水|[时日月年]薪|(?:季度|全勤|绩效|年终)奖|奖金|本金|本钱|营收|营业额|注册资本|'
    r'工钱|实付|实收|收费(?!率)|费用|金额|费(?!率)|租金|押金|保证金|房租|订金|定金|首付|预付款?|尾款|余款|付款|退款|预算)'
    r'[^，、。？！,?!\n]{0,8}?(?:多少(?=钱|元|块|来着|呢|[?？。]|$)|几块|有记)|'
    r'(?:花|扣|收|卖|付|支付|交|结|转)(?:了|取)?(?:多少|几块)(?=呢|来着|[?？]|$)|'
    // A price may be followed by a unit instead of a question mark.
    // Bare 每份多少 or 每盒多少 could also ask for weight or count.
    '(?:(?<!重|量|数)[每一](?:米|斤|公斤|千克)\\s*多少|多少\\s*$_per)'
    r'(?=呢|来着|[?？。]|$)|'
    '(?:标价|售价|报价|单价|工费|实付价|收费)(?:是|为)?\\s*(?:$_number)(?=吗|么|对|吧|[?？])|'
    '(?:$_number)\\s*(?:元钱?|块钱?|[毛角]钱?)(?:[零一二三四五六七八九0-9](?:角|毛)?)?'
    '(?:\\s*$_per)?(?=吗|么|对|吧|[?？])',
  );
  static final _actual = RegExp(
    r'(?:实际|最后|最终|到底).{0,6}(?:付|花|收|成交|支付)|花了|实[付收]|买下来|结[算账]|到手价',
  );
  static final _one = RegExp(
    r'单(?:独|是|算)?(?:这|那)?一?[件项笔个]|这一件单独|只算|(?<![清账订])单算',
  );
  static final _free = RegExp(
    r'免费|全免|没花钱|免单|免票|免(?:收|了|去).{0,4}费|免运费|不收费|不收钱|不花钱|'
    r'没(?:有)?(?:要钱|收钱|收费|收款)|不要钱|不用钱|分文未收|无需付|不用付|无偿|赠品|赠送|白送',
  );
  static final _refundQuestion = RegExp(r'退(?:款|费|钱|回|了|多少)');
  static final _refundExtent = RegExp(
    r'(?:全额|全部|原价|一分不差).{0,4}退|退(?:回|还)?了?(?:全款|全部|一半)|分文未退|不予退款',
  );
  static final _zeroWord = RegExp(r'^(?:售|食|件|部件|配件|钱|散|星|下)');
  static final _quote = RegExp(r'报价|报了价|预估|估价|预算|估算|预计|起步价|标价|挂牌价');
  static final _pending = RegExp(
    r'(?:还|暂)?(?:没|尚未|未)(?:有)?(?:付|交钱|下单|成交|送修|结账)|还(?:在|要|得)考虑|再想想',
  );
  static final _paid = RegExp(r'实收|实付|成交价|实际支付|最终支付|到账|扣款成功|付了|交了钱|结清');
  static final _bundle = RegExp(r'打包(?:价|收费|收了)|合在一张|合收|一批|总价|一起算|合计');
  // Keep a mixed amount like 奖金2万 together, so the multiplier
  // cannot become a second amount with no label.
  static final _numeric = RegExp(
    '$_digits\\s*(?:万亿|[万亿]|千(?!克|米|瓦|焦))(?:[0-9０-９]{1,4})?|'
    r'[0-9０-９]{1,3}(?:[,，][0-9０-９]{3}){1,4}(?:[.．][0-9０-９]{1,6})?|'
    '$_number',
  );
  static final _currency = RegExp(
    r'^(?:人民币|港币|美元|欧元|RMB|CNY|rmb|cny|分钱|元(?!素|件|组|数据)|圆|块钱|块(?!布|板|砖|玻璃|木|地)|[毛角](?!巾|落|度))',
  );
  static final _corner = RegExp(r'(?:留|缺|折|撕|掉|翘|卷|掀|破)(?:了|下|起|出|开|掉)?$');
  static final _countedPiece = RegExp(
    r'(?:买|挑|拿|拎|捡|捎|带|放|切|吃|做)(?:了|下|来|到|过|了大约)?$',
  );
  static final _pieceWithName = RegExp(r'^块(?!钱|[零一二三四五六七八九十两])[㐀-鿿]');
  static final _symbol = RegExp(r'[￥¥$]$');
  static final _otherUnit = RegExp(
    r'^(?:(?:来|多|余)?(?:分钟|小时|秒|天|星期|周|公斤|公分|公里|[个斤米家户辆趟张次])|'
    r'转(?:每|[/／])\s*(?:分钟?|秒)|毫[升秒米安瓦伏]|厘米|千[克米瓦]|瓦|安时|伏特?|平(?!均|分|台|安)|[大小][盒杯瓶罐箱袋份包]|'
    r'[年月日时点分号层楼回数升克度档排班套片件只双册条瓶份把场扇袋碗支项杯位页批根节组轮段格步种串台棵笔本桶罐晚箱卷盒间颗枚]|'
    r'不锈钢|上铺|下铺|[：:]\s*[0-9０-９]|[%％℃]|[a-zA-Z])',
  );
  static final _identifier = RegExp(
    r'(?:房间|房号|编号|型号|序号|电话|号码|第|星期|礼拜|周|[工用耗计历费]时|时长|转速(?:为|是|达到|标的是|约|[:：])?|(?<=[0-9０-９零〇一二三四五六七八九十两])[点时]|[a-zA-Z][- ]?|[0-9０-９][：:])$',
  );
  static final _marked = RegExp(
    r'(?:工钱|金额|价[格钱]?|付|收|花|费|押金|租金|结账|卖|计)(?:了|到|是|为|[：:])?$',
  );

  static final _break = RegExp(r'[，,：:；;。！？!?\n]');
  static final _joint = RegExp(
    r'一起算|打包|合[收计]|合在|合起来|前者|后者|同价|一个价|同样|分别|各是|单价一样|旧价|一样贵|各是|各收',
  );
  static final _refersBack = RegExp(
    r'备注|回执|明细|项目|(?:事项|用途|摘要|品名|商品名称)\s*(?:[：:]|是|为|写|标|列)|抬头|写的是|对应|更正|补记|说的是|指的是|原来是|是给|这是|这笔|那笔|包括|包含|含有|'
    r'收据|小票|付的|买的是|实际是|(?:这|那)(?:一)?(?:款|项|行|格|单)|^是',
  );
  static final _separatelyPriced = RegExp(
    r'(?:另(?:外)?|单(?:独)?|分开)[买收费付算计结]|自理',
  );
  static final _separate = RegExp(
    r'另|还看|顺便|没记|待定|也|旁边|隔壁|先试|试着|放回|拿回|看看|下次|再问|登记|看了|只记|再去|再定',
  );
  static final _unitRate = RegExp(
    '[㐀-鿿]{2}\\s*(?:$_per\\s*(?:$_number)|'
    '(?:$_number)\\s*(?:元|块钱?|圆)\\s*$_per)',
  );
  static final _opposite = RegExp(
    r'左(?:边|侧).{1,32}右(?:边|侧)|右(?:边|侧).{1,32}左(?:边|侧)',
  );
  static final _several = RegExp(r'和|与|跟|及|、|合起来|分别');
  static final _topicBreak = RegExp(
    r'多少钱|多少|哪个|工钱|金额|费用|价格|单价|标价|售价|报价|师傅|怎么|那[只个把款项件笔]|'
    '$_per|[每一]公升|一[幅只笔]|左手?边|右手?边|还是|当时|最后|上次|周末|之前|一共|'
    r'[^㐀-鿿]|[的是了那这我给把也要收付吗]',
  );

  // Prefer the specific item near the price question over a shop name at
  // the start. Never infer ownership just from the position of a number.
  static List<String> _topicPairs(String query) => [
    for (final word in query.split(_topicBreak))
      for (var i = 1; i < word.length; i++) word.substring(i - 1, i + 1),
  ];

  bool _laterItem(String body, Match first, Match last) {
    if (_topics.isEmpty || SearchPriceWorkpiece.describesAlias(body)) {
      return false;
    }
    final boundary = body.indexOf(_break, last.end);
    if (boundary < 0) return false;
    final later = body.substring(boundary + 1).trim();
    if (later.isEmpty || _refersBack.hasMatch(later)) return false;
    final list =
        first.end < last.start &&
        _break.hasMatch(body.substring(first.end, last.start));
    final earlier = body.substring(0, boundary);
    if (!_separatelyPriced.hasMatch(later) &&
        (_joint.hasMatch(body) ||
            !list &&
                !_separate.hasMatch(later) &&
                !_unitRate.hasMatch(earlier) &&
                !_opposite.hasMatch(body))) {
      return false;
    }
    for (final topic in _topics.reversed) {
      final billed = earlier.contains(topic);
      final other = later.contains(topic);
      if (billed != other) return other;
    }
    return false;
  }

  static SearchPaymentEvidence? forQuery(String query) {
    if (query.length > 200) return null;
    final ask = _ask.firstMatch(query);
    if (ask == null) return null;
    // A note may answer just the non-monetary half of a mixed question.
    final rest = query.replaceRange(ask.start, ask.end, '');
    if (SearchAnswerEvidence.forQuery(rest) != null) return null;
    final charge = _Charge.forQuery(query);
    final subject = charge == null
        ? query
        : query.replaceAll(_Charge._names, ' ');
    return SearchPaymentEvidence._(
      query,
      _actual.hasMatch(query),
      _one.hasMatch(query),
      _refundQuestion.hasMatch(query),
      _several.hasMatch(query) ? const [] : _topicPairs(subject),
      charge,
    );
  }

  // A numeral can be part of a repeated name, e.g. 百花园. Require two
  // adjoining characters to match, and keep explicitly priced amounts.
  static final _nameTail = RegExp(r'^[㐀-鿿]{2}');
  static final _moneyTail = RegExp(r'^(?:[元块角毛圆](?:钱|整|一|每|半)|人民币|港币|美元|欧元)');

  bool _possibleAmount(String body, Match m) {
    // Limit both sides even when a pasted receipt contains very long spaces.
    final before = body
        .substring((m.start - 12).clamp(0, m.start), m.start)
        .trimRight();
    final after = body
        .substring(m.end, (m.end + 12).clamp(m.end, body.length))
        .trimLeft();
    if (_symbol.hasMatch(before)) return true;
    if (before.endsWith('第') && after.startsWith('块') ||
        m[0] == '零' && _zeroWord.hasMatch(after) ||
        m[0] == '五' && after.startsWith('金') ||
        m[0] == '二' && after.startsWith('手')) {
      return false;
    }
    if (m[0] == '一' &&
        after.startsWith('角') &&
        !after.startsWith('角钱') &&
        _corner.hasMatch(before)) {
      return false;
    }
    if (_countedPiece.hasMatch(before) && _pieceWithName.hasMatch(after)) {
      return false;
    }
    if (m[0]!.length == 1 &&
        _nameTail.hasMatch(after) &&
        !_moneyTail.hasMatch(after) &&
        !_marked.hasMatch(before) &&
        _query.contains('${m[0]}${after.substring(0, 2)}')) {
      return false;
    }
    if (_currency.hasMatch(after)) return true;
    if (_otherUnit.hasMatch(after) || _identifier.hasMatch(before)) {
      return false;
    }
    return (m[0] != '一' && m[0] != '两' && m[0] != '半') ||
        _marked.hasMatch(before);
  }

  /// An explicit waiver is an answer even if another item is the only
  /// numeric charge. The item check in permits still applies.
  bool explicitlyWaived(String body) =>
      body.length <= 4096 && _charge?.waiver(body) != null;

  bool permits(String body) {
    if (body.length > 4096) return true;
    body = SearchIdentity.withoutReferenceCodes(body);
    if (_refund && _refundExtent.hasMatch(body)) return true;
    final charge = _charge;
    final waiver = charge?.waiver(body);
    if (waiver != null) return !_laterItem(body, waiver, waiver);
    final free = _free.firstMatch(body);
    if (free != null &&
        (charge == null || !_Charge._names.hasMatch(body)) &&
        (!_laterItem(body, free, free) ||
            _free.hasMatch(body.substring(free.end)))) {
      return true;
    }
    var relevant = charge == null || _joint.hasMatch(body);
    Match? first, last;
    for (final match in _numeric.allMatches(body)) {
      if (!_possibleAmount(body, match)) continue;
      if (!relevant) {
        final label = _Charge.forAmount(body, match);
        relevant = label == null || !charge!.conflictsWith(label);
      }
      first ??= match;
      last = match;
    }
    if (first == null || last == null || !relevant) return false;
    if (_settled &&
        _quote.hasMatch(body) &&
        _pending.hasMatch(body) &&
        !_paid.hasMatch(body)) {
      return false;
    }
    if (_itemized && _bundle.hasMatch(body) && first == last) return false;
    return !_laterItem(body, first, last);
  }
}

// A price on a rental slip can be the amount returned at checkout, not
// the cost of the rental. Reject only when *all* plausible amounts have
// an explicit, different role. Unlabelled numbers and joint charges stay.
enum _Charge {
  deposit(r'押金|保证金|抵押|押了'),
  rent(r'租金|租费|租钱|日租|月租|年租|房租'),
  advance(r'订金|定金|预付(?:款|金)?|首付'),
  remainder(r'尾款|余款|剩余款'),
  hourly(r'时薪|每?小时(?:工资|工钱)', item: true),
  daily(r'日薪|日工资|每天(?:工资|工钱)', item: true),
  monthly(r'月薪|月工资|每个?月工钱', item: true),
  annual(r'年薪|年工资', item: true),
  labour(r'人工费|人工钱|工钱|工费|劳务费|工资|薪水|薪资', item: true),
  bonus(r'(?:季度|全勤|绩效|年终)奖(?:金)?|奖金', item: true),
  listPrice(r'原价|标价|挂牌价|吊牌价', item: true),
  discounted(r'折后价?|打完折|优惠后|到手价', item: true),
  membership(r'会员费|会费|年费|年卡费', item: true),
  replacement(r'补卡费|换卡费|补办费|制卡费|工本费', item: true),
  materials(r'材料费|配件费|零件费|(?:物|辅|原|木)料费|耗材费', item: true),
  visit(r'上门费|出车费|出诊费', item: true),
  shipping(r'运费|邮费|快递费|配送费|送货费', item: true);

  const _Charge(this.words, {this.item = false});
  final String words;
  final bool item;

  static const _wages = {hourly, daily, monthly, annual};

  // A down payment or balance can pay for a service or materials. A
  // deposit or rental fee does not cover a separately named line item.
  bool conflictsWith(_Charge other) {
    // 工钱 or 工资 alone doesn't specify a pay period.
    if (this == labour && _wages.contains(other) ||
        other == labour && _wages.contains(this)) {
      return false;
    }
    if (item == other.item) return this != other;
    final payment = item ? other : this;
    return payment != advance && payment != remainder;
  }

  static final _names = RegExp(values.map((kind) => kind.words).join('|'));
  static final _patterns = {
    for (final kind in values)
      kind: RegExp(
        '^(?:${kind.words})'
        r'$',
      ),
  };
  static final _waivers = {
    for (final kind in values)
      kind: RegExp(
        '(?:免[收交付]?|不用[交收付]|不收|无需缴纳)(?:${kind.words})|'
        '(?:${kind.words})(?:免了|免费|全免|不收|不用[交付]|没收钱)',
      ),
  };
  Match? waiver(String body) => _waivers[this]!.firstMatch(body);

  static final _before = RegExp(
    '(${_names.pattern})'
    r'(?:要|为|是|交|收|给|付|压|压了|交了|给了|付了|收了|一共|总共|每月|每天|每晚|每小时|一天|一晚|一个月|:|：|\s){0,4}[¥￥]?$',
  );
  static final _after = RegExp(
    r'^\s*(?:块钱?|元|圆)?\s*(?:的)?'
    '(${_names.pattern})',
  );

  static _Charge? _named(String? word) => word == null
      ? null
      : values.firstWhere((kind) => _patterns[kind]!.hasMatch(word));

  static _Charge? forQuery(String query) =>
      _names.allMatches(query).map((m) => _named(m[0])).toSet().singleOrNull;

  static final _rentalRate = RegExp(r'租(?:一天|一晚|一个月|一小时|一周)\s*$');

  static _Charge? forAmount(String text, Match number) {
    final before = text.substring(
      (number.start - 24).clamp(0, number.start),
      number.start,
    );
    final after = text.substring(
      number.end,
      (number.end + 16).clamp(number.end, text.length),
    );
    final left =
        _named(_before.firstMatch(before)?[1]) ??
        (_rentalRate.hasMatch(before) ? rent : null);
    final right = _named(_after.firstMatch(after)?[1]);
    if (left != null && right != null && left != right) return null;
    return left ?? right;
  }
}
