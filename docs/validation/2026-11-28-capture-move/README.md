# 普通录音移动凭据与幂等恢复

工作树基线为 `1ea0cfc873c26d7c1e2ebbc50857978a2897e73f`，承接 [录音落盘、丢弃与启动恢复](../2026-11-27-capture-recovery/README.md)。验证使用临时资料库、合成 WAV 和 SQLite 故障注入。

[后续普通录音收尾回归与逐字节核对](../2026-11-28-pcm-detach/README.md)

[普通录音进程强制终止与尾样本恢复](../2026-11-28-ordinary-capture-crash/README.md)

## 保存协议

1. 普通录音创建版本化日志。WAV 完成格式校验后，原子写入包含长度、SHA-256 和独立保存决定的移动凭据。
2. 凭据写入后再移动 WAV。重启或重试时，无论文件还在草稿目录还是已经在音频目录，都匹配凭据字节。只有同名目标而没有凭据时保留目标，留待核对。
3. SQLite 提交成功后清理日志。同 ID 的已有记录还要核对录音来源、WAV 和时长。残留的新日志需要匹配字节和已确认的归属，核验失败时保留日志和文件。
4. 明确丢弃时保留可核对的移动凭据。合法并未被引用的目标可以清理。同名冲突、字节不符或其他记录仍引用时保留目标。

兼容未版本化日志、SQLite schema 2 和现有音频文件。旧日志只剩一份同名目标时继续支持旧恢复路径。显式确认保存为独立记录后，也可将已经移动的旧日志补齐凭据。原生回执规则沿用原协议。凭据存于应用私有日志，诊断无需记录摘要。

## 验证

- `bash tool/check.sh` 通过 50 项 Python、533 项常规 Flutter 测试和静态分析。VM 堆回收专项随后通过，48 个历史结果保留 0 个。
- Android ARM64 Release 构建及包名、ABI、SDK、备份与明文流量开关、v2 签名、实验入口和应用二进制更新检查通过。APK 为 51,794,209 字节，SHA-256 `067430b0db474341b213a6dd7f9b4d149d5fb18d310888488f49864a98a6a3c5`，沿用 Android Debug 试用签名。真机运行待验收。
- 首次全量运行时，胶囊用例的原等待窗口内没有观察到保存提示。用例改为等待保存终态，在明确失败时立即报出当前界面文字，并新增保存前系统返回回调保持未触发的检查。49 项录音和胶囊定向测试、完整门禁重跑均通过。
- 重现无凭据的同名目标被误导入、同长度替换 WAV 被接管、独立保存决定丢失、已有同 ID 记录误报保存等问题。
- 回归覆盖移动前后的恢复、已有记录时残留日志清理、坏 WAV 保留、同长度内容替换、恢复后明确丢弃、旧日志迁移和独立保存确认。SQLite 触发器测试模拟写库被拒后重开资料库。
- 最大 WAV 主机探针在 Apple M4、Flutter 3.47.9 上测量。每次用正式 PCM 写入器生成并关闭 3,840,044 字节的 WAV，计时覆盖 `finishCapture` 的校验、凭据发布、移动和 SQLite 提交。一次预热后取 9 次样本，中位 25.255 ms，最大 26.018 ms。设备采集、关闭写入器和真机存储长尾仍须独立测量。[原始样本](save-probe.json)

```sh
flutter test --no-pub --reporter expanded docs/validation/2026-11-28-capture-move/save_probe_test.dart
bash tool/check.sh
```

当前凭据覆盖应用进程中断和重试。设备断电及存储同步保证仍需单独验证。旧日志只有目标文件且未生成凭据时仍保留原兼容行为。真机锁屏、来电、文件系统和进程回收的验收范围见 [T14 验收矩阵](../2026-11-26-t14-automatic/acceptance-matrix.md)。

两个生产文件的工作树差异摘要为 `d7c9d4c8fb1854124fbf652c703fb7f838253439f293d33c748be4a49c877052`，由 `git diff -- lib/app/notebook.dart lib/data/capture_store.dart` 计算，包含上一轮对这两个文件的改动。

## 最终音频提交复核

移动完成与 SQLite 写入之间替换同长度 PCM，旧流程会提交记录。现在对音频目录里的最终 WAV 复核时长和普通录音的持久 SHA-256 凭据，并核对验证前后的文件状态。存储工作器在写入记录前复核经过验证的路径、大小、模式与时间信息。原生录音使用原生采样字节数和 WAV 格式契约，再通过同一写入边界。拒绝提交时保留文件和持久恢复日志。

- 一条回归在移动完成、最终摘要验证前改写一个 PCM 字节，头和长度仍有效。最终摘要拒绝写入，恢复列表仍能定位文件。
- 另一条在最终核验后、请求 SQLite 前作相同长度改写并复原 mtime。存储工作器拒绝写入。复原原字节后保存成功，再次重试得到原记录 ID。
- 新增实际进程强制终止阶段，在 SQLite 已提交、恢复日志仍存在时终止子进程。两次启动均只有一条子记录，父子关系和 WAV 字节一致，首轮清理日志且恢复计数为零。 [强制终止回归](../2026-11-28-ordinary-capture-crash/README.md#提交后清理前)

在 Apple M4 主机上，每个版本预热一次，测量九次已经封口的 3,840,044 字节 WAV 保存。计时从 `finishCapture` 开始，到 SQLite 提交与清理返回。中位数从 26.383 ms 到 49.702 ms，最大值从 27.494 ms 到 50.317 ms。新增成本主要来自移动后按凭据重新读取最终音频。已在音频目录中的重试只做一次摘要核对。 [主机样本](capture-commit-host.json)

Android API 36 ARM64 隔离 Profile 通过语音追加用例。普通录音与原生录音各保存两条，均验证归属、回放、原文导航与已有记录内容。正式包安装路径复核一致。该用例的 Release 尝试在截图插件缺失处退出，故设备证据使用 Profile 的受保护 runner。 [Android 回执](capture-commit-android.json)

并行验证时，超过 512 MiB 的备份测试超时，录音界面固有轮询窗口也先于保存终态结束。录音界面测试改为等待实际返回。两项单独复测和串行全量门禁均通过。录音专项 71 项通过，`bash tool/check.sh` 通过 76 项 Python、636 项 Flutter 测试，另有 1 项 Flutter 测试跳过。静态分析通过，搜索结果堆保留为 0/48。

## Android Release 录音验收

`hold-recording` 和 `voice-append` 的 Release 用例原先在第一张截图前中止。当前 Flutter 工具链从 Android Release 移除 `integration_test` 的开发依赖插件，`convertFlutterSurfaceToImage` 因此抛出 `MissingPluginException`。两条用例共享测试截图实现。Release 按设备像素比将 Flutter 应用绘制区域编码为 PNG，系统界面不在截图范围内。Profile 继续使用原生截图插件，业务断言沿用原流程。

| 场景 | Release | Profile | 每种模式的主要断言 |
| --- | --- | --- | --- |
| 按住录音 | 通过，10 张截图 | 通过，10 张截图 | 两次正常保存、两次取消、一次 SQLite 写入失败后重试成功 |
| 语音追加 | 通过，20 张截图 | 通过，20 张截图 | 普通和原生麦克风各保存两条，验证回放、所属记录导航及原正文 |

四次运行均在 Android API 36 ARM64 隔离模拟器完成，正式包安装路径复核一致。按运行编号从测试包缓存读取 60 个 PNG，核对文件数量、1080 × 2400 尺寸和分块 CRC。另抽查了重试保存、原生语音追加回放和所属记录导航三个 Release 画面。语音追加使用受控转写。录音画面证据可与回执中的 `flutterSurfaceScreenshots` 对应。 [运行回执与指纹](capture-validation-modes.json)

设备验收完成后串行执行 `bash tool/check.sh`。76 项 Python 和 636 项 Flutter 测试通过，1 项 Flutter 测试跳过，静态分析通过。独立 VM 堆回收检查保留 0/48 个历史搜索结果。

```sh
for mode in release profile; do
  for scenario in hold-recording voice-append; do
    python3 tool/run_isolated_validation.py --platform android --device emulator-5554 \
      --target acceptance --case "$scenario" --mode "$mode" \
      --evidence "build/$scenario-$mode.json"
  done
done
```
