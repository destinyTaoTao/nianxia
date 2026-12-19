import 'package:flutter/material.dart';

import 'common.dart';

/// Static, available offline and deliberately independent of notebook state.
class DataPrivacyPage extends StatelessWidget {
  const DataPrivacyPage({super.key});

  static const sections = [
    (
      Icons.mic_none_rounded,
      '录音与查找',
      '录音、原始转写、编辑后的正文和查找索引保存在本机。模型就绪后，转写和查找可离线完成。语音查询使用临时音频，处理后会清理，异常退出后会在下次启动时重试清理。',
    ),
    (
      Icons.file_download_outlined,
      '准备离线模型',
      '你可以从 Hugging Face 下载模型，也可以选择本机文件导入。念下在本机校验文件，不会随下载请求发送笔记、录音或查找词。选择云盘文件可能需要联网。模型未就绪时仍能录音、写文字和按关键词查找。',
    ),
    (
      Icons.auto_awesome_outlined,
      '云端整理',
      '默认关闭。你可以在设置里保存或清除自己的 API Key。每次确认整理后，念下用该密钥向 DeepSeek 发送这一次选中的单条正文，可能产生费用。原音频和其他笔记不会随请求发送。',
    ),
    (
      Icons.event_outlined,
      '系统日历',
      '你核对并确认后，事项会交给系统日历。若使用同步日历，事件可能上传到你的日历服务。删除念下里的记录不会移除已保存的日历事件。',
    ),
    (
      Icons.fact_check_outlined,
      '本地诊断',
      '诊断记录操作类型、时间、用时、结果和随机标识，不记录正文、查询、音频或密钥。只有你确认导出后，才会交给所选文件位置或应用。',
    ),
    (
      Icons.folder_outlined,
      '删除与备份',
      '可在详情里删除记录。备份和导出可能含有文字与原音频，未加密的文件可以直接读取。请妥善保管，选择云盘会使数据离开设备。删除记录或清除密钥无法撤回已发送的内容，也不会删除已有备份。',
    ),
  ];

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: const Text('数据与隐私')),
      body: SafeArea(
        top: false,
        child: ReadingWidth(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(22, 6, 22, 32),
            children: [
              for (final (icon, title, detail) in sections)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 14),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Icon(
                            icon,
                            color: theme.colorScheme.primary,
                            size: 22,
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Semantics(
                              header: true,
                              child: Text(
                                title,
                                style: theme.textTheme.titleMedium,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      Text(
                        detail,
                        style: theme.textTheme.bodyMedium?.copyWith(
                          fontSize: 16,
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
