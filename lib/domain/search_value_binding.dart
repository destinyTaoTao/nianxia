import 'search_answer_evidence.dart';

/// Conservative vetoes for a value attributed to another item or dimension.
/// Ambiguous and implicit evidence keeps the ordinary search result.
class SearchValueBinding {
  const SearchValueBinding._(this._priceStem, this._weekday);
  final String? _priceStem;
  final int? _weekday;

  static const _hanLabel = r'[\u3400-\u9fffA-Za-z0-9_· -]';
  static const _number =
      r'(?:[0-9０-９]{1,12}(?:[.．][0-9０-９]{1,6})?|[零〇一二三四五六七八九十百千万亿两半]{1,16})';
  static const _priceLabel = r'(?:单价|售价|价钱|价格|价|金额|费用|工钱|票价|租金|押金|收费|要价|标价|报价)';
  static const _unitWord = r'(?:根|碗|杯|件|盒|袋|个|份|本|只|双|张|条|瓶|节|次|扇|块)';
  static final _split = RegExp(r'[，、；;。！？!?\n]|(?<![0-9０-９]),|,(?![0-9０-９])');
  static final _priceQuestion = RegExp(
    '多少钱|什么价格?|(?:的)?$_priceLabel\\s*(?:是|为|有|到底|大约)?\\s*(?:多少|几块)|(?:要付|花了|收了|交了)\\s*多少|(?:多少|几)(?:元|块钱)',
  );
  static final _stemEnding = RegExp(
    '(?:(?:一|每)$_unitWord|当时|到底|来着|大约|实际|总共|一共|现在|要|是|的|\\s)+\$',
  );
  // Only questions that name the unit explicitly enter this veto.
  static final _durationQuestion = RegExp(
    r'多少\s*(?:毫秒|微秒|纳秒|秒(?:钟)?|分钟|小时|ms\b|µs\b)',
    caseSensitive: false,
  );
  static final _multiItem = RegExp(r'分别|合计|总共|一共|一起|以及|再加|加上');
  static final _joinEnding = RegExp(r'(?:和|跟|与|及|、)\s*$');

  static final _missingPrice = RegExp(
    '^($_hanLabel{2,22}?)(?:的?$_priceLabel)?\\s*(?:[:：=]\\s*)?'
    r'(?:另行计价|另行收费|另计费用|另外计价|另外收费|单独计价|另外算|另外计|'
    r'另算|另计|单独算|单算|另收|另外收|未标价|没标价|没有标价|未报价|没报价|'
    r'还没报价|待报价|另议|价待定|价格待定|价没写|没写价格|价格没记|未写价格|'
    r'价格另问|下次再问价)(?:了)?$',
  );
  static final _quantityRow = RegExp(
    '^($_hanLabel{2,22}?)\\s*(?:[:：=]\\s*)?$_number\\s*(?:根|碗|盒|杯|袋|个|份|件|只|双|张|条|瓶|本|扇)\$',
  );
  static final _strongPrice =
      '[¥￥]\\s*$_number|$_number\\s*(?:人民币|美元|港币|欧元|日元|元|块钱|块$_number)';
  static final _pricedRow = RegExp(
    '^($_hanLabel{2,30}?)\\s*(?:(?:[:：=]|的?$_priceLabel(?:是|为)?|是|为|收|卖)\\s*)?'
    '(?:$_strongPrice)(?:\\s*[/／每]$_unitWord)?\$',
  );
  static final _explicitPriceRow = RegExp(
    '^($_hanLabel{2,30}?)\\s*(?:的?$_priceLabel(?:为|是|[:：=])?|卖|收)\\s*$_number(?:块)?\$',
  );
  static final _listPriceRow = RegExp(
    '^($_hanLabel{2,22}?)\\s+$_number(?:[/／]$_unitWord)?\$',
  );
  static final _receiptContext = RegExp(
    r'报价|小票|收据|付款|回单|问价|结账|人工|收费|买.{0,20}(?:东西|物件)',
  );
  static final _pendingPrice = RegExp(
    r'只(?:登记|询问|录入)|先留|暂留|待(?:定|问|报价)|下次(?:再|带过去)|可以做|另(?:问|商量|报价)|等.{0,16}再',
  );
  static final _hanSpan = RegExp(r'^[\u3400-\u9fff]+$');
  static final _currency = RegExp('$_strongPrice|$_number\\s*块');
  static final _numberLabel = RegExp('^$_number\$');
  static final _bareTail = RegExp('(?:$_number|免费|免单|不收钱|不用付钱|不要钱|不收费)\$');
  static final _unclearOwner = RegExp(
    r'^(?:后来|实际|总共|合计|一共|总计|记得|价格|单价|最后|合起来|折后|折扣后|优惠后|'
    r'另付|另外|老板|店员|小票是|确认|补记|他说|她说|说好|这笔|那笔|就这|前面|后面|每|一|单独|补充)',
  );
  static final _scopePrefix = RegExp(r'^(?:其中|而|至于|不过|但是|这次)\s*');
  static final _reportedPrice = RegExp(r'后来|再说|补说|确认|最后|这笔|那笔|店员|老板|记为|实际收');
  static final _sharedPrice = RegExp(
    r'同价|相同价格|一样贵|和它|跟它|同一个价|都是|一起算|共计|合计|合起来',
  );
  static final _explicitDuration = RegExp(
    '$_number\\s*(?:毫秒|微秒|纳秒|'
    r'ms\b|us\b|µs\b|ns\b)|半晌',
    caseSensitive: false,
  );
  static final _timingKey = RegExp(
    '(?:超时|时长|耗时|用时|时延|延迟|间隔|等待|延时|timeout|interval|delay|latency|wait|'
    r'\b[a-z][a-z0-9_]{0,39}ms\b)'
    '(?:时间|阈值|设为|设成|设定为|改到|改为|设置为|是|为|约|定在|[=：:_]){0,5}'
    '\\s*$_number',
    caseSensitive: false,
  );
  static final _otherQuantity = RegExp(
    '$_number\\s*(?:回|次|步|条|笔|批|轮|层|人|件|张|根|袋|元|块钱|厘米|毫米|公斤|毫升|%|％|px\\b|[kmg]b\\b)',
    caseSensitive: false,
  );
  static final _clockQuestion = RegExp(r'几点(?:钟)?|几时');
  static final _day = RegExp(r'(?:周|星期|礼拜)([一二三四五六日天])|工作日|周末');
  static final _sentences = RegExp(r'[。！？!?；;\n]');
  static final _clockValue = RegExp(
    '$_number\\s*[：:]\\s*[0-5０-５][0-9０-９]|$_number\\s*(?:点(?!位)|时(?!间|长|候))',
  );
  static final _pendingTime = RegExp(
    r'待定|未定|再定|再挑|另发|另行|等.{0,16}(?:通知|再定|再选|再挑|确认)|还没(?:定|确认)',
  );
  static final _approximateClock = RegExp(r'早上|上午|下午|傍晚|晚上|凌晨|中午|饭后|饭前|半夜|午后');
  static final _excludedDay = RegExp(r'除了|除去|不包括|不要算|别算|不是');
  static final _inheritedClock = RegExp(
    r'同一时间|同时间|相同时间|时间照旧|时间不变|按原时间|时刻沿用|次日|翌日|第二天|隔天|明天',
  );
  static final _joinedItems = RegExp(r'和|跟|与|及|、');

  static Set<int> _days(String text) => {
    for (final match in _day.allMatches(text))
      if (match[0] == '工作日') ...[
        1,
        2,
        3,
        4,
        5,
      ] else if (match[0] == '周末') ...[
        6,
        7,
      ] else
        '一二三四五六日天'.indexOf(match[1]!).clamp(0, 6) + 1,
  };

  static SearchValueBinding? forQuery(String query) {
    if (query.length > 500) return null;
    final price = _priceQuestion.firstMatch(query);
    if (price != null) {
      final remainder = query.replaceRange(price.start, price.end, ' ');
      if (_multiItem.hasMatch(query) ||
          _priceQuestion.hasMatch(remainder) ||
          _clockQuestion.hasMatch(remainder) ||
          _durationQuestion.hasMatch(remainder) ||
          SearchAnswerEvidence.forQuery(remainder) != null) {
        return null;
      }
      final stem = query
          .substring(0, price.start)
          .replaceFirst(_stemEnding, '');
      return stem.length >= 2 ? SearchValueBinding._(stem, null) : null;
    }
    if (_durationQuestion.hasMatch(query)) {
      return _clockQuestion.hasMatch(query)
          ? null
          : const SearchValueBinding._(null, null);
    }
    if (_clockQuestion.hasMatch(query) && !_excludedDay.hasMatch(query)) {
      final days = _days(query);
      if (days.length == 1) return SearchValueBinding._(null, days.single);
    }
    return null;
  }

  bool permits(String body) {
    if (body.length > 16000) return true;
    final weekday = _weekday;
    if (weekday != null) return _permitsWeekday(body, weekday);
    final stem = _priceStem;
    final clauses = body
        .split(_split)
        .map((part) => part.trim())
        .where((part) => part.isNotEmpty)
        .toList();
    if (stem == null) {
      return !_otherQuantity.hasMatch(body) ||
          SearchAnswerEvidence.duration.hasValue(body) ||
          _explicitDuration.hasMatch(body) ||
          _timingKey.hasMatch(body) ||
          clauses.any(_bareTail.hasMatch);
    }
    if (_sharedPrice.hasMatch(body)) return true;
    if (clauses.length < 2 || clauses.length > 64) return true;
    final targets = <String>{};
    final unpriced = <String, String>{};
    for (final clause in clauses) {
      final matched =
          _missingPrice.firstMatch(clause) ?? _quantityRow.firstMatch(clause);
      final label = matched?.group(1)?.replaceFirst(_scopePrefix, '').trim();
      if (label != null && label.length >= 2 && stem.endsWith(label)) {
        targets.add(label);
        unpriced[clause] = label;
      }
    }
    if (targets.isEmpty) return _permitsPriceList(body, clauses, stem);
    if (targets.length != 1) return true;
    final target = targets.single;
    if (_joinEnding.hasMatch(stem.substring(0, stem.length - target.length))) {
      return true;
    }
    var otherPrice = false;
    for (final clause in clauses) {
      if (unpriced[clause] == target) continue;
      if (clause.contains(target)) return true;
      final owner =
          (_pricedRow.firstMatch(clause) ??
                  _explicitPriceRow.firstMatch(clause))
              ?.group(1);
      final label = owner?.trim();
      if (label != null && _clearOwner(label)) {
        if (target.contains(label)) return true;
        otherPrice = true;
      } else if (_currency.hasMatch(clause) || _bareTail.hasMatch(clause)) {
        // An unattached value could be an answer in implicit context.
        return true;
      }
    }
    return !otherPrice;
  }

  static bool _clearOwner(String label) =>
      !_unclearOwner.hasMatch(label) &&
      !_reportedPrice.hasMatch(label) &&
      !_numberLabel.hasMatch(label);

  static bool _permitsPriceList(
    String body,
    List<String> clauses,
    String stem,
  ) {
    if (!_receiptContext.hasMatch(body) || _joinedItems.hasMatch(stem)) {
      return true;
    }
    final tail = stem.length > 32 ? stem.substring(stem.length - 32) : stem;
    String? target;
    String? pendingClause;
    for (final clause in clauses) {
      final pending = _pendingPrice.firstMatch(clause);
      if (pending == null ||
          _currency.hasMatch(clause) ||
          _bareTail.hasMatch(clause)) {
        continue;
      }
      final subject = clause.substring(0, pending.start);
      final anchor = _sharedAnchor(tail, subject);
      if (anchor == null) continue;
      if (pendingClause != null) return true;
      pendingClause = clause;
      target = anchor.substring(anchor.length - 2);
    }
    if (pendingClause == null || target == null) return true;
    var competing = 0;
    for (final clause in clauses) {
      if (clause == pendingClause) continue;
      if (clause.contains(target)) return true;
      final label =
          (_listPriceRow.firstMatch(clause) ??
                  _pricedRow.firstMatch(clause) ??
                  _explicitPriceRow.firstMatch(clause))
              ?.group(1)
              ?.trim();
      if (label != null && _clearOwner(label)) {
        competing++;
      } else if (_currency.hasMatch(clause) || _bareTail.hasMatch(clause)) {
        return true;
      }
    }
    return competing < 2;
  }

  static String? _sharedAnchor(String query, String clause) {
    for (var size = query.length.clamp(0, 8); size >= 3; size--) {
      for (var end = query.length; end >= size; end--) {
        final part = query.substring(end - size, end);
        if (_hanSpan.hasMatch(part) && clause.contains(part)) return part;
      }
    }
    return null;
  }

  static bool _permitsWeekday(String body, int requested) {
    if (_inheritedClock.hasMatch(body)) return true;
    var otherTime = false;
    var pending = false;
    for (final sentence in body.split(_sentences)) {
      final days = _days(sentence);
      if (_clockValue.hasMatch(sentence)) {
        if (days.isEmpty || days.contains(requested)) return true;
        otherTime = true;
      } else if (days.contains(requested)) {
        if (_approximateClock.hasMatch(sentence)) return true;
        if (_pendingTime.hasMatch(sentence)) pending = true;
      }
    }
    return !otherTime || !pending;
  }
}
