import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../app/notebook.dart';
import '../data/model_store.dart';
import '../platform/local_models.dart';
import '../platform/organizer.dart';
import '../platform/picker_cache.dart';
import '../app/backup.dart';
import 'common.dart';
import 'export_destination.dart';
import 'theme.dart';
import 'recovery.dart';
import 'privacy.dart';
import 'backup_password.dart';
import '../app/diagnostics.dart';
import '../app/capture_session_controller.dart';
import '../domain/backup_operation.dart';

class SettingsPage extends StatefulWidget {
  const SettingsPage({
    super.key,
    required this.book,
    this.models,
    required this.themeMode,
    required this.onTheme,
    this.modelsFirst = false,
    this.backupService,
    this.diagnostics,
    this.captureSession,
    this.startupNotice,
  });
  final bool modelsFirst;
  final BackupService? backupService;
  final LocalDiagnostics? diagnostics;
  final CaptureSessionController? captureSession;
  final String? startupNotice;
  final Notebook book;
  final LocalModels? models;
  final ThemeMode themeMode;
  final FutureOr<bool> Function(ThemeMode) onTheme;
  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

enum _KeyAction { check, save, clear }

class _SettingsPageState extends State<SettingsPage> {
  final vault = KeyVault();
  final key = TextEditingController();
  bool? configured;
  bool keyBusy = false;
  String? keyError;
  late ThemeMode mode = widget.themeMode;
  bool themeBusy = false;
  final Map<String, bool> ready = {};
  late final backup =
      widget.backupService ??
      BackupService(widget.book, diagnostics: widget.diagnostics);
  bool busy = false;
  bool previewingDiagnostics = false;
  bool feedbackForDiagnostics = false;
  bool delivering = false;
  final feedbackKey = GlobalKey();
  bool cancelRequested = false;
  void requestCancel() {
    cancelRequested = true;
    if (!feedbackForDiagnostics) backup.cancelled = true;
    setState(() => status = '正在取消，请等待当前阶段结束');
    revealFileFeedback(feedbackKey);
  }

  double? progress;
  String? status;
  final Set<String> preparing = {};
  Set<String> activeModels = {};
  String? pickingModel;
  int readinessCheck = 0;
  @override
  void initState() {
    super.initState();
    unawaited(keyAction(_KeyAction.check));
    activeModels = {...?widget.models?.store.progress.keys};
    loadModels();
    widget.models?.store.addListener(modelChanged);
  }

  Future<void> changeTheme(ThemeMode? value) async {
    if (value == null ||
        value == (ThemePreferenceScope.maybeOf(context) ?? mode)) {
      return;
    }
    await _saveAppearance(() async => widget.onTheme(value), nextMode: value);
  }

  Future<void> _saveAppearance(
    Future<bool> Function() save, {
    ThemeMode? nextMode,
  }) async {
    if (themeBusy) return;
    setState(() => themeBusy = true);
    var saved = false;
    try {
      saved = await save();
    } catch (_) {
      // Keep the last committed choice after persistence fails.
    }
    if (!mounted) return;
    setState(() {
      if (saved && nextMode != null) mode = nextMode;
      themeBusy = false;
    });
    if (!saved) notice(context, '主题设置未保存，请重试。');
  }

  void modelChanged() {
    if (!mounted) return;
    final active = widget.models!.store.progress.keys.toSet();
    final finished = activeModels.difference(active);
    setState(() => activeModels = active);
    // A transfer can finish after closing and reopening this page.
    if (finished.isNotEmpty) unawaited(loadModels());
  }

  Future<void> loadModels() async {
    final models = widget.models;
    if (models == null) {
      return;
    }
    final generation = ++readinessCheck;
    for (final m in models.store.models) {
      final value = await models.store.ready(m.id);
      if (!mounted || generation != readinessCheck) return;
      setState(() => ready[m.id] = value);
    }
  }

  Future<void> prepareModel(ModelSpec model, {bool local = false}) async {
    final id = model.id;
    if (!preparing.add(id)) return;
    final store = widget.models!.store;
    var bundle = false;
    PickerCache? cache;
    setState(() {});
    try {
      if (local) {
        final select = await showDialog<bool>(
          context: context,
          builder: (context) => _ImportModelDialog(model: model),
        );
        if (!mounted || select != true) return;
        setState(() => pickingModel = id);
        final files = await FilePicker.pickFiles(type: FileType.any);
        final sources = [
          for (final file in files)
            if (file.path case final path?) File(path),
        ];
        cache = await PickerCache.capture(sources);
        if (!mounted) return;
        setState(() => pickingModel = null);
        if (files.isEmpty) return;
        if (files.length == 1 &&
            sources.length == 1 &&
            files.single.name.toLowerCase().endsWith('.zip')) {
          bundle = true;
          await store.importBundle(sources.single);
          return;
        }
        if (files.length != model.files.length ||
            sources.length != files.length) {
          notice(context, '请选择完整的 ${model.files.length} 个本地模型文件。');
          return;
        }
        await store.importFiles(id, sources);
      } else {
        await store.download(id);
      }
      if (mounted) widget.book.changed();
    } catch (error) {
      // The store already shows individual transfer errors inline.
      if (mounted && bundle) {
        notice(
          context,
          error is NotebookException ? error.message : '模型包未能全部导入，请检查各项状态。',
        );
      } else if (mounted && (pickingModel == id || store.errors[id] == null)) {
        notice(context, local ? '无法读取模型文件，请重新选择。' : '模型下载失败，请重试。');
      }
    } finally {
      releasePickedCopies(cache);
      if (pickingModel == id) pickingModel = null;
      preparing.remove(id);
      if (mounted) setState(() {});
    }
  }

  void releasePickedCopies(PickerCache? cache) {
    if (cache != null && !cache.release() && mounted) {
      notice(context, '有临时副本未清理，原始文件不受影响。');
    }
  }

  Future<void> keyAction(_KeyAction action) async {
    if (keyBusy) return;
    setState(() {
      keyBusy = true;
      keyError = null;
    });
    final saving = action == _KeyAction.save;
    final clearing = action == _KeyAction.clear;
    final expected = saving ? key.text.trim() : null;
    try {
      if (clearing) {
        await vault.clear();
      } else if (saving) {
        await vault.save(expected!);
      }
      if (!mounted) return;
      if (clearing || saving) key.clear();
      // A successful channel call need not mean the requested value stuck.
      final stored = await vault.read();
      if (!mounted) return;
      setState(() {
        configured = stored?.isNotEmpty ?? false;
        if (saving && stored != expected) {
          keyError = '密钥未更新，请重新输入后再试。';
        } else if (clearing && stored != null) {
          keyError = '密钥仍在设备上，请重试清除。';
        }
      });
      if (keyError == null && (clearing || saving)) {
        notice(context, clearing ? '密钥已清除，云端整理已关闭' : '密钥已保存，每次发送前仍需确认');
      }
    } on NotebookException catch (e) {
      if (mounted) setState(() => keyError = e.message);
    } catch (_) {
      // A failed write or read-back leaves the storage state unknown.
      if (mounted) {
        key.clear();
        setState(() => configured = null);
      }
    } finally {
      if (mounted) setState(() => keyBusy = false);
    }
  }

  void updateProgress(double value) {
    if (mounted) {
      setState(() => progress = value);
    }
  }

  void beginOperation(
    String? message, {
    bool diagnostics = false,
    double? initial,
  }) {
    setState(() {
      feedbackForDiagnostics = diagnostics;
      busy = true;
      cancelRequested = false;
      progress = initial;
      status = message;
    });
    revealFileFeedback(feedbackKey);
  }

  void finishOperation() {
    if (!mounted) return;
    setState(() {
      busy = false;
      delivering = false;
      progress = null;
      previewingDiagnostics = false;
    });
    if (status != null) revealFileFeedback(feedbackKey);
  }

  Widget operationFeedback() => Padding(
    key: feedbackKey,
    padding: const EdgeInsets.only(top: 16, bottom: 8),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (busy) ...[
          LinearProgressIndicator(value: progress),
          if (!delivering)
            TextButton(
              onPressed: cancelRequested ? null : requestCancel,
              child: const Text('取消操作'),
            )
          else
            const SizedBox(height: 12),
        ],
        if (status != null) Semantics(liveRegion: true, child: Text(status!)),
      ],
    ),
  );

  Future<void> export() => exportChoice();
  Future<void> exportChoice({
    bool encrypted = false,
    bool readable = false,
  }) async {
    if (busy) return;
    final kind = encrypted
        ? ExportKind.encrypted
        : readable
        ? ExportKind.readable
        : ExportKind.backup;
    final destination =
        encrypted && Theme.of(context).platform != TargetPlatform.android
        ? ExportDestination.share
        : await chooseExportDestination(
            context,
            encrypted
                ? '导出密码备份？'
                : readable
                ? '导出文本与音频？'
                : '导出未加密备份？',
            encrypted
                ? '包含文字、原音频和记录关系。请妥善保管密码。选择云盘或其他应用会使备份离开设备。'
                : readable
                ? '文件未加密，包含可阅读文本、原音频和追加来源信息，不能用于完整恢复。选择云盘或其他应用会使资料离开设备。'
                : '包含可读文字、原音频和记录关系，不包含凭证和模型。选择云盘或其他应用会使资料离开设备。',
            action: readable ? '生成导出' : '生成备份',
          );
    if (destination == null || !mounted || busy) return;
    Uint8List? password;
    if (encrypted) {
      password = await requestBackupPassword(context, creating: true);
      if (password == null) return;
    }
    if (!mounted || busy) {
      password?.fillRange(0, password.length, 0);
      return;
    }
    beginOperation('正在生成${readable ? '可读导出' : '备份'}', initial: 0);
    File? file;
    try {
      file = encrypted
          ? await backup.exportEncrypted(
              passwordUtf8: password!,
              progress: updateProgress,
            )
          : readable
          ? await backup.exportReadable(progress: updateProgress)
          : await backup.export(progress: updateProgress);
      if (!mounted) return;
      await deliver(file, kind, destination);
    } catch (e) {
      if (mounted) setState(() => status = backupError(e));
    } finally {
      password?.fillRange(0, password.length, 0);
      await cleanupExport(file);
      finishOperation();
    }
  }

  String backupError(Object error) => error is BackupCipherFailure
      ? switch (error.kind) {
          BackupCipherFailureKind.authentication => '密码不正确，或备份已损坏。',
          BackupCipherFailureKind.cancelled => '操作已取消，原有记录保持不变。',
          BackupCipherFailureKind.resourceLimit => '此备份需要的资源超出当前支持范围，原有记录保持不变。',
          _ => '备份无法读取，请核对文件和可用空间。原有记录保持不变。',
        }
      : userError(error);
  Future<void> cleanupExport(File? file) async {
    try {
      if (file != null && await file.exists()) await file.delete();
    } catch (_) {
      if (mounted) setState(() => status = '临时副本尚未清理，重新打开应用后将重试清理。');
    }
  }

  Future<void> deliver(
    File file,
    ExportKind kind,
    ExportDestination destination,
  ) async {
    if (cancelRequested) {
      setState(() => status = '已取消导出，未发送文件');
      return;
    }
    setState(() {
      delivering = true;
      progress = null;
      status = destination == ExportDestination.file
          ? '请在系统文件页选择位置，写入期间请勿退出应用。'
          : '文件已生成，等待选择分享去向';
    });
    revealFileFeedback(feedbackKey);
    final outcome = await deliverExport(context, file, kind, destination);
    if (mounted) setState(() => status = outcome);
  }

  Future<void> diagnosticExport() async {
    final diagnostics = widget.diagnostics;
    if (busy || diagnostics == null) return;
    beginOperation(null, diagnostics: true);
    File? file;
    try {
      final preview = await diagnostics.previewExport();
      if (!mounted) return;
      if (cancelRequested) {
        setState(() => status = '已取消导出，未发送文件');
        return;
      }
      if (!preview.available) {
        setState(() => status = '诊断暂不可用，记录和备份仍可正常使用。');
        return;
      }
      setState(() => previewingDiagnostics = true);
      final destination = await chooseExportDestination(
        context,
        '诊断导出预览',
        '${preview.entries} 条事件，约 ${(preview.bytes / 1024).toStringAsFixed(1)} KB。\n时间范围：${preview.firstAt?.toLocal().toString().substring(0, 16) ?? '暂无事件'} 至 ${preview.lastAt?.toLocal().toString().substring(0, 16) ?? '暂无事件'}。省略 ${preview.dropped} 条高峰事件。\n包含：${preview.includedFields.join('、')}。\n不包含正文、查询、音频、密钥或密码。\n选择其他应用或云盘会使这些诊断信息离开设备。',
        action: '导出诊断',
      );
      if (destination == null || !mounted || cancelRequested) return;
      setState(() => previewingDiagnostics = false);
      revealFileFeedback(feedbackKey);
      file = await diagnostics.export();
      if (!mounted) return;
      await deliver(file, ExportKind.diagnostics, destination);
    } catch (e) {
      if (mounted) setState(() => status = userError(e));
    } finally {
      await cleanupExport(file);
      finishOperation();
    }
  }

  Future<void> restore() async {
    if (busy) return;
    if (!await confirm(
      context,
      '从备份恢复？',
      '相同内容会跳过，冲突保留副本，不覆盖已有记录。支持念下新旧 ZIP 备份。大文件需要更多时间和空间。'
          '${backup.cipher == null ? '此版本无法恢复密码备份。' : '密码备份需输入原密码。'}'
          '${Theme.of(context).platform == TargetPlatform.android ? '\n\n如果点开 ZIP 看到了文件列表，请返回上一级，长按 ZIP 再点“打开”。' : ''}',
      action: '选择备份',
    )) {
      return;
    }
    if (!mounted || busy) return;
    beginOperation('请选择备份文件');
    PickerCache? cache;
    try {
      final selected = await FilePicker.pickFile(type: FileType.any);
      final path = selected?.path;
      if (path != null) cache = await PickerCache.capture([File(path)]);
      if (!mounted) return;
      if (cancelRequested) {
        setState(() => status = '已取消恢复，原有记录保持不变。');
        return;
      }
      if (selected == null) {
        setState(() => status = '已取消选择备份');
        return;
      }
      if (path == null) {
        throw const NotebookException('无法读取所选文件，请先将备份保存到设备后重试。');
      }
      setState(() {
        progress = 0;
        status = '正在校验备份';
      });
      final result = await backup.restore(
        File(path),
        progress: updateProgress,
        requestPassword: () async {
          if (!mounted || cancelRequested) return null;
          return requestBackupPassword(context, creating: false);
        },
      );
      if (mounted) {
        setState(
          () => status =
              '恢复完成：新增 ${result.added}，跳过 ${result.skipped}，冲突 ${result.conflicts}。查找索引将在模型就绪后重建。',
        );
      }
    } catch (e) {
      if (mounted) {
        setState(() => status = backupError(e));
      }
    } finally {
      releasePickedCopies(cache);
      finishOperation();
    }
  }

  @override
  void dispose() {
    cancelRequested = true;
    if (busy) backup.cancelled = true;
    widget.models?.store.removeListener(modelChanged);
    key.dispose();
    super.dispose();
  }

  List<Widget> modelSection(BuildContext context) => [
    PaperSurface(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text('离线模型', style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 8),
          const Text(
            '可从 Hugging Face 下载，或从文件导入模型包。准备模型时不会上传录音和文字。',
            style: TextStyle(fontSize: 14, height: 1.6),
          ),
          if (widget.models == null)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 16),
              child: Text('当前环境未接入模型，请使用文字记录和关键词查找。'),
            ),
          for (final m in widget.models?.store.models ?? [])
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(switch (m.id) {
                    'sensevoice' => '语音转文字',
                    'bge' => '按意思查找',
                    _ => m.label,
                  }, style: Theme.of(context).textTheme.titleMedium),
                  Text(
                    '约 ${(m.bytes / 1000000).toStringAsFixed(1)} MB',
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                  const SizedBox(height: 8),
                  if (pickingModel == m.id)
                    const Text('正在读取模型文件…')
                  else if (widget.models!.store.progress.containsKey(m.id)) ...[
                    LinearProgressIndicator(
                      value: widget.models!.store.progress[m.id],
                    ),
                    TextButton(
                      onPressed: () => widget.models!.store.cancel(m.id),
                      child: Text(
                        widget.models!.store.importing(m.id) ? '取消导入' : '取消下载',
                      ),
                    ),
                  ] else if (ready[m.id] == true)
                    const Text('已就绪，可离线使用')
                  else if (!ready.containsKey(m.id))
                    const Text('正在检查本地模型…')
                  else
                    Wrap(
                      spacing: 8,
                      runSpacing: 4,
                      children: [
                        OutlinedButton.icon(
                          onPressed: preparing.contains(m.id)
                              ? null
                              : () => prepareModel(m),
                          icon: const Icon(Icons.download_outlined),
                          label: const Text('下载模型'),
                        ),
                        TextButton.icon(
                          onPressed: busy || preparing.isNotEmpty
                              ? null
                              : () => prepareModel(m, local: true),
                          icon: const Icon(Icons.folder_open_rounded),
                          label: const Text('从文件导入'),
                        ),
                      ],
                    ),
                  if (pickingModel != m.id &&
                      widget.models!.store.errors[m.id] != null)
                    Semantics(
                      liveRegion: true,
                      child: Text(
                        widget.models!.store.errors[m.id]!,
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    ),
                ],
              ),
            ),
        ],
      ),
    ),
  ];

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !busy,
    onPopInvokedWithResult: (didPop, _) {
      if (!didPop) {
        notice(context, delivering ? '请等待文件处理完成。' : '请等待当前操作完成，或先取消。');
      }
    },
    child: Scaffold(
      appBar: AppBar(title: Text(widget.modelsFirst ? '离线功能' : '设置')),
      body: settingsContent(context),
    ),
  );

  Widget settingsContent(BuildContext context) {
    final version = switch ((appBuildName, appBuildNumber)) {
      (final name?, final build?) => '$name ($build)',
      _ => appBuildName,
    };
    return SafeArea(
      top: false,
      child: ReadingWidth(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
          children: [
            if (widget.modelsFirst) ...[
              ...modelSection(context),
              const SizedBox(height: 16),
            ],
            PaperSurface(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text('外观', style: Theme.of(context).textTheme.titleMedium),
                  const SizedBox(height: 8),
                  if (ThemePreferenceScope.preferencesOf(context)
                      case final preferences?) ...[
                    Row(
                      children: [
                        for (final palette in NotebookPalette.values)
                          Expanded(
                            child: _PaletteChoice(
                              palette: palette,
                              selected: preferences.palette == palette,
                              onTap: themeBusy
                                  ? null
                                  : () {
                                      if (preferences.palette != palette) {
                                        _saveAppearance(
                                          () => preferences.onPalette(palette),
                                        );
                                      }
                                    },
                            ),
                          ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    const Divider(),
                    const SizedBox(height: 6),
                  ],
                  RadioGroup<ThemeMode>(
                    groupValue: ThemePreferenceScope.maybeOf(context) ?? mode,
                    onChanged: changeTheme,
                    child: Column(
                      children: [
                        for (final choice in const [
                          (ThemeMode.system, '跟随系统'),
                          (ThemeMode.light, '浅色'),
                          (ThemeMode.dark, '深色'),
                        ])
                          RadioListTile<ThemeMode>(
                            key: Key('theme-choice-${choice.$1.name}'),
                            value: choice.$1,
                            title: Text(choice.$2),
                            contentPadding: EdgeInsets.zero,
                            dense: true,
                            minTileHeight: 48,
                            enabled: !themeBusy,
                          ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 16),
            PaperSurface(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text('保存在这里', style: Theme.of(context).textTheme.titleMedium),
                  const SizedBox(height: 12),
                  const Text('录音和文字保存在这台设备上，无需账号。资料库没有单独加密，请保护好设备，换机或卸载前先备份。'),
                  const SizedBox(height: 6),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: TextButton.icon(
                      onPressed: () => Navigator.push<void>(
                        context,
                        MaterialPageRoute(
                          builder: (_) => const DataPrivacyPage(),
                        ),
                      ),
                      icon: const Icon(Icons.privacy_tip_outlined, size: 19),
                      label: const Text('查看隐私说明'),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 16),
            PaperSurface(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text('快捷呼出', style: Theme.of(context).textTheme.titleMedium),
                  const SizedBox(height: 8),
                  Text(
                    Platform.isIOS
                        ? '在系统“快捷指令”中选择念下的“记一下”，可绑定操作按钮。呼出后直接进入录音胶囊；系统可能要求解锁。'
                        : '下拉系统快捷设置，编辑并添加“记一下”磁贴，即可直接呼出录音胶囊。AI 键若支持应用快捷动作或打开链接，可绑定“记一下”；是否可选取决于手机系统。',
                  ),
                  const SizedBox(height: 8),
                  const Text(
                    '通过外部链接打开时，点“开始录音”后才使用麦克风。查找链接先打开文字输入。切换应用或锁屏会停止并尝试保存。',
                  ),
                  TextButton.icon(
                    onPressed: () async {
                      await Clipboard.setData(
                        const ClipboardData(text: 'nianxia://capture'),
                      );
                      if (context.mounted) {
                        notice(context, '已复制录音链接，打开后还需点“开始录音”。');
                      }
                    },
                    icon: const Icon(Icons.link_rounded),
                    label: const Text('复制录音快捷链接'),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 16),
            if (!widget.modelsFirst) ...[
              ...modelSection(context),
              const SizedBox(height: 16),
            ],
            PaperSurface(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    '可选云端整理',
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                  const SizedBox(height: 8),
                  Semantics(
                    liveRegion: true,
                    child: Text(switch (configured) {
                      true => '已配置 DeepSeek 密钥。每次仅在你确认后发送单条正文。',
                      false => '默认关闭。使用自己的 DeepSeek API Key，每次发送正文前都要确认。',
                      null when keyBusy => '正在检查设备安全存储…',
                      null => '无法确认密钥状态。请稍后重新检查。',
                    }),
                  ),
                  if (configured == null && !keyBusy) ...[
                    const SizedBox(height: 12),
                    Align(
                      alignment: AlignmentDirectional.centerStart,
                      child: OutlinedButton.icon(
                        onPressed: () => keyAction(_KeyAction.check),
                        icon: const Icon(Icons.refresh_rounded),
                        label: const Text('重新检查密钥'),
                      ),
                    ),
                  ],
                  if (configured != null) ...[
                    const SizedBox(height: 12),
                    TextField(
                      controller: key,
                      enabled: !keyBusy,
                      keyboardType: TextInputType.visiblePassword,
                      enableIMEPersonalizedLearning: false,
                      autofillHints: null,
                      obscureText: true,
                      enableSuggestions: false,
                      autocorrect: false,
                      decoration: const InputDecoration(
                        labelText: 'API Key',
                        hintText: '设备安全存储',
                      ),
                    ),
                    const SizedBox(height: 12),
                    Wrap(
                      spacing: 12,
                      children: [
                        FilledButton(
                          onPressed: keyBusy
                              ? null
                              : () => keyAction(_KeyAction.save),
                          child: const Text('保存密钥'),
                        ),
                        if (configured == true)
                          TextButton(
                            onPressed: keyBusy
                                ? null
                                : () => keyAction(_KeyAction.clear),
                            child: const Text('清除密钥'),
                          ),
                      ],
                    ),
                  ],
                  if (keyError != null)
                    Semantics(liveRegion: true, child: Text(keyError!)),
                ],
              ),
            ),
            const SizedBox(height: 16),
            PaperSurface(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text('导出与恢复', style: Theme.of(context).textTheme.titleMedium),
                  const SizedBox(height: 8),
                  Text(
                    backup.cipher != null
                        ? '完整备份有密码保护，忘记密码无法找回。单独导出的文本与音频未加密，不能用于恢复。两种文件都不含模型、密钥或查询录音。'
                        : '换机请选完整备份。单独导出的文本与音频不能用于恢复。两种文件均未加密，包含文字和原音频，不含模型、密钥或查询录音。',
                    style: const TextStyle(fontSize: 14, height: 1.6),
                  ),
                  const SizedBox(height: 12),
                  Wrap(
                    spacing: 12,
                    runSpacing: 12,
                    children: [
                      if (backup.cipher != null)
                        FilledButton.icon(
                          onPressed: busy
                              ? null
                              : () => exportChoice(encrypted: true),
                          icon: const Icon(Icons.lock_outline_rounded),
                          label: const Text('密码完整备份'),
                        )
                      else
                        OutlinedButton.icon(
                          onPressed: busy ? null : export,
                          icon: const Icon(Icons.ios_share_outlined),
                          label: const Text('完整备份（未加密）'),
                        ),
                      OutlinedButton.icon(
                        onPressed: busy ? null : restore,
                        icon: const Icon(Icons.restore_outlined),
                        label: const Text('恢复备份'),
                      ),
                      OutlinedButton.icon(
                        onPressed: busy
                            ? null
                            : () => exportChoice(readable: true),
                        icon: const Icon(Icons.description_outlined),
                        label: const Text('导出文本与音频（未加密）'),
                      ),
                    ],
                  ),
                  if (!feedbackForDiagnostics && (busy || status != null))
                    operationFeedback(),
                ],
              ),
            ),
            const SizedBox(height: 16),
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('待恢复与隔离资料'),
              subtitle: const Text('试听、导出或确认丢弃尚未保存的片段'),
              trailing: const Icon(Icons.chevron_right_rounded),
              onTap: () => Navigator.push<void>(
                context,
                MaterialPageRoute(
                  builder: (_) => RecoveryScreen(
                    book: widget.book,
                    captureSession: widget.captureSession,
                  ),
                ),
              ),
            ),
            if (widget.diagnostics != null)
              Column(
                children: [
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('本地诊断'),
                    subtitle: const Text('只含阶段、耗时和安全错误码，保留最多 7 天'),
                    trailing: TextButton(
                      onPressed: busy ? null : diagnosticExport,
                      child: const Text('预览诊断导出'),
                    ),
                  ),
                  if (feedbackForDiagnostics &&
                      !previewingDiagnostics &&
                      (busy || status != null))
                    operationFeedback(),
                ],
              ),
            if (widget.startupNotice != null)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 16),
                child: Text(widget.startupNotice!),
              ),
            if (widget.book.recoveryWarnings > 0)
              Text(
                '有 ${widget.book.recoveryWarnings} 个恢复标记无法读取，文件已保留。请先导出可用记录，再排查。',
              ),
            const SizedBox(height: 32),
            if (version != null)
              Text(
                version,
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            TextButton(
              onPressed: () => showLicensePage(
                context: context,
                applicationName: '念下',
                applicationVersion: version,
                applicationLegalese: 'SenseVoice 模型：FunASR 模型许可；sherpa-onnx：Apache-2.0；BGE：MIT。模型版本与文件校验值见随应用发布的清单。',
              ),
              child: const Text('版本与开源许可'),
            ),
          ],
        ),
      ),
    );
  }
}

class _ImportModelDialog extends StatefulWidget {
  const _ImportModelDialog({required this.model});
  final ModelSpec model;

  @override
  State<_ImportModelDialog> createState() => _ImportModelDialogState();
}

class _ImportModelDialogState extends State<_ImportModelDialog> {
  String? feedback;

  Future<void> copyLinks() async {
    try {
      final urls = widget.model.files.map((file) => file.url.toString());
      await Clipboard.setData(ClipboardData(text: urls.join('\n')));
      if (mounted) setState(() => feedback = '已复制下载链接');
    } catch (_) {
      if (mounted) setState(() => feedback = '无法复制，请稍后重试。');
    }
  }

  @override
  Widget build(BuildContext context) {
    final model = widget.model;
    return AlertDialog(
      scrollable: true,
      title: Text('导入${model.label}'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            defaultTargetPlatform == TargetPlatform.android
                ? '长按念下离线模型 ZIP，再点“打开”，可一次导入两套模型。已就绪的会跳过。'
                : '选择念下离线模型 ZIP，可一次导入两套模型。已就绪的会跳过。',
          ),
          const SizedBox(height: 12),
          Text(
            defaultTargetPlatform == TargetPlatform.android
                ? '只导入${model.label}时，长按下列文件中的一个，再点选另一个。'
                : '只导入${model.label}时，请同时选中下列文件。',
          ),
          const SizedBox(height: 16),
          for (final file in model.files)
            Text(
              file.url.pathSegments.last,
              style: Theme.of(context).textTheme.titleSmall,
            ),
          const SizedBox(height: 12),
          TextButton.icon(
            onPressed: copyLinks,
            icon: const Icon(Icons.link_rounded),
            label: const Text('复制下载链接'),
          ),
          if (feedback != null)
            Semantics(liveRegion: true, child: Text(feedback!)),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, false),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, true),
          child: const Text('选择文件'),
        ),
      ],
    );
  }
}

class _PaletteChoice extends StatelessWidget {
  const _PaletteChoice({
    required this.palette,
    required this.selected,
    required this.onTap,
  });

  final NotebookPalette palette;
  final bool selected;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final light = palette.colors(false);
    final dark = palette.colors(true);
    final colors = palette.colors(theme.brightness == Brightness.dark);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 3),
      child: Semantics(
        selected: selected,
        button: true,
        child: Ink(
          decoration: BoxDecoration(
            color: selected ? colors.soft : Colors.transparent,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(
              color: selected
                  ? colors.accent
                  : theme.colorScheme.outlineVariant,
              width: selected ? 1.6 : 1,
            ),
          ),
          child: InkWell(
            borderRadius: BorderRadius.circular(16),
            onTap: onTap,
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 10),
              child: Column(
                children: [
                  Container(
                    width: 32,
                    height: 32,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      gradient: LinearGradient(
                        begin: Alignment.topLeft,
                        end: Alignment.bottomRight,
                        colors: [
                          light.accent,
                          light.accent,
                          dark.accent,
                          dark.accent,
                        ],
                        stops: const [0, .5, .5, 1],
                      ),
                    ),
                    child: selected
                        ? Center(
                            child: DecoratedBox(
                              decoration: BoxDecoration(
                                shape: BoxShape.circle,
                                color: colors.canvas,
                              ),
                              child: Icon(
                                Icons.check_rounded,
                                size: 20,
                                color: colors.accent,
                              ),
                            ),
                          )
                        : null,
                  ),
                  const SizedBox(height: 6),
                  Text(
                    palette.label,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: selected
                          ? colors.accent
                          : theme.colorScheme.onSurface,
                      fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
