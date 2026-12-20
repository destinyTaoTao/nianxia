import 'search_answer_evidence.dart';

/// Checks the ownership of a number proposed in a question.
/// An explicit value in the right scope can confirm or correct the question.
class SearchValueClaim {
  const SearchValueClaim._(this._kind, this._key, this._query);
  final _ClaimKind _kind;
  final String _key;
  final String _query;

  static const _number =
      r'(?:[0-9]{1,10}(?:\.[0-9]{1,6})?|[零〇一二三四五六七八九十百千万两]{1,16})';
  static final _verifying = RegExp(r'是否|是不是|对不对|吗|记录在哪|找一下|[？?]$');
  static final _patterns = <_ClaimKind, RegExp>{
    _ClaimKind.price: RegExp(
      '($_number)\\s*(?:元(?!素|组|函数|运算|件|音|[一二三四五六七八九十]次方程)|圆|块钱|块(?!布|木|板|砖|玻璃)'
      r'(?:([0-9零〇一二三四五六七八九])(?:角|毛)?'
      r'(?=一(?:根|碗|屉|杯|瓶|份|个|件|张|袋|套|枚)|[^0-9零〇一二三四五六七八九十百千万]|$)|'
      r'(?![0-9零〇一二三四五六七八九十百千万])))',
    ),
    _ClaimKind.clock: RegExp(r'([0-9]{1,2})\s*:\s*([0-5][0-9])'),
    _ClaimKind.date: RegExp('(?:($_number)月\\s*)?($_number)\\s*(?:日|号)'),
    _ClaimKind.weekday: RegExp(r'(?:周|星期|礼拜)([一二三四五六日天])'),
    _ClaimKind.duration: RegExp(
      '($_number)\\s*(?:个\\s*)?(毫秒|微秒|纳秒|秒钟|秒|分钟|小时|钟头|天)',
    ),
  };
  static final _missing = <_ClaimKind, RegExp>{
    _ClaimKind.price: RegExp(
      r'(?:价签|价格|报价|单价|费用|运费|费).{0,10}(?:空着|留空|待定|没填|未填|未定)|'
      r'(?:价|费).{0,8}不在.{0,8}(?:单|报价)|'
      r'(?:没|没有|未|尚未)(?:标价|列价格|报价|报.{0,8}费用|给价|'
      r'(?:印|写|填|记录|回)(?:单价|价格|金额|运费|报价)|.{1,8}的价格)|'
      r'另(?:行)?(?:报价|核价|开单|算|计)|单独(?:核价|计费)|'
      r'等.{0,16}(?:再报|才给价)|还等算成本',
    ),
    _ClaimKind.clock: RegExp(
      r'(?:没|没有|未|尚未)(?:回|给|写|填|记录).{0,10}(?:时间|时刻|几点|钟点)|'
      r'没有预约时刻|(?:时间|时刻|钟点).{0,8}(?:待定|留空|空着)|另(?:发|定)时间',
    ),
    _ClaimKind.date: RegExp(
      r'(?:没|没有|未|尚未).{0,8}(?:回|给|写|填|记录).{0,12}(?:日期|哪天|日子)|'
      r'(?:日期|日子).{0,10}(?:待定|留空|空着|未定)|只能看到地点|只有地点',
    ),
    _ClaimKind.weekday: RegExp(
      r'(?:场次|时间|日期|班次|排期|哪天).{0,12}(?:待定|留空|空着|未定|等.{0,8}(?:通知|消息))|'
      r'(?:没有|没|未)(?:填|给|写|记录).{0,12}(?:日期|星期|哪天)',
    ),
    _ClaimKind.duration: RegExp(
      r'没掐表|(?:没|没有|未|尚未)(?:填|记|记录|给).{0,10}(?:耗时|用时|时长|工时)|'
      r'(?:耗时|用时|时长|工时|起止).{0,10}(?:空着|留空|横杠|待定|还没出|未出)',
    ),
  };
  static final _priceContext = RegExp(r'单价|售价|价钱|价|费用|报价');
  static final _labeledPrice = RegExp(
    '(?:(?:价(?:格|钱)?|费(?:用)?|押金|租金)(?:是|为|定在|[=:])|标价|报价|售价|单价)\\s*'
    '($_number)\\s*(?=吗|么|吧|对不对|[?？])',
  );
  static final _unitlessPrice = RegExp(
    r'([0-9]{1,8})(?=\s*(?:一|每)(?:瓶|份|张|件|个|根|块|套))',
  );
  static final _sentenceBreak = RegExp(r'[。；;！？!?\n]');
  static final _clauseBreak = RegExp(r'[，,、]');
  static final _han = RegExp(r'^[\u3400-\u9fff]+$');
  static final _fullWidth = RegExp(r'[\uff01-\uff5e]');
  static final _inheritance = RegExp(
    r'同价|同一时间|相同时间|同时开|都(?:是|在|为|按)|也(?:是|按|在)|沿用|照旧|'
    r'后来补|实为|补记|更正|更新|改到|改成|现定|现为|确认是|次日|次年|同日',
  );
  static final _comparison = RegExp(r'^(?:和|与|跟|相比|对照)');
  static final _compound = RegExp(r'分别|加起来|加在一起|合计|以及|另一个问题');
  static final _weakOwner = RegExp(
    r'^(?:实际|后来|最后|这笔|那笔|这个|那个|这一项|老板|店员|确定|补|总计|合计|一共|按|预估|约)',
  );
  static final _generic = RegExp(
    r'^(?:多少|哪款|东西|那份|那次|这个|那个|单价|售价|价格|价钱|费用|金额|报价|'
    r'现在|多少元|多少钱|多少钱吗|了多少|是多少|是多少吗|的价格|记录在哪|是不是|'
    r'的时候|一共花|几分钟|有没有|在那里|有没有记|没记录)$',
  );
  static final _bareTail = RegExp('$_number\$');
  static final _standaloneUnit = RegExp(r'^每(?:个|份|张|件|瓶|套|块|次)\s*');
  static final _amountSupport = RegExp(
    '[¥￥]\\s*$_number|(?:价|费|收(?:了)?|付(?:了)?|卖)\\s*[:是为]?\\s*$_number|'
    r'免费|免单|不收费|不用付钱',
  );
  static final _identifier = RegExp('$_number(?:号|楼|层|区|期)?\$');
  static final _hanInteger = RegExp(
    r'^([一二三四五六七八九]千)?([一二三四五六七八九]百)?([一二三四五六七八九]?十)?([零一二三四五六七八九]?)$',
  );

  static SearchValueClaim? forQuery(String normalized) {
    if (normalized.length > 500 ||
        !_verifying.hasMatch(normalized) ||
        _compound.hasMatch(normalized)) {
      return null;
    }
    final claims = <(_ClaimKind, String)>[];
    for (final entry in _patterns.entries) {
      for (final match in entry.value.allMatches(normalized)) {
        claims.add((entry.key, _valueKey(entry.key, match)));
      }
    }
    if (claims.isEmpty) {
      final number =
          _labeledPrice.firstMatch(normalized) ??
          (_priceContext.hasMatch(normalized)
              ? _unitlessPrice.firstMatch(normalized)
              : null);
      if (number != null) claims.add((_ClaimKind.price, _numeric(number[1]!)));
    }
    if (claims.length != 1) return null;
    return SearchValueClaim._(claims.single.$1, claims.single.$2, normalized);
  }

  bool permits(String rawBody) {
    if (rawBody.length > 16000 || _inheritance.hasMatch(rawBody)) return true;
    final body = rawBody.replaceAllMapped(
      _fullWidth,
      (m) => String.fromCharCode(m[0]!.codeUnitAt(0) - 0xfee0),
    );
    final pattern = _patterns[_kind]!;
    final missing = _missing[_kind]!;
    String? anchor;
    var missingAt = 0;
    final clauses = <String>[];
    for (final sentence in body.split(_sentenceBreak)) {
      String? previous;
      for (final rawClause in sentence.split(_clauseBreak)) {
        final clause = rawClause.trim();
        if (clause.isEmpty) continue;
        if (clauses.length >= 64) return true;
        clauses.add(clause);
        final absent = missing.firstMatch(clause);
        if (absent != null && !pattern.hasMatch(clause)) {
          // The item may be named in the immediately preceding clause.
          final prefix = previous ?? '';
          final own =
              _findAnchor(_query, clause.substring(0, absent.end)) ??
              (_comparison.hasMatch(prefix)
                  ? null
                  : _findAnchor(_query, prefix));
          if (own != null) {
            if (anchor != null && anchor != own) return true;
            anchor = own;
            missingAt = clauses.length - 1;
          }
        }
        previous = clause;
      }
    }
    if (anchor == null) return true;
    // Protect a shortened label, a value revealed in a continuation, or a
    // correction of the proposed number for the requested item.
    final alias = anchor.substring(anchor.length - 2);
    var competing = false;
    for (final (i, clause) in clauses.indexed) {
      if (_bareTail.hasMatch(clause)) return true;
      // A previous price on 红雨伞 cannot confirm 蓝雨伞 just because
      // both end with 雨伞. Preserve a short label or a later correction.
      final shortName = i > missingAt || _kind != _ClaimKind.price
          ? clause.contains(alias)
          : clause.startsWith(alias);
      if ((clause.contains(anchor) || shortName) &&
          _hasSupport(clause, pattern)) {
        return true;
      }
      for (final match in pattern.allMatches(clause)) {
        final owner = clause
            .substring(0, match.start)
            .trim()
            .replaceFirst(_standaloneUnit, '');
        if (owner.length < 2 || _weakOwner.hasMatch(owner)) return true;
        if (_valueKey(_kind, match) == _key) competing = true;
      }
    }
    return !competing;
  }

  bool _hasSupport(String clause, RegExp pattern) =>
      pattern.hasMatch(clause) ||
      switch (_kind) {
        _ClaimKind.price => _amountSupport.hasMatch(clause),
        _ClaimKind.clock => SearchAnswerEvidence.clock.hasValue(clause),
        _ClaimKind.duration => SearchAnswerEvidence.duration.hasValue(clause),
        _ClaimKind.date || _ClaimKind.weekday => false,
      };

  String? _findAnchor(String query, String clause) {
    final minimum = _kind == _ClaimKind.price ? 2 : 3;
    if (clause.length < minimum) return null;
    final tail = query.length > 64 ? query.substring(query.length - 64) : query;
    for (var size = clause.length.clamp(0, 8); size >= minimum; size--) {
      for (var end = tail.length; end >= size; end--) {
        final word = tail.substring(end - size, end);
        if (!_han.hasMatch(word) || _generic.hasMatch(word)) continue;
        final position = clause.indexOf(word);
        if (position < 0) continue;
        final inQuery = _identifier.stringMatch(tail.substring(0, end - size));
        final inClause = _identifier.stringMatch(clause.substring(0, position));
        if (inQuery == inClause) return word;
      }
    }
    return null;
  }

  static String _valueKey(_ClaimKind kind, Match m) => switch (kind) {
    _ClaimKind.price => _priceKey(m),
    _ClaimKind.clock => '${_numeric(m[1]!)}:${_numeric(m[2]!)}',
    _ClaimKind.date =>
      '${m[1] == null ? '' : _numeric(m[1]!)}/${_numeric(m[2]!)}',
    _ClaimKind.weekday => m[1] == '天' ? '日' : m[1]!,
    _ClaimKind.duration =>
      '${_numeric(m[1]!)} ${switch (m[2]) {
        '秒钟' => '秒',
        '钟头' => '小时',
        final unit => unit,
      }}',
  };

  static String _priceKey(Match match) {
    final whole = _numeric(match[1]!);
    final jiao = match[2];
    if (jiao == null) return whole;
    final amount = double.tryParse(whole);
    if (amount == null || amount.truncateToDouble() != amount) return match[0]!;
    return (amount + double.parse(_numeric(jiao)) / 10).toString();
  }

  static String _numeric(String token) {
    final parsed = double.tryParse(token);
    if (parsed != null) return parsed.toString();
    const digits = '零一二三四五六七八九';
    final text = token.replaceAll('〇', '零').replaceAll('两', '二');
    final digit = digits.indexOf(text);
    if (text.length == 1 && digit >= 0) return digit.toDouble().toString();
    final integer = _hanInteger.firstMatch(text.replaceAll('零', ''));
    if (integer == null) return token;
    if (integer[4]!.isNotEmpty &&
        integer[3] == null &&
        (integer[1] != null || integer[2] != null) &&
        !text.contains('零')) {
      return token; // A colloquial ending such as 一百二 is ambiguous.
    }
    var value = 0;
    for (final (group, place) in [(1, 1000), (2, 100), (3, 10), (4, 1)]) {
      final part = integer[group];
      if (part == null || part.isEmpty) continue;
      value += place * (part == '十' ? 1 : digits.indexOf(part[0]));
    }
    return value.toDouble().toString();
  }
}

enum _ClaimKind { price, clock, date, weekday, duration }
