#!/usr/bin/env python3
"""Stage public AISHELL-1 samples and score a local SenseVoice run."""

import argparse
import concurrent.futures
import hashlib
import io
import json
import math
from pathlib import Path
import re
import statistics
import time
import unicodedata
import urllib.error
import urllib.parse
import urllib.request
import wave


DATASET = 'hf-audio/open-asr-leaderboard-multilingual-datasets'
REVISION = '2a6022fd57eea78ca23a54ec4325644fe248edd6'
PARQUET_SHA256 = '8ea99d4855129d8f813e8a309552aebcb0c57f36380053d20493957c3824ddd6'
CONFIG = 'aishell1_zh'
ROWS = 7176
COUNT = 60


def sample_rows():
    return [(2 * i + 1) * ROWS // (2 * COUNT) for i in range(COUNT)]


def fetch(url, max_bytes):
    for attempt in range(3):
        try:
            with urllib.request.urlopen(url, timeout=20) as response:
                value = response.read(max_bytes + 1)
            if len(value) > max_bytes:
                raise ValueError('Public response exceeds the sample byte budget')
            return value
        except urllib.error.HTTPError as error:
            error.close()
            if attempt == 2 or error.code not in (408, 429, 500, 502, 503, 504):
                raise RuntimeError(f'Public download failed with HTTP {error.code}') from None
        except (urllib.error.URLError, TimeoutError):
            if attempt == 2:
                raise RuntimeError('Public download failed after retry') from None
        time.sleep(attempt + 1)


def sha256(data):
    return hashlib.sha256(data).hexdigest()


def write_json(path, data):
    with path.open('x', encoding='utf-8') as stream:
        json.dump(data, stream, ensure_ascii=False, indent=2)
        stream.write('\n')


def verify_revision():
    url = f'https://huggingface.co/api/datasets/{DATASET}'
    if json.loads(fetch(url, 2_000_000))['sha'] != REVISION:
        raise ValueError('Dataset viewer may have changed since this baseline')
    tree, = json.loads(fetch(f'{url}/tree/refs%2Fconvert%2Fparquet/{CONFIG}/test', 200_000))
    if tree['lfs']['oid'] != PARQUET_SHA256:
        raise ValueError('Dataset viewer Parquet differs from the fixed source')


def stage(root):
    verify_revision()
    root.mkdir()

    def download(index):
        query = urllib.parse.urlencode(dict(dataset=DATASET, config=CONFIG, split='test',
                                            offset=index, length=1))
        url = 'https://datasets-server.huggingface.co/rows?' + query
        page = json.loads(fetch(url, 200_000))
        if page['num_rows_total'] != ROWS or len(page['rows']) != 1:
            raise ValueError('Unexpected AISHELL test split')
        item, = page['rows']
        row = item['row']
        identity = re.fullmatch(r'test/(S\d{4})/(BAC009\1W\d{4}\.wav)', row['file_name'])
        if item['row_idx'] != index or item['truncated_cells'] or not identity:
            raise ValueError(f'Invalid sample provenance for row {index}')
        audio, = row['audio']
        parsed = urllib.parse.urlsplit(audio['src'])
        if (audio['type'] != 'audio/wav' or parsed.scheme != 'https' or
                parsed.netloc != 'datasets-server.huggingface.co'):
            raise ValueError(f'Unexpected audio address for row {index}')
        data = fetch(audio['src'], 2_000_000)
        with wave.open(io.BytesIO(data)) as wav:
            if (wav.getnchannels(), wav.getsampwidth(), wav.getframerate(), wav.getcomptype()) != (1, 2, 16000, 'NONE'):
                raise ValueError(f'Expected mono PCM16 16 kHz for row {index}')
            frames = wav.getnframes()
            if not frames or len(wav.readframes(frames)) != 2 * frames:
                raise ValueError(f'Incomplete audio for row {index}')
        if not normalize(row['text']):
            raise ValueError(f'Empty public reference for row {index}')
        speaker, filename = identity.groups()
        with (root / filename).open('xb') as stream:
            stream.write(data)
        return dict(row=index, speaker=speaker, file=filename, frames=frames,
                    wavSha256=sha256(data), reference=row['text'])

    with concurrent.futures.ThreadPoolExecutor(max_workers=4) as pool:
        samples = list(pool.map(download, sample_rows()))
    verify_revision()
    write_json(root / 'manifest.json', dict(dataset=DATASET, mirrorRevision=REVISION,
               config=CONFIG, split='test', splitRows=ROWS, samples=samples))
    print(f'Staged {len(samples)} public samples from {len({s["speaker"] for s in samples})} speakers')


def normalize(text):
    return ''.join(c for c in unicodedata.normalize('NFKC', text).casefold()
                   if not c.isspace() and not unicodedata.category(c).startswith('P'))


def edit_distance(reference, result):
    previous = list(range(len(result) + 1))
    for i, a in enumerate(reference, 1):
        current = [i]
        for j, b in enumerate(result, 1):
            current.append(min(previous[j] + 1, current[j - 1] + 1,
                               previous[j - 1] + (a != b)))
        previous = current
    return previous[-1]


def score(manifest, run):
    source = manifest['samples']
    results = run['samples']
    expected = dict(dataset=DATASET, mirrorRevision=REVISION, config=CONFIG,
                    split='test', splitRows=ROWS)
    if (any(manifest[k] != v for k, v in expected.items()) or
            [s['row'] for s in source] != sample_rows() or len(results) != COUNT):
        raise ValueError('Expected the complete fixed corpus')
    samples = []
    for original, result in zip(source, results):
        if (result['row'] != original['row'] or result['wavSha256'] != original['wavSha256']
                or type(result['elapsedUs']) is not int or result['elapsedUs'] <= 0):
            raise ValueError('Run does not match the fixed WAV sequence and timing contract')
        reference = normalize(original['reference'])
        recognized = normalize(result['text'])
        if not reference:
            raise ValueError('Reference has no scorable characters')
        samples.append({
            **{k: v for k, v in original.items() if k != 'reference'},
            'referenceChars': len(reference),
            'referenceSha256': sha256(reference.encode()),
            'recognizedSha256': sha256(recognized.encode()),
            'edits': edit_distance(reference, recognized),
            'empty': not recognized,
            'elapsedUs': result['elapsedUs'],
        })
    warm = sorted(s['elapsedUs'] for s in samples[1:])
    chars = sum(s['referenceChars'] for s in samples)
    edits = sum(s['edits'] for s in samples)
    seconds = sum(s['frames'] for s in samples) / 16000
    return {
        **{k: run[k] for k in ('executionDate', 'platform', 'model', 'modelFiles',
                             'sherpaLibrarySha256', 'sampledProcessBaselineRss',
                             'sampledProcessPeakRss', 'dartHttpAttemptsInProbe')},
        **expected,
        'viewerParquetSha256': PARQUET_SHA256,
        'sampleCount': len(samples),
        'speakerCount': len({s['speaker'] for s in samples}),
        'audioSeconds': seconds,
        'referenceChars': chars,
        'characterEdits': edits,
        'cer': edits / chars,
        'exactNormalized': sum(s['edits'] == 0 for s in samples),
        'emptyNormalized': sum(s['empty'] for s in samples),
        'firstUs': samples[0]['elapsedUs'],
        'laterMedianUs': statistics.median(warm),
        'laterP95Us': warm[math.ceil(len(warm) * 0.95) - 1],
        'realTimeFactor': sum(s['elapsedUs'] for s in samples) / 1_000_000 / seconds,
        'normalization': 'NFKC, casefold, remove Unicode whitespace and P* punctuation',
        'samples': samples,
    }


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
        manifest = json.loads((args.directory / 'manifest.json').read_text(encoding='utf-8'))
        run = json.loads((args.directory / 'local-transcriptions.json').read_text(encoding='utf-8'))
        write_json(args.output, score(manifest, run))


if __name__ == '__main__':
    main()
