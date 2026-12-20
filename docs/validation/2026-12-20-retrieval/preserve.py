"""Audit per-query changes in matched probe folders, including partial two-note hits."""
import argparse
import json
from pathlib import Path
import re

from compare import digest, receipt, require

SIZES = dict(text=1727, mixed=74, everyday=66, edge=85, orders=57,
             read=260, voice1=339, voice2=285, voice3=255, control=255)
MODES = ['confirmedUnfiltered', 'confirmedDateExact', 'unfiltered', 'dateExact', 'related']


def pairs(old, new):
    files = sorted(old.glob('*.json'))
    require(files and [p.name for p in files] == sorted(p.name for p in new.glob('*.json')),
            'Different probe files')
    raw = [f for f in files if f.name.startswith('input-')]
    require(len(files) == 2 * len(raw), 'Incomplete probe pairs')
    for src in raw:
        data = src.read_bytes()
        require(data == (new / src.name).read_bytes(), 'Different inputs')
        corpus = json.loads(data)
        ids = {x[0] for x in corpus['notes']}
        group = dict(path=src, file=src.name[6:], notes=len(ids), sourceSha256=digest(data))
        rows = corpus['queries']
        a, b = [receipt(group, folder)[1] for folder in (old, new)]
        require(len({r[0] for r in rows}) == len(rows) == len(a) == len(b), 'Incomplete queries')
        for (key, _, expected), left, right in zip(rows, a, b):
            label = f"{group['file']} {key}"
            require(set(expected) <= ids, label)
            for row in (left, right):
                require(row['id'] == key and row['expected'] == expected, label)
                for mode in MODES:
                    top, total = row[mode]['top3'], row[mode]['total']
                    require(type(total) is int and 0 <= total <= len(ids), label)
                    require(isinstance(top, list) and len(top) == len(set(top)) == min(total, 3)
                            and set(top) <= ids, label)
                require(row['unfiltered'] == row['dateExact'] and
                        row['confirmedUnfiltered'] == row['confirmedDateExact'], label)
            yield Path(group['file']).stem, key, set(expected), left, right


def summarize(old, new, count):
    result = dict(queries=0, answerable=0, completeTop3=[0, 0], annotatedTop3=[0, 0],
                  withoutAnswer=0, falseReturns=[0, 0], changes=[])
    for name, key, gold, a, b in pairs(old, new):
        result['queries'] += 1
        result['answerable' if gold else 'withoutAnswer'] += 1
        for mode in MODES:
            if a[mode] == b[mode]:
                continue
            before, after = a[mode]['top3'], b[mode]['top3']
            # Freeze this comparison to removal of entire unsupported results.
            # Positive changes need separate review too, even if net recall rises.
            require(mode != 'related' and not gold and before and not after,
                    f'Review {name} {key} {mode}')
            if mode == MODES[0]:
                result['changes'].append([name, key, before, after])
        for i, row in enumerate((a, b)):
            top = set(row[MODES[0]]['top3'])
            if gold:
                result['completeTop3'][i] += gold <= top
                result['annotatedTop3'][i] += len(top & gold)
            else:
                result['falseReturns'][i] += bool(top)
    require(result['queries'] == count, 'Unexpected query count')
    return result


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    for arg in ('old_prefix', 'new_prefix', 'before', 'after'):
        parser.add_argument(arg)
    args = parser.parse_args()
    for rev in (args.before, args.after):
        require(re.fullmatch('[a-f0-9]{40}', rev), 'Expected full revision')
    report = {}
    for tag, count in SIZES.items():
        paths = [Path(f'{prefix}-{tag}') for prefix in (args.old_prefix, args.new_prefix)]
        report[tag] = summarize(*paths, count)
    print(json.dumps(dict(before=args.before, after=args.after, modesCompared=MODES,
                          confirmedUnfiltered=report), indent=2))


if __name__ == '__main__':
    main()
