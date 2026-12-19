import 'search_identity.dart';
import 'search_price_attribute.dart';

/// Compares identifying details in a work description and a priced clause.
/// A missing detail alone cannot distinguish two objects.
class SearchPriceWorkpiece {
  SearchPriceWorkpiece(String description, SearchPriceAttribute? operation)
    : _name = _nameOf(description, operation),
      _description = _normalize(description),
      _model = SearchIdentity.modelsIn(description).singleOrNull,
      _color = _only(_colorWord, description),
      _side = _only(_sideWord, description),
      _end = _only(_endWord, description),
      _floor = _only(_floorWord, description);

  final String _name;
  final String _description;
  final SearchModelLabel? _model;
  final String? _color;
  final String? _side;
  final String? _end;
  final String? _floor;

  static final _colorWord = RegExp(
    r'(?:深|浅|淡|米|藏|墨|苔|雪|枣|酒|天|靛|湖|海|鹅|漆|宝|雾|橄榄|姜|亮|哑)([红蓝绿黄白紫黑灰粉橙青褐棕])'
    r'|([红蓝绿黄白紫黑灰粉橙青褐棕银])(?:色|(?=车座|车身|机身|轮子|伞|衣|裙|布|门|包|箱|杯|碟|碗|披肩|机))',
  );
  static final _sideWord = RegExp(
    r'(?<![从往靠移向放搬])([左右][前后]|[左右](?=手边|边|侧|手|耳))',
  );
  static final _endWord = RegExp(r'([前后])(?=轮|胎|刹|座|门|轴|排座)');
  static final _floorWord = RegExp(
    r'(?<![到去上在从搬])([一二三四五六七八九十0-9]{1,3})楼(?!梯|层数)',
  );
  static final _jointOrIncidental = RegExp(r'一起|都做|一块儿|备选|顺带试');
  static final _variantOnReceipt = RegExp(
    r'^[\s「‘“]*(pro[ -]*max|[a-z]{2,8}[0-9]{0,2}|v[0-9]{1,2})(?![a-z0-9])',
  );
  static final _introducer = RegExp(
    r'(?:给|替|帮)(?:我|他|她)?|(?<![那这一两每])把(?!手|柄)',
  );
  static final _boilerplate = RegExp(
    r'(?:完工单|明细单|工单|账单|小票|收据|票据)(?:上|写|记|列|有)?'
    r'|(?:[这那该]一?(?:栏|项|道|笔|个|件|只|台|扇|根|把|架|款|条|单))'
    r'|票上|人工|工费|工钱|实付|实收|后来|先后|又把|也把|[一下了的要收付和与跟]',
  );
  static final _hanWord = RegExp(r'[㐀-鿿]{2,}');
  static final _explicitAlias = RegExp(
    r'又叫|也叫|也称|简称|俗称|别名|管.{1,18}叫|同一[个件只台架扇条对]|就是那[个件只台架扇条对]',
  );
  static final _partOfObject = RegExp(
    r'^([㐀-鿿]{2,14})的(?:锁胆|锁芯|把手|拉手|扶手|齿轮|轮胎|挂钩|镜片|灯罩|盖子|轴封|油封|抽屉|电源线|充电线|接头|(?:管节)?软木|电池|屏幕|排水管)',
  );
  static String? partOwner(String label) => _partOfObject.firstMatch(label)?[1];

  static final _plainShortName = RegExp(r'^[㐀-鿿]{3,6}$');

  static String? _only(RegExp pattern, String text) {
    final values = {
      for (final match in pattern.allMatches(text))
        match.group(1) ?? match.group(2)!,
    };
    return values.length == 1 ? values.single : null;
  }

  static String? modelAtStart(String label) =>
      SearchIdentity.modelAtStart(label);

  bool conflictsWithOnlyVariantIn(String body) =>
      SearchIdentity.conflictingVariants(_model, body);

  bool get hasQualifier =>
      _model != null ||
      _side != null ||
      _color != null ||
      _end != null ||
      _floor != null;

  // A single charge can distinguish two explicitly labelled items even if the
  // other item was only tried on, or the work itself is described differently.
  // Missing qualifiers do not make a conflict.
  bool? matchesTransaction(String charged, String elsewhere, String? receipt) {
    final model = _model;
    if (model != null) {
      final variant = receipt == null
          ? null
          : _variantOnReceipt.firstMatch(receipt.toLowerCase())?[1];
      if (variant != null && model.variant != null) {
        final variants = {
          for (final item in SearchIdentity.modelsIn(elsewhere))
            if (item.code == model.code) item.variant,
        };
        final billed = SearchIdentity.normalizedVariant(variant);
        if (variants.contains(billed) && variants.contains(model.variant)) {
          return model.variant == billed;
        }
      }
      final models = SearchIdentity.modelsIn(charged);
      if (models.length > 1 &&
          models.any((item) => SearchIdentity.sameModel(model, item)) &&
          _jointOrIncidental.hasMatch(charged)) {
        return true;
      }
      final billed = models.singleOrNull;
      if (billed != null &&
          !SearchIdentity.sameModel(model, billed) &&
          SearchIdentity.modelsIn(elsewhere)
              .any((item) => SearchIdentity.sameModel(model, item))) {
        return false;
      }
    }
    for (final (requested, pattern) in [
      (_side, _sideWord),
      (_color, _colorWord),
      (_end, _endWord),
      (_floor, _floorWord),
    ]) {
      if (requested == null) continue;
      final paid = _only(pattern, charged);
      final other = _only(pattern, elsewhere);
      if (paid == null || other == null) continue;
      if (pattern == _floorWord &&
          (int.tryParse(paid) == null) != (int.tryParse(requested) == null)) {
        continue;
      }
      final side = pattern == _sideWord;
      if (side
          ? paid[0] != requested[0] && other[0] == requested[0]
          : paid != requested && other == requested) {
        return false;
      }
    }
    return null;
  }

  static String _nameOf(String text, SearchPriceAttribute? operation) {
    // A receipt sometimes starts with a shop name or a reporting verb.
    final first = _introducer.firstMatch(text);
    final prefix = first != null && first.end <= 16 ? first.end : 0;
    final work = text.substring(prefix);
    return _normalize(
      (operation?.withoutOperation(work) ?? work).replaceAll(_boilerplate, ' '),
    );
  }

  static final _inkjet = RegExp(r'彩喷(?!纸|绘|涂|漆|墨|打印)');

  static String _normalize(String text) => text
      .toLowerCase()
      .replaceAll('银手镯', '银镯')
      .replaceAll('排风扇', '换气扇')
      .replaceAll('排气扇', '换气扇')
      .replaceAll('抽湿机', '除湿机')
      .replaceAll('除湿器', '除湿机')
      .replaceAll('冷气机', '空调')
      .replaceAll('墨镜', '太阳镜')
      .replaceAll('老花眼镜', '老花镜')
      .replaceAll('单簧管', '黑管')
      .replaceAll('笔电', '笔记本')
      .replaceAll('台式电脑', '台式机')
      .replaceAll('扫描器', '扫描仪')
      .replaceAll(_inkjet, '喷墨打印机')
      .replaceAll('坐垫', '车座')
      .replaceAll('柜子', '柜')
      .replaceAll('花园', '院子')
      .replaceAll('院里', '院子');

  static bool describesAlias(String text) => _explicitAlias.hasMatch(text);

  int _sharedName(SearchPriceWorkpiece other) {
    var longest = 0;
    for (final match in _hanWord.allMatches(_name)) {
      final name = match[0]!;
      for (var start = 0; start < name.length - longest; start++) {
        final end = (start + 8).clamp(0, name.length);
        for (
          var stop = end;
          stop > start + longest && stop >= start + 2;
          stop--
        ) {
          if (other._name.contains(name.substring(start, stop))) {
            longest = stop - start;
            break;
          }
        }
      }
    }
    return longest;
  }

  bool differsFrom(
    SearchPriceWorkpiece billed,
    Iterable<SearchPriceWorkpiece> otherWork,
  ) {
    final billedName = _sharedName(billed);
    // An explicit model code can distinguish two otherwise identical items.
    final ownModel = _model;
    final billedModel = billed._model;
    if (ownModel != null && billedModel != null) {
      return !SearchIdentity.sameModel(ownModel, billedModel) &&
          (billedName >= 2 ||
              otherWork.any(
                (other) =>
                    other._model != null &&
                    SearchIdentity.sameModel(ownModel, other._model),
              ));
    }
    final differentColor =
        _color != null && billed._color != null && _color != billed._color;
    final differentSide = _conflictingSide(billed);
    return otherWork.any((other) {
      final named = _sharedName(other);
      if (differentColor && _color == other._color ||
          differentSide && _side == other._side && named >= 2) {
        return true;
      }
      return billedName < 2 && named >= 3;
    });
  }

  bool matchesNamedWork(SearchPriceWorkpiece other) =>
      _model == null || other._model == null
      ? _sharedName(other) >= 3
      : SearchIdentity.sameModel(_model, other._model);

  static final _multipleTotal = RegExp(
    r'(?:两|俩|三|几|[2-9])[只台件把样张个本套架部扇份].{0,16}(?:一共|合计|总共|总计|总价)',
  );
  bool get asksForGroupTotal => _multipleTotal.hasMatch(_description);

  bool usesSharedNoun(String label) {
    final remainder = _name
        .replaceAll(_colorWord, '')
        .replaceAll(_sideWord, '')
        .trim();
    if (_hanWord.hasMatch(remainder)) return false;
    return _color != null && !_colorWord.hasMatch(label) ||
        _side != null && !_sideWord.hasMatch(label);
  }

  int receiptMatchStrength(
    String label,
    SearchPriceAttribute? operation, {
    required bool modelNumber,
  }) {
    if (modelNumber) {
      final named = SearchIdentity.modelsIn(label).singleOrNull;
      if (named != null && _model != null) {
        return SearchIdentity.sameModel(named, _model) ? 12 : 0;
      }
      final digits = _modelDigits.stringMatch(_model?.code ?? '');
      return digits == label.toLowerCase() ? 12 : 0;
    }
    final named = SearchPriceWorkpiece(label, operation);
    final name = named._name.trim();
    if (name.isEmpty) return 0;
    if (named._model != null) {
      return _model != null && SearchIdentity.sameModel(_model, named._model)
          ? 12
          : 0;
    }
    if (_color != null && named._color != null && _color != named._color ||
        _conflictingSide(named)) {
      return 0;
    }
    if (_description.contains(name)) return 10;
    final describedObject = partOwner(label);
    if (describedObject != null &&
        _description.contains(_normalize(describedObject))) {
      return 9;
    }
    final common = _sharedName(named);
    if (named._color != null &&
        _color == named._color &&
        (common >= 2 || name.length <= 3)) {
      return 8;
    }
    if (named._side != null && _side == named._side && name.length <= 3) {
      return 8;
    }
    if (_plainShortName.hasMatch(name) && _containsShortName(name)) return 7;
    return common >= 2 ? common.clamp(2, 6) : 0;
  }

  bool _containsShortName(String name) {
    // A ticket can omit a few characters from a longer item name.
    for (final part in _hanWord.allMatches(_name)) {
      final text = part[0]!;
      for (var start = 0; start < text.length; start++) {
        if (text[start] != name[0]) continue;
        final end = (start + name.length + 3).clamp(0, text.length);
        var found = 1;
        for (var i = start + 1; i < end; i++) {
          if (text[i] == name[found] && ++found == name.length) return true;
        }
      }
    }
    return false;
  }

  static final _modelDigits = RegExp(r'[0-9]+$');

  bool _conflictingSide(SearchPriceWorkpiece other) {
    final own = _side;
    final theirs = other._side;
    return own != null &&
        theirs != null &&
        (own[0] != theirs[0] ||
            own.length == 2 && theirs.length == 2 && own != theirs);
  }

  int matchStrength(SearchPriceWorkpiece other, {bool allowShortName = false}) {
    if (_model != null && other._model != null) {
      return SearchIdentity.sameModel(_model, other._model) ? 10 : 0;
    }
    if (_color != null && other._color != null && _color != other._color ||
        _conflictingSide(other)) {
      return 0;
    }
    final common = _sharedName(other);
    if (common < 2) {
      if (allowShortName &&
          (_color != null && _color == other._color ||
              _side != null && _side == other._side)) {
        return 1;
      }
      return 0;
    }
    if (_side != null && _side == other._side) return common + 3;
    if (_color != null && _color == other._color) return common + 2;
    return allowShortName || common >= 3 ? common : 0;
  }
}
