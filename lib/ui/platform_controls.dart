import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../platform/appearance.dart';

class AppearanceScope extends InheritedWidget {
  const AppearanceScope({
    super.key,
    required this.appearance,
    required super.child,
  });
  final PlatformAppearance appearance;
  static PlatformAppearance of(BuildContext context) =>
      context
          .dependOnInheritedWidgetOfExactType<AppearanceScope>()
          ?.appearance ??
      const PlatformAppearance();
  @override
  bool updateShouldNotify(AppearanceScope oldWidget) =>
      appearance != oldWidget.appearance;
}

abstract final class PlatformControls {
  static bool reduceMotion(BuildContext context) =>
      AppearanceScope.of(context).reduceMotion ||
      MediaQuery.maybeOf(context)?.disableAnimations == true;
  static AnimationStyle? animationStyle(BuildContext context) =>
      reduceMotion(context) ? AnimationStyle.noAnimation : null;
  // Both platforms retain the same actions and semantics. Native iOS glass is
  // gated until a real SDK prototype passes layering/keyboard/touch/perf checks.
  static Widget operationSurface(BuildContext context, Widget child) =>
      ColoredBox(
        key: const Key('opaque-operation-surface'),
        color: Theme.of(context).scaffoldBackgroundColor,
        child: child,
      );
}

/// Opening the app settings acknowledges navigation only. Returning must not
/// request permission or start another microphone session automatically.
class MicrophoneSettingsButton extends StatefulWidget {
  const MicrophoneSettingsButton({super.key, required this.onOpened});

  final VoidCallback onOpened;

  @override
  State<MicrophoneSettingsButton> createState() =>
      _MicrophoneSettingsButtonState();
}

class _MicrophoneSettingsButtonState extends State<MicrophoneSettingsButton> {
  bool opening = false;
  bool failed = false;

  Future<void> open() async {
    if (opening) return;
    setState(() => opening = true);
    var opened = false;
    try {
      opened =
          await const MethodChannel('app.nianxia/system')
              .invokeMethod<bool>('openMicrophoneSettings') ??
          false;
    } on PlatformException {
      opened = false;
    } on MissingPluginException {
      opened = false;
    }
    if (!mounted) return;
    setState(() {
      opening = false;
      failed = !opened;
    });
    if (opened) widget.onOpened();
  }

  @override
  Widget build(BuildContext context) => TextButton(
    onPressed: opening ? null : open,
    child: Semantics(
      liveRegion: failed,
      child: Text(failed ? '重试打开设置' : '打开设置'),
    ),
  );
}

class NoPageTransitionsBuilder extends PageTransitionsBuilder {
  const NoPageTransitionsBuilder();
  @override
  Widget buildTransitions<T>(
    PageRoute<T> route,
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) => child;
}
