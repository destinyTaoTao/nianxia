import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:nianxia/app/backup.dart';
import 'package:nianxia/app/notebook.dart';
import 'package:nianxia/domain/backup_operation.dart';

// Experimental adapter intentionally stays outside the production package.
// ignore: avoid_relative_lib_imports
import '../lib/age_cipher_spike.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory work;
  late AgeCipherSpike cipher;
  setUp(() async {
    work = await Directory.systemTemp.createTemp('nx-age-contract-');
    cipher = AgeCipherSpike(
      Platform.environment['NIANXIA_AGE_LIBRARY'] ?? 'tool/spikes/backup_crypto/native/target/debug/libnianxia_age_spike.dylib',
    );
  });
  tearDown(() async => work.delete(recursive: true));
  Uint8List password() => Uint8List.fromList(utf8.encode(' 中文🔒e\u0301 '));

  test(
    'staged ZIP round-trips through the native cipher and restore',
    () async {
      final source = await Notebook.open(Directory('${work.path}/source'));
      addTearDown(source.close);
      final target = await Notebook.open(Directory('${work.path}/target'));
      addTearDown(target.close);
      final original = await source.saveText('合成备份验收记录');
      final archive = await BackupService(
        source,
        cipher: cipher,
      ).exportEncrypted(passwordUtf8: password());
      expect(archive.path, endsWith('.zip.age'));
      final remaining = await archive.parent.list().toList();
      expect(remaining.map((entry) => entry.path), [archive.path]);
      final report = await BackupService(
        target,
        cipher: cipher,
      ).restore(archive, passwordUtf8: password());
      expect(report.added, 1);
      expect((await target.get(original.id))?.body, '合成备份验收记录');
    },
  );
  test('rejectWorkFactorBeforeKdf', () async {
    final input = File('${work.path}/bad')
      ..writeAsStringSync(
        'age-encryption.org/v1\n-> scrypt AAAAAAAAAAAAAAAAAAAAAA 30\nAAAA\n--- AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA\n',
      );
    await expectLater(
      cipher.decrypt(
        inputPath: input.path,
        outputPath: '${work.path}/out',
        passwordUtf8: password(),
        policy: KdfPolicy(),
        cancel: BackupCancel(),
      ),
      throwsA(
        isA<BackupCipherFailure>().having(
          (e) => e.kind,
          'kind',
          BackupCipherFailureKind.resourceLimit,
        ),
      ),
    );
    expect(cipher.lastKdfStarted, 0);
    expect(File('${work.path}/out').existsSync(), isFalse);
  });
  test('missingFinalChunkNeverReportsSuccess', () async {
    final input = File('${work.path}/plain')
      ..writeAsBytesSync(List.filled(150000, 42));
    await cipher.encrypt(
      inputPath: input.path,
      outputPath: '${work.path}/encrypted',
      passwordUtf8: password(),
      policy: KdfPolicy(writeLogN: 16),
      cancel: BackupCancel(),
    );
    final bytes = await File('${work.path}/encrypted').readAsBytes();
    final broken = File('${work.path}/broken')
      ..writeAsBytesSync(bytes.sublist(0, bytes.length - 1));
    var restored = false;
    Future<void> restoreOnlyOnSuccess() async {
      await cipher.decrypt(
        inputPath: broken.path,
        outputPath: '${work.path}/out',
        passwordUtf8: password(),
        policy: KdfPolicy(),
        cancel: BackupCancel(),
      );
      restored = true;
    }

    await expectLater(
      restoreOnlyOnSuccess(),
      throwsA(isA<BackupCipherFailure>()),
    );
    expect(restored, isFalse);
    expect(File('${work.path}/out').existsSync(), isFalse);
    expect(File('${work.path}/out.partial').existsSync(), isFalse);
  });
  test('cancelRequestedBeforeStartNeverCreatesOutput', () async {
    final input = File('${work.path}/plain')..writeAsStringSync('fixture');
    final cancel = BackupCancel()..cancel();
    await expectLater(
      cipher.encrypt(
        inputPath: input.path,
        outputPath: '${work.path}/out',
        passwordUtf8: password(),
        policy: KdfPolicy(),
        cancel: cancel,
      ),
      throwsA(
        isA<BackupCipherFailure>().having(
          (e) => e.kind,
          'kind',
          BackupCipherFailureKind.cancelled,
        ),
      ),
    );
    expect(File('${work.path}/out').existsSync(), isFalse);
  });
}
