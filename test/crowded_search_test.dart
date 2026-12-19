import 'package:flutter_test/flutter_test.dart';
import 'package:nianxia/domain/ports.dart';

import '../integration_test/support/crowded_search.dart';

class _TiedVectors implements Embedder {
  var documents = 0;
  @override
  Future<List<double>> embed(String text, {required bool query}) async {
    if (!query) documents++;
    return [1, 0];
  }
}

void main() {
  test(
    'an exact reference survives when all one thousand vectors tie',
    () async {
      final models = _TiedVectors();
      final metrics = await measureCrowdedSearch(models, 'crowded-v1');
      expect(models.documents, 1000);
      expect(metrics['crowdedSamples'], 20);
      expect(metrics['crowdedMissing'], 0);
      expect(metrics['crowdedKeyword'], 2);
      expect(metrics['crowdedRelated'], 1000);
      expect(metrics['warmCrowdedP95Us'], greaterThan(0));
    },
  );
}
