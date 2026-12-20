import 'dart:convert';
import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:file_picker/file_picker.dart';
import 'package:share_plus/share_plus.dart' show XFile;
import 'package:nianxia/app/notebook.dart';
import 'package:nianxia/app/backup.dart';
import 'package:nianxia/app/diagnostics.dart';
import 'package:nianxia/domain/backup_operation.dart';
import 'package:nianxia/domain/diagnostic_event.dart';
import 'package:nianxia/ui/settings.dart';
import 'package:nianxia/ui/export_destination.dart';
import 'package:nianxia/ui/backup_password.dart';

import 'encrypted_backup_test.dart' show ControlledCipher;
import 'settings_test.dart' show ControlledPicker;
import 'support/async_storage_tester.dart';

final class _Picked extends PlatformFile {
  _Picked(this.file);
  final File file;
  @override
  String get name => 'renamed.backup';
  @override
  Uri get uri => Uri.file(file.path);
  @override
  XFile get xFile => XFile(file.path);
  @override
  int? lengthSync() => file.lengthSync();
  @override
  Future<int?> length() => file.length();
  @override
  Future<Uint8List> readAsBytes() => file.readAsBytes();
  @override
  Stream<Uint8List> readAsByteStream() =>
      file.openRead().map(Uint8List.fromList);
}

class _Cipher extends ControlledCipher {
  List<int>? seen;
  @override
  Future<void> decrypt({
    required String inputPath,
    required String outputPath,
    required Uint8List passwordUtf8,
    required KdfPolicy policy,
    required BackupCancel cancel,
    void Function(double)? progress,
  }) {
    seen = List.of(passwordUtf8);
    return super.decrypt(
      inputPath: inputPath,
      outputPath: outputPath,
      passwordUtf8: passwordUtf8,
      policy: policy,
      cancel: cancel,
      progress: progress,
    );
  }
}

void main() {
  late Directory home;
  late Notebook book;
  late Notebook source;
  late FilePickerPlatform old;
  late ControlledPicker picker;
  setUp(() async {
    home = await Directory.systemTemp.createTemp('nx-password-ui-');
    book = await Notebook.open(home);
    source = await Notebook.open(Directory('${home.path}/source'));
    old = FilePickerPlatform.instance;
    picker = ControlledPicker();
    FilePickerPlatform.instance = picker;
  });
  tearDown(() async {
    FilePickerPlatform.instance = old;
    await TestWidgetsFlutterBinding.instance.runAsync(() async {
      await source.close();
      await book.close();
      await home.delete(recursive: true);
    });
  });
  for (final encrypted in [false, true]) {
    testWidgets('只列出可用的完整备份方式并明确导出用途 encrypted=$encrypted', (tester) async {
      final service = BackupService(
        book,
        cipher: encrypted ? ControlledCipher() : null,
      );
      await tester.pumpWidget(
        MaterialApp(
          home: SettingsPage(
            book: book,
            themeMode: ThemeMode.light,
            backupService: service,
            onTheme: (_) => true,
          ),
        ),
      );
      await pumpStorageAndSettle(tester);
      final restore = find.text('恢复备份');
      await tester.scrollUntilVisible(
        restore,
        300,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      final full = find.text('完整备份（未加密）');
      final password = find.text('密码完整备份');
      expect(full, encrypted ? findsNothing : findsOneWidget);
      expect(password, encrypted ? findsOneWidget : findsNothing);
      final readable = find.text('导出文本与音频（未加密）');
      expect(readable, findsOneWidget);
      expect(find.textContaining('不能用于恢复'), findsOneWidget);
      expect(find.textContaining(encrypted ? '忘记密码' : '均未加密'), findsOneWidget);
      await tester.ensureVisible(readable);
      await tester.pumpAndSettle();
      await tester.tap(readable);
      await tester.pumpAndSettle();
      expect(find.text('导出文本与音频？'), findsOneWidget);
      expect(find.textContaining('不能用于完整恢复'), findsOneWidget);
      expect(find.textContaining('云盘'), findsWidgets);
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
    });
  }
  testWidgets(
    'restoreNeedsPasswordAndShowsConflictSummary without trimming password',
    (tester) async {
      const password = '  密码 AbC123中文+  ';
      final cipher = _Cipher();
      late File archive;
      late File replacement;
      await storageRead(tester, () async {
        final original = await book.saveText('synthetic original retained');
        await source.repository.insert(
          Record.fromJson({
            ...original.toJson(),
            'body': 'synthetic incoming conflict',
          }),
        );
        archive = await BackupService(source, cipher: cipher).exportEncrypted(
          passwordUtf8: Uint8List.fromList(utf8.encode(password)),
        );
        await source.saveText('synthetic replacement only');
        replacement = await BackupService(source, cipher: cipher)
            .exportEncrypted(
              passwordUtf8: Uint8List.fromList(utf8.encode(password)),
            );
      });
      picker.select = () async => _Picked(archive);
      await tester.pumpWidget(
        MaterialApp(
          home: SettingsPage(
            book: book,
            themeMode: ThemeMode.dark,
            onTheme: (_) async => true,
            backupService: BackupService(book, cipher: cipher),
          ),
        ),
      );
      await pumpStorageAndSettle(tester);
      await tester.scrollUntilVisible(
        find.text('恢复备份'),
        350,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.ensureVisible(find.text('恢复备份'));
      await pumpStorageAndSettle(tester);
      await tester.tap(find.text('恢复备份'));
      await pumpStorageAndSettle(tester);
      await tester.tap(find.text('选择备份'));
      for (
        var i = 0;
        i < 60 && find.byKey(const Key('backup-password')).evaluate().isEmpty;
        i++
      ) {
        await pumpStorageAndSettle(tester);
      }
      expect(find.byKey(const Key('backup-password')), findsOneWidget);
      await storageRead(tester, () => replacement.copy(archive.path));
      await tester.enterText(
        find.byKey(const Key('backup-password')),
        password,
      );
      await tester.tap(find.text('继续恢复'));
      for (var i = 0; i < 90; i++) {
        await pumpStorageAndSettle(tester);
        if (find.textContaining('恢复完成：').evaluate().isNotEmpty) break;
      }
      expect(find.textContaining('冲突 1'), findsOneWidget);
      expect(cipher.seen, utf8.encode(password));
      expect(
        (await storageRead(tester, () => book.records)).map((row) => row.body),
        unorderedEquals([
          'synthetic original retained',
          'synthetic incoming conflict',
        ]),
      );
    },
  );
  testWidgets('小屏双倍字号能读完恢复说明，Android 提醒长按 ZIP，取消不打开文件页', (tester) async {
    tester.view.physicalSize = const Size(320, 568);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    var selections = 0;
    picker.select = () async {
      selections++;
      return null;
    };
    for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(platform: platform),
          home: SettingsPage(
            book: book,
            themeMode: ThemeMode.light,
            onTheme: (_) async => true,
          ),
        ),
      );
      await pumpStorageAndSettle(tester);
      final button = find.text('恢复备份');
      await tester.scrollUntilVisible(
        button,
        250,
        scrollable: find.byType(Scrollable).first,
      );
      await pumpStorageAndSettle(tester);
      await tester.ensureVisible(button);
      await pumpStorageAndSettle(tester);
      await tester.tap(button);
      await pumpStorageAndSettle(tester);
      expect(
        find.textContaining('长按'),
        platform == TargetPlatform.android ? findsOneWidget : findsNothing,
      );
      expect(find.textContaining('不覆盖'), findsOneWidget);
      final dialog = find.byType(AlertDialog);
      final description = find.descendant(
        of: dialog,
        matching: find.textContaining('不覆盖'),
      );
      final scroll = Scrollable.maybeOf(tester.element(description));
      expect(scroll, isNotNull);
      expect(scroll!.position.maxScrollExtent, greaterThan(0));
      await Scrollable.ensureVisible(tester.element(description), alignment: 1);
      await pumpStorageAndSettle(tester);
      expect(
        tester.getBottomLeft(description).dy,
        lessThanOrEqualTo(tester.getTopLeft(find.text('取消')).dy),
      );
      expect(find.text('选择备份').hitTestable(), findsOneWidget);
      await tester.tap(find.text('取消'));
      await pumpStorageAndSettle(tester);
      expect(selections, 0);
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets('恢复入口在屏幕底部时，大字下仍能直接读到完整的恢复结果', (tester) async {
    tester.view.physicalSize = const Size(360, 700);
    tester.view.devicePixelRatio = 1;
    tester.view.padding = const FakeViewPadding(bottom: 32);
    tester.platformDispatcher.textScaleFactorTestValue = 1.5;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPadding);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    late File archive;
    await storageRead(tester, () async {
      await source.saveText('待恢复的内容');
      archive = await BackupService(source).export();
    });
    picker.select = () async => _Picked(archive);
    await tester.pumpWidget(
      MaterialApp(
        home: SettingsPage(
          book: book,
          themeMode: ThemeMode.light,
          onTheme: (_) async => true,
        ),
      ),
    );
    await pumpStorageAndSettle(tester);
    final button = find.text('恢复备份');
    await tester.scrollUntilVisible(
      button,
      280,
      scrollable: find.byType(Scrollable).first,
    );
    await Scrollable.ensureVisible(tester.element(button), alignment: 1);
    await pumpStorageAndSettle(tester);
    await tester.tap(button);
    await pumpStorageAndSettle(tester);
    await tester.tap(find.text('选择备份'));
    final summary = find.textContaining('新增 1，跳过 0，冲突 0');
    for (var i = 0; i < 90 && summary.evaluate().isEmpty; i++) {
      await pumpStorageAndSettle(tester);
    }
    expect(summary.hitTestable(), findsOneWidget);
    final rect = tester.getRect(summary);
    expect(
      rect.top,
      greaterThanOrEqualTo(tester.getRect(find.byType(ListView)).top),
    );
    expect(rect.bottom, lessThanOrEqualTo(700 - 32));
    expect(
      (await storageRead(tester, () => book.records)).single.body,
      '待恢复的内容',
    );
    expect(tester.takeException(), isNull);
  });

  for (final (outcome, expected) in [
    ('written', '已写入所选文件'),
    ('cancelled', '已取消保存'),
    ('failed', '写入未确认'),
    ('full', '目标位置空间不足'),
    ('unavailable', '无法打开系统文件页'),
    ('unexpected', '写入未确认'),
  ]) {
    testWidgets('Android 系统文件导出 $outcome，临时文件回收且未自动分享', (tester) async {
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      const system = MethodChannel('app.nianxia/system');
      const sharing = MethodChannel('dev.fluttercommunity.plus/share');
      final destination = File('${home.path}/copy.zip');
      final requests = <MethodCall>[];
      var shares = 0;
      messenger.setMockMethodCallHandler(system, (call) async {
        if (call.method == 'availableStorageBytes') return 1 << 35;
        if (call.method != 'saveExport') return null;
        requests.add(call);
        final leaf = call.arguments['name'] as String;
        if (outcome == 'written') {
          File('${home.path}/exports/$leaf').copySync(destination.path);
        }
        return outcome;
      });
      messenger.setMockMethodCallHandler(sharing, (_) async {
        shares++;
        return '';
      });
      addTearDown(() {
        messenger.setMockMethodCallHandler(system, null);
        messenger.setMockMethodCallHandler(sharing, null);
      });
      await storageRead(tester, () => book.saveText('仅保存到选定文件'));
      await tester.pumpWidget(
        MaterialApp(
          home: SettingsPage(
            book: book,
            themeMode: ThemeMode.light,
            onTheme: (_) async => true,
          ),
        ),
      );
      await pumpStorageAndSettle(tester);
      final button = find.text('完整备份（未加密）');
      await tester.scrollUntilVisible(
        button,
        320,
        scrollable: find.byType(Scrollable).first,
      );
      await pumpStorageAndSettle(tester);
      await tester.ensureVisible(button);
      await pumpStorageAndSettle(tester);
      await tester.tap(button);
      await pumpStorageAndSettle(tester);
      expect(find.textContaining('云盘'), findsWidgets);
      expect(find.text('分享'), findsOneWidget);
      expect(requests, isEmpty);
      await tester.tap(find.text('保存到文件'));
      final result = find.textContaining(expected);
      for (var i = 0; i < 60 && result.evaluate().isEmpty; i++) {
        await pumpStorageAndSettle(tester);
      }
      await pumpStorageAndSettle(tester);
      expect(result.hitTestable(), findsOneWidget);
      expect(requests, hasLength(1));
      expect(shares, 0);
      final request = requests.single.arguments as Map;
      expect(request.keys, unorderedEquals(['kind', 'name']));
      expect(request['kind'], 'backup');
      expect(request['name'], matches(RegExp(r'^nianxia-[0-9a-f-]{36}\.zip$')));
      expect(find.text('取消操作'), findsNothing);
      await storageRead(tester, () async {
        expect(await Directory('${home.path}/exports').list().length, 0);
        expect((await book.records).single.body, '仅保存到选定文件');
        if (outcome == 'written') {
          expect((await BackupService(source).restore(destination)).added, 1);
          expect((await source.records).single.body, '仅保存到选定文件');
        } else {
          expect(await destination.exists(), isFalse);
          expect(find.textContaining('已写入所选文件'), findsNothing);
        }
      });
    });
  }

  testWidgets('iOS 仍从系统分享入口导出，Android 仅在明确选择后才打开分享页', (tester) async {
    for (final platform in [TargetPlatform.iOS, TargetPlatform.android]) {
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(platform: platform),
          home: const Scaffold(body: Text('入口')),
        ),
      );
      await tester.pumpAndSettle();
      final result = chooseExportDestination(
        tester.element(find.text('入口')),
        '导出未加密备份？',
        '选择云盘会使资料离开设备。',
        action: '生成备份',
      );
      await tester.pumpAndSettle();
      final android = platform == TargetPlatform.android;
      expect(find.text('保存到文件'), android ? findsOneWidget : findsNothing);
      await tester.tap(find.text(android ? '分享' : '生成备份'));
      await tester.pumpAndSettle();
      expect(await result, ExportDestination.share);
    }
  });

  testWidgets('diagnostic export requires content preview before sharing', (
    tester,
  ) async {
    final diag = LocalDiagnostics(Directory('${home.path}/diagnostics'));
    addTearDown(diag.close);
    await storageRead(
      tester,
      () => diag.record(
        DiagnosticEvent(
          kind: DiagnosticKind.backup,
          phase: DiagnosticPhase.finalize,
          result: DiagnosticResult.succeeded,
        ),
      ),
    );
    var shares = 0;
    const channel = MethodChannel('dev.fluttercommunity.plus/share');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (_) async {
      shares++;
      return '';
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    await tester.pumpWidget(
      MaterialApp(
        home: SettingsPage(
          book: book,
          themeMode: ThemeMode.dark,
          onTheme: (_) async => true,
          diagnostics: diag,
        ),
      ),
    );
    await pumpStorageAndSettle(tester);
    await tester.scrollUntilVisible(
      find.text('预览诊断导出'),
      350,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.ensureVisible(find.text('预览诊断导出'));
    await pumpStorageAndSettle(tester);
    await tester.tap(find.text('预览诊断导出'));
    await pumpStorageAndSettle(tester);
    expect(find.textContaining('不包含正文、查询、音频、密钥或密码'), findsOneWidget);
    expect(shares, 0);
    expect(find.textContaining('阶段与耗时'), findsOneWidget);
    await tester.tap(find.text('取消'));
    await pumpStorageAndSettle(tester);
    expect(shares, 0);
  });
  testWidgets('诊断不可用时反馈跟随诊断入口，大字下无溢出，也不显示在备份卡片中', (tester) async {
    tester.view.physicalSize = const Size(320, 700);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final diag = LocalDiagnostics(Directory('${home.path}/diagnostics'));
    await storageRead(tester, diag.close);
    await tester.pumpWidget(
      MaterialApp(
        home: SettingsPage(
          book: book,
          themeMode: ThemeMode.dark,
          onTheme: (_) async => true,
          diagnostics: diag,
        ),
      ),
    );
    await pumpStorageAndSettle(tester);
    final button = find.text('预览诊断导出');
    await tester.scrollUntilVisible(
      button,
      320,
      scrollable: find.byType(Scrollable).first,
    );
    await Scrollable.ensureVisible(tester.element(button), alignment: 1);
    await pumpStorageAndSettle(tester);
    await tester.tap(button);
    await pumpStorageAndSettle(tester);
    final feedback = find.textContaining('诊断暂不可用');
    expect(feedback.hitTestable(), findsOneWidget);
    expect(
      tester.getTopLeft(feedback).dy,
      greaterThan(tester.getBottomLeft(button).dy),
    );
    expect(tester.getBottomLeft(feedback).dy, lessThanOrEqualTo(700));
    expect(tester.takeException(), isNull);
  });

  testWidgets('new backup password confirms exact text and rejects mismatch', (
    tester,
  ) async {
    Uint8List? accepted;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () async {
              accepted = await requestBackupPassword(context, creating: true);
            },
            child: const Text('start'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('start'));
    await pumpStorageAndSettle(tester);
    await tester.enterText(
      find.byKey(const Key('backup-password')),
      '  密码 AbC123中文+  ',
    );
    await tester.enterText(
      find.byKey(const Key('backup-password-confirmation')),
      'different password',
    );
    await tester.tap(find.text('生成密码备份'));
    await pumpStorageAndSettle(tester);
    expect(find.text('两次密码不一致，请重新确认。'), findsOneWidget);
    expect(accepted, isNull);
    await tester.enterText(
      find.byKey(const Key('backup-password-confirmation')),
      '  密码 AbC123中文+  ',
    );
    await tester.tap(find.text('生成密码备份'));
    await pumpStorageAndSettle(tester);
    expect(accepted, utf8.encode('  密码 AbC123中文+  '));
    accepted?.fillRange(0, accepted!.length, 0);
  });
  testWidgets(
    'cancelBeforePickerReturns never begins restore after selection arrives',
    (tester) async {
      late File archive;
      await storageRead(tester, () async {
        await book.saveText('synthetic retained');
        await source.saveText('synthetic incoming');
        archive = await BackupService(source).export();
      });
      final selection = Completer<PlatformFile?>();
      picker.select = () => selection.future;
      await tester.pumpWidget(
        MaterialApp(
          home: SettingsPage(
            book: book,
            themeMode: ThemeMode.dark,
            onTheme: (_) async => true,
          ),
        ),
      );
      await pumpStorageAndSettle(tester);
      await tester.scrollUntilVisible(
        find.text('恢复备份'),
        350,
        scrollable: find.byType(Scrollable).first,
      );
      await Scrollable.ensureVisible(
        tester.element(find.text('恢复备份')),
        alignment: 1,
      );
      await pumpStorageAndSettle(tester);
      await tester.tap(find.text('恢复备份'));
      await pumpStorageAndSettle(tester);
      await tester.tap(find.text('选择备份'));
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pump();
      expect(find.text('取消操作').hitTestable(), findsOneWidget);
      await tester.tap(find.text('取消操作'));
      await tester.pump();
      selection.complete(_Picked(archive));
      for (var i = 0; i < 60; i++) {
        await pumpStorageAndSettle(tester);
        if (find.text('取消操作').evaluate().isEmpty) break;
      }
      expect((await storageRead(tester, () => book.records)).length, 1);
      expect(find.textContaining('已取消恢复'), findsOneWidget);
    },
  );
}
