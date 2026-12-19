import 'search_text.dart';

typedef SearchModelLabel = ({String code, String? variant});

/// Titles and variants can disambiguate two close semantic matches.
/// Missing or ambiguous identifiers are not evidence of a conflict.
class SearchIdentity {
  const SearchIdentity._(this._code, this._title);
  final SearchModelLabel? _code;
  final String? _title;

  static final _modelCode = RegExp(
    r'(?<![a-z0-9-])([a-z]{1,8}[ -]?[0-9]{1,8}|(?<=型号|机型)\s*[0-9]{2,8})'
    r'(?:[ -]*(pro[ -]*max|pro|plus|max|ultra|mini|lite|air|se|neo|basic|standard|compact|'
    r'mk[ -]?(?:[234]|iii|ii|iv)|iii|ii|iv|[a-z][0-9]{0,2}|[二三四]代|旗舰版|标准版|轻量版|'
    r'[0-9]{1,4}(?=\s*号)))?(?![a-z0-9-])',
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
  static Set<SearchModelLabel> modelsIn(String text) => {
    for (final match in _modelCode.allMatches(foldSearchText(text)))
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
  static String _clean(String text) => text.replaceAll(_punctuation, '');

  static SearchIdentity? forQuery(String query) {
    if (query.length > 256 || _comparison.hasMatch(query)) return null;
    final code = modelsIn(query).singleOrNull;
    final title = _titlePattern.allMatches(query).singleOrNull?[1];
    if (code?.variant == null && title == null) return null;
    return SearchIdentity._(
      code,
      title == null ? null : _clean(foldSearchText(title)),
    );
  }

  static bool conflictingVariants(SearchModelLabel? requested, String text) {
    if (requested == null || requested.variant == null) return false;
    final named = modelsIn(text).singleOrNull;
    return named != null &&
        named.code == requested.code &&
        named.variant != null &&
        !sameModel(requested, named);
  }

  bool permits(String body) {
    if (body.length > 4096 || _comparison.hasMatch(body)) return true;
    if (conflictingVariants(_code, body)) return false;
    final title = _title;
    if (title == null || !body.contains('《')) return true;
    final folded = foldSearchText(body);
    final other = _titlePattern.allMatches(folded).singleOrNull?[1];
    if (other == null || _clean(folded).contains(title)) return true;
    // A shortened title is not an explicit contradiction.
    return title.contains(_clean(other));
  }
}
