import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:nianxia/data/derived_store.dart';
import 'package:nianxia/data/record_search_store.dart';
import 'package:nianxia/domain/record.dart';
import 'package:nianxia/domain/semantic_vector.dart';

import 'vector_allocation_test.dart' show referenceUnit;

double fromBits(String hex) {
  final bytes = ByteData(8)
    ..setUint32(0, int.parse(hex.substring(0, 8), radix: 16), Endian.big)
    ..setUint32(4, int.parse(hex.substring(8), radix: 16), Endian.big);
  return bytes.getFloat64(0, Endian.big);
}

String bits(double value) {
  final bytes = ByteData(8)..setFloat64(0, value, Endian.big);
  return '${bytes.getUint32(0, Endian.big).toRadixString(16).padLeft(8, '0')}'
      '${bytes.getUint32(4, Endian.big).toRadixString(16).padLeft(8, '0')}';
}

void main() {
  test('SQLite 向量直接评分保留 Float64 分数位模式和原始载荷', () {
    final random = math.Random(20261129);
    for (var trial = 0; trial < 42; trial++) {
      final length = [1, 2, 3, 511, 512, 513][trial % 6];
      final packed = ByteData(length * 4);
      for (var i = 0; i < length; i++) {
        var word = random.nextInt(0x100000000);
        if ((word & 0x7f800000) == 0x7f800000) word ^= 0x00800000;
        packed.setUint32(i * 4, word, Endian.little);
      }
      final firstWord = [0x00000001, 0x7f7fffff, 0x80000000][trial % 3];
      if (length > 1 || firstWord != 0x80000000) {
        packed.setUint32(0, firstWord, Endian.little);
      }
      final raw = packed.buffer.asUint8List();
      final normalized = referenceUnit(DerivedCodec.vector(raw, length)!);
      final query = unitVector(
        List.generate(length, (_) => random.nextDouble() * 2 - 1),
      ) as Float64List;
      var expected = 0.0;
      for (var i = 0; i < length; i++) {
        expected += normalized[i] * query[i];
      }
      final workspace = Float64List(length);
      for (final offset in [0, 1, 4]) {
        final shifted = Uint8List(raw.length + offset)
          ..setRange(offset, offset + raw.length, raw);
        final payload = Uint8List.sublistView(shifted, offset);
        final actual = RecordSearchStore.storedCosine(
          payload,
          query,
          workspace,
        );
        expect(
          bits(actual!),
          bits(expected),
          reason: 'case $trial offset $offset',
        );
        expect(payload, orderedEquals(raw));
      }
    }
    final x = Float64List.fromList([1]);
    final workspace = Float64List(1);
    for (final word in [0, 0x80000000, 0x7fc00000, 0x7f800000, 0xff800000]) {
      final payload = (ByteData(
        4,
      )..setUint32(0, word, Endian.little)).buffer.asUint8List();
      expect(RecordSearchStore.storedCosine(payload, x, workspace), isNull);
    }
    for (final payload in [null, 'abcd', Uint8List(3), Uint8List(5)]) {
      expect(RecordSearchStore.storedCosine(payload, x, workspace), isNull);
    }
    final axis = Float64List.fromList([1, 0]);
    for (final word in [0x403fffff, 0x40400000, 0x40400001]) {
      final payload =
          (ByteData(8)
                ..setUint32(0, word, Endian.little)
                ..setFloat32(4, 4, Endian.little))
              .buffer
              .asUint8List();
      final score = RecordSearchStore.storedCosine(
        payload,
        axis,
        Float64List(2),
      )!;
      final expected = referenceUnit(DerivedCodec.vector(payload, 2)!)[0];
      expect(bits(score), bits(expected));
      expect(score >= .60, word >= 0x40400000);
    }
  });

  test('SQLite 余弦评分拒绝长向量任意位置的非有限 Float32', () {
    const dimension = 512;
    final query = Float64List(dimension)..[0] = 1;
    final workspace = Float64List(dimension);
    for (final position in [0, dimension ~/ 2, dimension - 1]) {
      for (final word in [
        0x7f800000, // +infinity
        0xff800000, // -infinity
        0x7f800001, // signaling NaN
        0xffc00001, // negative quiet NaN
      ]) {
        for (final offset in [0, 1]) {
          final bytes = ByteData(dimension * 4 + offset)
            ..setFloat32(
              offset + ((position + 1) % dimension) * 4,
              1,
              Endian.little,
            )
            ..setUint32(offset + position * 4, word, Endian.little);
          final payload = bytes.buffer.asUint8List(offset, dimension * 4);
          expect(
            RecordSearchStore.storedCosine(payload, query, workspace),
            isNull,
            reason:
                'word ${word.toRadixString(16)}, index $position, offset $offset',
          );
        }
      }
    }
  });

  test(
    'normalization preserves literal Float64 signed-zero and boundary bits',
    () {
      const fixtures = <(List<String>, List<String>)>[
        (
          ['4008000000000000', '4010000000000000'],
          ['3fe3333333333333', '3fe999999999999a'],
        ),
        (
          ['8000000000000000', '0000000000000000', '3ff0000000000000'],
          ['8000000000000000', '0000000000000000', '3ff0000000000000'],
        ),
        (
          [
            '0000000000000001',
            '8000000000000001',
            '8000000000000000',
            '0000000000000000',
          ],
          [
            '3fe6a09e667f3bcc',
            'bfe6a09e667f3bcc',
            '8000000000000000',
            '0000000000000000',
          ],
        ),
        (
          ['000fffffffffffff', '800fffffffffffff'],
          ['3fe6a09e667f3bcc', 'bfe6a09e667f3bcc'],
        ),
        (
          ['0010000000000000', '8010000000000000'],
          ['3fe6a09e667f3bcc', 'bfe6a09e667f3bcc'],
        ),
        (
          ['7fefffffffffffff', 'ffefffffffffffff'],
          ['3fe6a09e667f3bcc', 'bfe6a09e667f3bcc'],
        ),
        (
          [
            '7fefffffffffffff',
            '0000000000000001',
            '8000000000000001',
            '8000000000000000',
            '0000000000000000',
          ],
          [
            '3ff0000000000000',
            '0000000000000000',
            '8000000000000000',
            '8000000000000000',
            '0000000000000000',
          ],
        ),
      ];
      for (final (inputBits, expected) in fixtures) {
        final input = inputBits.map(fromBits).toList();
        expect(unitVector(input).map(bits), orderedEquals(expected));
        expect(input.map(bits), orderedEquals(inputBits));
      }
    },
  );

  test(
    'normalization matches legacy Float64 bits across finite exponent patterns',
    () {
      final random = math.Random(20261113);
      for (var trial = 0; trial < 140; trial++) {
        final length = [1, 2, 3, 4, 511, 512, 513][trial % 7];
        final input = <double>[];
        while (input.length < length) {
          final hi = random.nextInt(0x100000000);
          final lo = random.nextInt(0x100000000);
          final b = ByteData(8)
            ..setUint32(0, hi, Endian.big)
            ..setUint32(4, lo, Endian.big);
          final value = b.getFloat64(0, Endian.big);
          if (value.isFinite) input.add(value);
        }
        if (input.every((v) => v == 0)) input[0] = 1;
        final before = input.map(bits).toList();
        expect(
          unitVector(input).map(bits),
          orderedEquals(referenceUnit(input).map(bits)),
          reason: 'trial=$trial length=$length',
        );
        expect(input.map(bits), orderedEquals(before));
      }
    },
  );

  test(
    'Float32 codec round-trips signed-zero subnormal and finite boundary bytes',
    () {
      const words = [
        0x00000000,
        0x80000000,
        0x00000001,
        0x80000001,
        0x007fffff,
        0x807fffff,
        0x00800000,
        0x80800000,
        0x3f800000,
        0xbf800000,
        0x7f7fffff,
        0xff7fffff,
      ];
      final raw = ByteData(words.length * 4);
      for (var i = 0; i < words.length; i++) {
        raw.setUint32(i * 4, words[i], Endian.little);
      }
      final expected = Uint8List.fromList(raw.buffer.asUint8List());
      for (final offset in [0, 1, 2, 3, 4]) {
        final backing = Uint8List(expected.length + offset + 9)
          ..fillRange(0, expected.length + offset + 9, 0x55);
        backing.setRange(offset, offset + expected.length, expected);
        final slice = Uint8List.sublistView(
          backing,
          offset,
          offset + expected.length,
        );
        final output = DerivedCodec.vector(slice, words.length)!;
        expect(
          DerivedCodec.encodeVector(output),
          orderedEquals(expected),
          reason: 'offset=$offset',
        );
        expect(slice, orderedEquals(expected));
        slice.fillRange(0, slice.length, 0);
        expect(
          DerivedCodec.encodeVector(output),
          orderedEquals(expected),
          reason: 'owned buffer offset=$offset',
        );
      }
    },
  );

  test('all-zero and nonfinite bit patterns reject without mutating input', () {
    for (final hex in [
      '0000000000000000',
      '8000000000000000',
      '7ff0000000000000',
      'fff0000000000000',
      '7ff8000000000001',
      '7ff0000000000001',
      'fff8000000001234',
    ]) {
      final input = [fromBits(hex)];
      final original = input.map(bits).toList();
      expect(() => unitVector(input), throwsA(isA<NotebookException>()));
      expect(input.map(bits), orderedEquals(original));
    }
    for (final word in [
      0x7f800000,
      0xff800000,
      0x7fc00001,
      0x7f800001,
      0xffc01234,
    ]) {
      final bytes = ByteData(4)..setUint32(0, word, Endian.little);
      final raw = bytes.buffer.asUint8List();
      final saved = Uint8List.fromList(raw);
      expect(DerivedCodec.vector(raw, 1), isNull);
      expect(
        DerivedCodec.encodeVector([bytes.getFloat32(0, Endian.little)]),
        isNull,
      );
      expect(raw, orderedEquals(saved));
    }
  });
}
