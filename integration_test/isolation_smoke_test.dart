import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:nianxia/app/notebook.dart';
import 'package:path/path.dart' as p;

import 'support/isolated_validation.dart';

void main() {
  final binding = initializeIsolatedValidation();
  testWidgets('独立应用私有库写入后可重开，正式应用不可作为目标', (tester) async {
    final identity = await requireIsolatedValidation();
    final directory = await Directory.systemTemp.createTemp(
      'nianxia-isolation-',
    );
    Notebook? book;
    try {
      book = await Notebook.open(directory);
      final saved = await book.saveText('隔离验证夹具');
      await book.close();
      book = await Notebook.open(directory);
      expect((await book.get(saved.id))?.body, '隔离验证夹具');
      binding.reportData = validationResult(
        passed: true,
        metrics: {'reopenedRecords': 1},
      );
      final runId = binding.reportData!['runId'] as String;
      final resultFile = File(
        p.join(
          identity['cacheRoot'] as String,
          'validation-results',
          '$runId.json',
        ),
      );
      expect(await resultFile.exists(), isFalse);
    } catch (_) {
      binding.reportData = validationResult(passed: false);
      rethrow;
    } finally {
      await book?.close();
      await directory.delete(recursive: true);
    }
  });
}
