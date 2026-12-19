"""Verify real Notebook.searchPage outputs against the frozen rule receipt."""

import argparse
from hashlib import sha256
import json
from pathlib import Path


def verify(frozen, report, product):
    if (
        frozen['evaluatorSha256'] != report['evaluatorSha256']
        or frozen['thresholds'] != report['thresholds']
        or report['corpusSha256'] != product['corpusSha256']
        or product['dartHttpAttempts'] != 0
        or [r['id'] for r in report['queries']] != [r['id'] for r in product['queries']]
    ):
        raise ValueError('Product receipt has different inputs or frozen rules')
    changes = []
    rule = frozen['selection']
    for expected, actual in zip(report['queries'], product['queries']):
        baseline = actual['unfiltered']
        wanted = expected[rule]
        if baseline['top3'] != expected['default'] or actual['dateExact'] != baseline:
            raise ValueError(f'Baseline changed for {actual["id"]}')
        final = {'top3': wanted, 'total': baseline['total'] if baseline['top3'] else len(wanted)}
        if actual['confirmedUnfiltered'] != final or actual['confirmedDateExact'] != final:
            raise ValueError(f'Product differs from frozen result for {actual["id"]}')
        if wanted != baseline['top3']:
            changes.append(actual['id'])
    return {
        'queriesVerified': len(product['queries']),
        'changedQueries': changes,
        'model': product['model'],
        'modelFiles': product['modelFiles'],
        'onnxLibrarySha256': product['onnxLibrarySha256'],
        'dartHttpAttempts': product['dartHttpAttempts'],
        'platform': product['platform'],
    }


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    for name in ('frozen', 'comparison', 'product'):
        parser.add_argument(name, type=Path)
    args = parser.parse_args()
    receipt = args.product.read_bytes()
    result = verify(json.loads(args.frozen.read_bytes()),
                    json.loads(args.comparison.read_bytes()), json.loads(receipt))
    result['productReceiptSha256'] = sha256(receipt).hexdigest()
    print(json.dumps(result, ensure_ascii=False, indent=2))
