/// Additional fields that have a recognizable written answer. Keep open-ended
/// discussion, ambiguous questions and compound requests on the normal path.
/// This runs only for default semantic results, never for literal matches.
class SearchFieldEvidence {
  const SearchFieldEvidence._(this._answer);
  final RegExp _answer;

  static const _n = r'(?:[0-9０-９]{1,18}|[〇零一二两三四五六七八九十百千万半]{1,16})';
  static const _ask = r'(?:多少|什么|啥|哪一?[个种款]|哪一?个?型号)';
  static const _quote = r'[「“『《"][^」”』》"\n]{1,60}[」”』》"]';
  static const _file = r'(?:[\w\u3400-\u9fff-]{1,80}[.．][a-z][a-z0-9]{0,9}\b)';
  // Allow a named export type or a standalone extension (including a
  // user-defined one). A save instruction or a pending format is not a type.
  static const _namedFormat =
      r'(?:(?:导出|输出|另存|保存|存|转[换码]?|压缩)(?:为|成)|(?:格式|编码)[是为：:])\s*'
      r'(?:[a-z][a-z0-9]{1,17}(?:[-._][a-z0-9]{1,8})?\b|纯文[本字]|[有无]损|矢量|位图|二进制|表格|长图)';
  static const _extension = r'(?<![\w.])[.．][a-z][a-z0-9]{1,9}\b';
  static const _size = r'(?:公斤|千克|毫升|千升|升|克|斤|两|份|勺|杯|碗|kg|ml|g|l)';
  static final _discussion = RegExp(
    r'如何|怎么|为什么|为何|去哪|在哪(?!一?节车厢|一?排(?!队))|哪[里儿]|要不要|是否|能不能|行不行|'
    r'有什么|区别|哪几|多掏|多花|加价|便宜多少|贵多少|值多少|要多少[元块]|'
    r'需不需要|有没有|什么时候|多久|哪天|谁|多少钱|日期格式|日期.{0,8}格式|时间.{0,8}格式',
  );

  static final _rules = <(RegExp, RegExp)>[
    (
      RegExp(
        r'发票(?:号码?|编号)(?:[?？]?$|.{0,8}'
        '$_ask)',
      ),
      RegExp(
        r'[0-9０-９]{6}|(?:票号|号码?|尾号|编号)\s*[:：为是]?\s*[a-z0-9０-９]{2}',
        caseSensitive: false,
      ),
    ),
    (
      RegExp(
        '(?:取件码|取货码|提货码|口令|密码|验证码).{0,8}$_ask|$_ask.{0,6}(?:取件码|取货码|提货码|口令|密码|验证码)',
      ),
      RegExp(
        '$_quote|'
        r'[0-9０-９]{3,}(?![0-9０-９]|\s*(?:[年月日元块点时]|分钟))|'
        r'[0-9０-９]{1,4}[-－][0-9０-９]{1,6}|[零〇一二三四五六七八九]{3}|[a-z]{3,}|'
        r'(?:码|口令|密码)\s*(?:是|为|[:：]|改成|换成|用)\s*\S|(?:手机|电话|尾号).{0,4}位|'
        r'(?:不需要|不用|无需|免|没有).{0,3}(?:码|口令|密码)',
        caseSensitive: false,
      ),
    ),
    (
      RegExp('车牌号?.{0,8}$_ask|$_ask.{0,5}车牌'),
      RegExp(
        r'[a-zＡ-Ｚａ-ｚ][·. -]?[a-z0-9０-９]{4}|(?:车牌|尾号).{0,8}[0-9０-９]{2}|无牌|没[有挂]?牌',
        caseSensitive: false,
      ),
    ),
    (
      RegExp('型号.{0,8}$_ask|$_ask.{0,6}型号'),
      RegExp(
        '$_quote|'
        r'[a-z][ -]?[0-9０-９]|[0-9０-９][ -]?[a-z]\b|[a-z]{2,}|'
        r'(?:型号|款式|机型|规格)\s*(?:[:：是为]|选|改|换)|款|(?<![这那一])版|型(?!号)|无型号|通用|[0-9０-９]{3,}',
        caseSensitive: false,
      ),
    ),
    (
      RegExp('文件名.{0,8}$_ask|(?:文件|脚本).{0,3}(?:叫|名为|名字).{0,3}$_ask'),
      RegExp('$_file|$_quote|文件名|命名|取名|叫做?|存为|另存|改名', caseSensitive: false),
    ),
    (
      RegExp(
        '(?:文件|音频|视频|图像|图片|导出|写回).{0,10}$_ask.{0,5}(?:格式|编码)|'
        '$_ask.{0,4}(?:格式|编码).{0,8}(?:文件|导出|写回)|(?:文件|音频|视频|图像|图片).{0,5}(?:格式|编码).{0,5}$_ask',
      ),
      RegExp(
        '$_file|$_namedFormat|$_extension|'
        r'\b(?:[a-z]{0,2}jsonl?|csv|tsv|xlsx?|docx?|html?|xml|md|txt|pdf|yaml|sql|zip|gzip|tar|'
        r'png|apng|jpe?g|webp|heic|heif|avif|tiff?|gif|svg|bmp|raw|dng|xmp|'
        r'mp[34]|mpeg|m4[av]|mkv|mov|avi|webm|wav|flac|aac|aiff?|ogg|opus|pcm|alac|'
        r'av1|vp[89]|h[. ]?26[45]|hevc|srt|vtt|'
        r'utf[- ]?\d+|gb\d+|gbk|ascii|base64)\b',
        caseSensitive: false,
      ),
    ),
    (
      RegExp(r'(?:文件|附件|模型|安装包|地图包|离线包|压缩包|瓦片包).{0,8}(?:多大|大小.{0,6}多少)'),
      RegExp(
        '$_n\\s*(?:[kmgt]i?[bＢ]|bytes?|字节|兆|千字节|[kmg]\\b)',
        caseSensitive: false,
      ),
    ),
    (
      RegExp(
        r'第几列(?!车)|(?:表[格头单里]?|字段|数据|csv|excel).{0,10}哪一?列(?!车)',
        caseSensitive: false,
      ),
      RegExp(r'(?:[a-zA-Z]{1,3}|[0-9０-９一二三四五六七八九十]{1,5})\s*列|首列|末列|最后列|列名|列号'),
    ),
    (
      RegExp(r'(?:几号?|哪一?节|第几节)车厢|车厢号.{0,6}(?:多少|几|什么)'),
      RegExp(
        '$_n\\s*(?:[号节]车厢|车厢|车\\s*$_n\\s*[a-fA-F座])|'
        '(?:车厢号?|车厢编号)\\s*[是为：:]?\\s*$_n(?![0-9０-９〇零一二两三四五六七八九十元年月日点时度分])|'
        r'最后一?节(?!课)|车头第一节|不分车厢|任意车厢',
      ),
    ),
    (
      RegExp('车次.{0,6}$_ask|(?:$_ask|哪一?趟).{0,3}车次'),
      RegExp(
        r'(?<!(?:检票口|进站口|入口|闸机|站台|候车室|座位|窗口)[是为号:： ]{0,4})'
        r'(?<![a-z0-9０-９])(?:[gcdztklysjpＧＣＤＺＴＫＬＹＳＪＰ]\s*[0-9０-９]{1,5}|'
        r'[0-9０-９]{3,5}\s*次)(?![a-z0-9０-９]|\s*号?(?:入口|通道|口|闸|座|门|排|站台))|'
        r'车次\s*[为是:：]?\s*[0-9０-９]{3,5}(?![0-9０-９年月日])',
        caseSensitive: false,
      ),
    ),
    (
      RegExp('(?:座位号|座号|座次).{0,6}$_ask|$_ask.{0,3}座位号'),
      RegExp(
        '$_n\\s*(?:[a-zA-Z]|排|座|号[座位])|[a-zA-Z]\\s*$_n|'
        '(?:座位|座号|座次|座席|座椅|票上).{0,4}$_n|'
        r'无座|站票|站席|靠窗|过道|随便坐|自由入座|没有选座',
      ),
    ),
    (
      RegExp(r'(?:几|多少)\s*(?:分贝|dB\b)', caseSensitive: false),
      RegExp('$_n\\s*(?:分贝|db[am]?\\b)', caseSensitive: false),
    ),
    (
      RegExp(r'第几排|坐几排|(?:坐|在|座位|座席|票是)哪一?排(?!队|列|班)'),
      RegExp('$_n\\s*排|前排|后排|末排|最后一排|不分排|随便坐|自由入座'),
    ),
    (
      RegExp(r'几号[柜针桌座岗]|针.{0,6}几号'),
      RegExp('$_n\\s*号|(?:柜|针|桌|座|岗)(?:号|编号)?\\s*[:：]?\\s*[a-zA-Z]?$_n|无编号'),
    ),
    (
      RegExp(r'压缩.{0,12}几级'),
      RegExp(
        '$_n\\s*级|(?:等级|级别|level|压缩).{0,5}[0-9０-９]|最快|最高|默认',
        caseSensitive: false,
      ),
    ),
    (RegExp(r'(?<![前后那这好])(?:几|多少)层'), RegExp('$_n\\s*层|单层|双层|多层|不分层|不分楼层')),
    (
      RegExp(r'多少比例|比例.{0,5}多少|几比几'),
      RegExp(
        '$_n\\s*(?:[:：比/﹕%％成]|对\\s*$_n)|百分之|一半|等量|同量|各半|'
        '$_n\\s*$_size.{0,24}$_n\\s*$_size',
        caseSensitive: false,
      ),
    ),
    (
      RegExp('(?:十六进制|hex).{0,8}(?:色值|颜色).{0,6}$_ask', caseSensitive: false),
      RegExp(
        r'(?:#|0x|＃)[0-9a-f]{3,8}|\b[0-9a-f]{6,8}\b',
        caseSensitive: false,
      ),
    ),
    (
      RegExp(r'(?:几|多少)流明|光通量.{0,6}多少'),
      RegExp('$_n\\s*(?:流明|lm\\b)', caseSensitive: false),
    ),
  ];

  static SearchFieldEvidence? forQuery(String query) {
    if (query.length > 250 || _discussion.hasMatch(query)) return null;
    SearchFieldEvidence? match;
    for (final (ask, answer) in _rules) {
      if (!ask.hasMatch(query)) continue;
      if (match != null) return null;
      match = SearchFieldEvidence._(answer);
    }
    return match;
  }

  bool permits(String body) => body.length > 4096 || _answer.hasMatch(body);
}
