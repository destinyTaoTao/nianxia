import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' as crypto;
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../domain/record.dart';

class ModelFile {
  const ModelFile({
    required this.name,
    required this.url,
    required this.bytes,
    required this.sha256,
  });
  final String name, sha256;
  final Uri url;
  final int bytes;
}

class ModelSpec {
  const ModelSpec({
    required this.id,
    required this.version,
    required this.label,
    required this.files,
    this.license = '',
    this.source = '',
  });
  final String id, version, label, license, source;
  final List<ModelFile> files;
  int get bytes => files.fold(0, (sum, f) => sum + f.bytes);
  static List<ModelSpec> parse(String json) =>
      (jsonDecode(json) as List).map((j) {
        final id = j['id'] as String;
        final version = j['version'] as String;
        if (!RegExp(r'^[a-z0-9-]+$').hasMatch(id) ||
            !RegExp(r'^[a-z0-9-]+$').hasMatch(version)) {
          throw const FormatException('invalid model id');
        }
        final files = (j['files'] as List).map((f) {
          final name = f['name'] as String;
          final url = Uri.parse(f['url'] as String);
          if (!RegExp(r'^[a-zA-Z0-9._-]+$').hasMatch(name) ||
              name.startsWith('.') ||
              url.scheme != 'https' ||
              url.host != 'huggingface.co' ||
              !RegExp(r'^[a-f0-9]{64}$').hasMatch(f['sha256'] as String)) {
            throw const FormatException('invalid trusted model manifest');
          }
          return ModelFile(
            name: name,
            url: url,
            bytes: f['bytes'] as int,
            sha256: f['sha256'] as String,
          );
        }).toList();
        return ModelSpec(
          id: id,
          version: version,
          label: j['label'] as String,
          license: j['license'] as String,
          source: j['source'] as String,
          files: files,
        );
      }).toList();
}

class ModelStore extends ChangeNotifier {
  ModelStore(this.home, this.models);
  static final _downloadTails = <String, Future<void>>{};
  final Directory home;
  final List<ModelSpec> models;
  final Map<String, double> progress = {};
  final Map<String, String> errors = {};
  final Map<String, _ModelDownload> _downloads = {};
  final Map<String, _FileStamp> _verified = {};
  bool _disposed = false;
  void _notify() {
    if (!_disposed) {
      notifyListeners();
    }
  }

  Directory directory(ModelSpec m) =>
      Directory(p.join(home.path, '${m.id}-${m.version}'));
  ModelSpec spec(String id) => models.firstWhere((m) => m.id == id);
  String file(String id, String name) => p.join(directory(spec(id)).path, name);
  Future<bool> ready(String id) async {
    final m = models.where((model) => model.id == id).firstOrNull;
    if (m == null) return false;
    final dir = directory(m);
    if (!await File(p.join(dir.path, '.ready')).exists()) {
      return false;
    }
    for (final asset in m.files) {
      final f = File(p.join(dir.path, asset.name));
      final stamp = await _verifyFile(f, asset, cached: _verified[f.path]);
      if (stamp == null) {
        _verified.remove(f.path);
        return false;
      }
      _verified[f.path] = stamp;
    }
    return true;
  }

  void cancel(String id) => _downloads[id]?.cancel();

  Future<void> download(String id) async {
    if (_disposed) throw StateError('model store is closed');
    final active = _downloads[id];
    if (active != null) return active.done;
    final m = spec(id);
    final path = p.normalize(p.absolute(directory(m).path));
    final predecessor = _downloadTails[path];
    final transfer = _ModelDownload();
    _downloads[id] = transfer;
    // A replacement store can open while its predecessor is still disposing.
    // Retain ownership of the version's stage through cleanup.
    final done =
        Future<void>.microtask(() async {
          await predecessor?.catchError((Object _) {});
          await _download(m, Directory(path), transfer);
        }).whenComplete(() {
          if (identical(_downloadTails[path], transfer.done)) {
            _downloadTails.remove(path);
          }
        });
    _downloadTails[path] = done;
    return transfer.done = done;
  }

  Future<void> _download(
    ModelSpec m,
    Directory target,
    _ModelDownload transfer,
  ) async {
    final id = m.id;
    final stage = Directory('${target.path}.partial');
    final staged = <String, _FileStamp>{};
    final expectedBytes = m.bytes;
    var lastPercent = 0;
    errors.remove(id);
    progress[id] = 0;
    _notify();
    try {
      transfer.requireActive();
      // An interrupted process may have left a partial directory behind.
      await _removeStage(stage);
      transfer.requireActive();
      await stage.create(recursive: true);
      var total = 0;
      for (final asset in m.files) {
        transfer.requireActive();
        final req = await transfer.client.getUrl(asset.url);
        // Only model weights are downloaded. There is no user content or auth
        // header here; HF redirects to its signed weight CDN are allowed.
        final response = await req.close().timeout(const Duration(seconds: 45));
        if (response.statusCode != 200) {
          throw const HttpException('model download failed');
        }
        final f = File(p.join(stage.path, asset.name));
        final sink = f.openWrite();
        var received = 0;
        try {
          await for (final chunk in response.timeout(
            const Duration(seconds: 45),
          )) {
            transfer.requireActive();
            received += chunk.length;
            if (received > asset.bytes) {
              throw const NotebookException('模型大小不符，未启用。');
            }
            sink.add(chunk);
            // Drain periodically to bound queued output on slow storage.
            await sink.flush();
            final percent = (total + received) * 100 ~/ expectedBytes;
            if (percent != lastPercent) {
              lastPercent = percent;
              progress[id] = percent / 100;
              _notify();
            }
          }
          await sink.flush();
        } finally {
          await sink.close();
        }
        transfer.requireActive();
        final stamp = received == asset.bytes
            ? await _verifyFile(f, asset)
            : null;
        transfer.requireActive();
        if (stamp == null) {
          throw const NotebookException('模型校验失败，未启用，请重新下载。');
        }
        staged[asset.name] = stamp;
        total += received;
      }
      await File(p.join(stage.path, '.ready'))
          .writeAsString(m.version, flush: true);
      // Never delete a usable version. A second download of the same version is
      // unnecessary, and an interrupted new version lives in a different path.
      if (await target.exists()) {
        final installed = await ready(id);
        transfer.requireActive();
        if (installed) return;
        final broken = Directory('${target.path}.broken');
        if (await broken.exists()) {
          await broken.delete(recursive: true);
        }
        transfer.requireActive();
        await target.rename(broken.path);
      }
      transfer.requireActive();
      // Publish with a single same-parent rename in the same turn as the
      // cancellation check. The file writes and hashes have already finished.
      stage.renameSync(target.path);
      for (final entry in staged.entries) {
        _verified[p.join(directory(m).path, entry.key)] = entry.value;
      }
    } catch (_) {
      errors[id] = transfer.cancelled
          ? '下载已取消，可重新下载。'
          : '下载或校验失败。检查网络与剩余空间后重试，原有模型保持可用。';
      rethrow;
    } finally {
      transfer.client.close(force: true);
      try {
        await _removeStage(stage);
      } finally {
        _downloads.remove(id);
        progress.remove(id);
        _notify();
      }
    }
  }

  Future<void> close() async {
    dispose();
    // Download callers receive their own cancellation/failure. Close waits
    // for cleanup so a replacement session can reuse the model directory.
    await Future.wait(
      _downloads.values.map(
        (transfer) => transfer.done.catchError((Object _) {}),
      ),
    );
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    for (final transfer in _downloads.values) {
      transfer.cancel();
    }
    super.dispose();
  }
}

class _ModelDownload {
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 30);
  late final Future<void> done;
  bool cancelled = false;

  void cancel() {
    cancelled = true;
    client.close(force: true);
  }

  void requireActive() {
    if (cancelled) throw const NotebookException('下载已取消。');
  }
}

Future<void> _removeStage(Directory stage) async {
  if (await FileSystemEntity.type(stage.path, followLinks: false) !=
      FileSystemEntityType.notFound) {
    await stage.delete(recursive: true);
  }
}

typedef _FileStamp = ({
  int size,
  DateTime modified,
  DateTime changed,
  String expectedSha256,
});

Future<_FileStamp?> _fileStamp(File file, ModelFile asset) async {
  final stat = await file.stat();
  if (stat.type != FileSystemEntityType.file) return null;
  return (
    size: stat.size,
    modified: stat.modified,
    changed: stat.changed,
    expectedSha256: asset.sha256,
  );
}

Future<_FileStamp?> _verifyFile(
  File file,
  ModelFile asset, {
  _FileStamp? cached,
}) async {
  final before = await _fileStamp(file, asset);
  if (before == null || before.size != asset.bytes) return null;
  if (before == cached) return before;
  try {
    final digest = await compute(_sha256OfFile, file.path);
    return digest == asset.sha256 && await _fileStamp(file, asset) == before
        ? before
        : null;
  } on FileSystemException {
    return null;
  }
}

Future<String> _sha256OfFile(String path) async =>
    (await crypto.sha256.bind(File(path).openRead()).first).toString();
