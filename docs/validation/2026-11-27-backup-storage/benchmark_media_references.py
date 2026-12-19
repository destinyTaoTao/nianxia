#!/usr/bin/env python3
"""Measure the media reference query on a disposable SQLite database."""
import json
from pathlib import Path
import sqlite3
from statistics import median
from tempfile import TemporaryDirectory
from time import perf_counter

QUERY = "SELECT 1 FROM records WHERE audio=? LIMIT 1"
INDEX = "CREATE INDEX records_audio ON records(audio) WHERE audio IS NOT NULL"


def audio_name(index):
    return f"{index:08}-0000-4000-8000-000000000000.wav"


def measure(connection, names):
    plan = connection.execute(f"EXPLAIN QUERY PLAN {QUERY}", (names[0],)).fetchone()[3]
    trials = []
    for _ in range(3):
        started = perf_counter()
        hits = sum(connection.execute(QUERY, (name,)).fetchone() is not None for name in names)
        trials.append((perf_counter() - started) * 1000)
        if hits != 64:
            raise AssertionError(f"Expected 64 references, got {hits}")
    return {"plan": plan, "median_ms": round(median(trials), 3)}


def benchmark(size):
    with TemporaryDirectory(prefix="nx-media-references-") as root:
        path = Path(root) / "records.sqlite"
        connection = sqlite3.connect(path)
        try:
            connection.execute("PRAGMA cache_size=-2048")
            connection.execute(
                "CREATE TABLE records(id TEXT PRIMARY KEY, body TEXT NOT NULL, audio TEXT)"
            )
            connection.executemany(
                "INSERT INTO records VALUES(?,?,?)",
                (
                    (f"record-{i:06}", "合成记录" * 50, audio_name(i) if i % 4 == 0 else None)
                    for i in range(size)
                ),
            )
            connection.commit()
            names = [audio_name(i) for i in range(size - 256, size + 192) if i >= size or i % 4 == 0]
            before = measure(connection, names)
            bytes_before = path.stat().st_size
            started = perf_counter()
            connection.execute(INDEX)
            connection.commit()
            index_build_ms = (perf_counter() - started) * 1000
            return {
                "records": size,
                "audio": size // 4,
                "probes": len(names),
                "before": before,
                "after": measure(connection, names),
                "index_build_ms": round(index_build_ms, 3),
                "index_bytes_added": path.stat().st_size - bytes_before,
            }
        finally:
            connection.close()


if __name__ == "__main__":
    print(json.dumps({
        "sqlite": sqlite3.sqlite_version,
        "cases": [benchmark(size) for size in (10_000, 100_000)],
    }, indent=2))
