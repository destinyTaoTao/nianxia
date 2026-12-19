"""Freeze a six-passage shortlist on the development split, then verify it."""
import argparse
import itertools
import json
import math
from pathlib import Path

from tool import benchmark_chinese_ranking as ranking
from tool import benchmark_chinese_reranker as reranker
from tool.benchmark_chinese_retrieval import write_json

RULES = tuple(itertools.product(('prompt', 'plain', 'hybrid', 'union'), (0, 1, 2)))
MODES = ('baseline', 'singleBatch', 'lengthBuckets')


def aligned(*items):
    if len({len(item) for item in items}) != 1:
        raise ValueError('Misaligned input rows')
    return zip(*items)


def raw_batches(root):
    manifest, product, logits, _, metadata = reranker.measure(root)
    return manifest, product, logits, metadata


def orders(manifest, product):
    for case in manifest['cases']:
        key = case['qid']
        prompt = ranking.rank(product['poolCosines'][key])
        plain = ranking.rank(product['poolCosinesWithoutInstruction'][key])
        if set(prompt) != set(plain) or any(
                not math.isfinite(v) for v in product['poolCosinesWithoutInstruction'][key].values()):
            raise ValueError('Incomplete unprompted BGE scores')
        bodies = {docid: manifest['documents'][docid] for docid in prompt}
        scores, _ = ranking.lexical(case['query'], bodies)
        lexical = ranking.rank(scores, positive_only=True)
        coarse = {doc: 0.75 / (20 + index) for index, doc in enumerate(plain, 1)}
        for index, doc in enumerate(lexical, 1):
            coarse[doc] += 0.25 / (20 + index)
        hybrid = ranking.rank(coarse)
        union = list(dict.fromkeys(prompt[:4] + lexical[:2] + prompt))
        yield {'prompt': prompt[:6], 'plain': plain[:6], 'hybrid': hybrid[:6],
               'union': union[:6]}


def rerank(ids, logits, prior_weight=0, cutoff=None):
    selected = ranking.rank({doc: logits[doc] for doc in ids
                             if cutoff is None or logits[doc] >= cutoff})
    if not prior_weight:
        return selected
    prior = {doc: index for index, doc in enumerate(ids, 1)}
    return ranking.rank({doc: (4 - prior_weight) / (10 + index)
                         + prior_weight / (10 + prior[doc])
                         for index, doc in enumerate(selected, 1)})


def summary(cases, lists):
    return ranking.evaluate(cases, lists)[0]


def choose(root, output):
    manifest, product, logits, metadata = raw_batches(root)
    if manifest['split'] != 'dev':
        raise ValueError('Select only on the development split')
    cases = manifest['cases']
    choices = list(orders(manifest, product))
    options = []
    for source, prior in RULES:
        lists = [rerank(ids[source], score, prior)
                 for ids, score in aligned(choices, logits['all'])]
        options.append({'source': source, 'priorWeight': prior,
                        'metrics': summary(cases, lists)})
    best = max(options, key=lambda r: (r['metrics']['knownHitsAt3'],
                                      r['metrics']['knownHitsAt1']))
    source, prior = best['source'], best['priorWeight']
    calibration = []
    for threshold in range(-12, 9):
        counts = summary(cases, [rerank(ids[source], score, prior, threshold)
                                 for ids, score in aligned(choices, logits['all'])])
        calibration.append({'cutoff': threshold, 'metrics': counts})

    def balance(row):
        counts = row['metrics']
        hit = counts['knownHitsAt3'] / counts['relevantQueries']
        empty = counts['nonRelevantQueriesEmpty'] / counts['nonRelevantQueries']
        return min(hit, empty), hit + empty, hit

    write_json(output, {'schemaVersion': 1, 'sourceManifestSha256': product['manifestSha256'],
                        'evaluatorSha256': ranking.digest(Path(__file__).read_bytes()),
                        'firstStageModel': product['model'], 'firstStageFiles': product['modelFiles'],
                        'modelSha256': metadata['modelSha256'], 'librarySha256': metadata['librarySha256'],
                        'queries': [case['qid'] for case in cases],
                        'documents': sorted(manifest['documents']), 'selected': best,
                        'options': options, 'gate': max(calibration, key=balance)})
    print(best, max(calibration, key=balance))


def check_frozen(manifest, product, metadata, selection):
    if (manifest['split'] != 'test' or
            selection['evaluatorSha256'] != ranking.digest(Path(__file__).read_bytes()) or
            selection['modelSha256'] != metadata['modelSha256'] or
            selection['librarySha256'] != metadata['librarySha256'] or
            selection['firstStageModel'] != product['model'] or
            selection['firstStageFiles'] != product['modelFiles'] or
            set(selection['queries']) & {case['qid'] for case in manifest['cases']} or
            set(selection['documents']) & set(manifest['documents'])):
        raise ValueError('Holdout disagrees with the frozen evaluation')


def select_rows(batch, wanted):
    ids, width = batch['ids'], batch['width']
    rows = {}
    for doc in wanted:
        index = ids.index(doc) * width
        mask = batch['attention_mask'][index:index + width]
        length = sum(mask)
        if not 1 <= length <= width or mask != [1] * length + [0] * (width - length):
            raise ValueError('Expected right-padded nonempty inputs')
        rows[doc] = batch['input_ids'][index:index + length]
    return rows


def pad(rows, ids):
    width = max(len(rows[key]) for key in ids)
    tokens, attention = [], []
    for key in ids:
        length = len(rows[key])
        tokens.extend(rows[key] + [1] * (width - length))
        attention.extend([1] * length + [0] * (width - length))
    return dict(ids=ids, width=width, input_ids=tokens, attention_mask=attention)


def holdout(root, selection_path, output):
    selection = reranker.read(selection_path)
    manifest, product, logits, meta = raw_batches(root)
    check_frozen(manifest, product, meta, selection)
    previous = reranker.read(root / 'packed.json')
    source = selection['selected']['source']
    prepared = []
    for case, ids, packed in aligned(manifest['cases'], list(orders(manifest, product)),
                                      previous['queries']):
        baseline, chosen = ids['prompt'], ids[source]
        rows = select_rows(packed['batches']['all'], set(baseline + chosen))
        by_length = sorted(chosen, key=lambda doc: (len(rows[doc]), doc))
        # Compare one padded batch with two contiguous groups of three.
        prepared.append(dict(qid=case['qid'], batches={
            'baseline': [pad(rows, baseline)],
            'singleBatch': [pad(rows, chosen)],
            'lengthBuckets': [pad(rows, by_length[:3]), pad(rows, by_length[3:])],
        }))
    write_json(output, {'manifestSha256': product['manifestSha256'],
                        'selectionSha256': ranking.digest(selection_path.read_bytes()),
                        'librarySha256': meta['librarySha256'],
                        'modelSha256': meta['modelSha256'], 'queries': prepared})
    prior = selection['selected']['priorWeight']
    estimated = [rerank(ids[source], score, prior) for ids, score in
                 aligned(list(orders(manifest, product)), logits['all'])]
    print('Cached full-batch counterfactual', summary(manifest['cases'], estimated))


def percentile(values, p):
    return sorted(values)[max(0, math.ceil(len(values) * p) - 1)]


def review(root, selection_path, inputs, outputs, report):
    selection = reranker.read(selection_path)
    devices = reranker.read(outputs)
    prepared = reranker.read(inputs)
    manifest, product, _, meta = raw_batches(root)
    check_frozen(manifest, product, meta, selection)
    cases = manifest['cases']
    if (prepared['selectionSha256'] != ranking.digest(selection_path.read_bytes()) or
            prepared['manifestSha256'] != product['manifestSha256'] or
            devices['packedSha256'] != ranking.digest(inputs.read_bytes()) or
            any(devices[k] != meta[k] for k in ('modelSha256', 'librarySha256'))):
        raise ValueError('Measured data does not match the frozen probe')
    results = {mode: [] for mode in MODES}
    gated = {mode: [] for mode in MODES}
    time = {mode: [] for mode in MODES}
    tokens = {mode: [] for mode in MODES}
    agreement = 0
    for case, packed, measured in aligned(cases, prepared['queries'], devices['queries']):
        if not case['qid'] == packed['qid'] == measured['qid']:
            raise ValueError('Misaligned query output')
        for mode in MODES:
            chosen = packed['batches'][mode]
            ids = [doc for batch in chosen for doc in batch['ids']]
            actual = measured['batches'][mode]
            if ids != actual['ids'] or len(ids) != 6 or len(set(ids)) != 6:
                raise ValueError('Unexpected measured candidate IDs')
            logits = dict(aligned(ids, actual['logits']))
            if not all(math.isfinite(v) for v in logits.values()) or actual['elapsedUs'] <= 0:
                raise ValueError('Invalid inference measurements')
            prior_ids = packed['batches']['singleBatch'][0]['ids'] if mode != 'baseline' else ids
            prior = selection['selected']['priorWeight'] if mode != 'baseline' else 0
            threshold = selection['gate']['cutoff'] if mode != 'baseline' else 5
            results[mode].append(rerank(prior_ids, logits, prior))
            gated[mode].append(rerank(prior_ids, logits, prior, threshold))
            time[mode].append(actual['elapsedUs'])
            tokens[mode].append(sum(batch['width'] * len(batch['ids']) for batch in chosen))
        agreement += results['singleBatch'][-1][:3] == results['lengthBuckets'][-1][:3]
    table = {}
    for mode in MODES:
        table[mode] = {
            'unfiltered': summary(cases, results[mode]), 'gated': summary(cases, gated[mode]),
            'paddedTokensP50': percentile(tokens[mode], .50),
            'paddedTokensP95': percentile(tokens[mode], .95),
            'inferenceUsP50': percentile(time[mode], .50), 'inferenceUsP95': percentile(time[mode], .95),
        }
    actual = [[item['docid'] for item in row['bge']['hits']] for row in product['judgedPools']]
    write_json(report, {
        'schemaVersion': 1, 'manifestSha256': product['manifestSha256'],
        'selectionSha256': prepared['selectionSha256'], 'benchmarkSha256': devices['packedSha256'],
        'modelSha256': meta['modelSha256'], 'librarySha256': meta['librarySha256'],
        'selected': selection['selected'], 'gate': selection['gate'],
        'production': summary(cases, actual), 'measurements': table,
        'sameTop3OrderForBucketedBatches': agreement,
        'queryCount': len(cases), 'probeSha256': devices['probeSha256'],
        'rows': [{'qid': case['qid'], 'production': actual[index],
                  'top3': {mode: results[mode][index][:3] for mode in MODES},
                  'gatedTop3': {mode: gated[mode][index][:3] for mode in MODES},
                  'elapsedUs': {mode: time[mode][index] for mode in MODES}}
                 for index, case in enumerate(cases)],
    })
    print(json.dumps(table, ensure_ascii=False))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest='step', required=True)
    for key, operands in [('choose', ('dev', 'selection')),
                          ('holdout', ('test', 'selection', 'packed')),
                          ('review', ('test', 'selection', 'packed', 'output', 'report'))]:
        command = commands.add_parser(key)
        for operand in operands:
            command.add_argument(operand, type=Path)
    args = vars(parser.parse_args())
    action = {'choose': choose, 'holdout': holdout, 'review': review}[args.pop('step')]
    action(*args.values())


if __name__ == '__main__':
    main()
