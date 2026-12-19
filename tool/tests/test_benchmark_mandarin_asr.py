from copy import deepcopy
import unittest

from tool import benchmark_mandarin_asr as asr


class MandarinAsrBenchmarkTest(unittest.TestCase):
    def setUp(self):
        self.manifest = dict(dataset=asr.DATASET, mirrorRevision=asr.REVISION,
                             config=asr.CONFIG, split='test', splitRows=asr.ROWS,
                             samples=[dict(row=i, file=f'{i}.wav', speaker='S0000',
                                           frames=16000, wavSha256=str(i), reference='数 据。')
                                      for i in asr.sample_rows()])
        self.run = dict(executionDate='2026-11-28T00:00:00Z', platform='fixture',
                        model='fixture', modelFiles={}, sherpaLibrarySha256='fixture',
                        sampledProcessBaselineRss=1, sampledProcessPeakRss=2,
                        dartHttpAttemptsInProbe=0,
                        samples=[dict(row=i, wavSha256=str(i), text='数据！', elapsedUs=1000000)
                                 for i in asr.sample_rows()])

    def test_micro_cer_charges_for_missing_and_wrong_characters(self):
        self.run['samples'][0]['text'] = '数剧'
        self.run['samples'][1]['text'] = '  ？'
        report = asr.score(self.manifest, self.run)
        self.assertEqual(report['referenceChars'], 120)
        self.assertEqual(report['characterEdits'], 3)
        self.assertEqual(report['cer'], 3 / 120)
        self.assertEqual(report['exactNormalized'], 58)
        self.assertEqual(report['emptyNormalized'], 1)
        self.assertEqual(report['realTimeFactor'], 1.0)
        self.assertFalse(any('reference' in s or 'text' in s for s in report['samples']))

    def test_duplicate_missing_and_replaced_wavs_do_not_produce_a_score(self):
        duplicate = deepcopy(self.run)
        duplicate['samples'][1] = duplicate['samples'][0]
        with self.assertRaises(ValueError):
            asr.score(self.manifest, duplicate)
        missing = deepcopy(self.run)
        missing['samples'].pop()
        with self.assertRaises(ValueError):
            asr.score(self.manifest, missing)
        self.run['samples'][0]['wavSha256'] = 'wrong'
        with self.assertRaises(ValueError):
            asr.score(self.manifest, self.run)

    def test_normalization_keeps_digits_and_negation_and_scores_insertions(self):
        self.assertEqual(asr.normalize('不！用 ＡＩ １２３。'), '不用ai123')
        self.assertEqual(asr.edit_distance('不用', '现在不用'), 2)
        self.assertEqual(asr.edit_distance('不用', '用'), 1)


if __name__ == '__main__':
    unittest.main()
