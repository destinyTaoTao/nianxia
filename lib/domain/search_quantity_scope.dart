import 'search_answer_evidence.dart';
import 'search_field_evidence.dart';

/// A quantity belongs to a particular entry in a list. Only veto a match
/// when the text separates that entry from the measured ones. Unnamed and
/// shared measurements, narrative questions and aliases stay eligible.
class SearchQuantityScope {
  SearchQuantityScope._(
    this._measured,
    this._terms,
    this._target,
    this._temperature,
    this._portion,
    this._defectCount,
  );

  final bool Function(String) _measured;
  final Set<String> _terms;
  final String? _target;
  final bool _temperature;
  final bool _portion;
  final bool _defectCount;
  static const _number = r'(?:[0-9０-９]{1,12}|[零〇一二三四五六七八九十百千万两半]{1,12})';
  static const _spoon = r'(?:小|大|满|茶|汤|平|量)?(?:勺|匙)';
  static final _spoons = RegExp('$_number\\s*$_spoon');
  static final _cups = RegExp('$_number\\s*(?:小|大|量)?杯');
  static final _portionUnit = RegExp('^(?:$_spoon|杯)');
  static final _portionFollowup = RegExp(
    r'^\s*(?:先|再)?(?:倒|放|加|舀|取|用)?(?:了|入)?\s*'
    '$_number',
  );
  static final _configured = RegExp(
    r'(?:调|设定?|预热|加热|降|升|烤|保持|控制|恒温)(?:成|到|为|至|在)',
  );
  static final _separate = RegExp(r'另[设算用一]|各自|分开|不同|独立控温|再调');
  static final _ask = RegExp(
    r'(?<![哪前头这那近好第])(?:几|多少)\s*(个人|个?点位|人(?!民币)|位|名|组|批|户|家(?!乡|具|庭|常|长|里|人)|个(?!钱|月|小时|钟头|像素)|'
    r'片|袋|份|支|条|枚|箱|本|把|张|只|件|盒|套|处|滴|颗|对|根|台|双|段|瓶|卷|辆|包|捆|'
    '$_spoon|杯(?!子))',
  );
  // For an unqualified ingredient amount, accept a rough measure, a
  // ratio or explicit omission. A cooking time is not a quantity of salt.
  static const _food = r'(?:糖|盐|油|水|面粉|面条|面团|醋|酱|奶|汁|酒|茶|米|蜂蜜|酵母)';
  static final _ingredient = RegExp(
    r'(?:放|加|倒|拌|用|掺|兑)(?:了|入|上)?多少[㐀-鿿]{0,4}'
    '$_food'
    r'(?:呢|吗|来着)?[?？。]?$',
  );
  static final _recipeAmount = RegExp(
    '$_number\\s*(?:小|大|满|茶|汤|平|量)?(?:勺|匙|碗|杯|把|撮|块|包|份|滴|瓣|片|瓶|袋|团|颗|个(?!半?小时|钟头|月)|斤|盎司)|'
    '$_number\\s*[:：比/]\\s*$_number|'
    r'适量|少许|少量|一点|几滴|若干|酌情|各半|等量|减半|翻倍|'
    r'(?:按|凭|看|随).{0,6}(?:口味|感觉|手感|喜好|的量)|'
    r'(?:不用|无需|没有?|不)(?:再)?(?:放|加|用|倒|掺)|照旧|同样多|'
    '$_food'
    r'\s*[:：]?\s*[0-9０-９]{1,6}\s*$',
  );
  static final _noun = RegExp(r'^([㐀-鿿]{2,10}?)(?:呢|吗|来着)?[？?。]?$');
  static final _other = RegExp(
    r'找[一几]|哪[些几]|问题|方面|意见|建议|情况|区别|有哪些|什么|怎么|为什么|'
    r'几[个张条份]钱|几件事|几条信息|小数|几位数|密码|编码|位数|多少钱|还是|多久|几点|哪天|(?:前|那|这|最近|最初)几',
  );
  static final _hasOwner = RegExp(r'几号[柜桌座岗]|多大|大小.{0,5}多少|几层|多少层|光通量|流明');
  static final _people = RegExp(
    '$_number\\s*(?:个人|人|位|名|个(?:\$|娃|孩子|学生|同学|志愿者)|[％%]|成)|'
    r'百分之|人数|全员|所有人|全体|没人|无人',
  );
  static final _group = RegExp(
    '(?<![第上下])$_number\\s*(?:组|批|轮|趟)|(?:组数|批次).{0,4}$_number|不分组',
  );
  // 十几家 and 若干户 are approximate answers. Bare 几家/几户
  // may just repeat the question and do not qualify.
  static const _approximateCount = '(?:$_number(?:来|多|余|\\s*几)?|若干)';
  static final _household = RegExp(
    '$_approximateCount\\s*(?:户|家人|个?家庭|个?住户)|户数\\s*[:：是为]?\\s*$_number',
  );
  static final _business = RegExp(
    '$_approximateCount\\s*(?:家(?!庭|人|具)|间|个?(?:网点|门店|摊位|店铺|商户)|户商户)|'
    '(?:机构|機構|网点|门店|摊位|店铺|商户|企业|公司|学校|医院)\\s*(?:共有?|有|合计|共计|[:：])?\\s*'
    '$_approximateCount\\s*[个個](?!月|小时|钟头)|'
    r'没有一家|一家也没',
  );
  static final _slices = RegExp('$_number\\s*(?:片|张|对|个|瓣|枚|块)|半片|单片|双片');
  static final _point = RegExp(
    '$_number\\s*(?:个?点|处|站|户|个(?![月组]))|点位数.{0,5}$_number',
  );
  static final _count = RegExp(
    '(?<![第上下])$_number(?:来|多|余)?\\s*(?:[个個](?!月|小[时時]|[钟鐘][头頭])|袋|包|箱|桶|份|只|枚|套|条|张|名|人|台|瓶|组|本|件|盒|'
    '片|把|场|册|卷|页|对|处|滴|颗|节|支|根|双|段|辆|捆|打|座(?!位))|'
    '(?:总共|总数|数量|共计|一共|合计|共|数目)\\s*[:：是为]?\\s*$_number(?![0-9０-９元块])',
  );
  static final _bare = RegExp(
    '(?:总共|一共|合计|共|拿了|买了|收了|发了|带了|加了|剩下?)\\s*$_number\\s*\$',
  );
  static final _zero = RegExp(
    r'一个也没|都没|(?<!还)(?:不|没|没有|无需|不用)(?:再)?(?:领|拿|借|用|买|带|发|放|查|加|贴|剩)|全[都部]?(?:没了|用完)|零个',
  );
  static const _defectName = r'(?:破损|损坏|坏掉|受损|磕坏|摔坏|瑕疵|不合格|残次|次品)';
  static final _defect = RegExp(_defectName);
  static final _intact = RegExp(
    '(?:无一|没有|没看到|不存在|未发现|无)(?:任何|一个|一件)?$_defectName|'
    r'全(?:都|部|部都)(?:完好|合格)',
  );
  static final _sorted = RegExp(r'挑出|筛出|分开|另[外放装存]|单独|再数|待核');
  static final _fraction = RegExp(r'全[是都部]|都[是有]|一半|半数|占|百分之|其余|剩下|[％%]');
  static final _breaks = RegExp(r'[，；;。！？!?\n]|(?<![0-9０-９]),|,(?![0-9０-９])');
  static final _continuation = RegExp(
    r'一样|相同|同样|同量|同尺寸|相等|沿用|照旧|也按|也用|也是|都按|都用|'
    r'指的是|记的是|说的是|这个是|这是|对应的?是|分别|更正|改成|刚才说',
  );
  static final _isFollowup = RegExp(
    '^(?:\\s*$_number|数量|一共|合计|总共|共|数了|有|放了|拿了|用了|借了|领了|剩下?)',
  );
  static final _shelved = RegExp(r'在.{0,8}[架箱柜桌台]子?[上里内]|先放着|还在原处');
  static final _pending = RegExp(
    r'等.{0,14}再|下[周次回]|改天|之后再|忘[了记]|还没|还在|没[找到给留带记写整填测量]|'
    r'未[定测量称填写]|再[看定量拿称做补]|另[算做存]|在.{0,10}手上|待定|搁着|只有|打不开',
  );
  static final _filler = RegExp(
    r'多少|到底|几个|用量|实际|后来|原来|一共|总共|最后|这次|上次|'
    r'有?多[长高深厚宽大]|[厘毫千]米|公分|毫升|公升|公斤|百分之几|'
    r'[^㐀-鿿]|[的是我你咱有了几在要把给和吗个这那]',
  );
  static final _words = RegExp(r'[㐀-鿿]{2,}');
  static final _week = RegExp(r'星期|礼拜');
  static String _normalize(String text) =>
      text.replaceAll(_week, '周').replaceAll('周天', '周日');

  static bool asksForCount(String question) =>
      question.length <= 200 &&
      _ask.hasMatch(question) &&
      !_other.hasMatch(question);

  static SearchQuantityScope? forQuery(
    String question, {
    required SearchAnswerEvidence? shape,
    required SearchFieldEvidence? field,
  }) {
    if (question.length > 200) return null;
    bool Function(String) measured;
    final request = _ask.allMatches(question).singleOrNull;
    final unit = request?[1];
    final portion =
        unit != null &&
        _portionUnit.hasMatch(unit) &&
        shape == null &&
        field == null;
    if (shape != null && shape != SearchAnswerEvidence.totalCount) {
      if (shape == SearchAnswerEvidence.telephone ||
          shape == SearchAnswerEvidence.duration ||
          shape == SearchAnswerEvidence.clock) {
        return null;
      }
      measured = shape.hasValue;
    } else if (field != null) {
      if (!_hasOwner.hasMatch(question)) return null;
      measured = field.permits;
    } else {
      if (_other.hasMatch(question)) return null;
      if (portion) {
        final form = unit == '杯' ? _cups : _spoons;
        measured = (part) => form.hasMatch(part) || _zero.hasMatch(part);
      } else if (_ingredient.hasMatch(question)) {
        measured = (part) =>
            SearchAnswerEvidence.volume.hasValue(part) ||
            SearchAnswerEvidence.mass.hasValue(part) ||
            _recipeAmount.hasMatch(part);
      } else {
        if (unit == null) return null;
        final form = switch (unit) {
          '个人' || '人' || '位' || '名' => _people,
          '组' || '批' => _group,
          '户' => _household,
          '家' => _business,
          '片' => _slices,
          '个点位' || '点位' => _point,
          _ => _count,
        };
        measured = (part) =>
            form.hasMatch(part) || _bare.hasMatch(part) || _zero.hasMatch(part);
      }
    }
    final terms = <String>{};
    final cleaned = _normalize(question)
        .replaceAll(_ask, ' ')
        .replaceAll(_filler, ' ');
    for (final m in _words.allMatches(cleaned)) {
      for (var i = m.start + 1; i < m.end; i++) {
        terms.add(cleaned.substring(i - 1, i + 1));
      }
    }
    final target = request == null || shape != null || field != null
        ? null
        : _noun.firstMatch(question.substring(request.end))?[1];
    return SearchQuantityScope._(
      measured,
      terms,
      target,
      shape == SearchAnswerEvidence.temperature,
      portion,
      unit != null && !portion && _defect.hasMatch(question),
    );
  }

  bool permits(String body) {
    if (body.length > 2048) return true;
    final clauses = _normalize(body).split(_breaks);
    if (clauses.length > 48) return true;
    if (_defectCount && _intact.hasMatch(body)) return true;
    final last = clauses.lastIndexWhere(_measured);
    if (last < 0) return _measured(body);
    if (_terms.isEmpty) return true;
    final target = _target;
    if (target != null) {
      final named = clauses.where((c) => c.contains(target));
      if (named.any(_measured)) return true;
      // A named ingredient may be followed by a bare instruction. A spoon
      // explicitly attributed to another ingredient cannot serve as one.
      if (_portion &&
          named.isNotEmpty &&
          !clauses.any(_continuation.hasMatch)) {
        for (var i = 0; i < last; i++) {
          if (clauses[i].contains(target) &&
              _portionFollowup.hasMatch(clauses[i + 1]) &&
              _measured(clauses[i + 1])) {
            return true;
          }
        }
        return false;
      }
      // In an inventory, avoid assigning a quantity explicitly labeled
      // for another item to an uncounted row between two measured rows.
      if (named.isNotEmpty &&
          clauses.where(_measured).take(2).length > 1 &&
          !clauses.any(_continuation.hasMatch)) {
        for (var i = 1; i < last; i++) {
          if (clauses[i].contains(target) &&
              _shelved.hasMatch(clauses[i]) &&
              !_isFollowup.hasMatch(clauses[i + 1]) &&
              clauses.take(i).any(_measured)) {
            return false;
          }
        }
      }
    }
    final later = clauses.skip(last + 1).join('，');
    if (later.isEmpty || _continuation.hasMatch(later)) return true;
    final earlier = clauses.take(last + 1).join('，');
    // A shipment count does not measure separate rejects that still need
    // counting. Preserve stated fractions, zero, and counts given later.
    if (_defectCount && _defect.hasMatch(later) && !_defect.hasMatch(earlier)) {
      if (_fraction.hasMatch(later)) return true;
      if (_sorted.hasMatch(later) || _pending.hasMatch(later)) return false;
    }
    final onlyLater = _terms.where(
      (t) => later.contains(t) && !earlier.contains(t),
    );
    if (onlyLater.isEmpty) return true;
    // A number alone can introduce a note about what it measured.
    if (!_words.hasMatch(clauses[last]) && last == 0) return true;
    if (_pending.hasMatch(later)) return false;
    if (_temperature && _configured.hasMatch(clauses[last])) {
      if (_separate.hasMatch(later)) return false;
      if (!clauses.take(last).any(_measured)) return true;
    }
    final namesEarlier = _terms.any(clauses[last].contains);
    return namesEarlier ||
        onlyLater.length == 1 && !clauses.take(last).any(_measured);
  }
}
