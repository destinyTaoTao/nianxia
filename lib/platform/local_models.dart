import 'dart:async';
import 'dart:collection';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:sherpa_onnx/sherpa_onnx.dart' as sherpa;
import 'package:flutter/foundation.dart' show ChangeNotifier;

import '../app/inference_runtime.dart';
import '../domain/ports.dart';
import '../domain/record.dart';
import '../domain/search_page.dart';
import '../data/model_store.dart';
import '../data/pcm_wave.dart';
import 'semantic_model.dart';

export 'semantic_model.dart' show BertTokenizer;

class _Work {
  _Work(this.action, this.done);
  final Future<dynamic> Function() action;
  final Completer<dynamic> done;
}

class InferenceQueue {
  static const _maxPending = 64;
  final Queue<_Work> _foreground = Queue(), _background = Queue();
  bool _running = false;
  bool _paused = false;
  bool _closed = false;
  _Work? _active;
  Completer<void>? _closedIdle;
  Future<void> close() {
    dispose();
    if (!_running) return Future.value();
    return (_closedIdle ??= Completer<void>()).future;
  }

  set paused(bool value) {
    if (_closed) return;
    _paused = value;
    if (!value) {
      _drain();
    }
  }

  Future<T> run<T>(
    Future<T> Function() action, {
    bool foreground = true,
    SearchCancellation? cancellation,
  }) {
    if (cancellation?.requested == true) {
      return Future.error(SearchCancellation.error);
    }
    if (_closed || _foreground.length + _background.length >= _maxPending) {
      return Future.error(
        NotebookException(_closed ? '推理已关闭。' : '推理任务已排满，请稍后重试。'),
      );
    }
    final c = Completer<dynamic>();
    final pending = foreground ? _foreground : _background;
    final work = _Work(action, c);
    pending.add(work);
    final result = c.future.then((v) => v as T);
    final detach = cancellation?.listen(() {
      pending.remove(work);
      if (!c.isCompleted) c.completeError(SearchCancellation.error);
    });
    _drain();
    return detach == null ? result : result.whenComplete(detach);
  }

  Future<void> _drain() async {
    if (_closed || _running || _paused) {
      return;
    }
    _running = true;
    try {
      while (!_closed &&
          !_paused &&
          (_foreground.isNotEmpty || _background.isNotEmpty)) {
        final work = (_foreground.isNotEmpty ? _foreground : _background)
            .removeFirst();
        _active = work;
        try {
          final result = await work.action();
          if (!work.done.isCompleted) work.done.complete(result);
        } catch (e, st) {
          if (!work.done.isCompleted) work.done.completeError(e, st);
        } finally {
          _active = null;
        }
      }
    } finally {
      _running = false;
      if (_closedIdle != null && !_closedIdle!.isCompleted) {
        _closedIdle!.complete();
      }
    }
  }

  /// Native work already executing releases its resources in its own finally;
  /// queued work is never started, and no result is delivered after closing.
  void dispose() {
    if (_closed) return;
    _closed = true;
    for (final work in [?_active, ..._foreground, ..._background]) {
      if (!work.done.isCompleted) {
        work.done.completeError(const NotebookException('推理已关闭。'));
      }
    }
    _foreground.clear();
    _background.clear();
  }
}

class LocalModels extends ChangeNotifier
    implements
        InferenceRuntime,
        CancellableQueryEmbedder,
        UnpromptedQueryEmbedder {
  LocalModels(this.store) {
    store.addListener(notifyListeners);
  }
  final ModelStore store;
  final queue = InferenceQueue();
  final _semantic = SemanticModel();
  bool _foreground = true;
  @override
  String? get speechModelVersion {
    final models = store.models.where((m) => m.id == 'sensevoice');
    return models.isEmpty ? null : models.first.version;
  }

  @override
  void setCaptureActive(bool active) => queue.paused = active;
  @override
  Future<void> close() {
    dispose();
    return _closing!;
  }

  Future<void> trimMemory() => _semantic.trim();

  void setAppForeground(bool foreground) {
    if (foreground == _foreground) return;
    _foreground = foreground;
    if (!foreground) unawaited(trimMemory());
  }

  static const queryInstruction = SemanticModel.queryInstruction;
  @override
  String? get searchModelVersion {
    final models = store.models.where((m) => m.id == 'bge');
    return models.isEmpty
        ? null
        : '${models.first.version}:bert-cls-l2-w480-o32-v1';
  }

  @override
  Future<bool> ready(InferenceCapability capability) => store.ready(
    capability == InferenceCapability.speech ? 'sensevoice' : 'bge',
  );
  @override
  Future<String> transcribe(String path, {bool foreground = true}) =>
      transcribeFile(path, foreground: foreground);
  Future<String> transcribeFile(String path, {bool foreground = true}) =>
      queue.run(() async {
        final ready = await store.ready('sensevoice');
        _requireOpen();
        if (!ready) {
          throw const NotebookException('请先在设置下载语音模型。');
        }
        final model = store.file('sensevoice', 'model.int8.onnx');
        final tokens = store.file('sensevoice', 'tokens.txt');
        await trimMemory();
        _requireOpen();
        return _recognizeOffThread(path, model, tokens);
      }, foreground: foreground);
  @override
  Future<List<double>> embed(String text, {required bool query}) =>
      _embed(text, query: query);

  @override
  Future<List<double>> embedQuery(
    String text, {
    required SearchCancellation cancellation,
  }) => _embed(text, query: true, cancellation: cancellation);

  @override
  Future<List<double>> embedUnpromptedQuery(
    String text, {
    SearchCancellation? cancellation,
  }) =>
      _embed(text, query: false, foreground: true, cancellation: cancellation);

  Future<List<double>> _embed(
    String text, {
    required bool query,
    bool? foreground,
    SearchCancellation? cancellation,
  }) => queue.run(
    () async {
      final ready = await store.ready('bge');
      cancellation?.throwIfRequested();
      _requireOpen();
      if (!ready) {
        throw const NotebookException('语义模型未就绪，仍可使用关键词查找。');
      }
      final spec = store.spec('bge');
      final files = (
        model: store.file('bge', 'model.int8.onnx'),
        vocabulary: store.file('bge', 'vocab.txt'),
        generation: spec.files.map((file) => file.sha256).join(':'),
      );
      return _semantic.embed(files, text, query, retain: _foreground);
    },
    foreground: foreground ?? query,
    cancellation: cancellation,
  );

  bool _disposed = false;
  Future<void>? _closing;

  void _requireOpen() {
    if (_disposed) throw const NotebookException('推理已关闭。');
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    store.removeListener(notifyListeners);
    queue.dispose();
    store.dispose();
    _closing = Future.wait([
      queue.close().whenComplete(_semantic.close),
      store.close(),
    ]);
    unawaited(_closing!.catchError((Object _) {}));
    super.dispose();
  }
}

String recognizeWave(String path, String model, String tokens) {
  final Float32List samples;
  try {
    samples = readSpeechSamples(File(path));
  } catch (error) {
    if (error is! NotebookException && error is! FileSystemException) rethrow;
    throw const NotebookException('音频为空、损坏或超过两分钟。');
  }
  var energy = 0.0;
  for (final s in samples) {
    energy += s * s;
  }
  if (math.sqrt(energy / samples.length) < 0.001) {
    throw const NotebookException('未检测到有效语音，请检查录音内容后重试。');
  }
  sherpa.initBindings();
  final recognizer = sherpa.OfflineRecognizer(
    sherpa.OfflineRecognizerConfig(
      model: sherpa.OfflineModelConfig(
        tokens: tokens,
        numThreads: 1,
        debug: false,
        provider: 'cpu',
        senseVoice: sherpa.OfflineSenseVoiceModelConfig(
          model: model,
          language: 'auto',
          useInverseTextNormalization: true,
        ),
      ),
    ),
  );
  try {
    final stream = recognizer.createStream();
    try {
      stream.acceptWaveform(samples: samples, sampleRate: pcmSampleRate);
      recognizer.decode(stream);
      return recognizer
          .getResult(stream)
          .text
          .replaceAll(RegExp(r'<\|[^>]*\|>'), '')
          .trim();
    } finally {
      stream.free();
    }
  } finally {
    recognizer.free();
  }
}

Future<String> _recognizeOffThread(String path, String model, String tokens) =>
    Isolate.run(() => recognizeWave(path, model, tokens));
