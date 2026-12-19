import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path/path.dart' as p;

const validationApplicationId = 'app.nianxia.nianxia.test';
const _system = MethodChannel('app.nianxia/system');

bool isIsolatedValidationIdentity(
  Map<String, Object?> identity, {
  required String platform,
  required String temporaryPath,
}) {
  if (identity['applicationId'] != validationApplicationId) return false;
  final cache = identity['cacheRoot'];
  final roots = identity['temporaryRoots'];
  if (cache is! String || roots is! List || roots.isEmpty) return false;
  final normalized = p.normalize(temporaryPath);
  bool allowedRoot(Object? value) {
    if (value is! String ||
        !p.isAbsolute(value) ||
        p.normalize(value) != value) {
      return false;
    }
    if (platform == 'android') {
      return RegExp(
        r'^/data/(?:user/0|data)/app\.nianxia\.nianxia\.test/(?:cache|code_cache)$',
      ).hasMatch(value);
    }
    if (platform == 'ios') {
      return RegExp(
        r'/Containers/Data/Application/[0-9A-Fa-f-]{36}/(?:tmp|Library/Caches)$',
      ).hasMatch(value);
    }
    return false;
  }

  return allowedRoot(cache) &&
      roots.every(allowedRoot) &&
      roots.any(
        (root) => normalized == root || p.isWithin(root as String, normalized),
      );
}

Future<Map<String, Object?>> _identity() async {
  final value = await _system.invokeMapMethod<String, Object?>(
    'validationIdentity',
  );
  if (value == null ||
      !isIsolatedValidationIdentity(
        value,
        platform: Platform.operatingSystem,
        temporaryPath: Directory.systemTemp.resolveSymbolicLinksSync(),
      )) {
    throw StateError('验证只允许在已核验身份的独立测试应用私有缓存中执行。');
  }
  return value;
}

Future<Map<String, Object?>> requireIsolatedValidation() => _identity();

// Android may deliver the first Flutter frame before the Activity gains
// focus. Wait on the same predicate as native start, never retry a mic call.
Future<void> waitForCaptureWindow(WidgetTester tester) async {
  if (!Platform.isAndroid) return;
  const channel = MethodChannel('app.nianxia/capture');
  final clock = Stopwatch()..start();
  while (clock.elapsed < const Duration(seconds: 10)) {
    if (await channel.invokeMethod<bool>('validationCaptureFocus') == true) {
      return;
    }
    await tester.pump(const Duration(milliseconds: 50));
  }
  throw StateError('录音验证窗口未获得焦点。');
}

IntegrationTestWidgetsFlutterBinding initializeIsolatedValidation() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  // Teardowns run in reverse registration order. Publish after the widget
  // tests and before Flutter's binding makes the driver response available.
  tearDownAll(() async {
    final candidate = binding.reportData;
    final failure = candidate?['passed'] == false
        ? candidate!
        : validationResult(passed: false);
    final result =
        candidate?['passed'] == true && binding.failureMethodsDetails.isEmpty
        ? candidate!
        : failure;
    binding.reportData = failure;
    await _publishValidationResult(result);
    binding.reportData = result;
  });
  return binding;
}

Future<void> writeRecordingCheckpoint() async {
  final identity = await _identity();
  const runId = String.fromEnvironment('VALIDATION_RUN_ID');
  const testCase = String.fromEnvironment('VALIDATION_CASE');
  if (!RegExp(
        r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$',
      ).hasMatch(runId) ||
      testCase != 'capture-matrix') {
    throw StateError('缺少有效的熄屏验证标识。');
  }
  final data = {
    'applicationId': validationApplicationId,
    'runId': runId,
    'case': testCase,
  };
  final directory = await Directory(
    p.join(identity['cacheRoot'] as String, 'validation-progress'),
  ).create(recursive: true);
  final output = File(p.join(directory.path, '${data['runId']}.json'));
  final partial = File('${output.path}.partial');
  await partial.writeAsString(
    jsonEncode({...data, 'phase': 'recording'}),
    flush: true,
  );
  await partial.rename(output.path);
}

// Match ValidationResultProvider before writing a receipt. An unreadable
// metric otherwise looks like a missing result to the device runner.
bool validValidationMetrics(Map<String, num> metrics) {
  final key = RegExp(r'^[A-Za-z0-9_]{1,64}$');
  return metrics.length <= 128 &&
      metrics.keys.every(key.hasMatch) &&
      metrics.values.every((value) => value.isFinite);
}

Map<String, Object?> validationResult({
  required bool passed,
  Map<String, num> metrics = const {},
}) {
  const runId = String.fromEnvironment('VALIDATION_RUN_ID');
  const testCase = String.fromEnvironment('VALIDATION_CASE');
  if (!RegExp(
        r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$',
      ).hasMatch(runId) ||
      !RegExp(r'^[a-z-]{1,64}$').hasMatch(testCase)) {
    throw StateError('缺少有效的验证运行标识。');
  }
  if (!validValidationMetrics(metrics)) {
    throw StateError('验证指标格式无效。');
  }
  return {
    'applicationId': validationApplicationId,
    'runId': runId,
    'case': testCase,
    'passed': passed,
    'metrics': Map<String, num>.unmodifiable(metrics),
  };
}

Future<void> writeValidationResult({
  required bool passed,
  Map<String, num> metrics = const {},
}) => _publishValidationResult(
  validationResult(passed: passed, metrics: metrics),
);

Future<void> _publishValidationResult(Map<String, Object?> data) async {
  final identity = await _identity();
  final directory = await Directory(
    p.join(identity['cacheRoot'] as String, 'validation-results'),
  ).create(recursive: true);
  final output = File(p.join(directory.path, '${data['runId']}.json'));
  final partial = File('${output.path}.partial');
  await partial.writeAsString(jsonEncode(data), flush: true);
  await partial.rename(output.path);
}
