// Backup payloads deliberately contain raw user fields only. Derived caches are
// never decoded here, including when a legacy archive contains damaged caches.
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:archive/archive_io.dart';
import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';
import 'package:uuid/uuid.dart';

import '../domain/record.dart';
import 'capture_store.dart';

const _incomingName = 'incoming.sqlite';
const _incomingBatchSize = 1024;
const backupChunkBytes = 4 * 1024 * 1024;
const backupManifestBytes = 16 * 1024 * 1024;
const backupEntryLimit = 1000000;
const backupAudioBytes = 3844096;
const rawKeys = [
  'id',
  'parentId',
  'body',
  'createdAt',
  'timezone',
  'offsetMinutes',
  'revision',
  'favorite',
  'audio',
  'durationMs',
  'transcript',
  'transcription',
];
final _uuid = RegExp(r'^[a-f0-9-]{36}$');
final _audio = RegExp(r'^[a-f0-9-]{36}\.wav$');
final _sha256Hex = RegExp(r'^[a-f0-9]{64}$');
Never invalidBackup() =>
    throw const NotebookException('备份无效、损坏或格式不受支持，原有记录保持不变。');
void checkBackupCancel(String work) {
  if (File(p.join(work, 'cancel')).existsSync()) {
    throw const NotebookException('操作已取消，原有记录保持不变。');
  }
}

/// Verifies the private media directory in a backup or restore worker.
String backupAudioDirectory(String home) {
  final vault = p.join(home, 'audio');
  if (FileSystemEntity.typeSync(vault, followLinks: false) !=
      FileSystemEntityType.directory) {
    throw const NotebookException('原音目录位置无效，无法继续。');
  }
  return vault;
}

File backupAudioFile(String home, String name) {
  if (!_audio.hasMatch(name)) invalidBackup();
  final path = p.join(backupAudioDirectory(home), name);
  if (FileSystemEntity.typeSync(path, followLinks: false) !=
      FileSystemEntityType.file) {
    throw const NotebookException('原音文件缺失或位置无效，无法继续。');
  }
  return File(path);
}

Map<String, dynamic> rawJson(Record r) => {
  'id': r.id,
  'parentId': r.parentId,
  'body': r.body,
  'createdAt': r.createdAt.toUtc().toIso8601String(),
  'timezone': r.timezone,
  'offsetMinutes': r.offsetMinutes,
  'revision': r.revision,
  'favorite': r.favorite,
  'audio': r.audio,
  'durationMs': r.durationMs,
  'transcript': r.transcript,
  'transcription': r.transcription,
};
Map<String, dynamic> rawRow(Row r) => {
  'id': r['id'],
  'parentId': r['parent_id'],
  'body': r['body'],
  'createdAt': r['created_at'],
  'timezone': r['timezone'],
  'offsetMinutes': r['offset_minutes'],
  'revision': r['revision'],
  'favorite': r['favorite'] == 1,
  'audio': r['audio'],
  'durationMs': r['duration_ms'],
  'transcript': r['transcript'],
  'transcription': r['transcription'],
};
Record rawRecord(Map<String, dynamic> j) {
  if (j.keys.length != rawKeys.length || !rawKeys.every(j.containsKey)) {
    invalidBackup();
  }
  final r = Record.fromJson({
    ...j,
    'organization': null,
    'organizationRevision': null,
  });
  if (!_uuid.hasMatch(r.id) ||
      (r.parentId != null && !_uuid.hasMatch(r.parentId!)) ||
      r.body.length > 100000 ||
      r.revision < 1 ||
      r.offsetMinutes.abs() > 840 ||
      r.timezone.length > 100 ||
      r.durationMs < 0 ||
      r.durationMs > 120000 ||
      (r.transcript?.length ?? 0) > 100000 ||
      !const [
        'none',
        'pending',
        'running',
        'done',
        'failed',
        'stale',
      ].contains(r.transcription) ||
      (r.audio == null
          ? r.body.trim().isEmpty || r.durationMs != 0
          : !_audio.hasMatch(r.audio!))) {
    invalidBackup();
  }
  return r;
}

String _fingerprint(String recordJson, Object? audio) =>
    sha256.convert(utf8.encode(recordJson + jsonEncode(audio))).toString();
Future<String> fileHash(File f) async =>
    (await sha256.bind(f.openRead()).first).toString();
Database openIncoming(String work) =>
    _openIncomingDatabase(p.join(work, _incomingName));

Database _openIncomingDatabase(String path) {
  final db = sqlite3.open(path);
  // This database contains disposable staging data, never originals.
  db.execute('PRAGMA synchronous=OFF');
  db.execute('PRAGMA journal_mode=MEMORY');
  return db;
}

void createIncoming(Database db) {
  db.execute(
    'CREATE TABLE incoming (id TEXT PRIMARY KEY,parent TEXT,json TEXT NOT NULL, fingerprint TEXT NOT NULL, previous TEXT,legacy TEXT,audio TEXT UNIQUE, hash TEXT,audio_bytes INTEGER,duration_ms INTEGER NOT NULL,new_audio TEXT,new_audio_stamp TEXT,mapped TEXT,insert_row INTEGER NOT NULL DEFAULT 0)',
  );
  db.execute('CREATE INDEX incoming_parent ON incoming(parent,id)');
}

Iterable<String> incomingFingerprints(Row row) =>
    [row['fingerprint'], row['previous'], row['legacy']].whereType<String>();

Iterable<Row> incomingPages(
  Database db, {
  bool rootsOnly = false,
  bool childrenOnly = false,
}) sync* {
  var last = '';
  final clause = rootsOnly
      ? 'AND parent IS NULL'
      : childrenOnly
      ? 'AND parent IS NOT NULL'
      : '';
  while (true) {
    final rows = db.select(
      'SELECT * FROM incoming WHERE id > ? $clause ORDER BY id LIMIT 16',
      [last],
    );
    if (rows.isEmpty) break;
    for (final row in rows) {
      last = row['id'] as String;
      yield row;
    }
  }
}

Future<int> encodeBackup(
  String snapshot,
  String home,
  String work,
  String output,
  SendPort progress,
) async {
  final db = sqlite3.open(snapshot, mode: OpenMode.readOnly);
  final encoder = ZipFileEncoder();
  var opened = false;
  try {
    final count = db.select('SELECT count(*) n FROM records').first['n'] as int;
    final audioCount =
        db
                .select(
                  'SELECT count(*) n FROM records WHERE audio IS NOT NULL',
                )
                .first['n']
            as int;
    // At most one audio and two chunk entries per record. The metadata itself
    // is bounded independently so every successful export is readable by v2.
    if (audioCount + (count + 255) ~/ 256 * 2 + 1 > backupEntryLimit) {
      invalidBackup();
    }
    encoder.create(output, level: ZipFileEncoder.store);
    opened = true;
    final chunks = <Map<String, dynamic>>[];
    // false reserves a name from a source row that has yet to be written.
    final audioNames = <String, bool>{};
    var reservedSourceNames = false;
    var envelopes = <Map<String, dynamic>>[];
    var bytes = 2, done = 0, chunk = 0, descriptorBytes = 1024;
    String archiveAudioName(String original, String id) {
      if (audioNames[original] != true) {
        audioNames[original] = true;
        return original;
      }
      // Version 2 requires an entry per record. Keep aliases stable between
      // identical exports and reserve later source names in one scan.
      if (!reservedSourceNames) {
        final statement = db.prepare(
          'SELECT audio FROM records WHERE audio IS NOT NULL',
        );
        try {
          final media = statement.selectCursor();
          var scanned = 0;
          while (media.moveNext()) {
            if (++scanned % 128 == 0) checkBackupCancel(work);
            audioNames.putIfAbsent(
              media.current['audio'] as String,
              () => false,
            );
          }
          reservedSourceNames = true;
        } finally {
          statement.close();
        }
      }
      for (var attempt = 0; ; attempt++) {
        checkBackupCancel(work);
        final alias =
            '${const Uuid().v5(Namespace.url.value, 'nianxia:backup-v2:audio:$id:$attempt')}.wav';
        if (audioNames.containsKey(alias)) continue;
        audioNames[alias] = true;
        return alias;
      }
    }

    Future<void> flush() async {
      if (envelopes.isEmpty) return;
      final name = 'chunks/${chunk.toString().padLeft(8, '0')}.json';
      final payload = utf8.encode(jsonEncode(envelopes));
      final text = utf8.encode(
        envelopes
            .map((e) {
              final j = e['record'] as Map;
              return '${j['createdAt']} (${j['timezone']})\n${j['body']}\n${j['parentId'] == null ? '' : '追加到 ${j['parentId']}\n'}';
            })
            .join('\n'),
      );
      if (payload.length > backupChunkBytes || text.length > backupChunkBytes) {
        invalidBackup();
      }
      final textName = 'text/${chunk.toString().padLeft(8, '0')}.txt';
      final descriptor = {
        'path': name,
        'bytes': payload.length,
        'sha256': sha256.convert(payload).toString(),
        'records': envelopes.length,
        'text': {
          'path': textName,
          'bytes': text.length,
          'sha256': sha256.convert(text).toString(),
        },
      };
      descriptorBytes += utf8.encode(jsonEncode(descriptor)).length + 1;
      if (descriptorBytes > backupManifestBytes) invalidBackup();
      chunks.add(descriptor);
      encoder.addArchiveFile(
        ArchiveFile.bytes(name, payload)..compression = CompressionType.none,
      );
      encoder.addArchiveFile(
        ArchiveFile.bytes(textName, text)..compression = CompressionType.none,
      );
      envelopes = [];
      bytes = 2;
      chunk++;
    }

    var last = '';
    while (true) {
      final rows = db.select(
        'SELECT id,parent_id,body,created_at,timezone,offset_minutes,revision,favorite,audio,duration_ms,transcript,transcription FROM records WHERE id > ? ORDER BY id LIMIT 128',
        [last],
      );
      if (rows.isEmpty) break;
      for (final row in rows) {
        checkBackupCancel(work);
        final j = rawRow(row);
        final r = rawRecord(j);
        last = r.id;
        Map<String, dynamic>? meta;
        if (r.parentId != null &&
            db.select(
              'SELECT id FROM records WHERE id=? AND parent_id IS NULL',
              [r.parentId],
            ).isEmpty) {
          invalidBackup();
        }
        if (r.audio case final audio?) {
          final f = backupAudioFile(home, audio);
          if (await validateWave(f) != r.durationMs) invalidBackup();
          final name = archiveAudioName(audio, r.id);
          j['audio'] = name;
          meta = {
            'name': name,
            'bytes': await f.length(),
            'sha256': await fileHash(f),
          };
          await encoder.addFile(f, 'audio/$name', ZipFileEncoder.store);
        }
        final envelope = {'record': j, 'audio': meta};
        final size = utf8.encode(jsonEncode(envelope)).length + 1;
        if (size + 2 > backupChunkBytes) invalidBackup();
        if (envelopes.length >= 256 || bytes + size > backupChunkBytes) {
          await flush();
        }
        envelopes.add(envelope);
        bytes += size;
        done++;
        if (done % 64 == 0 || done == count) progress.send(done / count);
      }
    }
    await flush();
    final manifest = utf8.encode(
      jsonEncode({
        'format': 'nianxia',
        'version': 2,
        'minimumReader': 2,
        'records': count,
        'audio': audioCount,
        'chunks': chunks,
      }),
    );
    if (manifest.length > backupManifestBytes ||
        chunk * 2 + audioCount + 1 > backupEntryLimit) {
      invalidBackup();
    }
    encoder.addArchiveFile(
      ArchiveFile.bytes('manifest.json', manifest)
        ..compression = CompressionType.none,
    );
    checkBackupCancel(work);
    await encoder.close();
    opened = false;
    return count;
  } finally {
    try {
      if (opened) await encoder.close();
    } finally {
      db.close();
    }
  }
}

Future<int> decodeBackup(String source, String work, SendPort progress) async {
  final partial = File(p.join(work, 'incoming.partial.sqlite'));
  final destination = p.join(work, _incomingName);
  if ([partial.path, destination].any(
    (path) =>
        FileSystemEntity.typeSync(path, followLinks: false) !=
        FileSystemEntityType.notFound,
  )) {
    invalidBackup();
  }
  final db = _openIncomingDatabase(partial.path);
  final int count;
  try {
    count = await _decodeBackup(source, work, progress, db);
  } finally {
    db.close();
  }
  // Only fully verified work becomes visible to restore preparation.
  checkBackupCancel(work);
  if (FileSystemEntity.typeSync(destination, followLinks: false) !=
      FileSystemEntityType.notFound) {
    invalidBackup();
  }
  await partial.rename(destination);
  return count;
}

Future<int> _decodeBackup(
  String source,
  String work,
  SendPort progress,
  Database db,
) async {
  final input = InputFileStream(source);
  try {
    createIncoming(db);
    final length = await File(source).length();
    final entrySizes = <String, int>{};
    var total = 0;
    for (final h in ZipDirectory().headers(input, verify: true, files: false)) {
      checkBackupCancel(work);
      final name = h.filename;
      final allowed =
          name == 'manifest.json' ||
          name == 'records.txt' ||
          RegExp(r'^audio/[a-f0-9-]{36}\.wav$').hasMatch(name) ||
          RegExp(r'^(chunks/[0-9]{8}\.json|text/[0-9]{8}\.txt)$')
              .hasMatch(name);
      final limit = name.startsWith('audio/')
          ? backupAudioBytes
          : name == 'manifest.json' || name == 'records.txt'
          ? backupManifestBytes
          : backupChunkBytes;
      total += h.uncompressedSize;
      final mode = (h.externalFileAttributes >> 16) & 0xf000;
      if (entrySizes.length >= backupEntryLimit ||
          entrySizes.containsKey(name) ||
          !allowed ||
          h.compressionMethod != 0 ||
          h.compressedSize < 0 ||
          h.uncompressedSize < 0 ||
          h.compressedSize != h.uncompressedSize ||
          h.generalPurposeBitFlag & 1 != 0 ||
          !const [0, 0x8000].contains(mode) ||
          h.uncompressedSize > limit ||
          total > length) {
        invalidBackup();
      }
      entrySizes[name] = h.uncompressedSize;
    }
    if (!entrySizes.containsKey('manifest.json')) invalidBackup();
    var extracted = 0;
    Future<void> extract(ZipFileHeader header) async {
      checkBackupCancel(work);
      // A later ZIP pass must honor the names and sizes accepted at preflight.
      if (entrySizes[header.filename] != header.uncompressedSize ||
          header.compressionMethod != 0 ||
          header.compressedSize != header.uncompressedSize) {
        invalidBackup();
      }
      final entry = header.file;
      // Check the local header as well as the central directory. Only STORE
      // payloads are allowed, even if the two headers disagree about encoding.
      if (entry == null ||
          entry.flags & 1 != 0 ||
          entry.compressionMethod != CompressionType.none ||
          entry.unsupportedMethod != null) {
        invalidBackup();
      }
      entry.verify = true;
      entry.throwOnError = true;
      final dest = File(p.join(work, header.filename));
      final parent = dest.parent;
      await parent.create(recursive: true);
      if (FileSystemEntity.typeSync(parent.path, followLinks: false) !=
              FileSystemEntityType.directory ||
          FileSystemEntity.typeSync(dest.path, followLinks: false) !=
              FileSystemEntityType.notFound) {
        invalidBackup();
      }
      final out = OutputFileStream(dest.path);
      try {
        entry.decompress(out); // Size + CRC checked by the verified reader.
      } finally {
        await out.close();
      }
      if (FileSystemEntity.typeSync(dest.path, followLinks: false) !=
              FileSystemEntityType.file ||
          await dest.length() != header.uncompressedSize) {
        invalidBackup();
      }
      progress.send(++extracted / entrySizes.length * 0.4);
    }

    // Keep only one ZIP header alive at a time, never an Archive for the whole
    // notebook. Read the manifest before writing any note or audio payload.
    for (final h in ZipDirectory().headers(input, verify: true)) {
      if (h.filename == 'manifest.json') {
        await extract(h);
        break;
      }
    }
    final manifest = jsonDecode(
      await File(p.join(work, 'manifest.json')).readAsString(),
    ) as Map<String, dynamic>;
    if (manifest['format'] != 'nianxia') invalidBackup();
    final version = manifest['version'];
    final referenced = <String>{'manifest.json'};
    if (version == 1) {
      if (length > 512 * 1024 * 1024 ||
          manifest['records'] is! List ||
          manifest['audio'] is! Map ||
          (manifest['records'] as List).length > 10000) {
        invalidBackup();
      }
      if (entrySizes.containsKey('records.txt')) referenced.add('records.txt');
    } else if (version == 2) {
      if (manifest['minimumReader'] != 2 ||
          manifest['records'] is! int ||
          manifest['audio'] is! int ||
          manifest['chunks'] is! List) {
        invalidBackup();
      }
      for (final meta in manifest['chunks'] as List) {
        if (meta is! Map || meta['text'] is! Map) invalidBackup();
        final chunk = meta['path'], text = (meta['text'] as Map)['path'];
        if (chunk is! String ||
            text is! String ||
            !RegExp(r'^chunks/[0-9]{8}\.json$').hasMatch(chunk) ||
            !RegExp(r'^text/[0-9]{8}\.txt$').hasMatch(text) ||
            !referenced.add(chunk) ||
            !referenced.add(text)) {
          invalidBackup();
        }
      }
    } else {
      invalidBackup();
    }
    if (!referenced.every(entrySizes.containsKey)) invalidBackup();
    for (final h in ZipDirectory().headers(input, verify: true)) {
      checkBackupCancel(work);
      if (h.filename != 'manifest.json' &&
          referenced.contains(h.filename)) {
        await extract(h);
      }
    }
    var count = 0, audioCount = 0;
    void add(
      Map<String, dynamic> raw,
      Object? meta, {
      Map<String, dynamic>? legacy,
    }) {
      checkBackupCancel(work);
      final r = rawRecord(raw);
      String? hash;
      int? audioBytes;
      if (r.audio != null) {
        if (meta is! Map ||
            meta['bytes'] is! int ||
            meta['sha256'] is! String ||
            (version == 2 && meta['name'] != r.audio)) {
          invalidBackup();
        }
        final name = 'audio/${r.audio}';
        hash = meta['sha256'] as String;
        audioBytes = meta['bytes'] as int;
        if (!_sha256Hex.hasMatch(hash) ||
            entrySizes[name] != audioBytes ||
            !referenced.add(name)) {
          invalidBackup();
        }
        audioCount++;
      } else if (meta != null) {
        invalidBackup();
      }
      final v2Meta = meta == null
          ? null
          : {'name': r.audio, 'bytes': audioBytes, 'sha256': hash};
      // Keep record and parent identity. WAV bytes, rather than the archive
      // path, identify the audio. Transient transcription state is not content.
      final parsed = rawJson(r);
      final normalized = jsonEncode(parsed);
      final identity = hash == null && r.transcription == 'none'
          ? normalized
          : jsonEncode({...parsed, 'audio': null, 'transcription': 'none'});
      final serialized = jsonEncode(raw);
      db.execute(
        'INSERT INTO incoming(id,parent,json,fingerprint,previous,legacy,audio,hash,audio_bytes,duration_ms) VALUES(?,?,?,?,?,?,?,?,?,?)',
        [
          r.id,
          r.parentId,
          normalized,
          _fingerprint(identity, hash == null ? null : {'sha256': hash}),
          hash == null && identity == serialized
              ? null
              : _fingerprint(serialized, v2Meta),
          legacy == null ? null : _fingerprint(jsonEncode(legacy), meta),
          r.audio,
          hash,
          audioBytes,
          r.durationMs,
        ],
      );
      // Bound the staging transaction's working set. The partial database
      // stays private to this decoder across batch commits.
      if (++count % _incomingBatchSize == 0) {
        db.execute('COMMIT');
        db.execute('BEGIN');
      }
    }

    // Normalize each row once, then validate the complete graph and media
    // references before letting the ZIP reader write any audio.
    db.execute('BEGIN');
    if (version == 1) {
      final rows = manifest['records'] as List;
      final audio = manifest['audio'] as Map;
      for (final value in rows) {
        final legacy = Map<String, dynamic>.from(value as Map);
        final raw = {for (final k in rawKeys) k: legacy[k]};
        add(raw, audio[raw['audio']], legacy: legacy);
      }
      if (audio.length != audioCount) invalidBackup();
    } else {
      Future<File> verified(Map meta) async {
        final path = meta['path'] as String;
        final file = File(p.join(work, path));
        if (entrySizes[path] != meta['bytes'] ||
            await file.length() != meta['bytes'] ||
            await fileHash(file) != meta['sha256']) {
          invalidBackup();
        }
        return file;
      }
      for (final value in manifest['chunks'] as List) {
        checkBackupCancel(work);
        final meta = value as Map;
        final chunk = await verified(meta);
        await verified(meta['text'] as Map);
        final rows = jsonDecode(await chunk.readAsString());
        if (rows is! List ||
            rows.isEmpty ||
            rows.length > 256 ||
            rows.length != meta['records']) {
          invalidBackup();
        }
        for (final value in rows) {
          if (value is! Map ||
              value.length != 2 ||
              value['record'] is! Map<String, dynamic>) {
            invalidBackup();
          }
          add(value['record'] as Map<String, dynamic>, value['audio']);
        }
      }
      if (count != manifest['records'] || audioCount != manifest['audio']) {
        invalidBackup();
      }
    }
    if (referenced.length != entrySizes.length) invalidBackup();
    if (db
        .select(
          'SELECT c.id FROM incoming c LEFT JOIN incoming p ON c.parent=p.id WHERE c.parent IS NOT NULL AND (p.id IS NULL OR p.parent IS NOT NULL) LIMIT 1',
        )
        .isNotEmpty) {
      invalidBackup();
    }
    // Extraction checks ZIP CRC and actual length. Restore preparation checks
    // WAV duration and the archive digest against the final vault file.
    if (audioCount != 0) {
      for (final h in ZipDirectory().headers(input, verify: true)) {
        checkBackupCancel(work);
        if (h.filename.startsWith('audio/')) await extract(h);
      }
    }
    if (extracted != entrySizes.length) invalidBackup();
    checkBackupCancel(work);
    db.execute('COMMIT');
    return count;
  } finally {
    await input.close();
  }
}

// Top-level isolate entry wrappers capture only sendable scalar arguments.
Future<int> runBackupCodec(List<String> arguments, SendPort progress) =>
    Isolate.run(
      () => arguments.first == 'encode'
          ? encodeBackup(
              arguments[1],
              arguments[2],
              arguments[3],
              arguments[4],
              progress,
            )
          : decodeBackup(arguments[1], arguments[2], progress),
    );
Future<String> hashBackupFile(String path) =>
    Isolate.run(() => fileHash(File(path)));
Future<int> estimateBackupSpace(
  String snapshot,
  String home, {
  bool distinctAudio = false,
  String? cancelDirectory,
}) => Isolate.run(() {
  if (cancelDirectory != null) checkBackupCancel(cancelDirectory);
  final db = sqlite3.open(snapshot, mode: OpenMode.readOnly);
  try {
    var size = File(snapshot).lengthSync() * 8 + 32 * 1024 * 1024;
    final statement = db.prepare(
      'SELECT audio,count(*) AS copies FROM records'
      ' WHERE audio IS NOT NULL GROUP BY audio',
    );
    try {
      final rows = statement.selectCursor();
      while (rows.moveNext()) {
        if (cancelDirectory != null) checkBackupCancel(cancelDirectory);
        final row = rows.current;
        final audio = backupAudioFile(home, row['audio'] as String);
        final copies = distinctAudio ? 1 : row['copies'] as int;
        size += audio.lengthSync() * copies;
      }
    } finally {
      statement.close();
    }
    return size;
  } finally {
    db.close();
  }
});
