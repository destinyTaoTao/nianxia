import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../platform/calendar.dart';
import 'common.dart';

Future<void> openCalendar(
  BuildContext context, {
  String initialTitle = '',
  String location = '',
  String? evidence,
  bool stale = false,
}) => Navigator.push<void>(
  context,
  MaterialPageRoute(
    builder: (_) => _CalendarForm(
      initialTitle: initialTitle,
      initialLocation: location,
      evidence: evidence,
      stale: stale,
    ),
  ),
);

class _CalendarForm extends StatefulWidget {
  const _CalendarForm({
    required this.initialTitle,
    required this.initialLocation,
    this.evidence,
    this.stale = false,
  });
  final String initialTitle, initialLocation;
  final String? evidence;
  final bool stale;
  @override
  State<_CalendarForm> createState() => _CalendarFormState();
}

class _CalendarFormState extends State<_CalendarForm> {
  // The platform bridge limits fields to 200 UTF-16 code units. Never
  // split a surrogate pair, combining sequence or joined emoji to fit it.
  static String _prefill(String source) {
    if (source.length <= CalendarEvent.fieldLimit) return source;
    final result = StringBuffer();
    for (final grapheme in source.characters) {
      if (result.length + grapheme.length > CalendarEvent.fieldLimit) break;
      result.write(grapheme);
    }
    return result.toString();
  }

  late final title = TextEditingController(text: _prefill(widget.initialTitle));
  late final location = TextEditingController(text: widget.initialLocation);
  DateTime? day;
  int endDayOffset = 0;
  TimeOfDay? start, end;
  int? reminder = 15;
  bool busy = false;
  bool needsCalendarCheck = false;
  CalendarOutcome? outcome;
  final feedbackKey = GlobalKey();
  final bridge = CalendarBridge();
  bool get locked => busy || outcome == CalendarOutcome.saved;
  String get plannedReminder => reminder == null
      ? '不提醒'
      : reminder == 0
      ? '开始时'
      : '开始前 $reminder 分钟';
  @override
  void dispose() {
    title.dispose();
    location.dispose();
    super.dispose();
  }

  // Keep a civil-day offset, so the selected wall time cannot drift by
  // an hour when the UTC offset changes between the two dates.
  static DateTime _date(DateTime date, [int offset = 0]) =>
      DateTime.utc(date.year, date.month, date.day + offset);

  static String _label(DateTime date) =>
      '${date.year}年${date.month}月${date.day}日';

  ({DateTime? start, DateTime? end})? selectedTimes() {
    final date = day;
    final from = start;
    final to = end;
    if (date == null || from == null || to == null) return null;
    return (
      start: calendarLocalTime(date, from.hour, from.minute),
      end: calendarLocalTime(_date(date, endDayOffset), to.hour, to.minute),
    );
  }

  CalendarEvent? validatedEvent() {
    final times = selectedTimes();
    if (times == null) {
      notice(context, '请明确选择日期、开始和结束时间。');
      return null;
    }
    final from = times.start;
    final to = times.end;
    if (from == null || to == null) {
      notice(context, '当地时钟在所选时段有调整，请选择其他时刻。');
      return null;
    }
    final event = CalendarEvent(
      title: title.text,
      location: location.text,
      start: from,
      end: to,
      reminderMinutes: reminder,
    );
    final error = event.validate();
    if (error != null) {
      notice(context, error);
      return null;
    }
    return event;
  }

  Future<void> chooseDay() async {
    final d = await showDatePicker(
      context: context,
      initialDate: day ?? DateTime.now(),
      firstDate: DateTime(2000),
      lastDate: DateTime(2100),
    );
    if (mounted && d != null) {
      setState(() => day = d);
    }
  }

  Future<void> chooseEndDay() async {
    final date = day;
    if (date == null || locked) return;
    final selected = await showDatePicker(
      context: context,
      helpText: '选择结束日期',
      initialDate: _date(date, endDayOffset),
      firstDate: _date(date),
      lastDate: _date(date, 7),
    );
    if (mounted && selected != null) {
      setState(() {
        endDayOffset = _date(selected).difference(_date(date)).inDays;
      });
    }
  }

  Future<void> chooseTime(bool beginning) async {
    final t = await showTimePicker(
      context: context,
      initialTime:
          (beginning ? start : end) ?? const TimeOfDay(hour: 9, minute: 0),
    );
    if (mounted && t != null) {
      setState(() {
        if (beginning) {
          start = t;
        } else {
          end = t;
        }
      });
    }
  }

  Future<void> send() async {
    if (locked) return;
    final event = validatedEvent();
    if (event == null) return;
    FocusScope.of(context).unfocus();
    setState(() => busy = true);
    try {
      if (needsCalendarCheck) {
        final accepted = await confirm(
          context,
          '再次打开日历？',
          '先检查日历中是否已经保存，重复操作可能创建重复事件。',
          action: '再次打开',
        );
        if (!mounted || !accepted) return;
      }
      final result = await bridge.open(event);
      if (mounted) {
        setState(() {
          outcome = result;
          if (result == CalendarOutcome.unknown) needsCalendarCheck = true;
        });
        // The primary action can sit against the bottom of the screen. Make
        // the native outcome visible before asking the user to act again.
        WidgetsBinding.instance.addPostFrameCallback((_) {
          final feedback = feedbackKey.currentContext;
          if (feedback == null || ModalRoute.isCurrentOf(feedback) != true) {
            return;
          }
          Scrollable.ensureVisible(feedback, alignment: .45);
        });
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> copy() async {
    final event = validatedEvent();
    if (event == null) return;
    try {
      await Clipboard.setData(ClipboardData(text: event.copyText));
      if (mounted) notice(context, '已复制事项');
    } catch (_) {
      if (mounted) notice(context, '复制失败，请重试。');
    }
  }

  String calendarNotice(TargetPlatform platform) {
    if (platform != TargetPlatform.android) {
      return '接下来由你在系统日历中决定保存或取消。同步日历可能使事项离开设备。只传标题、地点、时间和提醒，请在系统页再次核对提醒。';
    }
    if (reminder == null) {
      return '已选择不提醒。请在系统日历中检查并移除默认提醒，再决定保存或取消。同步日历可能使事项离开设备。';
    }
    return '请在系统日历中手动设置提醒：$plannedReminder。本页尚未设置提醒，由你在系统页决定保存或取消。同步日历可能使事项离开设备。';
  }

  Widget resultStatus(CalendarOutcome result) {
    final icon = switch (result) {
      CalendarOutcome.saved => Icons.check_circle_outline_rounded,
      CalendarOutcome.unknown => Icons.event_note_rounded,
      _ => Icons.info_outline_rounded,
    };
    return Padding(
      key: feedbackKey,
      padding: const EdgeInsets.only(bottom: 16),
      child: Semantics(
        liveRegion: true,
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(icon, color: Theme.of(context).colorScheme.primary),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(result.message),
                  if (needsCalendarCheck &&
                      result != CalendarOutcome.unknown) ...[
                    const SizedBox(height: 8),
                    const Text('先前一次保存仍未确认，请在日历中核对。'),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  int? get selectedDurationMinutes {
    final times = selectedTimes();
    final from = times?.start;
    return from == null ? null : times?.end?.difference(from).inMinutes;
  }

  // Flutter counts graphemes for its default counter, whereas an Android
  // event may hit the UTF-16 field limit earlier. Mirror bridge validation.
  InputCounterWidgetBuilder _counter(TextEditingController field) =>
      (
        context, {
        required currentLength,
        required isFocused,
        required maxLength,
      }) {
        final length = field.text.length;
        const limit = CalendarEvent.fieldLimit;
        if (length < limit - 20) return null;
        final theme = Theme.of(context);
        final exceeded = length > limit;
        return Text(
          exceeded ? '内容过长，请缩短' : '$length/$limit',
          style: theme.textTheme.bodySmall?.copyWith(
            color: exceeded
                ? theme.colorScheme.error
                : theme.colorScheme.onSurfaceVariant,
          ),
        );
      };

  Widget _timeRow(bool beginning) {
    final time = beginning ? start : end;
    final phase = beginning ? '开始' : '结束';
    final date = day;
    final colors = Theme.of(context).colorScheme;
    final displayed = date == null || !beginning && endDayOffset == 0
        ? null
        : _date(date, beginning ? 0 : endDayOffset);
    final compact =
        MediaQuery.sizeOf(context).width <
        MediaQuery.textScalerOf(context).scale(14) * 14;
    final dateLabel = displayed == null
        ? Text(beginning ? '选择具体日期' : '当天结束')
        : compact
        ? Text(
            '${displayed.year}/${displayed.month}/${displayed.day}',
            semanticsLabel: _label(displayed),
          )
        : Text(_label(displayed));
    return Wrap(
      spacing: 8,
      runSpacing: 4,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        ConstrainedBox(
          constraints: const BoxConstraints(minWidth: 116),
          child: OutlinedButton(
            style: colors.surface == colors.secondaryContainer
                ? OutlinedButton.styleFrom(
                    side: BorderSide(color: colors.outlineVariant),
                  )
                : null,
            onPressed: locked ? null : () => chooseTime(beginning),
            child: Text(
              time == null ? '$phase时间' : '$phase ${time.format(context)}',
            ),
          ),
        ),
        Semantics(
          label: '$phase日期',
          child: TextButton.icon(
            onPressed: locked || (!beginning && date == null)
                ? null
                : beginning
                ? chooseDay
                : chooseEndDay,
            iconAlignment: IconAlignment.end,
            icon: const Icon(Icons.expand_more_rounded),
            label: dateLabel,
          ),
        ),
      ],
    );
  }

  static String _durationLabel(int minutes) {
    if (minutes < 12 * 60) return '时长 $minutes 分钟';
    final hours = minutes ~/ 60;
    final rest = minutes % 60;
    return '时长 $hours 小时${rest == 0 ? '' : ' $rest 分钟'}';
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('核对日历事项')),
    body: ReadingWidth(
      child: ListView(
        padding: const EdgeInsets.fromLTRB(20, 12, 20, 24),
        children: [
          if (widget.stale)
            const Padding(
              padding: EdgeInsets.only(bottom: 16),
              child: Text('这条候选来自旧版本正文，请重新对照原文核对。'),
            ),
          if (widget.evidence != null)
            Padding(
              padding: const EdgeInsets.only(bottom: 20),
              child: Text(
                '原文依据：${widget.evidence}',
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ),
          PaperSurface(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                TextField(
                  controller: title,
                  readOnly: locked,
                  maxLength: CalendarEvent.fieldLimit,
                  buildCounter: _counter(title),
                  decoration: InputDecoration(
                    labelText: '事项标题',
                    helperText:
                        widget.initialTitle.length > CalendarEvent.fieldLimit
                        ? '原标题较长，已截取开头，请核对。'
                        : null,
                    helperMaxLines: 3,
                  ),
                ),
                const SizedBox(height: 16),
                TextField(
                  controller: location,
                  readOnly: locked,
                  maxLength: CalendarEvent.fieldLimit,
                  buildCounter: _counter(location),
                  decoration: const InputDecoration(labelText: '地点（可选）'),
                ),
              ],
            ),
          ),
          const SizedBox(height: 16),
          PaperSurface(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Wrap(
                  alignment: WrapAlignment.spaceBetween,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: 8,
                  runSpacing: 4,
                  children: [
                    Text(
                      '时间与提醒',
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                    if (selectedDurationMinutes case final int minutes
                        when minutes > 0)
                      Text(
                        _durationLabel(minutes),
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                  ],
                ),
                const SizedBox(height: 12),
                _timeRow(true),
                const SizedBox(height: 8),
                _timeRow(false),
                const SizedBox(height: 20),
                DropdownButtonFormField<int>(
                  isExpanded: true,
                  isDense: false,
                  itemHeight: null,
                  initialValue: reminder ?? -1,
                  decoration: InputDecoration(
                    labelText:
                        Theme.of(context).platform == TargetPlatform.android
                        ? '计划提醒时间'
                        : '提醒时间',
                  ),
                  items: const [
                    DropdownMenuItem(value: -1, child: Text('不提醒')),
                    DropdownMenuItem(value: 0, child: Text('开始时')),
                    DropdownMenuItem(value: 5, child: Text('开始前 5 分钟')),
                    DropdownMenuItem(value: 15, child: Text('开始前 15 分钟')),
                    DropdownMenuItem(value: 30, child: Text('开始前 30 分钟')),
                    DropdownMenuItem(value: 60, child: Text('开始前 1 小时')),
                  ],
                  onChanged: locked
                      ? null
                      : (v) => setState(() => reminder = v == -1 ? null : v),
                ),
              ],
            ),
          ),
          const SizedBox(height: 24),
          Text(
            calendarNotice(Theme.of(context).platform),
            style: const TextStyle(fontSize: 14, height: 1.6),
          ),
          const SizedBox(height: 24),
          Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (outcome case final result?) resultStatus(result),
              FilledButton.icon(
                onPressed: locked ? null : send,
                icon: const Icon(Icons.open_in_new_rounded),
                label: Text(busy ? '正在打开' : '打开系统日历核对'),
              ),
              const SizedBox(height: 12),
              TextButton.icon(
                onPressed: busy ? null : copy,
                icon: const Icon(Icons.copy_outlined),
                label: const Text('复制事项信息'),
              ),
            ],
          ),
        ],
      ),
    ),
  );
}
