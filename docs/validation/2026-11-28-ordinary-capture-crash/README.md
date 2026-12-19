# 普通录音强制终止恢复

新增三条主机进程验收。父进程创建独立临时资料库、合成父记录和普通录音日志。Dart 子进程使用实际 PCM 写入器和录音移动协议，在指定阶段发送带随机校验值的就绪信号。父进程只终止自己创建的进程并核对 `SIGKILL` 退出状态，再通过 `Notebook.open` 两次复核启动恢复。[主机用例](../../../test/ordinary_capture_crash_test.dart) · [子进程夹具](../../../test/support/ordinary_capture_crash_child.dart)

| 终止阶段 | 实际断言 |
| --- | --- |
| 写入器仍保持打开，已有完整样本 | 第一次启动修复 WAV 头，32,000 字节完整样本逐字节一致，时长 1 秒。 |
| 写入器仍保持打开，夹具额外注入半个 PCM16 样本 | 移除单个不完整尾字节，保住全部 32,000 字节完整样本，时长仍为 1 秒。 |
| 移动凭据已写入、WAV 已移动，SQLite 尚无子记录 | 第一次启动按凭据恢复，WAV 含头的全部字节保持一致。 |

三个场景都保留父子关系和创建时间，只恢复一次，恢复后清理草稿路径及日志。旧实现只有半样本用例失败，启动时无法导入；修复后通过。半样本是显式故障注入，进程强制终止、WAV 操作和 SQLite 恢复均实际执行。

尾字节修复须同时满足普通录音 v1 日志、受管原草稿路径、尚无移动凭据、正在恢复，以及与普通写入器初始 WAV 头逐字节匹配。生产写入和识别该头复用同一实现。已封口、旧日志和非标准头的三个反例逐字节保留，继续出现在待恢复列表。截去尾字节后再写时长字段，中途再次终止时可按普通偶数长度的开口 WAV 恢复。[反例测试](../../../test/recording_search_test.dart) · [PCM 实现](../../../lib/data/pcm_wave.dart)

Android Release 在专用 API 36 ARM64 模拟器复验常规断网闭环。保存的 128,876 字节 PCM 与输入逐字节一致，本地转写、语义查找和播放通过。安装包摘要与回执一致，验收后关闭该 AVD。证据使用公开 PCM 夹具，强制终止用例在主机执行。[设备回执和源码摘要](android-offline.json) · [隔离配置](../2026-11-28-android-offline/README.md)

## 复现

```sh
flutter test --no-pub test/ordinary_capture_crash_test.dart test/recording_search_test.dart test/pcm_wave_test.dart test/recovery_catalog_test.dart test/migration_crash_test.dart
bash tool/check.sh
python3 tool/run_isolated_validation.py --platform android --device emulator-5558 \
  --target acceptance --case offline-end-to-end --mode release --evidence /path/to/offline.json
```

44 项定向测试通过。`bash tool/check.sh` 退出码为 0，Python 63 项、Flutter 604 项通过，Flutter 另有 1 项跳过。静态分析通过，堆回收专项观测到 0/48 个历史结果留存。

移动窗口由子进程调用生产文件操作构造，应用恢复由正式入口执行。双端系统进程回收、麦克风中断与设备断电分别需要实际环境验证。[T14 验收矩阵](../2026-11-26-t14-automatic/acceptance-matrix.md)

工作树基线提交 `1ea0cfc873c26d7c1e2ebbc50857978a2897e73f`。源码摘要按文件从工作树计算，子进程夹具的代码风格修正发生在 APK 验收后。

## 提交后清理前

第四个场景通过实际存储工作器写入记录，保留恢复日志后终止子进程。第一次打开清理已提交的日志，恢复计数为零。两次重开均只有一条录音记录，保留原 ID、父子关系、创建时间和全部 WAV 字节。 [提交和文件复核](../2026-11-28-capture-move/README.md#最终音频提交复核)

## Android 隔离 Release 应用进程终止

受保护 runner 握手校验本次 UUID、案例、阶段、测试包身份及当前 PID。只对验证过的模拟器测试包执行 `am force-stop`。等待确认旧 PID 消失，再在原 APK 安装上启动 Activity。回执同时记录新旧 PID，恢复结果也必须来自新 PID。Release 检查点通过仅限 ADB 身份访问的测试包 ContentProvider 读取，对外只返回这次握手所需字段。[runner](../../../tool/run_isolated_validation.py) · [检查点提供方](../../../android/app/src/main/kotlin/app/nianxia/nianxia/ValidationResultProvider.kt)

两个用例都用正式 PCM 写入器、SQLite 存储入口和 `Notebook.open` 恢复。写入阶段注入半个 PCM16 样本后终止。已提交阶段保留恢复标记并终止。设备测试核对两次打开后均只有一条子记录，父子关系和创建时间一致，32,000 字节完整 PCM 逐字节匹配，恢复标记和草稿已清理。[Release 回归用例](../../../integration_test/ordinary_capture_kill_test.dart)

```sh
python3 tool/run_isolated_validation.py --platform android --device emulator-5554 \
  --target capture --mode release --case ordinary-kill-open-writer --evidence /path/to/open-writer.json
python3 tool/run_isolated_validation.py --platform android --device emulator-5554 \
  --target capture --mode release --case ordinary-kill-after-commit --evidence /path/to/after-commit.json
```

两个 Android API 36 ARM64 隔离 Release 用例通过。

| 终止窗口 | PIDs（终止前 → 重启后） | 首次恢复计数 | 原音结果 |
| --- | --- | ---: | --- |
| 写入未封口 WAV | 27860 → 27967 | 1 | 全部 32,000 字节完整 PCM 一致，移除注入的一个尾字节 |
| SQLite 已提交 | 28067 → 28156 | 0 | WAV 包含文件头的全部字节一致 |

两例各安装一次并重启同一安装，正式包安装路径一致。设备返回的检查点仅含应用 ID、本次 UUID、案例、阶段和 PID。普通 ARM64 Release 构建通过，APK 清单未声明验证 ContentProvider。[原始回执及普通 APK 清单核对](android-release-process-kill.json)

受保护 runner 专项通过 45 项。完整 `bash tool/check.sh` 通过 81 项 Python、664 项 Flutter 测试及静态分析，另有 1 项 Flutter 跳过。堆回收专项保留 0/48 个历史搜索结果。验收使用合成 PCM，双端真机系统回收、来电与真实音频仍待验收。
