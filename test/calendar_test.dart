import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nianxia/platform/calendar.dart';
import 'package:nianxia/ui/calendar_form.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const calendarChannel = MethodChannel('app.nianxia/system');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final event = CalendarEvent(
    title: '核对日历',
    start: DateTime.utc(2026, 11, 28, 9),
    end: DateTime.utc(2026, 11, 28, 10),
  );
  tearDown(() {
    messenger.setMockMethodCallHandler(calendarChannel, null);
    messenger.setMockMethodCallHandler(SystemChannels.platform, null);
  });

  test('非字符串原生回执归为未确认，后续可再次调用', () async {
    var calls = 0;
    messenger.setMockMethodCallHandler(calendarChannel, (call) async {
      expect(call.arguments, event.toMap());
      return ++calls == 1 ? {'status': 'saved'} : 'saved';
    });
    final bridge = CalendarBridge();
    expect(await bridge.open(event), CalendarOutcome.unknown);
    expect(await bridge.open(event), CalendarOutcome.saved);
  });

  test('前一页仍在系统编辑时，其他页面的桥接实例不能重复发出请求', () async {
    final entered = Completer<void>();
    final result = Completer<String>();
    var calls = 0;
    messenger.setMockMethodCallHandler(calendarChannel, (_) async {
      if (++calls == 1) {
        entered.complete();
        return result.future;
      }
      return 'saved';
    });
    final first = CalendarBridge().open(event);
    await entered.future;
    try {
      expect(await CalendarBridge().open(event), CalendarOutcome.busy);
      expect(calls, 1);
    } finally {
      result.complete('cancelled');
      await first;
    }
    expect(await CalendarBridge().open(event), CalendarOutcome.saved);
  });

  test('需要在原生使用的毫秒粒度校验时间', () {
    expect(
      CalendarEvent(
        title: event.title,
        start: event.start,
        end: event.start.add(const Duration(microseconds: 1)),
      ).validate(),
      isNotNull,
    );
  });

  test('解码失败和未知平台故障保留未确认状态', () async {
    messenger.setMockMessageHandler(
      calendarChannel.name,
      (_) async => ByteData(0),
    );
    expect(await CalendarBridge().open(event), CalendarOutcome.unknown);
    messenger.setMockMethodCallHandler(calendarChannel, (_) async {
      throw PlatformException(code: 'unrecognized_failure');
    });
    expect(await CalendarBridge().open(event), CalendarOutcome.unknown);
  });

  testWidgets('无效时段不会写入剪贴板', (tester) async {
    await openForm(tester);
    await chooseDate(tester);
    await chooseTime(tester, '开始时间', '10');
    await chooseTime(tester, '结束时间', '09');
    var clipboardWrites = 0;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') clipboardWrites++;
      return null;
    });

    await tapAction(tester, '复制事项信息');
    expect(clipboardWrites, 0);
    expect(find.textContaining('结束时间须晚于开始时间'), findsOneWidget);
  });

  testWidgets('跨午夜须明确选结束日期，开始日变化保留所选天数', (tester) async {
    await openForm(tester);
    await chooseDate(tester, input: '12/31/2026');
    await chooseTime(tester, '开始时间', '23');
    await chooseTime(tester, '结束时间', '01');
    final calls = <Map>[];
    messenger.setMockMethodCallHandler(calendarChannel, (call) async {
      calls.add(call.arguments as Map);
      return 'saved';
    });
    await tapAction(tester, '打开系统日历核对');
    expect(calls, isEmpty);
    expect(find.textContaining('结束时间须晚于开始时间'), findsOneWidget);
    await tester.pumpAndSettle(const Duration(seconds: 5));
    await chooseDate(tester, input: '01/01/2027', label: '当天结束');
    expect(find.text('时长 120 分钟'), findsOneWidget);
    expect(find.text('2027年1月1日'), findsOneWidget);
    await chooseDate(tester, input: '02/28/2028', label: '2026年12月31日');
    expect(find.text('2028年2月29日'), findsOneWidget);
    await tapAction(tester, '打开系统日历核对');
    expect(calls.single, {
      'title': '安排事项',
      'location': '',
      'start': DateTime(2028, 2, 28, 23).millisecondsSinceEpoch,
      'end': DateTime(2028, 2, 29, 1).millisecondsSinceEpoch,
      'reminderMinutes': 15,
    });
    expect(find.text(CalendarOutcome.saved.message), findsOneWidget);
    final date = find.text('2028年2月29日');
    await tester.scrollUntilVisible(date, -140, scrollable: formScroll());
    await tester.tap(date);
    await tester.pumpAndSettle();
    expect(find.byType(DatePickerDialog), findsNothing);
  });

  testWidgets('取消修改结束日期保留选择，可以改回同一天，七天上限仍按完整时间校验', (tester) async {
    await openForm(tester);
    await chooseDate(tester, input: '12/17/2026');
    await chooseTime(tester, '开始时间', '09');
    await chooseTime(tester, '结束时间', '10');
    await chooseDate(tester, input: '12/24/2026', label: '当天结束');
    await tapAction(tester, '2026年12月24日');
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(find.text('2026年12月24日'), findsOneWidget);
    final copies = <String>[];
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        copies.add(call.arguments['text'] as String);
      }
      return null;
    });
    await tapAction(tester, '复制事项信息');
    expect(copies, isEmpty);
    expect(find.textContaining('时长不超过七天'), findsOneWidget);
    await tester.pumpAndSettle(const Duration(seconds: 5));
    await chooseDate(tester, input: '12/17/2026', label: '2026年12月24日');
    expect(find.text('时长 60 分钟'), findsOneWidget);
    await tapAction(tester, '复制事项信息');
    expect(copies.single, contains('2026-12-17 10:00'));
  });

  testWidgets('长标题按原生长度提示，输入完整表情后不会错误显示仍有余量', (tester) async {
    await openForm(tester);
    final title = find.widgetWithText(TextField, '事项标题');
    expect(find.text('4/200'), findsNothing);
    const symbol = '👨‍💻';
    await tester.enterText(title, '${'字' * 195}$symbol');
    await tester.pumpAndSettle();
    expect(find.text('200/200'), findsOneWidget);
    await tester.enterText(title, '${'字' * 196}$symbol');
    await tester.pumpAndSettle();
    expect(find.text('内容过长，请缩短'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('长标题末尾的组合字符必须完整保留或整组截去', (tester) async {
    final prefix = '测' * 199;
    await openForm(tester, initialTitle: '${prefix}e\u0301会议');
    final field = tester.widget<TextField>(
      find.widgetWithText(TextField, '事项标题'),
    );
    expect(field.controller!.text, prefix);
    expect(tester.takeException(), isNull);
  });

  testWidgets('从很长的笔记标题预填时不拆开 emoji 或组合文字', (tester) async {
    final prefix = '想' * 199;
    await openForm(tester, initialTitle: '$prefix👩‍💻待办');
    final title = tester.widget<TextField>(
      find.widgetWithText(TextField, '事项标题'),
    );
    expect(title.controller!.text, prefix);
    expect(find.textContaining('标题较长'), findsOneWidget);
  });

  testWidgets('剪贴板写入失败时有可见反馈', (tester) async {
    await openForm(tester);
    await chooseDate(tester);
    await chooseTime(tester, '开始时间', '09');
    await chooseTime(tester, '结束时间', '10');
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        throw PlatformException(code: 'clipboard-unavailable');
      }
      return null;
    });

    await tapAction(tester, '复制事项信息');
    expect(tester.takeException(), isNull);
    expect(find.text('复制失败，请重试。'), findsOneWidget);
    expect(find.textContaining('已复制事项'), findsNothing);
  });

  testWidgets('小屏大字从日历返回时直接看见未确认提示，重新打开前仍需确认', (tester) async {
    await openForm(tester);
    await chooseDate(tester);
    await chooseTime(tester, '开始时间', '09');
    await chooseTime(tester, '结束时间', '10');
    tester.view.physicalSize = const Size(360, 690);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await tester.pumpAndSettle();
    var calls = 0;
    messenger.setMockMethodCallHandler(calendarChannel, (call) async {
      calls++;
      return 'unknown';
    });
    final send = find.text('打开系统日历核对');
    await tester.scrollUntilVisible(send, 140, scrollable: formScroll());
    await tester.pumpAndSettle();
    await Scrollable.ensureVisible(tester.element(send), alignment: 1);
    await tester.pumpAndSettle();
    await tester.tap(send);
    await tester.pumpAndSettle();
    final result = find.text(CalendarOutcome.unknown.message);
    expect(result.hitTestable(), findsOneWidget);
    final viewport = tester.getRect(find.byType(ListView));
    final feedback = tester.getRect(result);
    expect(feedback.top, greaterThanOrEqualTo(viewport.top));
    expect(feedback.bottom, lessThanOrEqualTo(viewport.bottom));
    await tapAction(tester, '打开系统日历核对');
    expect(calls, 1);
    expect(find.text('再次打开日历？'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  test('复制事项明确区分开始时提醒与不提醒', () {
    expect(event.copyText, endsWith('不提醒'));
    final atStart = CalendarEvent(
      title: event.title,
      start: event.start,
      end: event.end,
      reminderMinutes: 0,
    );
    expect(atStart.copyText, endsWith('开始时提醒'));
  });

  testWidgets('不提醒在界面有明确选中值，传给平台仍不设置提醒', (tester) async {
    await openForm(tester);
    await chooseDate(tester);
    await chooseTime(tester, '开始时间', '09');
    await chooseTime(tester, '结束时间', '10');
    final reminder = find.byType(DropdownButtonFormField<int>);
    await tester.ensureVisible(reminder);
    await tester.pumpAndSettle();
    await tester.tap(reminder);
    await tester.pumpAndSettle();
    await tester.tap(find.text('不提醒').last);
    await tester.pumpAndSettle();
    expect(tester.state<FormFieldState<int>>(reminder).value, -1);
    Map<Object?, Object?>? sent;
    messenger.setMockMethodCallHandler(calendarChannel, (call) async {
      sent = call.arguments as Map<Object?, Object?>;
      return 'cancelled';
    });
    await tapAction(tester, '打开系统日历核对');
    expect(sent, containsPair('reminderMinutes', null));
    expect(tester.state<FormFieldState<int>>(reminder).value, -1);
    expect(find.text(CalendarOutcome.cancelled.message), findsOneWidget);
  });

  testWidgets('跨年长日期在小屏两倍字号显示短日期，保留完整的读屏日期', (tester) async {
    await openForm(tester);
    await chooseDate(tester, input: '12/31/2026');
    await chooseDate(tester, input: '01/01/2027', label: '当天结束');
    await chooseTime(tester, '开始时间', '23');
    await chooseTime(tester, '结束时间', '01');
    tester.view.physicalSize = const Size(320, 680);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await tester.pumpAndSettle();
    for (final (short, full) in [
      ('2026/12/31', '2026年12月31日'),
      ('2027/1/1', '2027年1月1日'),
    ]) {
      final date = find.text(short);
      expect(date, findsOneWidget);
      await tester.ensureVisible(date);
      await tester.pumpAndSettle();
      expect(tester.widget<Text>(date).semanticsLabel, full);
      final semantics = tester.getSemantics(date);
      expect(semantics.label, contains(full));
      expect(date.hitTestable(), findsOneWidget);
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('原生确认保存后，表单对应已发送的事项', (tester) async {
    await openForm(tester);
    await chooseDate(tester);
    await chooseTime(tester, '开始时间', '09');
    await chooseTime(tester, '结束时间', '10');
    messenger.setMockMethodCallHandler(calendarChannel, (_) async => 'saved');

    await tapAction(tester, '打开系统日历核对');
    expect(find.text(CalendarOutcome.saved.message), findsOneWidget);
    final title = find.widgetWithText(TextField, '事项标题');
    await tester.scrollUntilVisible(title, -160, scrollable: formScroll());
    expect(tester.widget<TextField>(title).readOnly, isTrue);
  });

  testWidgets('取消后可重开，保存未确认时需要再次明确同意', (tester) async {
    await openForm(tester);
    await chooseDate(tester);
    await chooseTime(tester, '开始时间', '09');
    await chooseTime(tester, '结束时间', '10');
    var calls = 0;
    messenger.setMockMethodCallHandler(calendarChannel, (call) async {
      expect(call.method, 'calendar');
      expect(
        (call.arguments as Map).keys,
        unorderedEquals([
          'title',
          'location',
          'start',
          'end',
          'reminderMinutes',
        ]),
      );
      return [
        'cancelled',
        'unknown',
        'cancelled',
        'unavailable',
        'saved',
      ][calls++];
    });

    await tapAction(tester, '打开系统日历核对');
    expect(find.text(CalendarOutcome.cancelled.message), findsOneWidget);
    await tapAction(tester, '打开系统日历核对');
    expect(find.text(CalendarOutcome.unknown.message), findsOneWidget);
    await tapAction(tester, '打开系统日历核对');
    expect(calls, 2);
    expect(find.text('再次打开日历？'), findsOneWidget);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(calls, 2);
    await tapAction(tester, '打开系统日历核对');
    await tester.tap(find.text('再次打开'));
    await tester.pumpAndSettle();
    expect(calls, 3);
    expect(find.text(CalendarOutcome.cancelled.message), findsOneWidget);
    expect(find.textContaining('先前一次保存仍未确认'), findsOneWidget);

    await tapAction(tester, '打开系统日历核对');
    expect(calls, 3);
    await tester.tap(find.text('再次打开'));
    await tester.pumpAndSettle();
    expect(find.text(CalendarOutcome.unavailable.message), findsOneWidget);
    expect(find.textContaining('先前一次保存仍未确认'), findsOneWidget);
    await tapAction(tester, '打开系统日历核对');
    expect(calls, 4);
    await tester.tap(find.text('再次打开'));
    await tester.pumpAndSettle();
    expect(calls, 5);
    expect(find.text(CalendarOutcome.saved.message), findsOneWidget);
  });

  const checkDst = bool.fromEnvironment('NIANXIA_CALENDAR_DST');
  if (checkDst) {
    testWidgets('跨日期时按当地日历构造结束时间，夏令时切换不平移一小时', (tester) async {
      await openForm(tester);
      await chooseDate(tester, input: '03/07/2026');
      await chooseTime(tester, '开始时间', '23');
      await chooseTime(tester, '结束时间', '04');
      await chooseDate(tester, input: '03/08/2026', label: '当天结束');
      expect(find.text('时长 240 分钟'), findsOneWidget);
      await chooseDate(tester, input: '10/31/2026', label: '2026年3月7日');
      expect(find.text('2026年11月1日'), findsOneWidget);
      expect(find.text('时长 360 分钟'), findsOneWidget);
    });

    testWidgets('次日不存在的结束时刻拒绝交给系统日历', (tester) async {
      await openForm(tester);
      await chooseDate(tester, input: '03/07/2026');
      await chooseTime(tester, '开始时间', '22');
      await chooseTime(tester, '结束时间', '02');
      await chooseDate(tester, input: '03/08/2026', label: '当天结束');
      var calls = 0;
      messenger.setMockMethodCallHandler(calendarChannel, (_) async {
        calls++;
        return 'saved';
      });
      await tapAction(tester, '打开系统日历核对');
      expect(calls, 0);
      expect(find.textContaining('请选择其他时刻'), findsOneWidget);
    });

    testWidgets('跨越夏令时切换时按实际时长核对', (tester) async {
      await openForm(tester);
      await chooseDate(tester, input: '03/08/2026');
      await chooseTime(tester, '开始时间', '01');
      await chooseTime(tester, '结束时间', '04');
      messenger.setMockMethodCallHandler(calendarChannel, (call) async {
        final fields = call.arguments as Map;
        expect(
          fields['end'] - fields['start'],
          const Duration(hours: 2).inMilliseconds,
        );
        return 'saved';
      });
      expect(find.text('时长 120 分钟'), findsOneWidget);
      await tapAction(tester, '打开系统日历核对');
      expect(find.text(CalendarOutcome.saved.message), findsOneWidget);
    });
    for (final sample in [
      (day: '03/08/2026', hour: '02'),
      (day: '11/01/2026', hour: '01'),
    ]) {
      testWidgets('时区切换前后须选择明确时刻 ${sample.day}', (tester) async {
        expect(
          DateTime.utc(2026, 7).toLocal().timeZoneOffset,
          const Duration(hours: -4),
        );
        expect(
          DateTime.utc(2026, 1).toLocal().timeZoneOffset,
          const Duration(hours: -5),
        );
        await openForm(tester);
        await chooseDate(tester, input: sample.day);
        await chooseTime(tester, '开始时间', sample.hour);
        await chooseTime(tester, '结束时间', '04');
        var calls = 0;
        messenger.setMockMethodCallHandler(calendarChannel, (_) async {
          calls++;
          return 'saved';
        });
        await tapAction(tester, '打开系统日历核对');
        expect(calls, 0);
        expect(find.textContaining('请选择其他时刻'), findsOneWidget);
      });
    }
  }
}

Future<void> openForm(
  WidgetTester tester, {
  String initialTitle = '安排事项',
}) async {
  await tester.pumpWidget(
    MaterialApp(
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(alwaysUse24HourFormat: true),
        child: child!,
      ),
      home: Builder(
        builder: (context) => Scaffold(
          body: TextButton(
            onPressed: () => openCalendar(context, initialTitle: initialTitle),
            child: const Text('核对事项'),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('核对事项'));
  await tester.pumpAndSettle();
}

Future<void> chooseDate(
  WidgetTester tester, {
  String? input,
  String label = '选择具体日期',
}) async {
  final action = find.text(label);
  if (action.evaluate().isEmpty) {
    await tester.scrollUntilVisible(
      action,
      -140,
      scrollable: formScroll(),
      maxScrolls: 10,
    );
  }
  await tester.ensureVisible(action);
  await tester.pumpAndSettle();
  await tester.tap(action);
  await tester.pumpAndSettle();
  if (input != null) {
    await tester.tap(find.byTooltip('Switch to input'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.descendant(
        of: find.byType(DatePickerDialog),
        matching: find.byType(TextField),
      ),
      input,
    );
  }
  await tester.tap(
    find.descendant(
      of: find.byType(DatePickerDialog),
      matching: find.text('OK'),
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> chooseTime(WidgetTester tester, String label, String hour) async {
  await tapAction(tester, label);
  await tester.tap(find.byIcon(Icons.keyboard_outlined));
  await tester.pumpAndSettle();
  final dialog = find.byType(TimePickerDialog);
  final inputs = find.descendant(of: dialog, matching: find.byType(TextField));
  await tester.enterText(inputs.first, hour);
  await tester.enterText(inputs.last, '00');
  await tester.tap(find.descendant(of: dialog, matching: find.text('OK')));
  await tester.pumpAndSettle();
}

Future<void> tapAction(WidgetTester tester, String label) async {
  final action = find.text(label);
  await tester.scrollUntilVisible(action, 150, scrollable: formScroll());
  await tester.tap(action);
  await tester.pumpAndSettle();
}

Finder formScroll() => find
    .descendant(of: find.byType(ListView), matching: find.byType(Scrollable))
    .first;
