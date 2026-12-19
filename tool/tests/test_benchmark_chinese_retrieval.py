from copy import deepcopy
import unittest

from tool import benchmark_chinese_retrieval as retrieval


def findings(docids=(), approximate=False):
    return dict(total=len(docids), elapsedUs=100, approximate=approximate,
                hits=[dict(docid=docid, kind='semantic') for docid in docids])


class RetrievalBenchmarkTest(unittest.TestCase):
    def setUp(self):
        cases = [dict(qid=f'{subset}-{i}', subset=subset,
                      judgments={'relevant': 1, 'negative': 0} if subset == 'relevant'
                      else {'unjudged-for-others': 0})
                 for subset, (_, size) in retrieval.SIZES.items() for i in range(size)]
        self.manifest = dict(revision=retrieval.REVISION, sourceSha256=retrieval.FILES,
                             cases=cases, documents={'relevant': '', 'negative': '',
                                                     'unjudged-for-others': ''})
        self.run = dict(
            judgedPools=[dict(qid=c['qid'], keyword=findings(), bge=findings()) for c in cases],
            sharedLibrary=[dict(qid=c['qid'], keyword=findings(), bge=findings(approximate=True))
                           for c in cases if c['subset'] == 'relevant'],
        )

    def test_known_hits_and_unjudged_mixed_library_results_are_distinct(self):
        self.run['judgedPools'][0]['bge'] = findings(['negative', 'relevant'])
        self.run['judgedPools'][-1]['bge'] = findings(['unjudged-for-others'])
        self.run['sharedLibrary'][0]['bge'] = findings(['unjudged-for-others'], approximate=True)
        report = retrieval.score(self.manifest, self.run)
        pools = report['judgedPools']['aggregates']['bge']
        self.assertEqual(pools['knownHitsAt1'], 0)
        self.assertEqual(pools['knownHitsAt3'], 1)
        self.assertEqual(pools['nonRelevantQueriesWithResults'], 1)
        shared = report['sharedLibrary']['aggregates']['bge']
        self.assertEqual(shared['queriesWithUnjudgedTop3'], 1)
        self.assertEqual(shared['knownHitsAt3'], 0)
        self.assertEqual(shared['nonRelevantQueries'], 0)
        self.assertNotIn('judgments', report['judgedPools']['samples'][0])
        self.assertEqual(report['judgedPools']['samples'][0]['bge']['hits'][0]['humanGrade'], 0)
        self.assertIsNone(report['sharedLibrary']['samples'][0]['bge']['hits'][0]['humanGrade'])

    def test_missing_and_escaped_pool_records_cannot_produce_score(self):
        missing = deepcopy(self.run)
        missing['judgedPools'].pop()
        with self.assertRaises(ValueError):
            retrieval.score(self.manifest, missing)
        self.run['judgedPools'][0]['bge'] = findings(['unjudged-for-others'])
        with self.assertRaises(ValueError):
            retrieval.score(self.manifest, self.run)

    def test_cutoff_diagnostic_checks_real_order_before_counterfactuals(self):
        row = dict(qid='one', subset='relevant', judgments={'relevant': 1, 'negative': 0},
                   keyword=findings(), bge=findings(['negative']))
        scores = {'one': {'negative': 0.7, 'relevant': 0.5}}
        diagnostics = retrieval.diagnose_cosines([row], scores)
        self.assertEqual(diagnostics[0]['knownHitsAt3'], 1)
        self.assertEqual(diagnostics[1]['knownHitsAt3'], 0)
        row['bge'] = findings(['relevant'])
        with self.assertRaises(ValueError):
            retrieval.diagnose_cosines([row], scores)


if __name__ == '__main__':
    unittest.main()
