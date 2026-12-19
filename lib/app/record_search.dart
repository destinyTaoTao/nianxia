import '../data/storage.dart';
import '../data/record_search_store.dart';
import '../domain/ports.dart';
import '../domain/record.dart';
import '../domain/semantic_vector.dart';
import '../domain/search_page.dart';

import 'dart:async';

import 'package:uuid/uuid.dart';

/// Inference stays at the adapter seam; all scanning and ranking execute beside
/// the database in its owning isolate.
class RecordSearch {
  RecordSearch(this.repository, {required this.isClosed});
  static const _maxConfirmationQueryUnits = 500;
  final Storage repository;
  final bool Function() isClosed;
  static String normalize(String text) => RecordSearchStore.normalize(text);
  Future<SearchPage> searchPage(
    SearchQuery query, {
    SearchCursor? after,
    Embedder? embedder,
    SearchCancellation? cancellation,
    int limit = 40,
  }) async {
    cancellation?.throwIfRequested();
    if (isClosed() || normalize(query.text).isEmpty) return SearchPage([]);
    final useSemantic =
        query.matchMode != SearchMatchMode.keyword && embedder != null;
    List<double>? vector;
    String? fallback, model;
    if (after == null) {
      model = await repository.indexModelVersion;
      cancellation?.throwIfRequested();
      if (isClosed()) return SearchPage([]);
      if (useSemantic) {
        try {
          vector = unitVector(
            await _embedQuery(embedder, query.text, cancellation),
          );
        } catch (_) {
          cancellation?.throwIfRequested();
          fallback = '语义查找暂不可用，已使用关键词查找。';
        }
      }
    }
    cancellation?.throwIfRequested();
    if (isClosed()) return SearchPage([]);
    final requestId = after?.queryId ?? const Uuid().v4();
    final canConfirm =
        after == null &&
        vector != null &&
        query.text.length <= _maxConfirmationQueryUnits &&
        query.matchMode == SearchMatchMode.standard &&
        embedder is UnpromptedQueryEmbedder;
    final pending = repository.searchPage(
      query,
      requestId: requestId,
      after: after,
      vector: vector,
      model: model,
      fallback: fallback,
      semanticRequested: useSemantic,
      limit: limit,
      collectConfirmation: canConfirm,
    );
    final detach = cancellation?.listen(
      () => unawaited(
        repository.cancelSearch(requestId).catchError((Object _) {}),
      ),
    );
    try {
      final result = await pending;
      cancellation?.throwIfRequested();
      if (canConfirm && result.canConfirmEmpty && !isClosed()) {
        try {
          final alternate = unitVector(
            await _withCancellation(
              () => embedder.embedUnpromptedQuery(
                query.text,
                cancellation: cancellation,
              ),
              cancellation,
            ),
          );
          cancellation?.throwIfRequested();
          if (isClosed()) return SearchPage([]);
          if (alternate.length == vector.length) {
            final confirmed = await repository.searchPage(
              query,
              requestId: requestId,
              vector: alternate,
              confirmEmpty: true,
              limit: limit,
            );
            cancellation?.throwIfRequested();
            return isClosed() ? SearchPage([]) : confirmed;
          }
        } catch (_) {
          cancellation?.throwIfRequested();
          // The standard result is usable even if the optional check fails.
        }
      }
      return isClosed() ? SearchPage([]) : result;
    } finally {
      detach?.call();
    }
  }

  static Future<List<double>> _embedQuery(
    Embedder embedder,
    String text,
    SearchCancellation? cancellation,
  ) => _withCancellation(
    () => cancellation != null && embedder is CancellableQueryEmbedder
        ? embedder.embedQuery(text, cancellation: cancellation)
        : embedder.embed(text, query: true),
    cancellation,
  );

  static Future<List<double>> _withCancellation(
    Future<List<double>> Function() run,
    SearchCancellation? cancellation,
  ) async {
    if (cancellation == null) return run();
    final cancelled = Completer<List<double>>();
    final detach = cancellation.listen(
      () => cancelled.completeError(SearchCancellation.error),
    );
    try {
      return await Future.any([cancelled.future, Future.sync(run)]);
    } finally {
      detach();
    }
  }

  Future<SearchResults> search(
    String query, {
    DateTime? from,
    DateTime? to,
    Embedder? embedder,
  }) async {
    final q = normalize(query);
    if (q.isEmpty || isClosed()) return SearchResults([]);
    final model = await repository.indexModelVersion;
    List<double>? vector;
    String? fallback;
    if (embedder != null) {
      try {
        vector = unitVector(await embedder.embed(query, query: true));
      } catch (_) {
        fallback = '语义查找暂不可用，已使用关键词查找。';
      }
    }
    if (isClosed()) return SearchResults([]);
    return repository.search(
      q,
      from: from,
      to: to,
      vector: vector,
      model: model,
      fallback: fallback,
      semanticRequested: embedder != null,
    );
  }
}
