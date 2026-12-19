# 日期查找内存分阶段复核

上一轮十万条基准在查询进程内计算源库 SHA-256、穷举标准结果、跑分页，最后再哈希约 480 MiB 的源库。全进程峰值同时包含这些阶段。复核在同一已建图夹具上复跑原有顺序，用 Dart 的 `ProcessInfo.maxRss` 记录高水位，并用 macOS `/usr/bin/time -l` 复核进程退出时的峰值。[上一轮测量](../2026-11-29-date-search-latency/README.md)

| 原流程复跑 | 穷举结束的峰值 RSS | 查询结束的峰值 RSS | 查询后校验结束的峰值 RSS |
| ---: | ---: | ---: | ---: |
| 1 | 40.09 MiB | 99.64 MiB | 138.41 MiB |
| 2 | 39.88 MiB | 99.95 MiB | 138.61 MiB |
| 3 | 39.88 MiB | 103.94 MiB | 196.11 MiB |

三轮都在最后一次源库哈希期间刷新峰值，第三轮复现了上一轮约 194 MiB 的量级。这里记录的是高水位发生的阶段，包含此前仍驻留的内存。新口径把哈希和穷举移出查询进程，使查询峰值可以独立复跑。

## 进程边界

- 控制进程确认合成夹具已关闭并完成 WAL checkpoint，在子进程执行前后计算源库 SHA-256。摘要或记录数变化立即报错。隔离模式要求完整的预建图索引，并拒绝符号链接指向的临时排名目录。
- 独立穷举进程按源向量计算各场景的 Top-10，退出后再启动查询进程。查询进程只收到合成记录 ID 集合。
- 查询进程跑真实 SQLite 分页首屏，保留 10 ms 定时采样，并在进程内记录准备索引、查询完成和关闭后的原生高水位。每个场景采 20 次，P95 取第 19 个排序值。分别执行日期与 HNSW 混合、仅日期和仅 HNSW 三种负载。[基准探针](../2026-11-29-date-range-search/date_probe.dart)

## 隔离复跑结果

Apple M4、macOS 26.5.1、Dart 3.13.7 ARM64 AOT、SQLite 3.51.0。每组新建查询进程复跑两次，第二次交换负载运行顺序，继续复用同一十万条、512 维夹具。

| 查询负载 | 查询完成时原生峰值 RSS | 查询期间定时采样最高值 | 对应首屏 P95 |
| --- | ---: | ---: | ---: |
| 仅日期 | 63.53–64.08 MiB | 63.50–64.05 MiB | 整库日期 994–1,008 ms |
| 仅 HNSW | 97.62 MiB | 25.17–25.61 MiB | 53–54 ms |
| 日期与 HNSW 混合 | 96.02–96.09 MiB | 95.33–95.47 MiB | 整库日期约 994 ms，HNSW 约 54 ms |

仅 HNSW 的定时采样只读到约 25 MiB，而查询进程原生高水位约 98 MiB。同步遍历期间，同一 isolate 上的定时器无法采到内存变化。另用加入阶段读数的临时 AOT 副本复跑，首个查询在进入 HNSW 前为 25.94 MiB，遍历结束为 48.12 MiB，回读候选记录后为 53.44 MiB。第八个查询在遍历内达到 97.34 MiB，回读阶段未再刷新峰值。该次复核把主要增长定位到图遍历，尚未区分具体分配来源。[逐次首屏与分阶段回执](comparison.json)

六次隔离运行及同进程对照的 Top-10 顺序、返回总数、召回和距离计算次数与上一轮一致，源库 SHA-256 一致。重新穷举核对 2,348 个入榜项，排序与 Float64 得分摘要复现。千条夹具通过 AOT 和 JIT 隔离运行，非夹具目录、非空 WAL、缺失或未建完的索引及符号链接排名目录均触发拒绝。主机门禁 `bash tool/check.sh` 通过，Python 75 项、Flutter 609 项通过，另有 1 项跳过，静态分析无问题。目标设备的实际内存与功耗仍待验收。

后续复核用分配采样和拆分对照验证了邻接键解包与 SQLite 结果集构造的成本，并在同一夹具上复测了优化后的峰值、首屏、候选顺序和得分位模式。[HNSW 读取优化](../2026-11-29-hnsw-allocations/README.md)

## 复现

```sh
dart compile exe docs/validation/2026-11-29-date-range-search/date_probe.dart -o /path/to/date-probe
/path/to/date-probe prepare 100000
/path/to/date-probe measure-isolated /path/printed/by/prepare mixed
/path/to/date-probe measure-isolated /path/printed/by/prepare dated
/path/to/date-probe measure-isolated /path/printed/by/prepare ann
/path/to/date-probe measure /path/printed/by/prepare
```

隔离模式中，使用 JSON 的 `phaseMemory.afterQueries.peakRssBytes` 读取查询进程高水位。原 `measure` 的 `afterSourceHash` 仍保留同进程校验。查询 P95 只计分页首屏调用。
