#!/usr/bin/env python3
"""Stage fixed NoMIRACL Chinese test pools and score actual NianXia searches."""

import argparse
import gzip
import hashlib
import io
import json
import math
from pathlib import Path
import statistics
import time
import urllib.error
import urllib.request


REVISION = 'ecd08778d0426a5ca28ac99763b0c9ddc2c78e68'
BASE = f'https://huggingface.co/datasets/miracl/nomiracl/resolve/{REVISION}/data/chinese/'
FILES = {
    'corpus.jsonl.gz': 'd09a33559280fe5e7b4a6ce9330ff9e261906d1ef4bf991ea8c02d309657f9fa',
    'topics/test.relevant.tsv': '6a2dee5462a2247a2b52c49f76cfe6cdef472466814b43210a36a5a1cbf66550',
    'topics/test.non_relevant.tsv': '801868d6e5d8731ed53e0ebd34e70376bd353183b3609155381690dcf1bde100',
    'qrels/test.relevant.tsv': 'f4864a8b3801e54c2caa4e0c11719284da823bf5b59cf8ae81981552af4bb253',
    'qrels/test.non_relevant.tsv': '76a31e296e88a0fc7ac53f30bf78ac56e4428828f0c3334c4e1ad7e0d2c90ec0',
}
SIZES = {'relevant': (920, 36), 'non_relevant': (1375, 24)}


def read_public(name, *, checksums=FILES):
    limit = 9_000_000 if name.endswith('.gz') else 400_000
    for attempt in range(3):
        try:
            with urllib.request.urlopen(BASE + name, timeout=25) as response:
                data = response.read(limit + 1)
            break
        except urllib.error.HTTPError as error:
            error.close()
            if attempt == 2 or error.code not in (408, 429, 500, 502, 503, 504):
                raise RuntimeError(f'Public download failed with HTTP {error.code}: {name}') from None
        except (urllib.error.URLError, TimeoutError):
            if attempt == 2:
                raise RuntimeError(f'Public download failed after retry: {name}') from None
        time.sleep(attempt + 1)
    if len(data) > limit or hashlib.sha256(data).hexdigest() != checksums[name]:
        raise ValueError(f'Public source does not match the fixed digest: {name}')
    return data


def write_json(path, value):
    with path.open('x', encoding='utf-8') as out:
        json.dump(value, out, ensure_ascii=False, indent=2)
        out.write('\n')


def read_cases(subset, topics_data, qrels_data, *, source_queries=None):
    total = SIZES[subset][0] if source_queries is None else source_queries
    topics = {}
    for line in topics_data.decode().splitlines():
        qid, query = line.split('\t', 1)
        if qid in topics or not query.strip():
            raise ValueError(f'Invalid topic in {subset}')
        topics[qid] = query
    qrels = {qid: {} for qid in topics}
    for line in qrels_data.decode().splitlines():
        qid, _, docid, grade = line.split()
        if docid in qrels[qid] or grade not in ('0', '1'):
            raise ValueError(f'Invalid judgment in {subset}')
        qrels[qid][docid] = int(grade)
    if len(topics) != total or any(
        not 1 <= len(judgments) <= 10 or
        any(judgments.values()) != (subset == 'relevant')
        for judgments in qrels.values()
    ):
        raise ValueError(f'Judgments do not match the fixed test subset: {subset}')
    return [
        dict(subset=subset, qid=qid, query=topics[qid],
             judgments=dict(sorted(qrels[qid].items())))
        for qid in sorted(topics)
    ]


def load_documents(wanted):
    documents = {}
    with gzip.open(io.BytesIO(read_public('corpus.jsonl.gz')), 'rt', encoding='utf-8') as source:
        for line in source:
            row = json.loads(line)
            docid = row['docid']
            if docid in wanted:
                body = '\n'.join(v for v in (row['title'], row['text']) if v)
                if not row['text'].strip() or (docid in documents and documents[docid] != body):
                    raise ValueError('Invalid fixed corpus document')
                documents[docid] = body
    return documents


def stage(directory):
    directory.mkdir()
    all_cases = {subset: read_cases(subset, read_public(f'topics/test.{subset}.tsv'),
                                    read_public(f'qrels/test.{subset}.tsv'))
                 for subset in SIZES}
    wanted = {docid for group in all_cases.values() for case in group for docid in case['judgments']}
    documents = load_documents(wanted)
    cases, coverage = [], {}
    for subset, group in all_cases.items():
        # Incomplete official rows are excluded before sampling, never after inference.
        eligible = [case for case in group if documents.keys() >= case['judgments'].keys()]
        count = SIZES[subset][1]
        total = len(eligible)
        if total < count:
            raise ValueError('Not enough completely judged queries')
        coverage[subset] = dict(sourceQueries=len(group), eligibleQueries=total,
                                missingJudgments=sum(len(case['judgments'].keys() - documents.keys())
                                                     for case in group))
        cases.extend(eligible[(2 * i + 1) * total // (2 * count)] for i in range(count))
    selected = {docid for case in cases for docid in case['judgments']}
    write_json(directory / 'manifest.json', dict(dataset='miracl/nomiracl',
               config='chinese', split='test', revision=REVISION,
               sourceSha256=FILES, coverage=coverage, cases=cases,
               documents={docid: documents[docid] for docid in sorted(selected)}))
    print(f'Staged {len(cases)} Chinese queries and {len(selected)} unique judged passages')


def diagnose_cosines(rows, scores):
    if set(scores) != {row['qid'] for row in rows}:
        raise ValueError('Cosine diagnostics do not cover the complete judged test')
    ordered = {}
    for row in rows:
        qid = row['qid']
        values = scores[qid]
        if (row['keyword']['total'] != 0 or set(values) != set(row['judgments']) or
                any(not math.isfinite(v) or not -1 <= v <= 1 for v in values.values())):
            raise ValueError('Expected complete finite cosine-only values in each judged pool')
        ordered[qid] = sorted(values, key=lambda docid: (-values[docid], docid))
        actual = [docid for docid in ordered[qid] if values[docid] >= 0.60]
        if (len(actual) != row['bge']['total'] or
                actual[:3] != [hit['docid'] for hit in row['bge']['hits']]):
            raise ValueError('Reconstructed cosine does not match the actual product ranking')
    variants = []
    for cutoff in (None, 0.60, 0.65, 0.70, 0.75, 0.80, 0.85, 0.90, 0.95):
        found = empty = 0
        for row in rows:
            qid = row['qid']
            kept = [docid for docid in ordered[qid]
                    if cutoff is None or scores[qid][docid] >= cutoff]
            if row['subset'] == 'relevant':
                found += any(row['judgments'][docid] == 1 for docid in kept[:3])
            else:
                empty += not kept
        variants.append(dict(cutoff=cutoff, knownHitsAt3=found, nonRelevantQueriesEmpty=empty))
    return variants


def score(manifest, run):
    if manifest['revision'] != REVISION or manifest['sourceSha256'] != FILES:
        raise ValueError('Run does not match the fixed NoMIRACL source')
    cases = manifest['cases']
    relevant = [case for case in cases if case['subset'] == 'relevant']
    non_relevant = [case for case in cases if case['subset'] == 'non_relevant']
    if (len(relevant) != SIZES['relevant'][1] or
            len(non_relevant) != SIZES['non_relevant'][1] or
            len(relevant) + len(non_relevant) != len(cases) or
            len({case['qid'] for case in cases}) != len(cases)):
        raise ValueError('Expected the complete query set')
    corpus_docs = set(manifest['documents'])
    phases = {}
    for phase, expected_cases in [('judgedPools', relevant + non_relevant), ('sharedLibrary', relevant)]:
        results = run[phase]
        if [r['qid'] for r in results] != [c['qid'] for c in expected_cases]:
            raise ValueError(f'Query order or completeness changed: {phase}')
        audit = []
        for case, result in zip(expected_cases, results):
            labels = case['judgments']
            positives = {docid for docid, grade in labels.items() if grade == 1}
            if bool(positives) != (case['subset'] == 'relevant'):
                raise ValueError('Query subset differs from its judgments')
            row = dict(qid=case['qid'], subset=case['subset'], judgments=labels)
            for mode in ('keyword', 'bge'):
                response = result[mode]
                hits = response['hits']
                ids = [hit['docid'] for hit in hits]
                allowed = set(labels) if phase == 'judgedPools' else corpus_docs
                if (len(ids) > 3 or len(ids) != len(set(ids)) or not set(ids) <= allowed
                        or len(ids) != min(3, response['total'])
                        or response['total'] > len(allowed) or response['total'] < 0
                        or response['approximate'] != (mode == 'bge' and phase == 'sharedLibrary')
                        or response['elapsedUs'] <= 0):
                    raise ValueError('Invalid real search response')
                row[mode] = {**response,
                             'knownHitAt1': any(docid in positives for docid in ids[:1]),
                             'knownHitAt3': any(docid in positives for docid in ids),
                             'unjudgedTop3': sum(docid not in labels for docid in ids)}
            audit.append(row)
        aggregates = {}
        for mode in ('keyword', 'bge'):
            yes = [r[mode] for r in audit if r['subset'] == 'relevant']
            no = [r[mode] for r in audit if r['subset'] == 'non_relevant']
            timings = sorted(r[mode]['elapsedUs'] for r in audit)
            aggregates[mode] = dict(
                relevantQueries=len(yes), knownHitsAt1=sum(r['knownHitAt1'] for r in yes),
                knownHitsAt3=sum(r['knownHitAt3'] for r in yes),
                relevantQueryNoResults=sum(r['total'] == 0 for r in yes),
                queriesWithUnjudgedTop3=sum(r['unjudgedTop3'] > 0 for r in yes),
                nonRelevantQueries=len(no), nonRelevantQueriesWithResults=sum(r['total'] > 0 for r in no),
                medianUs=statistics.median(timings), p95Us=timings[math.ceil(len(timings) * .95) - 1],
            )
        phases[phase] = dict(aggregates=aggregates, samples=audit)
    if 'poolCosines' in run:
        phases['judgedPools']['cosineCutoffDiagnostic'] = diagnose_cosines(
            phases['judgedPools']['samples'], run['poolCosines'])
    for phase in phases.values():
        for row in phase['samples']:
            judgments = row.pop('judgments')
            row['judgedPassages'] = len(judgments)
            row['relevantPassages'] = sum(judgments.values())
            for mode in ('keyword', 'bge'):
                row[mode]['hits'] = [{**hit, 'humanGrade': judgments.get(hit['docid'])}
                                     for hit in row[mode]['hits']]
    return {**{k: v for k, v in manifest.items() if k not in ('cases', 'documents')},
            'uniqueDocuments': len(corpus_docs),
            **{k: v for k, v in run.items() if k not in phases}, **phases}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest='action', required=True)
    commands.add_parser('stage').add_argument('directory', type=Path)
    scoring = commands.add_parser('score')
    scoring.add_argument('directory', type=Path)
    scoring.add_argument('output', type=Path)
    args = parser.parse_args()
    if args.action == 'stage':
        stage(args.directory)
    else:
        manifest = (args.directory / 'manifest.json').read_bytes()
        run = json.loads((args.directory / 'local-retrieval.json').read_text(encoding='utf-8'))
        if hashlib.sha256(manifest).hexdigest() != run['manifestSha256']:
            raise ValueError('Recorded search run came from a different corpus manifest')
        write_json(args.output, score(json.loads(manifest), run))


if __name__ == '__main__':
    main()
