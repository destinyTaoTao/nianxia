import 'package:flutter/services.dart';

/// Resolve a wall-clock selection in the device's local timezone. Reject a
/// missing hour or a repeated hour when the form cannot select a UTC offset.
DateTime? calendarLocalTime(DateTime day, int hour, int minute) {
  final wall = DateTime.utc(day.year, day.month, day.day, hour, minute);
  final local = DateTime(day.year, day.month, day.day, hour, minute);
  bool matches(DateTime value) =>
      value.year == day.year &&
      value.month == day.month &&
      value.day == day.day &&
      value.hour == hour &&
      value.minute == minute;
  if (!matches(local)) return null;

  const window = Duration(days: 1);
  final offsets = {
    local.subtract(window).timeZoneOffset,
    local.add(window).timeZoneOffset,
  }..remove(local.timeZoneOffset);
  for (final offset in offsets) {
    if (matches(wall.subtract(offset).toLocal())) return null;
  }
  return local;
}

class CalendarEvent {
  static const fieldLimit = 200;

  const CalendarEvent({
    required this.title,
    required this.start,
    required this.end,
    this.location = '',
    this.reminderMinutes,
  });
  final String title, location;
  final DateTime start, end;
  final int? reminderMinutes;
  String? validate() {
    if (title.trim().isEmpty ||
        title.length > fieldLimit ||
        location.length > fieldLimit) {
      return '请填写 1–$fieldLimit 字标题，地点不超过 $fieldLimit 字。';
    }
    final durationMs =
        end.millisecondsSinceEpoch - start.millisecondsSinceEpoch;
    if (durationMs <= 0 ||
        durationMs > const Duration(days: 7).inMilliseconds) {
      return '结束时间须晚于开始时间，时长不超过七天。';
    }
    if (reminderMinutes != null &&
        (reminderMinutes! < 0 || reminderMinutes! > 10080)) {
      return '提醒须在开始前 0–10,080 分钟内。';
    }
    return null;
  }

  Map<String, dynamic> toMap() => {
    'title': title.trim(),
    'location': location.trim(),
    'start': start.millisecondsSinceEpoch,
    'end': end.millisecondsSinceEpoch,
    'reminderMinutes': reminderMinutes,
  };
  String get copyText {
    final reminder = switch (reminderMinutes) {
      null => '不提醒',
      0 => '开始时提醒',
      final minutes => '开始前 $minutes 分钟提醒',
    };
    return [
      title.trim(),
      '${start.toLocal()} 至 ${end.toLocal()}',
      if (location.trim().isNotEmpty) location.trim(),
      reminder,
    ].join('\n');
  }
}

enum CalendarOutcome {
  saved('已保存到系统日历'),
  cancelled('本次已取消'),
  unknown('保存未确认，请核对日历，避免重复添加。'),
  unavailable('本次未打开日历，可复制事项'),
  busy('系统日历有一个事项正在核对，请稍后再试');

  const CalendarOutcome(this.message);
  final String message;
}

class CalendarBridge {
  static const _channel = MethodChannel('app.nianxia/system');
  // This channel controls one native editor, even if the initiating route
  // has been replaced while the system is still awaiting a response.
  static bool _busy = false;
  Future<CalendarOutcome> open(CalendarEvent event) async {
    final error = event.validate();
    if (error != null) {
      throw ArgumentError(error);
    }
    if (_busy) {
      return CalendarOutcome.busy;
    }
    _busy = true;
    try {
      final result = await _channel.invokeMethod<Object?>(
        'calendar',
        event.toMap(),
      );
      return switch (result) {
        'saved' => CalendarOutcome.saved,
        'cancelled' => CalendarOutcome.cancelled,
        'unavailable' => CalendarOutcome.unavailable,
        _ => CalendarOutcome.unknown,
      };
    } on PlatformException catch (error) {
      return error.code == 'invalid_event'
          ? CalendarOutcome.unavailable
          : CalendarOutcome.unknown;
    } on MissingPluginException {
      return CalendarOutcome.unavailable;
    } on FormatException {
      return CalendarOutcome.unknown;
    } finally {
      _busy = false;
    }
  }
}
