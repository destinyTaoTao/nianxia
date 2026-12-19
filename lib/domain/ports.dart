import 'search_page.dart';

abstract interface class Transcriber {
  Future<String> transcribe(String path);
}

abstract interface class Embedder {
  /// Return a finite, nonzero vector of at most 4096 dimensions. Within a model
  /// generation, query and document vectors must share dimensions and space.
  /// The notebook normalizes magnitude before cosine comparison.
  Future<List<double>> embed(String text, {required bool query});
}

/// Optional query support for adapters that can drop obsolete inference work.
abstract interface class CancellableQueryEmbedder implements Embedder {
  Future<List<double>> embedQuery(
    String text, {
    required SearchCancellation cancellation,
  });
}

/// An alternate encoding in the same model space, used to confirm an empty
/// standard search. Implementations must keep model and dimension unchanged.
abstract interface class UnpromptedQueryEmbedder implements Embedder {
  Future<List<double>> embedUnpromptedQuery(
    String text, {
    SearchCancellation? cancellation,
  });
}

abstract interface class Organizer {
  Future<Map<String, dynamic>> organize(String text);
}
