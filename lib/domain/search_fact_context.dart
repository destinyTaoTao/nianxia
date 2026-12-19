import 'search_price_subject.dart';

/// At the weak end of semantic matches, two different transactions can look
/// alike just because both contain a price. Require a topic clue for long,
/// specific factual questions. Keep short questions and paraphrases eligible.
class SearchFactContext {
  SearchFactContext._(this._characters, this._pairs, this._aliases);

  final Set<String> _characters;
  final Set<String> _pairs;
  final Set<SearchPriceSubject> _aliases;

  // Calibrated on the pinned Chinese BGE search probes. This affects only
  // standard semantic matches, never literal or explicitly related results.
  static const _weakCeiling = .65;
  static final _question = RegExp(
    r'多少|(?<![那这头前好近])几[号元块人份支张颗辆年月]|怎么收费|工钱|什么价|怎么卖',
  );
  static final _filler = RegExp(
    r'多少钱|多少|几个|几点|哪天|哪[个里儿家]|什么|怎么|是不是|有没有|'
    r'记录|时间|当时|实际|现在|那次|上次|最后|一共|总共|师傅|价[格钱]|费用|收费|'
    r'单价|工钱|报价|(?:一|这|那)[个件只次条袋双份盒]|'
    r'[的了这那是我要吗给在把呢也用和收付花买卖钱元块几到一]',
  );
  static final _identifier = RegExp(r'[a-z]{1,8}[-_ ]?[0-9]{1,10}[a-z]?');
  static final _han = RegExp(r'[㐀-鿿]+');

  static SearchFactContext? forQuery(String query, {required bool asksValue}) {
    if (query.length > 160 || !asksValue && !_question.hasMatch(query)) {
      return null;
    }
    final characters = <String>{};
    final pairs = <String>{};
    for (final match in _han.allMatches(query.replaceAll(_filler, ' '))) {
      final word = match[0]!;
      characters.addAll(word.split(''));
      for (var i = 1; i < word.length; i++) {
        pairs.add(word.substring(i - 1, i + 1));
      }
    }
    if (characters.length < 5 || _identifier.hasMatch(query)) return null;
    return SearchFactContext._(
      characters,
      pairs,
      SearchPriceSubject.inText(query),
    );
  }

  bool permits(String body, double score) {
    if (score >= _weakCeiling || body.length > 4096) return true;
    if (_pairs.any(body.contains) ||
        _characters.where(body.contains).take(3).length == 3) {
      return true;
    }
    return _aliases.isNotEmpty &&
        SearchPriceSubject.inText(body).any(_aliases.contains);
  }
}
