"""Measure cutoff trade-offs and the upper bound of a top-one fallback."""

import argparse
from collections import Counter
from hashlib import sha256
import json
import math
from pathlib import Path
import sys

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parents[2]))
from tool.benchmark_chinese_ranking import load_features, rank


def metrics(cases, select):
    passed = Counter()
    total = Counter()
    for case in cases:
        group = case['group']
        total[group] += 1
        returned = set(select(case))
        expected = case['expected']
        if not expected:
            hit = not returned
        elif group == 'conflict':
            hit = expected <= returned
        else:
            hit = bool(expected & returned)
        passed[group] += hit
    return {group: {'passed': passed[group], 'total': count}
            for group, count in sorted(total.items())}


def public_cases(directory, probe):
    manifest, run, cases = load_features(directory)
    if any(run[key] != probe[key] for key in ('model', 'modelFiles', 'onnxLibrarySha256')):
        raise ValueError('Expected the same model and runtime')
    output = []
    for case in cases:
        scores = [(doc, case['prompt'][doc]) for doc in rank(case['prompt'])[:3]]
        expected = {doc for doc, label in case['judgments'].items() if label}
        if [doc for doc, score in scores if score >= .60] != case['actual']:
            raise ValueError(f"Production cutoff mismatch on {case['qid']}")
        output.append({'id': case['qid'], 'base': case['actual'],
                       'scores': scores, 'expected': expected,
                       'forms': {key: case[key] for key in ('prompt', 'noPrompt')},
                       'group': 'answer' if expected else 'noAnswer'})
    return manifest['split'], run['manifestSha256'], output


def group(identifier):
    if identifier.startswith('q'):
        return 'answer'
    if identifier.startswith('c'):
        return 'conflict'
    return 'nearMissingFact' if int(identifier[1:]) <= 10 else 'unrelated'


FORMS = {
    'prompt': lambda prompt, _: prompt,
    'noPrompt': lambda _, plain: plain,
    'mean': lambda prompt, plain: (prompt + plain) / 2,
    'minimum': min,
    'maximum': max,
}


def form_ranking(case, name):
    prompt, plain = (case['forms'][key] for key in ('prompt', 'noPrompt'))
    combine = FORMS[name]
    scores = {doc: combine(value, plain[doc]) for doc, value in prompt.items()}
    tie_order = case.get('tieOrder')
    return sorted(scores.items(), key=lambda item: (
        -item[1], item[0] if tie_order is None else tie_order[item[0]],
    ))[:3]


def passing(ranked, cutoff, gap=0):
    if len(ranked) >= 2 and ranked[0][1] - ranked[1][1] < gap:
        return []
    return [doc for doc, score in ranked if score >= cutoff]


def query_forms(cases, public):
    baseline = metrics(cases, lambda case: case['base'])
    rankings = {
        name: {case['id']: form_ranking(case, name) for case in cases}
        for name in FORMS
    }
    # Fit only on authored notebook queries and keep all baseline empty
    # negatives empty. Ties prefer using one form and no score-gap condition.
    best = None
    best_key = None
    for name, order in rankings.items():
        for gap in (0, .01, .02, .03, .05):
            for percent in range(45, 86):
                cutoff = percent / 100
                summary = metrics(cases, lambda case: (
                    case['base'] or passing(order[case['id']], cutoff, gap)
                ))
                if any(summary[k] != baseline[k] for k in ('nearMissingFact', 'unrelated', 'conflict')):
                    continue
                key = (-summary['answer']['passed'], name not in ('prompt', 'noPrompt'),
                       gap != 0, name != 'prompt', -cutoff, gap)
                if best_key is None or key < best_key:
                    best = {'form': name, 'minimumScore': cutoff, 'minimumTopTwoGap': gap}
                    best_key = key
    if best is None:
        raise ValueError('Expected at least a no-op fallback')

    def evaluate(samples):
        def output(case):
            return case['base'] or passing(form_ranking(case, best['form']),
                                          best['minimumScore'], best['minimumTopTwoGap'])

        return {
            'baseline': metrics(samples, lambda case: case['base']),
            'after': metrics(samples, output),
            'fixedThresholdReplacements': {
                name: metrics(samples, lambda case: passing(form_ranking(case, name), .60))
                for name in FORMS
            },
            'newlyFound': [case['id'] for case in samples if case['expected']
                           and not case['base'] and case['expected'].intersection(output(case))],
            'newUnsupportedReturns': [case['id'] for case in samples if not case['expected']
                                      and not case['base'] and output(case)],
        }

    return {'notebookSelectedRule': best,
            'notebook': evaluate(cases),
            'publicCandidatePools': [
                {'split': split, 'manifestSha256': digest, **evaluate(samples)}
                for split, digest, samples in public
            ]}


def compare(probe, public_runs, *, include_query_forms=False):
    corpus = (HERE / 'corpus.json').read_bytes()
    if probe['schemaVersion'] != 1 or probe['corpusSha256'] != sha256(corpus).hexdigest():
        raise ValueError('Receipt does not match the authored corpus')
    queries = probe['queries']
    fixture = json.loads(corpus)
    labeled = [(row[0], row[2]) for row in fixture['queries']]
    if [(q['id'], q['expected']) for q in queries] != labeled:
        raise ValueError('Receipt is missing fixed queries or labels')
    cases = [
        {'base': row['unfiltered']['top3'],
         'scores': [(hit['id'], hit['cosine']) for hit in row['unthresholdedTop3']],
         'expected': set(row['expected']), 'group': group(row['id'])}
        for row in queries
    ]
    if any(row['unfiltered'] != row['dateExact'] for row in queries):
        raise ValueError('Recheck ANN candidates individually before attributing misses')
    if include_query_forms:
        tie_order = {row[0]: index for index, row in enumerate(reversed(fixture['notes']))}
        for case, row in zip(cases, queries):
            forms = row['queryForms']
            if set(forms) != {'prompt', 'noPrompt'} or any(
                set(scores) != set(tie_order) or any(not math.isfinite(score) or not -1 <= score <= 1
                                                    for score in scores.values())
                for scores in forms.values()
            ):
                raise ValueError('Incomplete notebook query form scores')
            case.update(forms=forms, id=row['id'], tieOrder=tie_order)
            if form_ranking(case, 'prompt') != case['scores']:
                raise ValueError('Prompt scores do not reproduce the baseline ranking')
    for case in cases:
        if [doc for doc, score in case['scores'] if score >= .60] != case['base']:
            raise ValueError('Production cutoff mismatch in notebook')
    result = {
        'production': metrics(cases, lambda case: case['base']),
        'cutoffSweep': {
            f'{i / 100:.2f}': metrics(cases, lambda case: [
                doc for doc, score in case['scores'] if score >= i / 100
            ]) for i in range(40, 76)
        },
        'withoutCutoff': metrics(cases, lambda case: [doc for doc, _ in case['scores']]),
    }
    def comparison(samples):
        return {
            'base': metrics(samples, lambda case: case['base']),
            'alwaysReturnTopOneIfEmpty': metrics(
                samples, lambda case: case['base'] or [case['scores'][0][0]]
            ),
        }

    public = []
    public_inputs = []
    seen_query_ids = set()
    seen_document_ids = set()
    for directory in public_runs:
        split, manifest_digest, samples = public_cases(directory, probe)
        ids = {sample['id'] for sample in samples}
        if len(ids) != len(samples) or seen_query_ids & ids:
            raise ValueError('Expected disjoint public query IDs')
        seen_query_ids.update(ids)
        if include_query_forms:
            documents = {doc for sample in samples for doc in sample['forms']['prompt']}
            if seen_document_ids & documents:
                raise ValueError('Expected disjoint public passage IDs')
            seen_document_ids.update(documents)
            public_inputs.append((split, manifest_digest, samples))
        public.append({'split': split, 'manifestSha256': manifest_digest,
                       **comparison(samples)})
    result['topOneFallbackUpperBound'] = {
        'publicCandidatePools': public,
        'authoredNotebook': comparison(cases),
    }
    if include_query_forms:
        result['queryFormComparison'] = query_forms(cases, public_inputs)
    return result


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('probe', type=Path)
    parser.add_argument('public_runs', type=Path, nargs='+')
    parser.add_argument('--query-forms', action='store_true')
    options = parser.parse_args()
    probe = json.loads(options.probe.read_bytes())
    print(json.dumps(compare(probe, options.public_runs, include_query_forms=options.query_forms),
                     ensure_ascii=False, indent=2))
