import 'dart:async';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nianxia/app/notebook.dart';
import 'package:nianxia/data/model_store.dart';
import 'package:nianxia/platform/local_models.dart';
import 'package:nianxia/ui/app.dart';
import 'package:nianxia/ui/settings.dart';
import 'package:share_plus/share_plus.dart' show XFile;

import 'support/async_storage_tester.dart';
import 'support/model_bundle_fixture.dart';

final class _ModelInput extends PlatformFile {
  _ModelInput(this.file);
  final File file;
  @override
  String get name => file.uri.pathSegments.last;
  @override
  Uri get uri => file.uri;
  @override
  XFile get xFile => XFile(file.path);
  @override
  int? lengthSync() => file.lengthSync();
  @override
  Future<int?> length() => file.length();
  @override
  Future<Uint8List> readAsBytes() => throw StateError('不可一次读入整个模型');
  @override
  Stream<Uint8List> readAsByteStream() =>
      file.openRead().map(Uint8List.fromList);
}

class ControlledPicker extends FilePickerPlatform {
  Future<List<PlatformFile>> Function() selectMany = () async => [];
  @override
  Future<List<PlatformFile>> pickFiles({
    String? dialogTitle,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Function(FilePickerStatus)? onFileLoading,
    int compressionQuality = 0,
    AndroidOptions androidOptions = const AndroidOptions(),
    DarwinOptions darwinOptions = const DarwinOptions(),
    WindowsOptions windowsOptions = const WindowsOptions(),
    LinuxOptions linuxOptions = const LinuxOptions(),
    WebOptions webOptions = const WebOptions(),
  }) => selectMany();

  Future<PlatformFile?> Function() select = () async => null;
  @override
  Future<PlatformFile?> pickFile({
    String? dialogTitle,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Function(FilePickerStatus)? onFileLoading,
    int compressionQuality = 0,
    AndroidOptions androidOptions = const AndroidOptions(),
    DarwinOptions darwinOptions = const DarwinOptions(),
    WindowsOptions windowsOptions = const WindowsOptions(),
    LinuxOptions linuxOptions = const LinuxOptions(),
    WebOptions webOptions = const WebOptions(),
  }) => select();
}

void main() {
  late Directory home;
  late Notebook book;
  late FilePickerPlatform originalPicker;
  late ControlledPicker picker;
  setUp(() async {
    home = await Directory.systemTemp.createTemp('nianxia-settings-');
    book = await Notebook.open(home);
    await book.saveText('必须保留的内容');
    originalPicker = FilePickerPlatform.instance;
    picker = ControlledPicker();
    FilePickerPlatform.instance = picker;
  });
  tearDown(() async {
    FilePickerPlatform.instance = originalPicker;
    await TestWidgetsFlutterBinding.instance.runAsync(() async {
      await book.close();
      await home.delete(recursive: true);
    });
  });

  Future<void> openCloudSettings(
    WidgetTester tester,
    Future<Object?> Function(MethodCall) handle,
  ) async {
    const channel = MethodChannel(
      'plugins.it_nomads.com/flutter_secure_storage',
    );
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, handle);
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    await tester.pumpWidget(
      MaterialApp(
        home: SettingsPage(
          book: book,
          themeMode: ThemeMode.light,
          onTheme: (_) => true,
        ),
      ),
    );
    await tester.scrollUntilVisible(
      find.text('可选云端整理'),
      280,
      scrollable: find.byType(Scrollable).first,
    );
    await Scrollable.ensureVisible(
      tester.element(find.text('可选云端整理')),
      alignment: .08,
    );
    await tester.pumpAndSettle();
  }

  testWidgets('保存后读回失败不显示成功，重查只读取不重发', (tester) async {
    var reads = 0;
    var writes = 0;
    String? stored;
    await openCloudSettings(tester, (call) async {
      if (call.method == 'write') {
        writes++;
        stored = call.arguments['value'] as String;
        return null;
      }
      if (call.method != 'read') throw StateError(call.method);
      if (++reads == 2) {
        throw PlatformException(
          code: 'unavailable',
          message: 'test-private-value',
        );
      }
      return stored;
    });
    final entry = find.byType(TextField);
    final controller = tester.widget<TextField>(entry).controller!;
    await tester.enterText(entry, ' test-private-value ');
    await tester.tap(find.text('保存密钥'));
    await tester.pumpAndSettle();
    expect(stored, 'test-private-value');
    expect(controller.text, isEmpty);
    expect(entry, findsNothing);
    expect(find.text('保存密钥'), findsNothing);
    expect(find.textContaining('密钥已保存'), findsNothing);
    expect(find.textContaining('test-private-value'), findsNothing);
    expect(find.textContaining('无法确认'), findsOneWidget);
    await tester.ensureVisible(find.text('重新检查密钥'));
    await tester.tap(find.text('重新检查密钥'));
    await tester.pumpAndSettle();
    expect(find.textContaining('无法确认'), findsNothing);
    expect(find.textContaining('已配置 DeepSeek 密钥'), findsOneWidget);
    expect(find.text('清除密钥'), findsOneWidget);
    expect((reads, writes), (3, 1));
  });

  testWidgets('安全存储没有实际替换或删除时不声称成功', (tester) async {
    var clears = 0;
    var writes = 0;
    await openCloudSettings(tester, (call) async {
      if (call.method == 'write') writes++;
      if (call.method == 'delete') clears++;
      return call.method == 'read' ? 'unchanged-test' : null;
    });
    await tester.enterText(find.byType(TextField), 'replacement-test');
    await tester.tap(find.text('保存密钥'));
    await tester.pumpAndSettle();
    expect(find.textContaining('密钥已保存'), findsNothing);
    expect(find.textContaining('密钥未更新'), findsOneWidget);
    await tester.ensureVisible(find.text('清除密钥'));
    await tester.tap(find.text('清除密钥'));
    await tester.pumpAndSettle();
    expect(find.textContaining('密钥已清除'), findsNothing);
    expect(find.textContaining('密钥仍在设备上'), findsOneWidget);
    expect(find.textContaining('unchanged-test'), findsNothing);
    expect(find.text('清除密钥'), findsOneWidget);
    expect((writes, clears), (1, 1));
  });

  testWidgets('安全存储读写期间禁止重复操作，输入法不记住密钥', (tester) async {
    final first = Completer<String?>();
    final pending = Completer<void>();
    var reads = 0;
    var writes = 0;
    String? stored;
    await openCloudSettings(tester, (call) async {
      if (call.method == 'write') {
        writes++;
        await pending.future;
        stored = call.arguments['value'] as String;
      }
      if (call.method == 'delete') stored = null;
      if (call.method == 'read') return ++reads == 1 ? first.future : stored;
      return null;
    });
    FilledButton save() =>
        tester.widget<FilledButton>(find.widgetWithText(FilledButton, '保存密钥'));
    expect(find.text('保存密钥'), findsNothing);
    expect(find.byType(TextField), findsNothing);
    first.complete(null);
    await tester.pumpAndSettle();
    final entry = find.byType(TextField);
    final field = tester.widget<TextField>(entry);
    expect(field.obscureText, isTrue);
    expect(field.enableIMEPersonalizedLearning, isFalse);
    expect(field.autofillHints, isNull);
    await tester.enterText(entry, 'value-for-test');
    final invoke = save().onPressed!;
    invoke();
    invoke();
    await tester.pumpAndSettle();
    expect(writes, 1);
    expect(save().onPressed, isNull);
    expect(tester.widget<TextField>(entry).enabled, isFalse);
    pending.complete();
    await tester.pumpAndSettle();
    expect(find.textContaining('密钥已保存'), findsOneWidget);
    await tester.ensureVisible(find.text('清除密钥'));
    await tester.tap(find.text('清除密钥'));
    await tester.pumpAndSettle();
    expect(find.text('清除密钥'), findsNothing);
    expect(stored, isNull);
    expect(reads, 3);
  });

  testWidgets('首读或清除失败时允许重新检查，不声称已关闭', (tester) async {
    var reads = 0;
    var deletes = 0;
    String? stored = 'retained-for-test';
    await openCloudSettings(tester, (call) async {
      if (call.method == 'read') {
        if (++reads == 1) {
          throw PlatformException(code: 'locked', message: stored);
        }
        return stored;
      }
      if (call.method == 'delete') {
        deletes++;
        stored = null;
        throw PlatformException(code: 'unknown');
      }
      throw StateError(call.method);
    });
    expect(find.textContaining('无法确认'), findsOneWidget);
    expect(find.textContaining('retained-for-test'), findsNothing);
    await tester.tap(find.text('重新检查密钥'));
    await tester.pumpAndSettle();
    expect(find.textContaining('已配置 DeepSeek 密钥'), findsOneWidget);
    await tester.ensureVisible(find.text('清除密钥'));
    await tester.tap(find.text('清除密钥'));
    await tester.pumpAndSettle();
    expect(find.textContaining('密钥已清除'), findsNothing);
    expect(find.textContaining('默认关闭'), findsNothing);
    expect(find.textContaining('无法确认'), findsOneWidget);
    await tester.tap(find.text('重新检查密钥'));
    await tester.pumpAndSettle();
    expect(find.textContaining('无法确认'), findsNothing);
    expect(find.textContaining('默认关闭'), findsOneWidget);
    expect(find.text('清除密钥'), findsNothing);
    expect((reads, deletes), (3, 1));
  });

  testWidgets('关闭设置后收到的密钥操作结果不影响其他页面', (tester) async {
    final end = Completer<void>();
    var writes = 0;
    await openCloudSettings(tester, (call) async {
      if (call.method == 'write') {
        writes++;
        await end.future;
      }
      return null;
    });
    await tester.enterText(find.byType(TextField), 'test-only');
    await tester.tap(find.text('保存密钥'));
    await tester.pump();
    expect(writes, 1);
    await tester.pumpWidget(
      const MaterialApp(home: Scaffold(body: Text('本机手记'))),
    );
    end.complete();
    await tester.pumpAndSettle();
    expect(find.text('本机手记'), findsOneWidget);
    expect(find.textContaining('密钥'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('设置和许可页标明当前安装包的版本和构建号', (tester) async {
    final raw = await storageRead(
      tester,
      () => File('pubspec.yaml').readAsString(),
    );
    final match = RegExp(
      r'^version: ([^+\s]+)\+(\d+)$',
      multiLine: true,
    ).firstMatch(raw)!;
    final label = '${match[1]} (${match[2]})';
    await tester.pumpWidget(
      MaterialApp(
        home: SettingsPage(
          book: book,
          themeMode: ThemeMode.light,
          onTheme: (_) => true,
        ),
      ),
    );
    await pumpStorageAndSettle(tester);
    final link = find.text('版本与开源许可');
    await tester.scrollUntilVisible(
      link,
      350,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    expect(find.text(label), findsOneWidget);
    await tester.tap(link);
    await tester.pumpAndSettle();
    final page = tester.widget<LicensePage>(find.byType(LicensePage));
    expect(page.applicationName, '念下');
    expect(page.applicationVersion, label);
    await tester.pageBack();
    await tester.pumpAndSettle();
  });

  testWidgets('从任一模型选择整包可以同时导入未就绪模型，选错 ZIP 可重试', (tester) async {
    final store = ModelStore(Directory('${home.path}/models'), bundleModels());
    final runtime = LocalModels(store);
    addTearDown(runtime.dispose);
    final bad = await storageRead(
      tester,
      () => File('${home.path}/备份.zip').writeAsBytes([1, 2, 3]),
    );
    final valid = await storageRead(tester, () => writeModelBundle(home));
    await tester.pumpWidget(
      MaterialApp(
        home: SettingsPage(
          book: book,
          models: runtime,
          themeMode: ThemeMode.light,
          onTheme: (_) => true,
          modelsFirst: true,
        ),
      ),
    );
    await pumpStorageAndSettle(tester);
    Future<void> select(File source) async {
      picker.selectMany = () async => [_ModelInput(source)];
      await tester.tap(find.text('从文件导入').last);
      await pumpStorageAndSettle(tester);
      expect(find.textContaining('离线模型 ZIP'), findsOneWidget);
      expect(find.textContaining('已就绪'), findsOneWidget);
      await tester.tap(find.text('选择文件'));
      await pumpStorageAndSettle(tester);
    }

    await select(bad);
    for (
      var i = 0;
      i < 80 && find.textContaining('无法识别模型包').evaluate().isEmpty;
      i++
    ) {
      await pumpStorageAndSettle(tester);
    }
    expect(find.textContaining('无法识别模型包'), findsOneWidget);
    expect(find.text('从文件导入'), findsNWidgets(2));
    await tester.pump(const Duration(seconds: 6));
    await tester.pumpAndSettle();
    await select(valid);
    for (
      var i = 0;
      i < 80 && find.text('已就绪，可离线使用').evaluate().length != 2;
      i++
    ) {
      await pumpStorageAndSettle(tester);
    }
    expect(find.text('已就绪，可离线使用'), findsNWidgets(2));
    expect(find.text('从文件导入'), findsNothing);
    expect(
      (await storageRead(tester, () => book.records)).single.body,
      '必须保留的内容',
    );
    expect(valid.existsSync(), isTrue);
    expect(bad.existsSync(), isTrue);
  });

  testWidgets('本地模型可先取消、拒绝不完整选择，再导入全部文件，笔记不变', (tester) async {
    ModelFile entry(String name, List<int> bytes) => ModelFile(
      name: name,
      url: Uri.parse('https://huggingface.co/test/$name'),
      bytes: bytes.length,
      sha256: sha256.convert(bytes).toString(),
    );
    final model = ModelSpec(
      id: 'sensevoice',
      version: 'pinned',
      label: '离线语音',
      files: [
        entry('model.onnx', [1, 2, 3]),
        entry('tokens.txt', [4]),
      ],
    );
    final store = ModelStore(Directory('${home.path}/models'), [model]);
    final runtime = LocalModels(store);
    addTearDown(runtime.dispose);
    final weights = _ModelInput(
      await storageRead(
        tester,
        () => File('${home.path}/renamed.onnx').writeAsBytes([1, 2, 3]),
      ),
    );
    final tokens = _ModelInput(
      await storageRead(
        tester,
        () => File('${home.path}/words.txt').writeAsBytes([4]),
      ),
    );
    await tester.pumpWidget(
      MaterialApp(
        home: SettingsPage(
          book: book,
          models: runtime,
          themeMode: ThemeMode.light,
          onTheme: (_) => true,
          modelsFirst: true,
        ),
      ),
    );
    await pumpStorageAndSettle(tester);
    Future<void> choose() async {
      await tester.tap(find.text('从文件导入'));
      await pumpStorageAndSettle(tester);
      expect(find.textContaining('model.onnx'), findsOneWidget);
      expect(find.textContaining('tokens.txt'), findsOneWidget);
      await tester.tap(find.text('选择文件'));
      await pumpStorageAndSettle(tester);
    }

    await choose();
    expect(find.text('下载模型'), findsOneWidget);
    expect(store.errors, isEmpty);
    picker.selectMany = () async => [weights];
    await choose();
    expect(find.textContaining('请选择完整'), findsOneWidget);
    final selecting = Completer<List<PlatformFile>>();
    picker.selectMany = () => selecting.future;
    await choose();
    expect(find.text('正在读取模型文件…'), findsOneWidget);
    selecting.complete([weights, weights]);
    for (var i = 0; i < 80 && store.errors[model.id] == null; i++) {
      await pumpStorageAndSettle(tester);
    }
    await pumpStorageAndSettle(tester);
    expect(store.errors[model.id], contains('未能导入'));
    expect(find.textContaining('未能导入'), findsOneWidget);
    picker.selectMany = () async => [tokens, weights];
    await choose();
    for (var i = 0; i < 80 && find.text('已就绪，可离线使用').evaluate().isEmpty; i++) {
      await pumpStorageAndSettle(tester);
    }
    expect(find.text('已就绪，可离线使用'), findsOneWidget);
    expect(find.text('从文件导入'), findsNothing);
    expect(
      (await storageRead(tester, () => book.records)).single.body,
      '必须保留的内容',
    );
  });

  Future<void> openRestore(WidgetTester tester) async {
    await tester.ensureVisible(find.text('恢复备份'));
    await pumpStorageAndSettle(tester);
    await tester.tap(find.text('恢复备份'));
    await pumpStorageAndSettle(tester);
    await tester.tap(find.text('选择备份'));
    await tester.pump();
  }

  Future<void> launch(WidgetTester tester) async {
    await tester.pumpWidget(NianxiaApp(book: book));
    await pumpStorageAndSettle(tester);
    await tester.tap(find.byTooltip('设置'));
    await pumpStorageAndSettle(tester);
    await tester.scrollUntilVisible(
      find.text('恢复备份'),
      300,
      scrollable: find.byType(Scrollable).first,
    );
  }

  testWidgets('选取备份失败有明确反馈，可重试并取消，已有记录不变', (tester) async {
    picker.select = () async => throw PlatformException(code: 'picker_failed');
    await launch(tester);
    await openRestore(tester);
    await pumpStorageAndSettle(tester);
    expect(tester.takeException(), isNull);
    expect(find.textContaining('操作失败，请检查权限'), findsOneWidget);
    picker.select = () async => null;
    await openRestore(tester);
    await pumpStorageAndSettle(tester);
    expect(find.text('已取消选择备份'), findsOneWidget);
    expect(
      (await storageRead(tester, () => book.records)).single.body,
      '必须保留的内容',
    );
    expect(
      tester
          .widget<OutlinedButton>(find.widgetWithText(OutlinedButton, '恢复备份'))
          .onPressed,
      isNotNull,
    );
  });

  testWidgets('等待系统选取备份时禁止重复恢复和导出，取消后可继续操作', (tester) async {
    final selection = Completer<PlatformFile?>();
    picker.select = () => selection.future;
    await launch(tester);
    await openRestore(tester);
    await tester.pump(const Duration(milliseconds: 400));
    for (final label in ['恢复备份', '完整备份（未加密）']) {
      expect(
        tester
            .widget<OutlinedButton>(find.widgetWithText(OutlinedButton, label))
            .onPressed,
        isNull,
      );
    }
    selection.complete(null);
    await pumpStorageAndSettle(tester);
    expect(find.text('已取消选择备份'), findsOneWidget);
    expect(
      (await storageRead(tester, () => book.records)).single.body,
      '必须保留的内容',
    );
  });
}
