import 'dart:async';

import 'platform_controls.dart';
import 'recording_signal.dart';

import 'package:flutter/material.dart';

import '../app/notebook.dart';
import '../platform/local_models.dart';
import '../platform/capture_controller.dart';
import '../platform/capture_device_fence.dart';
import 'common.dart';
import 'editor.dart';
import '../app/capture_session_controller.dart';
import 'native_recorder.dart';

enum _RecorderAction { write }

Future<Object?> openRecorder(
  BuildContext context,
  Notebook book,
  LocalModels? models, {
  String? parentId,
  String? parentTitle,
  bool query = false,
  MicrophoneInput? microphone,
  VoidCallback? onSaved,
  CaptureSessionController? captureSession,
  ValueChanged<Route<Object?>>? onOwnedRoute,
}) async {
  captureSession ??= NativeCaptureScope.maybeOf(context);
  if (captureSession != null) {
    if (!identical(captureSession.book, book)) {
      throw const NotebookException('录音资料库与当前页面不一致，请重新打开应用。');
    }
    final result = await openNativeRecorder(
      context,
      captureSession,
      query: query,
      parentId: parentId,
      parentTitle: parentTitle,
      onOwnedRoute: onOwnedRoute,
    );
    if (result is Record) onSaved?.call();
    return result;
  }
  if (book.captureActive && !CaptureDeviceFence.canRetryRelease) return null;
  final result = await showModalBottomSheet<Object?>(
    context: context,
    sheetAnimationStyle: PlatformControls.animationStyle(context),
    isDismissible: false,
    enableDrag: false,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (sheetContext) {
      final route = ModalRoute.of<Object?>(sheetContext);
      if (route != null) onOwnedRoute?.call(route);
      return _Recorder(
        book: book,
        models: models,
        parentId: parentId,
        parentTitle: parentTitle,
        query: query,
        microphone: microphone,
        onOwnedRoute: onOwnedRoute,
      );
    },
  );
  if (result == _RecorderAction.write) {
    if (context.mounted) {
      return await openEditor(
        context,
        book,
        parentId: parentId,
        parentTitle: parentTitle,
        onSaved: onSaved,
      );
    }
    return null;
  }
  if (result is Record) onSaved?.call();
  return result;
}

class _Recorder extends StatefulWidget {
  const _Recorder({
    required this.book,
    this.models,
    this.parentId,
    this.parentTitle,
    this.query = false,
    this.microphone,
    this.onOwnedRoute,
  });
  final Notebook book;
  final LocalModels? models;
  final String? parentId;
  final String? parentTitle;
  final bool query;
  final MicrophoneInput? microphone;
  final ValueChanged<Route<Object?>>? onOwnedRoute;
  @override
  State<_Recorder> createState() => _RecorderState();
}

class _RecorderState extends State<_Recorder> {
  late final capture = CaptureController(
    widget.book,
    models: widget.models,
    parentId: widget.parentId,
    query: widget.query,
    microphone: widget.microphone,
  );
  bool closed = false;
  bool compact = false;
  bool confirming = false;
  bool parentMissing = false, checkingParent = false;
  ModalRoute<bool>? confirmationRoute;
  void trackConfirmation(ModalRoute<bool> route) {
    confirmationRoute = route;
    widget.onOwnedRoute?.call(route);
  }

  @override
  void initState() {
    super.initState();
    capture.addListener(update);
    capture.start();
  }

  void update() {
    if (!mounted || closed) {
      return;
    }
    if (capture.state == 'done' || capture.state == 'cancelled') {
      closeRecorder(capture.queryText ?? capture.saved);
      return;
    }
    setState(() {});
    if (capture.state == 'failed' &&
        widget.parentId != null &&
        !checkingParent) {
      checkingParent = true;
      widget.book
          .get(widget.parentId!)
          .then(
            (parent) {
              checkingParent = false;
              if (mounted && capture.state == 'failed') {
                setState(() => parentMissing = parent == null);
              }
            },
            onError: (Object _, StackTrace _) {
              checkingParent = false;
            },
          );
    }
  }

  void closeRecorder(Object? result) {
    if (!mounted || closed) return;
    closed = true;
    final navigator = Navigator.of(context);
    final confirmation = confirmationRoute;
    confirmationRoute = null;
    if (confirmation?.isActive ?? false) {
      navigator.removeRoute<bool>(confirmation!, false);
    }
    final route = ModalRoute.of<Object?>(context);
    completeOwnedRoute<Object?>(navigator, route, result);
  }

  @override
  void dispose() {
    capture.removeListener(update);
    if (widget.query) {
      final ending = capture.state == 'saving'
          ? capture.finish()
          : capture.discard();
      unawaited(ending.catchError((Object _) {}));
    }
    // The terminal operation was accepted above. Detach input immediately;
    // the controller retains the device fence until its real acknowledgement.
    capture.dispose();
    super.dispose();
  }

  Future<void> cancel() async {
    if (confirming ||
        capture.state == 'saving' ||
        capture.state == 'discarding') {
      return;
    }
    confirming = true;
    try {
      if ((capture.state == 'recording' || capture.draft != null) &&
          !await confirm(
            context,
            widget.query ? '取消本次查询？' : '丢弃这段录音？',
            widget.query ? '临时查询音频将删除，不会成为记录。' : '尚未保存的音频将删除。',
            action: '确认丢弃',
            onRoute: trackConfirmation,
          )) {
        return;
      }
      if (mounted && !closed) await capture.discard();
    } finally {
      confirming = false;
    }
  }

  Future<void> standalone() async {
    if (confirming || !parentMissing || capture.state != 'failed') return;
    confirming = true;
    try {
      final accepted = await confirm(
        context,
        '保存为独立记录？',
        '原记录已不存在。本段音频将作为新的独立记录保留。',
        action: '保存为独立记录',
        onRoute: trackConfirmation,
      );
      if (accepted && mounted) await capture.retry(standalone: true);
    } finally {
      confirming = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final status = switch (capture.state) {
      'recording' => '正在录音',
      'paused' => '已暂停',
      'pausing' => '正在暂停…',
      'resuming' => '正在重新打开麦克风…',
      'discarding' => '正在丢弃…',
      'saving' => widget.query ? '正在本地识别查询' : '正在保存音频',
      'failed' when widget.query => '查询未完成',
      'failed' when capture.canOpenSettings => '未开始录音',
      'failed' => '录音未保存',
      _ => '正在准备麦克风',
    };
    return PopScope(
      canPop: closed,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) {
          closed = true;
          if (widget.query) capture.discard();
          return;
        }
        if (!didPop) {
          if (capture.hasTake || capture.state == 'saving') {
            notice(context, '请先停止保存或选择丢弃。');
          } else {
            cancel();
          }
        }
      },
      child: SafeArea(
        child: SingleChildScrollView(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(24, 16, 24, 20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (widget.parentId != null)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 12),
                    child: Text(
                      '追加到：${widget.parentTitle ?? '所属原记录'}',
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ),
                GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onVerticalDragEnd: (details) {
                    final speed = details.primaryVelocity ?? 0;
                    if (speed.abs() > 100) setState(() => compact = speed > 0);
                  },
                  child: Row(
                    children: [
                      if (capture.hasTake)
                        IconButton(
                          tooltip: compact ? '展开录音面板' : '收起录音面板',
                          onPressed: () => setState(() => compact = !compact),
                          icon: Icon(
                            compact
                                ? Icons.expand_less_rounded
                                : Icons.expand_more_rounded,
                          ),
                        ),
                      Expanded(
                        child: Semantics(
                          liveRegion: true,
                          child: Text(
                            widget.query && capture.state == 'recording'
                                ? '说出要找的内容'
                                : status,
                            style: Theme.of(context).textTheme.titleLarge,
                          ),
                        ),
                      ),
                      if (capture.hasTake)
                        Tooltip(
                          message: '丢弃并关闭',
                          child: TextButton(
                            onPressed: cancel,
                            child: Text(widget.query ? '取消查找' : '取消录音'),
                          ),
                        )
                      else
                        IconButton(
                          onPressed:
                              capture.state == 'saving' ||
                                  capture.state == 'discarding'
                              ? null
                              : cancel,
                          tooltip: '丢弃并关闭',
                          icon: const Icon(Icons.close_rounded),
                        ),
                    ],
                  ),
                ),
                const SizedBox(height: 10),
                if (capture.hasTake) ...[
                  Semantics(
                    label: '录音时长 ${durationText(capture.elapsed)}',
                    excludeSemantics: true,
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Text(
                        durationText(capture.elapsed),
                        style: Theme.of(context).textTheme.headlineMedium!
                            .copyWith(
                              fontSize: compact ? 34 : 54,
                              fontWeight: FontWeight.w400,
                              letterSpacing: -1,
                              fontFeatures: [FontFeature.tabularFigures()],
                            ),
                      ),
                    ),
                  ),
                  if (!compact) const SizedBox(height: 12),
                  RecordingSignal(
                    level: capture.amplitude,
                    sequence: capture.levelSequence,
                    height: compact ? 40 : 108,
                    paused: capture.state != 'recording',
                  ),
                  const SizedBox(height: 14),
                  CaptureLimitHint(elapsedMs: capture.elapsed, recording: true),
                ],
                if (widget.query || capture.state != 'failed')
                  Text(
                    widget.query ? '仅用于这次查找，不会成为记录' : '最长 2 分钟，到时自动停止保存',
                    textAlign: TextAlign.center,
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                if (widget.query && !compact)
                  Text(
                    '结束后删除查询音频',
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                if (capture.error != null) ...[
                  const SizedBox(height: 16),
                  Semantics(
                    liveRegion: true,
                    child: Text(
                      parentMissing
                          ? capture.draft == null
                                ? '原记录已删除，本次尚未开始录音。'
                                : '原记录已删除，本次录音尚未保存。'
                          : capture.error!,
                      textAlign: TextAlign.center,
                    ),
                  ),
                ],
                SizedBox(height: compact ? 10 : 24),
                if (capture.hasTake)
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      if (capture.canPause)
                        Flexible(
                          child: TextButton(
                            onPressed: capture.paused
                                ? capture.resume
                                : capture.state == 'recording'
                                ? capture.pause
                                : null,
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Container(
                                  width: 60,
                                  height: 60,
                                  decoration: BoxDecoration(
                                    shape: BoxShape.circle,
                                    color: Theme.of(context)
                                        .colorScheme
                                        .surfaceContainerHigh,
                                  ),
                                  child: Icon(
                                    capture.paused
                                        ? Icons.mic_rounded
                                        : Icons.pause_rounded,
                                    size: 32,
                                  ),
                                ),
                                const SizedBox(height: 8),
                                Text(
                                  capture.paused ? '继续录音' : '暂停录音',
                                  textAlign: TextAlign.center,
                                ),
                              ],
                            ),
                          ),
                        ),
                      if (capture.canPause) const SizedBox(width: 22),
                      Flexible(
                        child: TextButton(
                          onPressed: capture.finish,
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const RecordingKey(stop: true),
                              const SizedBox(height: 8),
                              Text(
                                widget.query ? '停止并查看文字' : '停止并保存',
                                textAlign: TextAlign.center,
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                if (capture.state == 'failed')
                  Wrap(
                    spacing: 12,
                    runSpacing: 12,
                    alignment: WrapAlignment.center,
                    children: [
                      if (parentMissing &&
                          capture.draft != null &&
                          !widget.query)
                        OutlinedButton(
                          onPressed: standalone,
                          child: const Text('保存为独立记录'),
                        ),
                      if (!widget.query && capture.draft == null)
                        FilledButton.icon(
                          onPressed: () {
                            closeRecorder(_RecorderAction.write);
                          },
                          icon: const Icon(Icons.edit_outlined),
                          label: Text(widget.parentId == null ? '写文字' : '追加文字'),
                        ),
                      if (capture.canOpenSettings && !parentMissing)
                        MicrophoneSettingsButton(
                          onOpened: () => closeRecorder(null),
                        ),
                      if (capture.draft != null && !widget.query)
                        FilledButton(
                          onPressed: capture.retry,
                          child: const Text('重试保存'),
                        ),
                      OutlinedButton(
                        onPressed: cancel,
                        child: Text(capture.draft == null ? '关闭' : '丢弃片段'),
                      ),
                    ],
                  ),
                if (capture.state == 'saving' ||
                    capture.state == 'starting' ||
                    capture.state == 'discarding')
                  const Padding(
                    padding: EdgeInsets.all(12),
                    child: CircularProgressIndicator(),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
