import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

typedef _Stamp = ({int length, DateTime modified, DateTime changed});

/// FilePicker copies documents into app-private storage on these platforms.
/// Never clear the whole picker cache. Other operations may still be reading
/// it and on iOS that would include the app's entire temporary directory.
class PickerCache {
  PickerCache._();

  final _copies = <String, _Stamp>{};
  static final _androidStamp = RegExp(r'^\d{13}$');
  static final _iosSlot = RegExp(
    r'^[a-f0-9]{8}-[a-f0-9]{4}-4[a-f0-9]{3}-[89ab][a-f0-9]{3}-[a-f0-9]{12}$',
    caseSensitive: false,
  );

  static Future<PickerCache> capture(Iterable<File> files) async {
    if (files.isEmpty || !Platform.isAndroid && !Platform.isIOS) {
      return PickerCache._();
    }
    try {
      final root = Platform.isAndroid
          ? await getApplicationCacheDirectory()
          : Directory.systemTemp;
      return PickerCache.inDirectory(root, files, ios: Platform.isIOS);
    } on MissingPlatformDirectoryException {
      return PickerCache._();
    } on IOException {
      return PickerCache._();
    } on PlatformException {
      return PickerCache._();
    } on MissingPluginException {
      return PickerCache._();
    }
  }

  @visibleForTesting
  factory PickerCache.inDirectory(
    Directory root,
    Iterable<File> files, {
    required bool ios,
  }) {
    final cache = PickerCache._();
    final base = root.resolveSymbolicLinksSync();
    for (final file in files) {
      final path = file.path;
      if (!p.isAbsolute(path) || path != p.normalize(path)) continue;
      final anchor = p.isWithin(base, path) ? base : p.normalize(root.path);
      if (!p.isWithin(anchor, path)) continue;
      final parts = p.split(p.relative(path, from: anchor));
      // android_file_picker 2.1.3 and file_picker_darwin 2.4.2.
      final owned = ios
          ? parts.length == 2 && _iosSlot.hasMatch(parts.first)
          : parts.length == 3 &&
                parts.first == 'file_picker' &&
                _androidStamp.hasMatch(parts[1]);
      if (!owned) continue;
      final canonical = p.joinAll([base, ...parts]);
      final stamp = _stamp(canonical);
      if (stamp != null) cache._copies[canonical] = stamp;
    }
    return cache;
  }

  static _Stamp? _stamp(String path) {
    try {
      final file = File(path);
      if (FileSystemEntity.typeSync(path, followLinks: false) !=
              FileSystemEntityType.file ||
          file.resolveSymbolicLinksSync() != path) {
        return null;
      }
      final stat = file.statSync();
      return (
        length: stat.size,
        modified: stat.modified,
        changed: stat.changed,
      );
    } on FileSystemException {
      return null;
    }
  }

  /// Run after all consumers have closed the selected file. Do not delete
  /// folders, other picker results or a path that has changed in the meantime.
  bool release() {
    var complete = true;
    for (final entry in _copies.entries) {
      try {
        if (FileSystemEntity.typeSync(entry.key, followLinks: false) ==
            FileSystemEntityType.notFound) {
          continue;
        }
        if (_stamp(entry.key) != entry.value) {
          complete = false;
          continue;
        }
        File(entry.key).deleteSync();
      } on FileSystemException {
        complete = false;
      }
    }
    _copies.clear();
    return complete;
  }
}
