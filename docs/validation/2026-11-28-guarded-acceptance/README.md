# Android 隔离验收回执

在 T14 的离线主流程验收中，同一轮需要对应资料库内的断言、测试包和宿主侧的环境恢复。隔离 runner 的 `--evidence` 可将这三部分关联到一个新的 JSON 文件。[T14 验收矩阵](../2026-11-26-t14-automatic/acceptance-matrix.md)

- runner 把本轮 APK 复制到私有临时目录，包名校验、安装和 Flutter driver 使用同一份文件。回执保存该 APK 的大小与 SHA-256，以及有本轮 UUID、用例名和测试包 ID 的应用内结果。
- 同一宿主用户的 Android runner 按设备序列号加锁，锁持续到环境复核结束。离线与自动熄屏用例在构建和安装前确认目标为 Android 模拟器。离线回执要求断开默认网络并把飞行模式和 Wi-Fi 设置恢复为运行前的状态。
- `formalPackagePaths` 记录正式包路径比对结果或前后均确认未安装。它只反映包管理器路径元数据。回执不读取正式包或数据，也不写入设备序列号、安装路径、VM service URL 或任意应用返回字段。
- 回执路径由调用者提供，必须位于已有目录。文件在全部检查通过后一次发布。已有路径不会覆盖，失败时不会生成通过回执。APK 临时快照会在收尾时释放。

## 实际运行

新建 API 36 ARM64 专用 AVD，安装隔离 Profile 包，验证 `continuous-workflow`。从存在默认网络的状态开始，运行时确认默认网络断开。用例执行 2 次真实 SenseVoice 转写、1 次真实 BGE 推理，应用 HTTP 创建尝试 0 次，并覆盖文字和语音追加、失败重试、整组确认删除。音频来自合成 PCM 适配器。运行后复核默认网络和原 Wi-Fi／飞行模式恢复，设备上隔离包的 SHA-256 与回执一致。[回执](continuous-workflow.json) · [环境与网络前后核对](environment.json)

`local-jobs` 也使用隔离 Profile 包通过。覆盖 schema 2 源记录、已提交转写的重放防护、过期租约拒绝、在途释放、采集状态唤醒和活动租约保护。设备实际安装的 APK 与回执摘要一致。验证后关闭本轮创建的 AVD。[后台任务回执](local-jobs.json)

iOS 预检仍只看到 Command Line Tools，`iphoneos` SDK 不可用。两台目标手机上的麦克风、系统生命周期和日历提醒，以及自然录音质量、峰值内存和功耗仍需平台实测。

## 复现

使用新建的专用 Android ARM64 模拟器，预先在 `/data/local/tmp/nianxia-models` 准备项目固定 SHA-256 的公开模型，以及现有隔离验收的合成 WAV。设备选择以专用 AVD 的实际序列号为准。

```sh
python3 tool/run_isolated_validation.py \
  --platform android --device emulator-5558 --target acceptance \
  --case continuous-workflow --mode profile \
  --evidence /path/to/existing-directory/continuous-workflow.json
python3 tool/run_isolated_validation.py \
  --platform android --device emulator-5558 --target acceptance \
  --case local-jobs --mode profile \
  --evidence /path/to/existing-directory/local-jobs.json
python3 -m unittest discover -s tool/tests
```

## 复盘

- 只验证共享构建路径，再从同一路径安装，会在并发构建时留下校验与安装之间的换包窗口。回归故意在包名检查时替换共享路径，并断言安装、驱动和哈希仍引用独立快照。
- 两次离线验证若共用设备，后一次可能把前一次造成的断网当成运行前状态。按设备持锁后，可在开始变更前拒绝重叠执行。
- 恢复网络失败、正式包路径改变、驱动失败都会阻止回执发布，并有独立工具回归验证。
- 首次 AVD 启动进程退出，改为关闭 Vulkan、两核与 1.5 GiB 重新启动成功。首轮离线尝试退出于正式包元数据复核；本轮网络恢复后也观测到一次 ADB 传输短暂失联。最终以回执和恢复后的重复状态读取核对离线流程，早先的无回执运行未计作通过。
- 与 AVD 并行运行主机门禁时，512 MiB 备份往返测试在 30 秒超时。关闭临时 AVD 后该项单独通过，完整 `bash tool/check.sh` 串行通过 56 项 Python、551 项 Flutter 测试及静态分析，VM 堆回收专项保留 0/48 个历史搜索结果。

工作树基线为 `1ea0cfc873c26d7c1e2ebbc50857978a2897e73f`。`git diff -- tool/run_isolated_validation.py tool/tests/test_isolated_validation_runner.py` 的 SHA-256 为 `bfc59303a75b195b34075bdf8de9bf8c04a4cc9a35f48a3981cef35ea29294c3`。

## 并发验证

主机门禁中的模拟 Flutter 和 ADB 曾使用真实 AVD 的序列号。真实 runner 持锁时，模拟用例在进入各自的测试断言前失败。测试夹具现为每个测试进程生成独立序列号，退出后回收自身的锁文件。

两个 runner 选择不同设备时也会共用工作区的 Flutter 构建产物。让第一轮停在构建中，旧流程仍让第二轮构建并安装。现按实际工作区加锁，覆盖构建、产物消费和收尾。共享工作区的第二轮在构建前退出，第一轮完成后可重跑。Android 设备锁继续保护跨工作区操作同一设备的场景。需要并行跑多个设备时，可为各轮使用独立工作区。

在真实 Android ARM64 AVD 的 Release `backup-matrix` 持锁期间，独立启动的模拟 runner 回归已通过。并行启动的 `bash tool/check.sh` 最终通过 76 项 Python 和 621 项 Flutter 测试，另有 1 项 Flutter 测试跳过。静态分析通过，搜索结果堆保留为 0/48。真实备份矩阵通过，正式包安装路径复核一致。 [并发证据与设备回执](runner-concurrency.json)

## Android Release 界面与离线闭环

显式查找用例原先在第一张截图前抛出 `MissingPluginException`。Flutter 3.47.9 的 Android Release 不注册 `integration_test` 开发依赖的截图插件。继[按住录音和语音追加](../2026-11-28-capture-move/README.md#android-release-录音验收)之后，其余九条受保护界面用例统一使用同一截图实现。Release 保存 Flutter 应用绘制区域，Profile 继续使用截图插件。系统键盘的尺寸和避让以真实 IME inset 断言验证。独立的模型调试 runner 仍按 Debug 路径运行。

| Release 用例 | 截图 | 主要断言 |
| --- | ---: | --- |
| `explicit-search` | 22 | 手动提交、日期筛选、加载时保留上次结果、失败后重试和返回原文 |
| `voice-query` | 12 | 设备录音、受控转写、确认后查询、取消与失败清理、查询不入库 |
| `search-origin` | 18 | 命中原音回放、返回所属记录、原文变动和删除后刷新 |
| `detail-edit` | 24 | 暂停和定位、编辑冲突、双倍字体和真实键盘、原始转写与音频保持 |
| `text-append` | 22 | 分页浏览追加、保存重试、所属记录删除后显式保存为独立记录 |
| `delete-confirmation` | 14 | 删除范围变化后重新确认、事务失败回滚、成功后音频清理 |
| `continuous-home` | 8 | 保存按钮避让键盘、双倍字体、85 条时间线、41 条收藏和单条局部更新 |
| `ui-flows` | 9 | 原生录音收起后仍持有同一会话、提交后才提示保存、日志故障后重试 |
| `continuous-workflow` | 8 | 系统断开默认网络、两次真实 SenseVoice、一次真实 BGE、应用网络尝试 0 次、文字与语音追加及整组确认删除 |

原模拟器的系统输入法报告可见，但其遮挡区域高度为零。临时打开硬键盘连接时显示软键盘的设置仍无法获得正高度，随后恢复该设置。干净的 Android API 36 ARM64 AVD 提供了 883 像素高的 IME 区域，首页、详情编辑和原生录音界面的 Release 均通过原有的真实键盘断言。原生录音界面还曾在离开设置页时立即查找首页文案而失败，现在等待首页控件出现并核对浅色主题。离线用例用公开或合成 PCM 驱动真实本地模型，runner 复核网络设置恢复。

Profile 复跑显式查找、离线闭环及详情编辑，均通过。详情编辑两个模式都记录了 883 像素的真实键盘 inset，离线闭环两个模式都验证断网、实际推理和环境恢复。

从隔离测试包回读 191 个 PNG，其中 Release 137 张、Profile 54 张。所有文件为 1080 × 2400，逐个核对了分块 CRC 和摘要，并复核各轮的测试资料目录已清理。Release 应用截图范围止于 Flutter 绘制区域，系统键盘在独立窗口。界面抽查涵盖查找加载和相近结果、离线结果、写库失败后的删除界面，以及键盘避让时的应用布局。APK、运行编号和源码指纹记录在[机器回执](release-interface-flows.json)。

设备验证结束后关闭干净 AVD，完整 `bash tool/check.sh` 通过。76 项 Python、636 项 Flutter 测试通过，另有 1 项 Flutter 测试跳过。静态分析通过，堆回收专项保留 0/48 个历史搜索结果。

```sh
mkdir -p build
evidence=$(mktemp -d "$PWD/build/release-interface.XXXXXX")
python3 tool/run_isolated_validation.py --platform android --device emulator-5554 \
  --target acceptance --case explicit-search --mode release \
  --evidence "$evidence/explicit-search.json"
python3 tool/run_isolated_validation.py --platform android --device emulator-5554 \
  --target acceptance --case continuous-workflow --mode release \
  --evidence "$evidence/continuous-workflow.json"
```

将 `--case` 换成表中用例可逐条执行。离线闭环需在启用默认网络的隔离模拟器预置项目固定模型和测试 PCM。真实键盘场景可按[独立运行验收](../2026-11-28-android-runtime/README.md#复现)准备干净 AVD 并选用其序列号。详情编辑和原生录音界面同时验证麦克风，启动该 AVD 时需保留虚拟音频设备。

## 验收回执在用例收尾后发布

Android Release 通过设备结果提供器读取回执。旧流程在用例体内写入 `passed: true`，此时资料库关闭和测试目录删除仍在 `finally` 中执行。隔离冒烟的故障注入在同一个 `finally` 中等待三秒后抛错，修复前 runner 退出 0 并写出通过回执，随后设备记录清理异常。修复后按相同方式注入，设备最终结果为 `passed: false`，runner 退出 1，主机没有生成通过回执。

20 个受保护的 Flutter 测试入口共用发布步骤。用例体暂存结果，发布步骤在测试体及其资源清理完成后核对 Flutter 报告的失败，再原子写入设备结果。通过文件写入后才向 Flutter driver 提供通过数据。独立帧性能用例沿用生产帧调度，测量函数在关闭测试资料库和删除目录后才返回用于发布的指标。正常冒烟在登记候选通过结果时断言设备结果文件仍未出现。

在 Android API 36 ARM64 隔离模拟器复验了 Release 冒烟、离线闭环、加密备份和原生录音界面，以及 Profile 冒烟、显式查找、采集中终止进程后恢复和独立帧性能。八次均通过，设备缓存或结果提供器中的最终数据与宿主回执逐项一致。 [故障对照、运行回执与源码指纹](terminal-results.json)
