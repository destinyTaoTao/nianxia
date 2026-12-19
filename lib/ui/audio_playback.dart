import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';

import '../app/notebook.dart';
import '../platform/playback_coordinator.dart';
import 'common.dart';

/// A timeline row stays compact until its own button is pressed. Only the
/// expanded owner (or an open detail page) reads the file for its waveform.
class AudioPlayback extends StatefulWidget {
  const AudioPlayback({
    super.key,
    required this.book,
    required this.path,
    required this.duration,
    this.inlineId,
  });

  final Notebook book;
  final String path;
  final int duration;
  final String? inlineId;

  @override
  State<AudioPlayback> createState() => _AudioPlaybackState();
}

class _AudioPlaybackState extends State<AudioPlayback> {
  final owner = Object();
  late final _inlineKey = GlobalObjectKey(owner);
  late PlaybackCoordinator playback;
  bool expanded = false, blocked = false;
  int? cue;
  Key _waveKey = UniqueKey();

  @override
  void initState() {
    super.initState();
    connect();
  }

  void connect() {
    playback = PlaybackCoordinator.retain(widget.book);
    blocked = playback.blocked;
    playback.addListener(update);
  }

  void update() {
    final active = playback.owns(owner);
    // Audio position reports should not repaint every row in the timeline.
    if (widget.inlineId != null &&
        !active &&
        !expanded &&
        blocked == playback.blocked) {
      return;
    }
    if (active && !expanded) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !playback.owns(owner)) return;
        // Keep the transport within reach after a row grows near the dock, or
        // the control was focused with its waveform above the viewport.
        Scrollable.ensureVisible(
          context,
          alignmentPolicy: widget.inlineId == null
              ? ScrollPositionAlignmentPolicy.keepVisibleAtStart
              : ScrollPositionAlignmentPolicy.keepVisibleAtEnd,
        );
      });
    }
    setState(() {
      expanded = active;
      blocked = playback.blocked;
      if (!active) cue = null;
    });
  }

  void stop() {
    cue = null;
    unawaited(playback.stop(owner: owner).catchError((Object _) {}));
  }

  void disconnect() {
    playback.removeListener(update);
    stop();
    unawaited(playback.release().catchError((Object _) {}));
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!(ModalRoute.of(context)?.isCurrent ?? true)) stop();
  }

  @override
  void didUpdateWidget(AudioPlayback oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.path != widget.path || oldWidget.book != widget.book) {
      _waveKey = UniqueKey();
    }
    if (oldWidget.book != widget.book) {
      disconnect();
      expanded = false;
      connect();
    } else if (oldWidget.path != widget.path ||
        oldWidget.inlineId != widget.inlineId) {
      stop();
    }
  }

  @override
  void dispose() {
    disconnect();
    super.dispose();
  }

  void toggle() {
    if (!(ModalRoute.of(context)?.isCurrent ?? true) || playback.blocked) {
      return;
    }
    final start = cue;
    cue = null;
    unawaited(
      playback.toggle(
        owner,
        widget.path,
        recordId: widget.inlineId,
        startAt: start == null ? null : Duration(milliseconds: start),
      ),
    );
  }

  // Only the user's explicit accessibility action replaces its own focused
  // button. Stopping for navigation, capture or another row must not refocus.
  void _collapseFromSemantics() {
    final row = widget.inlineId;
    stop();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted ||
          expanded ||
          widget.inlineId != row ||
          !(ModalRoute.of(context)?.isCurrent ?? true)) {
        return;
      }
      _inlineKey.currentContext?.findRenderObject()?.sendSemanticsEvent(
        const FocusSemanticEvent(),
      );
    });
  }

  // Keep one semantic node as the duration chip moves into the transport.
  // Replacing it sends TalkBack back to the top of the timeline.
  Widget _inlineControl({
    required String label,
    required bool enabled,
    required Widget child,
  }) => Semantics(
    key: _inlineKey,
    container: true,
    button: true,
    enabled: enabled,
    label: label,
    onTap: enabled ? toggle : null,
    excludeSemantics: true,
    child: child,
  );

  @override
  Widget build(BuildContext context) {
    final current = playback.owns(owner);
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final inline = widget.inlineId != null;
    if (inline && !current) {
      return _inlineControl(
        label: '回听这条录音，${spokenDuration(widget.duration)}',
        enabled: !playback.blocked,
        child: Tooltip(
          message: '回听这条录音',
          child: TextButton.icon(
            key: ValueKey('timeline-play-${widget.inlineId}'),
            style: TextButton.styleFrom(
              minimumSize: const Size(48, 36),
              padding: const EdgeInsets.symmetric(horizontal: 12),
              backgroundColor: colors.surfaceContainerHighest,
            ),
            onPressed: playback.blocked ? null : toggle,
            icon: const Icon(Icons.play_arrow_rounded, size: 21),
            label: Text(
              durationText(widget.duration),
              style: const TextStyle(
                fontFeatures: [FontFeature.tabularFigures()],
              ),
            ),
          ),
        ),
      );
    }
    final playing = current && playback.playing;
    final busy = current && playback.busy;
    final loaded = current && playback.loadedPath == widget.path;
    final duration = math.max(1, widget.duration);
    final position = (loaded ? playback.position.inMilliseconds : cue ?? 0)
        .clamp(0, duration);
    final enabled = !playback.blocked && !busy;
    void move(int ms) {
      final next = ms.clamp(0, duration);
      if (loaded) {
        unawaited(playback.seek(owner, Duration(milliseconds: next)));
      } else {
        setState(() => cue = next);
      }
    }

    final playLabel = playing ? '暂停原音频' : '播放原音频';
    final playButton = IconButton.filled(
      constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
      onPressed: enabled ? toggle : null,
      tooltip: playLabel,
      icon: Icon(
        playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
        size: 30,
        color: enabled ? colors.onPrimary : null,
      ),
    );
    return PopScope(
      canPop: !inline,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop || inline) stop();
      },
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.fromLTRB(14, 10, 14, 12),
        decoration: BoxDecoration(
          color: colors.surfaceContainerHighest,
          borderRadius: BorderRadius.circular(20),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                Expanded(
                  child: LayoutBuilder(
                    builder: (context, space) {
                      final style = theme.textTheme.bodyMedium;
                      final em = MediaQuery.textScalerOf(context)
                          .scale(style?.fontSize ?? 16);
                      return Text(
                        space.maxWidth < 4 * em + 4 ? '原音' : '原始音频',
                        semanticsLabel: '原始音频',
                        style: style,
                      );
                    },
                  ),
                ),
                _SpeedButton(
                  speed: playback.speed,
                  next: playback.nextSpeed,
                  onPressed: enabled && !playback.changingSpeed
                      ? () => unawaited(playback.cycleSpeed(owner))
                      : null,
                ),
                if (inline)
                  Semantics(
                    container: true,
                    button: true,
                    label: '收起回放',
                    excludeSemantics: true,
                    onTap: _collapseFromSemantics,
                    child: IconButton(
                      tooltip: '收起回放',
                      onPressed: stop,
                      icon: const Icon(Icons.keyboard_arrow_up_rounded),
                    ),
                  ),
              ],
            ),
            _WaveSlider(
              key: _waveKey,
              path: widget.path,
              duration: duration,
              position: position,
              onChanged: enabled ? move : null,
            ),
            if (busy) const LinearProgressIndicator(minHeight: 2),
            const SizedBox(height: 4),
            Wrap(
              alignment: WrapAlignment.center,
              spacing: 12,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                _SkipButton(
                  forward: false,
                  onPressed: enabled ? () => move(position - 15000) : null,
                ),
                if (inline)
                  _inlineControl(
                    label: playLabel,
                    enabled: enabled,
                    child: playButton,
                  )
                else
                  playButton,
                _SkipButton(
                  forward: true,
                  onPressed: enabled ? () => move(position + 15000) : null,
                ),
              ],
            ),
            if (current && (playback.error ?? playback.speedError) != null)
              Semantics(
                liveRegion: true,
                child: Text(
                  playback.error ?? playback.speedError!,
                  style: theme.textTheme.bodySmall,
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _SpeedButton extends StatelessWidget {
  const _SpeedButton({
    required this.speed,
    required this.next,
    required this.onPressed,
  });
  final double speed, next;
  final VoidCallback? onPressed;

  String format(double value) =>
      value == value.truncate() ? value.toInt().toString() : value.toString();

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Tooltip(
      message: '切换回放速度',
      excludeFromSemantics: true,
      child: TextButton(
        style: TextButton.styleFrom(
          minimumSize: const Size(52, 48),
          padding: const EdgeInsets.symmetric(horizontal: 6),
        ),
        onPressed: onPressed,
        child: Semantics(
          label: '回放速度',
          value: '${format(speed)} 倍',
          hint: '切换到 ${format(next)} 倍',
          excludeSemantics: true,
          child: Container(
            constraints: const BoxConstraints(minWidth: 44, maxWidth: 64),
            padding: const EdgeInsets.symmetric(vertical: 5, horizontal: 6),
            decoration: ShapeDecoration(
              shape: const StadiumBorder(),
              color: colors.primary.withValues(alpha: speed == 1 ? .07 : .14),
            ),
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(
                '${format(speed)}×',
                style: const TextStyle(
                  fontWeight: FontWeight.w600,
                  fontFeatures: [FontFeature.tabularFigures()],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _SkipButton extends StatelessWidget {
  const _SkipButton({required this.forward, required this.onPressed});
  final bool forward;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) => IconButton(
    tooltip: forward ? '前进 15 秒' : '后退 15 秒',
    onPressed: onPressed,
    constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
    icon: ExcludeSemantics(
      child: Stack(
        alignment: Alignment.center,
        children: [
          Transform.flip(
            flipX: forward,
            child: const Icon(Icons.replay_rounded, size: 32),
          ),
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(
              '15',
              textScaler: TextScaler.noScaling,
              style: TextStyle(
                color: onPressed == null
                    ? Theme.of(context).disabledColor
                    : Theme.of(context).colorScheme.onSurface,
                fontSize: 10,
                height: 1,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        ],
      ),
    ),
  );
}

class _WaveSlider extends StatefulWidget {
  const _WaveSlider({
    super.key,
    required this.path,
    required this.duration,
    required this.position,
    required this.onChanged,
  });

  final String path;
  final int duration, position;
  final ValueChanged<int>? onChanged;

  @override
  State<_WaveSlider> createState() => _WaveSliderState();
}

class _WaveSliderState extends State<_WaveSlider> {
  late final waveform = playbackPeaks(widget.path);
  double? drag;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final value = drag ?? widget.position.toDouble();
    final timeStyle = Theme.of(context).textTheme.bodySmall
        ?.copyWith(fontFeatures: const [FontFeature.tabularFigures()]);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        FutureBuilder<List<double>?>(
          future: waveform,
          builder: (context, result) {
            final peaks = result.data;
            return SizedBox(
              height: 54,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  if (peaks != null)
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 6),
                      child: CustomPaint(
                        key: const Key('audio-waveform'),
                        painter: _WavePainter(
                          peaks,
                          value / widget.duration,
                          colors.tertiary,
                          colors.primary,
                          colors.onSurfaceVariant,
                        ),
                      ),
                    ),
                  SliderTheme(
                    data: SliderTheme.of(context).copyWith(
                      showValueIndicator: ShowValueIndicator.never,
                      trackHeight: peaks == null ? 3 : 0,
                      thumbShape: const RoundSliderThumbShape(
                        enabledThumbRadius: 5,
                      ),
                      thumbColor: colors.primary,
                    ),
                    child: Slider(
                      label: '回放位置',
                      padding: const EdgeInsets.symmetric(horizontal: 6),
                      semanticFormatterCallback: (v) =>
                          '${spokenDuration(v.round())}，共 ${spokenDuration(widget.duration)}',
                      value: value,
                      max: widget.duration.toDouble(),
                      onChangeStart: (v) => setState(() => drag = v),
                      onChanged: widget.onChanged == null
                          ? null
                          : (v) {
                              if (drag != null) {
                                setState(() => drag = v);
                              } else {
                                widget.onChanged!(v.round());
                              }
                            },
                      onChangeEnd: (v) {
                        setState(() => drag = null);
                        widget.onChanged?.call(v.round());
                      },
                    ),
                  ),
                ],
              ),
            );
          },
        ),
        ExcludeSemantics(
          child: Wrap(
            alignment: WrapAlignment.spaceBetween,
            spacing: 6,
            children: [
              Text(durationText(value.round()), style: timeStyle),
              Text(durationText(widget.duration), style: timeStyle),
            ],
          ),
        ),
      ],
    );
  }
}

class _WavePainter extends CustomPainter {
  const _WavePainter(
    this.peaks,
    this.fraction,
    this.start,
    this.active,
    this.inactive,
  );

  final List<double> peaks;
  final double fraction;
  final Color start, active, inactive;

  @override
  void paint(Canvas canvas, Size size) {
    final center = size.height / 2;
    final cursor = fraction * size.width;
    final paint = Paint()
      ..color = inactive.withValues(alpha: .35)
      ..strokeWidth = 1;
    canvas.drawLine(Offset(0, center), Offset(size.width, center), paint);
    final count = math.min(peaks.length, math.max(1, size.width ~/ 3.5));
    paint
      ..strokeCap = StrokeCap.round
      ..strokeWidth = 2.2;
    final played = Paint()
      ..color = active
      ..strokeCap = paint.strokeCap
      ..strokeWidth = paint.strokeWidth;
    if (start != active && cursor > 0) {
      played.shader = LinearGradient(colors: [start, active])
          .createShader(Rect.fromLTWH(0, 0, cursor, size.height));
    }
    paint.color = inactive.withValues(alpha: .65);
    for (var i = 0; i < count; i++) {
      final end = (i + 1) * peaks.length ~/ count;
      var peak = 0.0;
      for (var j = i * peaks.length ~/ count; j < end; j++) {
        peak = math.max(peak, peaks[j]);
      }
      if (peak <= 0) continue;
      final x = (i + .5) * size.width / count;
      final height = math.sqrt(peak) * (center - 5);
      canvas.drawLine(
        Offset(x, center - height),
        Offset(x, center + height),
        x <= cursor ? played : paint,
      );
    }
    paint
      ..color = active
      ..strokeWidth = 1.5;
    canvas.drawLine(Offset(cursor, 3), Offset(cursor, size.height - 3), paint);
  }

  @override
  bool shouldRepaint(_WavePainter oldDelegate) =>
      oldDelegate.peaks != peaks ||
      oldDelegate.fraction != fraction ||
      oldDelegate.start != start ||
      oldDelegate.active != active ||
      oldDelegate.inactive != inactive;
}
