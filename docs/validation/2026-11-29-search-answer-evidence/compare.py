"""Compare product receipts for a frozen notebook, preserving each prior hit."""

import argparse
from hashlib import sha256
import json
from pathlib import Path


def compare(corpus_bytes, before_bytes, after_bytes, hard_negatives):
    corpus = json.loads(corpus_bytes)
    before, after = (json.loads(v) for v in (before_bytes, after_bytes))
    digest = sha256(corpus_bytes).hexdigest()
    source_ids = {note_id for note_id, _ in corpus['notes']}
    metadata = ['schemaVersion', 'model', 'modelFiles', 'onnxLibrarySha256', 'platform']
    if not (
        before['corpusSha256'] == after['corpusSha256'] == digest
        and before['dartHttpAttempts'] == after['dartHttpAttempts'] == 0
        and before['notes'] == after['notes'] == len(source_ids) == len(corpus['notes'])
        and all(before[key] == after[key] for key in metadata)
        and len(before['queries']) == len(after['queries']) == len(corpus['queries'])
    ):
        raise ValueError('Corpus, model or runtime differs between receipts')

    changed = []
    groups = {'answerable': [], 'conflict': [], 'nearTopic': [], 'unrelated': []}
    loss = []
    new_unrelated = []
    for (query_id, _, gold), baseline, product in zip(
        corpus['queries'], before['queries'], after['queries']
    ):
        if (
            query_id != baseline['id'] or query_id != product['id']
            or gold != baseline['expected'] or gold != product['expected']
            or baseline['queryForms'] != product['queryForms']
            or baseline['unthresholdedTop3'] != product['unthresholdedTop3']
        ):
            raise ValueError(f'Query, label or score drift at {query_id}')

        def page(row):
            result = row['confirmedUnfiltered']
            if (
                result != row['confirmedDateExact']
                or len(result['top3']) != min(3, result['total'])
                or len(set(result['top3'])) != len(result['top3'])
                or not set(result['top3']) <= source_ids
            ):
                raise ValueError(f'Ordinary and dated product output mismatch at {query_id}')
            return result

        old, new = page(baseline), page(product)
        requested = set(gold)
        if query_id.startswith('q'):
            group = 'answerable'
        elif query_id.startswith('c'):
            group = 'conflict'
        elif int(query_id[1:]) <= hard_negatives:
            group = 'nearTopic'
        else:
            group = 'unrelated'
        already_hit = requested <= set(old['top3']) if gold else bool(old['top3'])
        still_hits = requested <= set(new['top3']) if gold else bool(new['top3'])
        groups[group].append((query_id, already_hit, still_hits))
        if gold and already_hit and not still_hits:
            loss.append(query_id)
        if group == 'unrelated' and not already_hit and still_hits:
            new_unrelated.append(query_id)
        if old != new:
            changed.append({'id': query_id, 'group': group, 'before': old, 'after': new})
    metrics = {
        k: {'before': sum(v[1] for v in rows), 'after': sum(v[2] for v in rows),
            'total': len(rows), 'newlyEmpty': [v[0] for v in rows if v[1] and not v[2]]}
        for k, rows in groups.items()
    }
    result = {
        'corpusSha256': digest,
        'baselineReceiptSha256': sha256(before_bytes).hexdigest(),
        'productReceiptSha256': sha256(after_bytes).hexdigest(),
        'model': before['model'], 'queries': len(corpus['queries']),
        'ordinaryAndDatedMatch': True, 'dartHttpAttempts': 0,
        'metrics': metrics, 'previouslySuccessfulLost': loss,
        'newUnrelatedFalseReturns': new_unrelated, 'changedQueries': changed,
    }
    result['passesSelection'] = (
        not loss and not new_unrelated
        and metrics['nearTopic']['after'] < metrics['nearTopic']['before']
    )
    return result


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    for name in ('corpus', 'before', 'after'):
        parser.add_argument(name, type=Path)
    parser.add_argument('hard_negatives', type=int)
    args = parser.parse_args()
    print(json.dumps(compare(args.corpus.read_bytes(), args.before.read_bytes(),
                             args.after.read_bytes(), args.hard_negatives),
                     ensure_ascii=False, indent=2))
