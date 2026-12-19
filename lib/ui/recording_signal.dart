import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'platform_controls.dart';

/// The circle is a record action. The square is the corresponding stop action.
class RecordingKey extends StatelessWidget {
  const RecordingKey({super.key, this.stop = false, this.enabled = true});

  final bool stop, enabled;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final color = !enabled
        ? scheme.outline
        : scheme.brightness == Brightness.light
        ? const Color(0xffc9273d)
        : const Color(0xffff6976);
    return SizedBox.square(
      dimension: 60,
      child: DecoratedBox(
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          border: Border.all(color: color, width: 2),
        ),
        child: Center(
          child: Container(
            width: stop ? 24 : 48,
            height: stop ? 24 : 48,
            decoration: BoxDecoration(
              color: color,
              borderRadius: BorderRadius.circular(stop ? 6 : 24),
            ),
          ),
        ),
      ),
    );
  }
}

/// Only real microphone reports advance the trace. The controller's elapsed
/// timer, widget rebuilds and route transitions never synthesize a sample.
class RecordingSignal extends StatefulWidget {
  const RecordingSignal({
    super.key,
    required this.level,
    required this.sequence,
    this.height = 106,
    this.paused = false,
  });

  final double level, height;
  final int sequence;
  final bool paused;

  @override
  State<RecordingSignal> createState() => _RecordingSignalState();
}

class _RecordingSignalState extends State<RecordingSignal> {
  final samples = <double>[];

  @override
  void initState() {
    super.initState();
    sample();
  }

  void sample() {
    if (widget.paused || widget.sequence <= 0 || !widget.level.isFinite) return;
    if (samples.length == 96) samples.removeAt(0);
    samples.add(widget.level.clamp(0, 1));
  }

  @override
  void didUpdateWidget(RecordingSignal oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.sequence == widget.sequence) return;
    if (widget.sequence < oldWidget.sequence) samples.clear();
    sample();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final level = widget.paused || !widget.level.isFinite
        ? 0.0
        : widget.level.clamp(0.0, 1.0);
    return Semantics(
      label: widget.paused ? '录音已暂停' : '实时麦克风音量',
      value: widget.paused ? null : '${(level * 100).round()}%',
      excludeSemantics: true,
      child: SizedBox(
        width: double.infinity,
        height: widget.height,
        child: PlatformControls.reduceMotion(context)
            ? Center(
                child: LinearProgressIndicator(
                  value: level,
                  minHeight: 5,
                  borderRadius: BorderRadius.circular(3),
                ),
              )
            : RepaintBoundary(
                child: CustomPaint(
                  painter: _SignalPainter(
                    samples,
                    widget.sequence,
                    widget.paused ? scheme.onSurfaceVariant : scheme.primary,
                    scheme.outlineVariant,
                  ),
                ),
              ),
      ),
    );
  }
}

class _SignalPainter extends CustomPainter {
  const _SignalPainter(this.samples, this.sequence, this.ink, this.line);

  final List<double> samples;
  final int sequence;
  final Color ink, line;

  @override
  void paint(Canvas canvas, Size size) {
    final y = size.height / 2;
    final cursor = size.width * .82;
    final paint = Paint()
      ..color = line
      ..strokeWidth = 1;
    canvas.drawLine(Offset(0, y), Offset(size.width, y), paint);
    for (var i = 0; i <= 40; i++) {
      final x = i * size.width / 40;
      final h = i % 5 == 0 ? 6.0 : 2.0;
      canvas.drawLine(
        Offset(x, size.height),
        Offset(x, size.height - h),
        paint,
      );
    }
    paint
      ..color = ink
      ..strokeWidth = 1.5;
    canvas.drawLine(Offset(cursor, 4), Offset(cursor, size.height - 3), paint);
    canvas.drawCircle(Offset(cursor, 4), 3, paint);
    paint
      ..strokeWidth = 3
      ..strokeCap = StrokeCap.round;
    for (int i = 0; i < samples.length; i++) {
      final x = cursor - (i + 1) * 5;
      if (x < 1.5) break;
      final amplitude = samples[samples.length - 1 - i];
      if (amplitude <= 0) continue;
      final h = math.max(1.0, (y - 10) * amplitude);
      canvas.drawLine(Offset(x, y - h), Offset(x, y + h), paint);
    }
  }

  @override
  bool shouldRepaint(_SignalPainter oldDelegate) =>
      sequence != oldDelegate.sequence ||
      ink != oldDelegate.ink ||
      line != oldDelegate.line;
}
