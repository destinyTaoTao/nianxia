# 导出与恢复的文件边界

完整备份与可读导出在估算空间、读取音频时分别核对原音路径。媒体根目录和 WAV 都必须是应用资料库内的预期文件实体。导出与恢复的暂存目录也要在写入、提交和清理前核对。启动清理遇到暂存目录链接时只解除链接，保留目标内容。[备份与存储验证](../2026-11-27-backup-storage/README.md) · [T14 验收矩阵](../2026-11-26-t14-automatic/acceptance-matrix.md)

- 在准备阶段收到取消或关闭后停止后续准备。成品在同一应用目录内原子重命名，取消检查紧邻重命名。
- 恢复写入前校验媒体根，合并事务复核预备 WAV 的类型、大小、模式与时间信息。预备 WAV 消失或状态变化会回滚本批恢复。相同判定也会复核本地音频哈希对应的文件状态，失效时保留已有记录并恢复独立副本。文件状态记录在可丢弃的恢复数据库中，原始 schema 和备份交换格式保持现有契约。
- 文件状态检查覆盖受控的阶段间变化。它保留已有的归档哈希、格式校验和媒体租约，并避免在写事务中重复扫描所有 WAV 内容。

## 验证与复盘

后续在独立 API 36 ARM64 AVD 完成原生密码备份和恢复往返。[Android Release 验收](../2026-11-28-android-runtime/README.md)

- 42 项定向测试通过。合成资料故障注入覆盖媒体库链接、WAV 链接、空间估算结束后才替换的链接、暂存目录链接及悬空链接、外部链接目标保存、取消和关闭资料库。快照测试继续覆盖导出中编辑和拒绝删除。
- 恢复提交故障先插入排序靠前的文字记录，再让缺失或已修改的音频触发整批回滚。还覆盖本地音频计算哈希后变化，验证旧记录保留、新副本使用备份里的内容。
- 完整主机门禁通过 56 项 Python 测试、593 项 Flutter 测试、静态分析和堆回收专项。主机原生 age 适配器另外通过 4 项测试，包含密码备份与恢复往返。
- Android ARM64 release 候选通过构建、包身份、签名和清单静态检查，使用 Android Debug 证书。本轮未安装候选包，双端真机仍待验收。产物 51,794,209 字节，SHA-256 为 `92f05977b85e6bccb234b533601c1af7627cd220da2a1f8a7617018407b4f3aa`。
- 发布前校验只能保护已经验过的输入。预检、文件写入、恢复准备和最终提交之间存在独立失败窗口。回归故意在相邻阶段之间更换文件，检查产物、原记录和清理意图。

## 空间预检实测

Apple M4、SQLite 3.51.0，合成的 1 秒 PCM16 WAV，五次采样取中位数。按不同音频文件获取大小，完整备份再乘以各自引用次数，可读导出计一次。四组预估字节数均与旧算法相同，源数据库和样本 WAV 的 SHA-256 一致。[原始样本](backup-space.json)

| 合成资料 | 完整备份预检 | 可读导出预检 |
| --- | ---: | ---: |
| 10,000 条记录共用 1 份原音 | 99.61 → 1.14 ms | 0.67 → 0.76 ms |
| 1,000 条记录各有独立原音 | 8.05 → 8.72 ms | 7.79 → 7.74 ms |

独立音频预检增加路径和取消检查，文件长度在独立 isolate 中同步读取。以上为主机空间预检，未计入最终打包及系统分享。

```sh
dart run docs/validation/2026-11-28-backup-boundary/benchmark_backup_space.dart
flutter test --no-pub --reporter expanded test/readable_export_test.dart test/backup_v2_test.dart test/encrypted_backup_test.dart
bash tool/check.sh
```

工作树基线为 `1ea0cfc873c26d7c1e2ebbc50857978a2897e73f`。备份、恢复和测试相关文件的工作树 Git diff SHA-256 为 `8e5d36aba88968a6ad2243f39832cd35f9adbb87b67c3421d4f3161a2e8bbc2b`，压测脚本 SHA-256 为 `b5140f36f69e348dd008aac41f03d9742ef1593eeeb841209814b5c300c9ad01`。

## 恢复副本内容校验

合成夹具在解包后、合并前更改一个 PCM 字节，保留原长度并恢复原 mtime。旧流程仍提交了记录。把同一暂存 WAV 换成指向等内容文件的符号链接，也能复现错误接受。独立审查另外复现了提交失败后悬空链接留在媒体目录的情况。

- 解包校验 ZIP 的 CRC、条目大小及归档元数据。恢复准备拒绝暂存原音链接，复制到已登记清理意图的媒体位置后，在这份最终副本上核对长度、WAV 时长和 SHA-256。每份归档 WAV 的完整 SHA-256 在恢复中计算一次。已有本地去重候选仍核对自己的摘要与文件状态。
- SHA-256 验证成功才登记最终文件状态。同步合并事务在决定新增或跳过重复前检查该状态。临时文件未准备好、消失或变化时，本批回滚。清理先核对原始资料引用，再用不跟随链接的类型检查删除文件或链接自身。意外目录保留清理意图。
- 主机回归覆盖同长度改动、同内容链接、提交前移走、恢复原 mtime 的改动、悬空链接，以及 CRC 正常但 WAV 时长或摘要不一致。有匹配本地副本的损坏归档仍被拒绝。夹具核对原有资料、清理意图和原音，并用同一份有效备份重试成功。[文件边界回归](../../../test/readable_export_test.dart) · [归档回归](../../../test/backup_v2_test.dart)

Apple M4 主机每个方案运行一次大备份回归。每次生成同样布局和大小的 573,721,605 字节备份，含 140 个 WAV 和 60 条纯文本。仅计首次 `BackupService.restore` 调用，计时后逐个核对 140 个源与目标 WAV 的 SHA-256。

| 方案 | 首次恢复 |
| --- | ---: |
| 原实现，在解包时检查摘要 | 4.58 秒 |
| 过程对照，暂存和最终副本均检查摘要 | 7.54 秒 |
| 最终实现，在最终副本检查一次摘要 | 5.00 秒 |

以上为单次主机对照。Android API 36 隔离 Release 包通过真实 age 密码备份恢复。提交前注入悬空链接后，原库仍为空，媒体目录与清理意图均清空。有效备份随后恢复 3 条记录，保留追加关系，32,044 字节原音 SHA-256 一致，再次恢复全部跳过。runner 核对正式包安装路径。[主机测量回执](restore-audio-integrity.json) · [Android 回执](restore-audio-android.json)

备份专项 50 项通过。`bash tool/check.sh` 通过，Python 75 项、Flutter 619 项通过，另有 1 项跳过。静态分析通过，搜索结果堆保留为 0/48。双端真机文件选择和恢复仍待验收。

```sh
flutter test --no-pub test/readable_export_test.dart test/backup_v2_test.dart \
  test/backup_entry_validation_test.dart test/encrypted_backup_test.dart
flutter test --no-pub --plain-name '超过512MiB完整备份真实往返' test/backup_test.dart
python3 tool/run_isolated_validation.py --platform android --device emulator-5554 \
  --target backup --mode release --case backup-matrix --evidence /path/to/receipt.json
```

## 所选文件快照

两项合成测试先在旧流程复现了错误导入。普通 ZIP 在空间预检期间被另一份有效备份替换后，旧流程接受了替换包。密码备份在输入密码期间被另一份使用相同密码的有效文件替换后，旧流程导入了替换包独有的记录。

- 恢复解析所选路径并通过同一个打开的句柄识别格式、按最多 1 MiB 的块写入私有暂存。复制前后复核解析目标、文件大小及修改状态。空间预检期间发现选中的 ZIP 已更换时拒绝恢复，保留原记录并清理暂存，原件可重新选择。
- 密文写入私有暂存后才显示密码对话框。外部路径随后被替换时，本次仍导入快照中的原内容。关闭资料库时取消密码等待并释放媒体租约，迟到的密码字节也会清零。age 解密完成即删除密文快照，解包结束即删除 ZIP，随后才准备媒体与数据库提交。
- 一致性从应用打开文件时起算。路径解析和文件状态检查覆盖可观测到的文件变化，完整性由归档校验和密码备份的 age 认证负责。

Apple M4 主机每个方案各运行一次相同布局的约 547 MiB 合成备份，含 140 个 WAV 和 60 条纯文本。计时覆盖首次 `BackupService.restore`，计时结束后逐个核对 WAV 的 SHA-256。两次均通过。 [原始测量](restore-selected-file.json)

| 恢复输入 | 首次恢复 |
| --- | ---: |
| 旧流程直接解包外部 ZIP | 4.45 秒 |
| 新流程先生成私有快照 | 5.25 秒 |

备份专项通过 56 项。Android API 36 ARM64 隔离 Release 使用真实 age 适配器，核对密码回调调用一次且返回的缓冲区已清零。恢复 3 条记录，保留追加关系和 32,044 字节原音的 SHA-256，再次恢复全部跳过。正式包的安装路径一致。Android 和 iOS 真机上的系统文件选择器仍待验收。 [Android 回执](restore-selected-android.json)

主机门禁中的 runner 模拟用例与真实 AVD 使用同名设备锁，并行时 Python 用例因锁冲突失败。Android 任务完成后串行重跑 `bash tool/check.sh`，75 项 Python 测试、621 项 Flutter 测试通过，另有 1 项 Flutter 测试跳过。静态分析通过，搜索结果堆保留为 0/48。

## 解包预检与有界暂存

格式 1 和 2 的旧实现都在写出 WAV 后才拒绝缺父记录及音频声明大小错误。四条回归在旧实现确认已出现音频目录，在新实现确认音频目录和供合并使用的数据库均未发布。另一条回归写入超过一批的有效记录后注入 WAV CRC 错误，校验实际失败，已分批暂存的记录未发布。预先存在的解包目标链接也被拒绝，外部目标内容完好。 [解包回归](../../../test/backup_entry_validation_test.dart)

解包以 ZIP 中央目录记录已批准的路径和大小。只解析一次受限大小的记录块，在开始写音频前验证完整父子关系、记录数、音频数和声明大小。记录每 1,024 条提交到独立的私有暂存数据库，ZIP CRC 和文件长度校验全部通过后才关闭并重命名数据库。恢复准备仍在最终媒体副本上核对 WAV 时长和 SHA-256。失败或取消由现有工作目录清理逻辑收尾。 [解包实现](../../../lib/data/backup_codec.dart)

Apple M4、Dart 3.13.7 AOT，以同一份纯文本 v2 ZIP 按 ABBA、BAAB 各版四次运行。每个夹具半数为子记录。计时覆盖整个解包调用，峰值 RSS 在读取全量暂存摘要前采集。所有轮次的暂存行摘要、归档摘要、合成源库和 SQLite 快照摘要一致。

| 记录数 | 解包耗时中位数 | 主机进程峰值 RSS 中位数 |
| --- | ---: | ---: |
| 20,000 | 1.177 → 0.680 s | 39.9 → 39.3 MiB |
| 100,000 | 5.983 → 3.387 s | 40.7 → 39.8 MiB |

十万条的单事务原型为约 3.36 秒、116 MiB。改用文件回滚日志的单轮原型仍用约 117 MiB，最终采用分批写入和单次发布。以上为合成资料的解包阶段测量。真实密码解密、音频准备和原库合并另由回归及设备流程验证。 [原始样本与验收回执](restore-metadata.json)

```sh
dart compile exe docs/validation/2026-11-28-backup-boundary/benchmark_restore_metadata.dart -o /path/to/bench
fixture=$(mktemp -d)
/path/to/bench create 100000 "$fixture"
/path/to/bench decode 100000 "$fixture"
flutter test --no-pub test/backup_entry_validation_test.dart test/backup_v2_test.dart \
  test/readable_export_test.dart test/encrypted_backup_test.dart test/backup_test.dart
```

备份专项通过 65 项，包含超过 512 MiB 的完整往返和 140 个 WAV 的逐个摘要核对。隔离 Android API 36 ARM64 Release 通过密码备份矩阵，含悬空链接清理、3 条记录恢复及 32,044 字节原音核对。完整 `bash tool/check.sh` 通过 76 项 Python、648 项 Flutter 测试和静态分析，Flutter 另有 1 项跳过。堆回收专项保留 0/48 个历史搜索结果。双端真机的系统文件选择与恢复仍待验收。

## 备份恢复进程终止

主机和隔离 Android API 36 ARM64 Release 使用相同的合成夹具。先通过应用导出一份含父项和录音追加的 ZIP，再编辑本地父项并删除旧追加。中断测试用实际解包、准备和合并逻辑。进程重启后的重试走应用的备份恢复入口。[夹具及复验断言](../../../test/support/backup_restore_crash_scenario.dart)

| 强制终止位置 | 首次重开后的记录数 | 重试后新增 / 跳过 |
| --- | ---: | ---: |
| 原音已写入并登记清理意图，合并前 | 1 | 2 / 0 |
| 录音追加已执行 SQLite INSERT，事务未提交 | 1 | 2 / 0 |
| SQLite 已提交，清理前 | 3 | 0 / 2 |

事务内的检查点由本次测试连接上的临时 `AFTER INSERT` 触发器发布。每组重开两次，验证本地编辑、冲突副本和父子重映射。32,044 字节原音和原 ZIP 的 SHA-256 均符合预期。未提交的媒体副本随持久清理意图回收，已提交的媒体引用经两次打开和重复恢复仍保留。最终每组都有三条记录和一份录音，再次恢复新增数为零。[三个 Android 回执及源码摘要](restore-process-kill.json)

Android 运行器在测试包发出当前运行的检查点后核对 PID，仅对已验证的模拟器测试包执行 `am force-stop`，确认旧 PID 消失后重新启动并核对新 PID。初次接入时设备进度白名单未识别新检查点，运行器超时退出且没有发出停止命令。新增契约测试检查运行器与设备端允许的检查点一致。双端真机的系统文件选择、密码输入及解密阶段中断另需验收。[受保护的运行器](../../../tool/run_isolated_validation.py)

普通 Android ARM64 Release APK 的清单未声明验收回执提供器。完整 `bash tool/check.sh` 通过 84 项 Python 测试、674 项 Flutter 测试和静态分析，另有 1 项 Flutter 测试跳过。搜索结果堆保留为 0/48。

```sh
flutter test --no-pub --reporter expanded test/backup_restore_crash_test.dart
for case_name in restore-kill-prepared restore-kill-transaction restore-kill-committed; do
  python3 tool/run_isolated_validation.py --platform android --device emulator-5554 \
    --target backup --case "$case_name" --mode release \
    --evidence "/path/to/existing-directory/$case_name.json"
done
```

## 分批清理原音

资料库维护每批处理最多 64 条清理意图，按文件名游标读取。发现新的删除意图时会再扫一轮，覆盖排序落在当前游标之前的条目。存储 isolate 在一个 SQLite 写事务中检查现存引用、解除链接及确认成功处理的意图。已解除链接但确认失败的条目保留在日志中，下次确认时可以接受确实不存在的文件。

写事务同时保护最终的孤儿音频隔离检查。主机回归在准备隔离目录期间新增原音引用，验证文件仍在媒体库。移除最终复核的负对照会将该文件移走。另一条回归在清理前面批次期间提交新的引用，验证最后一批保留其 WAV。新取得的备份租约优先于尚未开始的维护清理。

无权限路径、占位目录及异常类型的日志继续保留，后续条目仍可推进。对于不区分 ASCII 大小写的卷，批量清理在确认物理别名后，每批最多扫描一次覆盖索引。回归涵盖普通旧式文件名和非 ASCII 前缀相同、仅 ASCII 大小写有差别的文件名。[主机回归](../../../test/notebook_storage_lifecycle_test.dart)

| 主机对照 | 修改前 | 修改后 |
| --- | ---: | ---: |
| 320 条意图，新增 SQLite WAL 帧 | 647 | 15 |
| 十万条音频引用、64 个未命中别名候选，纯 SQL 中位耗时 | 113.25 ms | 5.92 ms |

WAL 对照用真实资料库和已不存在的占位路径，读连接固定快照以便核对新增帧。SQL 对照用 100,001 条合成引用、覆盖索引和 64 个未命中候选，前后各六轮。两项指标衡量原库写入和别名查询，端到端清理时延和闪存写入需真机实测。[SQL 对照脚本](benchmark_media_alias_sql.py)

隔离 Android API 36 ARM64 Release 复跑上节的三个进程中断点。每组完成重启和原音摘要校验后，另在恢复后的同一资料库处理 320 条清理意图。三组均清空意图并新增 15 个 WAL 帧。[主机对照及三份 Android 回执](media-cleanup-comparison.json)

定稿通过 `bash tool/check.sh` 的 84 项 Python 测试、683 项 Flutter 测试和静态分析，另有 1 项 Flutter 测试跳过。搜索结果堆保留为 0/48。

```sh
flutter test --no-pub --reporter expanded \
  test/notebook_storage_lifecycle_test.dart test/backup_restore_crash_test.dart
python3 docs/validation/2026-11-28-backup-boundary/benchmark_media_alias_sql.py
```

## 恢复收尾的文件归属与分批确认

每次恢复创建带随机标识的私有工作目录。准备原音时，用工作目录和归档记录 ID 派生目标 WAV 名，拒绝已存在的文件或清理意图，并在复制前持久登记新意图。合并与收尾分别重新核对派生名称。清理每次从暂存读取至多 64 个 ID 和文件名，并复用资料库维护的写事务来复核引用、删除确属本批的副本和确认意图。进程终止后，启动维护继续重放原库中的持久意图。派生名称符合备份归档的 UUID WAV 命名约定。

负对照分别复现暂存项越出媒体目录、借用另一恢复任务的有效清理意图。回归覆盖拒绝覆盖现存文件或认领已有意图、拒绝跨批合并，以及保留缺持久意图的文件、其他任务的文件和已被记录引用的原音。已有记录、清理意图和文件内容均有断言。 [恢复回归](../../../test/backup_v2_test.dart)

Apple M4、SQLite 3.51.0，六轮分别在两份新建的原库登记同一组 320 个实际长度的派生文件名，轮换执行顺序。旧路径用逐条原库确认模拟已不存在副本的收尾，新路径调用 `RestoreStore.cleanup`。固定读快照后只计新增 WAL 帧。

| 320 条意图 | 最小–最大 WAL 帧 | 中位数 |
| --- | ---: | ---: |
| 逐条确认 | 670–677 | 675.5 |
| 分批确认 | 37–43 | 40 |

该对照衡量原库 WAL 写入。大小写不敏感的卷上的实际文件删除另有专项测量。 [主机原始样本及隔离 Android Release 回执](restore-cleanup-comparison.json) · [实际 WAV 清理对照](#大小写别名清理的索引范围查找)

隔离 Android API 36 ARM64 Release 通过三个进程终止场景和密码备份往返。每组重启场景验证原有编辑、原音摘要以及重复恢复，再确认 320 条恢复清理意图，分别新增 38、40、39 个 WAL 帧。密码备份恢复 3 条记录及 32,044 字节原音。守护运行器核对正式应用安装路径，真机文件选择和跨平台恢复仍待验收。

定向主机回归 63 项通过。完整 `bash tool/check.sh` 通过 84 项 Python 测试、686 项 Flutter 测试和静态分析，另有 1 项 Flutter 测试跳过。堆回收专项保留 0/48 个历史搜索结果。

```sh
flutter test --no-pub --reporter expanded test/backup_v2_test.dart \
  test/notebook_storage_lifecycle_test.dart test/backup_restore_crash_test.dart \
  test/readable_export_test.dart
```

## 大小写别名清理的索引范围查找

在不区分大小写的卷上，清理真实文件前要保护引用同一文件的 ASCII 大小写别名。旧查询对音频列执行 `lower`，每批扫描整个索引。新查询为各个四字节 ASCII 前缀生成大小写组合，在已有的二进制索引内做上下界查找，再匹配完整名称。旧文件名不适合按此前缀查找或索引缺失时，使用原有扫描。异常 BLOB 引用也保留原有的折叠校验。

回归使用实际 WAV 和 8,192 条范围外引用。旧路径执行了 8,196 次折叠，超过 256 次断言上限。新路径通过该上限，并分别在有索引和无索引时删除未引用 WAV，保留混合大小写及异常 BLOB 引用对应的文件。另有旧名字和非 ASCII 后缀的实体文件回归。 [回归测试](../../../test/notebook_storage_lifecycle_test.dart)

Apple M4、Dart 3.13.7 AOT、SQLite 3.51.0。在大小写不敏感的主机卷上，每轮处理 320 份实际存在的 32,044 字节 WAV，包含 SQLite 写事务、文件删除和意图确认。每版每组丢弃首次热身，随后取五轮中位数。各轮确认 240 份未引用 WAV 已删除、80 份有别名引用的 WAV 摘要保持一致、资料库中的音频引用摘要一致，且清理意图归零。

| 资料库中的音频引用 | 整批清理中位耗时，旧版 → 新版 |
| --- | ---: |
| 1,000 | 13.25 → 13.96 ms |
| 10,000 | 18.38 → 16.20 ms |
| 100,000 | 54.67 → 17.32 ms |

大库单批范围查找减少了读索引的工作。小库多了查询准备开销。测量覆盖主机的清理阶段，两个目标真机的整体恢复耗时仍待验证。 [样本与运行回执](media-alias-range-comparison.json)

隔离 Android API 36 ARM64 Release 通过三个进程强停场景和密码备份往返。主机定向回归通过 65 项。完整 `bash tool/check.sh` 通过 84 项 Python 测试、688 项 Flutter 测试及静态分析，另有 1 项 Flutter 测试跳过。堆回收专项保留 0/48 个历史搜索结果。

```sh
dart compile exe docs/validation/2026-11-28-backup-boundary/benchmark_media_alias_wav.dart \
  -o /path/to/media-alias-bench
/path/to/media-alias-bench 100000
```
