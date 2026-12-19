import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:share_plus/share_plus.dart';

import 'platform_controls.dart';

enum ExportKind {
  backup('念下完整备份（未加密）'),
  readable('念下文本与音频（未加密）'),
  encrypted('念下密码完整备份'),
  diagnostics('念下诊断信息'),
  recovery('念下待恢复资料（未加密）');

  const ExportKind(this.subject);
  final String subject;
}

enum ExportDestination { file, share }

/// Reveal feedback once per phase, without moving the page on progress ticks.
void revealFileFeedback(GlobalKey key) {
  WidgetsBinding.instance.addPostFrameCallback((_) {
    final target = key.currentContext;
    if (target != null && target.mounted) {
      Scrollable.ensureVisible(
        target,
        alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtEnd,
      );
    }
  });
}

/// The Android share sheet may have no local file destination. Present both
/// choices alongside the privacy disclosure, before creating the archive.
Future<ExportDestination?> chooseExportDestination(
  BuildContext context,
  String title,
  String description, {
  required String action,
}) {
  final android = Theme.of(context).platform == TargetPlatform.android;
  return showDialog<ExportDestination>(
    context: context,
    animationStyle: PlatformControls.animationStyle(context),
    builder: (context) => AlertDialog(
      scrollable: true,
      title: Text(title),
      content: Text(description),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('取消'),
        ),
        if (android)
          TextButton(
            onPressed: () => Navigator.pop(context, ExportDestination.share),
            child: const Text('分享'),
          ),
        FilledButton(
          onPressed: () => Navigator.pop(
            context,
            android ? ExportDestination.file : ExportDestination.share,
          ),
          child: Text(android ? '保存到文件' : action),
        ),
      ],
    ),
  );
}

Future<String> deliverExport(
  BuildContext context,
  File file,
  ExportKind kind,
  ExportDestination destination,
) async {
  if (destination == ExportDestination.file) {
    const channel = MethodChannel('app.nianxia/system');
    const failed = '写入未确认，目标位置可能有不完整的文件。请检查权限和可用空间，重新导出。';
    try {
      final result = await channel.invokeMethod<String>('saveExport', {
        'kind': kind.name,
        'name': file.uri.pathSegments.last,
      });
      return switch (result) {
        'written' => '已写入所选文件。使用云盘时，请另行核对同步结果。',
        'cancelled' => '已取消保存，原有内容保持不变。',
        'unavailable' => '无法打开系统文件页，请重试或选择分享。',
        'full' => '目标位置空间不足，文件可能不完整。请释放空间后重新导出。',
        _ => failed,
      };
    } on MissingPluginException {
      return '无法打开系统文件页，请重试或选择分享。';
    } on PlatformException {
      return failed;
    }
  }
  final box = context.findRenderObject() as RenderBox?;
  final result = await SharePlus.instance.share(
    ShareParams(
      files: [XFile(file.path)],
      subject: kind.subject,
      sharePositionOrigin: box == null
          ? null
          : box.localToGlobal(Offset.zero) & box.size,
    ),
  );
  return switch (result.status) {
    ShareResultStatus.dismissed => '已取消分享，未确认保存到所选位置',
    ShareResultStatus.success => '文件已交给所选应用，请核对实际保存位置',
    _ => '已打开分享页，保存结果未确认',
  };
}
