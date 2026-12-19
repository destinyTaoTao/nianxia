import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import '../domain/record.dart';

const pcmSampleRate = 16000;
const _bytesPerSample = 2;
const maxPcmDataBytes = pcmSampleRate * _bytesPerSample * 120;
const _headerScanLimit = 4096;
const maxWaveFileBytes = maxPcmDataBytes + _headerScanLimit;

Uint8List pcmWaveHeader(int bytes) {
  final b = ByteData(44);
  void tag(int offset, String value) {
    for (var i = 0; i < value.length; i++) {
      b.setUint8(offset + i, value.codeUnitAt(i));
    }
  }

  tag(0, 'RIFF');
  b.setUint32(4, 36 + bytes, Endian.little);
  tag(8, 'WAVE');
  tag(12, 'fmt ');
  b.setUint32(16, 16, Endian.little);
  b.setUint16(20, 1, Endian.little);
  b.setUint16(22, 1, Endian.little);
  b.setUint32(24, pcmSampleRate, Endian.little);
  b.setUint32(28, pcmSampleRate * _bytesPerSample, Endian.little);
  b.setUint16(32, _bytesPerSample, Endian.little);
  b.setUint16(34, 16, Endian.little);
  tag(36, 'data');
  b.setUint32(40, bytes, Endian.little);
  return b.buffer.asUint8List();
}

// The capture, recovery, backup and inference paths share the same PCM16
// mono contract. Only capture recovery can repair incomplete size fields.
typedef _WaveLayout = ({int dataOffset, int dataBytes, bool needsRepair});

int _headerReadBytes(int length) {
  if (length < 46 || length > maxWaveFileBytes) {
    throw const NotebookException('音频为空、损坏或超过两分钟，原文件保留以供恢复。');
  }
  // Include the 8-byte chunk header and 16 PCM format bytes even when a
  // chunk starts just before the scan limit.
  return math.min(length, _headerScanLimit + 24);
}

_WaveLayout _inspectHeader(
  Uint8List header,
  int length, {
  bool allowIncompleteLocalSample = false,
}) {
  if (header.length != _headerReadBytes(length)) {
    throw const NotebookException('读取音频头时文件长度发生变化。');
  }
  String tag(int offset) => String.fromCharCodes(header, offset, offset + 4);
  if (tag(0) != 'RIFF' || tag(8) != 'WAVE') {
    throw const NotebookException('录音格式无效，原文件保留。');
  }

  final data = ByteData.sublistView(header);
  var pcm = false;
  for (
    var position = 12;
    position + 8 <= length && position < _headerScanLimit;
  ) {
    final name = tag(position);
    final size = data.getUint32(position + 4, Endian.little);
    final payload = position + 8;
    if (name == 'fmt ') {
      if (size < 16 || size > 64 || payload + size > length) {
        throw const NotebookException('音频格式块损坏。');
      }
      pcm =
          data.getUint16(payload, Endian.little) == 1 &&
          data.getUint16(payload + 2, Endian.little) == 1 &&
          data.getUint32(payload + 4, Endian.little) == pcmSampleRate &&
          data.getUint16(payload + 12, Endian.little) == _bytesPerSample &&
          data.getUint16(payload + 14, Endian.little) == 16;
    } else if (name == 'data') {
      if (!pcm) break;
      final actual = length - payload;
      var complete = actual;
      if (actual.isOdd && allowIncompleteLocalSample && payload == 44) {
        final openHeader = pcmWaveHeader(0);
        // Only an exact header from the ordinary writer permits removing a
        // dangling byte. Other WAV layouts and finalized files are kept intact.
        var matches = true;
        for (var i = 0; i < openHeader.length && matches; i++) {
          matches = header[i] == openHeader[i];
        }
        if (matches) complete--;
      }
      if (complete <= 0 || complete.isOdd || actual > maxPcmDataBytes) {
        throw const NotebookException('音频长度无效或超过两分钟。');
      }
      final riffSize = data.getUint32(4, Endian.little);
      return (
        dataOffset: payload,
        dataBytes: complete,
        needsRepair:
            complete != actual || size != actual || riffSize != length - 8,
      );
    }
    if (size > _headerScanLimit || payload + size > length) {
      throw const NotebookException('音频头损坏，未保存成功。');
    }
    position = payload + size + (size & 1);
  }
  throw const NotebookException('录音格式不受支持，原文件保留。');
}

Future<int> validateWave(
  File file, {
  bool repair = false,
  bool allowIncompleteLocalSample = false,
}) async {
  if (!await file.exists()) {
    throw const NotebookException('录音文件不存在，未保存成功。');
  }
  final opened = await file.open(
    mode: repair ? FileMode.append : FileMode.read,
  );
  try {
    final length = await opened.length();
    if (repair) await opened.setPosition(0);
    final layout = _inspectHeader(
      await opened.read(_headerReadBytes(length)),
      length,
      allowIncompleteLocalSample: repair && allowIncompleteLocalSample,
    );
    if (layout.needsRepair) {
      if (!repair || await opened.length() != length) {
        throw const NotebookException('录音尚未完整关闭，请重试保存。');
      }
      final completeLength = layout.dataOffset + layout.dataBytes;
      if (completeLength < length) await opened.truncate(completeLength);
      final size = ByteData(4)..setUint32(0, completeLength - 8, Endian.little);
      await opened.setPosition(4);
      await opened.writeFrom(size.buffer.asUint8List());
      size.setUint32(0, layout.dataBytes, Endian.little);
      await opened.setPosition(layout.dataOffset - 4);
      await opened.writeFrom(size.buffer.asUint8List());
      await opened.flush();
    }
    return layout.dataBytes * 1000 ~/ (pcmSampleRate * _bytesPerSample);
  } finally {
    await opened.close();
  }
}

_WaveLayout _closedWave(RandomAccessFile opened, int length) {
  final layout = _inspectHeader(
    opened.readSync(_headerReadBytes(length)),
    length,
  );
  if (layout.needsRepair) {
    throw const NotebookException('录音尚未完整关闭。');
  }
  opened.setPositionSync(layout.dataOffset);
  return layout;
}

/// One private 32 KiB buffer and at most 144 normalized PCM peaks. Runs off the
/// UI isolate, without a cache, sidecar, repair or decoding the file to floats.
Float32List readWavePeaks(File file) {
  final opened = file.openSync();
  try {
    final length = opened.lengthSync();
    final layout = _closedWave(opened, length);
    final samples = layout.dataBytes ~/ _bytesPerSample;
    final peaks = Float32List(math.min(144, samples));
    final buffer = Uint8List(math.min(32768, layout.dataBytes));
    final bytes = ByteData.sublistView(buffer);
    for (var offset = 0; offset < layout.dataBytes;) {
      final count = math.min(buffer.length, layout.dataBytes - offset);
      if (opened.readIntoSync(buffer, 0, count) != count) {
        throw const NotebookException('读取音频时文件长度发生变化。');
      }
      for (var i = 0; i < count; i += _bytesPerSample) {
        final bin = (offset + i) * peaks.length ~/ layout.dataBytes;
        final amplitude = bytes.getInt16(i, Endian.little).abs() / 32768;
        if (amplitude > peaks[bin]) peaks[bin] = amplitude;
      }
      offset += count;
    }
    if (opened.lengthSync() != length) {
      throw const NotebookException('读取音频时文件长度发生变化。');
    }
    return peaks;
  } finally {
    opened.closeSync();
  }
}

/// Called on the inference isolate. Reads the checked payload from the same
/// descriptor, with bounded allocations and without modifying the WAV.
Float32List readSpeechSamples(File file) {
  final opened = file.openSync();
  try {
    final length = opened.lengthSync();
    final layout = _closedWave(opened, length);
    final pcm = opened.readSync(layout.dataBytes);
    if (pcm.length != layout.dataBytes || opened.lengthSync() != length) {
      throw const NotebookException('读取音频时文件长度发生变化。');
    }
    final bytes = ByteData.sublistView(pcm);
    final samples = Float32List(pcm.length ~/ _bytesPerSample);
    for (var i = 0; i < samples.length; i++) {
      samples[i] = bytes.getInt16(i * _bytesPerSample, Endian.little) / 32768.0;
    }
    return samples;
  } finally {
    opened.closeSync();
  }
}
