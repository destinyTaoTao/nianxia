"""Freeze one rule on notebook development data, then score distinct public pools."""

import argparse
import hashlib
import json
import statistics
from pathlib import Path


def load(path):
    blob = Path(path).read_bytes()
    return json.loads(blob), hashlib.sha256(blob).hexdigest()


def load_cases(corpus, baseline, probe):
    if 'notes' in corpus:
        assert baseline['corpusSha256'] == probe['corpusSha256']
        baseline_rows = {row['id']: row for row in baseline['queries']}
        assert baseline_rows.keys() == probe['variants'].keys() == {
            row[0] for row in corpus['queries']
        }
        note_order = {row[0]: i for i, row in enumerate(corpus['notes'])}
        cases = {}
        for qid, _, expected in corpus['queries']:
            row = baseline_rows[qid]
            scores = probe['variants'][qid]
            assert scores['original'].keys() == note_order.keys()
            ranked = sorted(scores['original'], key=lambda doc: (
                -scores['original'][doc], -note_order[doc]
            ))
            assert ranked[:3] == [value['id'] for value in row['unthresholdedTop3']], qid
            for value in row['unthresholdedTop3']:
                assert abs(scores['original'][value['id']] - value['cosine']) <= 1e-10
            group = 'conflict' if qid.startswith('c') else (
                'answer' if expected else ('near' if int(qid[1:]) <= 10 else 'unrelated')
            )
            cases[qid] = group, set(expected), row['unfiltered']['top3'], scores
        return cases

    assert baseline['manifestSha256'] == probe['corpusSha256']
    baseline_rows = {row['qid']: row for row in baseline['judgedPools']}
    assert baseline_rows.keys() == probe['variants'].keys() == {
        row['qid'] for row in corpus['cases']
    }
    cases = {}
    for row in corpus['cases']:
        qid = row['qid']
        scores = probe['variants'][qid]
        previous_scores = baseline['poolCosines'][qid]
        assert scores['original'].keys() == previous_scores.keys()
        assert max(abs(score - previous_scores[doc]) for doc, score in scores['original'].items()) <= 1e-10
        expected = {doc for doc, label in row['judgments'].items() if label == 1}
        group = 'answer' if expected else 'unrelated'
        hits = baseline_rows[qid]['bge']['hits']
        assert all(hit['kind'] == 'semantic' for hit in hits), qid
        old = [hit['docid'] for hit in hits]
        cases[qid] = group, expected, old, scores
    return cases


def rank(scored, form, threshold):
    changed = scored.get(form)
    if changed is None:
        return []
    return sorted(
        (doc for doc, score in changed.items() if score >= threshold),
        key=lambda doc: (-changed[doc], -scored['original'][doc], doc),
    )[:3]


def assess(cases, rule, mode='empty'):
    form = rule['form']
    threshold = rule['threshold']
    counts = {
        group: dict.fromkeys(('queries', 'baselinePassed', 'candidatePassed',
                             'baselineEmpty', 'eligibleEmpty'), 0)
        for group in ('answer', 'near', 'unrelated', 'conflict')
    }
    new_recoveries = []
    new_losses = []
    new_false_returns = []
    for qid, (group, expected, old, scores) in cases.items():
        result = old
        if mode == 'replace' or not old:
            if form in scores:
                result = rank(scores, form, threshold)
        def passed(hits):
            top = set(hits[:3])
            if group == 'answer':
                return bool(expected & top)
            if group == 'conflict':
                return expected <= top
            return not hits
        before, after = passed(old), passed(result)
        counts[group]['queries'] += 1
        counts[group]['baselineEmpty'] += int(not old)
        counts[group]['eligibleEmpty'] += int(not old and form in scores)
        counts[group]['baselinePassed'] += int(before)
        counts[group]['candidatePassed'] += int(after)
        if before and not after:
            (new_false_returns if not expected else new_losses).append(qid)
        if not before and after and expected:
            new_recoveries.append(qid)
    return {'counts': counts, 'recoveries': new_recoveries, 'losses': new_losses,
            'newFalseReturns': new_false_returns}


def timing_summary(probe):
    return {
        form: {'samples': len(values), 'p50Us': statistics.median(values),
               'p95Us': sorted(values)[(95 * len(values) + 99) // 100 - 1]}
        for form, values in probe['querySamplesUs'].items()
    }


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('mode', choices=('freeze', 'evaluate'))
    parser.add_argument('corpus')
    parser.add_argument('baseline')
    parser.add_argument('probe')
    parser.add_argument('output')
    parser.add_argument('--frozen')
    args = parser.parse_args()
    corpus, corpus_hash = load(args.corpus)
    baseline, baseline_hash = load(args.baseline)
    probe, probe_hash = load(args.probe)
    assert probe['corpusSha256'] == corpus_hash
    assert probe['modelFiles'] == baseline['modelFiles']
    assert probe['onnxLibrarySha256'] == baseline['onnxLibrarySha256']
    assert probe['dartHttpAttempts'] == 0
    cases = load_cases(corpus, baseline, probe)
    result = {
        'schemaVersion': 1, 'corpusSha256': corpus_hash, 'baselineSha256': baseline_hash,
        'probeSha256': probe_hash, 'model': probe['model'], 'modelFiles': probe['modelFiles'],
        'onnxLibrarySha256': probe['onnxLibrarySha256'], 'queryTimings': timing_summary(probe),
        'originalScoresReproduced': True,
        'transformedQueries': {form: sum(form in case[3] for case in cases.values())
                               for form in ('declarative', 'topic')},
    }
    if args.mode == 'freeze':
        assert 'notes' in corpus
        rows = []
        for form in ('declarative', 'topic'):
            for threshold in (.55, .57, .59, .61, .63, .65, .67):
                rule = {'form': form, 'threshold': threshold}
                rows.append({'rule': rule, 'outcome': assess(cases, rule)})
        eligible = [row for row in rows if not row['outcome']['newFalseReturns']]
        assert eligible
        selected = max(eligible, key=lambda row: (
            len(row['outcome']['recoveries']), row['rule']['threshold'],
            row['rule']['form'] == 'declarative',
        ))
        result.update({'selected': selected, 'grid': rows})
    else:
        assert args.frozen
        frozen, frozen_hash = load(args.frozen)
        assert corpus_hash != frozen['corpusSha256']
        assert probe['modelFiles'] == frozen['modelFiles']
        rule = frozen['selected']['rule']
        recall_row = max(frozen['grid'], key=lambda row: (
            len(row['outcome']['recoveries']),
            -len(row['outcome']['newFalseReturns']),
            row['rule']['threshold'],
        ))
        recall_rule = recall_row['rule']
        result.update({
            'rule': rule, 'frozenSha256': frozen_hash, 'emptyOnly': assess(cases, rule),
            'recallTradeOff': {'rule': recall_rule, 'outcome': assess(cases, recall_rule)},
        })

    result['replaceAt60'] = {
        form: assess(cases, {'form': form, 'threshold': .60}, 'replace')
        for form in ('declarative', 'topic')
    }
    with Path(args.output).open('x') as output:
        json.dump(result, output, ensure_ascii=False, indent=2)
        output.write('\n')


if __name__ == '__main__':
    main()
