import 'dart:io';
import 'dart:isolate';

import 'package:nianxia/data/backup_codec.dart';
import 'package:nianxia/data/record_repository.dart';
import 'package:nianxia/data/restore_store.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

enum RestoreCrashStage { prepared, transaction, committed }

const restoreCrashRootPrefix = 'nx-backup-restore-crash-';
const restoreCrashOwner = 'restore-crash-owner';
const restoreCrashReady = 'restore-crash-ready';
const restoreCrashLibrary = 'notebook';
const restoreCrashArchive = 'fixture.zip';

Future<void> main(List<String> args) async {
  if (args.length != 3) throw ArgumentError('Expected root, stage and nonce');
  final root = Directory(await Directory(args[0]).resolveSymbolicLinks());
  final temp = await Directory.systemTemp.resolveSymbolicLinks();
  final stage = RestoreCrashStage.values.byName(args[1]);
  final token = args[2];
  final owner = File(p.join(root.path, restoreCrashOwner));
  final library = Directory(p.join(root.path, restoreCrashLibrary));
  final archive = File(p.join(root.path, restoreCrashArchive));
  if (p.dirname(root.path) != temp ||
      !p.basename(root.path).startsWith(restoreCrashRootPrefix) ||
      !RegExp(r'^[0-9a-f-]{36}$').hasMatch(token) ||
      FileSystemEntity.typeSync(owner.path, followLinks: false) !=
          FileSystemEntityType.file ||
      await owner.readAsString() != token ||
      FileSystemEntity.typeSync(library.path, followLinks: false) !=
          FileSystemEntityType.directory ||
      FileSystemEntity.typeSync(archive.path, followLinks: false) !=
          FileSystemEntityType.file) {
    throw StateError('Expected an owned synthetic restore fixture');
  }
  Never checkpoint() {
    final ready = p.join(root.path, restoreCrashReady);
    final partial = File('$ready.partial')
      ..writeAsStringSync('$token/${stage.name}', flush: true);
    partial.renameSync(ready);
    sleep(const Duration(seconds: 20));
    exit(74); // The parent should have killed this exact child.
  }

  await reachRestoreCrashCheckpoint(library, archive, stage, checkpoint);
}

Future<void> reachRestoreCrashCheckpoint(
  Directory library,
  File archive,
  RestoreCrashStage stage,
  Never Function() checkpoint,
) async {
  final incoming = await Directory(p.join(library.path, 'imports')).create();
  final work = await incoming.createTemp('restore-');
  final progress = ReceivePort();
  try {
    if (await decodeBackup(archive.path, work.path, progress.sendPort) != 2) {
      throw StateError('Unexpected archive row count');
    }
  } finally {
    progress.close();
  }
  final repository = RecordRepository(library);
  try {
    final restore = RestoreStore(repository, library);
    await restore.prepare(work.path, null);
    if (stage == RestoreCrashStage.prepared) checkpoint();
    if (stage == RestoreCrashStage.transaction) {
      repository.db.createFunction(
        functionName: 'restore_crash_checkpoint',
        argumentCount: const AllowedArgumentCount(0),
        function: (_) => checkpoint(),
      );
      repository.db.execute('''
        CREATE TEMP TRIGGER pause_after_child_insert AFTER INSERT ON records
        WHEN NEW.parent_id IS NOT NULL
        BEGIN
          SELECT restore_crash_checkpoint();
        END
      ''');
    }
    final report = restore.merge(work.path);
    if (stage != RestoreCrashStage.committed ||
        report.added != 2 ||
        report.conflicts != 1) {
      throw StateError('Unexpected restore checkpoint');
    }
    checkpoint();
  } finally {
    repository.close();
  }
}
