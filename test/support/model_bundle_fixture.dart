import 'dart:io';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:nianxia/data/model_store.dart';

List<ModelSpec> bundleModels() {
  ModelFile asset(String name, List<int> data, {String? publicName}) =>
      ModelFile(
        name: name,
        url: Uri.parse('https://huggingface.co/model/${publicName ?? name}'),
        bytes: data.length,
        sha256: sha256.convert(data).toString(),
      );
  return [
    ModelSpec(
      id: 'sensevoice',
      label: '离线语音',
      version: 'test',
      files: [
        asset('model.int8.onnx', [1, 2, 3]),
        asset('tokens.txt', [4]),
      ],
    ),
    ModelSpec(
      id: 'bge',
      label: '语义查找',
      version: 'test',
      files: [
        asset('model.int8.onnx', [5, 6, 7], publicName: 'model_int8.onnx'),
        asset('vocab.txt', [8, 9]),
      ],
    ),
  ];
}

Future<File> writeModelBundle(
  Directory home, {
  void Function(Map<String, List<int>>)? change,
  bool deflate = false,
}) async {
  // Different entry order, and intentionally not a real manifest. The
  // installed model's digest and name come only from the application.
  final files = <String, List<int>>{
    '导入说明.txt': [1],
    '按意思查找/vocab.txt': [8, 9],
    '语音转文字/model.int8.onnx': [1, 2, 3],
    '来源与许可/models.json': [0],
    '来源与许可/BGE-LICENSE.txt': [1],
    '来源与许可/FunASR-MODEL-LICENSE.txt': [1],
    '语音转文字/tokens.txt': [4],
    '按意思查找/model_int8.onnx': [5, 6, 7],
  };
  change?.call(files);
  final archive = Archive();
  for (final entry in files.entries) {
    archive.add(
      ArchiveFile.bytes(
        entry.key,
        entry.value,
      )..compression = deflate ? CompressionType.deflate : CompressionType.none,
    );
  }
  return File('${home.path}/离线模型.ZIP')
      .writeAsBytes(ZipEncoder().encode(archive));
}
