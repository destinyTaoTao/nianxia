#!/usr/bin/env python3
"""Package the pinned offline model pairs for the ordinary system file picker."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import tempfile
import zipfile

ASSETS = Path(__file__).resolve().parents[1] / 'assets'
# Both installed weights have the same local name. Keep the public names
# shown in the import dialog and never recursively archive a fixtures tree.
LAYOUT = {
    'sensevoice': ('语音转文字', {'model.int8.onnx': 'model.int8.onnx', 'tokens.txt': 'tokens.txt'}),
    'bge': ('按意思查找', {'model.int8.onnx': 'model_int8.onnx', 'vocab.txt': 'vocab.txt'}),
}
BLOCK = 1024 * 1024


def inputs(root, manifest):
    specs = json.loads(manifest)
    if len(specs) != len(LAYOUT) or {m['id'] for m in specs} != LAYOUT.keys():
        raise ValueError('Unexpected model selection')
    for spec in specs:
        folder, names = LAYOUT[spec['id']]
        if (not re.fullmatch('[0-9a-f]{40}', spec['version'])
                or len(spec['files']) != len(names)
                or {f['name'] for f in spec['files']} != names.keys()):
            raise ValueError('Unexpected model version or asset list')
        source = root / f"{spec['id']}-{spec['version']}"
        for asset in spec['files']:
            name = names[asset['name']]
            if not asset['url'].endswith('/' + name):
                raise ValueError('Public model filename changed')
            yield f'{folder}/{name}', source / asset['name'], spec['source'], asset


def info(name):
    # Use the fixed ZIP epoch and permissions, independent of the source OS.
    header = zipfile.ZipInfo(name)
    header.create_system = 3
    header.external_attr = 0o100644 << 16
    return header


def write_asset(bundle, name, path, asset):
    if not path.is_file() or path.stat().st_size != asset['bytes']:
        raise ValueError(f'Missing or wrong-sized model file: {name}')
    digest = hashlib.sha256()
    size = 0
    with path.open('rb') as source, bundle.open(info(name), 'w') as target:
        for block in iter(lambda: source.read(BLOCK), b''):
            size += len(block)
            if size > asset['bytes']:
                raise ValueError(f'Model file grew while reading: {name}')
            digest.update(block)
            target.write(block)
    if size != asset['bytes'] or digest.hexdigest() != asset['sha256']:
        raise ValueError(f'Model integrity check failed: {name}')


def guide(entries):
    pubspec = (ASSETS.parent / 'pubspec.yaml').read_text(encoding='utf-8')
    version = re.search(r'^version:\s*([0-9]+\.[0-9]+\.[0-9]+)\+', pubspec, re.M)
    if not version:
        raise ValueError('Missing app version')
    body = f"""念下 {version[1]} · 离线模型

1. 把这个 ZIP 解压到手机本机。应用中的「恢复备份」只用于笔记资料。
2. 打开念下右上角的「设置」，找到「离线模型」。
3. 在「语音转文字」下点「从文件导入」，进入对应文件夹，长按第一个文件并点选第二个，一起导入。
4. 在「按意思查找」下同样导入另一个文件夹的两个文件。请等到各自出现「已就绪，可离线使用」。

录音、写文字和关键词查找可在模型未就绪时使用。离线语音查找需要完成「语音转文字」的导入。应用会将模型复制到私有目录并校验完整性，请预留解压和文件复制空间。

语音转文字使用 Alibaba Group / FunASR 的 SenseVoiceSmall，采用 csukuangfj 发布的 sherpa-onnx-sense-voice-zh-en-ja-ko-yue-2024-07-17 INT8 版本。按意思查找使用 BAAI / bge-small-zh-v1.5，采用 Xenova 发布的 ONNX INT8 转换版本。保留原始权重和词表，未做改动。请参阅「来源与许可」中的许可、固定版本、文件摘要和下载链接。
"""
    for name, _, source, asset in entries:
        body += f"\n{name.replace('/', ' / ')}\n{source}\nSHA-256  {asset['sha256']}\n"
    return body.encode('utf-8-sig')


def build(root, destination, *, assets=ASSETS):
    if destination.exists() or destination.is_symlink():
        raise FileExistsError('Choose a new output path')
    manifest = (assets / 'models.json').read_bytes()
    entries = list(inputs(root, manifest))
    with tempfile.TemporaryDirectory(dir=destination.parent) as work:
        staged = Path(work) / 'models.zip'
        with zipfile.ZipFile(staged, 'x') as bundle:
            bundle.writestr(info('导入说明.txt'), guide(entries))
            bundle.writestr(info('来源与许可/models.json'), manifest)
            for name in ('FunASR-MODEL-LICENSE.txt', 'BGE-LICENSE.txt'):
                license_text = (assets / 'licenses' / name).read_bytes()
                if not license_text.strip():
                    raise ValueError(f'Empty license: {name}')
                bundle.writestr(info('来源与许可/' + name), license_text)
            for name, path, _, asset in entries:
                write_asset(bundle, name, path, asset)
        digest = hashlib.sha256()
        with staged.open('rb') as file:
            for block in iter(lambda: file.read(BLOCK), b''):
                digest.update(block)
        # Publish only the complete file, without clobbering a concurrent output.
        os.link(staged, destination)
    return digest.hexdigest()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('fixtures', type=Path, help='root of the two <model>-<revision> directories')
    parser.add_argument('output', type=Path, help='new ZIP file on a local filesystem')
    args = parser.parse_args()
    try:
        digest = build(args.fixtures, args.output)
    except (OSError, ValueError) as error:
        parser.error(str(error))
    print(f'{digest}  {args.output.name}')


if __name__ == '__main__':
    main()
