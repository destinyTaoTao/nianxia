# 本地任务交接、模型切换与调度吞吐

以 `1ea0cfc873c26d7c1e2ebbc50857978a2897e73f` 为工作树基线，继承 [录音移动凭据验证](../2026-11-28-capture-move/README.md)。使用临时资料库、受控推理适配器和真实 SQLite 验证，原始 schema 2 与任务 sidecar v1 保持兼容。

## 设计

- 领取后开始采集时，将任务归还为待处理并恢复已用次数与重试时间。真实的本地推理失败继续使用 1 秒、5 秒退避和三次上限。
- 后台推理绑定领取时的记录修订。转写、嵌入均在结果交给存储前复核适配器代际，存储仍复核来源修订，嵌入额外复核数据库的模型版本。被换代的转写清理自己的运行状态。同一修订可由新模型接续，用户在途编辑仍保留。
- 调度器退出后，未发布的结果释放租约，替换调度器可以继续领取。读取数据库版本之后重新检查适配器，避免旧调度对已经有效的新索引应用旧配置。
- 领取任务优先使用已有的就绪队列。补充任务每批投影 32 个来源 ID 和修订号，在一个 SQLite 保存点中写入，批与批之间向存储请求让出执行机会。遇到空间耗尽时保留 SQLite 原始错误和既有失败上限。

## 调度微基准

同一 Apple M4 主机上，每轮建立独立的临时 SQLite 资料库，包含 1,200 条、每条 1,024 字的合成记录。计时覆盖任务发现、领取、写入固定向量和确认。三轮前后对照，中位耗时从 2,468 ms 降到 866 ms，约减少 65%。模型推理、手机存储、后台系统调度和热功耗需要通过另外的实测验证。[原始样本](job-probe.json)

```sh
flutter test --no-pub --reporter expanded docs/validation/2026-11-28-background-jobs/job_probe_test.dart
flutter test --no-pub --reporter expanded test/background_runtime_test.dart test/background_tasks_test.dart test/local_job_recovery_test.dart test/local_job_retention_test.dart test/transcription_recovery_test.dart
bash tool/check.sh
```

## 复盘

- `bash tool/check.sh` 通过 50 项 Python、538 项常规 Flutter 测试和静态分析，VM 堆回收专项保留 0/48 个历史搜索结果。后台任务和相关记录流的 32 项定向测试通过。
- 回归用例在真实 SQLite 上检查了采集争用时的额度、返回时的任务状态，以及模型切换后的原文和向量。外部测试连接使用忙等待，避免把合法的短暂写事务混淆为业务失败。
- 模型切换时，等到最终状态再检查可能错过短暂提交的旧结果。测试通过变更通知核对当时的 SQLite 状态，覆盖旧结果从未完成发布的要求。
- Android ARM64 release APK 构建并通过静态检查，验证了应用 ID、SDK 范围、备份和明文流量开关、测试入口排除及 v2 签名。APK 为 51,794,209 字节，SHA-256 为 `24d93299c650593b5d814a1ba46e3c972d45940cf0a615a1358d6bbc14c6a28c`。候选包使用 Android Debug 签名，验证范围限于静态检查。
- 正式设备上的采集抢占、恢复用时和并发搜索体验仍待验证。[T14 验收矩阵](../2026-11-26-t14-automatic/acceptance-matrix.md)

六个相关生产文件的工作树差异 SHA-256 为 `be6d1eb10aaeef4ea3d4eeea8ab2c7883413357f990ae96a66f0b6532b5af302`，计算范围为 `git diff -- lib/app/background_tasks.dart lib/app/notebook.dart lib/data/local_job_store.dart lib/data/record_repository.dart lib/data/storage.dart lib/domain/local_job.dart`，包含前几轮对资料库模块的改动。

## 模型检查恢复与诊断

旧调度一次性等待两种模型的就绪结果。任一检查抛出异常都可能让另一项任务停止，队列没有待重试租约时也没有唤醒时间。主机红测分别复现了语音检查连续失败时向量任务停滞、语义检查一次失败后无通知不再执行，以及模型换代后旧结果被归入成功诊断。

- 语音和语义各自维护检查退避，首次等待 1 秒，逐步增至最多 30 秒。以单调时钟计算，模型明确发送状态变化时提前复查。每次完成在途任务后，按就绪复查和任务重试中更早的时机唤醒。
- 检查异常记录对应能力的准备阶段延后事件，只导出封闭错误类别。因修订或模型代际变化被丢弃的结果记录为过期。回归核对旧代际没有成功事件，原始异常消息和源记录标识未出现在导出。
- Android API 36 ARM64 隔离 Release 使用受控推理适配器。采集结束后注入一次语义就绪检查失败，不再发出适配器或资料更新通知，随后由自动重试完成 SQLite 向量写入。已提交转写、旧租约、同库竞争和原始 schema 2 的回归同时通过。

[调度实现](../../../lib/app/background_tasks.dart) · [主机回归](../../../test/background_runtime_test.dart) · [隔离设备回归](../../../integration_test/local_jobs_test.dart) · [验收回执](model-readiness.json)

```sh
flutter test --no-pub test/background_runtime_test.dart test/background_tasks_test.dart \
  test/local_job_recovery_test.dart test/local_job_retention_test.dart test/operation_diagnostics_test.dart
python3 tool/run_isolated_validation.py --platform android --device emulator-5554 \
  --target acceptance --case local-jobs --mode release --evidence /path/to/local-jobs.json
bash tool/check.sh
```

后台任务及诊断专项通过 32 项。完整 `bash tool/check.sh` 通过 76 项 Python 测试、650 项 Flutter 测试及静态分析，Flutter 另有 1 项跳过。堆回收专项保留 0/48 个历史搜索结果。真机上的系统后台调度和模型 I/O 恢复时间仍待验收。

## 持续通知与任务缓存空间恢复

连续通知曾反复取消待执行计时器。新调度保留较早的唤醒时间。主机回归每 25 ms 发送一次资料通知，在计时器仍活跃时核对索引已提交。

任务缓存写入遇到真实的 SQLite 页数上限时，先尝试清理过期行，再按 1 至 30 秒退避。重试时间独立于待处理行。空队列上的首次入队写入失败后，回归在保持资料库打开、不给调度器发新通知的情况下解除容量故障，并观察到索引完成和空间提示清除。

确认写入失败时，进程内保留结果及原租约，恢复后优先补写。回归在原任务已领取时触发 `SQLITE_FULL`，解除故障后核对任务回到待重试状态、尝试次数未多扣、旧租约无法修改新领取的任务。进程重启继续从 SQLite 租约和原库结果对账。

Android API 36 ARM64 隔离 Release 使用受控推理适配器和真实 SQLite，验证持续通知下完成索引、侧库空间恢复且不重开资料库。设备回执中的 `continuousNotificationWakeup` 和 `queueSpaceRecovered` 均为 1，原始资料仍为 schema 2。

[调度实现](../../../lib/app/background_tasks.dart) · [任务缓存实现](../../../lib/data/local_job_store.dart) · [主机调度回归](../../../test/background_runtime_test.dart) · [租约回归](../../../test/local_job_retention_test.dart) · [设备测试](../../../integration_test/local_jobs_test.dart)

健康队列对照使用 Apple M4 和 Dart 3.13.7，每轮 1,200 条合成记录，计时包括发现、领取、写固定向量和确认。按 ABBA 执行。AOT 每版八轮，中位数 837.7 → 841.9 ms，样本范围 833.8–844.8 ms 与 836.8–864.2 ms。Flutter JIT 每版六轮，中位数 855.5 → 915.5 ms，范围 841–987 ms 与 856–1,023 ms。两种运行模式的原始样本分别归档。

[健康队列 AOT 基准](job_probe_aot.dart) · [主机及设备验收回执](wakeup-space.json)

```sh
dart compile exe docs/validation/2026-11-28-background-jobs/job_probe_aot.dart -o /path/to/job-probe
/path/to/job-probe
flutter test --no-pub docs/validation/2026-11-28-background-jobs/job_probe_test.dart
```

后台任务及诊断专项通过 35 项。主机 `bash tool/check.sh` 通过 76 项 Python、653 项 Flutter 测试和静态分析，另有 1 项 Flutter 测试跳过。堆回收专项保留 0/48 个历史搜索结果。双端真机的存储压力与系统后台唤醒仍待验收。

## 任务侧库启动与接管

启动前检查 `jobs.sqlite`、`jobs-owner.sqlite` 及各自的 WAL、SHM、回滚日志路径。存在符号链接、非普通文件或与原库及其辅助文件同 inode 时停用任务侧库。保持异常路径和目标文件原样。测试覆盖任务和所有权库的链接、辅助路径硬链接、原库 SHA-256 以及重开后读到的原文。

空侧库可以重新初始化。已知 v1 的标识、建表、索引和旧租约回收由侧库事务提交。另一个存储实例仍持有 SQLite 写锁时，等待者保持原租约原样，按 1 至 30 秒退避，释放后才能接手。状态读取保留到期的提醒，不会提前消费唤醒时间。主机从两个真实存储实例验证了调度器自动接手、旧令牌失效及无需重开应用。真实页数上限测试在启动回收时失败，解除故障后旧任务按下一次尝试继续。

未知版本和未标识的非空数据库保留原字节。调度一次读取队列状态和唤醒时间，区分锁争用、空间不足与需要人工处理的不兼容状态。

[任务侧库实现](../../../lib/data/local_job_store.dart) · [主机恢复回归](../../../test/local_job_recovery_test.dart) · [主机调度回归](../../../test/background_runtime_test.dart) · [Android 隔离用例](../../../integration_test/local_jobs_test.dart)

```sh
flutter test --no-pub test/local_job_recovery_test.dart test/local_job_retention_test.dart \
  test/background_runtime_test.dart test/background_tasks_test.dart test/operation_diagnostics_test.dart
python3 tool/run_isolated_validation.py --platform android --device emulator-5554 \
  --target acceptance --case local-jobs --mode release --evidence /path/to/local-jobs.json
bash tool/check.sh
```

Apple M4、Dart 3.13.7 AOT，按 ABBA 执行，每版 60 次。计时覆盖任务侧库打开与可用性判断。首次初始化中位数 1.291 → 0.737 ms，已有空闲侧库重开 0.898 → 0.347 ms。每轮使用新建的合成资料库，重开后验证可领取原记录，原文一致。 [打开基准](job_open_probe.dart) · [原始样本与验收回执](job-open-recovery.json)

```sh
dart compile exe docs/validation/2026-11-28-background-jobs/job_open_probe.dart -o /path/to/job-open-probe
/path/to/job-open-probe
```

Android API 36 ARM64 隔离 Release 通过活跃租约保护和释放后接管，`ownerLeaseProtected` 与 `ownerLeaseHandedOff` 都为 1，原库仍是 schema 2。主机专项通过 44 项。完整 `bash tool/check.sh` 通过 76 项 Python、662 项 Flutter 测试及静态分析，另有 1 项 Flutter 跳过。堆回收专项保留 0/48 个历史搜索结果。

## 强制终止与热回滚日志

回滚日志保存事务前的页，SQLite 会在读取一致状态前完成必要的回放。只读探测遇到热回滚日志时会返回 `SQLITE_READONLY_ROLLBACK`。 [SQLite 锁定与回滚](https://sqlite.org/lockingv3.html#dealing_with_hot_journals) · [SQLite 错误码](https://sqlite.org/rescode.html#readonly_rollback)

旧实现将上述错误判为任务侧库不可用。现在只读探测识别该错误，领取任务所有权后，将任务库和回滚日志复制到独立临时目录，由 SQLite 回放副本。确认已提交身份、版本及原文件状态后，再打开原侧库执行 SQLite 回滚和租约对账。侧库只使用单库事务，恢复检查拒绝可能引用副本外文件的超级日志尾标。 [SQLite pager 源码](https://raw.githubusercontent.com/sqlite/sqlite/version-3.51.0/src/pager.c) · [任务库实现](../../../lib/data/local_job_store.dart)

主机测试用单独 Dart 子进程开启真实写事务，将未提交页压入数据库文件，再由父进程发送 `SIGKILL`。v1 恢复原任务到下一次尝试，旧令牌失效，原始 SQLite 摘要一致。v2 额外注入一次主文件版本字段写入，模拟主文件暂时显示 v1 的晚期中断窗口。独立回放确认已提交版本仍是 v2，应用保留主文件和日志的 SHA-256，原文可用。真实进程结束、热日志和保留证据分别有独立断言。 [主机回归](../../../test/local_job_crash_test.dart)

```sh
flutter test --no-pub test/local_job_crash_test.dart test/local_job_recovery_test.dart
python3 tool/run_isolated_validation.py --platform android --device emulator-5554 \
  --target acceptance --case local-jobs --mode release --evidence /path/to/local-jobs.json
bash tool/check.sh
```

Android API 36 ARM64 隔离 Release 在测试包内启动系统 SQLite 子进程，确认写事务已执行后发送 `SIGKILL`。重开时驱动确实遇到 776，随后取回同一个任务的新租约，原始资料库 SHA-256 一致。设备回执 `nativeHotJournalRecovered=1`，正式包的安装路径核对一致。

Apple M4、Dart 3.13.7 AOT 正常打开侧库的 ABBA 对照每版 60 次。新建中位数 695.5 → 725.5 微秒，已有空闲侧库重开 315.0 → 319.5 微秒，前后范围重叠。热日志恢复时的复制开销随侧库和日志大小变化。 [可复跑打开基准](job_open_probe.dart) · [原始样本与验收回执](job-hot-journal.json)

专项通过 46 项。完整 `bash tool/check.sh` 通过 76 项 Python、664 项 Flutter 测试和静态分析，另有 1 项 Flutter 跳过。堆回收专项保留 0/48 个历史搜索结果。

## 模型就绪检查独立推进

语音或语义模型的就绪检查挂起时，旧调度让另一侧的任务一起等待。两个主机对照均在 3 秒内未观察到应提交的 SQLite 结果。独立检查后，这两种交错都先提交就绪一侧的结果，放行另一项检查后自动接续。每种能力最多保留一个在途检查。

模型通知使旧的就绪结果失效。主机回归在领取 SQLite 租约时让同版本模型变为不可用，修复前任务进入永久失败，修复后任务归还到待处理，尝试次数归零，模型恢复后提交同一修订。模型代际和来源修订仍由写回路径复核。

队列查空后，另一项模型检查的退避和完成只唤醒调度，无须再发现该队列的来源。回归使用独立 SQLite 连接写入一个可发现的修订作为探针，核对退避和检查返回期间均未触发嵌入，收到资料通知后提交新修订。记录、模型状态或任务到期时恢复发现。任务侧库给出的重试时间在收到时换算为单调截止点，已安排的唤醒可以跨越系统时钟回拨。

Android API 36 ARM64 隔离 Release 使用受控推理适配器。语音检查始终未放行，语义检查注入一次异常后恢复，SQLite 向量提交。一次复验先观察到任务侧库写锁争用。用例改为等待目标空间提示，并在解除容量故障后单独计时，复跑同时确认空间恢复和语音检查只有一个在途调用。正式包的安装路径核对一致。

[调度实现](../../../lib/app/background_tasks.dart) · [主机回归](../../../test/background_runtime_test.dart) · [隔离 Android 用例](../../../integration_test/local_jobs_test.dart) · [验收回执](readiness-independence.json)

```sh
flutter test --no-pub test/background_runtime_test.dart test/background_tasks_test.dart \
  test/local_job_recovery_test.dart test/local_job_retention_test.dart \
  test/local_job_crash_test.dart test/operation_diagnostics_test.dart
python3 tool/run_isolated_validation.py --platform android --device emulator-5554 \
  --target acceptance --case local-jobs --mode release --evidence /path/to/local-jobs.json
bash tool/check.sh
```
