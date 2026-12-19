import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path/path.dart' as p;

/// Records the test app at each checkpoint. The Android Release build has no
/// integration_test platform plugin, so its evidence is the Flutter surface.
class ValidationScreenshots {
  ValidationScreenshots(this._binding, this._directory);

  final IntegrationTestWidgetsFlutterBinding _binding;
  final Directory _directory;
  final _surface = GlobalKey();
  int _count = 0;

  Widget wrap(Widget child) =>
      kReleaseMode ? RepaintBoundary(key: _surface, child: child) : child;

  Future<void> prepare() async {
    if (!kReleaseMode && Platform.isAndroid) {
      await _binding.convertFlutterSurfaceToImage();
    }
  }

  Future<void> capture(String name) async {
    final bytes = kReleaseMode
        ? await _captureFlutterSurface()
        : await _binding.takeScreenshot(name);
    if (bytes.isEmpty) throw StateError('Empty validation screenshot');
    await File(p.join(_directory.path, '$name.png'))
        .writeAsBytes(bytes, flush: true);
    _count++;
  }

  Future<List<int>> _captureFlutterSurface() async {
    final context = _surface.currentContext;
    final boundary = context?.findRenderObject();
    if (context == null ||
        boundary is! RenderRepaintBoundary ||
        boundary.size.isEmpty) {
      throw StateError('Missing test app surface');
    }
    final image = await boundary.toImage(
      pixelRatio: View.of(context).devicePixelRatio,
    );
    try {
      final png = await image.toByteData(format: ui.ImageByteFormat.png);
      if (png == null) throw StateError('Cannot encode validation screenshot');
      return png.buffer.asUint8List(png.offsetInBytes, png.lengthInBytes);
    } finally {
      image.dispose();
    }
  }

  Map<String, int> get metrics => {
    'screenshots': _count,
    'flutterSurfaceScreenshots': kReleaseMode ? _count : 0,
  };
}
