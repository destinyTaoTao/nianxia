import 'search_text.dart';

typedef SearchModelLabel = ({String code, String? variant});

/// Titles and variants can disambiguate two close semantic matches.
/// Missing or ambiguous identifiers are not evidence of a conflict.
class SearchIdentity {
  const SearchIdentity._(this._code, this._title, this._reference);
  final SearchModelLabel? _code;
  final String? _title;
  final ({String kind, String value})? _reference;

  // A numeric suffix needs its own dash. Do not split the digits of a
  // plain model number, or read a following amount or date as a variant.
  static final _modelCode = RegExp(
    r'(?<![a-z0-9-])([a-z]{1,8}[ -]?[0-9]{1,8}|(?<=型号|机型)\s*[0-9]{2,8})'
    r'(?:[ -]*(pro[ -]*max|pro|plus|max|ultra|mini|lite|air|se|neo|basic|standard|compact|'
    r'mk[ -]?(?:[234]|iii|ii|iv)|iii|ii|iv|[a-z][0-9]{0,2}|[二三四]代|旗舰版|标准版|轻量版|'
    r'[0-9]{1,4}(?=\s*号)|(?<=-)[0-9]{1,6}'
    r'(?!\s*(?:[年月日时点元块层排件折次天周岁度℃℉%米寸]|分钟|小时|公里|厘米|公斤|毫升|人民币)))'
    r')?(?![a-z0-9-])',
  );
  static final _modelSeparation = RegExp(r'[-\s]+');
  static const _modelVariantAliases = {
    'mkii': 'ii',
    'mkiii': 'iii',
    'mkiv': 'iv',
    'mk2': 'ii',
    'mk3': 'iii',
    'mk4': 'iv',
    '二代': 'ii',
    '三代': 'iii',
    '四代': 'iv',
  };
  static Set<SearchModelLabel> modelsIn(String text) =>
      _models(foldSearchText(text));

  static Set<SearchModelLabel> _models(String folded) => {
    for (final match in _modelCode.allMatches(folded))
      (
        code: match[1]!.replaceAll(_modelSeparation, ''),
        variant: normalizedVariant(match[2]),
      ),
  };

  static String? normalizedVariant(String? label) {
    final text = label?.replaceAll(_modelSeparation, '');
    return _modelVariantAliases[text] ?? text;
  }

  static bool sameModel(SearchModelLabel own, SearchModelLabel other) =>
      own.code == other.code &&
      (own.variant == null ||
          other.variant == null ||
          own.variant == other.variant);

  static String? modelAtStart(String label) =>
      _modelCode.matchAsPrefix(foldSearchText(label))?[0];

  static final _titlePattern = RegExp(r'《([^《》\n]{2,80})》');
  static final _punctuation = RegExp(r'[\s·:：,，。—-]+');
  static final _comparison = RegExp(
    r'相比|比起|比较|区别|差别|不同版本|对比|兼容|通用|共用|适用|类似|其他型号|其他版本|'
    r'同系列|同款|都能用|也能用|通配|全系|更正|改成|改为|又名|也叫|原名|别名|译名|简称|别称',
  );
  static final _incompatible = RegExp(r'(?:不|不能|无法|没法|不可)(?:兼容|通用|共用|适用|通配)');

  // Common title variants can soften a conflict. Never rewrite a record,
  // its literal search keys or its displayed title.
  static const _traditional =
      '風裡書與遠間聞見綠園報週歸記讀詩詞愛夢紅藍葉樹時門國來這線說點畫當會語學電視歲東開體長曆歷傳論變遊觀尋產兒臺於親癲蹤燈鐵';
  static const _simplified =
      '风里书与远间闻见绿园报周归记读诗词爱梦红蓝叶树时门国来这线说点画当会语学电视岁东开体长历历传论变游观寻产儿台于亲癫踪灯铁';
  static final _titleForms = RegExp('[$_traditional]');
  static String _clean(String text) => text
      .replaceAll(_punctuation, '')
      .replaceAllMapped(
        _titleForms,
        (m) => _simplified[_traditional.indexOf(m[0]!)],
      );

  // Compare identifiers only under the same explicit label. In particular,
  // "工单 120 元" is an amount and "工单 2026-05-04" may be a date.
  static const _kind = r'(工单|订单|发票|运单|快递单|合同|资产|货单|入藏|登记|批次)';
  static final _label = RegExp(_kind);
  static final _referencePattern = RegExp(
    '$_kind'
    r'(?:单号|编号|号码?)?\s*(?:为|是|[:#])?\s*'
    r'([a-z0-9]{1,20}(?:[-_][a-z0-9]{1,20}){0,3})'
    r'(?![a-z0-9_-]|\s*(?:[年月日元块点时天周个张件份台号楼层]|分钟|小时|人民币|美元|港币|欧元|rmb|cny|[.,:/]\d))',
  );
  static final _date = RegExp(r'^[12]\d{3}-\d{1,2}(-\d{1,2})?$');
  static final _currency = RegExp(r'^(?:(?:rmb|cny)\d+|\d+(?:rmb|cny))$');
  static final _digits = RegExp(r'\d');
  static final _separator = RegExp(r'[-_]');

  static bool _isCode(String code) =>
      code.length >= 2 &&
      _digits.hasMatch(code) &&
      !_date.hasMatch(code) &&
      !_currency.hasMatch(code);

  static Iterable<({String kind, String value})> _references(
    String folded,
  ) sync* {
    for (final m in _referencePattern.allMatches(folded)) {
      final code = m[2]!;
      if (!_isCode(code)) continue;
      yield (kind: m[1]!, value: code.replaceAll(_separator, ''));
    }
  }

  // Only the payment evidence reader sees the masked text. The full code
  // is still available for identity checks, keyword matching and snippets.
  static String withoutReferenceCodes(String body) {
    if (!_label.hasMatch(body)) return body;
    final folded = foldSearchText(body);
    return folded.replaceAllMapped(
      _referencePattern,
      (m) => _isCode(m[2]!) ? m[1]! : m[0]!,
    );
  }

  // Distinct from the "1:", "2:" and "3:" literal posting namespaces.
  static String _term(({String kind, String value}) key) =>
      'ref:${key.kind}:${key.value}';

  static Set<String> referenceTerms(String folded) {
    if (folded.length > 4096 || !_label.hasMatch(folded)) return const {};
    return _references(folded).map(_term).toSet();
  }

  String? get referenceTerm => _reference == null ? null : _term(_reference);

  static SearchIdentity? forReferenceQuery(String query) {
    if (query.length > 256 || !_label.hasMatch(query)) return null;
    final identity = forQuery(query);
    return identity?._reference == null ? null : identity;
  }

  static SearchIdentity? forQuery(String query) {
    if (query.length > 256 || _comparison.hasMatch(query)) return null;
    final folded = foldSearchText(query);
    final code = _models(folded).singleOrNull;
    final title = _titlePattern.allMatches(folded).singleOrNull?[1];
    final reference = _references(folded).singleOrNull;
    if (code?.variant == null && title == null && reference == null) {
      return null;
    }
    return SearchIdentity._(
      code,
      title == null ? null : _clean(title),
      reference,
    );
  }

  static bool conflictingVariants(SearchModelLabel? requested, String text) {
    if (requested == null || requested.variant == null) return false;
    return _different(requested, modelsIn(text).singleOrNull);
  }

  static bool _different(SearchModelLabel requested, SearchModelLabel? named) {
    return named != null &&
        named.code == requested.code &&
        named.variant != null &&
        !sameModel(requested, named);
  }

  bool permits(String body) {
    if (body.length > 4096) return true;
    // A negative statement (e.g. incompatible sockets) does not make
    // the differently labelled part applicable to the requested variant.
    if (_comparison.hasMatch(body) &&
        (_code == null ||
            _comparison.hasMatch(body.replaceAll(_incompatible, '')))) {
      return true;
    }
    late final folded = foldSearchText(body);
    final code = _code;
    if (code != null &&
        code.variant != null &&
        _different(code, _models(folded).singleOrNull)) {
      return false;
    }
    final reference = _reference;
    if (reference != null && body.contains(reference.kind)) {
      final other = _references(folded)
          .where((v) => v.kind == reference.kind)
          .singleOrNull;
      if (other != null && other.value != reference.value) return false;
    }
    final title = _title;
    if (title == null || !body.contains('《')) return true;
    final other = _titlePattern.allMatches(folded).singleOrNull?[1];
    if (other == null || _clean(folded).contains(title)) return true;
    // A shortened title is not an explicit contradiction.
    return title.contains(_clean(other));
  }
}
