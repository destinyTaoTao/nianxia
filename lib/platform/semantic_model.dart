import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:onnxruntime/onnxruntime.dart' as ort;

import '../domain/record.dart';
import 'bge_onnx_session.dart';

typedef SemanticFiles = ({String model, String vocabulary, String generation});
typedef _Embed = ({SemanticFiles files, String text, bool query, bool retain});
typedef _Command = ({int id, _Embed? embed});
typedef _Response = ({
  int id,
  List<double>? vector,
  Object? error,
  StackTrace? stack,
});

/// Owns the BGE worker. Native resources stay in that isolate and expire
/// independently of the caller, so a warm session cannot keep a notebook open.
class SemanticModel {
  static const queryInstruction = '为这个句子生成表示以用于检索相关文章：';
  static const _idleLifetime = Duration(seconds: 12);
  static const _maxRetainedQueryUnits = 10000;
  _SemanticProcess? _worker;
  Future<void>? _closing;

  Future<List<double>> embed(
    SemanticFiles files,
    String text,
    bool query, {
    bool retain = true,
  }) async {
    if (_closing != null) throw const NotebookException('语义处理已关闭。');
    var worker = _worker;
    if (worker == null || worker.stopped) {
      _worker = worker = _SemanticProcess();
    }
    return (await worker.request((
      files: files,
      text: text,
      query: query,
      retain: retain,
    )))!;
  }

  Future<void> trim() async {
    if (_closing != null) return;
    final worker = _worker;
    if (worker != null && !worker.stopped) {
      try {
        await worker.request(null);
      } on NotebookException {
        // A stopping worker has already lost its cached session.
      }
    }
  }

  Future<void> close() => _closing ??= _stop();

  Future<void> _stop() async {
    final worker = _worker;
    _worker = null;
    await worker?.close();
  }
}

class _SemanticProcess {
  _SemanticProcess() {
    _messages.listen(_receive);
    unawaited(_spawn());
  }

  final _messages = ReceivePort();
  final _ready = Completer<SendPort?>();
  final _exited = Completer<void>();
  final _pending = <int, Completer<List<double>?>>{};
  int _sequence = 0;
  bool _closing = false;
  bool get stopped => _exited.isCompleted;
  static const _stopped = NotebookException('语义处理已停止，请重试。');

  Future<void> _spawn() async {
    try {
      await Isolate.spawn(
        _semanticMain,
        _messages.sendPort,
        onExit: _messages.sendPort,
        onError: _messages.sendPort,
        debugName: 'nianxia-bge',
      );
    } catch (_) {
      _finish();
    }
  }

  void _receive(Object? event) {
    if (event == null) {
      _finish();
    } else if (event is SendPort) {
      _ready.complete(event);
    } else if (event is _Response) {
      final pending = _pending.remove(event.id);
      final error = event.error;
      if (error == null) {
        pending?.complete(event.vector);
      } else {
        pending?.completeError(error, event.stack);
      }
    }
  }

  void _finish() {
    if (stopped) return;
    if (!_ready.isCompleted) _ready.complete(null);
    for (final pending in _pending.values) {
      pending.completeError(_stopped);
    }
    _pending.clear();
    _messages.close();
    _exited.complete();
  }

  Future<List<double>?> request(_Embed? embedding) async {
    final commands = await _ready.future;
    if (commands == null || _closing || stopped) throw _stopped;
    final id = ++_sequence;
    final pending = _pending[id] = Completer<List<double>?>();
    commands.send((id: id, embed: embedding));
    return pending.future;
  }

  Future<void> close() async {
    if (!_closing) {
      _closing = true;
      final commands = await _ready.future;
      if (!stopped) commands?.send(null);
    }
    await _exited.future;
  }
}

Future<void> _semanticMain(SendPort parent) async {
  final commands = ReceivePort();
  parent.send(commands.sendPort);
  Timer? timer;
  SemanticFiles? current;
  _EmbeddingKernel? kernel;
  ({String text, List<double> vector})? lastQuery;

  void release() {
    timer?.cancel();
    final loaded = kernel;
    kernel = null;
    current = null;
    lastQuery = null;
    loaded?.close();
  }

  try {
    await for (final Object? message in commands) {
      if (message == null) break;
      final command = message as _Command;
      final request = command.embed;
      List<double>? vector;
      Object? error;
      StackTrace? stack;
      try {
        if (request == null) {
          release();
        } else {
          timer?.cancel();
          if (current != request.files) {
            release();
            kernel = _EmbeddingKernel.open(request.files);
            current = request.files;
          }
          final previous = lastQuery;
          final keepQuery =
              request.retain &&
              request.query &&
              request.text.length <= SemanticModel._maxRetainedQueryUnits;
          // Standard and expanded lookup share the same model input. Keep
          // one result inside the worker, next to its verified model session.
          if (keepQuery && previous != null && previous.text == request.text) {
            vector = previous.vector;
          } else {
            lastQuery = null;
            vector = kernel!.embed(request.text, request.query);
            if (keepQuery) lastQuery = (text: request.text, vector: vector);
          }
          if (request.retain) {
            timer = Timer(SemanticModel._idleLifetime, release);
          } else {
            release();
          }
        }
      } catch (e, st) {
        release();
        error = e;
        stack = st;
      }
      final _Response response = (
        id: command.id,
        vector: vector,
        error: error,
        stack: stack,
      );
      parent.send(response);
    }
  } finally {
    try {
      release();
    } finally {
      commands.close();
    }
  }
}

class BertTokenizer {
  BertTokenizer(List<String> vocab)
    : vocab = {for (var i = 0; i < vocab.length; i++) vocab[i]: i};
  final Map<String, int> vocab;
  static final _punct = RegExp(r'\p{P}', unicode: true);
  static final _control = RegExp(r'[\p{Cc}\p{Cf}]', unicode: true);
  static bool _chinese(int c) =>
      (c >= 0x4e00 && c <= 0x9fff) ||
      (c >= 0x3400 && c <= 0x4dbf) ||
      (c >= 0x20000 && c <= 0x2fa1f) ||
      (c >= 0xf900 && c <= 0xfaff);
  List<int> encode(String text, {bool special = true}) {
    final words = <String>[];
    var current = StringBuffer();
    void flush() {
      if (current.isNotEmpty) {
        words.add(current.toString());
        current = StringBuffer();
      }
    }

    for (final c in text.runes) {
      final ch = String.fromCharCode(c);
      if (c == 0 ||
          c == 0xfffd ||
          (_control.hasMatch(ch) && c != 9 && c != 10 && c != 13) ||
          (c < 32 && c != 9 && c != 10 && c != 13) ||
          (c >= 127 && c <= 159)) {
        continue;
      }
      if (RegExp(r'\s', unicode: true).hasMatch(ch)) {
        flush();
        continue;
      }
      final punctuation =
          (c >= 33 && c <= 47) ||
          (c >= 58 && c <= 64) ||
          (c >= 91 && c <= 96) ||
          (c >= 123 && c <= 126) ||
          _punct.hasMatch(ch);
      if (_chinese(c) || punctuation) {
        flush();
        words.add(ch);
      } else {
        current.write(ch);
      }
    }
    flush();
    final ids = <int>[];
    for (final word in words) {
      final chars = word.runes.map(String.fromCharCode).toList();
      if (chars.length > 100) {
        ids.add(vocab['[UNK]']!);
        continue;
      }
      final pieces = <int>[];
      var start = 0;
      var bad = false;
      while (start < chars.length) {
        var end = chars.length;
        int? found;
        while (end > start) {
          found =
              vocab['${start > 0 ? '##' : ''}${chars.sublist(start, end).join()}'];
          if (found != null) {
            break;
          }
          end--;
        }
        if (found == null) {
          bad = true;
          break;
        }
        pieces.add(found);
        start = end;
      }
      ids.addAll(bad ? [vocab['[UNK]']!] : pieces);
    }
    return special ? [vocab['[CLS]']!, ...ids, vocab['[SEP]']!] : ids;
  }
}

class _EmbeddingKernel {
  _EmbeddingKernel._(this.tokenizer, this.session);

  final BertTokenizer tokenizer;
  final BgeOnnxSession session;

  factory _EmbeddingKernel.open(SemanticFiles files) {
    final tokenizer = BertTokenizer(File(files.vocabulary).readAsLinesSync());
    return _EmbeddingKernel._(tokenizer, BgeOnnxSession.open(files.model));
  }

  List<double> embed(String text, bool query) {
    final ids = tokenizer.encode(
      query ? '${SemanticModel.queryInstruction}$text' : text,
      special: false,
    );
    final sum = List<double>.filled(BgeOnnxSession.vectorDimensions, 0);
    var chunks = 0;
    for (var start = 0; start < math.max(1, ids.length); start += 448) {
      final input = [
        tokenizer.vocab['[CLS]']!,
        ...ids.sublist(start, math.min(ids.length, start + 480)),
        tokenizer.vocab['[SEP]']!,
      ];
      final tensors = <ort.OrtValue>[];
      try {
        for (final name in session.inputNames) {
          final data = switch (name) {
            'input_ids' => input,
            'attention_mask' => List<int>.filled(input.length, 1),
            'token_type_ids' => List<int>.filled(input.length, 0),
            _ => throw const NotebookException('向量模型输入契约不匹配。'),
          };
          tensors.add(
            ort.OrtValueTensor.createTensorWithDataList(
              Int64List.fromList(data),
              [1, input.length],
            ),
          );
        }
        final cls = session.runCls(tensors);
        var norm = 0.0;
        for (final v in cls) {
          norm += v * v;
        }
        norm = math.sqrt(norm);
        if (norm == 0 || !norm.isFinite) {
          throw const NotebookException('无效语义向量。');
        }
        for (var i = 0; i < cls.length; i++) {
          sum[i] += cls[i] / norm;
        }
        chunks++;
      } finally {
        for (final t in tensors) {
          t.release();
        }
      }
      if (query || start + 480 >= ids.length) {
        break;
      }
    }
    if (chunks == 0) {
      throw const NotebookException('无法生成语义向量。');
    }
    final norm = math.sqrt(sum.fold<double>(0, (a, v) => a + v * v));
    return sum.map((v) => v / norm).toList();
  }

  void close() => session.close();
}
