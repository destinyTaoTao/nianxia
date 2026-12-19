# HNSW 节点读取的分配与峰值内存

隔离测量将内存增长定位到 HNSW 图遍历。此次继续在同一十万条、512 维的预建图夹具上逐项验证分配来源，并保留端到端首屏时延、回收与排序证据。[前一轮内存复核](../2026-11-29-date-search-memory/README.md)

## 实现

- 图节点缓存未命中时，通过 SQLite 预编译语句读取一行，省去通用结果集、列名和绑定列表的分配。读取前经受管的 `parameterCount` 校验语句及连接存活。列类型和 BLOB 长度在分配前检查，有效字节复制到由 Dart 持有的缓冲区。游标始终在同步方法内使用，通过 `finally` 重置。
- 读入节点时仍完整检查邻接编码。距离计算和层数访问只需要向量及层数。首次访问邻接时才生成键字符串，随后释放原始邻接字节。解包后返回可增长的列表，保留读取、修改、事务写回的行为。
- 项目锁定的 `sqlite3 3.9.0` 将原始游标标记为实验 API。升级该依赖时，复核 `parameterCount` 的存活校验、BLOB 拷贝和 `reset` 语义，并重跑[图节点回归](../../../test/compact_graph_store_test.dart)。索引继续沿用可重建的 format 3，源库无需迁移。[实现](../../../lib/data/compact_graph_store.dart)

先用外部 VM Service 控制独立 JIT 进程。每轮在单次图搜索前回收并重置分配计数。五轮中，只延迟邻接解包时，短字符串分配由 3.36–8.02 MiB 降到 1.41–2.64 MiB，固定长度列表由 3.90–9.71 MiB 降到 2.52–4.56 MiB。字节缓冲仍是主要分配项。临时 AOT 对照中，只延迟解包的峰值约 95 MiB，基线约 98 MiB。随后将两项改动一起编译，并与基线交替测量。

## 主机结果

Apple M4、macOS 26.5.1、Dart 3.13.7 ARM64 AOT、SQLite 3.51.0。每组每场景执行 20 次首屏查询，P95 取第 19 个排序值。查询、穷举、源库校验分别在不同进程运行。峰值 RSS 读自查询进程的 `ProcessInfo.maxRss`，截至最后一次查询完成。

| 顺序 | 负载 | 查询进程峰值 RSS | HNSW 首屏 P95 |
| --- | --- | ---: | ---: |
| 1 基线 | 仅 HNSW | 97.39 MiB | 52.41 ms |
| 2 优化 | 仅 HNSW | 79.06 MiB | 45.73 ms |
| 3 优化 | 仅 HNSW | 79.19 MiB | 47.51 ms |
| 4 基线 | 仅 HNSW | 97.66 MiB | 53.35 ms |
| 5 基线 | 日期与 HNSW 混合 | 91.91 MiB | 53.85 ms |
| 6 优化 | 日期与 HNSW 混合 | 90.06 MiB | 46.98 ms |

最终版本两组对照的 HNSW 首屏 P95 下降约 11%–13%，峰值下降约 19%。构造器写法通过静态检查前的第一轮对照也录入回执，优化版峰值为 61.47–79.06 MiB，显示独立进程的峰值读数仍会波动。混合负载中，整库日期 P95 仍约 1 秒。所有数字均来自主机合成夹具。

六次运行中，各场景的 Top-10 顺序、返回总数、召回、读取记录数和距离计算次数逐次一致。仅 HNSW 的首屏 Recall@10 为 10/10，距离计算 4,096 次。另用八组向量查询从相同侧库各取 128 个候选，共 1,024 个有序键和 Float64 得分位模式摘要逐组相同。源库每次测量前后的 SHA-256 都是 `06516564436ac9b9b22307083148ce8bca1506e48d54aabdffbf4c3cd2224a47`。[逐次样本、代码摘要及正确性回执](comparison.json)

## 平台检查

`bash tool/check.sh` 通过。Python 75 项通过，Flutter 主套件 611 项通过、1 项跳过，静态分析无问题。独立堆保留测试通过，完成查询的 48 个结果中保留 0 个。

`python3 tool/run_android_model_tests.py --device emulator-5554 --target search` 在 API 36 ARM64 模拟器的隔离包通过 22 项检查。覆盖扩容写回、坏邻接拒绝后的语句复用、关闭连接后的失败、向量位模式、真实离线 BGE 持久化检索与损坏重建。离线 BGE 集成用例的 HTTP 调用尝试为 0。runner 确认正式包安装状态一致。ARM64 调试测试 APK 的 SHA-256 为 `13fe845dd135e3750411a77c3f38cd790adab1ea221641366a19914b1066efe7`。

本机仅连接 Android 模拟器，`xcrun` 无法找到 `iphoneos` SDK。双端真机性能、功耗及自然笔记查找质量仍待验收。

混合负载中的整库日期查询随后单独按阶段计时，并复核了精确评分的优化。[Float32 幅值扫描复核](../2026-11-29-date-search-latency/README.md#float32-幅值扫描复核)

## 复现

用报告中的代码摘要确认基线及优化版，分别编译相同探针。用同一预建夹具按基线、优化、优化、基线顺序运行。

```sh
dart compile exe docs/validation/2026-11-29-date-range-search/date_probe.dart -o /path/to/date-probe
dart compile exe docs/validation/2026-11-29-hnsw-allocations/fingerprint.dart -o /path/to/fingerprint
/path/to/date-probe measure-isolated /path/to/synthetic-fixture ann
/path/to/date-probe measure-isolated /path/to/synthetic-fixture mixed
/path/to/fingerprint /path/to/synthetic-fixture
```

`fingerprint` 以只读模式打开搜索侧库，分别对八个固定查询输出有序键、Float64 大端原始得分编码的 SHA-256、候选数和距离计算次数。用 `cmp` 比较两份回执。
