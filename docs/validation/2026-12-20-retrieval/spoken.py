"""Generate local Mandarin speech for the reserved synthetic corpus on macOS."""

import argparse
import json
import os
from pathlib import Path
import runpy
import subprocess
import tempfile
import wave

from compare import BENCHMARK, RESERVED, VALIDATION, compare, digest, inputs, measure


def synthesize(folder, texts):
    audio = []
    with tempfile.TemporaryDirectory() as work:
        sound = Path(work) / "voice.aiff"
        for i, text in enumerate(texts):
            target = folder / f"{i}.wav"
            subprocess.run(
                ["say", "-v", "Tingting", "-r", "185", "-o", sound, "-f", "-"],
                input=text, text=True, check=True,
            )
            subprocess.run(
                ["ffmpeg", "-nostdin", "-loglevel", "error", "-i", sound,
                 "-ac", "1", "-ar", "16000", "-c:a", "pcm_s16le",
                 "-bitexact", target],
                check=True,
            )
            sound.unlink()
            with wave.open(str(target), "rb") as wav:
                if (wav.getframerate(), wav.getnchannels(), wav.getsampwidth()) != (
                    16000, 1, 2,
                ) or not 0 < wav.getnframes() <= 16000 * 120:
                    raise ValueError(target.name)
                audio.append({
                    "sha256": digest(target.read_bytes()),
                    "frames": wav.getnframes(),
                })
    return audio


def prepare(folder):
    folder.mkdir(parents=True, exist_ok=False)
    source = json.loads(inputs(RESERVED))
    audio = synthesize(folder, [
        row[1] for row in [*source["notes"], *source["queries"]]
    ])
    save(folder / "audio.json", {
        "corpusSha256": RESERVED["sourceSha256"],
        "voice": "Tingting",
        "rate": 185,
        "audio": audio,
    })


def transcribe(folder):
    params = {
        key: Path(os.environ[key]).resolve(strict=True)
        for key in ("NIANXIA_SPEECH_FIXTURE", "NIANXIA_SHERPA_DYLIB")
    }
    params["NIANXIA_SPOKEN_FIXTURE"] = folder.resolve(strict=True)
    subprocess.run([
        "flutter", "test", "--no-pub", "-r", "expanded",
        str(Path(__file__).with_name("spoken_probe_test.dart")),
        *(f"--dart-define={key}={value}" for key, value in params.items()),
    ], check=True)
    for path, data in inputs_by_mode(folder):
        save(path, data)


def read(path):
    return json.loads(path.read_bytes())


def save(path, data):
    with path.open("x", encoding="utf-8") as stream:
        print(json.dumps(data, ensure_ascii=False, indent=2), file=stream)


MODES = [
    ("spoken-queries", False, True),
    ("spoken-notes", True, False),
    ("both", True, True),
]


def inputs_by_mode(folder):
    source = json.loads(inputs(RESERVED))
    recognition = read(folder / "recognized.json")
    if recognition["manifestSha256"] != digest((folder / "audio.json").read_bytes()):
        raise ValueError("different audio manifest")
    for key in ("model", "modelFiles", "sherpaLibrarySha256"):
        if recognition[key] != BENCHMARK["speech"][key]:
            raise ValueError("wrong ASR " + key)
    if recognition["dartHttpAttempts"] != 0:
        raise ValueError("unexpected network request")
    text = recognition["transcripts"]
    if len(text) != len(source["notes"]) + len(source["queries"]):
        raise ValueError("transcript count")
    if not all(isinstance(row, str) and row.strip() for row in text):
        raise ValueError("empty transcript")
    for label, notes, queries in MODES:
        expected = json.loads(inputs(RESERVED))
        offset = 0
        for part, enabled in (("notes", notes), ("queries", queries)):
            for row in expected[part]:
                if enabled:
                    row[1] = text[offset]
                offset += 1
        yield folder / f"{label}.json", expected


def variants(folder):
    for path, expected in inputs_by_mode(folder):
        if read(path) != expected:
            raise ValueError("mismatched text or label in " + path.name)
        yield {
            **RESERVED, "file": path.name, "path": path,
            "sourceSha256": digest(path.read_bytes()),
        }


def transcription_metrics(text):
    scoring = runpy.run_path(str(VALIDATION.parents[1] / "tool/benchmark_mandarin_asr.py"))
    normalize = scoring["normalize"]
    distance = scoring["edit_distance"]
    reference = json.loads(inputs(RESERVED))
    output = {}
    values = iter(text)
    for key in ("notes", "queries"):
        errors = exact = length = 0
        for row in reference[key]:
            expected, actual = normalize(row[1]), normalize(next(values))
            length += len(expected)
            errors += distance(expected, actual)
            exact += expected == actual
        output[key] = {
            "count": len(reference[key]),
            "exactNormalized": exact,
            "referenceChars": length,
            "characterEdits": errors,
        }
    return output


def summarize(folder, baseline, candidate):
    details = read(folder / "audio.json")
    audio = details.pop("audio")
    if len(audio) != RESERVED["notes"] + sum(RESERVED["cases"]):
        raise ValueError("sample count")
    if details["corpusSha256"] != RESERVED["sourceSha256"]:
        raise ValueError("unexpected source")
    for index, sample in enumerate(audio):
        path = folder / f"{index}.wav"
        if sample["sha256"] != digest(path.read_bytes()):
            raise ValueError(f"modified WAV {index}")
        with wave.open(str(path), "rb") as stream:
            if stream.getnframes() != sample["frames"]:
                raise ValueError(f"modified frame count {index}")
    details.update({
        "samples": len(audio),
        "framesAt16k": sum(row["frames"] for row in audio),
        "manifestSha256": digest((folder / "audio.json").read_bytes()),
    })
    recognition = read(folder / "recognized.json")
    recognition["normalized"] = transcription_metrics(recognition.pop("transcripts"))
    recognition["resultSha256"] = digest((folder / "recognized.json").read_bytes())
    return {
        "synthesis": details,
        "recognition": recognition,
        "results": [
            compare(group, baseline, candidate) for group in variants(folder)
        ],
    }


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="operation", required=True)
    for command in ["prepare", "transcribe", "measure", "compare"]:
        sub = commands.add_parser(command)
        sub.add_argument("folder", type=Path)
        if command == "measure":
            sub.add_argument("output", type=Path)
        if command == "compare":
            sub.add_argument("baseline", type=Path)
            sub.add_argument("candidate", type=Path)
    args = parser.parse_args()
    if args.operation == "prepare":
        prepare(args.folder)
    elif args.operation == "transcribe":
        transcribe(args.folder)
    elif args.operation == "measure":
        measure(args.output, list(variants(args.folder)))
    else:
        report = summarize(args.folder, args.baseline, args.candidate)
        print(json.dumps(report, ensure_ascii=False, indent=2))


if __name__ == "__main__":
    main()
