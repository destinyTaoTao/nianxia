/// Recognizes only questions that ask for a value with a visible form.
/// A visible form is a necessary clue, not proof that the value answers the question.
enum SearchAnswerEvidence {
  clock,
  duration,
  temperature,
  basisWeight,
  area,
  power,
  batteryCapacity,
  length,
  telephone,
  totalCount,
  mass,
  volume,
  proportion,
  rate,
  sampleRate,
  frameRate,
  pixels,
  repetitions,
  pages,
  bars,
  boxes;

  static const _number =
      r'(?:[0-9０-９]{1,18}(?:[,.，．][0-9０-９]{1,6}){0,4}|[零〇一二三四五六七八九十百千万亿两半壹贰叁肆伍陆柒捌玖拾佰仟]{1,24})';
  // 本金 is a monetary noun, unlike the counter 本 in 多少本金融教材.
  static const principalNoun = r'本(?:金|钱)(?=没还|未还|还没|要还|呢|来着|[?？。，]|$)';
  static const _moneyLabel = r'(?:价格|价钱|售价|单价|票价|金额|租金|押金|费用|总价|合计|预算|收费)';
  static const _countUnit =
      r'(?:个|袋|包|箱|桶|份|只|枚|套|条|张|名|人|台|次|瓶|组|本|件|盒|片|把|场|册|卷|点位|小节|页|回|遍|轮|对|趟|处|滴|颗|层)';
  static const _total = r'(?:一共|总共|总计|合计|累计|总数|总量|最终(?:发了?|收到|印了?|卖了?|交了?))';

  // A price can be clear from context even when the note omits its currency.
  // Let amount questions use ordinary retrieval, also when they ask for other fields.
  static final _amountQuestion = RegExp(
    '多少钱|价[格钱]多少|(?:多少|几)(?:元|块钱|个钱|$principalNoun)|'
    '$_moneyLabel.{0,14}(?:多少|多贵|几块)|'
    r'(?:工费|花|实收|实付|付|消费)了?\s*多少(?!个?小时|[毫微纳]?秒|分钟|天)',
  );
  // Only dimensionless rates. Power, sample rate and frame rate have
  // different units. A rate can also be written as a decimal or basis points.
  static const _rateName =
      r'(?:利率|费率|收益率|合格率|良品率|通过率|成功率|失败率|就业率|退货率|退款率|折扣率|增长率|年化收益|月息|年息)';
  static final _questions = <SearchAnswerEvidence, RegExp>{
    clock: RegExp(r'几点(?:钟)?|几时|几时几分'),
    duration: RegExp(
      r'多久|多长的?时间|(?:持续|耗时|用时|时长).{0,8}多少|'
      r'(?:几|多少)\s*(?:个?小时|分钟|[毫微纳]?秒|天(?!气)|周(?![一二三四五六日])|个月|ms\b)',
      caseSensitive: false,
    ),
    temperature: RegExp(
      r'(?:多少|几)\s*(?:度|℃|℉|°[CcFf])|(?:水温|炉温|温度|气温).{0,8}多少',
    ),
    basisWeight: RegExp(
      r'(?:几|多少)克\s*(?:一|每)\s*(?:平米|平方米|m²)|克重.{0,6}(?:几|多少)|(?:几|多少).{0,6}克重',
    ),
    area: RegExp(
      r'面积(?:大概|大约|约|是|有|为|算下来){0,3}(?:多大|多少)|多大面积|'
      r'(?:几|多少)\s*(?:平方(?!根)|平米|平(?=[?？。]|$)|亩|公顷|㎡|[cmk]?m(?:²|2\b))',
    ),
    power: RegExp(
      r'(?<!成)功率(?:大概|大约|约|是|有|为|调到|设成){0,3}(?:多大|多少)|多大功率|'
      r'(?:几|多少)\s*(?:[千兆毫]?瓦(?!时|小时)|[mk]?w\b|马力)',
      caseSensitive: false,
    ),
    batteryCapacity: RegExp(
      r'(?:电池|电芯|电瓶|移动电源|充电宝|储能|蓄电).{0,6}容量(?:大概|大约|是|有|为){0,3}(?:多大|多少)|'
      r'(?:几|多少)\s*(?:毫?安时|千?瓦时|m?ah\b|k?wh\b)',
      caseSensitive: false,
    ),
    length: RegExp(
      r'多大(?:口径|直径|半径)|多[长宽高厚深远](?!的?时[间候])|(?:直径|半径|口径|长度|深度|厚度|高度|距离).{0,6}多少|'
      r'(?:多大|几|多少)\s*(?:公里|[厘毫千]?米|英寸|寸|[cmk]m\b(?![²³]))',
    ),
    telephone: RegExp(r'电话号码|电话号|(?:电话|手机)(?:是|为)?多少'),
    mass: RegExp(
      r'(?:几|多少)\s*(?:千克|公斤|斤|克(?!重|\s*(?:一|每)\s*(?:平米|平方米|m²))|kg\b)|'
      r'(?:称重|重量).{0,6}多少|有多重',
    ),
    volume: RegExp(r'(?:几|多少)\s*(?:[毫公]?升|ml\b)'),
    proportion: RegExp(r'百分之几|多少%|(?:百分比|湿度).{0,6}多少'),
    rate: RegExp(
      '$_rateName'
      r'(?:具体|大概|大约|现在|一般|最后|调整到|(?:谈|定|降|涨|升|调|变)(?:成|到|为|至)|约|是|有|为|要|\s){0,4}(?:多少(?!元|块|钱|万|亿)|几个点)',
    ),
    sampleRate: RegExp(r'采样率.{0,10}多少|(?:几|多少)\s*(?:千?赫兹|k?hz\b)'),
    frameRate: RegExp(r'帧率.{0,10}多少|(?:几|多少)\s*(?:帧|fps\b)'),
    pixels: RegExp(r'(?:几|多少)\s*个?(?:像素|px\b)'),
    repetitions: RegExp(r'(?:几|多少)\s*(?:次|回(?!事)|遍|轮(?!胎|子))'),
    pages: RegExp(r'(?:几|多少)\s*页'),
    bars: RegExp(r'(?:几|多少)\s*小节'),
    boxes: RegExp(r'(?:几|多少)\s*箱'),
  };
  static final _timedLength = RegExp(
    r'(?:时间窗|租约|保质期|有效期|保修期|期限|间隔|延时|时长).{0,10}多长',
  );
  static final _totalQuestion = RegExp('$_total.{0,18}(?:几|多少)\\s*$_countUnit');
  static final _values = <SearchAnswerEvidence, RegExp>{
    clock: RegExp(
      '$_number\\s*[：:]\\s*[0-5０-５][0-9０-９]|$_number\\s*(?:点(?:钟)?(?!位)|时(?!间|长|候))|'
      r'上午|下午|早上|晚上|凌晨|午夜|中午|傍晚|半夜|天亮|饭后|饭前|下班后|下班前|放学后|开门后|开门前|早餐后|晚饭后|全天|随时',
    ),
    duration: RegExp(
      '(?!(?<=同)一[天晚夜])$_number\\s*(?:个\\s*)?(?:小时|钟头|分钟|分半|[毫微纳]?秒|刻钟|天|星期|周|个月|年|夜|晚|宿|晌|季度|'
      r'(?:ms|us|µs|ns|s|min|hr)\b)|'
      r'一会(?:儿)?|片刻|马上|立刻|立即|无需等待|不用等|不必等|无需预热|不用预热|过夜|隔夜|通宵|随到随',
      caseSensitive: false,
    ),
    temperature: RegExp(
      '(?:摄氏|华氏)\\s*[-−－]?$_number|[-−－]?$_number\\s*(?:℃|℉|°\\s*[cf]|(?:摄氏|华氏)?度)|室温|常温',
      caseSensitive: false,
    ),
    basisWeight: RegExp(
      '$_number\\s*(?:克|[gｇ](?![a-z]))',
      caseSensitive: false,
    ),
    area: RegExp(
      '$_number(?:多|余|餘|来)?\\s*(?:平(?!均|台|分|安|方根)|㎡|[cmkｃｍｋ]?[mｍ](?:²|[2２]\\b)|亩|公顷)|'
      '$_number\\s*米\\s*(?:[×x*]|乘以?)\\s*$_number\\s*米|'
      '面积\\s*[:：]?\\s*$_number(?=\\s*(?:[，。；,;]|\$))',
      caseSensitive: false,
    ),
    power: RegExp(
      '$_number\\s*(?:[千兆毫]?瓦(?!时|小时)|[mk]?w\\b|马力|匹)|'
      '(?<!成)功率\\s*(?:[:：=]|约|为|是)?\\s*$_number(?=\\s*(?:[，。；,;]|\$))',
      caseSensitive: false,
    ),
    batteryCapacity: RegExp(
      '$_number\\s*(?:毫安(?!培|电流)|安时|瓦时|千瓦时|度电|m?ah\\b|k?wh\\b)',
      caseSensitive: false,
    ),
    length: RegExp(
      '$_number\\s*(?:公里|毫米|厘米|公分|公尺|千米|米|英寸|寸|英尺|市尺|尺|码|步|手掌|掌|指(?:宽|节)?|臂|[cmkｃｍｋ]?[mｍ](?![a-z]|[²³]|[23２３]\\b))|一样[长宽高厚]|同样[长宽高厚]',
      caseSensitive: false,
    ),
    mass: RegExp(
      '$_number\\s*(?:千克|公斤|斤|克|两(?!个|只|根)|磅|[kmｋｍ]?[gｇ](?![a-z]))',
      caseSensitive: false,
    ),
    volume: RegExp(
      '$_number\\s*(?:[毫公]?升|[mｍ]?[lｌ](?![a-z])|cc\\b|立方(?:厘米|米))',
      caseSensitive: false,
    ),
    proportion: RegExp('百分之$_number|$_number\\s*(?:[%％]|成|折)'),
    rate: RegExp(
      '(?:[百千万]分之|年化|年息|月息)\\s*$_number|'
      '$_number\\s*(?:[%％‰]|成|折|厘|个点|个?百分点|个?基点|bps?\\b)|'
      '$_rateName\\s*(?:[:：=]|约|为|是|按|有)?\\s*$_number(?![0-9０-９年月天零〇一二三四五六七八九十百千万亿两])|'
      r'(?<![0-9])[0０][.．][0-9０-９]{1,8}(?![0-9０-９元])|'
      r'免息|无息|不收利息|不计息|全(?:部|都|员)?(?:合格|通过|成功|失败)|无一(?:通过|成功|合格)',
      caseSensitive: false,
    ),
    sampleRate: RegExp(
      '$_number\\s*(?:千?赫(?:兹)?|k?hz\\b)|(?:采样率|sample.?rate).{0,8}$_number',
      caseSensitive: false,
    ),
    frameRate: RegExp(
      '$_number\\s*(?:帧|fps\\b)|(?:帧率|fps).{0,8}$_number',
      caseSensitive: false,
    ),
    pixels: RegExp(
      '$_number\\s*(?:个?像素|px\\b|[x×*]\\s*$_number)|(?:分辨率|像素|宽度|高度).{0,8}$_number',
      caseSensitive: false,
    ),
    repetitions: RegExp(
      '(?<![上下第])$_number\\s*(?:次|回|遍|趟|轮|圈)|(?:次数|重试|retry|retries)\\s*[=:：]\\s*$_number|不重试|无需重复',
      caseSensitive: false,
    ),
    pages: RegExp('$_number\\s*(?:页|面)|页数.{0,6}$_number'),
    bars: RegExp('$_number\\s*(?:小节|节拍)'),
    boxes: RegExp('$_number\\s*(?:箱|件|盒)|箱数.{0,6}$_number'),
    telephone: RegExp(
      r'[0-9０-９](?:[ .．()（）\-－]{0,3}[0-9０-９]){6,14}|'
      r'(?:拨打?|致电|热线|电话|转接|分机)\s*(?:[：:]\s*|[是为]\s*)?[0-9０-９]{3,6}(?![0-9０-９])|'
      r'无需来电|不用(?:打电话|来电)|不留电话|仅(?:站内|微信)联系',
    ),
    totalCount: RegExp(
      '$_number\\s*$_countUnit|$_total\\s*(?:(?:是|为|[：:])\\s*)?$_number|没有发(?:出|放)|一个也没',
    ),
  };
  // "第十一天" places an event in a schedule. It does not by itself
  // describe elapsed time. Keep explicit limits such as 持续到第三天.
  static final _ordinalTime = RegExp(
    '(?<![至到]|到了)第\\s*$_number\\s*(?:个\\s*)?'
    r'(?:小时|钟头|分钟|[毫微纳]?秒|天|星期|周|月|年|夜|晚|季度)',
  );
  static final _declaredTimeUnit = RegExp(
    '$_number.{0,20}(?:单位|按|用|以|都是)(?:是|为)?\\s*(?:[毫微纳]?秒|ms\\b|分钟)',
    caseSensitive: false,
  );
  static final _timingKey = RegExp(
    '(?:超时|时长|耗时|用时|时延|延迟|间隔|等待|延时|timeout|interval|delay|latency|wait|'
    r'\b[a-z][a-z0-9_]{0,39}ms\b)'
    '(?:时间|阈值|设为|设成|设定为|改到|改为|设置为|是|为|约|定在|[=：:_]){0,5}'
    '\\s*$_number',
    caseSensitive: false,
  );
  static final _clauses = RegExp(r'[，,；;。？！!?\n]');
  static final _perGroup = RegExp(r'每(?:位|个|一|人|组|队|户|班|批|箱|盒|袋|份)|人均|单件|单人');
  static final _hasTotal = RegExp(_total);
  // "前几天记的点子" supplies context, it does not ask for elapsed time.
  static final _relative = RegExp(
    r'(?:过去|最近|之前|最初|(?<!提)前|头|这|那|好|近|哪)几(?:个月|分钟|小时|天|周|秒|次|回|页|箱|遍|轮)|'
    r'第几(?:个月|分钟|小时|天|周|秒)',
  );
  static final _pointList = RegExp(
    r'(?:哪|这|那|列出|列了|分成|总结了|归纳了)几点|'
    r'几点(?:注意|需要|要注意|问题|建议|原因|原则|风险|变化|改动|规定|经验|要求)',
  );

  static SearchAnswerEvidence? forQuery(String query) {
    SearchAnswerEvidence? found;
    if (query.length > 500) return null;
    // In a yield question the deposit identifies the account. It need
    // not be repeated as a cash amount next to the rate.
    if (_amountQuestion.hasMatch(query) &&
        _amountQuestion.hasMatch(query.replaceAll(_questions[rate]!, ' '))) {
      return null;
    }
    query = query.replaceAll(_relative, ' ');
    for (final entry in _questions.entries) {
      if (entry.key == clock && _pointList.hasMatch(query) ||
          !entry.value.hasMatch(query)) {
        continue;
      }
      final requested = entry.key == length && _timedLength.hasMatch(query)
          ? duration
          : entry.key;
      if (found == requested) continue;
      if (found != null) {
        // Multiple recognized fields can be split across notes.
        return null;
      }
      found = requested;
    }
    return found ?? (_totalQuestion.hasMatch(query) ? totalCount : null);
  }

  // Different axes share units. Reject only when every measurement has a
  // known, different axis. In particular "一米二" by itself is ambiguous.
  static final _axes = [
    RegExp(r'多高|高度|净高|离地|高(?=[约为是达\s0-9０-９一二三四五六七八九十])'),
    RegExp(r'宽(?!松|容)|最窄|口径|直径|半径'),
    RegExp(r'多厚|厚度|厚(?=[约为是达\s0-9０-９一二三四五六七八九十])'),
    RegExp(r'多深|深度|深(?=[约为是达\s0-9０-９一二三四五六七八九十])'),
    RegExp(r'多长|长度|全长|长(?=[约为是达\s0-9０-９一二三四五六七八九十])'),
  ];
  static final _unmeasured = RegExp(r'还没|待定|未知|未[测量填]|下[周次]|再[量测填]|之后确认|忘[了记]');
  static final _namedQuantity = RegExp(
    r'(?:多少|几)\s*(?:[千毫]?克|公?斤|[毫公]?升)\s*([㐀-鿿]{1,8}?)(?:呢|吗|来着)?[?？]?$',
  );
  static final _explicitMeasure = RegExp(
    r'^([㐀-鿿]{1,8}?)(?:放|倒|加|称|用了?)(?:了|入|到|出)?\s*$',
  );

  bool _matchesScope(String body, String question, RegExp value) {
    if (body.length > 2048) return true;
    if (this == length) {
      final axis = _axes.where((a) => a.hasMatch(question)).singleOrNull;
      if (axis == null) return true;
      if (axis.hasMatch(body)) {
        final parts = body.split(_clauses);
        final last = parts.lastIndexWhere(value.hasMatch);
        if (last < 0 ||
            parts.any((c) => value.hasMatch(c) && axis.hasMatch(c))) {
          return true;
        }
        // A pending dimension after a differently labeled measurement
        // cannot borrow that measurement. An unlabeled continuation can.
        return !_axes.any((a) => a.hasMatch(parts[last])) ||
            !parts
                .skip(last + 1)
                .any((c) => axis.hasMatch(c) && _unmeasured.hasMatch(c));
      }
      return body
          .split(_clauses)
          .where(value.hasMatch)
          .any((part) => !_axes.any((other) => other.hasMatch(part)));
    }
    // An explicit ingredient in another sentence does not own this dose.
    // Preserve unlabeled continuations and alternative names.
    if (this == mass || this == volume) {
      final name = _namedQuantity.firstMatch(question)?[1];
      if (name == null || !body.contains(name)) return true;
      for (final clause in body.split(_clauses)) {
        final measured = value.firstMatch(clause);
        if (measured == null) continue;
        final owner = clause.substring(0, measured.start).trim();
        if (clause.contains(name) ||
            !_explicitMeasure.hasMatch(owner) ||
            value.hasMatch(clause.substring(measured.end))) {
          return true;
        }
      }
      return false;
    }
    return true;
  }

  bool hasValue(String body, {String? question}) {
    final pattern = _values[this]!;
    if (this == duration && body.contains('第')) {
      body = body.replaceAll(_ordinalTime, ' ');
    }
    if (this == duration &&
        (_timingKey.hasMatch(body) || _declaredTimeUnit.hasMatch(body))) {
      return true;
    }
    if (this != totalCount) {
      return pattern.hasMatch(body) &&
          (question == null || _matchesScope(body, question, pattern));
    }
    return body
        .split(_clauses)
        .any(
          (clause) =>
              (!_perGroup.hasMatch(clause) || _hasTotal.hasMatch(clause)) &&
              pattern.hasMatch(clause),
        );
  }
}
