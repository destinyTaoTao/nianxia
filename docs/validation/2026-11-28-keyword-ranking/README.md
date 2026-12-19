# 关键词分页的候选投影与验收

已就绪的索引用 SQLite 在每批最多 64 条候选内判断规范化正文是否含查询词，只向 Dart 返回命中标志与游标字段。纯关键词分页随后向原库读取 ID、正文、创建时刻和记录时的时区偏移。候选逐条以原文与记录日复核，通过后按分数、微秒时间及 ID 排名。页面仍从原库取所选条目的摘录。语义查询继续由原向量参与评分。

新增 SQL 跟踪回归在原库有嵌入和转写的情况下执行首屏与续页，确认不读取嵌入或转写。测试刻意让结构合法的索引推荐两个错误候选，分别覆盖正文与日期复核。另核对全角匹配、记录时区跨日、微秒和同分排序、emoji、字符串内 NUL 及原文偏移。SQL 跟踪断言在变更前因读取嵌入表失败，变更后通过。[回归用例](../../../test/search_projection_test.dart)

## Android Release 验收

使用同一台独立的 API 36 ARM64 AVD 和相同的公开模型夹具，运行 `performance`、`search-paging`、`offline-end-to-end`。每份成功回执都与设备上实际安装的独立测试 APK SHA-256 核对，正式包在回执中均记录为前后不存在。[模型与隔离配置](../2026-11-28-android-offline/README.md)

- 分页用例返回全部 10,001 条记录，共 251 页，无重复。末页原文摘录核对通过，编辑后旧游标失效。观测首屏 110 ms、完整分页 303 ms，最大页面 23,968 字节。[分页回执](paging-release.json)
- 断网用例观察到无默认网络，恢复阶段复原网络设置；独立记录确认默认网络重新接通。语音样本本地转写 849 ms，关键词路径无结果，BGE 命中原记录，无关问题没有命中。延迟写回保留编辑和删除后的状态。音频使用合成夹具，宿主音频输出关闭。[断网回执](offline-release.json)

## 对照与复盘

[后续大库临时排名对照与复验](../2026-11-28-rank-scratch/README.md)

性能用例以一条真实 BGE 向量填充 10,000 条合成资料。每轮新建合成资料目录并重新准备索引，执行 20 次全命中关键词首屏请求，每页 40 条。语义首屏另测一次。此用例保持系统默认网络，应用内记录的 Dart HTTP 尝试为 0。模拟器负载和各轮 RSS 采样时机都可能影响观测。

| 改动阶段 | 关键词首屏 P95 | 语义首屏单次 | 索引准备 | 采样峰值 RSS |
| --- | ---: | ---: | ---: | ---: |
| 本轮基线 | 377 ms | 76 ms | 22.87 s | 244.1 MiB |
| 仅原库字段投影 | 362 ms | 63 ms | 23.92 s | 250.7 MiB |
| 再加侧库命中标志投影 | 274 ms | 52 ms | 24.36 s | 251.5 MiB |
| 最终版本复跑 | 263 ms | 64 ms | 24.61 s | 250.4 MiB |

最终两轮首屏 P95 较本轮基线低 27%–30%，进程采样峰值 RSS 高约 6–7 MiB。源数据库及音频文件体积各轮均为 169,154,584 字节，派生及临时文件约 83.6 MiB。此前相同设备和用例的历史基线观测为 328 ms，因而本轮百分比仅用于本轮对照。重复同一个模型向量只用于制造负载。[历次回执、安装包核对与折叠采样](comparison.json) · [此前断网与性能基线](../2026-11-28-android-offline/performance-release.json)

尝试过用正则判断是否需要全半角折叠，再调用 `String.toLowerCase()`。主机 Dart 3.13.7 AOT 使用同一 10,000 条正文夹具及查询词 `marker`，对 `keywordOffset` 试跑 5 轮、采样 20 轮。折叠与匹配 P95 从 93 ms 增至 156 ms，隔离 APK 的全链路 P95 也升至 449 ms，已撤回。保留候选标志投影和原库字段投影，候选的批大小和相邻批次之间的取消检查均保留。每个新查询仍需计算精确总数并为全量命中写入临时排名，属于全匹配首屏仍随资料规模增长的路径。

```sh
python3 tool/run_isolated_validation.py --platform android --device emulator-5558 \
  --target acceptance --case performance --mode release --evidence /path/to/performance.json
python3 tool/run_isolated_validation.py --platform android --device emulator-5558 \
  --target acceptance --case search-paging --mode release --evidence /path/to/paging.json
python3 tool/run_isolated_validation.py --platform android --device emulator-5558 \
  --target acceptance --case offline-end-to-end --mode release --evidence /path/to/offline.json
bash tool/check.sh
dart run tool/benchmark_search_paging.dart --records 100000 --output /path/to/host-100k.json
```

主机门禁通过，Python 63 项、Flutter 595 项通过，Flutter 另有 1 项跳过。静态分析通过，堆回收专项观测到 0/48 个历史结果留存。

主机压力测试将 100,000 条全命中合成资料分 2,500 页读完，无遗漏或重复，前后原库 SHA-256 一致。主机 Dart JIT 单轮首屏 1.022 秒，完整遍历 2.165 秒，最大页面 27,868 字节。这组数据说明在全匹配和精确总数约束下，10 万条资料的首屏仍有约一秒开销。[主机压力测试回执](host-100k.json)

以上结果来自主机及模拟器。双端真机的自然中文语音、检索质量、功耗与录音生命周期分别跟进。当前主机无法定位 `iphoneos` SDK，ADB 仅识别模拟器。[T14 验收矩阵](../2026-11-26-t14-automatic/acceptance-matrix.md)

工作树基线为 `1ea0cfc873c26d7c1e2ebbc50857978a2897e73f`。`git diff -- lib/data/record_search_store.dart lib/data/search_index.dart test/search_projection_test.dart` 的 SHA-256 为 `472e90e77f6d80d090c286f7ce2db24c2ffbf92c8896e469f87c4cad77dfacb8`。验收后关闭专用 AVD。

## 排版连字符和空格

原查找已经折叠全半角和大小写。`KB-512 3 000` 原先匹配不到复制进记录的 `ＫＢ‑５１２ ３ ０００`。新规则将连字符 U+2010/U+2011 折叠为 ASCII `-`，将 U+00A0、U+2007、U+202F 折叠为 ASCII 空格。数学负号和用于表示范围的 U+2013 短横线仍按其原字符匹配。词项索引、候选原文核对及原库回退使用同一规则，结果摘录仍直接取记录原文。

检索缓存 v4 复用 v3 布局。v3 升级只在折叠正文有变化时更新已有记录的词项。回归使用原编码的 v3 正文和词项，并注入词项事务失败，检查旧正文和词项完整回滚，完成标记仍为空。失败后原库立即可查，重开后恢复索引查询。原始记录、嵌入、图节点、向量块及向量 key 与升级前一致。 [升级契约](../../data-storage.md)

负数缓存版本的隔离回归复现了旧代码把未知缓存当成可写索引的问题。版本检查现在拒绝负数以及超出支持范围的格式。测试核对 v−1、v2 未知布局、v5 和 v999 四类文件，均可经原库继续查找，并逐字节核对原缓存文件。[兼容性回归](../../../test/search_index_recovery_test.dart)

Android API 36 ARM64 隔离 Release 在 10,001 条资料上通过 251 页遍历、编号命中、原文摘录、语义摘录和缓存故障恢复。设备观测首屏 81 毫秒，完整遍历 258 毫秒。手记真实 BGE 探针逐字节复现原回执。[设备回执与主机样本](keyword-separators.json)

主机 Apple M4 上用 `dart compile exe` 编译前后两个版本，交替执行相同全命中合成工作负载。一万条每版三次，十万条每版两次。各规模的前后源库 SHA-256 一致，每轮分页均完整。表中为样本中位数。

| 资料条数 | 建索引前 → 后 | 首屏前 → 后 | 完整遍历前 → 后 |
| --- | ---: | ---: | ---: |
| 10,000 | 1,633 → 1,630 ms | 63 → 63 ms | 191 → 191 ms |
| 100,000 | 23,681 → 24,457 ms | 830 → 993 ms | 2,114 → 2,280 ms |

十万条首屏两次对照分别为 1,008 → 1,002 ms 和 651 → 983 ms，样本间波动明显。另将十万条相同正文的字符折叠和子串查找单独交替测量，每个实现预热一次后采样 16 次，旧版与新版中位数为 125.38 和 127.20 ms。该探针未覆盖 SQL、分页排名或手机存储，十万条首屏的长期性能差异仍待更多样本确认。

查找与恢复专项 28 项通过。`bash tool/check.sh` 通过 76 项 Python、639 项 Flutter 测试及静态分析，另有 1 项 Flutter 测试跳过。堆回收专项保留 0/48 个历史搜索结果。
