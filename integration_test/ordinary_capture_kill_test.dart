import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nianxia/app/notebook.dart';
import 'package:nianxia/data/capture_store.dart';
import 'package:nianxia/data/pcm_wave_writer.dart';
import 'package:nianxia/domain/capture_session.dart';
import 'package:path/path.dart' as p;

import '../test/support/ordinary_capture_crash_child.dart'
    show captureCrashPcm, captureCrashPcmBytes;
import 'support/capture_faults.dart';
import 'support/isolated_validation.dart';

const _parentBody = '合成录音父记录';

Future<void> _reachCheckpoint(
  Directory home,
  String phase, {
  required bool committed,
}) async {
  if (await FileSystemEntity.type(home.path, followLinks: false) !=
      FileSystemEntityType.notFound) {
    throw StateError('Synthetic fixture already exists');
  }
  final book = await Notebook.open(home);
  PcmWaveWriter? writer;
  try {
    final parent = await book.saveText(_parentBody);
    final draft = await book.beginCapture(parentId: parent.id);
    final source = File(draft.path);
    final target = File(book.captures.audio('${draft.id}.wav'));
    writer = await PcmWaveWriter.open(
      draft.path,
      onLimit: () => throw StateError('Unexpected synthetic limit'),
      onFailure: () => throw StateError('Cannot write synthetic PCM'),
    );
    writer.add(captureCrashPcm());
    if (committed) {
      await writer.close();
      final journal = await book.captures.readJournal(draft.id);
      expect(await validateWave(source), 1000);
      await book.captures.prepareLocalMove(
        draft,
        journal,
        source,
        previous: null,
        standalone: false,
      );
      await source.rename(target.path);
      await book.repository.insertCapture(
        Record(
          id: draft.id,
          body: '',
          parentId: parent.id,
          createdAt: draft.createdAt,
          timezone: draft.timezone,
          offsetMinutes: draft.offsetMinutes,
          audio: '${draft.id}.wav',
          transcription: 'pending',
          durationMs: 1000,
        ),
        book.captures.vaultStamp(draft.id)!,
      );
      expect(await book.get(draft.id), isNotNull);
    } else {
      final deadline = DateTime.now().add(const Duration(seconds: 4));
      while (await source.length() != 44 + captureCrashPcmBytes) {
        if (DateTime.now().isAfter(deadline)) {
          throw StateError('Synthetic PCM did not reach the draft');
        }
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      await source.writeAsBytes([0xd7], mode: FileMode.append, flush: true);
      expect(await book.get(draft.id), isNull);
    }
    expect(book.captures.marker(draft.id).existsSync(), isTrue);
    await File(p.join(home.path, 'validation-source.json')).writeAsString(
      jsonEncode({
        'id': draft.id,
        'parentId': parent.id,
        'createdAt': draft.createdAt.toUtc().toIso8601String(),
      }),
      flush: true,
    );
    await writeCaptureFaultCheckpoint(phase, draft.id);
    await Future<void>.delayed(const Duration(seconds: 55));
    throw StateError('Isolated process was not stopped');
  } finally {
    try {
      await writer?.close();
    } finally {
      await book.close();
    }
  }
}

Future<Map<String, num>> _verifyRecovered(
  Directory home,
  Map<String, Object?> checkpoint,
  String phase, {
  required bool committed,
}) async {
  expect(checkpoint['phase'], phase);
  expect(checkpoint['pid'], isA<int>());
  expect(checkpoint['pid'], isNot(pid));
  if (await home.resolveSymbolicLinks() != home.path) {
    throw StateError('Synthetic fixture was redirected');
  }
  final fixture = jsonDecode(
    await File(p.join(home.path, 'validation-source.json')).readAsString(),
  ) as Map<String, dynamic>;
  final id = fixture['id'] as String;
  final parentId = fixture['parentId'] as String;
  final createdAt = DateTime.parse(fixture['createdAt'] as String);
  expect(checkpoint['sessionId'], id);
  validateCaptureId(id);
  validateCaptureId(parentId);
  final captures = CaptureStore(home);
  final source = File(captures.draftAudio(id));
  final target = File(captures.audio('$id.wav'));
  final interrupted = await (committed ? target : source).readAsBytes();
  expect(interrupted.length, 44 + captureCrashPcmBytes + (committed ? 0 : 1));
  expect(
    ByteData.sublistView(interrupted).getUint32(40, Endian.little),
    committed ? captureCrashPcmBytes : 0,
  );
  expect(captures.marker(id).existsSync(), isTrue);
  expect(source.existsSync(), !committed);
  int? firstRecoveryCount;
  for (var opening = 0; opening < 2; opening++) {
    final book = await Notebook.open(home);
    try {
      firstRecoveryCount ??= book.recoveredCount;
      expect(book.recoveredCount, opening == 0 && !committed ? 1 : 0);
      expect(await book.records, hasLength(2));
      expect((await book.get(parentId))?.body, _parentBody);
      final saved = (await book.get(id))!;
      expect(saved.parentId, parentId);
      expect(saved.createdAt, createdAt);
      expect(saved.durationMs, 1000);
      expect(await validateWave(target), 1000);
      final bytes = await target.readAsBytes();
      expect(bytes.sublist(44), captureCrashPcm());
      if (committed) expect(bytes, interrupted);
      expect(captures.marker(id).existsSync(), isFalse);
      expect(source.existsSync(), isFalse);
    } finally {
      await book.close();
    }
  }
  return {
    'processRestarted': 1,
    'recoveryPid': pid,
    'verifiedOpens': 2,
    'firstRecoveryCount': firstRecoveryCount!,
    'sourceRows': 2,
    'pcmBytes': captureCrashPcmBytes,
    'droppedIncompleteSamples': committed ? 0 : 1,
  };
}

void main() {
  final binding = initializeIsolatedValidation();
  testWidgets('普通录音在独立 Release 进程重启后只入库一次', (tester) async {
    final identity = await requireIsolatedValidation();
    const testCase = String.fromEnvironment('VALIDATION_CASE');
    const runId = String.fromEnvironment('VALIDATION_RUN_ID');
    final phase = switch (testCase) {
      'ordinary-kill-open-writer' => 'ordinary-open-writer',
      'ordinary-kill-after-commit' => 'ordinary-source-committed',
      _ => throw StateError('Unexpected ordinary capture validation case'),
    };
    final checkpoint = await readCaptureFaultCheckpoint();
    final home = Directory(
      p.join(identity['cacheRoot'] as String, 'ordinary-crash-$runId'),
    );
    final committed = testCase == 'ordinary-kill-after-commit';
    await tester.pumpWidget(
      const Directionality(
        textDirection: TextDirection.ltr,
        child: Text('独立普通录音恢复验证'),
      ),
    );
    if (checkpoint == null) {
      await _reachCheckpoint(home, phase, committed: committed);
      return;
    }
    final metrics = await _verifyRecovered(
      home,
      checkpoint,
      phase,
      committed: committed,
    );
    await home.delete(recursive: true);
    binding.reportData = validationResult(passed: true, metrics: metrics);
  }, timeout: const Timeout(Duration(minutes: 2)));
}
