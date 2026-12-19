/// Recognizes only questions that ask for a value with a visible form.
/// A visible form is a necessary clue, not proof that the value answers the question.
enum SearchAnswerEvidence {
  clock,
  duration,
  temperature,
  basisWeight,
  length,
  telephone,
  totalCount;

  static const _number =
      r'(?:[0-9０-９]{1,18}(?:[,.，．][0-9０-９]{1,6}){0,4}|[零〇一二三四五六七八九十百千万亿两半壹贰叁肆伍陆柒捌玖拾佰仟]{1,24})';
  static const _moneyLabel = r'(?:价格|价钱|售价|单价|票价|金额|租金|押金|费用|总价|合计|预算|收费)';
  static const _countUnit =
      r'(?:个|袋|包|箱|桶|份|只|枚|套|条|张|名|人|台|次|瓶|组|本|件|盒|片|把|场|册|卷|点位)';
  static const _total = r'(?:一共|总共|总计|合计|累计|总数|总量|最终(?:发了?|收到|印了?|卖了?|交了?))';

  // A price can be clear from context even when the note omits its currency.
  // Let amount questions use ordinary retrieval, also when they ask for other fields.
  static final _amountQuestion = RegExp(
    '多少钱|价[格钱]多少|(?:多少|几)(?:元|块钱)|$_moneyLabel.{0,14}(?:多少|多贵|几块)',
  );
  static final _questions = <SearchAnswerEvidence, RegExp>{
    clock: RegExp(r'几点(?:钟)?|几时|几时几分'),
    duration: RegExp(
      r'多久|多长时间|多长的时间|几(?:个)?小时|几分钟|几秒(?:钟)?|(?:持续|耗时|用时|时长).{0,8}多少',
    ),
    temperature: RegExp(r'多少度|几度|(?:水温|炉温|温度|气温).{0,8}多少'),
    basisWeight: RegExp(
      r'(?:几|多少)克\s*(?:一|每)\s*(?:平米|平方米|m²)|克重.{0,6}(?:几|多少)|(?:几|多少).{0,6}克重',
    ),
    length: RegExp(r'多[长宽高厚](?!时[间候])|(?:多大|几|多少)\s*(?:厘米|毫米|米|英寸|寸|cm|mm)'),
    telephone: RegExp(r'电话号码|电话号|(?:电话|手机)(?:是|为)?多少'),
    totalCount: RegExp(
      '$_total.{0,18}(?:几(?:个|张|件|人|次|份|套|袋|盒|本|台|箱|只|枚|组|部|条|点位)?|多少)',
    ),
  };
  static final _values = <SearchAnswerEvidence, RegExp>{
    clock: RegExp(
      '$_number\\s*[：:]\\s*[0-5０-５][0-9０-９]|$_number\\s*(?:点(?:钟)?(?!位)|时(?!间|长|候))|'
      r'上午|下午|早上|凌晨|午夜|中午|傍晚|半夜|天亮|饭后|饭前|下班后|下班前|放学后|开门后|开门前|早餐后|晚饭后|全天|随时',
    ),
    duration: RegExp(
      '$_number\\s*(?:个\\s*)?(?:小时|钟头|分钟|分半|秒(?:钟)?|刻钟|天|星期|周|个月|年|夜|晚|宿|晌|季度)|'
      r'一会(?:儿)?|片刻|马上|立刻|立即|无需等待|不用等|不必等|无需预热|不用预热|过夜|隔夜|通宵|随到随',
    ),
    temperature: RegExp(
      '(?:摄氏|华氏)\\s*[-−－]?$_number|[-−－]?$_number\\s*(?:℃|℉|°\\s*[cf]|(?:摄氏|华氏)?度)|室温|常温',
      caseSensitive: false,
    ),
    basisWeight: RegExp(
      '$_number\\s*(?:克|[gｇ](?![a-z]))',
      caseSensitive: false,
    ),
    length: RegExp(
      '$_number\\s*(?:毫米|厘米|公分|公尺|米|英寸|寸|英尺|市尺|尺|码|步|手掌|掌|指(?:宽|节)?|臂|[cmｃｍ]?[mｍ](?![a-z]))|一样[长宽高厚]|同样[长宽高厚]',
      caseSensitive: false,
    ),
    telephone: RegExp(
      r'[0-9０-９](?:[ .．()（）\-－]{0,3}[0-9０-９]){6,14}|'
      r'(?:拨打?|致电|热线|电话|转接|分机)\s*(?:[：:]\s*|[是为]\s*)?[0-9０-９]{3,6}(?![0-9０-９])|'
      r'无需来电|不用(?:打电话|来电)|不留电话|仅(?:站内|微信)联系',
    ),
    totalCount: RegExp(
      '$_number\\s*$_countUnit|$_total\\s*(?:(?:是|为|[：:])\\s*)?$_number|没有发(?:出|放)|一个也没',
    ),
  };
  static final _clauses = RegExp(r'[，,；;。？！!?\n]');
  static final _perGroup = RegExp(r'每(?:位|个|一|人|组|队|户|班|批|箱|盒|袋|份)|人均|单件|单人');
  static final _hasTotal = RegExp(_total);
  static final _pointList = RegExp(
    r'(?:哪|这|那|列出|列了|分成|总结了|归纳了)几点|'
    r'几点(?:注意|需要|要注意|问题|建议|原因|原则|风险|变化|改动|规定|经验|要求)',
  );

  static SearchAnswerEvidence? forQuery(String query) {
    SearchAnswerEvidence? found;
    if (query.length > 500 || _amountQuestion.hasMatch(query)) return null;
    for (final entry in _questions.entries) {
      if (entry.key == clock && _pointList.hasMatch(query) ||
          !entry.value.hasMatch(query)) {
        continue;
      }
      if (found != null) {
        // Multiple recognized fields can be split across notes.
        return null;
      }
      found = entry.key;
    }
    return found;
  }

  bool hasValue(String body) {
    final pattern = _values[this]!;
    if (this != totalCount) return pattern.hasMatch(body);
    return body
        .split(_clauses)
        .any(
          (clause) =>
              (!_perGroup.hasMatch(clause) || _hasTotal.hasMatch(clause)) &&
              pattern.hasMatch(clause),
        );
  }
}
