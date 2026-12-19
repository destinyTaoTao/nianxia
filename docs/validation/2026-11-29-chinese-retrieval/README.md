# 中文人工标注检索基线

[后续混合排序留出集实验](../2026-11-29-chinese-ranking/README.md)

用 NoMIRACL 中文测试集的独立人工标注验证念匣当前 `Notebook.searchPage`。固定源的 920 条有相关段落查询中，43 条缺少被标注的段落正文，采样前排除。剩余 877 条有答案查询和 1,375 条候选全不相关查询分别按查询 ID 字典序排序。对长度为 `n` 的列表按 `floor((2 × i + 1) × n / (2 × count))` 取中点，分别取 36 条和 24 条，合计 600 个已判断的查询／段落对，涉及 597 个唯一段落。[语料来源、许可和源文件摘要](../chinese-retrieval-baseline-sources.md) · [NoMIRACL 论文](https://aclanthology.org/2024.findings-emnlp.730/)

主机为 Apple M4、macOS 26.5.1，BGE 为念匣锁定的 `bge-small-zh-v1.5` INT8，ONNX Runtime 1.15.1。段落以标题和原正文组成记录，沿用实际 BGE 文档嵌入和应用索引，两个资料库复用 597 次文档推理的输出。关键词和 BGE 都走应用分页入口，返回前三条，记录 `knownTotal` 判定是否为空。标准关键词行为是整段查询的归一化字面匹配。两轮独立下载得到相同的清单和逐条排名，模型文件通过实际 `ModelStore` 校验，Dart 探针均观测到 0 次 HTTP 客户端创建尝试。[模型清单](../../../assets/models.json) · [生产检索入口](../../../lib/app/record_search.dart) · [逐条结果与运行回执](host-comparison.json)

## 质量结果

| 场景 | 关键词 | BGE |
| --- | ---: | ---: |
| 已标注候选池，Top-1 命中 | 0/36 | 13/36 |
| 已标注候选池，Top-3 命中 | 0/36 | **22/36（61.1%）** |
| 24 个全不相关候选池中返回了结果的查询 | 0/24 | **21/24（87.5%）** |
| 597 条段落混合资料库，Top-3 已知命中 | 0/36 | **21/36（58.3%）** |

精确候选池按合成记录日期隔离，每次只在人工标过的十条候选中查找。混合库每个段落只放一份，使用无日期限制的普通查找，涉及近似语义候选。混合库只有一条查询的前三项出现未标注段落，即使这条查找补标后命中，混合库也最多达到 22/36。误返回率只在人工确认各候选均不相关的池里计算。两套结果均低于 T14 的 Top-3 ≥90% 目标，适用范围是独立标注的公开维基百科候选及混合库。念匣真实笔记、相互矛盾内容与用户自然查找仍需独立样本，BGE 的训练样本重叠也未能核实。[T14 验收矩阵](../2026-11-26-t14-automatic/acceptance-matrix.md) · [语料边界](../chinese-retrieval-baseline-sources.md)

两轮 P95 均包含查询嵌入、索引及实际页面读取。BGE 在候选池为 8.85–9.51 ms，混合库约 11.3 ms。主机测试进程采样峰值为 351.6–356.8 MiB，包含 Flutter 测试宿主、两次建库和模型运行。

## 相似度门槛诊断

复跑保留实际查询向量及文档向量。按产品 Float32 存储、重新归一化和余弦计算重建候选分数，逐条核对 0.60 门槛下的命中数与 Top-3 顺序。以下为同一批已标注候选上的离线对照，排序保持不变，只改变最低相似度。审计文件含完整网格和 600 对分数。

| 最低相似度 | 36 条有答案查询的 Top-3 命中 | 24 条全不相关查询中返回空 |
| --- | ---: | ---: |
| 取消门槛 | 23 | 0 |
| 0.60 当前产品门槛 | 22 | 3 |
| 0.70 | 7 | 13 |
| 0.75 | 3 | 21 |
| 0.80 | 0 | 24 |

现有排序在不截断时最多覆盖 23 条查询，门槛能改变结果是否出现，无法把排名靠后的答案提到前三。门槛越高，过滤不相关候选的同时也会过滤相关候选。此次保留现有产品行为，以这组结果记录待改进的排序与拒绝返回问题。

## 复现

```sh
python3 tool/benchmark_chinese_retrieval.py stage /path/to/new-corpus
export DYLD_LIBRARY_PATH=/path/to/onnx-library-directory
flutter test --no-pub --reporter expanded \
  --dart-define=NIANXIA_RETRIEVAL_CORPUS=/path/to/new-corpus \
  --dart-define=NIANXIA_BGE_FIXTURE=/path/to/pinned-model-root \
  --dart-define=NIANXIA_BGE_DYLIB=/path/to/libonnxruntime.1.15.1.dylib \
  docs/validation/2026-11-29-chinese-retrieval/retrieval_probe_test.dart
python3 tool/benchmark_chinese_retrieval.py score /path/to/new-corpus /path/to/report.json
bash tool/check.sh
```

完整主机门禁退出码为 0。Python 69 项、Flutter 604 项通过，另有 1 项 Flutter 跳过。静态分析通过，堆回收专项观测到 0/48 个历史搜索结果留存。

资料、查询全文和本地测试库均使用临时目录。归档报告保存源摘要、查询 ID、返回段落 ID 及其标签、排序诊断和时间。取样／评分脚本 SHA-256 为 `9ae66c0db4b651d454ca37bff4cde654a2f9afb26627913506da67768d6acc54`，Flutter 探针 SHA-256 为 `cb669fe34faf3fa1b1ab0b7d72f387c7e18bc39ab15fc72158efca46b4d9b3d6`。
