import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:nianxia/app/notebook.dart';
import 'package:nianxia/data/capture_store.dart'
    show LocalCaptureMove, validateWave;
import 'package:path/path.dart' as p;
import 'package:uuid/uuid.dart';

import 'support/host_dart_executable.dart';
import 'support/ordinary_capture_crash_child.dart'
    show
        CaptureCrashStage,
        captureCrashOwner,
        captureCrashPcm,
        captureCrashPcmBytes,
        captureCrashRootPrefix;

Future<void> _killAt(Directory home, String id, CaptureCrashStage stage) async {
  final token = const Uuid().v4();
  await File(p.join(home.path, captureCrashOwner))
      .writeAsString(token, flush: true);
  final child = await Process.start(hostDartExecutable(), [
    '--packages=${File('.dart_tool/package_config.json').absolute.path}',
    File('test/support/ordinary_capture_crash_child.dart').absolute.path,
    home.path,
    stage.name,
    id,
    token,
  ]);
  final errors = child.stderr.transform(utf8.decoder).join();
  final force = Platform.isWindows
      ? ProcessSignal.sigterm
      : ProcessSignal.sigkill;
  var exited = false;
  final exitCode = child.exitCode.then((value) {
    exited = true;
    return value;
  });
  try {
    final ready = await child.stdout
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .first
        .timeout(const Duration(seconds: 12));
    expect(ready, '$token/${stage.name}');
    expect(child.kill(force), isTrue);
    final status = await exitCode;
    expect(status, Platform.isWindows ? isNot(0) : -force.signalNumber);
  } finally {
    if (!exited) child.kill(force);
    await exitCode;
    expect(await errors, isEmpty);
  }
}

void main() {
  for (final stage in CaptureCrashStage.values) {
    test('普通录音进程强制终止后只恢复一次：${stage.name}', () async {
      final home = await Directory.systemTemp.createTemp(
        captureCrashRootPrefix,
      );
      addTearDown(() => home.delete(recursive: true));
      final book = await Notebook.open(home);
      final parent = await book.saveText('独立合成父记录');
      final draft = await book.beginCapture(parentId: parent.id);
      final target = File(book.captures.audio('${draft.id}.wav'));
      final source = File(draft.path);
      final marker = book.captures.marker(draft.id);
      await book.close();

      await _killAt(home, draft.id, stage);
      expect(marker.existsSync(), isTrue);
      final move = LocalCaptureMove.fromJournal(
        await book.captures.readJournal(draft.id),
      );
      final committed = stage == CaptureCrashStage.committedBeforeCleanup;
      final moved = stage == CaptureCrashStage.movedBeforeCommit || committed;
      final partial = stage == CaptureCrashStage.partialSample;
      expect(source.existsSync(), !moved);
      expect(target.existsSync(), moved);
      expect(move != null, moved);
      final interrupted = await (moved ? target : source).readAsBytes();
      expect(interrupted.length, 44 + captureCrashPcmBytes + (partial ? 1 : 0));
      expect(
        ByteData.sublistView(interrupted).getUint32(40, Endian.little),
        moved ? captureCrashPcmBytes : 0,
      );

      for (var restart = 0; restart < 2; restart++) {
        final reopened = await Notebook.open(home);
        try {
          expect(reopened.recoveredCount, restart == 0 && !committed ? 1 : 0);
          expect(await reopened.records, hasLength(2));
          expect((await reopened.get(parent.id))?.body, parent.body);
          final recovered = (await reopened.get(draft.id))!;
          expect(recovered.parentId, parent.id);
          expect(recovered.createdAt, draft.createdAt);
          expect(recovered.durationMs, 1000);
          expect(await validateWave(target), 1000);
          final saved = await target.readAsBytes();
          expect(saved.sublist(44), captureCrashPcm());
          if (moved) expect(saved, interrupted);
          expect(marker.existsSync(), isFalse);
          expect(source.existsSync(), isFalse);
        } finally {
          await reopened.close();
        }
      }
    });
  }
}
