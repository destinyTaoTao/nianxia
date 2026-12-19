# 手记语义找回质量基线

用固定的 46 条自编中文手记和 56 个查询，评测实际的 `Notebook.searchPage`。34 个有答案查询要求在前三返回标注记录。6 个冲突查询要求在前三同时看到新旧两条原文。10 个近主题无答案查询能找到同主题的手记，手记缺少所问事实。另有 6 个库中没有相应主题的查询。语料涵盖产品决策、开发、差旅和生活记录，查询逐条人工可复核，由本次评估编写，适合作为回归夹具。[手记、查询与标注](corpus.json)

## 实际查找结果

| 场景 | 合格查询 |
| --- | ---: |
| 有答案，Top-3 命中 | 17/34 |
| 近主题但缺事实，返回空 | 7/10 |
| 库中没有相应主题，返回空 | 6/6 |
| 冲突，前 3 同时返回两条原文 | 6/6 |

全部手记在同一资料库内。每个查询用实际的锁定 BGE INT8 模型生成一次向量，给无日期的普通 HNSW 与包含全库的日期精确查找使用。两入口在 56 个查询的前三和返回总数均一致。探针另从真实文档向量重建 Float32 落盘和 Float64 余弦，核对 0.60 门槛、总数和顺序，并逐条检查返回摘要确实来自原文。两次独立运行的回执字节一致，探针内 Dart HTTP 客户端创建尝试为 0。[逐条回执](receipt.json)

## 漏找与误返回

纯余弦穷举排序取消门槛后，34 个有答案查询可命中 33 个。当前漏找的 17 个查询全部返回空，其中 16 个的标注记录已经在无门槛前三。支付回调去重的目标相似度约 0.534。询问未来格式索引的前后方案时，删除重建与保留原文件的两条记录分别约为 0.743 和 0.678，均进入前三。问牙科电话时，只有预约时间的手记得分约 0.677。

| 最低余弦 | 有答案命中 | 近主题缺事实返回空 | 无相应主题返回空 | 兼顾两条冲突原文 |
| ---: | ---: | ---: | ---: | ---: |
| 0.60 当前默认 | 17/34 | 7/10 | 6/6 | 6/6 |
| 0.55 | 26/34 | 6/10 | 6/6 | 6/6 |
| 0.52 | 29/34 | 5/10 | 6/6 | 6/6 |
| 0.50 | 31/34 | 3/10 | 6/6 | 6/6 |
| 取消门槛 | 33/34 | 0/10 | 0/6 | 6/6 |

离线扫描里，0.50 能恢复 14 个答案，同时多返回 4 个只沾主题、缺事实的结果。保留当前结果、只在空时补余弦最高的一条，理论上可将该夹具的有答案命中提到 32/34，同时让 16 个无答案查询全部出现结果。任何基于余弦和分差的补首条条件只能取这个策略的子集。

复用同一模型和运行库生成的三批公开人工标注候选池回执，重算补首条的有答案命中分别仍为 40/60、49/60、43/60。两批公开测试池的全不相关返回空分别从 2/40、3/40 降至 0/40。公开候选池的错误还需关注候选间排序。0.50 与补首条均为离线对照。[阈值全表与公共数据对照](comparison.json) · [公开混合排序](../2026-11-29-chinese-ranking/README.md) · [公开交叉编码器](../2026-11-29-chinese-cross-encoder/README.md)

这次是自编手记的主机回归。两条冲突查询经独立复核调整了措辞，使问题明确索要前后两版。T14 的独立人工标注、自然口述样本以及双端真机体验仍需实测。[T14 验收矩阵](../2026-11-26-t14-automatic/acceptance-matrix.md)

`bash tool/check.sh` 通过，Python 75 项、Flutter 612 项通过，另有 1 项跳过。静态分析无问题。

## 复现

使用项目锁定的本地 BGE 文件和 macOS ARM64 的 ONNX Runtime 1.15.1。两个公开实验目录按各自报告生成，包含 `manifest.json` 和真实 BGE 的 `local-retrieval.json`。

```sh
export DYLD_LIBRARY_PATH=/path/to/onnx-library-directory
flutter test --no-pub --reporter expanded \
  --dart-define=NIANXIA_BGE_FIXTURE=/path/to/pinned-model-root \
  --dart-define=NIANXIA_BGE_DYLIB=/path/to/libonnxruntime.1.15.1.dylib \
  --dart-define=NIANXIA_NOTEBOOK_PROBE_OUT=/path/to/new-receipt.json \
  docs/validation/2026-11-29-notebook-retrieval/notebook_probe_test.dart
python3 docs/validation/2026-11-29-notebook-retrieval/compare.py \
  /path/to/new-receipt.json /path/to/ranking/dev /path/to/ranking/test \
  /path/to/cross-encoder/test
```

## 查询编码和空结果阈值

用当前 `Notebook.searchPage` 复跑 56 条手记查询，普通 HNSW、日期精确和主动相近查找的结果与既有回执逐字节一致。17 条默认漏找都返回空，其中 16 条的正确记录已在取消门槛后的前三。探针另外用同一锁定 BGE 对查询去掉检索前缀，保留原有文档向量，核对实际日期查询与穷举余弦的结果相同。模型发布者建议按任务评估是否使用查询前缀，并根据数据分布选取过滤门槛。 [BGE 模型卡](https://huggingface.co/BAAI/bge-small-zh-v1.5) · [测量回执](query-form-comparison.json)

| 手记夹具，门槛 0.60 | 有答案 Top-3 | 近主题缺事实返回空 | 不相关返回空 | 冲突双记录进前三 |
| --- | ---: | ---: | ---: | ---: |
| 当前带前缀 | 17/34 | 7/10 | 6/6 | 6/6 |
| 去掉前缀 | 25/34 | 6/10 | 6/6 | 6/6 |
| 取两种相似度的均值 | 23/34 | 6/10 | 6/6 | 6/6 |
| 逐候选取较低分 | 17/34 | 7/10 | 6/6 | 6/6 |
| 逐候选取较高分 | 25/34 | 6/10 | 6/6 | 6/6 |

第二个实验只补标准查找的空结果。在手记夹具上比较五种排序、0.45 至 0.85 的相似度门槛，以及五个首条与次条的分差。保证原本返回空的无答案查询继续为空、两条冲突原文继续进前三。在这个网格中，去掉前缀并设门槛 0.63 多找回 4 条。该门槛按自编手记选定，随后按原参数用于三批公开候选池，查询和段落 ID 均无交集。

| 公开候选池 | 默认有答案 Top-3 | 默认全程去掉前缀，0.60 | 只补空结果，0.63 | 只补空结果前后，无答案返回空 |
| --- | ---: | ---: | ---: | ---: |
| 混合排序开发集 | 40/60 | 45/60 | 40/60 | 0/40 → 0/40 |
| 混合排序留出集 | 49/60 | 48/60 | 49/60 | 2/40 → 0/40 |
| 交叉编码器留出集 | 43/60 | 41/60 | 43/60 | 3/40 → 3/40 |

两种查询编码及分差尚未解决独立留出集内的漏找。空态补救在公开池多返回 2 条人工判定无答案的候选，默认查找继续使用现有门槛，用户可主动扩大到相近手记。手记夹具用于定位故障，公开候选池用于验证迁移，双端真机和真实手记的独立标注仍待验收。

按上方探针命令额外传入 `--dart-define=NIANXIA_NOTEBOOK_QUERY_FORMS=true`，再给 `compare.py` 增加 `--query-forms`。两次完整查询编码探针的回执逐字节一致，Dart HTTP 客户端创建尝试为 0。

本轮 `bash tool/check.sh` 通过 76 项 Python 和 621 项 Flutter 测试，另有 1 项 Flutter 测试跳过。静态分析通过，搜索结果堆保留为 0/48。

## 按句向量

用相同的 BGE INT8 模型，把候选原文按句号、问号、叹号、分号和换行切开，剔除短于 8 个 Unicode 字符、重复或与整条记录相同的片段。将句子和查询的余弦取最大值，再与整条向量分数比较。先在公开开发集冻结空结果补救规则，再对独立公开留出集和手记夹具各执行一次。两批公开语料的查询和段落 ID 均无交集。探针只使用本地模型，三次运行均未创建 Dart HTTP 客户端。[分数摘要、模型摘要及冻结回执](segment-comparison.json)

| 有答案 Top-3 | 实际产品 | 整条向量取消门槛 | 整条与各句取最高分，取消门槛 | 冻结空结果补救 |
| --- | ---: | ---: | ---: | ---: |
| 公开开发集 | 40/60 | 42/60 | 43/60 | 41/60 |
| 公开留出集 | 49/60 | 50/60 | 44/60 | 49/60 |
| 自编手记 | 17/34 | 33/34 | 33/34 | 17/34 |

冻结规则只在产品返回空时处理整条向量排名最前的 6 条候选。若句子分更高，取整条分与句子分的均值，要求调整后的分数不低于 0.62。开发集所有全不相关查询在现有产品中已有结果，因此开发集的空态约束无法验证保留空态的能力。公开留出集仍有 2/40 个全不相关查询返回空。手记夹具仍有 7/10 个近主题缺事实查询返回空，6/6 个冲突查询仍同时返回两条原文。手记中只有 23/46 条产生了额外向量，每条产生 2 个。结论限于这次分句规则、模型与语料，未覆盖长口述手记。

公开留出集的 997 个段落产生了 3,940 个额外向量。按 512 维 Float32 计算，向量裸数据约 7.70 MiB，索引和元数据需另外计算。复用模型会话时，3,870 个唯一片段的额外推理共约 33.93 秒，单片段主机 P95 为 18.42 毫秒。这是额外文档嵌入成本。候选池是固定的离线重排，端到端索引、真机时延及耗电需要单独实测。最高片段分降低了独立留出集排序质量，冻结补救在两个评估集均无新增命中，产品继续使用整条记录向量。

复现时先按前述命令生成带 `NIANXIA_NOTEBOOK_QUERY_FORMS=true` 的手记基线回执。用同一锁定模型和动态库生成公开开发集片段分数并冻结规则。

```sh
probe=docs/validation/2026-11-29-notebook-retrieval
flutter test --no-pub --reporter expanded \
  --dart-define=NIANXIA_BGE_FIXTURE=/path/to/pinned-model-root \
  --dart-define=NIANXIA_BGE_DYLIB=/path/to/libonnxruntime.1.15.1.dylib \
  --dart-define=NIANXIA_SEGMENT_INPUT=/path/to/ranking/dev/manifest.json \
  --dart-define=NIANXIA_SEGMENT_PROBE_OUT=/path/to/new-dev-segments.json \
  "$probe/segment_probe_test.dart"
python3 "$probe/compare_segments.py" freeze \
  /path/to/ranking/dev/manifest.json /path/to/ranking/dev/local-retrieval.json \
  /path/to/new-dev-segments.json /path/to/new-frozen-selection.json
```

对留出集 `manifest.json` 和手记 `corpus.json` 各重跑探针，再用 `compare_segments.py evaluate` 分别传入对应语料、基线回执、片段回执和同一冻结规则。

## 问句提炼与手记留出集

用同一个锁定 BGE 对照原问句、去除疑问词的陈述式、疑问词前的主题。冻结规则只在标准结果为空时使用提炼后的分数。开发集先要求保留已经为空的无答案查询，再比较新增命中。满足这项约束的规则都没有找回新答案，最终按约定取较高门槛 0.67。另以开发集找回最多的 0.55 观察代价。公开两批中只有 41/100、40/100 条陈述式确实删掉了疑问词，其余主要清理首尾。 [冻结规则及逐组回执](question-form-holdout-comparison.json)

两批公开候选池的查询和段落无交集，但其中 120 条有答案查询的默认结果都非空，因而只能用 5 个默认空的无答案案例验证空态补救。另写并复核了 36 条手记和 44 个查询，先冻结标签再推理。新语料有 8 条有答案查询默认返回空，6 条能应用陈述式。标准全库查找与包含全库的日期精确查找在 44 条查询上返回相同的前三和总数，探针逐条验证摘录来自原文。重复运行的标准结果回执一致。 [留出语料与标签](notebook-holdout.json) · [逐条产品回执](notebook-holdout-receipt.json)

| 语料 | 标准 Top-3 | 冻结 0.67 后 | 较宽 0.55 后 | 较宽规则新增误返回 |
| --- | ---: | ---: | ---: | ---: |
| 自编手记开发集 | 17/34 | 17/34 | 22/34 | 2 |
| 自编手记留出集 | 16/24 | 16/24 | 21/24 | 2 |
| 混合排序留出池 | 49/60 | 49/60 | 49/60 | 2 |
| 交叉编码器留出池 | 43/60 | 43/60 | 43/60 | 2 |

对所有查询直接替换问句也没有净增益。新手记留出集中，使用陈述式让一条原本同时找到两版原文的问题只找到一版。主机热态额外嵌入的 P95 约 6–8 毫秒。标准查找继续使用原问句。留出集同时发现两条前后版本查询各只返回一份原文，主动扩大后两份均进入前三，见[已有结果时的主动扩大](../2026-11-29-related-search/README.md#从已有结果主动扩大)。真实手记的独立人工标注、自然口述和双端真机仍待 T14 验收。

复跑问句探针使用与前述相同的模型和运行库，传入 `NIANXIA_QUESTION_INPUT` 和 `NIANXIA_QUESTION_OUTPUT`。产品基线探针接收 `NIANXIA_NOTEBOOK_PROBE_INPUT`，并支持 `NIANXIA_VALIDATE_RELATED_FOR_ALL=true` 对所有问题同时取相近手记结果。

```sh
flutter test --no-pub \
  --dart-define=NIANXIA_BGE_FIXTURE=/path/to/pinned-model-root \
  --dart-define=NIANXIA_BGE_DYLIB=/path/to/libonnxruntime.1.15.1.dylib \
  --dart-define=NIANXIA_QUESTION_INPUT=/path/to/corpus-or-manifest.json \
  --dart-define=NIANXIA_QUESTION_OUTPUT=/path/to/probe.json \
  docs/validation/2026-11-29-notebook-retrieval/question_probe_test.dart
python3 docs/validation/2026-11-29-notebook-retrieval/compare_question_forms.py \
  freeze /path/to/development-corpus.json /path/to/dev-baseline.json \
  /path/to/dev-probe.json /path/to/frozen.json
python3 docs/validation/2026-11-29-notebook-retrieval/compare_question_forms.py \
  evaluate /path/to/holdout-corpus.json /path/to/holdout-baseline.json \
  /path/to/holdout-probe.json /path/to/holdout-evaluation.json --frozen /path/to/frozen.json
```
