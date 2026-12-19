import hashlib
import io
import unittest
from unittest.mock import patch
from urllib.error import URLError

from tool import benchmark_chinese_reranker as rerank
from tool import benchmark_chinese_retrieval as baseline


class ChineseRerankerBenchmarkTest(unittest.TestCase):
    def test_shortlist_uses_bge_order_and_preserves_pool_boundaries(self):
        ids = [str(i) for i in range(10)]
        case = dict(qid='q', judgments={i: 0 for i in ids})
        product = dict(poolCosines={'q': {i: int(i) / 10 for i in ids}})
        self.assertEqual(rerank.candidate_ids(case, product, 'all'), ids)
        self.assertEqual(rerank.candidate_ids(case, product, 'top6'), list(reversed(ids[4:])))
        product['poolCosines']['q'].pop('0')
        with self.assertRaisesRegex(ValueError, 'Incomplete'):
            rerank.candidate_ids(case, product, 'top6')

    def test_logit_grid_can_keep_an_answer_and_reject_an_unrelated_pool(self):
        cases = [dict(qid='yes', subset='relevant', judgments={'a': 1, 'b': 0}),
                 dict(qid='no', subset='non_relevant', judgments={'c': 0})]
        batches = [{'a': 0.3, 'b': -2.0}, {'c': -1.7}]
        chosen, grid = rerank.select(cases, batches)
        self.assertEqual(len(grid), 21)
        self.assertEqual(chosen['summary']['knownHitsAt3'], 1)
        self.assertEqual(chosen['summary']['nonRelevantQueriesEmpty'], 1)
        self.assertEqual(rerank.rank_logits(batches, chosen['cutoff']), [['a'], []])

    def test_public_download_retries_transient_error_and_still_verifies_bytes(self):
        checksums = {'sample.tsv': hashlib.sha256(b'fixed').hexdigest()}
        with patch.object(baseline.urllib.request, 'urlopen',
                          side_effect=[URLError('temporary'), io.BytesIO(b'fixed')]) as get:
            with patch.object(baseline.time, 'sleep') as delay:
                self.assertEqual(baseline.read_public('sample.tsv', checksums=checksums), b'fixed')
            self.assertEqual(get.call_count, 2)
            delay.assert_called_once_with(1)
        with patch.object(baseline.urllib.request, 'urlopen', return_value=io.BytesIO(b'changed')):
            with self.assertRaisesRegex(ValueError, 'fixed digest'):
                baseline.read_public('sample.tsv', checksums=checksums)


if __name__ == '__main__':
    unittest.main()
