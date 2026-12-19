"""Replay raw scores to isolate batch-shape effects from ranking changes."""
import argparse
import json
import math
from pathlib import Path

from tool import benchmark_chinese_ranking as ranking
from tool.benchmark_chinese_reranker import measure
from tool.benchmark_chinese_retrieval import write_json


def scores(batch):
    ids, values = batch['ids'], batch['logits']
    if len(ids) != 6 or len(set(ids)) != 6 or len(values) != 6 or not all(map(math.isfinite, values)):
        raise ValueError('Expected one finite score for each of six candidates')
    return dict(zip(ids, values))


def audit(holdout, work, output):
    selection = json.loads((work / 'selection.json').read_bytes())
    current = json.loads((work / 'comparison.json').read_bytes())
    raw = json.loads((work / 'reranker.json').read_bytes())
    manifest, product, previous, _, _ = measure(holdout)
    cases = manifest['cases']
    if (current['manifestSha256'] != product['manifestSha256'] or
            current['selectionSha256'] != ranking.digest((work / 'selection.json').read_bytes()) or
            current['benchmarkSha256'] != raw['packedSha256'] or
            [case['qid'] for case in cases] != [row['qid'] for row in raw['queries']]):
        raise ValueError('Raw scores do not match the measured holdout')

    baseline, bucketed = [], []
    differences = []
    faster_queries = 0
    for row in raw['queries']:
        groups = row['batches']
        normal = scores(groups['singleBatch'])
        split = scores(groups['lengthBuckets'])
        if scores(groups['baseline']) != normal or normal.keys() != split.keys():
            raise ValueError('Batch-shape comparison requires identical candidates and prior')
        baseline.append(normal)
        bucketed.append(split)
        differences.extend(abs(normal[doc] - split[doc]) for doc in normal)
        faster_queries += groups['lengthBuckets']['elapsedUs'] < groups['singleBatch']['elapsedUs']

    ordered = [[ranking.rank(row)[:3] for row in table] for table in (baseline, bucketed)]
    cutoff = 5  # Original first-stage top-six reranker threshold.
    raw_quality = {}
    for label, table in [('singleBatch', baseline), ('lengthBuckets', bucketed)]:
        ranked = [ranking.rank(row) for row in table]
        gated = [ranking.rank({doc: score for doc, score in row.items() if score >= cutoff})
                 for row in table]
        raw_quality[label] = {'unfiltered': ranking.evaluate(cases, ranked)[0],
                              'gated': ranking.evaluate(cases, gated)[0]}
    current.update({'devOptions': selection['options'], 'batchShapeAudit': {
        'cutoff': cutoff, 'rawLogitOnly': raw_quality,
        'oldAndNewSingleBatchEqualQueries': sum(left == right for left, right in zip(previous['top6'], baseline)),
        'sameRawTop3Order': sum(left == right for left, right in zip(*ordered)),
        'sameRawTop3Set': sum(set(left) == set(right) for left, right in zip(*ordered)),
        'changedScores': sum(delta != 0 for delta in differences), 'scores': len(differences),
        'maximumAbsoluteLogitDelta': max(differences),
        'thresholdCrossings': sum((left[doc] >= cutoff) != (right[doc] >= cutoff)
                                  for left, right in zip(baseline, bucketed) for doc in left),
        'fasterQueries': faster_queries,
    }})
    write_json(output, current)
    print(json.dumps(current['batchShapeAudit'], ensure_ascii=False))


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('holdout', type=Path)
    parser.add_argument('work', type=Path)
    parser.add_argument('output', type=Path)
    args = parser.parse_args()
    audit(args.holdout, args.work, args.output)
