"""Compare existing search with frozen semantic acceptance rules on one corpus."""

import argparse
from hashlib import sha256
import json
from math import isfinite
from pathlib import Path

STANDARD = 0.60
CONTROL = 0.55
# Empty first pages only. Two encodings must nominate the same best source.
AGREEMENT_FLOOR = 0.52
PLAIN_FLOOR = 0.60
STRICT_PLAIN_FLOOR = 0.63
STRICT_PLAIN_MARGIN = 0.03


def compare(corpus_bytes, run, hard_negatives):
    corpus = json.loads(corpus_bytes)
    digest = sha256(corpus_bytes).hexdigest()
    scenarios = corpus['queries']
    notes = [note_id for note_id, _ in corpus['notes']]
    date_tie_order = {note: i for i, note in enumerate(reversed(notes))}
    if (
        run['corpusSha256'] != digest
        or run['dartHttpAttempts'] != 0
        or run['notes'] != len(date_tie_order)
        or len(date_tie_order) != len(notes)
        or len(notes) < 2
        or len({query_id for query_id, _, _ in scenarios}) != len(scenarios)
        or [(r['id'], r['expected']) for r in run['queries']]
        != [(query_id, label) for query_id, _, label in scenarios]
    ):
        raise ValueError('Receipt, labels or corpus do not match')

    per_query = []
    nulls = 0
    for (query_id, _, targets), recorded in zip(scenarios, run['queries']):
        expected = set(targets)
        if len(expected) != len(targets) or not expected <= date_tie_order.keys():
            raise ValueError(f'Invalid labels for {query_id}')
        group = {'q': 'answerable', 'c': 'conflict', 'n': 'unanswerable'}[query_id[0]]
        if group == 'unanswerable':
            nulls += 1
            group = 'nearTopic' if nulls <= hard_negatives else 'unrelated'
        def order(scores):
            if scores.keys() != date_tie_order.keys() or any(
                not isfinite(v) or not -1 <= v <= 1 for v in scores.values()
            ):
                raise ValueError(f'Invalid score table for {query_id}')
            return sorted(scores, key=lambda doc: (-scores[doc], date_tie_order[doc]))

        forms = recorded['queryForms']
        prompted, plain = forms['prompt'], forms['noPrompt']
        ranked, plain_ranked = order(prompted), order(plain)
        actual = recorded['unfiltered']
        standard = [doc for doc in ranked if prompted[doc] >= STANDARD]
        if (
            recorded['dateExact'] != actual
            or actual != {'top3': standard[:3], 'total': len(standard)}
            or [v['id'] for v in recorded['unthresholdedTop3']] != ranked[:3]
        ):
            raise ValueError(f'Revisit scoring or index coverage for {query_id}')
        first = ranked[0]
        base = actual['top3']
        same_top = first == plain_ranked[0]
        alternate = (
            [first]
            if same_top and prompted[first] >= AGREEMENT_FLOOR
            and plain[first] >= PLAIN_FLOOR
            else []
        )
        strict = (
            alternate
            if plain[first] >= STRICT_PLAIN_FLOOR
            and plain[first] - plain[plain_ranked[1]] >= STRICT_PLAIN_MARGIN
            else []
        )
        reason = None
        if group == 'answerable' and not expected.intersection(base):
            if not expected.intersection(ranked[:3]):
                reason = 'outsideUnfilteredTop3'
            elif not base:
                reason = 'belowThresholdEmpty'
            else:
                reason = 'belowThresholdNonempty'
        per_query.append({
            'id': query_id, 'group': group, 'expected': targets,
            'missCause': reason,
            'default': base,
            'lowerThreshold': [doc for doc in ranked if prompted[doc] >= CONTROL][:3],
            'agreement': base or alternate,
            'strictAgreement': base or strict,
        })
    if not 0 < hard_negatives < nulls:
        raise ValueError('Both no-answer cohorts must have results')

    metrics = {}
    for arm in ('default', 'lowerThreshold', 'agreement', 'strictAgreement'):
        arm_rows = {}
        for group in ('answerable', 'conflict', 'nearTopic', 'unrelated'):
            rows = [q for q in per_query if q['group'] == group]
            if group == 'answerable':
                qualifies = lambda q: bool(set(q['expected']).intersection(q[arm]))
            elif group == 'conflict':
                qualifies = lambda q: set(q['expected']).issubset(q[arm])
            else:
                qualifies = lambda q: bool(q[arm])
            positives = [q['id'] for q in rows if qualifies(q)]
            arm_rows[group] = {'count': len(positives), 'total': len(rows), 'ids': positives}
        metrics[arm] = arm_rows
    return {
        'corpusSha256': digest,
        'phase': 'offline rule comparison with real BGE vectors',
        'thresholds': {
            'standard': STANDARD, 'lowerThreshold': CONTROL,
            'agreementPrompted': AGREEMENT_FLOOR, 'agreementPlain': PLAIN_FLOOR,
            'strictAgreementPlain': STRICT_PLAIN_FLOOR,
            'strictPlainMargin': STRICT_PLAIN_MARGIN,
        },
        'metrics': metrics,
        'queries': per_query,
    }


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('corpus', type=Path)
    parser.add_argument('receipt', type=Path)
    parser.add_argument('hard_negatives', type=int)
    args = parser.parse_args()
    run_bytes = args.receipt.read_bytes()
    report = compare(args.corpus.read_bytes(), json.loads(run_bytes), args.hard_negatives)
    report['receiptSha256'] = sha256(run_bytes).hexdigest()
    report['evaluatorSha256'] = sha256(Path(__file__).read_bytes()).hexdigest()
    print(json.dumps(report, ensure_ascii=False, indent=2))
