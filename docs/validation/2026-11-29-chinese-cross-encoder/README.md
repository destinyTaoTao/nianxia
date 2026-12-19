# 中文交叉编码器留出集验证

量化 BGE 交叉编码器在中文留出候选池将 Top-3 从 **43/60 提升到 52/60（86.7%）**。只精排 BGE 前六时，命中 **50/60（83.3%）**，分词加推理的主机 P95 为 **2.92 秒**。本轮保留公开基准和可复跑脚本，维持现有端侧排序。精排的质量收益、推理成本和拒绝效果见下表。[逐条结果与运行回执](comparison.json)

## 数据与方法

- 使用固定版 NoMIRACL 中文 `dev` 与 `test`。每批各有 60 条含相关候选的查询和 40 条全部候选被标为不相关的查询。抽样排除前两轮用过的查询与段落 ID，留出集另外排除本轮开发集用过的 ID。分词和模型推理均在本机执行。[语料和标注来源](../chinese-retrieval-baseline-sources.md) · [上轮混合排序](../2026-11-29-chinese-ranking/README.md)
- 对照取自 `Notebook.searchPage` 的真实输出。精排读入查询和候选原文，比较完整人工标注池与 BGE 原始余弦排名前六。前六保留原始排序里的候选，独立于现有产品的过滤条件。同时报告取消过滤的纯 BGE 对照。
- 固定 `Xenova/bge-reranker-base` 的量化 ONNX 与分词器，下载文件合计 296,399,156 字节。使用 `tokenizers 0.22.2`，单批动态填充至该批最长文本对，最长 512 token，超长时只截断段落。探针调用 Flutter 工程既有的 ONNX Runtime 1.15.1，CPU intra-op 和 inter-op 各设为 1。[固定版本、文件摘要及许可](../chinese-cross-encoder-sources.md) · [探针](reranker_probe_test.dart)
- 在开发集对 BGE 前六的精排 logits 从 −12 到 8 逐整数比较拒绝门槛。优先最大化 Top-3 命中率和全不相关返回空比例中的较小值，再依次比较两项之和、Top-3 命中率，剩余平局取较低阈值。每个结果分别按自己的分数过滤。冻结选择和评估器摘要后才生成留出集。

开发集共 996 个唯一段落。现有产品 Top-3 为 44/60，完整池精排为 46/60，前六精排为 45/60。从人工标注倒查，BGE 前六在 53/60 条查询中保有至少一个相关段落。最终冻结的最低分为 logit 5，开发集中保留 27/60 条有答案命中，26/40 条全不相关查询返回空。这个门槛是对模型原始分数的经验取值。留出集共 998 个唯一段落。

## 留出集结果

| 方式 | Top-1 命中 / 60 | Top-3 命中 / 60 | 全不相关返回空 / 40 |
| --- | ---: | ---: | ---: |
| 现有产品分页入口 | 23 | 43 | 3 |
| BGE 原始余弦，无门槛 | 23 | 43 | 0 |
| 精排全部 10 个候选 | 33 | **52** | 0 |
| 精排 BGE 前六 | **34** | 50 | 0 |
| 精排 BGE 前六及冻结门槛 | 23 | 28 | **25** |

完整精排相对产品新增 13 条 Top-3 命中、丢失 4 条。前六精排新增 8 条、丢失 1 条。前六保有 54/60 条查询的相关候选，6 条在首阶段已经遗漏，另外 4 条在前六精排后排在前三之外。现有产品有 15 条首条误判与相关段落共享文章 ID，完整精排修正其中 5 条，前六精排修正 6 条。冻结门槛让 25 条全不相关查询返回空，同时比无门槛前六少命中 22 条有答案查询。[首条误判和逐条标签](comparison.json)

完整精排 86.7% 仍低于 T14 的 90% 找回目标。评测只在固定的人工标注候选池内排序，真实念匣笔记的全库召回、冲突记录及双端真机性能仍待验收。[T14 验收矩阵](../2026-11-26-t14-automatic/acceptance-matrix.md)

## 主机成本

测试机为 Apple M4、macOS 26.5.1，使用 ARM64 Flutter 测试进程。精排模型先用同一查询分别预热完整池和前六，随后逐条查询交替运行两种批次。表中的精排耗时逐条相加 Python 分词时间和 Dart 推理时间，再计算分位数。Dart 计时覆盖张量准备、调用 ONNX 和输出解包。现有查找入口另行计时，两组耗时来自不同进程。RSS 在运行前、建会话后和各批结束后采样，不覆盖调用中的瞬时峰值。T14 的热查找预算为双端真机、1,000 条记录、端到端 P95 ≤ 1 秒。[性能预算](../../mvp-design.md#7-验收与性能预算)

| 每条查询的精排批次 | 分词加推理 P50 | 分词加推理 P95 | 单独分词 P95 |
| --- | ---: | ---: | ---: |
| 全部 10 个候选 | 3.09 秒 | 5.74 秒 | 0.96 ms |
| BGE 前六 | 1.49 秒 | 2.92 秒 | 0.49 ms |

现有查找按查询日期限制为 10 个候选，P95 为 8.97 ms。精排进程会话构建用时 179 ms，两次预热共 7.30 秒，最高采样 RSS 为 1.29 GiB，分词器初始化在独立进程中用时 181 ms。前六将精排 P95 约减半，开销主要在模型推理。前六的单独精排耗时已高于项目的端到端热查找预算，另需下载 296.4 MB 量化权重和分词器。

## 复现

使用全新工作目录。先获取并核对[来源记录](../chinese-cross-encoder-sources.md#固定-onnx-与分词器)内的 ONNX 和分词器，准备念匣 BGE 固定权重、macOS ARM64 Flutter 工具链、项目锁定的 ONNX 动态库，以及装有 `tokenizers==0.22.2` 的独立 Python 环境。

```sh
work=$(mktemp -d)
rank_model=/path/to/reranker-model-directory
bge_fixture=/path/to/pinned-bge-fixture
onnx_lib=/path/to/libonnxruntime.1.15.1.dylib
probe_python=/path/to/tokenizers-env/bin/python
export DYLD_LIBRARY_PATH="$(dirname "$onnx_lib")"
export TOKENIZERS_PARALLELISM=false

run_probes() {
  flutter test --no-pub --reporter expanded \
    --dart-define=NIANXIA_RETRIEVAL_RANK_TRIAL=true \
    --dart-define=NIANXIA_RETRIEVAL_CORPUS="$1" \
    --dart-define=NIANXIA_BGE_FIXTURE="$bge_fixture" \
    --dart-define=NIANXIA_BGE_DYLIB="$onnx_lib" \
    docs/validation/2026-11-29-chinese-retrieval/retrieval_probe_test.dart &&
  "$probe_python" -m tool.benchmark_chinese_reranker pack "$1" "$rank_model" &&
  flutter test --no-pub --reporter expanded \
    --dart-define=NIANXIA_RERANK_CORPUS="$1" \
    --dart-define=NIANXIA_RERANK_MODEL="$rank_model/model_quantized.onnx" \
    --dart-define=NIANXIA_RERANK_DYLIB="$onnx_lib" \
    docs/validation/2026-11-29-chinese-cross-encoder/reranker_probe_test.dart
}

python3 -m tool.benchmark_chinese_reranker stage dev "$work/dev" &&
run_probes "$work/dev" &&
python3 -m tool.benchmark_chinese_reranker freeze "$work/dev" "$work/selection.json" &&
python3 -m tool.benchmark_chinese_reranker stage test "$work/test" --selection "$work/selection.json" &&
run_probes "$work/test" &&
python3 -m tool.benchmark_chinese_reranker compare "$work/test" "$work/selection.json" "$work/comparison.json"
```

本次冻结选择的 SHA-256 为 `e49dd393a8a6c3b80d155c534ef349aeb0cf65dac8c535c2c668760f9c2e30cf`。归档含模型、运行库和输入清单摘要，逐条结果保留公开查询 ID、段落 ID 与人工标签。查询与段落正文、分词张量和原始 logits 留在本地评测目录。独立重算确认各轮选入的查询 ID 和段落 ID 两两无交集，逐条标签与指标相符。同一留出推理产物复算得到字节一致的对照报告。

`bash tool/check.sh` 退出码为 0。Python 75 项、Flutter 604 项通过，另有 1 项 Flutter 跳过，静态分析无问题，搜索结果堆回收专项为 0/48。

## 六候选排序与按长度分桶

复用上面的人工标注开发集和留出集，比较带检索前缀的 BGE、无前缀 BGE、无前缀 BGE 与 BM25 融合、以及带前缀 BGE 前四加两个词项候选。每种候选来源测试三种精排权重，共 12 组。开发集选择复用缓存的完整池 logits 模拟六候选批次。按 Top-3、Top-1 的顺序选择后，固定带前缀 BGE 前六，并给精排顺序和 BGE 顺序各一半权重，模拟命中由 45/60 升至 49/60。事后用上轮开发集实际前六批次的 logits 对照，命中由 45/60 升至 46/60。过滤阈值 4 同样在开发集模拟中选定。留出集在冻结后执行真实批次推理。两批样本的查询和段落 ID 均无交集。这一轮使用同一批历史留出样本验证新增策略。

留出集有 54/60 个有答案查询在前六中保有相关段落，剩余 6 条需要首阶段提高候选覆盖。真实 CPU 对照在每条查询上保持六个候选及其有效 token 完全一致，比较整批推理与按有效长度排序后分成两批、每批三条。两种方式轮换先后顺序。原排序与融合排序共用相同整批输入的 logits 和计时。分桶后总填充 token 从 127,068 降到 93,621。计时包括张量构建、ONNX 执行与输出解包，两批分别计时后求和，使用同一锁定模型和运行库。

| 留出集策略 | 无过滤 Top-3 / 60 | 过滤后 Top-3 / 60 | 全不相关返回空 / 40 | 主机推理 P50 / P95 |
| --- | ---: | ---: | ---: | ---: |
| 原前六精排，整批 | 50 | 28 | 25 | 1.46 秒 / 2.89 秒 |
| 精排与 BGE 融合，整批 | 47 | 39 | 16 | 1.46 秒 / 2.89 秒 |
| 精排与 BGE 融合，两批 | 48 | 36 | 17 | 1.10 秒 / 1.92 秒 |

整批的 600 个分数与上轮的原始前六推理逐个相同。分桶在 100 条查询上都更快，P95 降幅为 33.6%。使用同一个原始精排规则单独复核时，分桶使 Top-3 从 50/60 降为 48/60。100 条查询中，46 条保持完全相同的前三顺序，65 条保持相同的前三集合。600 个分数全部变化，最大绝对差为 2.866，使用同一原阈值 5 时有 15 个候选跨过过滤线。批形改变需要重新评估质量和拒绝阈值。当前主机 P95 仍高于 1 秒预算，留出命中也未达到 90%，双端真机待测。 [逐条回执与批形审计](shortlist-cpu.json)

另以当前源码运行固定手记库的 `Notebook.searchPage`，新回执与原回执逐字节一致。标准查找的有答案 Top-3 为 17/34，10 个相近主题的无答案查询中 7 个返回空。 [手记基线](../2026-11-29-notebook-retrieval/README.md)

重新冻结、打包并复算本次推理输出，各次文件逐字节一致。`bash tool/check.sh` 通过 76 项 Python 和 636 项 Flutter 测试及静态分析，1 项 Flutter 测试跳过，堆回收专项保留 0/48 个历史搜索结果。

先按本页原实验准备完整的 `dev` 和 `test` 回执，再运行以下命令。需沿用同一套固定权重和主机 ONNX Runtime。

```sh
work=$(mktemp -d)
export PYTHONPATH="$PWD"
export DYLD_LIBRARY_PATH="$(dirname "$onnx_lib")"
probe=docs/validation/2026-11-29-chinese-cross-encoder
python3 "$probe/shortlist.py" choose /path/to/dev "$work/selection.json"
python3 "$probe/shortlist.py" holdout /path/to/test "$work/selection.json" "$work/packed.json"
flutter test --no-pub --reporter expanded \
  --dart-define=NIANXIA_RERANK_SHORTLIST=true \
  --dart-define=NIANXIA_RERANK_CORPUS="$work" \
  --dart-define=NIANXIA_RERANK_MODEL="$rank_model/model_quantized.onnx" \
  --dart-define=NIANXIA_RERANK_DYLIB="$onnx_lib" "$probe/reranker_probe_test.dart"
python3 "$probe/shortlist.py" review /path/to/test "$work/selection.json" \
  "$work/packed.json" "$work/reranker.json" "$work/comparison.json"
python3 "$probe/shortlist_audit.py" /path/to/test "$work" "$work/shortlist-cpu.json"
```
