import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nianxia/app/notebook.dart';
import 'package:nianxia/ui/recovery.dart';
import 'package:nianxia/ui/theme.dart';

import 'support/async_storage_tester.dart';

void main() {
  late Directory home;
  late Notebook book;
  late File original;
  setUp(() async {
    home = await Directory.systemTemp.createTemp('nx-recovery-ui-');
    book = await Notebook.open(home);
    final q = await Directory(
      '${home.path}/quarantine/11111111-1111-4111-8111-111111111111',
    ).create(recursive: true);
    original = File('${q.path}/original.bin');
    await original.writeAsBytes([1, 2, 3]);
  });
  tearDown(() async {
    await TestWidgetsFlutterBinding.instance.runAsync(() async {
      await book.close();
      await home.delete(recursive: true);
    });
  });
  testWidgets(
    'recoveryDiscardNeedsConfirmation and cancellation preserves original',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: notebookTheme(Brightness.dark),
          home: RecoveryScreen(book: book),
        ),
      );
      await pumpStorageAndSettle(tester);
      expect(find.text('隔离片段'), findsOneWidget);
      await tester.tap(find.text('丢弃'));
      await pumpStorageAndSettle(tester);
      expect(await storageRead(tester, original.exists), isTrue);
      await tester.tap(find.text('取消'));
      await pumpStorageAndSettle(tester);
      expect(await storageRead(tester, original.exists), isTrue);
      await tester.tap(find.text('丢弃'));
      await pumpStorageAndSettle(tester);
      await tester.tap(find.text('确认丢弃'));
      await pumpStorageAndSettle(tester);
      expect(await storageRead(tester, original.exists), isFalse);
      expect(find.text('没有待恢复资料'), findsOneWidget);
    },
  );
  testWidgets('导出隔离片段在原入口显示结果，保留原始文件', (tester) async {
    tester.view.physicalSize = const Size(360, 590);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = 1.5;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    const channel = MethodChannel('app.nianxia/system');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final requests = <MethodCall>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method != 'saveExport') return null;
      requests.add(call);
      return 'written';
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    await tester.pumpWidget(MaterialApp(home: RecoveryScreen(book: book)));
    await pumpStorageAndSettle(tester);
    final button = find.text('导出原始资料');
    await tester.scrollUntilVisible(
      button,
      220,
      scrollable: find.byType(Scrollable).first,
    );
    await pumpStorageAndSettle(tester);
    await tester.ensureVisible(button);
    await pumpStorageAndSettle(tester);
    await tester.tap(button);
    await pumpStorageAndSettle(tester);
    expect(requests, isEmpty);
    await tester.tap(find.text('保存到文件'));
    final result = find.textContaining('已写入所选文件');
    for (var i = 0; i < 60 && result.evaluate().isEmpty; i++) {
      await pumpStorageAndSettle(tester);
    }
    expect(requests.single.arguments['kind'], 'recovery');
    expect(
      requests.single.arguments['name'],
      matches(RegExp(r'^recovery-[0-9a-f-]{36}\.zip$')),
    );
    expect(result.hitTestable(), findsOneWidget);
    expect(
      tester.getTopLeft(result).dy,
      greaterThan(tester.getBottomLeft(button).dy),
    );
    expect(tester.getBottomLeft(result).dy, lessThanOrEqualTo(590));
    expect(await storageRead(tester, original.readAsBytes), [1, 2, 3]);
    expect(tester.takeException(), isNull);
  });

  testWidgets('future journal offers export and never a discard action', (
    tester,
  ) async {
    await storageRead(tester, () async {
      await original.delete();
      await book.captures
          .marker('22222222-2222-4222-8222-222222222222')
          .writeAsString('{"nativeCaptureVersion":99}');
    });
    await tester.pumpWidget(MaterialApp(home: RecoveryScreen(book: book)));
    await pumpStorageAndSettle(tester);
    expect(find.text('无法识别的恢复标记'), findsOneWidget);
    expect(find.text('丢弃'), findsNothing);
    expect(find.text('导出原始资料'), findsOneWidget);
  });
}
