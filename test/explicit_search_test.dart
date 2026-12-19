import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nianxia/app/notebook.dart';
import 'package:nianxia/ui/app.dart';
import 'package:nianxia/ui/search.dart';
import 'package:nianxia/domain/search_page.dart' as paging;

import 'support/async_storage_tester.dart';
import 'support/storage_probe.dart';
import 'support/ui_native_capture.dart';

import 'package:nianxia/app/capture_session_controller.dart';

import 'support/search_runtime.dart';

void main() {
  late Directory root;
  late Notebook book;
  var now = DateTime(2026, 11, 19, 10);
  setUp(() async {
    root = await Directory.systemTemp.createTemp('nx-explicit-search-');
    now = DateTime(2026, 11, 19, 10);
    book = await Notebook.open(root, clock: () => now);
  });
  tearDown(() async {
    await TestWidgetsFlutterBinding.instance.runAsync(() async {
      await book.close();
      await root.delete(recursive: true);
    });
  });
  final input = find.byKey(const Key('search-input'));
  Future<void> tick(WidgetTester tester) async {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump(const Duration(milliseconds: 100));
  }

  Future<void> until(WidgetTester tester, bool Function() ready) async {
    for (var i = 0; i < 500 && !ready(); i++) {
      await tick(tester);
    }
    expect(
      ready(),
      isTrue,
      reason: find
          .byType(Text)
          .evaluate()
          .map((e) => (e.widget as Text).data)
          .join('|'),
    );
    await tester.pump();
  }

  Future<void> launch(
    WidgetTester tester, {
    CaptureSessionController? capture,
  }) async {
    await tester.pumpWidget(NianxiaApp(book: book, captureSession: capture));
    await pumpStorageAndSettle(tester);
    await tester.tap(find.byKey(const Key('home-search')));
    await pumpStorageAndSettle(tester);
  }

  Future<void> submit(WidgetTester tester) async {
    await tester.ensureVisible(find.widgetWithText(FilledButton, '查找'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, '查找'));
    await tick(tester);
  }

  String? markedText(WidgetTester tester, Finder label) {
    final span = tester.widget<Text>(label).textSpan;
    if (span is! TextSpan) return null;
    return span.children
        ?.where((s) => s.style?.backgroundColor != null)
        .map((s) => s.toPlainText())
        .join();
  }

  for (final compact in [false, true]) {
    testWidgets('命中的原文实际可见，${compact ? '窄屏大字标题' : '多行正文'}', (tester) async {
      tester.view.physicalSize = Size(compact ? 320 : 390, 880);
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.textScaleFactorTestValue = compact ? 2 : 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      if (compact) {
        tester.platformDispatcher.accessibilityFeaturesTestValue =
            const FakeAccessibilityFeatures(highContrast: true, boldText: true);
        addTearDown(
          tester.platformDispatcher.clearAccessibilityFeaturesTestValue,
        );
      }
      final marker = compact ? 'ＫＢ‑５１２‑Ｖ２' : 'ＫＢ‑５１２';
      final prefix = compact
          ? '打样的两组材料还在等确认，蓝色样品盒背面有个小编号 '
          : '周末的清单\n雨伞\n电池\n脚架\n镜头\n样品盒 ';
      final body = '$prefix$marker 先不寄出';
      await storageRead(tester, () => book.saveText(body));
      await launch(tester);
      await tester.enterText(input, compact ? 'kb-512-v2' : 'kb-512');
      await submit(tester);
      final match = find.descendant(
        of: find.byType(SearchSummaryRow),
        matching: find.textContaining(marker),
      );
      await until(tester, () => match.evaluate().isNotEmpty);
      await tester.ensureVisible(match);
      await tester.pumpAndSettle();
      final paragraph = tester.renderObject<RenderParagraph>(match);
      final shown = paragraph.text.toPlainText();
      final index = shown.indexOf(marker);
      expect(index, greaterThanOrEqualTo(0));
      expect(markedText(tester, match), marker);
      final span = tester.widget<Text>(match).textSpan! as TextSpan;
      final mark = span.children!.singleWhere((s) => s.toPlainText() == marker);
      final fg = mark.style!.color!.computeLuminance() + .05;
      final bg = mark.style!.backgroundColor!.computeLuminance() + .05;
      expect(fg > bg ? fg / bg : bg / fg, greaterThanOrEqualTo(4.5));
      if (compact) {
        final scheme = Theme.of(tester.element(match)).colorScheme;
        expect(mark.style!.backgroundColor, scheme.primary);
        expect(mark.style!.color, scheme.onPrimary);
      }
      for (final offset in [index, index + marker.length - 1]) {
        final boxes = paragraph.getBoxesForSelection(
          TextSelection(baseOffset: offset, extentOffset: offset + 1),
        );
        expect(boxes, isNotEmpty, reason: '命中被截断，原文片段为 $shown');
        expect(boxes.first.top, lessThan(paragraph.size.height));
      }
      await tester.tap(match);
      await pumpStorageAndSettle(tester);
      final fields = tester.widgetList<SelectableText>(
        find.byType(SelectableText),
      );
      expect(fields.map((field) => field.data).join('\n'), body);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('长首行保留开头，只在原文片段中定位关键词并保持组合字符完整', (tester) async {
    const emoji = '👩🏽‍💻';
    final body = '开头的条件要保留，${'笔记' * 28}$emoji 对代码做了复核。';
    await storageRead(tester, () => book.saveText(body));
    await launch(tester);
    await tester.enterText(input, '💻');
    await submit(tester);
    await until(
      tester,
      () => find.byType(SearchSummaryRow).evaluate().isNotEmpty,
    );
    final title = find.text(body);
    expect(title, findsOneWidget);
    expect(markedText(tester, title), isNull);
    final excerpt = find.byWidgetPredicate(
      (widget) =>
          widget is Text &&
          widget.textSpan?.toPlainText().contains(emoji) == true,
    );
    expect(markedText(tester, excerpt), emoji);
  });

  testWidgets('按实际命中区分原词、近似与空结果，不用索引类型代替', (tester) async {
    final runtime = SearchRuntime(holdQueries: false);
    final capture = CaptureSessionController(
      UiCaptureEndpoint(book),
      book,
      runtime,
    );
    addTearDown(() {
      capture.dispose();
      runtime.dispose();
    });
    await storageRead(tester, () async {
      await book.setSearchModelVersion('related-ui-v1');
      final row = await book.saveText('Offline test 2026');
      await book.repository.embedding(row.id, row.revision, [0, 1]);
      await book.repository.waitForSearchIndex();
    });
    await launch(tester, capture: capture);
    await tester.enterText(input, 'Offline');
    await submit(tester);
    await until(
      tester,
      () => find.text('Offline test 2026').evaluate().isNotEmpty,
    );
    expect(find.widgetWithText(TextButton, '查找相近手记'), findsOneWidget);
    expect(find.text('找到 1 条记录'), findsOneWidget);
    expect(find.textContaining('近似'), findsNothing);
    await tester.enterText(input, '山顶');
    await submit(tester);
    await until(tester, () => find.text('没有找到相关记录').evaluate().isNotEmpty);
    expect(find.textContaining('近似'), findsNothing);
  });

  testWidgets('只看原词保留日期，资料变化后重新过滤，清空时可以恢复默认', (tester) async {
    final runtime = SearchRuntime(holdQueries: false);
    final capture = CaptureSessionController(
      UiCaptureEndpoint(book),
      book,
      runtime,
    );
    addTearDown(() {
      capture.dispose();
      runtime.dispose();
    });
    late String actual;
    await storageRead(tester, () async {
      await book.setSearchModelVersion('exact-ui-v1');
      now = DateTime(2026, 11, 18, 10);
      await book.saveText('昨天拿了保温杯');
      now = DateTime(2026, 11, 19, 10);
      actual = (await book.saveText('今天拿了保温杯')).id;
      final nearby = await book.saveText('双层水壶还在桌上');
      await book.repository.embedding(nearby.id, nearby.revision, [1, 0]);
      await book.repository.waitForSearchIndex();
    });
    await launch(tester, capture: capture);
    await tester.tap(find.text('今天'));
    await tester.enterText(input, '保温杯');
    await submit(tester);
    await until(
      tester,
      () => find.text('找到 2 条记录，含 1 条近似匹配').evaluate().isNotEmpty,
    );
    final narrow = find.widgetWithText(TextButton, '只看原词');
    expect(narrow, findsOneWidget);
    runtime.holdQueries = true;
    await tester.ensureVisible(narrow);
    await tester.tap(narrow);
    await until(
      tester,
      () => find.text('只看原词 · 找到 1 条记录').evaluate().isNotEmpty,
    );
    expect(find.text('今天拿了保温杯'), findsOneWidget);
    expect(find.text('昨天拿了保温杯'), findsNothing);
    expect(find.text('双层水壶还在桌上'), findsNothing);
    expect(find.widgetWithText(TextButton, '查找相近手记'), findsNothing);
    await tester.tap(find.text('全部'));
    await until(
      tester,
      () => find.text('只看原词 · 找到 2 条记录').evaluate().isNotEmpty,
    );
    await tester.tap(find.text('今天'));
    await until(
      tester,
      () => find.text('只看原词 · 找到 1 条记录').evaluate().isNotEmpty,
    );
    await storageRead(tester, () async {
      await book.delete(actual);
    });
    await until(tester, () => find.text('没有找到包含原词的记录').evaluate().isNotEmpty);
    expect(runtime.pending, isEmpty);
    expect(find.text('今天拿了保温杯'), findsNothing);
    runtime.holdQueries = false;
    final restore = find.widgetWithText(OutlinedButton, '恢复默认查找');
    await tester.ensureVisible(restore);
    await tester.tap(restore);
    await until(tester, () => find.text('双层水壶还在桌上').evaluate().isNotEmpty);
    expect(find.text('昨天拿了保温杯'), findsNothing);
    expect(narrow, findsOneWidget);
    await tester.ensureVisible(narrow);
    await tester.tap(narrow);
    await until(tester, () => find.text('没有找到包含原词的记录').evaluate().isNotEmpty);
    await submit(tester);
    await until(tester, () => find.text('双层水壶还在桌上').evaluate().isNotEmpty);
    await tester.enterText(input, '改了查找内容');
    await tester.pump();
    expect(narrow, findsNothing);
    expect(find.text('恢复默认查找'), findsNothing);
  });

  testWidgets('多页混合结果只统计已显示的近似记录，重新提交会清零', (tester) async {
    final runtime = SearchRuntime(holdQueries: false);
    final capture = CaptureSessionController(
      UiCaptureEndpoint(book),
      book,
      runtime,
    );
    addTearDown(() {
      capture.dispose();
      runtime.dispose();
    });
    await storageRead(tester, () async {
      await book.setSearchModelVersion('related-ui-v1');
      for (var i = 0; i < 42; i++) {
        final row = await book.saveText(i < 39 ? '离线测试 $i' : '本地测试 $i');
        await book.repository.embedding(row.id, row.revision, [1, 0]);
      }
      await book.repository.waitForSearchIndex();
    });
    await launch(tester, capture: capture);
    await tester.enterText(input, '离线');
    await submit(tester);
    await until(
      tester,
      () => find.textContaining('已显示 40 条记录').evaluate().isNotEmpty,
    );
    expect(find.text('已显示 40 条记录，含 1 条近似匹配'), findsOneWidget);
    final scroll = tester
        .widget<CustomScrollView>(find.byKey(const Key('search-scroll')))
        .controller!;
    final firstExtent = scroll.position.maxScrollExtent;
    scroll.jumpTo(firstExtent);
    await until(tester, () => scroll.position.maxScrollExtent > firstExtent);
    scroll.jumpTo(0);
    await tester.pump();
    await until(
      tester,
      () => find.text('找到 42 条记录，含 3 条近似匹配').evaluate().isNotEmpty,
    );
    final narrow = find.widgetWithText(TextButton, '只看原词');
    await tester.ensureVisible(narrow);
    await tester.tap(narrow);
    await until(
      tester,
      () => find.text('只看原词 · 找到 39 条记录').evaluate().isNotEmpty,
    );
    final restore = find.widgetWithText(TextButton, '恢复默认查找');
    await tester.ensureVisible(restore);
    await tester.tap(restore);
    await until(
      tester,
      () => find.text('已显示 40 条记录，含 1 条近似匹配').evaluate().isNotEmpty,
    );
    await tester.enterText(input, '测试');
    await submit(tester);
    await until(tester, () => find.text('已显示 40 条记录').evaluate().isNotEmpty);
    expect(find.textContaining('近似'), findsNothing);
  });

  testWidgets('默认空结果后可以主动找相近手记，沿用日期，重新提交回到默认', (tester) async {
    final runtime = SearchRuntime(holdQueries: false);
    final capture = CaptureSessionController(
      UiCaptureEndpoint(book),
      book,
      runtime,
    );
    addTearDown(() {
      capture.dispose();
      runtime.dispose();
    });
    await storageRead(tester, () async {
      await book.setSearchModelVersion('related-ui-v1');
      now = DateTime(2026, 11, 18, 10);
      final older = await book.saveText('昨天的另一条技术笔记');
      await book.repository.embedding(older.id, older.revision, [1, 0]);
      now = DateTime(2026, 11, 19, 10);
      final today = await book.saveText('缓存落地方案');
      await book.repository.embedding(today.id, today.revision, [0.55, 0.835]);
      await book.repository.waitForSearchIndex();
    });
    await launch(tester, capture: capture);
    final related = find.widgetWithText(OutlinedButton, '查找相近手记');
    expect(related, findsNothing);
    await tester.tap(find.text('今天'));
    await tester.pump();
    await tester.enterText(input, '断网处置');
    await submit(tester);
    await until(tester, () => find.text('没有找到相关记录').evaluate().isNotEmpty);
    expect(find.byType(SearchSummaryRow), findsNothing);
    expect(related, findsOneWidget);

    tester.view.physicalSize = const Size(320, 740);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      related,
      120,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.ensureVisible(related);
    await tester.pumpAndSettle();
    expect(related.hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
    tester.platformDispatcher.clearTextScaleFactorTestValue();
    await tester.pumpAndSettle();

    await tester.ensureVisible(related);
    await tester.tap(related);
    await until(tester, () => find.text('缓存落地方案').evaluate().isNotEmpty);
    expect(find.text('相近手记，供参考'), findsOneWidget);
    expect(find.text('昨天的另一条技术笔记'), findsNothing);

    await submit(tester);
    await until(tester, () => find.text('没有找到相关记录').evaluate().isNotEmpty);
    expect(find.text('相近手记，供参考'), findsNothing);
    expect(find.text('缓存落地方案'), findsNothing);

    runtime.holdQueries = true;
    await tester.ensureVisible(related);
    await tester.tap(related);
    await until(tester, () => runtime.pending.containsKey('断网处置'));
    expect(
      tester
          .widget<FilledButton>(find.byKey(const Key('search-submit')))
          .onPressed,
      isNotNull,
    );
    await tester.enterText(input, '新草稿');
    runtime.pending['断网处置']!.complete([1, 0]);
    await pumpStorageAndSettle(tester);
    expect(find.text('缓存落地方案'), findsNothing);
    expect(related, findsNothing);
    expect(tester.widget<TextField>(input).controller!.text, '新草稿');
  });

  testWidgets('已有一条语义结果时也能主动找回旧版原文并保持日期', (tester) async {
    final runtime = SearchRuntime(holdQueries: false);
    final capture = CaptureSessionController(
      UiCaptureEndpoint(book),
      book,
      runtime,
    );
    addTearDown(() {
      capture.dispose();
      runtime.dispose();
    });
    await storageRead(tester, () async {
      await book.setSearchModelVersion('related-ui-v1');
      now = DateTime(2026, 11, 18, 10);
      final outside = await book.saveText('昨日试验草案');
      await book.repository.embedding(outside.id, outside.revision, [1, 0]);
      now = DateTime(2026, 11, 19, 10);
      final earlier = await book.saveText('初版采用定时入队');
      await book.repository.embedding(earlier.id, earlier.revision, [
        0.55,
        0.835,
      ]);
      final later = await book.saveText('新版保留两个并行槽位');
      await book.repository.embedding(later.id, later.revision, [1, 0]);
      await book.repository.waitForSearchIndex();
    });
    await launch(tester, capture: capture);
    await tester.tap(find.text('今天'));
    await tester.pump();
    await tester.enterText(input, '前后两次如何调度');
    await submit(tester);
    await until(tester, () => find.text('新版保留两个并行槽位').evaluate().isNotEmpty);
    expect(find.byType(SearchSummaryRow), findsOneWidget);
    expect(find.text('近似匹配 1 条，请核对原文'), findsOneWidget);
    expect(markedText(tester, find.text('新版保留两个并行槽位')), isNull);
    final broaden = find.widgetWithText(TextButton, '查找相近手记');
    expect(broaden, findsOneWidget);

    await tester.enterText(input, '未提交的新词');
    await tester.pump();
    expect(broaden, findsNothing);
    await tester.enterText(input, '前后两次如何调度');
    await submit(tester);
    await until(tester, () => broaden.evaluate().isNotEmpty);
    await tester.ensureVisible(broaden);
    await tester.tap(broaden);
    await until(tester, () => find.text('初版采用定时入队').evaluate().isNotEmpty);
    expect(find.text('新版保留两个并行槽位'), findsOneWidget);
    expect(find.text('昨日试验草案'), findsNothing);
    expect(find.text('相近手记，供参考'), findsOneWidget);
    expect(broaden, findsNothing);

    await submit(tester);
    await until(tester, () => find.text('相近手记，供参考').evaluate().isEmpty);
    expect(find.text('初版采用定时入队'), findsNothing);
    expect(broaden, findsOneWidget);
  });

  testWidgets('输入不自动查找，键盘提交才展示结果，清空立即撤销结果', (tester) async {
    await storageRead(tester, () => book.saveText('离线缓存方案'));
    await launch(tester);
    await tester.enterText(input, '缓存');
    await tester.pump(const Duration(seconds: 1));
    await pumpStorageAndSettle(tester);
    expect(find.byType(SearchSummaryRow), findsNothing);
    expect(find.text('没有找到相关记录'), findsNothing);
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await until(tester, () => find.text('离线缓存方案').evaluate().isNotEmpty);
    expect(tester.testTextInput.isVisible, isFalse);
    await tester.tap(find.byTooltip('清空查找内容'));
    await tester.pump();
    expect(find.byType(SearchSummaryRow), findsNothing);
    expect(find.text('找回之前的想法'), findsOneWidget);
  });
  testWidgets('改词保留旧结果并注明所属查询，失败保留输入和旧结果，恢复后可重试', (tester) async {
    await storageRead(tester, () => book.saveText('缓存一致性方案'));
    await storageRead(tester, () => book.saveText('离线存储方案'));
    await launch(tester);
    await tester.enterText(input, '缓存');
    await submit(tester);
    await until(tester, () => find.text('缓存一致性方案').evaluate().isNotEmpty);
    await tester.enterText(input, '离线');
    await tester.pump(const Duration(seconds: 1));
    await pumpStorageAndSettle(tester);
    expect(find.text('缓存一致性方案'), findsOneWidget);
    expect(find.textContaining('尚未更新'), findsWidgets);
    expect(find.textContaining('“缓存”'), findsOneWidget);
    expect(markedText(tester, find.text('缓存一致性方案')), '缓存');
    StorageProbe(book)
        .execute('ALTER TABLE records RENAME TO source_unavailable');
    await submit(tester);
    await until(tester, () => find.text('重试查找').evaluate().isNotEmpty);
    expect(tester.widget<TextField>(input).controller!.text, '离线');
    expect(find.text('缓存一致性方案'), findsOneWidget);
    expect(find.text('没有找到相关记录'), findsNothing);
    StorageProbe(book)
        .execute('ALTER TABLE source_unavailable RENAME TO records');
    await tester.ensureVisible(find.text('重试查找'));
    await tester.tap(find.text('重试查找'));
    await until(tester, () => find.text('离线存储方案').evaluate().isNotEmpty);
    expect(markedText(tester, find.text('离线存储方案')), '离线');
    expect(find.text('缓存一致性方案'), findsNothing);
  });
  testWidgets('草稿未提交时删除旧命中，撤下旧结果并保留草稿', (tester) async {
    final deleted = await storageRead(tester, () => book.saveText('待删除的缓存内容'));
    final replacement = await storageRead(
      tester,
      () => book.saveText('离线备用方案'),
    );
    await launch(tester);
    await tester.enterText(input, '缓存');
    await submit(tester);
    await until(tester, () => find.text('待删除的缓存内容').evaluate().isNotEmpty);
    await tester.enterText(input, '离线');
    await tester.pump();
    expect(find.text('待删除的缓存内容'), findsOneWidget);

    await storageRead(tester, () => book.delete(deleted.id));
    await pumpStorageAndSettle(tester);
    expect(find.byType(SearchSummaryRow), findsNothing);
    expect(find.text('待删除的缓存内容'), findsNothing);
    expect(find.text('离线备用方案'), findsNothing);
    expect(find.text('没有找到相关记录'), findsNothing);
    final changeNotice = find.descendant(
      of: find.byKey(const Key('search-scroll')),
      matching: find.text('记录已变化，提交查找后更新结果。'),
    );
    expect(changeNotice, findsOneWidget);
    expect(tester.widget<TextField>(input).controller!.text, '离线');
    await tester.pump(const Duration(seconds: 5));
    await storageRead(
      tester,
      () => book.edit(
        replacement.id,
        '离线备用方案已复核',
        expectedRevision: replacement.revision,
      ),
    );
    await pumpStorageAndSettle(tester);
    expect(changeNotice, findsOneWidget);
    expect(find.byType(SearchSummaryRow), findsNothing);

    await submit(tester);
    await until(tester, () => find.text('离线备用方案已复核').evaluate().isNotEmpty);
  });
  testWidgets('编辑触发重查时撤下旧摘要，重查失败可恢复最新版本', (tester) async {
    final edited = await storageRead(tester, () => book.saveText('缓存待核对'));
    final runtime = SearchRuntime(holdQueries: false);
    final capture = CaptureSessionController(
      UiCaptureEndpoint(book),
      book,
      runtime,
    );
    addTearDown(() {
      capture.dispose();
      runtime.dispose();
    });
    await launch(tester, capture: capture);
    await tester.enterText(input, '缓存');
    await submit(tester);
    await until(tester, () => find.text('缓存待核对').evaluate().isNotEmpty);
    final oldTap = tester
        .widget<SearchSummaryRow>(find.byType(SearchSummaryRow).first)
        .onTap;

    runtime.holdQueries = true;
    await storageRead(
      tester,
      () => book.edit(edited.id, '缓存已核对', expectedRevision: edited.revision),
    );
    await until(tester, () => runtime.pending.containsKey('缓存'));
    final pending = runtime.pending['缓存']!;
    try {
      oldTap();
      expect(
        tester.widget<TextField>(input).focusNode!.canRequestFocus,
        isTrue,
      );
      expect(find.byType(SearchSummaryRow), findsNothing);
      expect(find.text('缓存待核对'), findsNothing);
      expect(find.byType(LinearProgressIndicator), findsOneWidget);
      StorageProbe(book)
          .execute('ALTER TABLE records RENAME TO source_unavailable');
    } finally {
      pending.complete([1, 0]);
    }
    await until(tester, () => find.text('重试查找').evaluate().isNotEmpty);
    expect(find.byType(SearchSummaryRow), findsNothing);
    expect(find.text('缓存待核对'), findsNothing);
    expect(find.text('没有找到相关记录'), findsNothing);
    StorageProbe(book)
        .execute('ALTER TABLE source_unavailable RENAME TO records');
    runtime.holdQueries = false;
    await tester.ensureVisible(find.text('重试查找'));
    await tester.tap(find.text('重试查找'));
    await until(tester, () => find.text('缓存已核对').evaluate().isNotEmpty);
    expect(find.text('缓存待核对'), findsNothing);
  });
  testWidgets('新查询期间资料变化时，不继承旧查询的分页深度', (tester) async {
    await storageRead(tester, () async {
      for (var i = 0; i < 54; i++) {
        await book.saveText('缓存旧命中$i');
        await book.saveText('离线新命中$i');
      }
    });
    final runtime = SearchRuntime(holdQueries: false);
    final capture = CaptureSessionController(
      UiCaptureEndpoint(book),
      book,
      runtime,
    );
    addTearDown(() {
      capture.dispose();
      runtime.dispose();
    });
    await launch(tester, capture: capture);
    await tester.enterText(input, '缓存');
    await submit(tester);
    await until(tester, () => find.text('已显示 40 条记录').evaluate().isNotEmpty);
    final scroll = tester
        .widget<CustomScrollView>(find.byKey(const Key('search-scroll')))
        .controller!;
    final firstExtent = scroll.position.maxScrollExtent;
    scroll.jumpTo(firstExtent);
    await until(tester, () => scroll.position.maxScrollExtent > firstExtent);
    scroll.jumpTo(0);
    await tester.pump();
    await until(tester, () => find.text('找到 54 条记录').evaluate().isNotEmpty);
    await tester.enterText(input, '离线');
    runtime.holdQueries = true;
    await submit(tester);
    await until(tester, () => runtime.pending.containsKey('离线'));
    await storageRead(tester, () => book.saveText('无关的新记录'));
    runtime.pending['离线']!.complete([1, 0]);

    await until(
      tester,
      () => find.textContaining('“离线”').evaluate().isNotEmpty,
    );
    expect(find.text('已显示 40 条记录'), findsOneWidget);
    expect(scroll.offset, 0);
  });
  testWidgets('日期快捷项包含日历端点并按各记录创建offset筛选', (tester) async {
    Future<void> seed(String title, DateTime instant, int offset) async {
      now = instant;
      final row = await book.saveText(title);
      StorageProbe(book).execute(
        'UPDATE records SET offset_minutes=? WHERE id=?',
        [offset, row.id],
      );
    }

    await storageRead(tester, () async {
      await seed('缓存七天起点', DateTime.utc(2026, 11, 13), 0);
      await seed('缓存起点之前', DateTime.utc(2026, 11, 12, 23, 59, 59), 0);
      await seed('缓存东八跨日', DateTime.utc(2026, 11, 18, 16, 30), 480);
      await seed('缓存西一跨日', DateTime.utc(2026, 11, 19, 0, 30), -60);
      await seed('缓存今天末尾', DateTime.utc(2026, 11, 19, 23, 59, 59), 0);
      await seed('缓存明天', DateTime.utc(2026, 11, 20), 0);
    });
    now = DateTime(2026, 11, 19, 10);
    await launch(tester);
    await tester.enterText(input, '缓存');
    await tester.tap(find.byKey(const Key('search-date-today')));
    await pumpStorageAndSettle(tester);
    expect(find.byType(SearchSummaryRow), findsNothing);
    await submit(tester);
    await until(tester, () => find.text('缓存东八跨日').evaluate().isNotEmpty);
    expect(find.text('缓存今天末尾'), findsOneWidget);
    expect(find.text('缓存西一跨日'), findsNothing);
    await tester.ensureVisible(find.byKey(const Key('search-date-week')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('search-date-week')));
    await until(tester, () => find.text('找到 4 条记录').evaluate().isNotEmpty);
    expect(find.text('缓存西一跨日'), findsOneWidget);
    expect(find.text('缓存起点之前'), findsNothing);
    expect(find.text('缓存明天'), findsNothing);
    expect(find.text('找到 4 条记录'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('缓存七天起点'),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    expect(find.text('缓存七天起点'), findsOneWidget);
  });
  testWidgets('日期应用沿用已确认词而不丢新草稿，自定义取消不改变筛选', (tester) async {
    await storageRead(tester, () => book.saveText('缓存今天'));
    await storageRead(tester, () => book.saveText('离线今天'));
    await launch(tester);
    await tester.enterText(input, '缓存');
    await submit(tester);
    await until(tester, () => find.text('缓存今天').evaluate().isNotEmpty);
    await tester.enterText(input, '离线');
    await tester.tap(find.byKey(const Key('search-date-today')));
    await until(
      tester,
      () => find.textContaining('“缓存” · 2026/11/19').evaluate().isNotEmpty,
    );
    expect(tester.widget<TextField>(input).controller!.text, '离线');
    expect(find.text('离线今天'), findsNothing);
    expect(find.textContaining('尚未更新'), findsWidgets);
    await tester.tap(find.byKey(const Key('search-date-custom')));
    await tester.pumpAndSettle();
    Navigator.of(tester.element(find.byType(DateRangePickerDialog))).pop();
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<ChoiceChip>(find.byKey(const Key('search-date-today')))
          .selected,
      isTrue,
    );
    await submit(tester);
    await until(tester, () => find.text('离线今天').evaluate().isNotEmpty);
    await tester.tap(find.byKey(const Key('search-date-custom')));
    await tester.pumpAndSettle();
    Navigator.of(tester.element(find.byType(DateRangePickerDialog))).pop(
      DateTimeRange(start: DateTime(2099, 1, 1), end: DateTime(2099, 1, 2)),
    );
    await until(tester, () => find.text('没有找到相关记录').evaluate().isNotEmpty);
    await tester.ensureVisible(find.text('清除日期条件'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('清除日期条件'));
    await until(tester, () => find.text('离线今天').evaluate().isNotEmpty);
    expect(
      tester
          .widget<ChoiceChip>(find.byKey(const Key('search-date-all')))
          .selected,
      isTrue,
    );
  });
  testWidgets('迟到推理不能覆盖编辑或清空，新查询加载保留明确标识的旧结果', (tester) async {
    await storageRead(tester, () => book.saveText('缓存旧结果'));
    await storageRead(tester, () => book.saveText('离线新结果'));
    final runtime = SearchRuntime();
    final endpoint = UiCaptureEndpoint(book);
    final capture = CaptureSessionController(endpoint, book, runtime);
    addTearDown(() {
      capture.dispose();
      runtime.dispose();
    });
    await tester.pumpWidget(NianxiaApp(book: book, captureSession: capture));
    await pumpStorageAndSettle(tester);
    await tester.tap(find.byKey(const Key('home-search')));
    await pumpStorageAndSettle(tester);
    await tester.enterText(input, '缓存');
    await submit(tester);
    await until(tester, () => runtime.pending.containsKey('缓存'));
    await tester.enterText(input, '离线');
    runtime.pending['缓存']!.complete([1, 0]);
    await pumpStorageAndSettle(tester);
    expect(find.byType(SearchSummaryRow), findsNothing);
    await submit(tester);
    await until(tester, () => runtime.pending.containsKey('离线'));
    runtime.pending['离线']!.complete([1, 0]);
    await until(tester, () => find.text('离线新结果').evaluate().isNotEmpty);
    await tester.enterText(input, '新词');
    await submit(tester);
    await until(tester, () => runtime.pending.containsKey('新词'));
    expect(find.text('离线新结果'), findsOneWidget);
    expect(find.textContaining('“离线”'), findsOneWidget);
    expect(find.textContaining('尚未更新'), findsWidgets);
    await tester.tap(find.byTooltip('清空查找内容'));
    await tester.pump();
    runtime.pending['新词']!.complete([1, 0]);
    await pumpStorageAndSettle(tester);
    expect(find.byType(SearchSummaryRow), findsNothing);
    expect(find.text('找回之前的想法'), findsOneWidget);
    expect(await storageRead(tester, () => book.records), hasLength(2));
  });
  testWidgets('语义推理失败降级关键词，仍能正确找到来源', (tester) async {
    await storageRead(tester, () => book.saveText('关键词保留原文'));
    final runtime = SearchRuntime()..unavailable = true;
    final capture = CaptureSessionController(
      UiCaptureEndpoint(book),
      book,
      runtime,
    );
    addTearDown(() {
      capture.dispose();
      runtime.dispose();
    });
    await tester.pumpWidget(NianxiaApp(book: book, captureSession: capture));
    await pumpStorageAndSettle(tester);
    await tester.tap(find.byKey(const Key('home-search')));
    await pumpStorageAndSettle(tester);
    await tester.enterText(input, '关键词');
    await submit(tester);
    await until(tester, () => find.text('关键词保留原文').evaluate().isNotEmpty);
    expect(find.textContaining('已使用关键词查找'), findsOneWidget);
  });
  testWidgets('跨页详情返回保留输入日期和位置，资料变化刷新保留已加载窗口', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    late Record target;
    await storageRead(tester, () async {
      for (var i = 0; i < 95; i++) {
        now = DateTime(2026, 11, 19, 9, i);
        final row = await book.saveText('列表线索$i');
        if (i == 40) target = row;
      }
    });
    await launch(tester);
    await tester.enterText(input, '列表线索');
    await submit(tester);
    await until(tester, () => find.text('已显示 40 条记录').evaluate().isNotEmpty);
    final list = find.byKey(const Key('search-scroll'));
    for (var i = 0; i < 35 && find.text('列表线索40').evaluate().isEmpty; i++) {
      await tester.drag(list, const Offset(0, -650));
      await pumpStorageAndSettle(tester);
    }
    await tester.ensureVisible(find.text('列表线索40'));
    await tester.pumpAndSettle();
    final controller = tester.widget<CustomScrollView>(list).controller!;
    final position = controller.offset;
    expect(position, greaterThan(1000));
    await tester.tap(find.text('列表线索40'));
    await pumpStorageAndSettle(tester);
    await tester.tap(find.byType(BackButton));
    await pumpStorageAndSettle(tester);
    expect(controller.offset, closeTo(position, 1));
    expect(
      tester
          .widget<TextField>(
            find.byKey(const Key('search-input'), skipOffstage: false),
          )
          .controller!
          .text,
      '列表线索',
    );
    expect(tester.testTextInput.isVisible, isFalse);
    await tester.tap(find.text('列表线索40'));
    await pumpStorageAndSettle(tester);
    await storageRead(
      tester,
      () =>
          book.edit(target.id, '列表线索40已核对', expectedRevision: target.revision),
    );
    await tester.tap(find.byType(BackButton));
    await until(tester, () => find.text('列表线索40已核对').evaluate().isNotEmpty);
    await pumpStorageAndSettle(tester);
    expect(controller.offset, closeTo(position, 1));
    final refreshNotice = find.descendant(
      of: find.byType(SnackBar),
      matching: find.text('记录已变化，已重新查找。'),
    );
    await until(tester, () => refreshNotice.evaluate().isNotEmpty);
    expect(refreshNotice, findsOneWidget);
  });
  testWidgets('320双倍字体与键盘下日期和无键盘提交入口仍可滚动访问', (tester) async {
    tester.view.physicalSize = const Size(320, 740);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetViewInsets);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await storageRead(tester, () => book.saveText('窄屏缓存来源'));
    await launch(tester);
    await tester.enterText(input, '缓存');
    tester.view.viewInsets = const FakeViewPadding(bottom: 280);
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.byKey(const Key('search-date-custom')),
      150,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    expect(
      find.byKey(const Key('search-date-custom')).hitTestable(),
      findsOneWidget,
    );
    await tester.scrollUntilVisible(
      find.byKey(const Key('search-submit')),
      -150,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    expect(
      find.byKey(const Key('search-submit')).hitTestable(),
      findsOneWidget,
    );
    await tester.tap(find.byKey(const Key('search-submit')));
    await pumpStorageAndSettle(tester);
    await tester.scrollUntilVisible(
      find.text('窄屏缓存来源'),
      180,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    expect(find.text('窄屏缓存来源').hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
  testWidgets('日期旧词查询加载时，页面按钮可提交已修改的新词', (tester) async {
    await storageRead(tester, () => book.saveText('缓存旧结果'));
    await storageRead(tester, () => book.saveText('离线新结果'));
    final runtime = SearchRuntime(holdQueries: false);
    final capture = CaptureSessionController(
      UiCaptureEndpoint(book),
      book,
      runtime,
    );
    addTearDown(() {
      capture.dispose();
      runtime.dispose();
    });
    await tester.pumpWidget(NianxiaApp(book: book, captureSession: capture));
    await pumpStorageAndSettle(tester);
    await tester.tap(find.byKey(const Key('home-search')));
    await pumpStorageAndSettle(tester);
    await tester.enterText(input, '缓存');
    await submit(tester);
    await until(tester, () => find.text('缓存旧结果').evaluate().isNotEmpty);
    await tester.enterText(input, '离线');
    runtime.holdQueries = true;
    await tester.tap(find.byKey(const Key('search-date-today')));
    await until(tester, () => runtime.pending.containsKey('缓存'));
    final button = find.byKey(const Key('search-submit'));
    expect(tester.widget<FilledButton>(button).onPressed, isNotNull);
    expect(
      find.descendant(of: button, matching: find.text('查找')),
      findsOneWidget,
    );
    await tester.tap(button);
    await until(tester, () => runtime.pending.containsKey('离线'));
    runtime.pending['离线']!.complete([1, 0]);
    await until(tester, () => find.text('离线新结果').evaluate().isNotEmpty);
    runtime.pending['缓存']!.complete([1, 0]);
    await pumpStorageAndSettle(tester);
    expect(find.text('缓存旧结果'), findsNothing);
    expect(find.textContaining('“离线”'), findsOneWidget);
  });
  testWidgets('分页游标淘汰后重算立即标旧，成功说明刷新而非声称资料变化', (tester) async {
    await storageRead(tester, () async {
      for (var i = 0; i < 55; i++) {
        await book.saveText('分页线索$i');
      }
    });
    final runtime = SearchRuntime(holdQueries: false);
    final capture = CaptureSessionController(
      UiCaptureEndpoint(book),
      book,
      runtime,
    );
    addTearDown(() {
      capture.dispose();
      runtime.dispose();
    });
    await tester.pumpWidget(NianxiaApp(book: book, captureSession: capture));
    await pumpStorageAndSettle(tester);
    await tester.tap(find.byKey(const Key('home-search')));
    await pumpStorageAndSettle(tester);
    await tester.enterText(input, '分页线索');
    await submit(tester);
    await until(tester, () => find.text('已显示 40 条记录').evaluate().isNotEmpty);
    await storageRead(tester, () async {
      await book.searchPage(paging.SearchQuery(text: '额外查找一'));
      await book.searchPage(paging.SearchQuery(text: '额外查找二'));
    });
    runtime.holdQueries = true;
    final list = find.byKey(const Key('search-scroll'));
    final controller = tester.widget<CustomScrollView>(list).controller!;
    controller.jumpTo(controller.position.maxScrollExtent);
    await until(tester, () => runtime.pending.containsKey('分页线索'));
    controller.jumpTo(0);
    await tester.pump();
    expect(find.textContaining('尚未更新'), findsOneWidget);
    runtime.pending['分页线索']!.complete([1, 0]);
    await until(
      tester,
      () => find.text('查找已刷新，已重新载入结果。').evaluate().isNotEmpty,
    );
    expect(find.text('记录已变化，已重新查找。'), findsNothing);
    expect(find.text('没有找到相关记录'), findsNothing);
  });
  testWidgets('后续页失败在列表尾部提供可见重试，游标重启后仍能继续分页', (tester) async {
    await storageRead(tester, () async {
      for (var i = 0; i < 65; i++) {
        await book.saveText('分页故障$i');
      }
    });
    await launch(tester);
    await tester.enterText(input, '分页故障');
    await submit(tester);
    await until(tester, () => find.text('已显示 40 条记录').evaluate().isNotEmpty);
    StorageProbe(book)
        .execute('ALTER TABLE records RENAME TO source_unavailable');
    final list = find.byKey(const Key('search-scroll'));
    final controller = tester.widget<CustomScrollView>(list).controller!;
    controller.jumpTo(controller.position.maxScrollExtent);
    await pumpStorageAndSettle(tester);
    controller.jumpTo(controller.position.maxScrollExtent);
    await tester.pumpAndSettle();
    expect(find.text('后续记录未能加载').hitTestable(), findsOneWidget);
    expect(find.text('重试查找').hitTestable(), findsOneWidget);
    StorageProbe(book)
        .execute('ALTER TABLE source_unavailable RENAME TO records');
    await tester.tap(find.text('重试查找'));
    await pumpStorageAndSettle(tester);
    controller.jumpTo(controller.position.maxScrollExtent);
    await pumpStorageAndSettle(tester);
    final more = find.text('继续加载');
    if (more.evaluate().isNotEmpty) {
      await tester.ensureVisible(more);
      await tester.pumpAndSettle();
      await tester.tap(more);
      await pumpStorageAndSettle(tester);
    }
    controller.jumpTo(0);
    await tester.pumpAndSettle();
    expect(find.text('找到 65 条记录'), findsOneWidget);
    expect(find.text('重试查找'), findsNothing);
  });
  testWidgets('长组合字符草稿不会破坏已有结果或日期呈现，提交可解释拒绝', (tester) async {
    await storageRead(tester, () => book.saveText('缓存原始结果'));
    await launch(tester);
    await tester.enterText(input, '缓存');
    await submit(tester);
    await until(tester, () => find.text('缓存原始结果').evaluate().isNotEmpty);
    final draft = 'a${'\u0301' * 10001}';
    await tester.enterText(input, draft);
    await tester.pump();
    expect(tester.takeException(), isNull);
    await tester.tap(find.byKey(const Key('search-date-today')));
    await pumpStorageAndSettle(tester);
    expect(tester.takeException(), isNull);
    await tester.tap(find.byKey(const Key('search-submit')));
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(find.text('查找文字过长，请缩短后重试。'), findsOneWidget);
    expect(tester.widget<TextField>(input).controller!.text, draft);
    expect(find.text('缓存原始结果'), findsOneWidget);
    await tester.enterText(input, '缓存');
    await submit(tester);
    await pumpStorageAndSettle(tester);
    expect(find.text('查找文字过长，请缩短后重试。'), findsNothing);
  });
}
