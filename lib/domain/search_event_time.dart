import 'search_answer_evidence.dart';

enum _Field { clock, duration, day, month, year, when }

/// Use the event named by the question, not just the presence of a date or
/// timer in the note. Corrections and shared appointments can cross clauses.
class SearchEventTime {
  const SearchEventTime._(this._field, this._topic, this._question);
  final String _question;
  final _Field _field;
  final List<String> _topic;

  static const _number = r'(?:[0-9０-９]{1,4}|[零〇一二三四五六七八九十百两半]{1,8})';
  static final _clock = RegExp(
    '$_number\\s*[:：]\\s*[0-5０-５][0-9０-９]|'
    '$_number\\s*(?:点(?!位)|时(?!间|长|候|区|期|代|段|差|空|态))',
  );
  static final _duration = RegExp(
    '$_number\\s*(?:个?半?)?(?:小时|钟头|刻钟|分半|分钟|[毫微纳]?秒|天|周|个月|星期)|'
    r'[0-9]+\s*ms\b|半小时|一会儿',
  );
  static final _day = RegExp(
    '(?:周|礼拜|星期)[一二三四五六日天末]|工作日|'
    '$_number\\s*月(?:\\s*$_number\\s*[号日]?)?|'
    '$_number\\s*(?:号(?![桌柜楼门站岗机车线针座]|检票口|登机口)|日(?!期))|'
    r'(?:\d{4}[-./年][01]?\d[-./]|(?<![a-z0-9])(?:0?[1-9]|1[0-2])/)(?:0?[1-9]|[12]\d|3[01])(?!\d)',
  );
  static final _relativeDay = RegExp(
    r'[前昨今明后][天日早晚]|翌日|次日|[上下本这]个?[周月]|[月年][底中末初]|'
    r'大后天|周末|元旦|除夕|春节|国庆|中秋|端午|清明|放假|节前|节后|'
    '$_number\\s*(?:天|日|周)(?:以|之)?[前后内]',
  );
  static final _year = RegExp(
    r'[零〇一二三四五六七八九0-9０-９]{2,4}年|[前去今明后]年|(?:19|20)[0-9]{2}|'
    r'公元前?[0-9０-９一二三四五六七八九十]{1,3}世[纪紀]',
  );
  // Keep abbreviated calendar years like "98年", but not "花了 12 年".
  static final _datedHeading = RegExp(
    r'^\s*[0-9０-９]{3,4}\s*年(?:[（(][^（）()]{1,18}[）)])?(?:[一二三四五六七八九十0-9]{1,2}月)?\s*$',
  );
  static final _elapsedYears = RegExp(
    r'(?:历时|持续|用了|用时|花了|已满|已有|整整|长达|超过)\s*[0-9０-９]{1,2}\s*年',
  );
  static bool _hasYear(String text) =>
      _year.hasMatch(text) &&
      _year.hasMatch(text.replaceAll(_elapsedYears, ' '));

  static final _unassigned = RegExp(
    r'想不起.{0,12}哪|(?:忘了|不清楚|不知道).{0,8}(?:哪项|哪一|对应)|抬头没写|'
    r'(?:原消息|来源|信封|原件|凭据).{0,12}(?:没找|找不到|没.{0,3}存|没保留)|没留下.{0,8}(?:抬头|名字)',
  );
  static final _joint = RegExp(r'和|以及|与|两项|分开|分两|两轮');
  static final _part = RegExp(r'单(?:独|这|那)|这一项|只做|第[一二三\d]+轮|最后一[轮次]');
  static final _totalOnly = RegExp(r'累计时间|(?:一共|合计|总共).{0,24}(?:没|未|缺|分项|逐项)');
  static final _afterWarmup = RegExp(
    r'(?:预热|预烤|暖机|空转)(?:了|完)?(?:之|以)?后|'
    r'(?:加|倒|放|装|投|入).{0,5}(?:进去|完|后).{0,4}(?:再|还要|还得)',
  );
  static final _advance = RegExp(r'提前|事先');
  static final _late = RegExp(r'迟到|晚到|晚点|迟了|延后');
  static final _setting = RegExp(r'[高中低](?:档|挡|速|温|压|水位|位模式|频|功率)(?![度率表计器])');
  static String? _uniqueSetting(String text) => _setting
      .allMatches(text)
      .singleOrNull?[0]
      ?.replaceAll('挡', '档')
      .replaceAll('水位', '位')
      .replaceAll('位模式', '位');
  static final _warmup = RegExp(r'预热|预烤|空转|暖机');
  static final _return = RegExp(r'返程|回程|回来|回去|返回');
  static final _outbound = RegExp(r'去程|去[^，,。]{0,10}那班|出发去');
  static final _relative = RegExp(r'到齐|完成后|结束后|会后|吃完|开会前|确认后|一到.{0,5}就');
  static final _vaguePoint = RegExp(r'(?:[少多小远长短晚早点好快慢改调]一?点|一点的|一点[点儿]|有一点)');
  // With a single labelled clock, the time of opening does not establish
  // closing, nor does departure establish arrival. Ranges and offsets can.
  static final _endpointPairs = [
    (
      RegExp(r'开门|开馆|开园|开场|入场|开始|开课|上课|开演|开会|开工|上班'),
      RegExp(r'关门|闭馆|闭园|闭店|打烊|闭幕|散场|收摊|结束|下课|散会|收工|下班|营业(?:到|至)|截至'),
    ),
    (RegExp(r'出发|发车|起飞|离港|上车'), RegExp(r'到站|到达|到港|降落|落地|下车')),
  ];
  static final _range = RegExp(
    '$_number\\s*(?:点|时)?\\s*[-~～–—至到]\\s*$_number\\s*(?:点|时|[:：])',
  );
  static final _offset = RegExp(
    '^\\s*$_number\\s*(?:个半?|半)?(?:小时|钟头|分钟|刻钟)(?:以|之)?[前后]',
  );

  static const _elapsedLabel = r'(?:车程|全程|航程|持续|时长|耗时|用时|历时|共需)';
  static final _elapsed = RegExp('^\\s*$_elapsedLabel');
  static final _durationOffset = RegExp(_elapsedLabel);

  // A personal side trip cannot supply an additional endpoint. Only
  // disqualify it when an opposite endpoint is explicit in the same note.
  static final _sideTrip = RegExp(
    r'我(?:们)?.{0,16}(?:回家|到家|去帮忙|去买票|去领票|到门口|离开|走了)',
  );
  static final _unconfirmed = RegExp(
    r'以.{0,6}为准|另行|再通知|没.{0,3}通知|未定|待定|另发|再定|没记|还没定',
  );

  // Opposed steps, not a list of all possible actions. An unlabelled
  // time, a shared step or a total duration remains eligible.
  static final _steps = [
    (_warmup, RegExp(r'运行|工作|清洗|洗完|洗一[次轮]|洗涤|加工|打印一[张份]')),
    (RegExp(r'升温|加热'), RegExp(r'降温|冷却|放凉|晾(?:凉|干|了)|晾置')),
    (RegExp(r'静置|醒发|醒面|发酵|浸泡|腌制'), RegExp(r'煎|烹煮|蒸|炖|焖|烘烤|油炸')),
  ];
  static final _inclusive = RegExp(r'全程|总共|一共|合计|总时长|包含|算上|加起来');

  bool _oppositeStep(List<String> clauses) {
    if (_inclusive.hasMatch(_question)) return false;
    for (final (a, b) in _steps) {
      final first = a.hasMatch(_question);
      if (first == b.hasMatch(_question)) continue;
      final wanted = first ? a : b;
      final other = first ? b : a;
      if (clauses
          .where(_hasTime)
          .every(
            (clause) =>
                other.hasMatch(clause) &&
                !wanted.hasMatch(clause) &&
                !_inclusive.hasMatch(clause) &&
                !_afterWarmup.hasMatch(clause),
          )) {
        return true;
      }
    }
    return false;
  }

  bool? _endpointEvidence(List<String> clauses, int last) {
    for (final (a, b) in _endpointPairs) {
      final start = a.hasMatch(_question);
      if (start == b.hasMatch(_question)) continue;
      final requested = start ? a : b;
      final opposite = start ? b : a;
      if (last + 1 < clauses.length && opposite.hasMatch(clauses[last])) {
        final next = clauses[last + 1];
        if (_offset.hasMatch(next) && requested.hasMatch(next) ||
            _elapsed.hasMatch(next) && _duration.hasMatch(next)) {
          return true;
        }
      }
      final timed = clauses.where(_hasTime);
      if (clauses
              .skip(last + 1)
              .any(
                (part) =>
                    requested.hasMatch(part) && _unconfirmed.hasMatch(part),
              ) &&
          !timed.any(
            (part) => requested.hasMatch(part) || _range.hasMatch(part),
          )) {
        return false;
      }
      final wrongEndpointOnly =
          timed.any(opposite.hasMatch) &&
          timed.every(
            (part) =>
                (opposite.hasMatch(part) || _sideTrip.hasMatch(part)) &&
                !requested.hasMatch(part) &&
                !_range.hasMatch(part) &&
                !(_durationOffset.hasMatch(part) && _duration.hasMatch(part)) &&
                _clock.allMatches(part).take(2).length < 2,
          );
      if (wrongEndpointOnly) return false;
    }
    return null;
  }

  static final _askMonth = RegExp(r'哪一?个?月份?|(?<![前后这那头近每])几月(?!几[号日])');
  static final _month = RegExp(
    r'(?<![0-9０-９])(?:0?[1-9]|1[0-2]|０?[１-９]|１[０１２])月|'
    r'(?:十[一二]?|[一二三四五六七八九正腊冬])月|[本这上下当次]个?月|来月|'
    r'\d{4}[-./年](?:0?[1-9]|1[0-2])(?:[-./月]|\b)',
  );
  static final _period = RegExp(r'早上|上午|下午|晚上|中午|傍晚|凌晨');
  static final _askYear = RegExp(r'哪一?年(?!级|龄|代)');
  static final _when = RegExp(
    r'(?:什么时候|何时).{0,6}(?:开始|结束|签收|开门|关门|开会|开工|发车|集合|开场|到达|到期|失效|截止|终止|过期|作废)',
  );
  static final _expiry = RegExp(r'有效期|到期|截止|失效|终止|过期|作废');
  // A term tied to activation or delivery can answer an expiry question
  // even when the note doesn't spell out the calendar date.
  static const _term = '$_number\\s*个?(?:年(?!级|龄)|月|周|天|日)';
  static final _validity = RegExp(
    r'永久|终身|长期有效|无期限|不限期|不过期|不失效|没有到期|自动续期|'
    '(?<!打算|计划)$_term(?:后|内|有效|到期|失效|截止|保修|质保|保质)|'
    '(?:有效期?|保修期?|保质期?|质保期?|期限|期满|满|起算|起可用|'
    '从[^，,。；;!?！？\\n]{1,10}算)\\s*(?:是|为|[:：])?\\s*$_term',
  );
  static final _askDay = RegExp(
    r'哪(?:一)?天|哪(?:一)?日|礼拜几|星期几|周几|几月|哪月|'
    r'(?:月|约|约了|约在|约到|定在|排在|改到)几号(?!\s*(?:[桌柜楼门站岗线针座]|车[厢道位]|机[房位]|检票口|登机口))|'
    r'几号(?:见面|开始|上门|结束|交付|出发|到货|到站)',
  );
  static final _verify = RegExp(r'是否|是不是|对不对|对吧|对吗|吗|吧|么|[?？]$');
  static final _otherField = RegExp(
    r'哪里|哪儿|哪边|往哪|哪[个种位本条只样]|什么|谁|多少|元|块钱|收款|费用|工钱|为何|几点注意|怎么|如何|'
    r'日期和|说过哪些|叫啥|原因|有没有记|待定|没定',
  );
  static final _breaks = RegExp(r'[，,；;。！？!?\n]');
  static final _sameDay = RegExp(r'也(?:是|在|定在|排在|改到)(?:那|同一)天');
  static final _continuation = RegExp(
    r'同一时间|时间照旧|同时|一起(?:开始|进行|出发|结束|算)|照旧|同样|沿用|也按|更正|前者|后者|'
    r'这(?:个|段)?时间|这个点|说的是|指的是|这是|写的是|分别|挪到|改到|记得带|别忘带|到时带',
  );
  static final _pending = RegExp(
    r'另行|另有|通知|另发|再定|再挑|再选|等.{0,18}再|没记|没给|没填|没写|没排|没回|'
    r'没约|没有约|未定|没测|改天|未测|没给号|点了取消|待定|未排|未给|缺失|空着|留空|没记录|另起|忘了|只登记|还要确认',
  );
  static final _filler = RegExp(
    r'语音备忘录|录音记录|星期几|周几|几点|几号|分钟|小时|秒钟|钟头|日期|时刻|时间|时长|耗时|安排|原来|当时|后来|开始|之前|之后|'
    r'估计|预计|就行|定在|定于|下午|上午|早上|晚上|还是|那次|这次|最后|实际|已经|多少|多久|时候|'
    r'[^㐀-鿿]|[的是在来要都一了我把吗给用几哪个也这那]',
  );
  static final _words = RegExp(r'[㐀-鿿]{2,}');

  static String _withoutTime(String text) => text
      .replaceAll(_clock, ' ')
      .replaceAll(_day, ' ')
      .replaceAll(_duration, ' ')
      .replaceAll(_relativeDay, ' ')
      .replaceAll(_filler, ' ');

  static SearchEventTime? forQuery(
    String query, {
    required SearchAnswerEvidence? shape,
  }) {
    if (query.length > 200) return null;
    _Field field;
    if (shape == SearchAnswerEvidence.clock) {
      field = _Field.clock;
    } else if (shape == SearchAnswerEvidence.duration) {
      field = _Field.duration;
    } else if (shape != null) {
      return null;
    } else if (_when.hasMatch(query)) {
      field = _Field.when;
    } else if (_askMonth.hasMatch(query) && !_askDay.hasMatch(query)) {
      field = _Field.month;
    } else if (_askDay.hasMatch(query)) {
      if (_askDay.allMatches(query).take(2).length > 1) return null;
      field = _Field.day;
    } else if (_askYear.hasMatch(query)) {
      field = _Field.year;
    } else if (!_verify.hasMatch(query) || _otherField.hasMatch(query)) {
      return null;
    } else if (_clock.hasMatch(query) && !_vaguePoint.hasMatch(query)) {
      field = _Field.clock;
    } else if (_duration.hasMatch(query)) {
      if (query.contains('第') &&
          !SearchAnswerEvidence.duration.hasValue(query)) {
        return null;
      }
      field = _Field.duration;
    } else if (_day.hasMatch(query)) {
      field = _Field.day;
    } else {
      return null;
    }

    final terms = <String>[];
    for (final match in _words.allMatches(_withoutTime(query))) {
      final word = match[0]!;
      if (word.endsWith('前')) continue;
      for (var i = 1; i < word.length; i++) {
        terms.add(word.substring(i - 1, i + 1));
      }
    }
    return SearchEventTime._(field, terms, query);
  }

  bool _hasTime(String text) => switch (_field) {
    _Field.clock => SearchAnswerEvidence.clock.hasValue(text),
    _Field.duration => SearchAnswerEvidence.duration.hasValue(text),
    _Field.day => _day.hasMatch(text) || _relativeDay.hasMatch(text),
    _Field.month => _month.hasMatch(text),
    _Field.year => _hasYear(text),
    _Field.when =>
      _day.hasMatch(text) ||
          _relativeDay.hasMatch(text) ||
          _hasYear(text) ||
          _expiry.hasMatch(_question) && _validity.hasMatch(text) ||
          SearchAnswerEvidence.clock.hasValue(text),
  };

  bool permits(String body) {
    if (body.length > 2048) return true;
    if (_field == _Field.clock) {
      // An already specified part of the day is context, not an answer.
      final period = _period.firstMatch(_question)?[0];
      if (period != null &&
          !SearchAnswerEvidence.clock.hasValue(body.replaceAll(period, ' '))) {
        return false;
      }
    }
    final clauses = body.split(_breaks);
    if (clauses.length > 48) return true;
    final last = clauses.lastIndexWhere(_hasTime);
    if (last == -1) {
      return _hasTime(body) ||
          _field == _Field.when && _relative.hasMatch(body);
    }
    final later = clauses.skip(last + 1).join('，');
    if (_continuation.hasMatch(later)) return true;
    if ((_field == _Field.day || _field == _Field.when) &&
        _sameDay.hasMatch(later) &&
        !_pending.hasMatch(later)) {
      return true;
    }
    if (_joint.hasMatch(body) && _unassigned.hasMatch(later)) return false;
    if (_field == _Field.clock || _field == _Field.when) {
      final evidence = _endpointEvidence(clauses, last);
      if (evidence != null) return evidence;
    }
    if (_field == _Field.duration) {
      if (_oppositeStep(clauses)) return false;
      if (_advance.hasMatch(_question) &&
          !_late.hasMatch(_question) &&
          !_advance.hasMatch(body) &&
          clauses.where(_hasTime).every(_late.hasMatch)) {
        return false;
      }
      final setting = _uniqueSetting(_question);
      if (setting != null &&
          clauses.where(_hasTime).every((clause) {
            final other = _uniqueSetting(clause);
            return other != null &&
                other[0] != setting[0] &&
                other.substring(1) == setting.substring(1);
          })) {
        return false;
      }
      if (_part.hasMatch(_question) &&
          _totalOnly.hasMatch(body) &&
          _duration.allMatches(body).take(2).length == 1) {
        return false;
      }
      if (_afterWarmup.hasMatch(_question) &&
          clauses
              .where(_hasTime)
              .every((c) => _warmup.hasMatch(c) && !_afterWarmup.hasMatch(c))) {
        return false;
      }
    }
    if (later.isEmpty) return true;
    final earlier = clauses.take(last + 1).join('，');
    if (_return.hasMatch(_question) &&
        _outbound.hasMatch(earlier) &&
        _return.hasMatch(later) &&
        _pending.hasMatch(later)) {
      return false;
    }
    final pending = _pending.hasMatch(later);
    final laterOnly = _topic.where(
      (p) => later.contains(p) && !earlier.contains(p),
    );
    if (pending &&
        laterOnly.isNotEmpty &&
        !_topic.any(clauses[last].contains)) {
      return false;
    }
    // In a month or year question the action can occur after a date or a
    // supplied subject. A later matching word does not disown that date.
    if (!pending && (_field == _Field.month || _field == _Field.year)) {
      if (_topic.any(clauses[last].contains) ||
          _field == _Field.year && _datedHeading.hasMatch(clauses[last]) ||
          _field == _Field.month &&
              _topic.any(earlier.contains) &&
              earlier.contains('日期') ||
          _field == _Field.year && later.contains('同年') ||
          _field == _Field.month && later.contains('同月')) {
        return true;
      }
    }
    for (final pair in _topic.reversed) {
      final before = earlier.contains(pair);
      if (before == later.contains(pair)) continue;
      if (before) return true;
      // A date by itself can introduce the following event.
      return !pending && !_words.hasMatch(_withoutTime(clauses[last]));
    }
    return true;
  }
}
