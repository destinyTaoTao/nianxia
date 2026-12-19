import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data' show Endian;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nianxia/app/notebook.dart';
import 'package:nianxia/app/capture_session_controller.dart';
import 'package:nianxia/domain/capture_session.dart';
import 'package:nianxia/data/pcm_wave.dart';
import 'package:nianxia/data/model_store.dart';
import 'package:nianxia/platform/local_models.dart';
import 'package:nianxia/platform/playback_coordinator.dart';
import 'package:nianxia/ui/app.dart';
import 'package:nianxia/ui/recorder.dart';
import 'package:nianxia/ui/theme.dart';
import 'package:nianxia/ui/voice_append.dart';

import 'capture_controller_test.dart' show SegmentedMic;
import 'recording_search_test.dart' show TextTranscriber;
import 'playback_coordination_test.dart' show OutputFixture;
import 'support/async_storage_tester.dart';
import 'support/ui_native_capture.dart';
import 'hold_recording_test.dart' show HoldMicrophone;

class _MeterMicrophone extends SegmentedMic {
  final input = StreamController<double>.broadcast(sync: true);
  @override
  Stream<double> get levels => input.stream;

  @override
  Future<void> close() async {
    await input.close();
    await super.close();
  }
}

// A deterministic synthetic PCM clip. The app still reads its own waveform
// from disk, including silences between sections.
Future<void> _visualClip(String path) async {
  const samples = pcmSampleRate * 36;
  final bytes = ByteData(44 + samples * 2);
  bytes.buffer.asUint8List().setAll(0, pcmWaveHeader(samples * 2));
  final random = math.Random(98);
  for (var i = 0; i < samples; i += 4000) {
    final envelope = math.sin(i / 33000).abs();
    final level = envelope < .22
        ? 0.0
        : (0.12 + random.nextDouble() * .75) * envelope;
    for (var j = i; j < i + 4000; j++) {
      bytes.setInt16(
        44 + j * 2,
        (30000 * level * math.sin(j * .14)).round(),
        Endian.little,
      );
    }
  }
  await File(path).writeAsBytes(bytes.buffer.asUint8List());
}

const output = String.fromEnvironment('SCREENSHOT_DIR');
const fontPath = String.fromEnvironment('SCREENSHOT_FONT');
const iconPath = String.fromEnvironment('SCREENSHOT_ICON_FONT');
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory home;
  late Notebook book;
  setUpAll(() async {
    if (iconPath.isNotEmpty) {
      final b = await File(iconPath).readAsBytes();
      await (FontLoader(
        'MaterialIcons',
      )..addFont(Future.value(ByteData.sublistView(b)))).load();
    }
    if (fontPath.isNotEmpty) {
      final bytes = await File(fontPath).readAsBytes();
      await (FontLoader(
        'ScreenshotFont',
      )..addFont(Future.value(ByteData.sublistView(bytes)))).load();
    }
  });
  setUp(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('app.nianxia/system'),
          (call) async =>
              call.method == 'recordingScreenAvailable' ? true : null,
        );
    home = await Directory.systemTemp.createTemp('nianxia-visual-');
    var minute = 20;
    book = await Notebook.open(
      home,
      clock: () => DateTime(2026, 11, 10, 10, minute++),
    );
    final r = await book.saveText('记录要足够快，才能跟上想法。\n先保存原文，再慢慢整理。');
    await book.favorite(r.id, true);
    await book.saveText('SQLite 检索先保证中文关键词可用，语义查找作为增强。');
    await book.saveText('周末试试在散步时记灵感。暂时不做自动同步。');
    final draft = await book.beginCapture();
    await _visualClip(draft.path);
    final audio = await book.finishCapture(draft);
    await book.transcribe(
      audio.id,
      TextTranscriber(Future.value('缓存方案还需要验证\n先试本地缓存，但一致性还没验证。')),
    );
  });
  tearDown(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('app.nianxia/system'),
          null,
        );
    await TestWidgetsFlutterBinding.instance.runAsync(() async {
      await book.close();
      await home.delete(recursive: true);
    });
  });
  Future<void> capture(WidgetTester tester, String name) async {
    if (output.isEmpty) {
      return;
    }
    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(const Key('capture-root')),
    );
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 2);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      await Directory(output).create(recursive: true);
      await File('$output/$name.png').writeAsBytes(bytes!.buffer.asUint8List());
      image.dispose();
    });
  }

  for (final mode in [ThemeMode.light, ThemeMode.dark]) {
    testWidgets('${mode.name} 首次打开直接展示录音方式，小屏收起装饰', (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final store = ModelStore(Directory('${home.path}/models'), []);
      final models = LocalModels(store);
      final semantics = tester.ensureSemantics();
      try {
        await storageRead(tester, () async {
          for (final record in await book.records) {
            await book.delete(record.id);
          }
        });
        await tester.pumpWidget(
          RepaintBoundary(
            key: const Key('capture-root'),
            child: NianxiaApp(
              book: book,
              models: models,
              initialTheme: mode,
              fontFamily: fontPath.isEmpty ? null : 'ScreenshotFont',
            ),
          ),
        );
        await pumpStorageAndSettle(tester);
        expect(find.text('还没有记录'), findsOneWidget);
        expect(find.text('点按录音可以暂停，按住说话则松手保存。'), findsOneWidget);
        expect(find.text('准备语音转写（录音照常保存）'), findsOneWidget);
        expect(find.bySemanticsLabel('念下，语音灵感本'), findsOneWidget);
        final art = find.byKey(const Key('empty-notebook-mark'));
        expect(tester.getSize(art), const Size(160, 96));
        await capture(tester, 'empty-${mode.name}');
        await tester.tap(find.text('收藏'));
        await pumpStorageAndSettle(tester);
        expect(art, findsNothing);
        expect(find.text('还没有收藏'), findsOneWidget);
        await tester.tap(find.text('全部'));
        await pumpStorageAndSettle(tester);
        tester.view.physicalSize = const Size(320, 640);
        tester.platformDispatcher.textScaleFactorTestValue = 2;
        await pumpStorageAndSettle(tester);
        expect(tester.getSize(art), const Size.square(40));
        final title = find.text('还没有记录');
        expect(title.hitTestable(), findsOneWidget);
        final hint = find.text('点按录音可暂停。\n按住说话松手保存。');
        final hold = find.byKey(const Key('hold-record'));
        expect(
          tester.getBottomLeft(hint).dy,
          lessThan(tester.getTopLeft(hold).dy),
        );
        expect(tester.getSize(hold).height, greaterThanOrEqualTo(48));
        expect(
          tester.getCenter(title).dy,
          closeTo(tester.getCenter(art).dy, 1),
        );
        expect(
          find.byKey(const Key('home-mode-voice')).hitTestable(),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);
        await capture(tester, 'empty-large-${mode.name}');
      } finally {
        semantics.dispose();
        await tester.pumpWidget(const SizedBox.shrink());
        await pumpStorageAndSettle(tester);
        await tester.runAsync(models.close);
        store.dispose();
      }
    });
    testWidgets('${mode.name} 320宽双倍字体的临近截止反馈保持按住位置', (tester) async {
      tester.view.physicalSize = const Size(320, 800);
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final endpoint = UiCaptureEndpoint(book);
      final runtime = UiCaptureRuntime();
      final owner = CaptureSessionController(endpoint, book, runtime);
      TestGesture? gesture;
      try {
        await tester.pumpWidget(
          RepaintBoundary(
            key: const Key('capture-root'),
            child: NianxiaApp(
              book: book,
              captureSession: owner,
              initialTheme: mode,
              fontFamily: fontPath.isEmpty ? null : 'ScreenshotFont',
            ),
          ),
        );
        await pumpStorageAndSettle(tester);
        final button = find.byKey(const Key('hold-record'));
        final rect = tester.getRect(button);
        gesture = await tester.startGesture(rect.center);
        for (var i = 0; i < 100 && owner.snapshot == null; i++) {
          await pumpStorageAndSettle(tester);
        }
        expect(owner.snapshot, isNotNull);
        endpoint.value = CaptureSnapshot.fromMap({
          ...endpoint.value!.request.toMap(),
          'phase': 'recording',
          'sequence': endpoint.value!.sequence + 1,
          'elapsedMs': 105000,
          'pcmBytes': 3360000,
          'level': 0.1,
        });
        endpoint.updates.add(endpoint.value!);
        await pumpStorageAndSettle(tester);
        expect(find.text('即将达到两分钟，录音将自动结束。'), findsOneWidget);
        expect(tester.getRect(button), rect);
        expect(tester.takeException(), isNull);
        await capture(tester, 'controlled-hold-limit-${mode.name}-320-2x');
        await gesture.up();
        gesture = null;
        var finalized = false;
        final finishing = owner.stop().then<void>((_) => finalized = true);
        for (var i = 0; i < 100 && !finalized; i++) {
          await pumpStorageAndSettle(tester);
        }
        expect(finalized, isTrue);
        await finishing;
      } finally {
        await gesture?.up();
        await tester.pumpWidget(const SizedBox.shrink());
        await pumpStorageAndSettle(tester);
        owner.dispose();
        runtime.dispose();
      }
    });
    testWidgets('${mode.name} 追加开始前父删除的反馈不会声称保留音频', (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final microphone = HoldMicrophone();
      final parent = await storageRead(tester, () => book.saveText('准备追加的原记录'));
      await tester.pumpWidget(
        RepaintBoundary(
          key: const Key('capture-root'),
          child: NianxiaApp(
            book: book,
            captureMicrophone: microphone,
            initialTheme: mode,
            fontFamily: fontPath.isEmpty ? null : 'ScreenshotFont',
          ),
        ),
      );
      await pumpStorageAndSettle(tester);
      openVoiceAppend(tester.element(find.text('按住说话')), book, parent);
      await pumpStorageAndSettle(tester);
      await storageRead(tester, () => book.delete(parent.id));
      final gesture = await tester.startGesture(
        tester.getCenter(find.byKey(const Key('hold-record')).last),
      );
      await pumpStorageAndSettle(tester);
      await gesture.up();
      await pumpStorageAndSettle(tester);
      expect(find.text('原记录已删除，本次尚未开始录音。'), findsOneWidget);
      expect(find.text('保存为独立记录'), findsNothing);
      expect(tester.takeException(), isNull);
      await capture(tester, 'append-parent-missing-${mode.name}');
      await tester.pumpWidget(const SizedBox.shrink());
      await pumpStorageAndSettle(tester);
      await tester.runAsync(microphone.close);
    });
    testWidgets('${mode.name} 设置预览三套配色，保留深浅与首页内容', (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        RepaintBoundary(
          key: const Key('capture-root'),
          child: NianxiaApp(
            book: book,
            initialTheme: mode,
            fontFamily: fontPath.isEmpty ? null : 'ScreenshotFont',
          ),
        ),
      );
      await pumpStorageAndSettle(tester);
      for (final palette in NotebookPalette.values) {
        await tester.tap(find.byTooltip('设置'));
        await pumpStorageAndSettle(tester);
        await tester.tap(find.text(palette.label));
        await pumpStorageAndSettle(tester);
        final context = tester.element(find.text(palette.label));
        final expected = palette.colors(mode == ThemeMode.dark);
        expect(Theme.of(context).scaffoldBackgroundColor, expected.canvas);
        expect(Theme.of(context).colorScheme.primary, expected.accent);
        await capture(tester, 'palette-${palette.name}-${mode.name}');
        await tester.tap(find.byTooltip('返回'));
        await pumpStorageAndSettle(tester);
        expect(find.text('缓存方案还需要验证'), findsOneWidget);
        await capture(tester, 'home-${palette.name}-${mode.name}');
        expect(tester.takeException(), isNull);
      }
    });
    testWidgets('${mode.name} 波形取自本地录音，列表和详情均支持回听和大字', (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final device = OutputFixture();
      final session = PlaybackCoordinator.retain(book, output: device);
      final color = mode == ThemeMode.dark
          ? NotebookPalette.nebula
          : NotebookPalette.glacier;
      await storageRead(tester, () => book.saveThemePalette(color.name));
      final waveform = find.byKey(const Key('audio-waveform'));
      Future<void> waitForWave() async {
        for (var i = 0; i < 50 && waveform.evaluate().isEmpty; i++) {
          await pumpStorageAndSettle(tester);
        }
        expect(waveform, findsOneWidget);
      }

      try {
        await tester.pumpWidget(
          RepaintBoundary(
            key: const Key('capture-root'),
            child: NianxiaApp(
              book: book,
              initialTheme: mode,
              fontFamily: fontPath.isEmpty ? null : 'ScreenshotFont',
            ),
          ),
        );
        await pumpStorageAndSettle(tester);
        expect(waveform, findsNothing);
        await tester.tap(find.byTooltip('回听这条录音'));
        await pumpStorageAndSettle(tester);
        await waitForWave();
        await tester.tap(find.byTooltip('前进 15 秒'));
        await pumpStorageAndSettle(tester);
        expect(device.position, const Duration(seconds: 15));
        await tester.tap(find.byTooltip('切换回放速度'));
        await pumpStorageAndSettle(tester);
        expect(find.text('1.25×'), findsOneWidget);
        expect(device.rate, 1.25);
        await capture(tester, 'timeline-${mode.name}');
        tester.view.physicalSize = const Size(320, 800);
        tester.platformDispatcher.textScaleFactorTestValue = 2;
        await pumpStorageAndSettle(tester);
        await Scrollable.ensureVisible(tester.element(waveform), alignment: .5);
        await tester.pump();
        expect(find.byTooltip('暂停原音频').hitTestable(), findsOneWidget);
        await tester.tap(find.byTooltip('暂停原音频'));
        await pumpStorageAndSettle(tester);
        expect(device.playing, isFalse);
        expect(tester.takeException(), isNull);
        expect(find.text('原音'), findsOneWidget);
        expect(find.byTooltip('切换回放速度').hitTestable(), findsOneWidget);
        await capture(tester, 'timeline-large-${mode.name}');
        expect(find.byTooltip('收起回放').hitTestable(), findsOneWidget);
        await tester.tap(find.byTooltip('收起回放'));
        await pumpStorageAndSettle(tester);
        expect(waveform, findsNothing);
        tester
            .widget<CustomScrollView>(find.byType(CustomScrollView))
            .controller!
            .jumpTo(0);
        tester.view.physicalSize = const Size(390, 844);
        tester.platformDispatcher.clearTextScaleFactorTestValue();
        await pumpStorageAndSettle(tester);
        final title = find.text('缓存方案还需要验证');
        await tester.ensureVisible(title);
        await tester.pump();
        await tester.tap(title);
        await pumpStorageAndSettle(tester);
        await waitForWave();
        await tester.tapAt(tester.getCenter(find.byType(Slider)));
        await pumpStorageAndSettle(tester);
        expect(find.text('00:18'), findsOneWidget);
        expect(device.starts, 1);
        expect(find.text('1.25×'), findsOneWidget);
        await capture(tester, 'playback-${mode.name}');
        expect(tester.takeException(), isNull);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        await pumpStorageAndSettle(tester);
        await tester.runAsync(session.release);
      }
    });
    testWidgets('${mode.name} 查找能在多行和大字下核对原词', (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final palette = mode == ThemeMode.light
          ? NotebookPalette.glacier
          : NotebookPalette.nebula;
      await storageRead(tester, () async {
        await book.saveThemePalette(palette.name);
        await book.saveText('蓝灰色的封面选 KB-512，内页用暖白。');
        await book.saveText('打样清单\n封面看纸色\n扉页对齐\n检查页码\n留好出血\n色卡 ＫＢ‑５１２ 先别寄出。');
        await book.repository.waitForSearchIndex();
      });
      await tester.pumpWidget(
        RepaintBoundary(
          key: const Key('capture-root'),
          child: NianxiaApp(
            book: book,
            initialTheme: mode,
            fontFamily: fontPath.isEmpty ? null : 'ScreenshotFont',
          ),
        ),
      );
      await pumpStorageAndSettle(tester);
      await tester.tap(find.byKey(const Key('home-search')));
      await pumpStorageAndSettle(tester);
      await tester.enterText(find.byKey(const Key('search-input')), 'kb-512');
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await pumpStorageAndSettle(tester);
      expect(find.text('找到 2 条记录'), findsOneWidget);
      final line = find.textContaining('ＫＢ‑５１２');
      expect(line.hitTestable(), findsOneWidget);
      await capture(tester, 'keyword-${mode.name}');
      tester.view.physicalSize = const Size(320, 740);
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      await pumpStorageAndSettle(tester);
      await tester.dragUntilVisible(
        line,
        find.byKey(const Key('search-scroll')),
        const Offset(0, -250),
      );
      await pumpStorageAndSettle(tester);
      expect(line.hitTestable(), findsOneWidget);
      await capture(tester, 'keyword-large-${mode.name}');
      expect(tester.takeException(), isNull);
    });
    testWidgets('${mode.name} 手机首页、查找、详情与表单布局', (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        RepaintBoundary(
          key: const Key('capture-root'),
          child: NianxiaApp(
            book: book,
            initialTheme: mode,
            fontFamily: fontPath.isEmpty ? null : 'ScreenshotFont',
          ),
        ),
      );
      await pumpStorageAndSettle(tester);
      expect(tester.takeException(), isNull);
      await capture(tester, 'home-${mode.name}');
      await tester.tap(find.text('缓存方案还需要验证'));
      await pumpStorageAndSettle(tester);
      expect(tester.takeException(), isNull);
      await capture(tester, 'detail-${mode.name}');
      await tester.tap(find.byTooltip('返回'));
      await pumpStorageAndSettle(tester);
      await tester.tap(find.text('找一下'));
      await pumpStorageAndSettle(tester);
      await tester.enterText(find.byKey(const Key('search-input')), 'SQLite');
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pump(const Duration(milliseconds: 400));
      await pumpStorageAndSettle(tester);
      expect(tester.takeException(), isNull);
      await capture(tester, 'search-${mode.name}');
      await tester.tap(find.byTooltip('返回'));
      await pumpStorageAndSettle(tester);
      await tester.tap(find.byTooltip('设置'));
      await pumpStorageAndSettle(tester);
      expect(tester.takeException(), isNull);
      await capture(tester, 'settings-${mode.name}');
      final privacy = find.text('查看隐私说明');
      await tester.ensureVisible(privacy);
      await tester.pump();
      await tester.tap(privacy);
      await pumpStorageAndSettle(tester);
      expect(find.text('数据与隐私'), findsOneWidget);
      expect(find.textContaining('Hugging Face'), findsOneWidget);
      expect(find.textContaining('DeepSeek'), findsOneWidget);
      expect(find.text('缓存方案还需要验证'), findsNothing);
      await capture(tester, 'privacy-${mode.name}');
      await tester.dragUntilVisible(
        find.text('删除与备份'),
        find.byType(ListView),
        const Offset(0, -300),
      );
      await pumpStorageAndSettle(tester);
      expect(find.textContaining('无法撤回'), findsOneWidget);
      await tester.tap(find.byTooltip('返回'));
      await pumpStorageAndSettle(tester);
      await tester.tap(find.byTooltip('返回'));
      await pumpStorageAndSettle(tester);
      await tester.tap(find.text('写文字'));
      await pumpStorageAndSettle(tester);
      expect(tester.takeException(), isNull);
      await capture(tester, 'editor-${mode.name}');
      await tester.tap(find.byTooltip('返回'));
      await pumpStorageAndSettle(tester);
      await tester.ensureVisible(find.text('缓存方案还需要验证'));
      await tester.tap(find.text('缓存方案还需要验证'));
      await pumpStorageAndSettle(tester);
      await tester.tap(find.text('加入日历'));
      await pumpStorageAndSettle(tester);
      expect(tester.takeException(), isNull);
      await capture(tester, 'calendar-${mode.name}');
    });
    testWidgets('${mode.name} 录音链接先确认，快捷录音支持暂停与保留原音频', (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final trigger = ValueNotifier<String?>('reviewCapture');
      final mic = _MeterMicrophone();
      await tester.pumpWidget(
        RepaintBoundary(
          key: const Key('capture-root'),
          child: NianxiaApp(
            book: book,
            initialTheme: mode,
            fontFamily: fontPath.isEmpty ? null : 'ScreenshotFont',
            shortcut: trigger,
            captureMicrophone: mic,
            onCapsuleReturn: () async {},
          ),
        ),
      );
      await pumpStorageAndSettle(tester);
      expect(book.captureActive, isFalse);
      expect(mic.requested.isCompleted, isFalse);
      await capture(tester, 'shortcut-${mode.name}');
      await tester.tap(find.text('开始录音'));
      for (var i = 0; i < 100 && find.text('正在录音').evaluate().isEmpty; i++) {
        await pumpStorageAndSettle(tester);
      }
      expect(mic.requested.isCompleted, isTrue);
      mic.chunks.add(Uint8List(32000));
      const levels = [0.0, .2, .6, .7, .88, .22, .1, 0.0, .22, .35, .12];
      for (final value in [...levels, ...levels.reversed, ...levels]) {
        mic.input.add(value);
        await tester.pump(const Duration(milliseconds: 100));
      }
      await capture(tester, 'capsule-${mode.name}');
      await tester.tap(find.byTooltip('暂停录音'));
      await pumpStorageAndSettle(tester);
      expect(find.text('已暂停'), findsOneWidget);
      await tester.tap(find.text('停止并保存'));
      for (var i = 0; i < 100 && find.text('音频已保存').evaluate().isEmpty; i++) {
        await pumpStorageAndSettle(tester);
      }
      expect(find.text('音频已保存'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      await pumpStorageAndSettle(tester);
      trigger.dispose();
    });
    testWidgets('${mode.name} 录音面板使用真实控制器状态并保留取消确认', (tester) async {
      final palette = mode == ThemeMode.dark
          ? NotebookPalette.nebula
          : NotebookPalette.glacier;
      await storageRead(tester, () => book.saveThemePalette(palette.name));
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        RepaintBoundary(
          key: const Key('capture-root'),
          child: NianxiaApp(
            book: book,
            initialTheme: mode,
            fontFamily: fontPath.isEmpty ? null : 'ScreenshotFont',
          ),
        ),
      );
      await pumpStorageAndSettle(tester);
      var recorderClosed = false;
      final mic = _MeterMicrophone();
      final recorder = openRecorder(
        tester.element(find.text('按住说话')),
        book,
        null,
        microphone: mic,
      ).whenComplete(() => recorderClosed = true);
      Future<void> settleRecording(bool Function() done) async {
        // Cancellation commits a discard journal and dismisses two routes.
        // Service both the storage isolate and Flutter's animation clock.
        for (var i = 0; i < 100 && !done(); i++) {
          await pumpStorageAndSettle(tester);
        }
      }

      await settleRecording(() => find.text('停止并保存').evaluate().isNotEmpty);
      await pumpStorageAndSettle(tester);
      expect(find.text('停止并保存'), findsOneWidget);
      expect(tester.takeException(), isNull);
      // A deterministic meter fixture. Repaints alone must not add samples.
      const levels = [
        0.0,
        .1,
        .2,
        .55,
        .8,
        .92,
        .52,
        .25,
        .32,
        .12,
        .07,
        0.0,
        .09,
        .25,
        .64,
        .36,
        .51,
        .7,
        .4,
        .28,
        .14,
        .08,
        .01,
      ];
      for (final value in [...levels, ...levels.reversed, ...levels.take(8)]) {
        mic.input.add(value);
        await tester.pump(const Duration(milliseconds: 100));
      }
      await capture(tester, 'recorder-${mode.name}');
      await tester.tap(find.byTooltip('收起录音面板'));
      await tester.pump();
      expect(find.byTooltip('展开录音面板'), findsOneWidget);
      expect(book.captureActive, isTrue);
      await capture(tester, 'recorder-compact-${mode.name}');
      tester.view.physicalSize = const Size(320, 690);
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await pumpStorageAndSettle(tester);
      expect(tester.takeException(), isNull);
      for (final label in ['暂停录音', '停止并保存', '展开录音面板']) {
        expect(find.byTooltip(label).hitTestable(), findsOneWidget);
      }
      expect(find.text('取消').hitTestable(), findsOneWidget);
      expect(find.text('满 2 分钟自动保存'), findsOneWidget);
      await capture(tester, 'recorder-compact-large-${mode.name}');
      tester.view.physicalSize = const Size(390, 844);
      tester.platformDispatcher.clearTextScaleFactorTestValue();
      await pumpStorageAndSettle(tester);
      await tester.tap(find.byTooltip('展开录音面板'));
      await tester.pump();
      await tester.tap(find.text('暂停录音'));
      await pumpStorageAndSettle(tester);
      expect(find.text('已暂停'), findsOneWidget);
      await capture(tester, 'recorder-paused-${mode.name}');
      await tester.tap(find.text('继续录音'));
      await pumpStorageAndSettle(tester);
      expect(find.text('正在录音'), findsOneWidget);
      await tester.tap(find.text('取消录音'));
      await pumpStorageAndSettle(tester);
      expect(find.text('确认丢弃'), findsOneWidget);
      await tester.tap(find.text('确认丢弃'));
      await settleRecording(() => recorderClosed);
      expect(book.captureActive, isFalse);
      expect(find.text('丢弃未完成，请重试。'), findsNothing);
      expect(recorderClosed, isTrue);
      await recorder;
      await pumpStorageAndSettle(tester);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }
  testWidgets('小屏与两倍字体仍可操作，控件有可访问标签', (tester) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final handle = tester.ensureSemantics();
    await tester.pumpWidget(NianxiaApp(book: book));
    await pumpStorageAndSettle(tester);
    await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
    await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
    await tester.ensureVisible(find.text('收藏'));
    await tester.tap(find.text('收藏'));
    await pumpStorageAndSettle(tester);
    expect(tester.takeException(), isNull);
    await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
    await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
    await tester.tap(find.text('全部'));
    await pumpStorageAndSettle(tester);
    await tester.scrollUntilVisible(
      find.byTooltip('设置').hitTestable(),
      -200,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.byTooltip('设置').hitTestable(), findsOneWidget);
    await tester.tap(find.byTooltip('设置').hitTestable());
    await pumpStorageAndSettle(tester);
    expect(find.text('保存在这里'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
    await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
    handle.dispose();
  });
}
