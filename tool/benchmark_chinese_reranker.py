#!/usr/bin/env python3
"""Isolated, fixed-release benchmark for a Chinese cross-encoder."""

import argparse
from collections import Counter
import itertools
import json
import math
from pathlib import Path
import statistics
import time

from . import benchmark_chinese_ranking as ranking
from . import benchmark_chinese_retrieval as baseline


CONVERSION = '280bcc27a84e0b898c251e06fddb25171bd9b101'
ASSETS = {
    'model_quantized.onnx': (279301077, 'dd98f3e67837d23210a6b7550c08cced4f61845b940ac45be3565840a10f3244'),
    'tokenizer.json': (17098079, '48564c5c7d3fa64d85d95e65414a542385f88b0f128fd8d4163fd7a57f2be05c'),
}
TOKENIZERS_VERSION = '0.22.2'
MODES = ('all', 'top6')
VALIDATION = ranking.PRIOR_REPORT.parent.parent
PREVIOUS = VALIDATION / '2026-11-29-chinese-ranking' / 'comparison.json'
PROBE = VALIDATION / '2026-11-29-chinese-cross-encoder' / 'reranker_probe_test.dart'


def read(path):
    return json.loads(path.read_bytes())


def stage(split, root, frozen_path):
    first = read(ranking.PRIOR_REPORT)['repeat']['poolCosines']
    previous = read(PREVIOUS)
    blocked_queries = set(first) | set(previous['selection']['devQueryIds']) | {
        row['qid'] for row in previous['results']['production']['samples']}
    blocked_docs = {docid for scores in first.values() for docid in scores} | set(
        previous['selection']['devDocumentIds']) | set(previous['holdoutDocumentIds'])
    fixed = None
    if split == 'test':
        raw = frozen_path.read_bytes()
        frozen = json.loads(raw)
        if frozen['evaluatorSha256'] != ranking.digest(Path(__file__).read_bytes()):
            raise ValueError('Evaluator changed after calibration')
        fixed = ranking.digest(raw)
        blocked_queries.update(frozen['devQueryIds'])
        blocked_docs.update(frozen['devDocumentIds'])
    hashes = ranking.DEV_FILES if split == 'dev' else {
        key: value for key, value in baseline.FILES.items() if key.endswith('.tsv')}
    groups = {}
    for kind in ranking.COUNTS:
        total = ranking.DEV_TOTALS[kind] if split == 'dev' else baseline.SIZES[kind][0]
        groups[kind] = baseline.read_cases(kind, *(baseline.read_public(f'{name}/{split}.{kind}.tsv',
                                            checksums=hashes) for name in ('topics', 'qrels')),
                                          source_queries=total)
    wanted = {docid for group in groups.values() for case in group for docid in case['judgments']}
    docs = baseline.load_documents(wanted)
    cases, coverage = [], {}
    for kind, group in groups.items():
        available = [c for c in group if c['qid'] not in blocked_queries
                     and not blocked_docs & c['judgments'].keys() and c['judgments'].keys() <= docs.keys()]
        count = ranking.COUNTS[kind]
        if len(available) < count:
            raise ValueError('Not enough disjoint judged cases')
        coverage[kind] = len(available)
        cases.extend(available[(2 * i + 1) * len(available) // (2 * count)] for i in range(count))
    used = {docid for case in cases for docid in case['judgments']}
    root.mkdir()
    baseline.write_json(root / 'manifest.json', dict(split=split, revision=baseline.REVISION,
                        sourceSha256=hashes | {'corpus.jsonl.gz': baseline.FILES['corpus.jsonl.gz']},
                        selectionSha256=fixed, coverage=coverage, cases=cases,
                        documents={docid: docs[docid] for docid in sorted(used)}))
    print(f'{split}: {len(cases)} queries, {len(used)} documents, eligible {coverage}')


def material(root):
    raw = (root / 'manifest.json').read_bytes()
    manifest = json.loads(raw)
    product = read(root / 'local-retrieval.json')
    cases = manifest['cases']
    if (manifest['revision'] != baseline.REVISION or product['manifestSha256'] != ranking.digest(raw)
            or [c['qid'] for c in cases] != [c['qid'] for c in product['judgedPools']]
            or Counter(c['subset'] for c in cases) != ranking.COUNTS
            or len({c['qid'] for c in cases}) != 100
            or any(len(c['judgments']) < 6 for c in cases)):
        raise ValueError('Product output or candidate count differs from the fixed sample')
    return manifest, product


def candidate_ids(case, product, mode):
    scores = product['poolCosines'][case['qid']]
    if set(scores) != set(case['judgments']) or any(not math.isfinite(v) for v in scores.values()):
        raise ValueError('Incomplete BGE first-stage scores')
    return sorted(scores) if mode == 'all' else ranking.rank(scores)[:6]


def pack(root, model_dir):
    import tokenizers  # Only the separate benchmark environment needs this package.

    if tokenizers.__version__ != TOKENIZERS_VERSION:
        raise ValueError(f'Use tokenizers {TOKENIZERS_VERSION} for this benchmark')
    path = model_dir / 'tokenizer.json'
    size, sha = ASSETS[path.name]
    if path.stat().st_size != size or ranking.digest(path.read_bytes()) != sha:
        raise ValueError('Unexpected tokenizer bytes')
    init = time.perf_counter_ns()
    tokenizer = tokenizers.Tokenizer.from_file(str(path))
    if tokenizer.token_to_id('<pad>') != 1:
        raise ValueError('Unexpected XLM-R padding token')
    tokenizer.enable_truncation(max_length=512, strategy='only_second')
    tokenizer.enable_padding(pad_id=1, pad_token='<pad>')
    init = (time.perf_counter_ns() - init) // 1000
    manifest, product = material(root)
    queries = []
    for case in manifest['cases']:
        batches = {}
        for mode in MODES:
            ids = candidate_ids(case, product, mode)
            pairs = [(case['query'], manifest['documents'][docid]) for docid in ids]
            start = time.perf_counter_ns()
            encoded = tokenizer.encode_batch(pairs)
            elapsed = (time.perf_counter_ns() - start) // 1000
            width = len(encoded[0].ids)
            batches[mode] = dict(ids=ids, width=width,
                                 input_ids=list(itertools.chain.from_iterable(e.ids for e in encoded)),
                                 attention_mask=list(itertools.chain.from_iterable(e.attention_mask for e in encoded)),
                                 tokenizationUs=elapsed,
                                 atTokenLimit=sum(sum(e.attention_mask) == 512 for e in encoded))
        queries.append(dict(qid=case['qid'], batches=batches))
    baseline.write_json(root / 'packed.json', dict(manifestSha256=product['manifestSha256'],
                        tokenizerSha256=sha, tokenizerInitUs=init, queries=queries))


def measure(root):
    manifest, product = material(root)
    packed_raw = (root / 'packed.json').read_bytes()
    packed = json.loads(packed_raw)
    scores = read(root / 'reranker.json')
    cases = manifest['cases']
    if (packed['manifestSha256'] != product['manifestSha256'] or
            scores['packedSha256'] != ranking.digest(packed_raw) or
            scores['modelSha256'] != ASSETS['model_quantized.onnx'][1] or
            scores['librarySha256'] != product['onnxLibrarySha256'] or
            packed['tokenizerSha256'] != ASSETS['tokenizer.json'][1] or
            [c['qid'] for c in cases] != [c['qid'] for c in packed['queries']]
            or [c['qid'] for c in cases] != [c['qid'] for c in scores['queries']]):
        raise ValueError('Reranker output did not use the recorded model and input tensors')
    logits = {mode: [] for mode in MODES}
    timings = {mode: [] for mode in MODES}
    for case, prepared, output in zip(cases, packed['queries'], scores['queries']):
        for mode in MODES:
            batch, result = prepared['batches'][mode], output['batches'][mode]
            ids, values = batch['ids'], result['logits']
            if (ids != candidate_ids(case, product, mode) or len(ids) != len(values)
                    or any(not math.isfinite(v) for v in values) or result['elapsedUs'] <= 0):
                raise ValueError('Invalid reranker candidate data')
            logits[mode].append(dict(zip(ids, values)))
            timings[mode].append(dict(qid=case['qid'], runtimeUs=result['elapsedUs'],
                                      tokenizationUs=batch['tokenizationUs'],
                                      paddedTokens=batch['width'] * len(ids),
                                      atTokenLimit=batch['atTokenLimit']))
    meta = {k: v for k, v in scores.items() if k != 'queries'}
    meta['tokenizerInitUs'] = packed['tokenizerInitUs']
    meta['tokenizerVersion'] = TOKENIZERS_VERSION
    return manifest, product, logits, timings, meta


def rank_logits(batches, cutoff=None):
    return [ranking.rank({docid: score for docid, score in logits.items()
                           if cutoff is None or score >= cutoff}) for logits in batches]


def select(cases, batches):
    def objective(summary):
        hit = summary['knownHitsAt3'] / summary['relevantQueries']
        empty = summary['nonRelevantQueriesEmpty'] / summary['nonRelevantQueries']
        return min(hit, empty), hit + empty, hit
    variants = [dict(cutoff=c, summary=ranking.evaluate(cases, rank_logits(batches, c))[0])
                for c in range(-12, 9)]
    return max(variants, key=lambda item: objective(item['summary'])), variants


def freeze(root, out):
    manifest, product, logits, _, meta = measure(root)
    if manifest['split'] != 'dev':
        raise ValueError('Calibrate only on the development split')
    winner, variants = select(manifest['cases'], logits['top6'])
    baseline.write_json(out, dict(evaluatorSha256=ranking.digest(Path(__file__).read_bytes()),
                        modelSha256=meta['modelSha256'], librarySha256=meta['librarySha256'],
                        firstStage={key: product[key] for key in ('model', 'modelFiles')},
                        devManifestSha256=product['manifestSha256'], selected=winner, devVariants=variants,
                        devSource=manifest['sourceSha256'], devDocumentIds=list(manifest['documents']),
                        devQueryIds=[case['qid'] for case in manifest['cases']]))
    print(winner)


def compare(root, selection_path, out):
    frozen_raw = selection_path.read_bytes()
    frozen = json.loads(frozen_raw)
    manifest, product, logits, timings, meta = measure(root)
    cases = manifest['cases']
    if (manifest['split'] != 'test' or manifest['selectionSha256'] != ranking.digest(frozen_raw)
            or frozen['evaluatorSha256'] != ranking.digest(Path(__file__).read_bytes())
            or any(frozen[key] != meta[key] for key in ('modelSha256', 'librarySha256'))
            or any(product[key] != value for key, value in frozen['firstStage'].items())
            or set(frozen['devDocumentIds']) & set(manifest['documents'])
            or set(frozen['devQueryIds']) & {c['qid'] for c in cases}):
        raise ValueError('Holdout or runtime differs from frozen calibration')
    all_ranks = {
        'production': [[hit['docid'] for hit in result['bge']['hits']] for result in product['judgedPools']],
        'bgeCosineWithoutGate': [ranking.rank(product['poolCosines'][case['qid']]) for case in cases],
        'crossAll': rank_logits(logits['all']),
        'crossTop6': rank_logits(logits['top6']),
        'crossTop6WithGate': rank_logits(logits['top6'], frozen['selected']['cutoff']),
    }
    results = {}
    for mode, ranks in all_ranks.items():
        summary, rows = ranking.evaluate(cases, ranks)
        results[mode] = dict(summary=summary, samples=rows)
        print(mode, summary)
    costs = {}
    for mode, rows in timings.items():
        elapsed = sorted(row['runtimeUs'] + row['tokenizationUs'] for row in rows)
        costs[mode] = dict(p50CombinedUs=statistics.median(elapsed), p95CombinedUs=elapsed[94],
                           pairsAtTokenLimit=sum(row['atTokenLimit'] for row in rows), rows=rows)
    bge_times = sorted(result['bge']['elapsedUs'] for result in product['judgedPools'])
    same_title_misses = []
    for index, (case, hits) in enumerate(zip(cases, all_ranks['production'])):
        if case['subset'] != 'relevant' or not hits or case['judgments'][hits[0]]:
            continue
        title, _, _ = hits[0].partition('#')
        if not any(grade and docid.partition('#')[0] == title
                   for docid, grade in case['judgments'].items()):
            continue
        same_title_misses.append(dict(qid=case['qid'], productionTop=hits[0],
                                      top1Recovered={mode: any(case['judgments'][docid] for docid in ranks[index][:1])
                                                     for mode, ranks in all_ranks.items()}))
    baseline.write_json(out, dict(selection=frozen, selectionSha256=ranking.digest(frozen_raw),
                        holdoutManifestSha256=product['manifestSha256'], holdoutSource=manifest['sourceSha256'],
                        holdoutCoverage=manifest['coverage'],
                        holdoutDocumentIds=list(manifest['documents']), session=meta,
                        crossEncoder=dict(revision=CONVERSION, files={
                            name: dict(bytes=size, sha256=sha) for name, (size, sha) in ASSETS.items()},
                            probeSha256=ranking.digest(PROBE.read_bytes())),
                        firstStage={key: product[key] for key in ('platform', 'model', 'modelFiles')},
                        bgeP95Us=bge_times[94], costs=costs, results=results,
                        sameTitleProductionTop1Misses=same_title_misses,
                        top6CandidateCeiling=sum(case['subset']=='relevant' and any(
                            case['judgments'][docid] for docid in batch) for case, batch in zip(cases, logits['top6']))))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    actions = parser.add_subparsers(dest='action', required=True)
    stage_args = actions.add_parser('stage')
    stage_args.add_argument('split', choices=('dev', 'test'))
    stage_args.add_argument('root', type=Path)
    stage_args.add_argument('--selection', type=Path)
    packed = actions.add_parser('pack')
    packed.add_argument('root', type=Path)
    packed.add_argument('model_dir', type=Path)
    fitting = actions.add_parser('freeze')
    fitting.add_argument('root', type=Path)
    fitting.add_argument('output', type=Path)
    comparative = actions.add_parser('compare')
    comparative.add_argument('root', type=Path)
    comparative.add_argument('selection', type=Path)
    comparative.add_argument('output', type=Path)
    args = parser.parse_args()
    if args.action == 'stage':
        if args.split == 'test' and args.selection is None:
            parser.error('test staging requires --selection')
        stage(args.split, args.root, args.selection)
    elif args.action == 'pack':
        pack(args.root, args.model_dir)
    elif args.action == 'freeze':
        freeze(args.root, args.output)
    else:
        compare(args.root, args.selection, args.output)


if __name__ == '__main__':
    main()
