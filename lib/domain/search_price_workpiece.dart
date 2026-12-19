import 'search_price_attribute.dart';

typedef _ModelIdentity = ({String code, String? variant});

/// Compares identifying details in a work description and a priced clause.
/// A missing detail alone cannot distinguish two objects.
class SearchPriceWorkpiece {
  SearchPriceWorkpiece(String description, SearchPriceAttribute? operation)
    : _name = _nameOf(description, operation),
      _description = _normalize(description),
      _model = _modelsIn(description).singleOrNull,
      _color = _only(_colorWord, description),
      _side = _only(_sideWord, description);

  final String _name;
  final String _description;
  final _ModelIdentity? _model;
  final String? _color;
  final String? _side;

  static final _modelCode = RegExp(
    r'(?<![a-z0-9-])([a-z]{1,8}[ -]?[0-9]{1,8}|(?<=型号|机型)\s*[0-9]{2,8})'
    r'(?:[ -]*(pro[ -]*max|pro|plus|max|ultra|mini|lite|air|se|neo|basic|standard|compact|'
    r'mk[ -]?[234]|iii|ii|iv|[a-z][0-9]{0,2}|[二三四]代|旗舰版|标准版|轻量版))?(?![a-z0-9-])',
  );
  static final _modelSeparation = RegExp(r'[-\s]+');
  static const _modelVariantAliases = {
    'mk2': 'ii',
    'mk3': 'iii',
    'mk4': 'iv',
    '二代': 'ii',
    '三代': 'iii',
    '四代': 'iv',
  };
  static final _colorWord = RegExp(
    r'(?:深|浅|淡|米|藏|墨|苔|雪|枣|酒|天|靛|湖|海|鹅|漆|宝|雾|橄榄|姜|亮|哑)([红蓝绿黄白紫黑灰粉橙青褐棕])'
    r'|([红蓝绿黄白紫黑灰粉橙青褐棕银])(?:色|(?=车座|车身|机身|轮子|伞|衣|裙|布|门|包|箱|杯|碟|碗|披肩|机))',
  );
  static final _sideWord = RegExp(
    r'(?<![从往靠移向放搬])([左右][前后]|[左右](?=手边|边|侧|手|耳))',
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
    r'又叫|也叫|也称|简称|俗称|别名|同一[个件只台架扇条对]|就是那[个件只台架扇条对]',
  );
  static final _partOfObject = RegExp(
    r'^([㐀-鿿]{2,14})的(?:锁胆|锁芯|把手|拉手|扶手|齿轮|轮胎|挂钩|镜片|灯罩|盖子|轴封|油封)',
  );
  static final _plainShortName = RegExp(r'^[㐀-鿿]{3,6}$');

  static String? _only(RegExp pattern, String text) {
    final values = {
      for (final match in pattern.allMatches(text))
        match.group(1) ?? match.group(2)!,
    };
    return values.length == 1 ? values.single : null;
  }

  static Set<_ModelIdentity> _modelsIn(String text) => {
    for (final match in _modelCode.allMatches(text.toLowerCase()))
      (
        code: match[1]!.replaceAll(_modelSeparation, ''),
        variant: _normalizedVariant(match[2]),
      ),
  };

  static String? _normalizedVariant(String? label) {
    final text = label?.replaceAll(_modelSeparation, '');
    return _modelVariantAliases[text] ?? text;
  }

  static bool _sameModel(_ModelIdentity own, _ModelIdentity other) =>
      own.code == other.code &&
      (own.variant == null ||
          other.variant == null ||
          own.variant == other.variant);

  static String? modelAtStart(String label) =>
      _modelCode.matchAsPrefix(label.toLowerCase())?[0];

  bool conflictsWithOnlyVariantIn(String body) {
    final requested = _model;
    if (requested == null || requested.variant == null) return false;
    final named = _modelsIn(body).singleOrNull;
    return named != null &&
        named.code == requested.code &&
        named.variant != null &&
        !_sameModel(requested, named);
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

  static String _normalize(String text) => text
      .toLowerCase()
      .replaceAll('银手镯', '银镯')
      .replaceAll('排风扇', '换气扇')
      .replaceAll('排气扇', '换气扇')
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
      return !_sameModel(ownModel, billedModel) &&
          (billedName >= 2 ||
              otherWork.any(
                (other) =>
                    other._model != null && _sameModel(ownModel, other._model),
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
      : _sameModel(_model, other._model);

  int receiptMatchStrength(
    String label,
    SearchPriceAttribute? operation, {
    required bool modelNumber,
  }) {
    if (modelNumber) {
      final named = _modelsIn(label).singleOrNull;
      if (named != null && _model != null) {
        return _sameModel(named, _model) ? 12 : 0;
      }
      final digits = _modelDigits.stringMatch(_model?.code ?? '');
      return digits == label.toLowerCase() ? 12 : 0;
    }
    final named = SearchPriceWorkpiece(label, operation);
    final name = named._name.trim();
    if (name.isEmpty) return 0;
    if (named._model != null) {
      return _model != null && _sameModel(_model, named._model) ? 12 : 0;
    }
    if (_color != null && named._color != null && _color != named._color ||
        _conflictingSide(named)) {
      return 0;
    }
    if (_description.contains(name)) return 10;
    final describedObject = _partOfObject.firstMatch(label)?.group(1);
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
      return _sameModel(_model, other._model) ? 10 : 0;
    }
    if (_color != null && other._color != null && _color != other._color ||
        _conflictingSide(other)) {
      return 0;
    }
    final common = _sharedName(other);
    if (common < 2) return 0;
    if (_side != null && _side == other._side) return common + 3;
    if (_color != null && _color == other._color) return common + 2;
    return allowShortName || common >= 3 ? common : 0;
  }
}
