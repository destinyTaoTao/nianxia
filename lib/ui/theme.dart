import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'platform_controls.dart';

enum NotebookPalette {
  graphite('石墨'),
  glacier('冰川'),
  nebula('星云');

  const NotebookPalette(this.label);
  final String label;

  static NotebookPalette fromName(String? name) =>
      values.where((v) => v.name == name).firstOrNull ?? graphite;

  Color traceStart(bool dark) => switch (this) {
    graphite => colors(dark).accent,
    glacier => Color(dark ? 0xff95afff : 0xff314eb0),
    nebula => Color(dark ? 0xfff6a9de : 0xff9a3179),
  };

  ({Color canvas, Color soft, Color ink, Color muted, Color accent}) colors(
    bool dark,
  ) => switch (this) {
    graphite => (
      canvas: Color(dark ? 0xff282828 : 0xffffffff),
      soft: Color(dark ? 0xff303030 : 0xfff4f4f4),
      ink: Color(dark ? 0xfff2f2f2 : 0xff181818),
      muted: Color(dark ? 0xffb8b8b8 : 0xff616161),
      accent: Color(dark ? 0xfff2f2f2 : 0xff181818),
    ),
    glacier => (
      canvas: Color(dark ? 0xff091722 : 0xfff5fafd),
      soft: Color(dark ? 0xff122735 : 0xffe3f0f6),
      ink: Color(dark ? 0xffe2f5fc : 0xff102735),
      muted: Color(dark ? 0xffa7c7d8 : 0xff425f70),
      accent: Color(dark ? 0xff6ddcfa : 0xff006280),
    ),
    nebula => (
      canvas: Color(dark ? 0xff181428 : 0xfffaf8ff),
      soft: Color(dark ? 0xff28223d : 0xffefeaf9),
      ink: Color(dark ? 0xfff2eaff : 0xff251c37),
      muted: Color(dark ? 0xffc5b6dc : 0xff5c5174),
      accent: Color(dark ? 0xffc7abff : 0xff6540aa),
    ),
  };
}

ThemeData notebookTheme(
  Brightness brightness, {
  String? fontFamily,
  NotebookPalette palette = NotebookPalette.graphite,
  bool highContrast = false,
  bool reduceMotion = false,
}) {
  final dark = brightness == Brightness.dark;
  final tones = palette.colors(dark);
  final canvas = tones.canvas;
  final soft = tones.soft;
  final panel = dark ? soft : Colors.white;
  final raised = Color.lerp(soft, tones.ink, .055)!;
  final list = dark ? canvas : soft;
  final ink = tones.ink;
  final muted = highContrast
      ? Color(dark ? 0xffd4d4d4 : 0xff404040)
      : tones.muted;
  final line = Color.lerp(canvas, ink, highContrast ? .50 : .15)!;
  final inverse = dark ? palette.colors(false).ink : Colors.white;
  final accent = tones.accent;
  final scheme =
      ColorScheme.fromSeed(
        seedColor: ink,
        brightness: brightness,
        dynamicSchemeVariant: DynamicSchemeVariant.monochrome,
      ).copyWith(
        primary: accent,
        onPrimary: inverse,
        tertiary: highContrast ? accent : palette.traceStart(dark),
        onTertiary: inverse,
        secondary: muted,
        onSecondary: inverse,
        secondaryContainer: soft,
        onSecondaryContainer: ink,
        surface: panel,
        surfaceContainerLow: list,
        surfaceContainer: soft,
        surfaceContainerHigh: raised,
        surfaceContainerHighest: soft,
        onSurface: ink,
        onSurfaceVariant: muted,
        outline: muted,
        outlineVariant: line,
        surfaceTint: Colors.transparent,
      );
  final base = ThemeData(
    useMaterial3: true,
    brightness: brightness,
    colorScheme: scheme,
    fontFamily: fontFamily,
  );
  const controlShape = StadiumBorder();
  OutlineInputBorder inputBorder(Color color, [double width = 1]) =>
      OutlineInputBorder(
        borderRadius: BorderRadius.circular(17),
        borderSide: BorderSide(color: color, width: width),
      );
  return base.copyWith(
    pageTransitionsTheme: reduceMotion
        ? PageTransitionsTheme(
            builders: {
              for (final platform in TargetPlatform.values)
                platform: const NoPageTransitionsBuilder(),
            },
          )
        : base.pageTransitionsTheme,
    scaffoldBackgroundColor: canvas,
    iconTheme: IconThemeData(color: ink, size: 22),
    sliderTheme: SliderThemeData(
      trackHeight: 3,
      activeTrackColor: accent,
      inactiveTrackColor: muted.withValues(alpha: .72),
      thumbColor: accent,
      overlayColor: ink.withValues(alpha: .08),
      thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 6),
      overlayShape: const RoundSliderOverlayShape(overlayRadius: 24),
    ),
    progressIndicatorTheme: ProgressIndicatorThemeData(
      color: accent,
      linearTrackColor: line,
      circularTrackColor: line,
    ),
    textTheme: base.textTheme
        .copyWith(
          headlineMedium: TextStyle(
            fontFamily: fontFamily,
            fontSize: 26,
            fontWeight: FontWeight.w600,
            height: 1.3,
            letterSpacing: -.3,
            color: ink,
          ),
          titleLarge: TextStyle(
            fontFamily: fontFamily,
            fontSize: 22,
            fontWeight: FontWeight.w600,
            height: 1.35,
            color: ink,
          ),
          titleMedium: TextStyle(
            fontFamily: fontFamily,
            fontSize: 16,
            fontWeight: FontWeight.w600,
            height: 1.5,
            color: ink,
          ),
          bodyLarge: TextStyle(
            fontFamily: fontFamily,
            fontSize: 17,
            height: 1.65,
            color: ink,
          ),
          bodyMedium: TextStyle(
            fontFamily: fontFamily,
            fontSize: 17,
            height: 1.55,
            color: ink,
          ),
          bodySmall: TextStyle(
            fontFamily: fontFamily,
            fontSize: 14,
            height: 1.5,
            color: muted,
          ),
          labelLarge: TextStyle(
            fontFamily: fontFamily,
            fontSize: 14,
            fontWeight: FontWeight.w600,
            color: ink,
          ),
        )
        .apply(fontFamily: fontFamily),
    appBarTheme: AppBarTheme(
      backgroundColor: canvas,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      scrolledUnderElevation: 0,
      toolbarHeight: 64,
      systemOverlayStyle: SystemUiOverlayStyle(
        statusBarColor: Colors.transparent,
        statusBarIconBrightness: dark ? Brightness.light : Brightness.dark,
        statusBarBrightness: brightness,
        systemNavigationBarColor: canvas,
        systemNavigationBarIconBrightness: dark
            ? Brightness.light
            : Brightness.dark,
      ),
      centerTitle: false,
      titleTextStyle: TextStyle(
        fontFamily: fontFamily,
        fontSize: 18,
        fontWeight: FontWeight.w600,
        color: ink,
      ),
    ),
    dividerTheme: DividerThemeData(color: line, thickness: 1, space: 1),
    cardTheme: CardThemeData(
      color: panel,
      elevation: 0,
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(22)),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        minimumSize: const Size(48, 54),
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
        elevation: 0,
        shape: controlShape,
        textStyle: TextStyle(
          fontFamily: fontFamily,
          fontSize: 16,
          fontWeight: FontWeight.w600,
        ),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        minimumSize: const Size(48, 52),
        backgroundColor: soft,
        side: BorderSide.none,
        shape: controlShape,
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
        textStyle: TextStyle(
          fontFamily: fontFamily,
          fontSize: 14,
          fontWeight: FontWeight.w600,
        ),
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(
        minimumSize: const Size(48, 48),
        shape: controlShape,
        textStyle: TextStyle(
          fontFamily: fontFamily,
          fontSize: 14,
          fontWeight: FontWeight.w500,
        ),
      ),
    ),
    iconButtonTheme: IconButtonThemeData(
      style: IconButton.styleFrom(minimumSize: const Size(48, 48)),
    ),
    chipTheme: ChipThemeData(
      backgroundColor: panel,
      selectedColor: soft,
      checkmarkColor: ink,
      side: BorderSide(color: line),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      labelStyle: TextStyle(
        fontFamily: fontFamily,
        fontSize: 14,
        fontWeight: FontWeight.w500,
        color: ink,
      ),
      secondaryLabelStyle: TextStyle(
        fontFamily: fontFamily,
        fontSize: 14,
        fontWeight: FontWeight.w600,
        color: ink,
      ),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: soft,
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
      hintStyle: TextStyle(fontFamily: fontFamily, color: muted, fontSize: 15),
      labelStyle: TextStyle(fontFamily: fontFamily, color: muted, fontSize: 14),
      border: inputBorder(Colors.transparent),
      enabledBorder: inputBorder(Colors.transparent),
      focusedBorder: inputBorder(accent, 1.5),
      errorBorder: inputBorder(scheme.error),
      focusedErrorBorder: inputBorder(scheme.error, 1.5),
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: panel,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
    ),
    snackBarTheme: SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      backgroundColor: ink,
      contentTextStyle: TextStyle(
        fontFamily: fontFamily,
        color: inverse,
        fontSize: 14,
        height: 1.5,
      ),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
    ),
    bottomSheetTheme: BottomSheetThemeData(
      backgroundColor: panel,
      showDragHandle: false,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(26)),
      ),
    ),
  );
}

class NoteMark extends StatelessWidget {
  const NoteMark({super.key, this.size = 40});
  final double size;
  @override
  Widget build(BuildContext context) => Semantics(
    label: '念下，语音灵感本',
    image: true,
    child: CustomPaint(
      size: Size.square(size),
      painter: _MarkPainter(Theme.of(context).colorScheme.onSurface),
    ),
  );
}

/// A static illustration, deliberately separate from live microphone levels.
class EmptyNotebookMark extends StatelessWidget {
  const EmptyNotebookMark({super.key, required this.compact});

  final bool compact;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return ExcludeSemantics(
      child: CustomPaint(
        key: const Key('empty-notebook-mark'),
        size: compact ? const Size.square(40) : const Size(160, 96),
        painter: compact
            ? _MarkPainter(colors.primary)
            : _OrbitPainter(
                colors.primary,
                colors.tertiary.withValues(
                  alpha: MediaQuery.highContrastOf(context) ? .68 : .34,
                ),
              ),
      ),
    );
  }
}

class _OrbitPainter extends CustomPainter {
  const _OrbitPainter(this.ink, this.track);
  final Color ink, track;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    canvas.translate(size.width / 2, size.height / 2);
    canvas.save();
    canvas.rotate(-.31);
    final outline = Paint()
      ..color = track
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeWidth = 1.25;
    const orbit = Rect.fromLTRB(-74, -21, 74, 21);
    canvas.drawArc(orbit, -1.10, 2.20, false, outline);
    canvas.drawArc(orbit, 2.04, 2.20, false, outline);
    canvas.drawCircle(const Offset(74, 0), 3.4, Paint()..color = ink);
    canvas.drawCircle(const Offset(-74, 0), 2.3, Paint()..color = ink);
    canvas.restore();
    for (final point in const [Offset(-45, -24), Offset(44, 24)]) {
      canvas.drawLine(point.translate(-3, 0), point.translate(3, 0), outline);
      canvas.drawLine(point.translate(0, -3), point.translate(0, 3), outline);
    }
    canvas.translate(-27, -27);
    _MarkPainter(ink).paint(canvas, const Size.square(54));
    canvas.restore();
  }

  @override
  bool shouldRepaint(_OrbitPainter old) => ink != old.ink || track != old.track;
}

class _MarkPainter extends CustomPainter {
  _MarkPainter(this.color);
  final Color color;
  @override
  void paint(Canvas canvas, Size size) {
    final s = size.width / 48;
    canvas.scale(s);
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.6
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    canvas.drawPath(
      Path()
        ..moveTo(12, 7)
        ..lineTo(31, 7)
        ..lineTo(39, 15)
        ..lineTo(39, 37)
        ..quadraticBezierTo(39, 41, 35, 41)
        ..lineTo(12, 41)
        ..quadraticBezierTo(8, 41, 8, 37)
        ..lineTo(8, 11)
        ..quadraticBezierTo(8, 7, 12, 7),
      paint,
    );
    canvas.drawPath(
      Path()
        ..moveTo(30, 8)
        ..lineTo(30, 16)
        ..lineTo(38, 16),
      paint,
    );
    for (final v in [
      (17.0, 24.0, 30.0),
      (24.0, 20.0, 34.0),
      (31.0, 24.0, 30.0),
    ]) {
      canvas.drawLine(Offset(v.$1, v.$2), Offset(v.$1, v.$3), paint);
    }
  }

  @override
  bool shouldRepaint(covariant _MarkPainter old) => old.color != color;
}

/// The committed preference, independent of effective system brightness.
/// Routes can stay mounted while light -> system leaves ThemeData unchanged.
class ThemePreferenceScope extends InheritedWidget {
  const ThemePreferenceScope({
    super.key,
    required this.mode,
    required this.palette,
    required this.onPalette,
    required super.child,
  });
  final ThemeMode mode;
  final NotebookPalette palette;
  final Future<bool> Function(NotebookPalette) onPalette;
  static ThemePreferenceScope? preferencesOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<ThemePreferenceScope>();
  static ThemeMode? maybeOf(BuildContext context) =>
      preferencesOf(context)?.mode;
  @override
  bool updateShouldNotify(ThemePreferenceScope oldWidget) =>
      mode != oldWidget.mode ||
      palette != oldWidget.palette ||
      onPalette != oldWidget.onPalette;
}
