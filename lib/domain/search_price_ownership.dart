import 'search_answer_evidence.dart';
import 'search_price_attribute.dart';
import 'search_price_subject.dart';
import 'search_price_workpiece.dart';

/// Uses the priced clauses of a note to distinguish adjacent goods and services.
class SearchPriceOwnership {
  SearchPriceOwnership._(
    this._label,
    this._laborQuery,
    this._queryUnit,
    this._subject,
    this._attribute,
    this._operation,
    this._workpiece,
    this._workpieceIdentity,
    this._workpieceOnly,
  ) : _nearLabel = RegExp(
        '${_label[_label.length - 2]}[\\u3400-\\u9fff]?${_label[_label.length - 1]}',
      ),
      _specificLabel = _specific(_label);

  final String _label;
  final RegExp _nearLabel;
  final RegExp? _specificLabel;
  final bool _laborQuery;
  final String? _queryUnit;
  final SearchPriceSubject? _subject;
  final SearchPriceAttribute? _attribute;
  final SearchPriceAttribute? _operation;
  final SearchPriceSubject? _workpiece;
  final SearchPriceWorkpiece? _workpieceIdentity;
  final bool _workpieceOnly;

  static const _number =
      r'(?:[0-9０-９]{1,12}(?:[.．][0-9０-９]{1,6})?|[零〇一二三四五六七八九十百千万亿两半壹贰叁肆伍陆柒捌玖拾佰仟]{1,16})';
  static const _unit = r'[根碗杯件盒袋个份本只双张条瓶节次扇把块枚支对串屉款排笔项趟幅遍提]';
  static const _measure = r'(?:千克|公斤|斤|克|米|半?小时|分钟|天|晚|月|年|人|公里)';
  static const _currency = r'元|圆|人民币|美元|港币|欧元|日元|块钱|块(?!布|木|板|砖|玻璃)';
  static const _priceField =
      r'单价|价格|价钱|报价|标价|收费|工钱|加工费|手工费|工费|售价|费用|租金|押金|运费|手续费|[价费]';
  static final _open = RegExp(
    '多钱|多少钱|怎么卖|怎么算钱|怎么收费|什么价(?:格)?|'
    r'(?:工钱|收费|费用|价格|金额|工费|维修费|修理费|安装费)(?:给|记|写|算|收|付)(?:了|的)?(?:是|为)?(?:多少|几块)|'
    r'(?:交了|付了|给了|收了|支出)多少(?:来着|呢)?[?？。]?$|'
    '零售价(?:是|为)?多少(?:钱)?|花多少(?!钱|元|块)|'
    '(?:小票|收据|账单)(?:金额)?(?:是|为)?多少|'
    '(?:多少|几)(?:块钱|元|工钱|工费|手工费|加工费|包工包料|费用)|'
    '多少[一每](?:回|次)|'
    '(?:$_priceField|收了?|要付|要花|花了|付了?|支出|卖)\\s*'
    '(?:得|要|是|为|有|大约)?\\s*(?:多少|几块|几个钱)',
  );
  static final _proposal = RegExp(
    '(?:$_number\\s*(?:$_currency)(?:[零〇一二三四五六七八九0-9](?:角|毛|分)?)?(?:[每一]$_unit)?|'
    '(?<=是|要|为|收|花|付|价|卖)\\s*$_number(?:[每一]$_unit)?|'
    '$_number[每一]$_unit)'
    r'\s*(?:吗|么|吧|对不对|对吗|对吧|是不是|是真的吗)?\s*[？?]?$',
  );
  static final _decimalRate = RegExp(
    '[0-9]{1,10}[.][0-9]{1,6}\\s*(?:每|一)$_measure'
    r'\s*(?:吗|么|吧|对吗|对吧)?\s*[？?]?$',
  );
  static final _priceQuote = RegExp(r'(?:卖|售价|报价|收费|单价|工费|金额)\s*$');
  static final _verify = RegExp(r'是否|是不是|吗|么|对不对|对吧|[？?]$');
  static final _bareWorkQuestion = RegExp(r'要多少\s*[？?]?$');
  static final _compound = RegExp(
    r'什么价.{0,8}什么价|各是多少|分别|加起来|一共多少|一起算|合起来|以及|前后.{0,6}价格',
  );
  static final _breaks = RegExp(r'[。；;！？!?\n]');
  static final _clauses = RegExp(r'[，、：:,]|(?<=[！!])[ ]+');
  static final _joinedQuery = RegExp(r'(?:^和|和.+|跟.+|及.+)$');
  static final _labor = RegExp(r'人工|手工费|工钱');
  static final _receiptField = RegExp(
    r'^(?:票上|单据|备注|发票|账上|(?:前|后)面(?:一)?格|(?:左|右)边(?:一)?栏).{0,10}'
    r'(?:价|工费|实收|实付|收了|写)',
  );
  static final _lineName = RegExp(
    r'^(?:品名|商品名称)(?:(?:写|标|列)(?:的|着)?(?:是|为)?|是|为)[㐀-鿿]{2,18}$',
  );
  static final _namedChoice = RegExp(r'选的|拿的是|取走的是|(?:左|右|上|下)边那个|那一款|这个是');
  static final _conditional = RegExp(r'如果|要是');
  static final _besideAnother = RegExp(
    r'(?:和|跟).{1,12}(?:挨着|挨在|并排|一起)放的那(?:款|种|个)$',
  );
  static final _beforeLabel = RegExp('的|(?:那|这)(?:一)?$_unit|[一两二]回');
  static final _end = RegExp(
    '(?:那部分|那项|那一项|那一笔|(?:换|加|买)?(?:一|每|整|半)$_unit|(?:每|一)$_measure|'
    r'当时|实际|实付|实收|租金|押金|运费|手续费|人工|工时|折后|打完折|付了|花了|收了|结账|还是|到底|现在|一共|'
    r'来着|是不是|真的|也|要|就|得|是|为|有|按|收|付|卖|我|的|\s)+$',
  );
  static final _hanLabel = RegExp(r'[\u3400-\u9fff]+$');
  static final _genericQuery = RegExp(
    r'^(?:周末|昨天|今天|方案|拿的|那次|那个|这次|东西|总账|合计|价格|单价|收据|价钱|价签|收费|金额|费用|办法|多少|不多|当时|后来|最后|人家|店里|单独|他们|老板|这个|师傅)$',
  );
  static final _money = RegExp('[¥￥]\\s*$_number|$_number\\s*(?:$_currency)');
  static final _priceWithoutUnit = RegExp(
    '(?:$_priceField|实付|实收|折后)\\s*(?:(?:是|为|到|了)\\s*)?(?=$_number)',
  );
  static final _pronoun = RegExp('^(?:这|那)(?:一)?$_unit');
  static final _unlabeled = RegExp(
    '^(?:这笔|那笔|这一项|那一项|标签|牌上|售价|折后|最后|总计|合计|小计|实付|实收|'
    '还有|每$_unit|一$_unit|付款|结账|包工|工费|工钱|费用|价格|单价|标价|优惠|开单|另付|报价|价|金额)'
    r'[\u3400-\u9fff]{0,4}$',
  );
  static final _closing = RegExp(
    '^(?:(?:共|总共|一共)?(?:收了?|结了?|收我|结单|实付|实收)|'
    '(?:捞|拿|装|买|切|点)?一$_unit(?:要|是|收)?|'
    '[㐀-鿿]{0,4}那$_unit的?(?:零售价|价格|售价|单价))'
    r'$',
  );
  static final _selection = RegExp('那(?:一)?$_unit');
  static final _newPart = RegExp(r'^换(?:了)?新(.)付了?$');
  static final _smallPayment = RegExp('$_number(?:角|毛)$_number分');
  static final _actor = RegExp(r'^(?:摊主|老板|店员|师傅|柜员|他|她|给了他)');
  static final _purchaseCount = RegExp(
    '^(?:点|买|拿|挑|要|订|装|选|称)(?:了)?$_number$_unit'
    r'$',
  );
  static final _rate = RegExp('^(?:当天|今天|价签|牌上|标签)?(?:每|一)$_measure');
  static final _receiptVerb = RegExp(r'(?:开了?|收了|付了|结了|卖了|报价|标价)\s*$');
  static final _variantCharge = RegExp(
    r'^[㐀-鿿]{0,8}(?:款|号)(?:结账|实付|实收|售价|单价|收了)$',
  );
  static final _packaging = RegExp(
    r'(?:袋|盒|包装)(?:那(?:一)?款|[上外内].{0,6}(?:标|印|写|记))',
  );
  static final _heading = RegExp(
    '^(?:$_priceField|折后|标牌|小票)'
    r'$',
  );
  static final _unitAsked = RegExp('(?:那|这|每|一)($_unit)');
  static final _unitPriced = RegExp('(?:[/／每一])($_unit)');
  static final _sharedOrChanged = RegExp(
    r'同价|同一(?:个)?(?:单|标)?价|相同(?:的)?(?:价格|单价|标价)|一个价|一样(?:贵|价|钱)|'
    r'(?:两|几)(?:种|款|件|样|笔).{0,8}一样|都(?:按|收|卖|是|一样)|'
    r'合计|合收|总额|总计|总价|打包价|合起来|一起算|免费|免单|不收费|免(?:运费|租金)|'
    r'前者|后者|后来(?:补|改)|改成|改到|确认是|补记|更正|同样',
  );
  static final _sharedAmount = RegExp(
    r'同价|同一(?:个)?(?:单|标)?价|一个价|一样(?:贵|价|钱)|'
    r'相同(?:的)?(?:价格|单价|标价)|(?:两|几)(?:种|款|件|样|笔).{0,8}一样|'
    r'都(?:按|收(?!进|纳|好|起|到[柜箱盒袋包])|卖|是|一样)|实付一样|买.{0,8}送|赠品|套餐|打包价|'
    r'免费|免单|不收费|免(?:运费|租金)|前者|后者',
  );
  static final _ambiguousOwner = RegExp(
    r'没买|没有买|不买|没要|没选|不要|不选|放回|相比|比较|比|连同|搭配|加上|与|和|'
    r'(?:旁边|边上|附近|对面|隔壁)(?:的|那|这)|(?:挨|靠)着',
  );
  static final _aggregate = RegExp(r'合计|合收|一共|总价|总额|总计|共收|一起算');
  static final _singleItemCare = RegExp(
    r'^(?:洗|清洗|干洗)(?:和|及|加上)?(?:烘干|熨烫)(?:合收|合计|共收|总计)$',
  );
  static final _chosen = RegExp(
    r'(?:拿|买|挑|选|点|换|取|装|订|称)了|选的是|挑的是|拿的是|换成|换上|打包|装进|放进|送洗',
  );
  static final _chargeContinuationReference = RegExp(
    r'(?:这|那)(?:一)?(?:件|只|份|个|种|款|把|袋|盒|项)',
  );
  static final _chargeContinuation = RegExp(
    r'付款|付了|结账|实付|实收|收了|人工|工费|计费|合收|合计|总额|'
    r'(?:这|那)(?:一)?(?:件|只|份|个|种|款|把|袋|盒|项)',
  );
  static final _ambiguousAttribute = RegExp(
    r'混纺|混合|复合|拼接|里衬|内衬|包边|对比|相比|比起|放回|没买|没做|不要|没换|'
    r'不用|无需|不必|不需要|去年|前年|以前|之前|原先|先前|上次|上回|换过|做过|'
    r'另外|另一次|另一件|另一个|顺便|同时|一起|还帮|再给|又给|分别|另收|另付|'
    r'优惠券|押金|定金|退款|找零|预付|内层|外层|底座材质|把手材质',
  );
  static final _previousWork = RegExp(
    r'(?:清洗|干洗|洗涤|清洁|裁切|打孔|剪短|安装|更换)(?:完|后|之后|以后)|'
    r'(?:然后|再)(?:装|换|做|塞|填|拆|收)',
  );
  static final _closedCharge = RegExp(
    r'^(?:(?:这次|最后|上门|实际|完工|取机|取件|领件|交工|(?:布|包装)?包好后|装好后|工单|人工|加工|师傅写|柜台|当天|手机|\s)*'
    r'(?:完工|收|扣款|付款|付|给了|支付|扫了|实收|实付|结账|写|费用|金额|工钱|工费|单价)|'
    '(?:每|一)(?:$_unit|$_measure)|'
    r'这(?:一)?道[\u3400-\u9fff]{1,8}(?:收|开了))(?:了|是|为)?\s*$',
  );
  static final _singleWork = RegExp(r'(?:这|那|该|此|单)(?:一)?(?:道|项|笔)');
  static final _bundledWork = RegExp(r'两项|三项|多项|两道|三道|多道|一并|一块儿|打包|全套|一起算|统共');
  static final _operationCharge = RegExp(
    r'^(?:(?:加工|人工|维修|工单|账单|这次|最后|手机|在单上)?'
    r'(?:结算|计价|收取|收了|收费|记了|记|实收|实付|工费|费用|工钱)|'
    r'(?:配件|材料)(?:加|和|及)(?:人工|手工)(?:共|总共|合计)?)$',
  );
  static final _receiptClosure = RegExp(r'(?:工单|账单|收据|这道|这项|该项|本项)');
  static final _receiptColumn = RegExp(r'^(?:这|那|该)(?:一)?栏(?:标|写|记|是|收了?)?$');
  static final _namedColumn = RegExp(
    r'^([㐀-鿿]{2,16})(?:这|那|该)(?:一)?栏的?(?:人工|工钱|工费|工价|收费|费用|价格)(?:合计|实收|实付|收了|是)?$',
  );
  static final _thisWorkpiece = RegExp(r'^(?:这|该)(?:一)?[台只件把架扇]');
  static final _workReference = RegExp(
    r'^(?:(?:账单|工单|收据|小票)(?:上|里|写))?(?:这|那|该|此)(?:一)?(?:道|项|笔)',
  );
  static final _workReferenceTail = RegExp(
    r'^(?:总共|一共|合计|合收|共|实付|实收|人工|工费|工钱|收了|要|是|为|\s)*$',
  );
  static const _paperwork =
      r'小票|收据|账单|收款单|付款单|票据|回单|回执|凭条|收条|票上|票面|收费单|手写联|手写单|价格条|(?:商品|付款|付钱)?明细';
  static final _receiptLink = RegExp(
    '$_paperwork|转账|转了|微信.{0,12}(?:付|转|那笔)|(?:付款|支付).{0,24}备注|项目名称|(?:这|那)(?:一)?笔(?:对应的?)?是|另结|单结|这一项|这项|单独开了?票',
  );
  static final _namedPaperwork = RegExp(_paperwork);
  static final _receiptHeading = RegExp('^(?:$_paperwork)\$');
  static final _ownerWrittenOnReceipt = RegExp(
    '(?:$_paperwork|(?:转账|付款)?备注|抬头|项目名称)'
    r'(?:上|里|背面|最(?:[上下]面?|底下)一行)?(?:只|仅|设备|物件|房间|项目|归属|对象|名称|那栏|抬头){0,2}'
    r'(?:写|标|记|注明|填|列|是|为)(?:了|的|着)?(?:是|为)?\s*([^（）()，。]{2,34})$',
  );
  static final _receiptAfterPayment = RegExp(
    r'(?:这是|(?:这|那)(?:一)?笔(?:钱|款|转账)?(?:.{0,4}写的|对应的?)?(?:是|付给|算给)|付的是|付给的是|'
    r'^是|(?:这|那)(?:一)?行(?:写的是|写着|是)|(?:付完|收完|到账后).{0,5}(?:回|写|备注).{0,3}是)'
    r'([^（）()，。]{2,30}?)(?:的款|那单|这单|那笔|这笔|收到)?$',
  );
  static final _selectedReceiptLine = RegExp(
    r'^([^（）()，。]{2,30}?)(?:(?:这|那|该)(?:一)?(?:项|行|栏|笔|件)的?'
    r'(?:付了?|实付|单结|收了?|结了?|写|填|标|工钱|工费|金额)|单结|单独开了?(?:小票|票)|单独结了?)$',
  );
  static final _receiptFor = RegExp(
    r'(?:发来|发了|收到了?|开的是|给了)([^（）()，。]{2,30}?)(?:的)?(?:收款单|结账单|付款单|小票|收条)$',
  );
  static final _modelOnReceipt = RegExp(
    r'(?:型号|机型)(?:标|写|记|填)(?:了|着|的)?(?:是|为)?\s*([a-z0-9-]{2,20}(?: +[a-z0-9]{1,12})?)$',
    caseSensitive: false,
  );
  static final _joinedObjects = RegExp(r'以及|和|跟|与|及');
  static final _jointAction = RegExp(r'都|各(?:自|换|装|做|加工|修)|一同|一起|分别');
  static final _finishedWork = RegExp(r'了|过|完|请.{0,12}(?:做|修|换|清|磨|装)');
  static final _parallelWork = RegExp(
    r'也(?:由.{0,8})?(?:做|洗|贴|换|清|抛|磨|补|裁|装|改|调|钻)',
  );
  static final _countedObjects = RegExp(r'^[㐀-鿿]{1,16}(?:各|都|分别)');
  static final _bareTransfer = RegExp(
    '(?:微信|支付宝)?(?:转账了?|转了?|扫了|付了|实付|实收|那笔|这笔|有一笔)\\s*$_number'
    r'(?=\s*(?:$|[给的]|左右))',
  );
  static final _bareReceiptRow = RegExp(
    '\\s$_number'
    r'(?:\s*整)?[’”」\x27\x22]?\s*$',
  );
  static final _amountBeforeReceiptLabel = RegExp(
    '^$_number'
    r'(?=的?(?:这|那)(?:一)?行(?:是|写))',
  );
  static final _receiptLabelBreak = RegExp(r'[\s·•・]+');
  static final _quoteMarks = RegExp(r'[‘’“”「」\x27\x22]');
  static final _priceExplanation = RegExp(
    r'^\s*(?:是|才是|对应|算作|算上|包括|给的|付的|的那(?:项|笔|个))',
  );
  static final _chargeFollowup = RegExp(
    r'^\s*(?:(?:这|那|上面|刚才)(?:一)?(?:笔钱|笔款|个金额|个价格)|'
    r'其实是|而是|说的是|(?:价款|金额).{0,8}(?:对应|算给|算到))',
  );
  static final _deniedCharge = RegExp(r'不是|不包括|不包含|不含|并非');
  static final _sharedWorkPrice = RegExp(
    r'同样|^(?:同|一)个价|(?:一样|相同)(?:的)?(?:收费|费用|价格)|'
    r'后来(?:补|改)|改成|改到|补记|更正',
  );
  static final _otherWorkpieceMention = RegExp(
    r'(?:用|拿|借).{1,24}(?:给|替|帮)|备用.{0,6}(?:给|替)|'
    r'旁边|边上|隔壁|放着|借来|来自',
  );
  static final _namedBarePayment = RegExp(
    '(?<=收|花|付|是|记|报|收了|花了)\\s*$_number'
    r'\s*(?:整)?$',
  );
  static final _operationCash = RegExp(
    '(?:给了|交了|花了|付了|收了|结了|转了)(?:我|约|大约|大概)?\\s*$_number'
    r'\s*(?:现金|现钞|微信|扫码|支付宝|转账|左右)',
  );
  static final _receipt = RegExp(r'价目|小票|收据|报价单|账单|菜单|清单|价签|回单');
  static final _simpleOwner = RegExp(r'^[\u3400-\u9fff]{2,10}$');
  static final _bareNumberEnd = RegExp(
    '$_number\\s*(?:整|/?[每一]$_unit)?'
    r'$',
  );
  static final _quantityEnd = RegExp(
    '$_number\\s*$_unit'
    r'$',
  );

  static SearchPriceOwnership? forQuery(String query) {
    if (query.length > 200 || _compound.hasMatch(query)) return null;
    final open = _open.firstMatch(query);
    if (open != null) {
      final remainder = query.replaceRange(open.start, open.end, '');
      if (_open.hasMatch(remainder) ||
          SearchAnswerEvidence.forQuery(remainder) != null) {
        return null;
      }
    }
    final verifying = _verify.hasMatch(query);
    final decimalRate = verifying ? _decimalRate.firstMatch(query) : null;
    final priceMarker =
        open ?? decimalRate ?? (verifying ? _proposal.firstMatch(query) : null);
    final marker = priceMarker ?? _bareWorkQuestion.firstMatch(query);
    if (marker == null) return null;
    final prefix = query.substring(0, marker.start);
    final workpieceOnly = priceMarker == null;
    final explicitlyPriced =
        open != null ||
        decimalRate != null ||
        _money.hasMatch(marker[0]!) ||
        _priceQuote.hasMatch(prefix);
    final operations =
        (explicitlyPriced || workpieceOnly) && !_previousWork.hasMatch(prefix)
        ? SearchPriceAttribute.operationsIn(prefix).take(2).toList()
        : const <SearchPriceAttribute>[];
    final operation = operations.length == 1 ? operations.single : null;
    if (workpieceOnly && operation == null) return null;
    final workpieces = operation == null
        ? const <SearchPriceSubject>{}
        : SearchPriceSubject.inText(prefix);
    final workpieceIdentity = operation != null
        ? SearchPriceWorkpiece(
            prefix
                .split(_clauses)
                .firstWhere(operation.appearsIn, orElse: () => prefix),
            operation,
          )
        : explicitlyPriced && !_joinedObjects.hasMatch(prefix)
        ? SearchPriceWorkpiece(prefix, null)
        : null;
    for (final part in prefix.split(_clauses).reversed) {
      final ending = part
          .split(_conditional)
          .first
          .replaceFirst(_end, '')
          .replaceFirst(_besideAnother, '');
      final name = ending
          .split(_beforeLabel)
          .lastWhere((part) => part.trim().isNotEmpty, orElse: () => '');
      final label = _hanLabel.stringMatch(name);
      if (label == null || label.length < 2) continue;
      if (_joinedQuery.hasMatch(name)) return null;
      // In "相机送去维修，师傅收了多少", the last clause names
      // the cashier, while the preceding clause identifies the work.
      if (_genericQuery.hasMatch(label)) continue;
      return SearchPriceOwnership._(
        label,
        _labor.hasMatch(prefix),
        _unitAsked.allMatches(prefix).lastOrNull?.group(1),
        explicitlyPriced ? SearchPriceSubject.atEndOf(label) : null,
        explicitlyPriced && !_previousWork.hasMatch(part)
            ? SearchPriceAttribute.uniqueIn(part)
            : null,
        operation,
        workpieces.length == 1 ? workpieces.single : null,
        workpieceIdentity,
        workpieceOnly,
      );
    }
    return null;
  }

  static RegExp? _specific(String label) {
    if (label.length < 3) return null;
    final tail = label.length > 4 ? label.substring(label.length - 4) : label;
    if (tail.length == 3) return RegExp(tail);
    return RegExp(
      '$tail|${tail.substring(0, 2)}[\u3400-\u9fff]?${tail[3]}|'
      '${tail[0]}[\u3400-\u9fff]${tail.substring(2)}',
    );
  }

  int _namesItem(String text) {
    if (_specificLabel?.hasMatch(text) ?? false) return 2;
    return _nearLabel.hasMatch(text) ? 1 : 0;
  }

  // A count-per-root and a price-per-serving describe different sale units.
  // When the item is unnamed, keep receipts that could simply use an alias.
  static bool _differentUnit(String? requested, String? stated) {
    const stems = {'根', '条', '支'};
    const servings = {'碗', '杯'};
    return stems.contains(requested) && servings.contains(stated) ||
        servings.contains(requested) && stems.contains(stated);
  }

  static bool _hasUnboundPrice(String clause) =>
      _priceWithoutUnit.hasMatch(clause) ||
      _operationCash.hasMatch(clause) ||
      _smallPayment.hasMatch(clause) ||
      _bareNumberEnd.hasMatch(clause) && !_quantityEnd.hasMatch(clause);

  bool _chargedOtherWorkpiece(
    String body,
    SearchPriceAttribute operation,
    String billed, {
    required bool namedReceiptObject,
  }) {
    final workpiece = _workpieceIdentity;
    if (workpiece == null ||
        _otherWorkpieceMention.hasMatch(billed) ||
        SearchPriceWorkpiece.describesAlias(body)) {
      return false;
    }
    final others = body
        .split(_breaks)
        .expand((sentence) => sentence.split(_clauses))
        .where((fragment) {
          final clause = fragment.trim();
          return clause.isNotEmpty &&
              !billed.contains(clause) &&
              !_money.hasMatch(clause) &&
              !_otherWorkpieceMention.hasMatch(clause) &&
              (namedReceiptObject || operation.appearsIn(clause));
        });
    return workpiece.differsFrom(
      SearchPriceWorkpiece(billed, operation),
      others.map((clause) => SearchPriceWorkpiece(clause, operation)),
    );
  }

  // With one recorded amount, a nearby receipt can explicitly select one of
  // the objects described in the work. Include a receipt read after payment.
  bool? _namedReceiptPermits(String body, SearchPriceAttribute? operation) {
    final requested = _workpieceIdentity;
    if (requested == null ||
        _sharedAmount.hasMatch(body) ||
        _sharedWorkPrice.hasMatch(body) ||
        _bundledWork.hasMatch(body) ||
        _deniedCharge.hasMatch(body) ||
        !_receiptLink.hasMatch(body) ||
        operation == null && SearchPriceWorkpiece.describesAlias(body)) {
      return null;
    }
    final clauses = body
        .split(_breaks)
        .expand((sentence) => sentence.split(_clauses))
        .map((clause) => clause.trim())
        .where((clause) => clause.isNotEmpty)
        .take(49)
        .toList();
    if (clauses.length > 48) return null;
    final amounts = <({int index, RegExpMatch match})>[];
    for (var i = 0; i < clauses.length; i++) {
      final clause = clauses[i];
      final currency = _money
          .allMatches(clause)
          .where(
            (match) =>
                !match[0]!.endsWith('块') ||
                !_countedObjects.hasMatch(clause.substring(match.end)),
          );
      if (currency.isNotEmpty) {
        amounts.addAll(currency.map((match) => (index: i, match: match)));
      } else {
        final receiptRow =
            _namedPaperwork.hasMatch(clause) ||
            i > 0 && _namedPaperwork.hasMatch(clauses[i - 1]);
        final bare =
            _bareTransfer.firstMatch(clause) ??
            _amountBeforeReceiptLabel.firstMatch(clause) ??
            (receiptRow ? _bareReceiptRow.firstMatch(clause) : null);
        if (bare != null) amounts.add((index: i, match: bare));
      }
      if (amounts.length > 1) return null;
    }
    if (amounts.length != 1) return null;
    final owners = <({String name, bool modelNumber})>{};
    final work = <String>[];
    final jointHeads = <int, String>{};
    final payment = amounts.single;
    var namesOperation = false;
    var jointWork = false;
    for (var i = 0; i < clauses.length; i++) {
      final clause = clauses[i];
      final money = i == payment.index ? payment.match : null;
      final context = money == null
          ? clause
          : clause.substring(0, money.start).trim();
      if ((payment.index - i).abs() <= 3) {
        final suffix = money == null ? '' : clause.substring(money.end).trim();
        final named =
            _ownerWrittenOnReceipt.firstMatch(context) ??
            _selectedReceiptLine.firstMatch(context) ??
            _receiptFor.firstMatch(context) ??
            _ownerWrittenOnReceipt.firstMatch(suffix) ??
            _receiptAfterPayment.firstMatch(suffix) ??
            (i > payment.index
                ? _receiptAfterPayment.firstMatch(context)
                : null);
        if (named != null) {
          owners.add((name: _receiptItemLabel(named[1]!), modelNumber: false));
          continue;
        }
        final model = _modelOnReceipt.firstMatch(context);
        if (model != null &&
            (_receiptLink.hasMatch(context) ||
                i > 0 && _receiptLink.hasMatch(clauses[i - 1]))) {
          owners.add((name: model[1]!, modelNumber: true));
          continue;
        }
        if (money != null &&
            _bareReceiptRow.hasMatch(clause) &&
            i > 0 &&
            _namedPaperwork.hasMatch(clauses[i - 1]) &&
            !_receiptLink.hasMatch(context) &&
            (_receiptLabelBreak.hasMatch(context) ||
                _receiptHeading.hasMatch(clauses[i - 1]))) {
          owners.add((name: _receiptItemLabel(context), modelNumber: false));
          continue;
        }
      }
      if (money == null && _hasUnboundPrice(clause)) return null;
      final namesWork = operation?.appearsIn(context) ?? false;
      namesOperation |= namesWork;
      final objects = context.split(_joinedObjects);
      final describesSeveral =
          objects.length > 1 &&
          money == null &&
          (_jointAction.hasMatch(context) || _finishedWork.hasMatch(context));
      jointWork |= describesSeveral;
      if (namesWork ||
          describesSeveral ||
          money == null && _parallelWork.hasMatch(context)) {
        for (final (position, part) in objects.indexed) {
          final description = describesSeveral
              ? part.split(_jointAction).first.trim()
              : part.trim();
          if (description.length < 2) continue;
          // “柜子和桌子的抽屉都修了” shares a part. Keep the entire
          // label to read a bill, but do not credit “抽屉” to the desk.
          if (describesSeveral &&
              position == objects.length - 1 &&
              _jointAction.hasMatch(part)) {
            final owner = SearchPriceWorkpiece.partOwner(description);
            if (owner != null) jointHeads[work.length] = owner;
          }
          work.add(description);
        }
      }
    }
    if (owners.isEmpty || work.length < 2 || !(jointWork || namesOperation)) {
      return null;
    }
    final described = [
      for (final description in work)
        SearchPriceWorkpiece(description, operation),
    ];
    var billedObjects = {for (var i = 0; i < described.length; i++) i};
    var requestedOnReceipt = true;
    for (final owner in owners) {
      // In "银色和黑色两台相机", a generic "相机" on the bill belongs
      // to neither color exclusively, even though only the last item
      // repeats the shared noun.
      if (jointWork &&
          !owner.modelNumber &&
          described.any((item) => item.usesSharedNoun(owner.name))) {
        return null;
      }
      final scores = [
        for (final object in described)
          object.receiptMatchStrength(
            owner.name,
            operation,
            modelNumber: owner.modelNumber,
          ),
      ];
      final best = scores.reduce((a, b) => a > b ? a : b);
      if (best == 0) return null;
      billedObjects = {
        for (final i in billedObjects)
          if (scores[i] == best) i,
      };
      if (billedObjects.isEmpty) return null;
      requestedOnReceipt &=
          requested.receiptMatchStrength(
            owner.name,
            operation,
            modelNumber: owner.modelNumber,
          ) >=
          8;
    }
    if (jointWork && billedObjects.length == 1 && requested.asksForGroupTotal) {
      return false;
    }
    var sharedPart = false;
    var billedMatch = 0;
    var otherMatch = 0;
    for (var i = 0; i < described.length; i++) {
      final head = jointHeads[i];
      final matching = requested.matchStrength(
        head == null ? described[i] : SearchPriceWorkpiece(head, operation),
        allowShortName: jointWork,
      );
      if (head != null &&
          matching == 0 &&
          requested.matchStrength(described[i], allowShortName: true) >= 2) {
        sharedPart = true;
      }
      if (billedObjects.contains(i)) {
        if (matching > billedMatch) billedMatch = matching;
      } else if (matching > otherMatch) {
        otherMatch = matching;
      }
    }
    if (namesOperation && requestedOnReceipt) return true;
    if (billedMatch == otherMatch) {
      if (billedMatch == 0 &&
          sharedPart &&
          operation == null &&
          _attribute == null) {
        return true;
      }
      return null;
    }
    if (jointWork && otherMatch >= 5 && billedMatch <= 3) {
      return false;
    }
    // A weaker mention may describe the same item with a shorter name.
    if (billedMatch != 0 && otherMatch != 0) return null;
    if (otherMatch > 0) return false;
    return namesOperation ||
            operation == null && _attribute == null && billedMatch >= 3
        ? true
        : null;
  }

  static String _receiptItemLabel(String text) {
    final label = text.replaceAll(_quoteMarks, '').trim();
    return SearchPriceWorkpiece.modelAtStart(label) ??
        label.split(_receiptLabelBreak).first;
  }

  bool _onlyDifferentSubjects(String body, SearchPriceSubject subject) {
    if (_sharedAmount.hasMatch(body) ||
        SearchPriceSubject.inText(body).contains(subject)) {
      return false;
    }
    var foundPrice = false;
    var count = 0;
    for (final sentence in body.split(_breaks)) {
      var previous = '';
      for (final raw in sentence.split(_clauses)) {
        final clause = raw.trim();
        if (clause.isEmpty) continue;
        if (++count > 64) return false;
        final amount = _money.firstMatch(clause);
        if (amount != null) {
          final prefix = clause.substring(0, amount.start).trim();
          if (_money.hasMatch(clause.substring(amount.end))) return false;
          final care = _singleItemCare.hasMatch(prefix);
          if (!care &&
              (_ambiguousOwner.hasMatch(prefix) ||
                  _aggregate.hasMatch(prefix))) {
            return false;
          }
          var owners = SearchPriceSubject.inText(prefix);
          if (owners.isNotEmpty &&
              SearchPriceSubject.atEndOf(
                    prefix
                        .replaceFirst(_receiptVerb, '')
                        .replaceFirst(_end, ''),
                  ) ==
                  null) {
            return false;
          }
          final attributedRate =
              _rate.hasMatch(prefix) || _variantCharge.hasMatch(prefix);
          final continuation =
              prefix.isEmpty ||
              attributedRate ||
              _unlabeled.hasMatch(prefix) ||
              _chargeContinuation.hasMatch(prefix);
          if (owners.isEmpty &&
              continuation &&
              !_ambiguousOwner.hasMatch(previous) &&
              (_chosen.hasMatch(previous) ||
                  _simpleOwner.hasMatch(previous) ||
                  (attributedRate &&
                      SearchPriceSubject.atEndOf(previous) != null) ||
                  _pronoun.hasMatch(prefix) ||
                  _namedChoice.hasMatch(prefix) ||
                  _chargeContinuationReference.hasMatch(prefix))) {
            owners = SearchPriceSubject.inText(previous);
          }
          if (owners.length != 1 || owners.contains(subject)) return false;
          foundPrice = true;
        } else if (_hasUnboundPrice(clause)) {
          return false;
        }
        previous = clause;
      }
    }
    return foundPrice;
  }

  // A single settled amount has at most one surrounding transaction.
  // A generic closing sentence may refer back one sentence to the actual work.
  static bool _differentPricedAttribute(
    String body,
    SearchPriceAttribute requested,
  ) {
    if (_sharedOrChanged.hasMatch(body) ||
        _sharedAmount.hasMatch(body) ||
        _ambiguousAttribute.hasMatch(body) ||
        requested.appearsIn(body)) {
      return false;
    }
    SearchPriceAttribute? priced;
    var previous = '';
    var count = 0;
    for (final sentence in body.split(_breaks)) {
      final text = sentence.trim();
      if (text.isEmpty) continue;
      var preceding = '';
      for (final raw in text.split(_clauses)) {
        final clause = raw.trim();
        if (clause.isEmpty) continue;
        if (++count > 48) return false;
        final amount = _money.firstMatch(clause);
        if (amount != null) {
          if (priced != null || _money.hasMatch(clause.substring(amount.end))) {
            return false;
          }
          final context = clause.substring(0, amount.start).trim();
          if (_aggregate.hasMatch(context)) return false;
          priced = SearchPriceAttribute.uniqueIn(context);
          if (priced == null &&
              (context.isEmpty || _closedCharge.hasMatch(context))) {
            final referenced = preceding.isEmpty ? previous : preceding;
            priced = SearchPriceAttribute.uniqueIn(referenced);
          }
          if (priced == null || !requested.conflictsWith(priced)) return false;
        } else if (_hasUnboundPrice(clause)) {
          return false;
        }
        preceding = preceding.isEmpty ? clause : '$preceding，$clause';
      }
      previous = text;
    }
    return priced != null &&
        (requested.isMaterial || SearchPriceAttribute.uniqueIn(body) == priced);
  }

  // An operation mentioned elsewhere in the note does not inherit a charge.
  // Only a named line or a short closing phrase may bind to adjacent work.
  _OperationPriceEvidence _pricedOperations(
    String body,
    SearchPriceAttribute requested,
  ) {
    if (_sharedAmount.hasMatch(body) ||
        _sharedWorkPrice.hasMatch(body) ||
        _bundledWork.hasMatch(body) ||
        _ambiguousAttribute.hasMatch(body) ||
        _deniedCharge.hasMatch(body)) {
      return _OperationPriceEvidence.unclear;
    }
    var foundCharge = false;
    var foundRequestedWork = false;
    var previousSentence = '';
    var count = 0;
    for (final sentence in body.split(_breaks)) {
      var preceding = '';
      var previousClause = '';
      for (final fragment in sentence.split(_clauses)) {
        final clause = fragment.trim();
        if (clause.isEmpty) continue;
        if (++count > 48) return _OperationPriceEvidence.unclear;
        final amount =
            _money.firstMatch(clause) ??
            (_singleWork.hasMatch(clause)
                ? _namedBarePayment.firstMatch(clause)
                : null);
        if (amount == null) {
          if ((foundCharge && _chargeFollowup.hasMatch(clause)) ||
              _hasUnboundPrice(clause)) {
            return _OperationPriceEvidence.unclear;
          }
          preceding = preceding.isEmpty ? clause : '$preceding，$clause';
          previousClause = clause;
          continue;
        }

        final suffix = clause.substring(amount.end);
        if (_money.hasMatch(suffix) ||
            _priceExplanation.hasMatch(suffix) ||
            SearchPriceAttribute.operationsIn(suffix).isNotEmpty) {
          return _OperationPriceEvidence.unclear;
        }
        final billed = clause.substring(0, amount.start).trim();
        final aggregate = _aggregate.hasMatch(billed) || billed.contains('共');
        final columnObject = _namedColumn.firstMatch(billed)?.group(1);
        final singleWork =
            _singleWork.hasMatch(billed) ||
            _singleWork.hasMatch(previousClause) ||
            columnObject != null;
        if (aggregate && !singleWork) return _OperationPriceEvidence.unclear;

        var scope = billed;
        var operations = SearchPriceAttribute.operationsIn(billed)
            .take(2)
            .toList();
        if (operations.isEmpty &&
            columnObject != null &&
            previousSentence.contains(columnObject)) {
          operations = SearchPriceAttribute.operationsIn(previousSentence)
              .take(2)
              .toList();
          scope = columnObject;
        }
        if (operations.isEmpty &&
            _receiptColumn.hasMatch(billed) &&
            previousClause.contains('单')) {
          scope = previousClause;
          operations = SearchPriceAttribute.operationsIn(scope)
              .take(2)
              .toList();
        }
        if (operations.isEmpty &&
            (billed.isEmpty ||
                _closedCharge.hasMatch(billed) ||
                _operationCharge.hasMatch(billed))) {
          scope = preceding.isEmpty ? previousSentence : preceding;
          if (billed.isEmpty && preceding.isEmpty) {
            return _OperationPriceEvidence.unclear;
          }
          if (aggregate && !_receiptClosure.hasMatch(scope)) {
            return _OperationPriceEvidence.unclear;
          }
          operations = SearchPriceAttribute.operationsIn(scope)
              .take(2)
              .toList();
        }
        if (operations.length != 1 || _ambiguousOwner.hasMatch(scope)) {
          return _OperationPriceEvidence.unclear;
        }
        final paid = operations.single;
        final reference = _workReference.matchAsPrefix(billed);
        final work = reference == null ? '' : billed.substring(reference.end);
        final refersToPrior =
            _thisWorkpiece.hasMatch(billed) ||
            paid.startsIn(work) &&
                _workReferenceTail.hasMatch(paid.withoutOperation(work));
        final priorWork = preceding.isEmpty ? previousSentence : preceding;
        final antecedents =
            refersToPrior &&
                !_ambiguousOwner.hasMatch(priorWork) &&
                !_otherWorkpieceMention.hasMatch(priorWork) &&
                SearchPriceAttribute.uniqueIn(priorWork) == paid
            ? priorWork.split(_clauses).where(paid.appearsIn).take(2).toList()
            : const <String>[];
        final referredTo = antecedents.length == 1 ? antecedents.single : null;
        final otherWorkpiece =
            paid == requested &&
            (!refersToPrior || referredTo != null) &&
            _chargedOtherWorkpiece(
              body,
              paid,
              referredTo ?? scope,
              namedReceiptObject: columnObject != null,
            );
        if (_workpieceOnly && !otherWorkpiece) {
          return _OperationPriceEvidence.unclear;
        }
        if (!requested.conflictsWith(paid) && !otherWorkpiece) {
          if (paid != requested || _otherWorkpieceMention.hasMatch(scope)) {
            return _OperationPriceEvidence.unclear;
          }
          // Identify the workpiece only in a clause that names the operation.
          final namedWork = scope
              .split(_clauses)
              .where(paid.appearsIn)
              .join('，');
          var subjects = SearchPriceSubject.inText(namedWork);
          if (subjects.isEmpty &&
              paid.startsIn(billed) &&
              paid.appearsIn(previousClause) &&
              !_otherWorkpieceMention.hasMatch(previousClause)) {
            subjects = SearchPriceSubject.inText(previousClause);
          }
          final sameNamedLine =
              _singleWork.hasMatch(billed) &&
              _receiptClosure.hasMatch(billed) &&
              (_namesItem(billed) > 0 ||
                  _namesItem(preceding) > 0 ||
                  _namesItem(previousSentence) > 0);
          final workpiece = _workpieceIdentity;
          final sameReferredWork =
              workpiece != null &&
              referredTo != null &&
              workpiece.matchesNamedWork(
                SearchPriceWorkpiece(referredTo, paid),
              );
          if ((sameNamedLine || sameReferredWork) &&
              (_workpiece == null ||
                  subjects.isEmpty ||
                  subjects.contains(_workpiece))) {
            foundRequestedWork = true;
          } else if (_workpiece == null ||
              subjects.length != 1 ||
              subjects.contains(_workpiece)) {
            return _OperationPriceEvidence.unclear;
          }
        }
        foundCharge = true;
        // Do not attach the next amount to work already charged.
        preceding = '';
        previousClause = '';
      }
      previousSentence = preceding;
    }
    if (foundRequestedWork) return _OperationPriceEvidence.requestedWork;
    return foundCharge
        ? _OperationPriceEvidence.otherWork
        : _OperationPriceEvidence.unclear;
  }

  // Do not give a trial item in a separate sentence the price on the only
  // settled transaction. Shared prices, corrections and other payments need
  // the normal multi-clause rules below.
  bool? _singleCharge(String body, SearchPriceWorkpiece requested) {
    final amount = _money.allMatches(body).take(2).singleOrNull;
    if (amount == null ||
        _sharedOrChanged.hasMatch(body) ||
        _sharedAmount.hasMatch(body) ||
        _deniedCharge.hasMatch(body) ||
        SearchPriceWorkpiece.describesAlias(body)) {
      return null;
    }
    final before = body.substring(0, amount.start);
    final after = body.substring(amount.end);
    final start = before.lastIndexOf(_breaks) + 1;
    final charged = before.substring(start);
    final rest = '${before.substring(0, start)} $after';
    if (rest
        .split(_breaks)
        .expand((s) => s.split(_clauses))
        .any(_hasUnboundPrice)) {
      return null;
    }
    final receipt = after
        .split(_breaks)
        .expand((s) => s.split(_clauses))
        .map(_ownerWrittenOnReceipt.firstMatch)
        .nonNulls
        .singleOrNull;
    return requested.matchesTransaction(charged, rest, receipt?[1]);
  }

  bool permits(String body) {
    if (body.length > 16000) return true;
    final operation = _operation;
    final workpiece = _workpieceIdentity;
    if (workpiece != null && body.length <= 1024) {
      if (!_workpieceOnly &&
          workpiece.conflictsWithOnlyVariantIn(body) &&
          !_sharedOrChanged.hasMatch(body) &&
          !_sharedAmount.hasMatch(body) &&
          !_deniedCharge.hasMatch(body) &&
          (_money.hasMatch(body) || _bareTransfer.hasMatch(body))) {
        return false;
      }
      final namedReceipt = _namedReceiptPermits(body, operation);
      if (namedReceipt != null) return namedReceipt;
      if (!_workpieceOnly && workpiece.hasQualifier) {
        final single = _singleCharge(body, workpiece);
        if (single != null) return single;
      }
    }
    final subject = _subject;
    if (subject != null && _onlyDifferentSubjects(body, subject)) return false;
    if (operation != null && body.length <= 1024) {
      switch (_pricedOperations(body, operation)) {
        case _OperationPriceEvidence.otherWork:
          return false;
        case _OperationPriceEvidence.requestedWork:
          return true;
        case _OperationPriceEvidence.unclear:
          break;
      }
    }
    if (_workpieceOnly) return true;
    final attribute = _attribute;
    if (attribute != null &&
        body.length <= 1024 &&
        _differentPricedAttribute(body, attribute)) {
      return false;
    }
    if (_sharedOrChanged.hasMatch(body)) return true;
    var unpricedItem = 0;
    var pricedItem = 0;
    var hasScopedPrice = false;
    var hasLaborCharge = false;
    var onlyOtherReceiptUnits =
        _queryUnit != null && _label.length <= 4 && _receipt.hasMatch(body);
    var count = 0;
    var previousSentence = '';
    for (final sentence in body.split(_breaks)) {
      var previousClause = '';
      var priorClause = '';
      for (final raw in sentence.split(_clauses)) {
        final clause = raw.trim();
        if (clause.isEmpty) continue;
        if (++count > 64) return true;
        final amount = _money.firstMatch(clause);
        final naming = _namesItem(clause);
        if (amount == null) {
          if (_hasUnboundPrice(clause)) {
            return true;
          }
          // A price followed by its product name can span two lines.
          if (naming > 0 &&
              _lineName.hasMatch(clause) &&
              _money.hasMatch(
                previousClause.isEmpty ? previousSentence : previousClause,
              )) {
            return true;
          }
          if (naming > 0 && SearchPriceWorkpiece.describesAlias(clause)) {
            return true;
          }
          if (naming > unpricedItem) unpricedItem = naming;
        } else {
          final owner = clause.substring(0, amount.start).trim();
          hasLaborCharge |= _laborQuery && _labor.hasMatch(clause);
          var scope = naming;
          final replaced = _newPart.firstMatch(owner)?[1];
          if (_pronoun.hasMatch(owner)) {
            final previous = previousClause.isEmpty
                ? previousSentence
                : previousClause;
            if (previous.isEmpty) return true;
            final reference =
                _subject != null &&
                    _subject == _workpiece &&
                    operation != null &&
                    SearchPriceSubject.inText(previous).singleOrNull == _subject
                ? 2
                : _namesItem(previous);
            if (reference > scope) scope = reference;
          } else if (owner.isEmpty ||
              _closing.hasMatch(owner) ||
              replaced != null &&
                  previousClause.contains(replaced) &&
                  (workpiece?.matchesNamedWork(
                        SearchPriceWorkpiece(previousClause, operation),
                      ) ??
                      false) ||
              _unlabeled.hasMatch(owner) ||
              _receiptField.hasMatch(owner) ||
              _actor.hasMatch(owner) ||
              _rate.hasMatch(owner) ||
              _packaging.hasMatch(owner)) {
            // A bare order quantity keeps the item from the preceding clause.
            final context = _purchaseCount.hasMatch(previousClause)
                ? priorClause
                : previousClause;
            if (context.isEmpty ||
                _heading.hasMatch(context) ||
                _namedChoice.hasMatch(context)) {
              return true;
            }
            var reference = _namesItem(context);
            if (owner.isEmpty &&
                _selection.hasMatch(context) &&
                _namesItem(previousSentence) > reference) {
              reference = _namesItem(previousSentence);
            }
            if (reference > scope) scope = reference;
          }
          if (scope > pricedItem) pricedItem = scope;
          onlyOtherReceiptUnits &=
              _simpleOwner.hasMatch(owner) &&
              !_label.split('').any(owner.contains) &&
              _differentUnit(
                _queryUnit,
                _unitPriced.firstMatch(clause.substring(amount.end))?.group(1),
              );
          hasScopedPrice = true;
        }
        priorClause = previousClause;
        previousClause = clause;
      }
      if (previousClause.isNotEmpty) previousSentence = sentence;
    }
    if (!hasScopedPrice || pricedItem > 0 && pricedItem >= unpricedItem) {
      return true;
    }
    return !(unpricedItem > 0 || onlyOtherReceiptUnits) || hasLaborCharge;
  }
}

enum _OperationPriceEvidence { unclear, otherWork, requestedWork }
