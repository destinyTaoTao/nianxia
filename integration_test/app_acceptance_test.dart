// Public/TTS fixtures, real native models/player and SQLite; no user content.
import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio/just_audio.dart';
import 'package:nianxia/app/backup.dart';
import 'package:nianxia/app/notebook.dart';
import 'package:nianxia/data/model_store.dart';
import 'package:nianxia/data/pcm_wave.dart';
import 'package:nianxia/data/pcm_wave_writer.dart';
import 'package:nianxia/data/record_repository.dart';
import 'package:nianxia/domain/ports.dart';
import 'package:nianxia/domain/search_page.dart';
import 'package:nianxia/platform/capture_controller.dart';
import 'package:nianxia/platform/local_models.dart';
import 'package:record/record.dart';

import 'support/crowded_search.dart';
import 'support/fixture_record_platform.dart';
import 'support/isolated_validation.dart';
import 'support/timing_distribution.dart';

class _NoNetwork extends HttpOverrides {
  int attempts = 0;
  @override
  HttpClient createHttpClient(SecurityContext? context) {
    attempts++;
    throw StateError('Network forbidden during offline acceptance');
  }
}

class _PromptOnly implements Embedder {
  const _PromptOnly(this.models);
  final LocalModels models;

  @override
  Future<List<double>> embed(String text, {required bool query}) =>
      models.embed(text, query: query);
}

// Hold a real ASR result at the writeback boundary for deterministic edit/delete.
class _HeldResult implements Transcriber {
  _HeldResult(this.models);
  final LocalModels models;
  final ready = Completer<void>(), release = Completer<void>();
  @override
  Future<String> transcribe(String path) async {
    final text = await models.transcribe(path);
    ready.complete();
    await release.future;
    return text;
  }
}

// Exercise first-page latency with 1000 short rows. Like the 10k load case,
// this reuses one known vector. It tests lookup cost, not retrieval quality.
Future<Map<String, int>> _measureShortSearches(
  Notebook book,
  LocalModels models,
  Directory home,
) async {
  const size = 1000, samples = 20;
  const body = '给数据库建立索引，可以加快查询速度。';
  final vector = await models.embed(body, query: false);
  final source = RecordRepository(home);
  try {
    source.transaction(() {
      for (var i = 0; i < size; i++) {
        final record = Record(
          id: 'short-${i.toString().padLeft(4, '0')}',
          body: '项目组${(i % samples).toString().padLeft(2, '0')} $body',
          createdAt: DateTime.utc(2026).add(Duration(seconds: i)),
          timezone: 'UTC',
          offsetMinutes: 0,
        );
        source.insert(record);
        source.embedding(record.id, 1, vector);
      }
    });
  } finally {
    source.close();
  }
  await book.repository.waitForSearchIndex();
  final keyword = <int>[], withModel = <int>[];
  // Warm storage, model and query execution once. Time distinct query texts.
  final warm = await book.searchPage(SearchQuery(text: '索引'), embedder: models);
  expect(warm.entries, hasLength(40));
  expect(warm.fallbackReason, isNull);
  for (var i = 0; i < samples; i++) {
    final token = '项目组${i.toString().padLeft(2, '0')}';
    final query = SearchQuery(text: token);
    final timer = Stopwatch()..start();
    final matches = await book.searchPage(query);
    timer.stop();
    keyword.add(timer.elapsedMicroseconds);
    expect(matches.entries, hasLength(40));
    expect(matches.entries.every((hit) => hit.snippet.contains(token)), isTrue);
    timer
      ..reset()
      ..start();
    final ranked = await book.searchPage(query, embedder: models);
    timer.stop();
    withModel.add(timer.elapsedMicroseconds);
    expect(ranked.fallbackReason, isNull);
    expect(ranked.entries.first.snippet, contains(token));
  }
  return {
    'warmSearchRows': size,
    'warmSearchSamples': samples,
    ...timingDistribution('warmKeyword', keyword),
    ...timingDistribution('warmModelSearch', withModel),
  };
}

// This measures synthetic 30 s notes. Keeping a different phrase at
// the end also catches truncation that a repeated opening sentence would hide.
Future<Map<String, int>> _measureLongNote(
  Notebook book,
  LocalModels models,
  Uint8List note,
  Uint8List question,
) async {
  const bytesPerSecond = 2 * pcmSampleRate;
  const gap = bytesPerSecond ~/ 4;
  final pcm = Uint8List(30 * bytesPerSecond);
  final tail = pcm.length - question.length;
  expect(tail, greaterThanOrEqualTo(2 * (note.length + gap)));
  var copies = 0;
  for (
    var offset = 0;
    offset + note.length + gap <= tail;
    offset += note.length + gap
  ) {
    pcm.setRange(offset, offset + note.length, note);
    copies++;
  }
  pcm.setRange(tail, pcm.length, question);
  final timings = <int>[];
  for (var i = 0; i < 20; i++) {
    final draft = await book.beginCapture();
    final writer = await PcmWaveWriter.open(
      draft.path,
      onLimit: () => fail('30 s is shorter than the recording limit'),
      onFailure: () => fail('Unable to write synthetic PCM'),
    );
    try {
      writer.add(pcm);
    } finally {
      await writer.close();
    }
    final saved = await book.finishCapture(draft);
    expect(saved.durationMs, 30000);
    final timer = Stopwatch()..start();
    final accepted = await book.transcribe(saved.id, models);
    timer.stop();
    timings.add(timer.elapsedMicroseconds);
    expect(accepted, isTrue);
    final text = (await book.get(saved.id))!.transcript!;
    expect('查询速度'.allMatches(text).length, greaterThanOrEqualTo(2));
    expect(text.lastIndexOf('性能'), greaterThan(text.lastIndexOf('查询速度')));
  }
  return {
    'longFixtureDurationMs': 30000,
    'longFixtureRepeatedSentences': copies,
    'longFixtureEndsVerified': timings.length,
    ...timingDistribution('longFixtureAsr', timings),
  };
}

void main() {
  const testCase = String.fromEnvironment('VALIDATION_CASE');
  const minutes = testCase == 'offline-latency' ? 9 : 4;
  final binding = initializeIsolatedValidation();
  testWidgets('isolated offline workflow and measured search', (tester) async {
    await requireIsolatedValidation();
    if (!{
      'offline-end-to-end',
      'offline-latency',
      'performance',
    }.contains(testCase)) {
      throw StateError('No ordinary smoke substitution for this case');
    }
    await tester.pumpWidget(
      const Directionality(
        textDirection: TextDirection.ltr,
        child: Text('公开语音与合成资料隔离验收'),
      ),
    );
    final home = await Directory.systemTemp.createTemp('acceptance-synthetic-');
    final book = await Notebook.open(home);
    final store = ModelStore(
      Directory('/data/local/tmp/nianxia-models'),
      ModelSpec.parse(await rootBundle.loadString('assets/models.json')),
    );
    final models = LocalModels(store);
    final previous = HttpOverrides.current;
    final network = _NoNetwork();
    HttpOverrides.global = network;
    final nativeRecorder = RecordPlatform.instance;
    CaptureController? capture;
    final metrics = <String, num>{};
    var peakRss = ProcessInfo.currentRss;
    final rssSampler = Timer.periodic(const Duration(milliseconds: 50), (_) {
      peakRss = math.max(peakRss, ProcessInfo.currentRss);
    });
    try {
      expect(
        await store.ready('sensevoice'),
        isTrue,
      ); // pinned SHA-256 verification
      expect(await store.ready('bge'), isTrue);
      await book.setSearchModelVersion(models.searchModelVersion!);
      const notePath = '/data/local/tmp/nianxia-models/note.wav';
      const queryPath = '/data/local/tmp/nianxia-models/query.wav';
      if (testCase == 'offline-latency') {
        metrics.addAll(await _measureShortSearches(book, models, home));
        metrics.addAll(
          await _measureLongNote(
            book,
            models,
            await readPcmWave(notePath),
            await readPcmWave(queryPath),
          ),
        );
        metrics.addAll(
          await measureCrowdedSearch(models, models.searchModelVersion!),
        );
      } else if (testCase == 'offline-end-to-end') {
        final fixture = FixtureRecordPlatform(notePath);
        RecordPlatform.instance = fixture;
        capture = CaptureController(book);
        await capture.start();
        expect(capture.state, 'recording');
        final deadline = DateTime.now().add(const Duration(seconds: 10));
        while (!fixture.delivered && DateTime.now().isBefore(deadline)) {
          await tester.pump(const Duration(milliseconds: 50));
        }
        expect(fixture.delivered, isTrue);
        await capture.finish();
        expect(capture.state, 'done');
        final source = capture.saved!;
        expect((await book.records).length, 1);
        final inputPcm = await readPcmWave(notePath);
        final savedPcm = await readPcmWave(book.audioPath(source));
        expect(savedPcm, orderedEquals(inputPcm));
        expect(source.durationMs, inputPcm.length * 1000 ~/ 32000);
        metrics['fixturePcmBytesVerified'] = savedPcm.length;
        final backups = BackupService(book);
        final pendingArchive = await backups.export();
        final watch = Stopwatch()..start();
        expect(await book.transcribe(source.id, models), isTrue);
        metrics['fixtureAsrMs'] = watch.elapsedMilliseconds;
        final transcribed = (await book.get(source.id))!;
        expect(transcribed.body, contains('数据库'));
        expect(transcribed.transcript, contains('查询速度'));
        final repeated = await backups.restore(pendingArchive);
        expect(
          (repeated.added, repeated.skipped, repeated.conflicts),
          (0, 1, 0),
        );
        expect((await book.records).single.id, source.id);
        expect((await book.get(source.id))!.canonical, transcribed.canonical);
        expect(
          await readPcmWave(book.audioPath(transcribed)),
          orderedEquals(inputPcm),
        );
        await pendingArchive.delete();
        metrics['pendingBackupSkippedAfterAsr'] = repeated.skipped;
        final recognizedArchive = await backups.export();
        expect(await book.transcribe(source.id, models), isTrue);
        expect((await book.get(source.id))!.canonical, transcribed.canonical);
        final afterRetry = await backups.restore(recognizedArchive);
        expect(
          (afterRetry.added, afterRetry.skipped, afterRetry.conflicts),
          (0, 1, 0),
        );
        expect((await book.records).single.canonical, transcribed.canonical);
        expect(
          await readPcmWave(book.audioPath(transcribed)),
          orderedEquals(inputPcm),
        );
        await recognizedArchive.delete();
        metrics['recognizedBackupSkippedAfterRetry'] = afterRetry.skipped;
        final other = await book.saveText('周末准备去公园散步。');
        await book.index(source.id, models);
        await book.index(other.id, models);
        await book.repository.waitForSearchIndex();
        expect(
          (await book.searchPage(SearchQuery(text: '索引'))).entries.single.id,
          source.id,
        );
        final voiceTimer = Stopwatch()..start();
        final voiceText = await models.transcribe(queryPath);
        metrics['voiceQueryAsrUs'] = voiceTimer.elapsedMicroseconds;
        expect(voiceText, contains('数据库'));
        final voiceQuery = SearchQuery(text: voiceText);
        expect((await book.searchPage(voiceQuery)).entries, isEmpty);
        final semantic = await book.searchPage(voiceQuery, embedder: models);
        expect(semantic.fallbackReason, isNull);
        expect(semantic.entries.first.id, source.id);
        expect(semantic.entries.first.kind, MatchKind.semantic);
        final related = await book.searchPage(
          SearchQuery(text: voiceText, matchMode: SearchMatchMode.related),
          embedder: models,
        );
        expect(related.fallbackReason, isNull);
        expect(related.entries.first.id, source.id);
        expect(related.entries.first.snippet, semantic.entries.first.snippet);
        metrics['relatedRealModelQueries'] = 1;
        final localDay = transcribed.recordedLocal;
        final day = DateTime.utc(localDay.year, localDay.month, localDay.day);
        final dated = await book.searchPage(
          SearchQuery(text: voiceText, from: day, to: day),
          embedder: models,
        );
        expect(dated.fallbackReason, isNull);
        expect(dated.semanticApproximate, isFalse);
        expect(dated.entries.first.id, source.id);
        expect(dated.entries.first.snippet, semantic.entries.first.snippet);
        metrics['datedRealModelQueries'] = 1;
        final unrelated = await book.searchPage(
          SearchQuery(text: '月球上的火山如何喷发'),
          embedder: models,
        );
        expect(unrelated.fallbackReason, isNull);
        expect(unrelated.entries, isEmpty);
        final film = await book.saveText(
          '生日那卷还没冲的黑白胶卷怕拿错，我折了一圈橙色纸作标记，塞进书桌最下面那格抽屉的旧眼镜盒。空胶卷筒放在旁边，外观差不多。',
        );
        expect(await book.index(film.id, models), isTrue);
        await book.repository.waitForSearchIndex();
        final filmQuery = SearchQuery(text: '没送洗的那筒生日底片给我藏哪了？');
        final before = await book.searchPage(
          filmQuery,
          embedder: _PromptOnly(models),
        );
        expect(before.entries, isEmpty);
        expect(before.fallbackReason, isNull);
        final confirmed = await book.searchPage(filmQuery, embedder: models);
        expect(confirmed.fallbackReason, isNull);
        expect(confirmed.entries.single.id, film.id);
        expect(film.body, contains(confirmed.entries.single.snippet));
        metrics['confirmedRealModelQueries'] = 1;
        final paper = await book.saveText(
          '6 月 9 日补记。野径散步册这次送印的要求改了，封面用没有覆膜的本白粗纹纸，折线不再反光。设计稿不用重排，换掉打样单上那项就行。',
        );
        expect(await book.index(paper.id, models), isTrue);
        await book.repository.waitForSearchIndex();
        const paperWeight = '野径散步册用的粗纹纸是多重的，多少克一平方米';
        final unsupported = await book.searchPage(
          SearchQuery(text: paperWeight),
          embedder: models,
        );
        expect(unsupported.fallbackReason, isNull);
        expect(unsupported.entries, isEmpty);
        final topical = await book.searchPage(
          SearchQuery(text: paperWeight, matchMode: SearchMatchMode.related),
          embedder: models,
        );
        expect(topical.entries.first.id, paper.id);
        metrics['unsupportedFactRejected'] = 1;
        final breakfast = await book.saveText(
          '九曲桥早餐那家琳姨粥铺，今天小票上皮蛋瘦肉粥是九块五，开门后大家在左边窗口排队。',
        );
        expect(await book.index(breakfast.id, models), isTrue);
        await book.repository.waitForSearchIndex();
        const fritterPrice = '九曲桥琳姨粥铺早餐那根油条单价多少？';
        final wrongItem = await book.searchPage(
          SearchQuery(text: fritterPrice),
          embedder: models,
        );
        expect(wrongItem.fallbackReason, isNull);
        expect(wrongItem.entries, isEmpty);
        final rightItem = await book.searchPage(
          SearchQuery(text: '琳姨粥铺那碗带皮蛋和瘦肉的早餐，单点收了多少？'),
          embedder: models,
        );
        expect(rightItem.entries.first.id, breakfast.id);
        expect(rightItem.entries.first.snippet, contains('九块五'));
        final relatedReceipt = await book.searchPage(
          SearchQuery(text: fritterPrice, matchMode: SearchMatchMode.related),
          embedder: models,
        );
        expect(relatedReceipt.entries.first.id, breakfast.id);
        metrics['wrongPriceOwnerRejected'] = 1;
        final aliasReceipt = await book.saveText('青桐菜场中间柜西红柿每斤六元，称完分开装了两袋。');
        expect(await book.index(aliasReceipt.id, models), isTrue);
        await book.repository.waitForSearchIndex();
        final aliasPrice = await book.searchPage(
          SearchQuery(text: '青桐菜场中间柜的番茄一斤几元？'),
          embedder: models,
        );
        expect(aliasPrice.fallbackReason, isNull);
        expect(aliasPrice.entries.first.id, aliasReceipt.id);
        expect(aliasPrice.entries.first.snippet, contains('西红柿'));
        metrics['aliasedPriceFound'] = 1;
        final fabric = await book.saveText('莲泉布料窗口拿的蓝白斜纹涤纶布，二十一元一米，当场裁了三米。');
        expect(await book.index(fabric.id, models), isTrue);
        await book.repository.waitForSearchIndex();
        const otherFiber = '莲泉布料窗口的苎麻斜纹布一米也是21块吗？';
        final wrongFiber = await book.searchPage(
          SearchQuery(text: otherFiber),
          embedder: models,
        );
        expect(wrongFiber.entries, isEmpty);
        final topicalFiber = await book.searchPage(
          SearchQuery(text: otherFiber, matchMode: SearchMatchMode.related),
          embedder: models,
        );
        expect(topicalFiber.entries.map((hit) => hit.id), contains(fabric.id));
        final equivalentFiber = await book.searchPage(
          SearchQuery(text: '莲泉布料窗口的聚酯纤维斜纹布一米多少钱？'),
          embedder: models,
        );
        expect(equivalentFiber.entries.first.id, fabric.id);
        metrics['fiberPriceScopeVerified'] = 1;
        final operationNote = await book.saveText(
          '杉巷修理台面的缺口先刮平补腻子，腻子颜色发白。账单上这道填补总共九十五元。台面后来还刷了一遍罩面漆。',
        );
        expect(await book.index(operationNote.id, models), isTrue);
        await book.repository.waitForSearchIndex();
        const paintPrice = '杉巷修理台面涂罩面漆那一遍收多少加工费？';
        final wrongWork = await book.searchPage(
          SearchQuery(text: paintPrice),
          embedder: models,
        );
        expect(wrongWork.entries, isEmpty);
        final topicalWork = await book.searchPage(
          SearchQuery(text: paintPrice, matchMode: SearchMatchMode.related),
          embedder: models,
        );
        expect(
          topicalWork.entries.map((hit) => hit.id),
          contains(operationNote.id),
        );
        final sameWork = await book.searchPage(
          SearchQuery(text: '杉巷修理台面用腻子找平缺口收了多少钱？'),
          embedder: models,
        );
        expect(sameWork.entries.first.id, operationNote.id);
        metrics['operationPriceScopeVerified'] = 1;
        final repairReceipt = await book.saveText(
          '青橡的 M35 和 M36 两台咖啡机都更换了冲煮头密封圈。扫码付了76元。翻了小票，机器型号写的是 M35。',
        );
        expect(await book.index(repairReceipt.id, models), isTrue);
        await book.repository.waitForSearchIndex();
        const otherModel = '青橡 M36 咖啡机换冲煮头胶环多少钱？';
        final unpaidModel = await book.searchPage(
          SearchQuery(text: otherModel),
          embedder: models,
        );
        expect(unpaidModel.entries, isEmpty);
        final similarModels = await book.searchPage(
          SearchQuery(text: otherModel, matchMode: SearchMatchMode.related),
          embedder: models,
        );
        expect(
          similarModels.entries.map((hit) => hit.id),
          contains(repairReceipt.id),
        );
        final paidModel = await book.searchPage(
          SearchQuery(text: '青橡 M35 咖啡机更换冲煮头胶环花了多少钱？'),
          embedder: models,
        );
        expect(
          paidModel.entries.map((hit) => hit.id),
          contains(repairReceipt.id),
        );
        metrics['workpieceReceiptScopeVerified'] = 1;
        final player = AudioPlayer();
        try {
          await player.setFilePath(book.audioPath(transcribed));
          await player.play().timeout(const Duration(seconds: 10));
          expect(player.processingState, ProcessingState.completed);
        } finally {
          await player.dispose();
        }
        final edit = _HeldResult(models);
        final lateEdit = book.transcribe(source.id, edit);
        await edit.ready.future;
        await book.edit(
          source.id,
          '用户手动确认的正文。',
          expectedRevision: transcribed.revision,
        );
        edit.release.complete();
        expect(await lateEdit, isFalse);
        expect((await book.get(source.id))!.body, '用户手动确认的正文。');
        final deletion = _HeldResult(models);
        final lateDelete = book.transcribe(source.id, deletion);
        await deletion.ready.future;
        await book.delete(source.id);
        deletion.release.complete();
        expect(await lateDelete, isFalse);
        expect(await book.get(source.id), isNull);
        expect(
          (await book.searchPage(SearchQuery(text: '用户手动确认'))).entries,
          isEmpty,
        );
        expect(await File(book.audioPath(transcribed)).exists(), isFalse);
        metrics.addAll({
          'fixtureRecordingSaved': 1,
          'nativeAsr': 1,
          'nativeSemanticSearch': 1,
          'voiceKeywordOnlyMiss': 1,
          'unrelatedSemanticNoHit': 1,
          'nativePlaybackCompleted': 1,
          'lateEditPreserved': 1,
          'lateDeleteNotResurrected': 1,
          'microphoneIsPublicFixture': 1,
        });
      } else {
        // 10k synthetic rows, one real model vector copied as a load fixture.
        // This measures paging/runtime cost, never human retrieval quality.
        final vector = await models.embed('给数据库建立索引，可以加快查询速度。', query: false);
        final source = RecordRepository(home);
        source.transaction(() {
          for (var i = 0; i < 10000; i++) {
            final r = Record(
              id: 'synthetic-${i.toString().padLeft(5, '0')}',
              body: 'marker 数据库索引 $i ${'长正文'.padRight(1000, '文')}',
              createdAt: DateTime.utc(2026),
              timezone: 'UTC',
              offsetMinutes: 0,
            );
            source.insert(r);
            source.embedding(r.id, 1, vector);
          }
        });
        source.close();
        final cold = Stopwatch()..start();
        await book.repository.waitForSearchIndex();
        metrics['indexBuildMs'] = cold.elapsedMilliseconds;
        peakRss = math.max(peakRss, ProcessInfo.currentRss);
        final samples = <int>[];
        for (var i = 0; i < 20; i++) {
          final watch = Stopwatch()..start();
          final result = await book.searchPage(SearchQuery(text: 'marker'));
          expect(result.entries.length, 40);
          samples.add(watch.elapsedMicroseconds);
          peakRss = math.max(peakRss, ProcessInfo.currentRss);
        }
        samples.sort();
        metrics['keywordFirstPageP95Us'] =
            samples[(samples.length * .95).ceil() - 1];
        final semanticQuery = SearchQuery(text: '怎样优化数据库的查询性能');
        expect((await book.searchPage(semanticQuery)).entries, isEmpty);
        final semantic = Stopwatch()..start();
        final result = await book.searchPage(semanticQuery, embedder: models);
        expect(result.entries, isNotEmpty);
        expect(result.fallbackReason, isNull);
        expect(result.entries.first.kind, MatchKind.semantic);
        metrics['modelQueryFirstPageMs'] = semantic.elapsedMilliseconds;
        metrics['modelQuerySemanticHit'] = 1;
        metrics['sampledProcessRssBytes'] = math.max(
          peakRss,
          ProcessInfo.currentRss,
        );
        metrics['sourceRows'] = 10000;
        metrics['samples'] = samples.length;
      }
      metrics['sampledFullProcessRssBytes'] = math.max(
        peakRss,
        ProcessInfo.currentRss,
      );
      metrics['verifiedModelBytes'] = store.models.fold<int>(
        0,
        (total, model) =>
            total + model.files.fold<int>(0, (sum, asset) => sum + asset.bytes),
      );
      var sourceBytes = 0, cacheBytes = 0;
      await for (final entity in home.list(
        recursive: true,
        followLinks: false,
      )) {
        if (entity is! File) continue;
        final name = entity.path.substring(home.path.length + 1);
        if (name.startsWith('records.sqlite') || name.startsWith('audio/')) {
          sourceBytes += await entity.length();
        } else {
          cacheBytes += await entity.length();
        }
      }
      metrics['sourceDiskBytes'] = sourceBytes;
      metrics['derivedAndTemporaryDiskBytes'] = cacheBytes;
      metrics['dartNetworkAttempts'] = network.attempts;
      expect(network.attempts, 0);
      binding.reportData = validationResult(passed: true, metrics: metrics);
    } catch (_) {
      binding.reportData = validationResult(passed: false);
      rethrow;
    } finally {
      rssSampler.cancel();
      capture?.dispose();
      RecordPlatform.instance = nativeRecorder;
      await models.close();
      store.dispose();
      await book.close();
      HttpOverrides.global = previous;
      await home.delete(recursive: true);
    }
  }, timeout: const Timeout(Duration(minutes: minutes)));
}
