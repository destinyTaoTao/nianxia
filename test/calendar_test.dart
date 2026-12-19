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

Future<void> openForm(WidgetTester tester) async {
  await tester.pumpWidget(
    MaterialApp(
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(alwaysUse24HourFormat: true),
        child: child!,
      ),
      home: Builder(
        builder: (context) => Scaffold(
          body: TextButton(
            onPressed: () => openCalendar(context, initialTitle: '安排事项'),
            child: const Text('核对事项'),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('核对事项'));
  await tester.pumpAndSettle();
}

Future<void> chooseDate(WidgetTester tester, {String? input}) async {
  await tapAction(tester, '选择具体日期');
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
