import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:archive/archive_io.dart';

import '../domain/record.dart';

/// Only the STORE layout produced by tool/package_offline_models.py is
/// supported. The ZIP provides ranges, never destination paths or digests.
Future<Map<String, int>> modelBundleOffsets(
  File file,
  Map<String, int> expected,
) async {
  try {
    if (await FileSystemEntity.type(file.path, followLinks: false) !=
        FileSystemEntityType.file) {
      throw const FormatException();
    }
    return await Isolate.run(() => _offsets(file.path, expected));
  } catch (_) {
    throw const NotebookException('无法识别模型包，请选择与此版本配套的念下离线模型 ZIP。');
  }
}

Map<String, int> _offsets(String path, Map<String, int> expected) {
  const documents = {
    '导入说明.txt',
    '来源与许可/models.json',
    '来源与许可/BGE-LICENSE.txt',
    '来源与许可/FunASR-MODEL-LICENSE.txt',
  };
  final names = {...expected.keys, ...documents};
  const invalid = FormatException('Invalid offline model ZIP');
  final input = InputFileStream(path);
  try {
    final payload = expected.values.fold<int>(0, (n, size) => n + size);
    if (input.length < payload || input.length - payload > 256 * 1024) {
      throw invalid;
    }
    final directory = ZipDirectory();
    final offsets = <String, int>{};
    var next = 0;
    for (final h in directory.headers(input, verify: true, files: false)) {
      final name = h.filename;
      final size = h.uncompressedSize;
      final mode = (h.externalFileAttributes >> 16) & 0xf000;
      if (!names.remove(name) ||
          h.localHeaderOffset != next ||
          h.compressionMethod != 0 ||
          h.generalPurposeBitFlag & ~0x800 != 0 ||
          !const [0, 0x8000].contains(mode) ||
          h.compressedSize != size ||
          size <= 0 ||
          (documents.contains(name) ? size > 65536 : size != expected[name])) {
        throw invalid;
      }
      // Require matching local headers and contiguous, non-overlapping
      // ranges. Unused documentation is never extracted or interpreted.
      input.setPosition(next);
      if (input.readUint32() != ZipFile.zipSignature) throw invalid;
      input.skip(2);
      if (input.readUint16() != h.generalPurposeBitFlag ||
          input.readUint16() != 0) {
        throw invalid;
      }
      input.skip(4);
      if (input.readUint32() != h.crc32 ||
          input.readUint32() != size ||
          input.readUint32() != size) {
        throw invalid;
      }
      final nameLength = input.readUint16();
      final extraLength = input.readUint16();
      if (nameLength != utf8.encode(name).length ||
          utf8.decode(input.readBytes(nameLength).toUint8List()) != name) {
        throw invalid;
      }
      final start = input.position + extraLength;
      next = start + size;
      if (next > directory.centralDirectoryOffset) throw invalid;
      if (expected.containsKey(name)) offsets[name] = start;
    }
    if (names.isNotEmpty || next != directory.centralDirectoryOffset) {
      throw invalid;
    }
    return offsets;
  } finally {
    input.closeSync();
  }
}
