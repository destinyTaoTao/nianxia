import 'search_price_subject.dart';

/// At the weak end of semantic matches, two different transactions can look
/// alike just because both contain a price. Require a topic clue for long,
/// specific factual questions. Keep short questions and paraphrases eligible.
class SearchFactContext {
  SearchFactContext._(
    this._characters,
    this._pairs,
    this._aliases,
    this._purchase,
    this._heat,
  );

  final Set<String> _characters;
  final Set<String> _pairs;
  final Set<SearchPriceSubject> _aliases;
  final _MerchantItem? _purchase;
  final String? _heat;
  // The same thermal action plus a subject clue can support a weak match.
  // Do not count the action itself or the unit as the subject.
  static final _thermalAction = RegExp(
    r'(加热|预热|冷却|烧|烘|烤|煮|冻|升|降)(?:到|至)(?:多少|几)\s*(?:度(?!电)|℃|℉|°[cf])',
  );

  // Calibrated on the pinned Chinese BGE search probes. This affects only
  // standard semantic matches, never literal or explicitly related results.
  static const _weakCeiling = .65;
  static final _question = RegExp(
    r'多少|(?<![那这头前好近])几[号元块人份支张颗辆年月]|怎么收费|工钱|什么价|怎么卖',
  );
  static final _filler = RegExp(
    // Units and receipt boilerplate do not locate a particular transaction.
    r'[零〇一二三四五六七八九十百千万亿两0-9０-９]{1,18}\s*(?:[卷张条份瓶斤盒件回趟个次把层档]|块钱?|元)|'
    r'[零〇一二三四五六七八九十百千万亿两]{2,18}|地方|人工(?!智能)|工费|时候|'
    r'[毫微纳]?秒|分钟|小时|厘米|毫米|公里|公斤|换掉|(?<=[红蓝绿白黑灰棕紫橙黄褐青])色|'
    r'多少钱|多少|几个|几点|哪天|哪[个里儿家]|什么|怎么|是不是|有没有|'
    r'记录|时间|当时|实际|现在|那次|上次|最后|一共|总共|师傅|价[格钱]|费用|收费|'
    r'单价|工钱|报价|(?:一|这|那)[个件只次条袋双份盒]|'
    r'[的了这那是我要吗给在把呢也用和收付花买卖钱元块几到一]',
  );
  static final _identifier = RegExp(r'[a-z]{1,8}[-_ ]?[0-9]{1,10}[a-z]?');
  static final _han = RegExp(r'[㐀-鿿]+');

  static SearchFactContext? forQuery(String query, {required bool asksValue}) {
    if (query.length > 160 || !asksValue && !_question.hasMatch(query)) {
      return null;
    }
    final heat = asksValue ? _thermalAction.firstMatch(query) : null;
    final topic = heat == null
        ? query
        : query.replaceRange(heat.start, heat.end, ' ');
    final characters = <String>{};
    final pairs = <String>{};
    for (final match in _han.allMatches(topic.replaceAll(_filler, ' '))) {
      final word = match[0]!;
      characters.addAll(word.split(''));
      for (var i = 1; i < word.length; i++) {
        pairs.add(word.substring(i - 1, i + 1));
      }
    }
    // The old five-character floor includes the verb and 度.
    final minimum = heat == null ? 5 : 3;
    if (characters.length < minimum || _identifier.hasMatch(query)) return null;
    return SearchFactContext._(
      characters,
      pairs,
      SearchPriceSubject.inText(query),
      _MerchantItem.forQuery(query),
      heat?[1],
    );
  }

  bool permits(String body, double score) {
    if (_purchase?.permits(body, score) == false) return false;
    if (score >= _weakCeiling || body.length > 4096) return true;
    final heat = _heat;
    if (heat != null) {
      if (body.contains(heat)) return _characters.any(body.contains);
      if (_characters.length < 5) return true;
    }
    if (_pairs.any(body.contains) ||
        _characters.where(body.contains).take(3).length == 3) {
      return true;
    }
    return _aliases.isNotEmpty &&
        SearchPriceSubject.inText(body).any(_aliases.contains);
  }
}

/// A long, named product can be entirely missing even though a repeated shop
/// name makes its bill a close vector match. Use this only for one explicit
/// charge. Short labels, variants, combinations and aliases are ambiguous.
class _MerchantItem {
  _MerchantItem(this._merchant, this._letters, this._names);

  final String _merchant;
  final Set<String> _letters;
  final Set<SearchPriceSubject> _names;

  static final _ask = RegExp(
    r'^([㐀-鿿]{2,8}?(?:店|铺|摊|档|站|馆|行|市场|超市|菜场|书局|(?:水产|干货|早餐|日杂|烘焙)[店铺摊档站馆行]?))'
    r'(?:那天|上次|那本|那包|那种|卖的|的|卖|做的|买的){0,2}'
    r'([㐀-鿿]{2,12}?)(?:一小?[个张支份颗根包袋盒斤瓶])?(?:要|卖|算|是)?'
    r'(?:多少[钱元块]|多少(?=[？?]?$)|几[块元]|怎么卖|什么价|[0-9０-９一二三四五六七八九十百两]{1,6}[元块])',
  );
  static final _ambiguous = RegExp(
    r'一共|一起|加起来|同时|打包|总价|合计|套餐|跟|和|及|哪|什么东西|谁|'
    r'人工|工费|加工|维修|修理|那[个件只份条种]|这[个件只份条种]|上次|上回|'
    r'也叫|简称|记作|写成|别名|外号|代号|俗称|叫做|又名|管.{1,12}叫|'
    r'一个价|同价|都[是按收]|均价|优惠|送的|赠品|凑单|合收|另算',
  );
  static final _location = RegExp(r'老板|店员|师傅|上面|下面|边上|[左右里外]边|旁边|门口|第[一二三四五]');
  static final _cashier = RegExp(
    r'下单|实收|实付|付款|付了?|支付|收了?|结账|消费|合计|小票|价格|金额|'
    r'交易|转账|微信|扫码|支付宝|现金|当时|今天|昨天|昨晚|这笔|那笔|一共|总额|花了?',
  );
  static final _namedLine = RegExp(r'[㐀-鿿]{2}');
  static final _amount = RegExp(
    r'[¥￥]\s*[0-9０-９]|[0-9０-９零〇一二三四五六七八九十百两]{1,12}\s*(?:元|块)',
  );

  static _MerchantItem? forQuery(String query) {
    final entry = _ask.firstMatch(query);
    if (entry == null ||
        _ambiguous.hasMatch(query) ||
        _location.hasMatch(query)) {
      return null;
    }
    final item = entry[2]!;
    final letters = item.split('').toSet();
    if (letters.length < 4) return null;
    return _MerchantItem(entry[1]!, letters, SearchPriceSubject.inText(item));
  }

  bool permits(String body, double score) {
    // Keep strong paraphrases eligible even without a known alias.
    if (score >= .75 ||
        body.length > 512 ||
        !body.startsWith(_merchant) ||
        _letters.where(body.contains).take(2).length == 2 ||
        _ambiguous.hasMatch(body) ||
        _amount.allMatches(body).take(2).length != 1) {
      return true;
    }
    final detail = body
        .substring(_merchant.length)
        .replaceAll(_amount, ' ')
        .replaceAll(_cashier, ' ');
    if (!_namedLine.hasMatch(detail)) return true;
    return _names.isNotEmpty &&
        SearchPriceSubject.inText(body).any(_names.contains);
  }
}
