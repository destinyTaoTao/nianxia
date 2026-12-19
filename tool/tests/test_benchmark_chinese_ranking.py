from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

from tool import benchmark_chinese_ranking as ranking


class ChineseRankingExperimentTest(unittest.TestCase):
    def test_bigrams_skip_punctuation_and_keep_technology_tokens(self):
        self.assertEqual(ranking.tokens('录音，查找 ＢＧＥ １２ 储'),
                         ['录音', '查找', 'bge', '12', '储'])
        scores, coverage = ranking.lexical('录音 BGE', {'match': 'BGE 录音', 'other': '查找'})
        self.assertGreater(scores['match'], 0)
        self.assertEqual(coverage, {'match': 1.0, 'other': 0.0})

    def test_fusion_and_gate_preserve_distinct_relevance_and_abstention(self):
        case = dict(qid='x', subset='relevant', judgments={'b': 1, 'a': 0},
                    prompt={'a': .8, 'b': .7}, lexical={'a': 0, 'b': 4},
                    coverage={'a': 0, 'b': 1})
        rule = ('fusion', 'prompt', .5)
        ranks = ranking.order(case, rule)
        self.assertEqual(ranks, ['b', 'a'])
        self.assertEqual(ranking.gated(case, rule, ranks, (.6, .15)), ['b'])
        summary, _ = ranking.evaluate([case], [ranks])
        self.assertEqual(summary['knownHitsAt1'], 1)
        self.assertEqual(summary['knownHitsAt3'], 1)

    def test_test_labels_cannot_select_the_ranking_rule(self):
        with tempfile.TemporaryDirectory() as t:
            output = Path(t) / 'selection.json'
            with patch.object(ranking, 'load_features', return_value=({'split': 'test'}, {}, [])):
                with self.assertRaisesRegex(ValueError, 'development'):
                    ranking.freeze(Path(t), output)
            self.assertFalse(output.exists())


if __name__ == '__main__':
    unittest.main()
