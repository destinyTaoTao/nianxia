#!/usr/bin/env python3
"""Development/frozen holdout experiment for the existing Chinese search model."""

import argparse
from collections import Counter
import hashlib
import json
import math
from pathlib import Path
import re
import unicodedata

from . import benchmark_chinese_retrieval as baseline


DEV_FILES = {
    'topics/dev.relevant.tsv': '5b284a9aabf08bb2d1c88ed7ea276025c9d23846457c5350dc8d391b5e0d0a13',
    'qrels/dev.relevant.tsv': 'c77ae7e0a18bbdea5544b7745273ee710e3d07d6b208e075e94a7db62f81859c',
    'topics/dev.non_relevant.tsv': '2c1dc3303512ac316bbbbc7d7760fec8b7bf9b6d1a35ffcede2f46d5cc7ab8d0',
    'qrels/dev.non_relevant.tsv': '3b8471340f47b5aa2ce92214e5e182f51bce4c13c26a1fef958d953cff53729f',
}
PRIOR_REPORT = Path(__file__).resolve().parents[1] / 'docs/validation/2026-11-29-chinese-retrieval/host-comparison.json'
DEV_TOTALS = {'relevant': 393, 'non_relevant': 1082}
COUNTS = {'relevant': 60, 'non_relevant': 40}
FEATURES_VERSION = 1


def digest(data):
    return hashlib.sha256(data).hexdigest()


def stage(split, directory, selection_path):
    old = json.loads(PRIOR_REPORT.read_bytes())['repeat']['poolCosines']
    excluded_queries = set(old)
    excluded_docs = {docid for pool in old.values() for docid in pool}
    selection_hash = None
    if split == 'test':
        frozen_raw = selection_path.read_bytes()
        frozen = json.loads(frozen_raw)
        if frozen['featuresVersion'] != FEATURES_VERSION or frozen['fittedOn'] != 'dev':
            raise ValueError('Holdout requires a frozen development selection')
        if frozen['evaluatorSha256'] != digest(Path(__file__).read_bytes()):
            raise ValueError('Ranking evaluator changed after development selection')
        selection_hash = digest(frozen_raw)
        excluded_queries.update(frozen['devQueryIds'])
        excluded_docs.update(frozen['devDocumentIds'])
    sums = baseline.FILES if split == 'test' else DEV_FILES
    groups = {}
    for kind in COUNTS:
        topic = baseline.read_public(f'topics/{split}.{kind}.tsv', checksums=sums)
        qrels = baseline.read_public(f'qrels/{split}.{kind}.tsv', checksums=sums)
        total = DEV_TOTALS[kind] if split == 'dev' else baseline.SIZES[kind][0]
        groups[kind] = baseline.read_cases(kind, topic, qrels, source_queries=total)
    wanted = {docid for group in groups.values() for case in group for docid in case['judgments']}
    docs = baseline.load_documents(wanted)
    cases, coverage = [], {}
    for kind, group in groups.items():
        eligible = [case for case in group if case['qid'] not in excluded_queries
                    and not (case['judgments'].keys() & excluded_docs)
                    and case['judgments'].keys() <= docs.keys()]
        total, count = len(eligible), COUNTS[kind]
        if total < count:
            raise ValueError('Too few disjoint, completely judged queries')
        coverage[kind] = dict(sourceQueries=len(group), eligibleQueries=total)
        cases.extend(eligible[(2 * i + 1) * total // (2 * count)] for i in range(count))
    ids = {docid for case in cases for docid in case['judgments']}
    directory.mkdir()
    baseline.write_json(directory / 'manifest.json', dict(dataset='miracl/nomiracl',
                        revision=baseline.REVISION, split=split, sourceSha256={
                            k: sums[k] for k in sums if k.startswith(('topics/', 'qrels/'))
                        } | {'corpus.jsonl.gz': baseline.FILES['corpus.jsonl.gz']},
                        frozenSelectionSha256=selection_hash, coverage=coverage, cases=cases,
                        documents={docid: docs[docid] for docid in sorted(ids)}))
    print(f'{split}: {len(cases)} queries, {len(ids)} distinct passages, {coverage}')


def tokens(text):
    words = re.findall(r'([\u3400-\u9fff]+|[a-z0-9]+)',
                       unicodedata.normalize('NFKC', text).casefold())
    result = []
    for word in words:
        if word[0].isascii() or len(word) == 1:
            result.append(word)
        else:
            result.extend(word[i:i + 2] for i in range(len(word) - 1))
    return result


def lexical(query, documents):
    by_doc = {docid: Counter(tokens(body)) for docid, body in documents.items()}
    lengths = {docid: sum(terms.values()) for docid, terms in by_doc.items()}
    n = len(documents)
    average = sum(lengths.values()) / n or 1
    terms = set(tokens(query))
    idf = {}
    for term in sorted(terms):
        count = sum(term in document for document in by_doc.values())
        idf[term] = math.log1p((n - count + .5) / (count + .5))
    total_idf = sum(idf.values()) or 1
    scores, coverage = {}, {}
    for docid, counts in by_doc.items():
        normalization = 1.2 * (.25 + .75 * lengths[docid] / average)
        present = [term for term in idf if term in counts]
        scores[docid] = sum(idf[t] * counts[t] * 2.2 / (counts[t] + normalization)
                            for t in present)
        coverage[docid] = sum(idf[t] for t in present) / total_idf
    return scores, coverage


def rank(scores, *, positive_only=False):
    return sorted((doc for doc in scores if not positive_only or scores[doc] > 0),
                  key=lambda docid: (-scores[docid], docid))


def rankers():
    yield ('cosine', 'prompt', 1.0)
    yield ('cosine', 'noPrompt', 1.0)
    yield ('lexical', 'prompt', 0.0)
    for variant in ('prompt', 'noPrompt'):
        for weight in (.25, .50, .75):
            yield ('fusion', variant, weight)


def order(case, rule):
    family, variant, weight = rule
    lexical_rank = rank(case['lexical'], positive_only=True)
    dense_rank = rank(case[variant])
    if family == 'cosine':
        return dense_rank
    if family == 'lexical':
        return lexical_rank
    combined = {docid: weight / (20 + i) for i, docid in enumerate(dense_rank, 1)}
    for i, docid in enumerate(lexical_rank, 1):
        combined[docid] += (1 - weight) / (20 + i)
    return rank(combined)


def evaluate(cases, rankings):
    summary = dict(knownHitsAt1=0, knownHitsAt3=0, relevantQueries=0,
                   nonRelevantQueriesEmpty=0, nonRelevantQueries=0)
    samples = []
    for case, hits in zip(cases, rankings):
        labels = case['judgments']
        if case['subset'] == 'relevant':
            summary['relevantQueries'] += 1
            summary['knownHitsAt1'] += any(labels[docid] for docid in hits[:1])
            summary['knownHitsAt3'] += any(labels[docid] for docid in hits[:3])
        else:
            summary['nonRelevantQueries'] += 1
            summary['nonRelevantQueriesEmpty'] += not hits
        samples.append(dict(qid=case['qid'], subset=case['subset'],
                            top3=[dict(docid=docid, humanGrade=labels[docid]) for docid in hits[:3]]))
    return summary, samples


def gated(case, rule, ranking, cutoff):
    if not ranking or cutoff is None:
        return ranking
    minimum_cosine, minimum_coverage = cutoff
    return [docid for docid in ranking if case[rule[1]][docid] >= minimum_cosine
            and case['coverage'][docid] >= minimum_coverage]


def load_features(directory):
    data = (directory / 'manifest.json').read_bytes()
    manifest = json.loads(data)
    run = json.loads((directory / 'local-retrieval.json').read_bytes())
    if (run['manifestSha256'] != digest(data) or manifest['revision'] != baseline.REVISION or
            [case['qid'] for case in manifest['cases']] != [case['qid'] for case in run['judgedPools']]):
        raise ValueError('Product output does not match fixed manifest')
    output = []
    for case, receipt in zip(manifest['cases'], run['judgedPools']):
        qid = case['qid']
        docs = {docid: manifest['documents'][docid] for docid in case['judgments']}
        expected = set(docs)
        prompt, plain = run['poolCosines'][qid], run['poolCosinesWithoutInstruction'][qid]
        if set(prompt) != expected or set(plain) != expected or any(
            not math.isfinite(value) or not -1 <= value <= 1
            for values in (prompt, plain) for value in values.values()
        ):
            raise ValueError('Incomplete real vector feature scores')
        terms, presence = lexical(case['query'], docs)
        actual = receipt['bge']
        if (len(actual['hits']) != min(3, actual['total']) or actual['approximate']
                or any(hit['docid'] not in expected for hit in actual['hits'])):
            raise ValueError('Invalid production comparison')
        output.append(dict(qid=qid, subset=case['subset'], judgments=case['judgments'],
                           prompt=prompt, noPrompt=plain, lexical=terms, coverage=presence,
                           actual=[hit['docid'] for hit in actual['hits']]))
    if Counter(case['subset'] for case in output) != COUNTS:
        raise ValueError('Expected a complete fixed ranking corpus')
    return manifest, run, output


def freeze(directory, output):
    manifest, run, cases = load_features(directory)
    if manifest['split'] != 'dev':
        raise ValueError('Fit only on development labels')
    by_rule = []
    for rule in rankers():
        ranks = [order(case, rule) for case in cases]
        summary, _ = evaluate(cases, ranks)
        by_rule.append((rule, ranks, summary))
    winner, ranks, _ = max(by_rule, key=lambda value: (
        value[2]['knownHitsAt3'], value[2]['knownHitsAt1']))
    gates = []
    for cosine in (.50, .55, .60, .65, .70, .75):
        for coverage in (0.0, .15, .30, .45):
            cutoff = (cosine, coverage)
            scores, _ = evaluate(cases, [gated(case, winner, r, cutoff)
                                          for case, r in zip(cases, ranks)])
            hit = scores['knownHitsAt3'] / COUNTS['relevant']
            empty = scores['nonRelevantQueriesEmpty'] / COUNTS['non_relevant']
            gates.append(((min(hit, empty), hit + empty, hit), cutoff, scores))
    _, cutoff, gate_summary = max(gates, key=lambda value: value[0])
    baseline.write_json(output, dict(featuresVersion=FEATURES_VERSION, fittedOn='dev',
                        evaluatorSha256=digest(Path(__file__).read_bytes()),
                        model=run['model'], devManifestSha256=run['manifestSha256'],
                        onnxLibrarySha256=run['onnxLibrarySha256'], modelFiles=run['modelFiles'],
                        devSourceSha256=manifest['sourceSha256'],
                        rule=winner, cutoff=cutoff, devCoverage=manifest['coverage'],
                        devRankerScores=[dict(rule=r, metrics=m) for r, _, m in by_rule],
                        devGateMetrics=gate_summary,
                        devQueryIds=[case['qid'] for case in cases],
                        devDocumentIds=list(manifest['documents'])))
    print(f'Frozen on dev: {winner}, gate {cutoff}, {gate_summary}')


def compare(directory, selection_path, output):
    frozen_raw = selection_path.read_bytes()
    selection = json.loads(frozen_raw)
    manifest, run, cases = load_features(directory)
    if (manifest['split'] != 'test' or manifest['frozenSelectionSha256'] != digest(frozen_raw)
            or selection['featuresVersion'] != FEATURES_VERSION or selection['fittedOn'] != 'dev'
            or selection['evaluatorSha256'] != digest(Path(__file__).read_bytes())
            or any(selection[key] != run[key] for key in ('model', 'onnxLibrarySha256', 'modelFiles')) or
            set(selection['devDocumentIds']) & set(manifest['documents']) or
            set(selection['devQueryIds']) & {case['qid'] for case in cases}):
        raise ValueError('Holdout is not disjoint or does not match the frozen development rule')
    rule = selection['rule']
    ranked = [order(case, rule) for case in cases]
    modes = {}
    for label, rankings in (
        ('production', [case['actual'] for case in cases]),
        ('promptCosineOnly', [order(case, ('cosine', 'prompt', 1.0)) for case in cases]),
        ('noPromptCosineOnly', [order(case, ('cosine', 'noPrompt', 1.0)) for case in cases]),
        ('lexicalOnly', [order(case, ('lexical', 'prompt', 0.0)) for case in cases]),
        ('rankingOnly', ranked),
        ('rankingWithGate', [gated(case, rule, r, selection['cutoff'])
                             for case, r in zip(cases, ranked)]),
    ):
        summary, samples = evaluate(cases, rankings)
        modes[label] = dict(summary=summary, samples=samples)
    baseline.write_json(output, dict(selection=selection, selectionSha256=digest(frozen_raw),
                        holdoutManifestSha256=run['manifestSha256'],
                        holdoutSourceSha256=manifest['sourceSha256'],
                        holdoutCoverage=manifest['coverage'], heldoutDocuments=len(manifest['documents']),
                        results=modes))
    for label, result in modes.items():
        print(label, result['summary'])


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    actions = parser.add_subparsers(dest='action', required=True)
    staging = actions.add_parser('stage')
    staging.add_argument('split', choices=('dev', 'test'))
    staging.add_argument('directory', type=Path)
    staging.add_argument('--selection', type=Path)
    fitting = actions.add_parser('freeze')
    fitting.add_argument('directory', type=Path)
    fitting.add_argument('output', type=Path)
    comparison = actions.add_parser('compare')
    comparison.add_argument('directory', type=Path)
    comparison.add_argument('selection', type=Path)
    comparison.add_argument('output', type=Path)
    args = parser.parse_args()
    if args.action == 'stage':
        if args.split == 'test' and args.selection is None:
            parser.error('test staging requires --selection')
        stage(args.split, args.directory, args.selection)
    elif args.action == 'freeze':
        freeze(args.directory, args.output)
    else:
        compare(args.directory, args.selection, args.output)


if __name__ == '__main__':
    main()
