# 录音落盘、丢弃与启动恢复

基线为 `1ea0cfc873c26d7c1e2ebbc50857978a2897e73f`，在同一工作树继承 [备份与存储改进](../2026-11-27-backup-storage/README.md)。本轮用临时资料库和合成 WAV 验证保存、丢弃和重启恢复。

后续为普通录音增加了可复核的移动凭据。[移动凭据与幂等恢复](../2026-11-28-capture-move/README.md)

## 保存与恢复边界

- 普通保存和启动恢复用同一套日志读取约束。日志限 64 KiB，内容会话标识必须与文件名一致。旧的丢弃标记仍可读取，未知版本和无法识别的日志保留。
- 草稿和同名目标都存在时保留两份原件。待提交 WAV 必须是受管目录内的普通文件，目标目录也须通过路径检查。资料库或待清理队列已保护的音频保留。
- 显式丢弃先通过同一录音会话锁写入意图，再结束文件清理。遇到同名冲突或其他记录的引用，日志携带保留目标音频的决定，重启继续遵守。迟到的普通保存会被拒绝，已完成的普通丢弃可以重复调用。
- 原生交接仅复用与回执匹配的日志，保留已有的普通、未知或链接日志。手动丢弃和原生回执后的清理都检查目标音频在 SQLite 中的引用。普通日志和丢弃标记通过同目录暂存文件发布。
- 启动维护验证音频和隔离目录的实际位置。普通录音、恢复列表和原生 WAV 共用同一条路径核验实现。录音原文、schema 2、ZIP v2 及原生回执协议继续兼容。

## 回归证据

- `bash tool/check.sh` 通过 50 项 Python、524 项常规 Flutter 测试和静态分析。VM 堆回收专项随后通过，48 个历史结果保留 0 个。按住录音控件的 21 项测试单独通过。
- `flutter build apk --release --target-platform android-arm64` 及包名、ABI、SDK、隐私开关、v2 签名与实验入口检查通过。检查包 51,794,209 字节，SHA-256 为 `bdc18fd64ae93b16715f9fdb4ddcb8363ae1cce2b213fe7afd6defd86a8e54e9`。包使用 Android Debug 试用签名。本轮只读取设备清单并构建检查，真机运行待验收。
- 修复前，同名目标会被覆盖，标识错配的日志会恢复成记录，链接到外部的 WAV 会被修复和导入，旧丢弃标记会删除其他记录引用的音频。回归分别检查记录状态、日志和 WAV 原始字节。
- 通过 SQLite 触发器在移动 WAV 后拒绝插入行。清除故障并重开资料库后，保留的 WAV 恢复为单条记录，日志完成清理。另用中断清理夹具验证普通丢弃的保留决定可重放。
- 独立评审指出原生清理和链接隔离目录的相邻风险。分别增加未知／链接原生标记、原生丢弃有无日志、引用音频与隔离目录链接的回归。
- 上滑取消及启动迟到的控件测试等待采集占用释放，并核对草稿、日志和记录状态。启动失败分支在丢弃已接管时，把占用释放留给丢弃流程，避免清理尚未结束就允许新操作。
- 普通日志缺少移动阶段。草稿不在、只剩一份未引用的同名目标时，资料库仍沿用原恢复规则。这种状态无法从现有日志区分正常的移动后待写库与独立同名文件。旧丢弃标记也可能缺少保留决定。真机锁屏、来电和进程回收仍待验收。[T14 验收矩阵](../2026-11-26-t14-automatic/acceptance-matrix.md)

```sh
flutter test --no-pub --reporter expanded test/hold_recording_test.dart test/recording_search_test.dart test/recovery_catalog_test.dart test/native_capture_handoff_test.dart test/capture_release_safety_test.dart
bash tool/check.sh
```

本轮四个生产文件的差异摘要为 `058932a6a9bcd64dda24007bb2f85196738a6b7d704400f8556635855a490c58`，根据 `git diff -- lib/app/notebook.dart lib/data/capture_store.dart lib/data/recovery_catalog.dart lib/platform/capture_controller.dart` 的输出计算。
