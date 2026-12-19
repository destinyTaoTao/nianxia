import 'dart:io';
import 'dart:typed_data';

import 'package:nianxia/data/capture_store.dart';
import 'package:nianxia/data/pcm_wave_writer.dart';
import 'package:nianxia/data/storage.dart';
import 'package:nianxia/domain/record.dart';
import 'package:path/path.dart' as p;

enum CaptureCrashStage {
  openWriter,
  partialSample,
  movedBeforeCommit,
  committedBeforeCleanup,
}

const captureCrashRootPrefix = 'nx-ordinary-capture-crash-';
const captureCrashOwner = 'capture-crash-owner';
const captureCrashPcmBytes = 32000;
Uint8List captureCrashPcm() =>
    Uint8List.fromList(List.generate(captureCrashPcmBytes, (i) => i % 251));

Future<void> main(List<String> args) async {
  final home = Directory(await Directory(args[0]).resolveSymbolicLinks());
  final temp = await Directory.systemTemp.resolveSymbolicLinks();
  final owner = File(p.join(home.path, captureCrashOwner));
  final token = args[3];
  if (p.dirname(home.path) != temp ||
      !p.basename(home.path).startsWith(captureCrashRootPrefix) ||
      !RegExp(r'^[0-9a-f-]{36}$').hasMatch(token) ||
      await owner.readAsString() != token) {
    throw StateError('Expected an owned synthetic capture fixture');
  }
  final stage = CaptureCrashStage.values.byName(args[1]);
  final id = args[2];
  final captures = CaptureStore(home);
  final journal = await captures.readJournal(id);
  final draft = CaptureDraft(
    id: id,
    path: captures.draftAudio(id),
    createdAt: DateTime.parse(journal['createdAt'] as String),
    timezone: journal['timezone'] as String,
    offsetMinutes: journal['offsetMinutes'] as int,
    parentId: journal['parentId'] as String?,
  );
  final source = File(draft.path);
  final target = File(captures.audio('$id.wav'));
  if (!await captures.isManagedPath(
        source.parent.path,
        FileSystemEntityType.directory,
      ) ||
      !await captures.isManagedPath(
        target.parent.path,
        FileSystemEntityType.directory,
      ) ||
      await FileSystemEntity.type(source.path, followLinks: false) !=
          FileSystemEntityType.notFound ||
      await FileSystemEntity.type(target.path, followLinks: false) !=
          FileSystemEntityType.notFound) {
    throw StateError('Unexpected path in synthetic capture fixture');
  }
  final writer = await PcmWaveWriter.open(
    draft.path,
    onLimit: () => throw StateError('Unexpected synthetic limit'),
    onFailure: () => throw StateError('Cannot write synthetic PCM'),
  );
  writer.add(captureCrashPcm());
  if (stage == CaptureCrashStage.movedBeforeCommit ||
      stage == CaptureCrashStage.committedBeforeCleanup) {
    await writer.close();
    await validateWave(source);
    await captures.prepareLocalMove(
      draft,
      journal,
      source,
      previous: null,
      standalone: false,
    );
    await source.rename(target.path);
    if (stage == CaptureCrashStage.committedBeforeCleanup) {
      final storage = await Storage.open(home);
      await storage.insertCapture(
        Record(
          id: id,
          body: '',
          parentId: draft.parentId,
          createdAt: draft.createdAt,
          timezone: draft.timezone,
          offsetMinutes: draft.offsetMinutes,
          audio: '$id.wav',
          durationMs: 1000,
          transcription: 'pending',
        ),
        captures.vaultStamp(id)!,
      );
    }
  } else {
    // The real writer has sent its PCM to the OS while its WAV header remains open.
    final deadline = DateTime.now().add(const Duration(seconds: 4));
    while (await source.length() != 44 + captureCrashPcmBytes) {
      if (DateTime.now().isAfter(deadline)) {
        throw StateError('PCM did not reach the file');
      }
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    if (stage == CaptureCrashStage.partialSample) {
      // Inject a partial write through a separate descriptor, then kill the
      // writer process with the same unfinalized header as an abrupt stop.
      await source.writeAsBytes([0xd7], mode: FileMode.append, flush: true);
    }
  }
  stdout.writeln('$token/${stage.name}');
  await stdout.flush();
  await Future<void>.delayed(const Duration(seconds: 20));
  exit(74); // Parent should have killed this exact child before the deadline.
}
