import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:nianxia/platform/picker_cache.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory temp;
  late Directory root;
  setUp(() async {
    temp = await Directory.systemTemp.createTemp('picker-scope-');
    root = await Directory(p.join(temp.path, 'private')).create();
  });
  tearDown(() async => temp.delete(recursive: true));

  Future<File> sample(String path) async {
    final file = File(p.join(root.path, path));
    await file.parent.create(recursive: true);
    return file.writeAsString('test');
  }

  for (final ios in [false, true]) {
    final slot = ios
        ? '130D8FF1-34E1-45E8-AD8B-219DD36E27A5'
        : 'file_picker/1760498289000';
    test('只清理本次选择的私有副本，保留邻近文件和用户原件 ($slot)', () async {
      final chosen = await sample('$slot/model.onnx');
      final neighbor = await sample('$slot/backup.zip');
      final other = await sample('other/model.onnx');
      final outside = await File(p.join(temp.path, 'download.onnx'))
          .writeAsString('original');
      final cache = PickerCache.inDirectory(root, [
        chosen,
        other,
        outside,
      ], ios: ios);
      expect(cache.release(), isTrue);
      expect(await chosen.exists(), isFalse);
      expect(await neighbor.readAsString(), 'test');
      expect(await other.readAsString(), 'test');
      expect(await outside.readAsString(), 'original');
      expect(cache.release(), isTrue);
    });

    test('发生改写、链接重定向或嵌套路径时保留文件 ($slot)', () async {
      final chosen = await sample('$slot/one.zip');
      final nested = await sample('$slot/other/extra');
      final target = await sample('original');
      final alias = await Link(p.join(chosen.parent.path, 'alias'))
          .create(target.path);
      final cache = PickerCache.inDirectory(root, [
        chosen,
        nested,
        File(alias.path),
      ], ios: ios);
      await chosen.writeAsString('new contents');
      expect(cache.release(), isFalse);
      expect(await chosen.readAsString(), 'new contents');
      expect(await nested.exists(), isTrue);
      expect(await alias.exists(), isTrue);
      expect(await target.readAsString(), 'test');
    });
  }

  test('不跟随指向其他目录的选择器根链接，不接管外部文件', () async {
    final outside = Directory(p.join(temp.path, 'external', '1760498289000'));
    await outside.create(recursive: true);
    final original = await File(p.join(outside.path, 'user.zip'))
        .writeAsString('original');
    await Link(p.join(root.path, 'file_picker')).create(outside.parent.path);
    final path = p.join(root.path, 'file_picker', '1760498289000', 'user.zip');
    final cache = PickerCache.inDirectory(root, [File(path)], ios: false);
    expect(cache.release(), isTrue);
    expect(await original.readAsString(), 'original');
  });

  test('选择后目录被换成链接，不会删除新路径指向的文件', () async {
    final selected = await sample('file_picker/1760498289000/model');
    final cache = PickerCache.inDirectory(root, [selected], ios: false);
    final moved = await selected.parent.rename(p.join(temp.path, 'moved'));
    await Link(selected.parent.path).create(moved.path);
    expect(cache.release(), isFalse);
    expect(await File(p.join(moved.path, 'model')).readAsString(), 'test');
  });
}
