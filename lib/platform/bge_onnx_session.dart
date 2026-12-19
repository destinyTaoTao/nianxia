import 'dart:convert';
import 'dart:ffi';
import 'dart:typed_data';

import 'package:onnxruntime/onnxruntime.dart' as ort;

import '../domain/record.dart';

typedef _Handle = Pointer<Void>;
typedef _Handles = Pointer<_Handle>;
typedef _Names = Pointer<Pointer<Char>>;
typedef _Release = void Function(_Handle);
typedef _NativeRun = _Handle Function(
  _Handle,
  _Handle,
  _Names,
  _Handles,
  Size,
  _Names,
  Size,
  _Handles,
);
typedef _Run = _Handle Function(
  _Handle,
  _Handle,
  _Names,
  _Handles,
  int,
  _Names,
  int,
  _Handles,
);

final _api = ort.OrtEnv.instance.ortApiPtr.ref;

void _check(_Handle status) => ort.OrtStatus.checkOrtStatus(status.cast());

@Native<_Handle Function(Size)>(symbol: 'malloc')
external _Handle _malloc(int bytes);

@Native<Void Function(_Handle)>(symbol: 'free')
external void _free(_Handle memory);

/// Owns the native call buffers that ONNX only borrows.
class _SessionMemory {
  final _owned = <_Handle>[];

  Pointer<T> allocate<T extends NativeType>(int bytes) {
    final memory = _malloc(bytes);
    if (memory == nullptr) throw const NotebookException('语义推理内存不足。');
    _owned.add(memory);
    return memory.cast();
  }

  _Handles handles(int count) => allocate(count * sizeOf<_Handle>());

  Pointer<Char> string(String text) {
    final bytes = utf8.encode(text);
    final memory = allocate<Uint8>(bytes.length + 1);
    memory.asTypedList(bytes.length).setAll(0, bytes);
    memory[bytes.length] = 0;
    return memory.cast();
  }

  _Names names(List<String> names) {
    final values = allocate<Pointer<Char>>(names.length * sizeOf<_Handle>());
    for (var index = 0; index < names.length; index++) {
      values[index] = string(names[index]);
    }
    return values;
  }

  void close() {
    for (final memory in _owned.reversed) {
      _free(memory);
    }
    _owned.clear();
  }
}

/// Owns the BGE environment, session, and call buffers inside one isolate.
/// The pinned Dart binding's init, file constructor and run do not free the
/// UTF-8 strings they pass to ONNX. Use the same loaded API table and retain
/// the binding's input tensor and session metadata wrappers.
final class BgeOnnxSession {
  BgeOnnxSession._(
    this._memory,
    this._environment,
    this._session,
    this.inputNames,
    this._inputNames,
    this._inputs,
    this._outputName,
    this._output,
    this._tensorDetail,
    this._elementType,
    this._rank,
    this._shape,
  );

  static const vectorDimensions = 512;
  static const _outputRank = 3;
  final _SessionMemory _memory;
  final _Handle _environment;
  _Handle _session;
  final List<String> inputNames;
  final _Names _inputNames, _outputName;
  final _Handles _inputs, _output;
  final _Handles _tensorDetail;
  final Pointer<Int32> _elementType;
  final Pointer<Size> _rank;
  final Pointer<Int64> _shape;

  static final _releaseEnvironment =
      _api.ReleaseEnv.cast<NativeFunction<Void Function(_Handle)>>()
          .asFunction<_Release>();
  static final _releaseOptions =
      _api.ReleaseSessionOptions.cast<NativeFunction<Void Function(_Handle)>>()
          .asFunction<_Release>();
  static final _releaseSession =
      _api.ReleaseSession.cast<NativeFunction<Void Function(_Handle)>>()
          .asFunction<_Release>();
  static final _releaseValue =
      _api.ReleaseValue.cast<NativeFunction<Void Function(_Handle)>>()
          .asFunction<_Release>();
  static final _run = _api.Run.cast<NativeFunction<_NativeRun>>()
      .asFunction<_Run>();
  static final _getTensorShape =
      _api.GetTensorTypeAndShape.cast<
            NativeFunction<_Handle Function(_Handle, _Handles)>
          >()
          .asFunction<_Handle Function(_Handle, _Handles)>();
  static final _releaseTensorShape =
      _api.ReleaseTensorTypeAndShapeInfo.cast<
            NativeFunction<Void Function(_Handle)>
          >()
          .asFunction<_Release>();
  static final _getElementType =
      _api.GetTensorElementType.cast<
            NativeFunction<_Handle Function(_Handle, Pointer<Int32>)>
          >()
          .asFunction<_Handle Function(_Handle, Pointer<Int32>)>();
  static final _getRank =
      _api.GetDimensionsCount.cast<
            NativeFunction<_Handle Function(_Handle, Pointer<Size>)>
          >()
          .asFunction<_Handle Function(_Handle, Pointer<Size>)>();
  static final _getShape =
      _api.GetDimensions.cast<
            NativeFunction<_Handle Function(_Handle, Pointer<Int64>, Size)>
          >()
          .asFunction<_Handle Function(_Handle, Pointer<Int64>, int)>();
  static final _getTensorData =
      _api.GetTensorMutableData.cast<
            NativeFunction<_Handle Function(_Handle, _Handles)>
          >()
          .asFunction<_Handle Function(_Handle, _Handles)>();

  factory BgeOnnxSession.open(String path) {
    final memory = _SessionMemory();
    var environment = nullptr.cast<Void>();
    var session = nullptr.cast<Void>();
    try {
      final out = memory.handles(1);
      final logTag = memory.string('DartOnnxRuntime');
      final modelPath = memory.string(path);
      final createEnv =
          _api.CreateEnv.cast<
                NativeFunction<_Handle Function(Int, Pointer<Char>, _Handles)>
              >()
              .asFunction<_Handle Function(int, Pointer<Char>, _Handles)>();
      environment = _create(
        out,
        () => createEnv(ort.OrtLoggingLevel.error.value, logTag, out),
        _releaseEnvironment,
      );
      final setProjection =
          _api.SetLanguageProjection.cast<
                NativeFunction<_Handle Function(_Handle, Int)>
              >()
              .asFunction<_Handle Function(_Handle, int)>();
      const cLanguageProjection = 0;
      _check(setProjection(environment, cLanguageProjection));
      final createOptions =
          _api.CreateSessionOptions.cast<
                NativeFunction<_Handle Function(_Handles)>
              >()
              .asFunction<_Handle Function(_Handles)>();
      final options = _create(out, () => createOptions(out), _releaseOptions);
      try {
        final setIntraThreads =
            _api.SetIntraOpNumThreads.cast<
                  NativeFunction<_Handle Function(_Handle, Int)>
                >()
                .asFunction<_Handle Function(_Handle, int)>();
        final setInterThreads =
            _api.SetInterOpNumThreads.cast<
                  NativeFunction<_Handle Function(_Handle, Int)>
                >()
                .asFunction<_Handle Function(_Handle, int)>();
        _check(setIntraThreads(options, 1));
        _check(setInterThreads(options, 1));
        final createSession =
            _api.CreateSession.cast<
                  NativeFunction<
                    _Handle Function(_Handle, Pointer<Char>, _Handle, _Handles)
                  >
                >()
                .asFunction<
                  _Handle Function(_Handle, Pointer<Char>, _Handle, _Handles)
                >();
        session = _create(
          out,
          () => createSession(environment, modelPath, options, out),
          _releaseSession,
        );
      } finally {
        _releaseOptions(options);
      }
      final metadata = ort.OrtSession.fromAddress(session.address);
      final names = List<String>.unmodifiable(metadata.inputNames);
      final outputs = metadata.outputNames;
      if (names.isEmpty || outputs.isEmpty) {
        throw const NotebookException('向量模型输入输出契约不匹配。');
      }
      final outputName = outputs.contains('last_hidden_state')
          ? 'last_hidden_state'
          : outputs.first;
      return BgeOnnxSession._(
        memory,
        environment,
        session,
        names,
        memory.names(names),
        memory.handles(names.length),
        memory.names([outputName]),
        out,
        memory.handles(1),
        memory.allocate<Int32>(sizeOf<Int32>()),
        memory.allocate<Size>(sizeOf<Size>()),
        memory.allocate<Int64>(_outputRank * sizeOf<Int64>()),
      );
    } catch (_) {
      if (session != nullptr) _releaseSession(session);
      if (environment != nullptr) _releaseEnvironment(environment);
      memory.close();
      rethrow;
    }
  }

  static _Handle _create(
    _Handles out,
    _Handle Function() create,
    _Release release,
  ) {
    out.value = nullptr;
    try {
      _check(create());
      final handle = out.value;
      if (handle == nullptr) throw const NotebookException('无法初始化语义推理。');
      out.value = nullptr;
      return handle;
    } finally {
      if (out.value != nullptr) release(out.value);
    }
  }

  Float32List runCls(List<ort.OrtValue> inputs) {
    if (_session == nullptr) throw const NotebookException('语义处理已关闭。');
    if (inputs.length != inputNames.length) {
      throw const NotebookException('向量模型输入契约不匹配。');
    }
    for (var index = 0; index < inputs.length; index++) {
      _inputs[index] = inputs[index].ptr.cast();
    }
    _output.value = nullptr;
    try {
      _check(
        _run(
          _session,
          nullptr,
          _inputNames,
          _inputs,
          inputs.length,
          _outputName,
          1,
          _output,
        ),
      );
      final handle = _output.value;
      if (handle == nullptr) {
        throw const NotebookException('向量模型输出契约不匹配。');
      }
      return _copyCls(handle);
    } finally {
      if (_output.value != nullptr) _releaseValue(_output.value);
      _output.value = nullptr;
      for (var index = 0; index < inputs.length; index++) {
        _inputs[index] = nullptr;
      }
    }
  }

  Float32List _copyCls(_Handle tensor) {
    final info = _create(
      _tensorDetail,
      () => _getTensorShape(tensor, _tensorDetail),
      _releaseTensorShape,
    );
    try {
      _check(_getElementType(info, _elementType));
      _check(_getRank(info, _rank));
      if (_elementType.value != ort.ONNXTensorElementDataType.float.value ||
          _rank.value != _outputRank) {
        throw const NotebookException('向量模型输出契约不匹配。');
      }
      _check(_getShape(info, _shape, _outputRank));
      if (_shape[0] != 1 || _shape[1] < 1 || _shape[2] != vectorDimensions) {
        throw const NotebookException('向量模型输出维度不匹配。');
      }
    } finally {
      _releaseTensorShape(info);
    }
    try {
      // The default CPU provider exposes contiguous token rows. Copy the
      // first row while its OrtValue is still alive.
      _check(_getTensorData(tensor, _tensorDetail));
      final data = _tensorDetail.value;
      if (data == nullptr) {
        throw const NotebookException('向量模型输出契约不匹配。');
      }
      return Float32List.fromList(
        data.cast<Float>().asTypedList(vectorDimensions),
      );
    } finally {
      _tensorDetail.value = nullptr;
    }
  }

  void close() {
    final session = _session;
    if (session == nullptr) return;
    _session = nullptr;
    _releaseSession(session);
    _releaseEnvironment(_environment);
    _memory.close();
  }
}
