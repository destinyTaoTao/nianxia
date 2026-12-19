import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

/// Isolate/OS work needs real event-loop time; pumping only fake frames cannot
/// deliver its replies. Keep widgets on the normal fake clock, yielding real
/// time between frames rather than replacing the production storage adapter.
Future<T> storageRead<T>(
  WidgetTester tester,
  Future<T> Function() action,
) async => (await tester.runAsync(action)) as T;

/// Dispose listeners, then let both the real SQLite isolate and the widget
/// test's fake microtask queue drain. A runAsync tearDown alone cannot finish
/// a close that waits for a reply scheduled on the old widget clock.
Future<void> closeWidgetStorage(
  WidgetTester tester,
  Future<void> Function() close,
) async {
  await tester.pumpWidget(const SizedBox.shrink());
  final watch = Stopwatch()..start();
  var done = false;
  Object? failure;
  StackTrace? trace;
  unawaited(
    close().then<void>(
      (_) => done = true,
      onError: (Object error, StackTrace stack) {
        failure = error;
        trace = stack;
        done = true;
      },
    ),
  );
  while (!done) {
    if (watch.elapsed > const Duration(seconds: 10)) {
      throw TestFailure('Storage did not finish closing after unmount');
    }
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 5)),
    );
    await tester.pump();
  }
  if (failure != null) Error.throwWithStackTrace(failure!, trace!);
}

Future<void> pumpStorageAndSettle(WidgetTester tester) async {
  final deadline = DateTime.now().add(const Duration(seconds: 10));
  var stable = 0;
  while (stable < 3) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump(const Duration(milliseconds: 100));
    stable = tester.binding.hasScheduledFrame ? 0 : stable + 1;
    if (DateTime.now().isAfter(deadline)) {
      throw TestFailure(
        'UI did not settle while waiting for asynchronous storage',
      );
    }
  }
}
