import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:quick_actions/quick_actions.dart';

/// Android's launcher adapter receives public activity intents. Keep its
/// accepted identifiers separate from the private native bridge commands.
String? quickAction(String type, {required bool isIOS}) => switch (type) {
  'capture' => isIOS ? 'capsule' : 'reviewCapture',
  'search' => isIOS ? 'search' : 'textSearch',
  _ => null,
};

Future<void> registerNotebookShortcuts(ValueNotifier<String?> target) async {
  const actions = QuickActions();
  await actions.initialize((type) {
    final action = quickAction(type, isIOS: Platform.isIOS);
    if (action != null) target.value = action;
  });
  await actions.setShortcutItems(const [
    ShortcutItem(
      type: 'capture',
      localizedTitle: '记一下',
      icon: 'shortcut_capture',
    ),
    ShortcutItem(
      type: 'search',
      localizedTitle: '找一下',
      icon: 'shortcut_search',
    ),
  ]);
}
