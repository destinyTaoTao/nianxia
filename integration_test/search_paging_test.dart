import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nianxia/app/notebook.dart';
import 'package:nianxia/data/model_store.dart';
import 'package:nianxia/data/record_repository.dart';
import 'package:nianxia/domain/ports.dart';
import 'package:nianxia/domain/search_page.dart';
import 'package:nianxia/platform/local_models.dart';
import 'package:path/path.dart' as p;

import 'support/isolated_validation.dart';

class _NoNetwork extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) =>
      throw StateError('此合成检索验证禁止网络');
}

class _FixtureEmbedding implements Embedder {
  @override
  Future<List<double>> embed(String text, {required bool query}) async => [
    1,
    0,
  ];
}

class _HeldModelReadiness extends ModelStore {
  _HeldModelReadiness(Directory home) : super(home, const []);

  final entered = Completer<void>();
  final release = Completer<bool>();
  int specLookups = 0;

  @override
  Future<bool> ready(String id) {
    entered.complete();
    return release.future;
  }

  @override
  ModelSpec spec(String id) {
    specLookups++;
    return super.spec(id);
  }
}

Future<int> _checkCancelledInference(Notebook book, Directory home) async {
  final store = _HeldModelReadiness(Directory(p.join(home.path, 'models')));
  final runtime = LocalModels(store);
  try {
    final token = SearchCancellation();
    final query = SearchQuery(text: 'marker');
    final request = book.searchPage(
      query,
      embedder: runtime,
      cancellation: token,
    );
    await store.entered.future;
    final cancelled = expectLater(
      request.timeout(const Duration(seconds: 1)),
      throwsA(same(SearchCancellation.error)),
    );
    final watch = Stopwatch()..start();
    token.cancel();
    await cancelled;
    watch.stop();
    final drained = runtime.queue.run(() async {});
    store.release.complete(true);
    await drained;
    expect(store.specLookups, 0);
    expect((await book.searchPage(query, limit: 1)).knownTotal, 10001);
    return watch.elapsedMicroseconds;
  } finally {
    if (!store.release.isCompleted) store.release.complete(false);
    await runtime.close();
  }
}

void main() {
  final binding = initializeIsolatedValidation();
  testWidgets('独立应用10001条同分摘要分页与代际重置', (tester) async {
    await requireIsolatedValidation();
    final previous = HttpOverrides.current;
    HttpOverrides.global = _NoNetwork();
    await tester.pumpWidget(
      const Directionality(
        textDirection: TextDirection.ltr,
        child: Text('摘要分页隔离验证'),
      ),
    );
    final home = await Directory.systemTemp.createTemp('paging-synthetic-');
    final book = await Notebook.open(home);
    const evidenceId = '00000000-0000-4000-8000-000000010000';
    final evidenceBody = '${'　 ' * 90}${'🔒' * 80}xmarker synthetic 10000';
    try {
      final fixture = RecordRepository(home);
      fixture.db.execute('BEGIN');
      final insert = fixture.db.prepare(
        'INSERT INTO records(id,parent_id,body,created_at,timezone,offset_minutes,revision,favorite,audio,duration_ms,transcript,transcription) VALUES(?,NULL,?,?,\'UTC\',0,1,0,NULL,0,NULL,\'none\')',
      );
      try {
        for (var i = 0; i < 10001; i++) {
          insert.execute([
            '00000000-0000-4000-8000-${i.toString().padLeft(12, '0')}',
            i == 10000
                ? evidenceBody
                : 'marker synthetic $i ${List.filled(16, '正文🔒').join()}',
            '2026-11-14T00:00:00.000Z',
          ]);
        }
        fixture.db.execute('COMMIT');
      } finally {
        insert.close();
        fixture.close();
      }
      final preparing = Stopwatch()..start();
      await book.repository.waitForSearchIndex();
      preparing.stop();
      final query = SearchQuery(text: 'marker');
      var peakRss = ProcessInfo.currentRss;
      var maxGap = 0;
      final clock = Stopwatch()..start();
      var last = 0;
      final timer = Timer.periodic(const Duration(milliseconds: 20), (_) {
        final rss = ProcessInfo.currentRss;
        if (rss > peakRss) peakRss = rss;
        final now = clock.elapsedMilliseconds;
        if (now - last > maxGap) maxGap = now - last;
        last = now;
      });
      final watch = Stopwatch()..start();
      var page = await book.searchPage(query);
      final firstMs = watch.elapsedMilliseconds;
      final firstCursor = page.next;
      final seen = <String>{};
      var count = 0, maxBytes = 0, pages = 0, evidenceChecked = 0;
      try {
        while (true) {
          expect(page.reset, isFalse);
          expect(page.entries.length, lessThanOrEqualTo(40));
          for (final entry in page.entries) {
            expect(seen.add(entry.id), isTrue);
            expect(entry.title.runes.length, lessThanOrEqualTo(120));
            expect(entry.snippet.runes.length, lessThanOrEqualTo(150));
            expect(entry.toMap().containsKey('body'), isFalse);
            if (entry.id == evidenceId) {
              expect(entry.snippet, contains('marker synthetic 10000'));
              expect(evidenceBody, contains(entry.snippet));
              expect(utf8.decode(utf8.encode(entry.snippet)), entry.snippet);
              evidenceChecked++;
            }
          }
          final bytes = utf8.encode(jsonEncode(page.toMap())).length;
          if (bytes > maxBytes) maxBytes = bytes;
          count += page.entries.length;
          pages++;
          if (page.next == null) break;
          page = await book.searchPage(query, after: page.next);
        }
      } finally {
        timer.cancel();
      }
      final allMs = watch.elapsedMilliseconds;
      expect(count, 10001);
      expect(pages, 251);
      expect(evidenceChecked, 1);
      await book.edit(seen.first, 'edited marker', expectedRevision: 1);
      expect((await book.searchPage(query, after: firstCursor)).reset, isTrue);

      const ticketBody = '🔒工单 ＫＢ\u2011５１２\u00a0３\u202f０００';
      final ticket = await book.saveText(ticketBody);
      await book.repository.waitForSearchIndex();
      final ticketPage = await book.searchPage(
        SearchQuery(text: 'KB-512 3 000'),
      );
      expect(ticketPage.fallbackReason, isNull);
      expect(ticketPage.knownTotal, 1);
      expect(ticketPage.entries.single.id, ticket.id);
      expect(ticketPage.entries.single.kind, MatchKind.keyword);
      expect(ticketPage.entries.single.snippet, ticketBody);

      const clue = '录音失败恢复完成，已核对文件和原记录。';
      final longBody = '${'🔒这是一段常规说明。' * 35}\n$clue';
      final saved = await book.saveText(longBody);
      final embedder = _FixtureEmbedding();
      expect(await book.index(saved.id, embedder), isTrue);
      await book.repository.waitForSearchIndex();
      final semantic = await book.searchPage(
        SearchQuery(text: '录音失败恢复进展怎样'),
        embedder: embedder,
      );
      expect(semantic.entries.single.id, saved.id);
      expect(semantic.entries.single.kind, MatchKind.semantic);
      expect(semantic.entries.single.snippet, contains(clue));
      expect(longBody, contains(semantic.entries.single.snippet));
      expect(
        semantic.entries.single.snippet.runes.length,
        lessThanOrEqualTo(150),
      );

      final scratchRoot = Directory(p.join(home.path, 'search-pages'));
      final active = scratchRoot.listSync().whereType<Directory>().single;
      final outside = await Directory(p.join(home.path, 'outside-paging'))
          .create();
      final sameName = await Directory(
        p.join(outside.path, p.basename(active.path)),
      ).create();
      final retained = await File(p.join(sameName.path, 'retained.txt'))
          .writeAsString('retained');
      final parked = await scratchRoot.rename(
        p.join(home.path, 'parked-search-pages'),
      );
      final redirected = await Link(scratchRoot.path).create(outside.path);
      await expectLater(
        book.searchPage(query),
        throwsA(isA<NotebookException>()),
      );
      expect(await retained.readAsString(), 'retained');
      expect(await book.get(saved.id), isNotNull);
      await redirected.delete();
      await parked.rename(scratchRoot.path);
      final cancelledInferenceUs = await _checkCancelledInference(book, home);
      binding.reportData = validationResult(
        passed: true,
        metrics: {
          'records': count,
          'pages': pages,
          'originalExcerptChecked': evidenceChecked,
          'compatibilitySeparatorsChecked': 1,
          'semanticExcerptChecked': 1,
          'rankScratchRecoveryChecked': 1,
          'cancelledInferenceChecked': 1,
          'cancelledInferenceUs': cancelledInferenceUs,
          'indexPreparationMs': preparing.elapsedMilliseconds,
          'firstPageMs': firstMs,
          'allPagesMs': allMs,
          'maxPagePayloadBytes': maxBytes,
          'sampledProcessPeakRss': peakRss,
          'mainTimerMaxGapMs': maxGap,
        },
      );
    } catch (_) {
      binding.reportData = validationResult(passed: false);
      rethrow;
    } finally {
      await book.close();
      await home.delete(recursive: true);
      HttpOverrides.global = previous;
    }
  }, timeout: const Timeout(Duration(minutes: 4)));
}
