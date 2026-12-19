# 备份发布、媒体引用与主机门禁

基线为 `1ea0cfc873c26d7c1e2ebbc50857978a2897e73f`。本轮沿用 [密码备份 ADR](../../adr/0003-password-encrypted-backups.md) 和 [T14 验收矩阵](../2026-11-26-t14-automatic/acceptance-matrix.md)，使用 Flutter 3.47.9、Dart 3.13.7 和 Apple M4 主机。

后续共享音频兼容、恢复幂等和 20,000 条纯文本性能复测见 [共享音频导出与重复恢复](archive-roundtrip.md)。路径和恢复提交故障注入见 [导出与恢复的文件边界](../2026-11-28-backup-boundary/README.md)。

## 设计与取舍

- 完整备份、可读导出和密码备份共用一个操作暂存目录。密码备份的 SQLite 快照、明文 ZIP 和转换中间文件都留在应用私有暂存目录。适配器成功返回且通过取消检查后，把成品一次重命名到导出目录。成功、失败和取消走同一清理路径，进程退出遗留的工作目录由现有启动清理处理。
- 音频引用查询通过只包含非空音频名的 SQLite 覆盖索引执行，服务于恢复复制、原音引用确认和清理。首次打开既有资料库时补建索引，schema 2、ZIP v2 与冻结 v1 夹具继续兼容。索引写入遇到 `SQLITE_FULL` 时继续使用扫描路径，在之后打开时重试。
- 主机门禁自动补跑搜索结果的堆回收检查。在这个专项模式下 VM 服务是必需条件，缺失会使检查失败。单次常规 `flutter test` 仍允许跳过依赖 VM 服务的用例。
- 暂存方案复用当前文件式加密适配器和归档格式。生成过程仍短时持有应用私有的明文 ZIP 和数据库快照，系统保护、应用备份排除和启动清理依然重要。原生 age 适配器继续使用实验入口。

## 媒体引用微基准

在主机 SQLite 3.51.0 上，把 1 万和 10 万条合成记录分别写入临时库。每库 25% 的记录有音频名，正文每条 200 个汉字。每轮执行 256 次等值查询，含 64 次命中和 192 次缺失，取三次中位值。脚本同时验证命中数并记录建索引耗时和文件增量。

| 记录数 | 256 次查询基线 | 建索引后 | 单次构建 | 文件增量 |
| ---: | ---: | ---: | ---: | ---: |
| 10,000 | 257.433 ms | 1.184 ms | 2.060 ms | 126,976 B |
| 100,000 | 2,876.001 ms | 1.252 ms | 15.073 ms | 1,232,896 B |

查询计划从 `SCAN records` 变为 `SEARCH records USING COVERING INDEX records_audio (audio=?)`。这些数字仅覆盖主机的单条 SQL 路径，端到端恢复还包含 ZIP 校验、音频读写和事务。[测量结果](media-reference-benchmark.json)

```sh
python3 docs/validation/2026-11-27-backup-storage/benchmark_media_references.py
```

## 实测与复盘

| 检查 | 结果 |
| --- | --- |
| `bash tool/check.sh` | 50 项 Python、510 项常规 Flutter 测试通过，静态分析无问题。依赖 VM 服务的用例在常规批次跳过，随后专项通过，48 个结果保留 0 个。 |
| 堆回收门禁负对照 | 传入 `NIANXIA_REQUIRE_VM_SERVICE=true` 且省略 `--enable-vmservice`，命令按预期失败并报告缺少服务。 |
| 主机 age 原型测试 | 4 项通过，包含真实适配器的完整密码备份与认证恢复。 |
| `flutter build apk --release --target-platform android-arm64` | 通过。确认普通包身份、ABI、SDK、备份与明文流量开关、v2 签名、模型清单以及实验库与验证 provider 的排除。构建使用 Android Debug 试用签名，设备安装与运行待验收。 |

Android 检查包为 51,794,209 字节，SHA-256 为 `95f679d29f11d62cfcee704c636cfbed2d59b95f3821ce4139bdbb51951d33ef`。工作树生产代码差异的 SHA-256 为 `a5b1d6b6fe5f88f157d2dd4b01f9675b3831e85b4a645cd87368b34c609d53b5`，由 `git diff -- lib/app/backup.dart lib/data/record_repository.dart lib/data/schema_migrations.dart` 的输出计算。

- 在修复前用可暂停适配器观察到密码备份的明文 ZIP 进入成品目录。更新后的用例暂停在已写入部分转换输出的时刻，覆盖成功、转换写入失败、取消时的发布与清理。真实 age 适配器另跑完整导出、认证和恢复。
- 已有 schema 2 库重开回归断言原始行和 schema 版本，并检查音频查找命中及缺失结果。独立审查额外复现了首次索引构建上的空间耗尽。回归使用 SQLite 页数限额，验证读取可用、恢复空间后补建成功。
- 同一个回归用例可以先以失败复现证明自己会捕捉缺陷，再进入日常门禁。需要特殊运行时能力的检查把能力缺失作为显式结果，防止门禁把跳过误当作完成。
- 设备清单仅有两台 Android 模拟器，Mac 当前使用 Command Line Tools。Magic8 / iPhone 17 的真实文件分享与恢复、低存储空间表现、系统文件保护及实验加密的真机资源使用仍待验收。[T14 验收矩阵](../2026-11-26-t14-automatic/acceptance-matrix.md)
