"""Compare real BGE segment scores against frozen full-record scores."""

import argparse
from collections import Counter
from hashlib import sha256
import json
import math
from pathlib import Path
import sys

from compare import group, metrics


HERE = Path(__file__).resolve().parent
IDENTITY = ('model', 'modelFiles', 'onnxLibrarySha256', 'platform')


def digest(path):
    return sha256(path.read_bytes()).hexdigest()


def load(path):
    return json.loads(path.read_bytes())


def load_cases(corpus_path, baseline_path, segment_path):
    corpus, baseline, segments = map(load, (corpus_path, baseline_path, segment_path))
    corpus_hash = digest(corpus_path)
    identity = {key: baseline[key] for key in IDENTITY}
    if (segments['schemaVersion'] != 1 or segments['corpusSha256'] != corpus_hash or
            baseline.get('manifestSha256', baseline.get('corpusSha256')) != corpus_hash or
            any(segments[key] != value for key, value in identity.items()) or
            segments['dartHttpAttempts'] != 0):
        raise ValueError('Mismatched corpus, model or runtime')

    if 'notes' in corpus:
        documents = dict(corpus['notes'])
        tie_order = {doc: -i for i, doc in enumerate(documents)}
        queries = [(qid, set(gold), group(qid), documents) for qid, _, gold in corpus['queries']]
        if [(row['id'], row['expected']) for row in baseline['queries']] != [
                (qid, gold) for qid, _, gold in corpus['queries']]:
            raise ValueError('Notebook labels differ from its baseline')
        actual = {row['id']: row['unfiltered']['top3'] for row in baseline['queries']}
        whole = {row['id']: row['queryForms']['prompt'] for row in baseline['queries']}
        split = 'notebook'
    else:
        documents = corpus['documents']
        tie_order = {doc: doc for doc in documents}
        queries = [
            (row['qid'], {doc for doc, label in row['judgments'].items() if label},
             'answer' if row['subset'] == 'relevant' else 'noAnswer', row['judgments'])
            for row in corpus['cases']
        ]
        actual = {row['qid']: [hit['docid'] for hit in row['bge']['hits']]
                  for row in baseline['judgedPools']}
        whole = baseline['poolCosines']
        split = corpus['split']

    scores = segments['segmentCosines']
    ids = {qid for qid, *_ in queries}
    if (len(ids) != len(queries) or set(scores) != ids or set(whole) != ids or
            set(actual) != ids or segments['documents'] != len(documents)):
        raise ValueError('Incomplete query or document coverage')
    cases = []
    for qid, gold, kind, pool in queries:
        if (set(whole[qid]) != set(pool) or not set(scores[qid]) <= set(pool) or
                not set(actual[qid]) <= set(pool) or not gold <= set(pool) or any(
                    not math.isfinite(score) or not -1 <= score <= 1
                    for score in (*whole[qid].values(), *scores[qid].values())
                )):
            raise ValueError(f'Invalid candidate scores for {qid}')
        whole_order = sorted(pool, key=lambda doc: (-whole[qid][doc], tie_order[doc]))
        cases.append(dict(id=qid, expected=gold, group=kind, base=actual[qid],
                          whole=whole[qid], segment=scores[qid], order=whole_order))

    counts = Counter(case['group'] for case in cases)
    if split in ('dev', 'test') and counts != {'answer': 60, 'noAnswer': 40}:
        raise ValueError('Expected the complete public ranking split')

    summary = {key: segments[key] for key in (
        'documents', 'segmentVectors', 'uniqueSegmentInferences', 'segmentInferenceP50Us',
        'segmentInferenceP95Us', 'segmentInferenceTotalUs', 'dartHttpAttempts',
    )}
    summary['rawFloat32Bytes'] = summary['segmentVectors'] * 512 * 4
    summary['scoresSha256'] = sha256(json.dumps(
        scores, sort_keys=True, separators=(',', ':'),
    ).encode()).hexdigest()
    return dict(split=split, corpusSha256=corpus_hash, identity=identity, cases=cases,
                queryIds=sorted(ids), documentIds=sorted(documents), cost=summary)


def select(case, weight, limit, cutoff):
    whole, segment = case['whole'], case['segment']
    candidates = case['order'][:limit]
    adjusted = {
        doc: whole[doc] + weight * max(0, segment.get(doc, whole[doc]) - whole[doc])
        for doc in candidates
    }
    return [doc for doc in sorted(candidates, key=lambda doc: -adjusted[doc])
            if adjusted[doc] >= cutoff][:3]


def fallback(case, rule):
    return case['base'] or (select(case, **rule) if rule is not None else [])


def fit(dev):
    if dev['split'] != 'dev':
        raise ValueError('Select a rule only on the development split')
    cases = dev['cases']
    baseline = metrics(cases, lambda case: case['base'])
    best_rule = None
    best_key = (baseline['answer']['passed'], False, 0, 0)
    for limit in (6, None):
        for weight in (.5, 1.):
            for threshold in range(58, 76, 2):
                rule = dict(weight=weight, limit=limit, cutoff=threshold / 100)
                result = metrics(cases, lambda case: fallback(case, rule))
                if result['noAnswer'] != baseline['noAnswer']:
                    continue
                key = (result['answer']['passed'], limit is not None, -weight, threshold)
                if key[0] > baseline['answer']['passed'] and key > best_key:
                    best_key, best_rule = key, rule
    return dict(rule=best_rule, devCorpusSha256=dev['corpusSha256'],
                devQueryIds=dev['queryIds'], devDocumentIds=dev['documentIds'],
                identity=dev['identity'], protocol=protocol())


def protocol():
    return {file: digest(HERE / file) for file in (
        'compare.py', 'compare_segments.py', 'segment_probe_test.dart',
    )}


def evaluate(samples, frozen):
    if (frozen['protocol'] != protocol() or samples['identity'] != frozen['identity'] or
            samples['split'] == 'dev' and samples['corpusSha256'] != frozen['devCorpusSha256']):
        raise ValueError('Protocol, model or development corpus changed after freezing')
    if samples['split'] != 'dev' and (
            set(samples['queryIds']) & set(frozen['devQueryIds']) or
            set(samples['documentIds']) & set(frozen['devDocumentIds'])):
        raise ValueError('Evaluation overlaps the development corpus')
    cases = samples['cases']
    rule = frozen['rule']
    return dict(
        corpusSha256=samples['corpusSha256'], cost=samples['cost'],
        production=metrics(cases, lambda case: case['base']),
        wholeUnthresholded=metrics(cases, lambda case: case['order'][:3]),
        segmentMaxUnthresholded=metrics(cases, lambda case: select(case, 1, None, -1)),
        segmentMaxCutoff060=metrics(cases, lambda case: select(case, 1, None, .60)),
        frozenFallback=metrics(cases, lambda case: fallback(case, rule)),
        frozenNewHits=[case['id'] for case in cases if case['expected'] and
                       not case['base'] and case['expected'].intersection(fallback(case, rule))],
        frozenNewUnsupported=[case['id'] for case in cases if not case['expected'] and
                              not case['base'] and fallback(case, rule)],
    )


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('command', choices=('freeze', 'evaluate'))
    parser.add_argument('corpus', type=Path)
    parser.add_argument('baseline', type=Path)
    parser.add_argument('segments', type=Path)
    parser.add_argument('selection', type=Path)
    args = parser.parse_args()
    data = load_cases(args.corpus, args.baseline, args.segments)
    if args.command == 'freeze':
        frozen = fit(data)
        with args.selection.open('x', encoding='utf-8') as out:
            json.dump(frozen, out, ensure_ascii=False, indent=2, sort_keys=True)
            out.write('\n')
    else:
        frozen = load(args.selection)
    result = dict(split=data['split'], rule=frozen['rule'], identity=frozen['identity'],
                  selectionSha256=digest(args.selection), protocol=frozen['protocol'],
                  **evaluate(data, frozen))
    json.dump(result, sys.stdout, ensure_ascii=False, indent=2, sort_keys=True)
    print()


if __name__ == '__main__':
    main()
