"""Pair a frozen retrieval question set with local, verified AISHELL-1 runs."""
import argparse
import json
from pathlib import Path
import runpy
from tempfile import TemporaryDirectory

from compare import VALIDATION, compare, digest, measure, require

QUESTIONS = Path(__file__).with_name("reading-queries.json")
QUESTION_SHA = "3d934f6a9478ccc9c1543b4b24aff39ed29d0e458f560ac0631aa3ef08a7c301"
PUBLIC = VALIDATION / "2026-11-28-mandarin-asr" / "host-comparison.json"


def read_samples(directory):
    # Keep the original audio, words and ASR output out of the repository.
    published = json.loads(PUBLIC.read_bytes())
    raw = (directory / "manifest.json").read_bytes()
    require(digest(raw) == published["manifestSha256"], "different audio manifest")
    manifest = json.loads(raw)
    run = json.loads((directory / "local-transcriptions.json").read_bytes())
    scorer = runpy.run_path(str(VALIDATION.parents[1] / "tool/benchmark_mandarin_asr.py"))
    checked = scorer["score"](manifest, run)
    baseline = published["initial"]
    for key in ("platform", "model", "modelFiles", "sherpaLibrarySha256"):
        require(checked[key] == baseline[key], key)
    require(checked["dartHttpAttemptsInProbe"] == 0, "unexpected ASR network access")
    for a, b in zip(checked["samples"], baseline["samples"]):
        for key in ("row", "wavSha256", "referenceSha256", "recognizedSha256"):
            require(a[key] == b[key], f"mismatched {key} in row {a['row']}")
        require(not a["empty"], "empty transcript")
    require(len(checked["samples"]) == len(baseline["samples"]) == 60, "sample count")
    return manifest["samples"], run["samples"]


def read_questions():
    raw = QUESTIONS.read_bytes()
    require(digest(raw) == QUESTION_SHA, "changed retrieval questions")
    data = json.loads(raw)
    pairs = data["pairs"]
    require([p[0] for p in pairs] == list(range(1, 61)), "pair order")
    require(len(data["unrelated"]) == 10, "unrelated count")
    questions = [[f"q{i:02}", text, [f"r{i:02}"]] for i, text, _ in pairs]
    questions += [[f"n{i:02}", text, []] for i, _, text in pairs]
    questions += [[f"n{i:02}", text, []]
                  for i, text in enumerate(data["unrelated"], 61)]
    require(len({text.strip() for _, text, _ in questions if text.strip()}) == 130,
            "empty or repeated question")
    return questions


def groups(corpus, work):
    original, actual = read_samples(corpus)
    questions = read_questions()
    for name, rows, field in (("reference", original, "reference"),
                              ("transcript", actual, "text")):
        # Reference spaces separate annotated words. Keep casing, punctuation,
        # number notation and the recognizer's own spacing in its output.
        notes = [[f"r{i:02}", "".join(r[field].split()) if field == "reference"
                  else r[field]] for i, r in enumerate(rows, 1)]
        raw = json.dumps({"notes": notes, "queries": questions}, ensure_ascii=False)
        path = work / f"reading-{name}.json"
        path.write_bytes(raw.encode("utf-8"))
        yield {"file": path.name, "path": path, "sourceSha256": digest(path.read_bytes()),
               "notes": 60, "cases": [60, 0, 60, 10], "firstUnrelatedId": "n61"}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="operation", required=True)
    for action in ("measure", "compare"):
        sub = commands.add_parser(action)
        sub.add_argument("corpus", type=Path)
        if action == "measure":
            sub.add_argument("output", type=Path)
        else:
            sub.add_argument("baseline", type=Path)
            sub.add_argument("candidate", type=Path)
    args = parser.parse_args()
    with TemporaryDirectory() as directory:
        data = list(groups(args.corpus, Path(directory)))
        if args.operation == "measure":
            measure(args.output, data)
        else:
            results = [compare(g, args.baseline, args.candidate) for g in data]
            print(json.dumps({"questionsSha256": QUESTION_SHA, "results": results},
                             indent=2, ensure_ascii=False))


if __name__ == "__main__":
    main()
