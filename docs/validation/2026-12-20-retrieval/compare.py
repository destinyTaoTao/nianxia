"""Replay and compare the pinned Mandarin retrieval probes from two checkouts."""

import argparse
import hashlib
import json
import os
from pathlib import Path
import subprocess


VALIDATION = Path(__file__).resolve().parents[1]
PROBE = Path("docs/validation/2026-11-29-notebook-retrieval/notebook_probe_test.dart")
BENCHMARK = json.loads(
    (VALIDATION / "2026-12-19-voice-memos/quality-results.json").read_text()
)
MANIFEST = BENCHMARK["search"]
RESERVED = {
    "file": "2026-12-20-retrieval/held-out.json",
    "sourceSha256": "e43da6550dabf0fbbe6ad35fa3f4ab40c737b734fdf365f6230f42abfde35617",
    "notes": 58,
    "cases": [48, 5, 48, 12],
    "firstUnrelatedId": "n49",
}
FIELD_CHECK = {
    "file": "2026-12-20-retrieval/field-check.json",
    "sourceSha256": "d30b422ec7609a6215d841a8baf3cd047da7edfdca31c2c1f59db8c267a5f40f",
    "notes": 50,
    "cases": [40, 5, 40, 10],
    "firstUnrelatedId": "n41",
}
BOUNDARIES = {
    "file": "2026-12-20-retrieval/boundaries.json",
    "sourceSha256": "6a93ff0f6f519594e18e64272d59cfaf4571de9b2569926c7ad40a228796d2be",
    "notes": 44,
    "cases": [36, 4, 36, 9],
    "firstUnrelatedId": "n37",
}
MIXED_VALUES = {
    "file": "2026-12-20-retrieval/mixed-values.json",
    "sourceSha256": "936c818705d5ac0c31d1c0d981f74707cf3617b01c8e7dd9e43d53366b4f5ee8",
    "notes": 36,
    "cases": [32, 2, 32, 8],
    "firstUnrelatedId": "n33",
}
EVERYDAY = {
    "file": "2026-12-20-retrieval/everyday.json",
    "sourceSha256": "8d3ddf1e4476afdf2f73b18b3de3dc9270ed5e38df6f93323851ed643fe66564",
    "notes": 34,
    "cases": [28, 3, 28, 7],
    "firstUnrelatedId": "n29",
}
ORDERS = {
    "file": "2026-12-20-retrieval/orders.json",
    "sourceSha256": "b98e1ce2774e0cde242758c305b66fff31cd7ae3357d8daced71685871258ad9",
    "notes": 30,
    "cases": [24, 3, 24, 6],
    "firstUnrelatedId": "n25",
}
GROUPS = [*MANIFEST["corpora"], RESERVED]


def require(valid, message):
    if not valid:
        raise ValueError(message)


def digest(data):
    return hashlib.sha256(data).hexdigest()


def inputs(group):
    raw = group.get("path", VALIDATION / group["file"]).read_bytes()
    require(digest(raw) == group["sourceSha256"], group["file"])
    if "probeIdMapping" in group:
        corpus = json.loads(raw)
        for row in corpus["queries"]:
            row[0] = group["probeIdMapping"].get(row[0], row[0])
        raw = (json.dumps(corpus, ensure_ascii=False, indent=2) + "\n").encode()
        require(digest(raw) == group["mappedInputSha256"], "probe mapping")
    return raw


def name(group):
    return group["file"].replace("/", "_")


def measure(folder, groups=GROUPS):
    # Run in the checkout being measured. Inputs belong to this script, so
    # both code revisions see exactly the same independently frozen files.
    require(PROBE.is_file(), "run from the root of the checkout being tested")
    options = {
        key: str(Path(os.environ[key]).resolve(strict=True))
        for key in ("NIANXIA_BGE_FIXTURE", "NIANXIA_BGE_DYLIB")
    }
    for flag in (
        "MEASURE_ANSWER_EVIDENCE",
        "VERIFY_DEFAULT_CONFIRMATION",
        "VALIDATE_RELATED_FOR_ALL",
        "VALIDATE_RELATED_BGE",
    ):
        options["NIANXIA_" + flag] = "true"
    output = folder.resolve()
    output.mkdir(parents=True, exist_ok=False)
    for group in groups:
        path = output / ("input-" + name(group))
        path.write_bytes(inputs(group))
        options["NIANXIA_NOTEBOOK_PROBE_INPUT"] = str(path)
        options["NIANXIA_NOTEBOOK_PROBE_OUT"] = str(output / name(group))
        subprocess.run(
            [
                "flutter", "test", "--no-pub", "-r", "expanded", str(PROBE),
                *(f"--dart-define={k}={v}" for k, v in options.items()),
            ],
            check=True,
        )


def category(key, group):
    if key.startswith("q"):
        return 0
    if key.startswith("c"):
        return 1
    require(key.startswith("n"), key)
    first = int(group["firstUnrelatedId"][1:])
    return 3 if first <= int(key[1:]) < first + group["cases"][3] else 2


def receipt(group, folder):
    raw = (folder / name(group)).read_bytes()
    data = json.loads(raw)
    require(data["schemaVersion"] == 1 and data["platform"] == "macos", "runtime")
    require(data["corpusSha256"] == digest(inputs(group)), name(group))
    for key in ("model", "modelFiles", "onnxLibrarySha256", "dartHttpAttempts"):
        require(data[key] == MANIFEST[key], key)
    require(data["notes"] == group["notes"], "record count")
    return digest(raw), data["queries"]


def blank():
    return {
        "cases": [0] * 4,
        "before": [0] * 4,
        "after": [0] * 4,
        "related": [0] * 4,
        "firstHitOnSingleAnswer": [0, 0],
        "nonGoldEntriesOnKnownQueries": [0, 0],
    }


def positive(answer, hits):
    return set(answer) <= set(hits) if answer else bool(hits)


def compare(group, baseline, candidate):
    old_hash, old = receipt(group, baseline)
    new_hash, new = receipt(group, candidate)
    corpus = json.loads(inputs(group))
    ids = {row[0] for row in corpus['notes']}
    require(len(ids) == group['notes'], 'duplicate record id')
    queries = corpus['queries']
    require(len({row[0] for row in queries}) == len(queries), 'duplicate query id')
    require(len(queries) == len(old) == len(new), "question count")
    if "receiptSha256" in group:
        require(old_hash == group["receiptSha256"], "baseline " + group["file"])
    metrics = blank()
    changes = {"better": [], "worse": [], "lostExpected": [], "newNonGold": []}
    categories = ("singleMiss", "versionMiss", "nearFalse", "unrelatedFalse")
    remaining = {key: [] for key in categories}
    for (key, _, gold), a, b in zip(queries, old, new):
        label = group["file"] + " " + key
        require(a["id"] == b["id"] == key, label)
        require(a["expected"] == b["expected"] == gold, label)
        for field in ("unthresholdedTop3", "expectedCosines", "related"):
            require(a[field] == b[field], label + " " + field)
        kind = category(key, group)
        require(len(gold) == (1, 2, 0, 0)[kind] and set(gold) <= ids, label)
        for row in (a, b):
            for mode in ("unfiltered", "confirmedUnfiltered", "related"):
                top = row[mode]["top3"]
                total = row[mode]["total"]
                require(0 <= total <= len(ids), label + " total")
                require(len(set(top)) == len(top) == min(total, 3), label + " ranks")
                require(set(top) <= ids, label + " source")
        metrics["cases"][kind] += 1
        metrics["related"][kind] += positive(gold, b["related"]["top3"])
        for index, (mode, row) in enumerate((("before", a), ("after", b))):
            require(row["dateExact"] == row["unfiltered"], label + " dates")
            require(
                row["confirmedDateExact"] == row["confirmedUnfiltered"],
                label + " confirmed dates",
            )
            hits = row["confirmedUnfiltered"]["top3"]
            metrics[mode][kind] += positive(gold, hits)
            if kind == 0:
                metrics["firstHitOnSingleAnswer"][index] += hits[:1] == gold
            if gold:
                metrics["nonGoldEntriesOnKnownQueries"][index] += len(
                    set(hits) - set(gold)
                )
        previous = a["confirmedUnfiltered"]["top3"]
        current = b["confirmedUnfiltered"]["top3"]
        if positive(gold, current) != bool(gold):
            remaining[categories[kind]].append(key)
        if positive(gold, previous) != positive(gold, current):
            better = positive(gold, current) == bool(gold)
            changes["better" if better else "worse"].append(key)
        if (set(previous) - set(current)) & set(gold):
            changes["lostExpected"].append(key)
        if gold and set(current) - set(previous) - set(gold):
            changes["newNonGold"].append(key)
    require(metrics["cases"] == group["cases"], group["file"])
    if "default" in group:
        require(metrics["before"] == group["default"], group["file"])
        require(metrics["related"] == group["related"], group["file"])
    return {
        "file": group["file"],
        "sourceSha256": group["sourceSha256"],
        "receiptSha256": [old_hash, new_hash],
        **metrics,
        **({"remaining": remaining} if "receiptSha256" not in group else {}),
        **{key: value for key, value in changes.items() if value},
    }


def report(baseline, candidate, include_field=False):
    all_rows = [compare(g, baseline, candidate) for g in GROUPS]
    held = all_rows.pop()
    totals = blank()
    for row in all_rows:
        for field, values in totals.items():
            for i, value in enumerate(row[field]):
                values[i] += value
    return {
        **{key: MANIFEST[key] for key in (
            "model", "modelFiles", "onnxLibrarySha256", "dartHttpAttempts",
            "modeOrder",
        )},
        "regression": totals,
        "heldOut": held,
        **({"fieldCheck": compare(FIELD_CHECK, baseline, candidate)} if include_field else {}),
        "groups": all_rows,
    }


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    samples = parser.add_mutually_exclusive_group()
    samples.add_argument("--include-field", action="store_true", help="also replay the second sample")
    samples.add_argument("--boundaries", dest="sample", action="store_const", const=BOUNDARIES,
                         help="only replay the third sample")
    samples.add_argument("--mixed-values", dest="sample", action="store_const", const=MIXED_VALUES,
                         help="only replay the fourth sample")
    samples.add_argument("--everyday", dest="sample", action="store_const", const=EVERYDAY,
                         help="only replay the fifth sample")
    samples.add_argument("--orders", dest="sample", action="store_const", const=ORDERS,
                         help="only replay the order and unit-price sample")
    commands = parser.add_subparsers(dest="operation", required=True)
    commands.add_parser("measure").add_argument("output", type=Path)
    diff = commands.add_parser("compare")
    diff.add_argument("baseline", type=Path)
    diff.add_argument("candidate", type=Path)
    args = parser.parse_args()
    sample = args.sample
    if args.operation == "measure":
        groups = [*GROUPS, FIELD_CHECK] if args.include_field else GROUPS
        measure(args.output, [sample] if sample else groups)
    else:
        if sample:
            result = compare(sample, args.baseline, args.candidate)
        else:
            result = report(args.baseline, args.candidate, args.include_field)
        print(json.dumps(result, ensure_ascii=False, indent=2))


if __name__ == "__main__":
    main()
