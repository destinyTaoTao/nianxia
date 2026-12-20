"""Check standard retrieval on all complete, individually judged Chinese test pools."""

import argparse
import hashlib
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / 'tool'))
import benchmark_chinese_retrieval as sources

PROBE = Path(__file__).with_name('nomiracl_probe_test.dart')
INPUT = 'd6e02add10fc005705fea8738c177bcd046a1c30aa0e98c715459a84d6e62745'
COUNTS = {'relevant': 877, 'non_relevant': 1375}


def require(ok, message):
    if not ok:
        raise ValueError(message)


def sha(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def stage(path):
    groups = {}
    for subset in COUNTS:
        groups[subset] = sources.read_cases(
            subset, sources.read_public(f'topics/test.{subset}.tsv'),
            sources.read_public(f'qrels/test.{subset}.tsv'))
    wanted = {key for group in groups.values() for row in group for key in row['judgments']}
    documents = sources.load_documents(wanted)
    cases = []
    for subset, group in groups.items():
        complete = [row for row in group if documents.keys() >= row['judgments'].keys()]
        require(len(complete) == COUNTS[subset], 'Eligible query count changed')
        cases.extend(complete)
    selected = {key for row in cases for key in row['judgments']}
    sources.write_json(path, dict(
        revision=sources.REVISION, sourceSha256=sources.FILES, cases=cases,
        documents={key: documents[key] for key in sorted(selected)}))
    require(sha(path) == INPUT, 'Public review set changed')
    print(len(cases), 'queries,', len(selected), 'passages,', sha(path))


def measure(path, output):
    require(sha(path) == INPUT, 'Unverified test manifest')
    require(not output.exists(), 'Choose a new receipt path')
    revision = subprocess.check_output(['git', 'rev-parse', 'HEAD'], text=True).strip()
    inputs = ['lib', 'assets', 'pubspec.yaml', 'pubspec.lock']
    subprocess.run(['git', 'diff', '--quiet', 'HEAD', '--', *inputs], check=True)
    require(not subprocess.check_output(
        ['git', 'ls-files', '--others', '--exclude-standard', '--', *inputs]), 'Unexpected app source')
    options = {key: str(Path(os.environ[key]).resolve(strict=True))
               for key in ('NIANXIA_BGE_FIXTURE', 'NIANXIA_BGE_DYLIB')}
    options.update(NIANXIA_JUDGED_INPUT=str(path.resolve()),
                   NIANXIA_JUDGED_OUT=str(output.resolve()), NIANXIA_JUDGED_REVISION=revision)
    # Load the same test in each checkout with that checkout's package config.
    with tempfile.TemporaryDirectory(dir='docs/validation', prefix='judged-') as work:
        test = Path(work) / PROBE.name
        test.write_bytes(PROBE.read_bytes())
        subprocess.run(['flutter', 'test', '--no-pub', '-r', 'expanded', str(test),
                        *(f'--dart-define={k}={v}' for k, v in options.items())], check=True)
    subprocess.run(['git', 'diff', '--quiet', revision, '--', *inputs], check=True)


def read_run(path, rows):
    run = json.loads(path.read_bytes())
    check = json.loads((PROBE.parent / 'candidate' / 'text.json').read_bytes())
    require(run['input'] == INPUT and run['platform'] == 'macos', 'Measurement input or OS')
    revision = run['revision']
    require(len(revision) == 40 and all(c in '0123456789abcdef' for c in revision),
            'Expected git revision')
    for key in ('model', 'modelFiles', 'onnxLibrarySha256', 'dartHttpAttempts'):
        require(run[key] == check[key], key)
    observed = run['results']
    require(len(observed) == len(rows), 'Incomplete run')
    for row, item in zip(rows, observed):
        pool = row['judgments']
        total, hits = item['total'], item['top3']
        require(row['qid'] == item['qid'] and type(total) is int and 0 <= total <= len(pool)
                and isinstance(hits, list) and len(hits) == len(set(hits)) == min(total, 3)
                and set(hits) <= pool.keys(), 'Invalid retrieval result')
    return run


def compare(path, old, new):
    require(sha(path) == INPUT, 'Unknown input')
    manifest = json.loads(path.read_bytes())
    rows = manifest['cases']
    require(manifest['sourceSha256'] == sources.FILES and len(rows) == sum(COUNTS.values()),
            'Unverified source')
    before = read_run(old, rows)
    after = read_run(new, rows)

    def measures(row, item):
        if row['subset'] == 'non_relevant':
            return {'anyNonRelevant': bool(item['total'])}
        grades = [row['judgments'][key] for key in item['top3']]
        return {'firstRelevant': bool(grades and grades[0]), 'top3Relevant': any(grades),
                'emptyDespiteRelevant': item['total'] == 0}

    summary = {key: after[key] for key in (
        'platform', 'model', 'modelFiles', 'onnxLibrarySha256', 'dartHttpAttempts')}
    summary.update(manifestSha256=INPUT, counts=COUNTS, judgments=sum(len(r['judgments']) for r in rows),
                   before=before['revision'], after=after['revision'],
                   resultSha256=[sha(old), sha(new)])
    metrics = {}
    for row, a, b in zip(rows, before['results'], after['results']):
        old_values, new_values = measures(row, a), measures(row, b)
        for name, previous in old_values.items():
            current = new_values[name]
            metric = metrics.setdefault(name, dict(before=0, after=0, added=[], removed=[]))
            metric['before'] += int(previous)
            metric['after'] += int(current)
            if previous != current:
                metric['added' if current else 'removed'].append(row['qid'])
    return dict(**summary, metrics=metrics)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest='op', required=True)
    for operation in ('stage', 'measure', 'compare'):
        command = commands.add_parser(operation)
        command.add_argument('input', type=Path)
        if operation == 'measure':
            command.add_argument('output', type=Path)
        if operation == 'compare':
            command.add_argument('before', type=Path)
            command.add_argument('after', type=Path)
    args = parser.parse_args()
    if args.op == 'stage':
        stage(args.input)
    elif args.op == 'measure':
        measure(args.input, args.output)
    else:
        report = compare(args.input, args.before, args.after)
        print(json.dumps(report, indent=2))


if __name__ == '__main__':
    main()
