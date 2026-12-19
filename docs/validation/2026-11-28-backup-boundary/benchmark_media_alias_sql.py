"""Compare one-at-a-time and batched case-folded SQLite reference lookups."""

import json
import sqlite3
import statistics
import time


def individually(db, names):
    return {
        name for name in names if db.execute(
            'SELECT 1 FROM records WHERE audio=? COLLATE NOCASE LIMIT 1',
            (name,),
        ).fetchone()
    }


def batch(db, names):
    slots = ','.join('?' for _ in names)
    return {row[0] for row in db.execute(f'''
        SELECT DISTINCT lower(audio) AS folded
        FROM records WHERE audio IS NOT NULL AND lower(audio) IN ({slots})
    ''', names)}


def main():
    reference_count = 100_000
    names = [f'missing-{i:04d}.wav' for i in range(64)]
    db = sqlite3.connect(':memory:')
    try:
        db.execute('CREATE TABLE records (audio TEXT)')
        db.execute('CREATE INDEX records_audio ON records(audio) WHERE audio IS NOT NULL')
        db.executemany('INSERT INTO records(audio) VALUES(?)', (
            (f'ref-{index:06d}.wav',) for index in range(reference_count)
        ))
        db.execute("INSERT INTO records VALUES('LEGACY.wav')")
        assert individually(db, ['legacy.wav']) == batch(db, ['legacy.wav'])
        samples = {operation.__name__: [] for operation in (individually, batch)}
        for operation in (individually, batch, batch, individually) * 3:
            start = time.perf_counter_ns()
            assert operation(db, names) == set()
            samples[operation.__name__].append((time.perf_counter_ns()-start) / 1_000_000)
        print(json.dumps({
            'sqliteVersion': sqlite3.sqlite_version,
            'references': reference_count + 1,
            'candidates': len(names),
            'elapsedMs': samples,
            'medianMs': {label: statistics.median(values) for label, values in samples.items()},
        }, indent=2))
    finally:
        db.close()


if __name__ == '__main__':
    main()
