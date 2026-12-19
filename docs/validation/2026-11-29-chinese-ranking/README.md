# 中文混合排序的留出集验证

中文双字词项与 BGE 融合，在 60 条有答案查询的留出候选池中命中 **51/60（85.0%）**，现有产品为 49/60。把两种排序都按原始名次比较时，融合比取消门槛的原 BGE 多命中一条。开发集选出的拒绝规则使 24/40 条全不相关查询返回空，同时有答案命中降至 17/60。实验结论保留为下一轮的质量证据，尚不足以替换现有产品排序。[原始前后对照](comparison.json)

后续在查询和段落 ID 均独立的留出集验证了交叉编码器，报告包含候选范围、分数门槛和主机推理成本。[中文交叉编码器留出集验证](../2026-11-29-chinese-cross-encoder/README.md)

## 数据与冻结协议

- 使用同一固定版本的 NoMIRACL 中文 `dev` 与 `test`。先剔除正文缺失、与上轮公开基线查询或已标注段落重复的项目。再从开发集均匀取 60 条有答案和 40 条全不相关查询，共 998 个唯一段落。[固定语料与标注范围](../chinese-retrieval-baseline-sources.md) · [NoMIRACL 论文](https://aclanthology.org/2024.findings-emnlp.730/)
- 在开发集选择排序和过滤规则，保存模型、运行库、输入清单和评估器摘要。随后创建留出集，额外排除开发集的全部段落与查询。留出集为 60 条有答案和 40 条全不相关查询，共 997 个唯一段落。两批以及上轮公开基线之间，采入的查询 ID 与段落 ID 均无交集。[摘要与相交检查](comparison.json)
- 当前产品结果来自 `Notebook.searchPage` 的实际查询，按记录日期隔离到各自的人类标注候选。实验复用念匣锁定 BGE 权重生成的向量，比较带与不带模型检索前缀的短查询，并按 Float32 存储过程计算余弦。两批都实际调用主机 ARM64 Flutter 及 ONNX Runtime。[念匣语义实现](../../../lib/platform/semantic_model.dart) · [BAAI 模型卡](https://huggingface.co/BAAI/bge-small-zh-v1.5)

## 开发集选择

中文连续字符取双字词项；孤立汉字、ASCII 数字和字母序列各自保留。用每个已标注候选池的文档频率计算 BM25，`k1=1.2`、`b=0.75`。融合时把词项排名和余弦排名分别按 `1/(20 + rank)` 打分再加权。九个排序候选按开发集 Top-3、Top-1 依次比较。最佳为无检索前缀 BGE 75%、BM25 25%，Top-3 为 49/60。开发集的带前缀纯余弦为 42/60，无前缀纯余弦为 45/60，纯 BM25 为 38/60。[BM25 论文](https://doi.org/10.1561/1500000019) · [开发集九组结果](comparison.json)

在固定排序上对 24 组过滤规则按 `min(有答案 Top-3 命中率, 全不相关返回空比例)` 选择，再用两项之和与有答案命中率平分。选出的规则要求每个保留候选满足无前缀余弦 ≥0.60、按文档频率加权的查询词项覆盖 ≥0.15。开发集上有答案命中 21/60、全不相关返回空 16/40。规则与评估器摘要均在留出集生成前冻结。

## 留出集结果

| 方式 | Top-1 命中 / 60 | Top-3 命中 / 60 | 全不相关返回空 / 40 |
| --- | ---: | ---: | ---: |
| 现有产品分页入口 | 30 | 49 | 2 |
| 带前缀纯余弦，取消门槛 | 30 | 50 | 0 |
| 无前缀纯余弦 | 36 | 48 | 0 |
| 中文双字 BM25 | 18 | 38 | 0 |
| 冻结融合排序 | **37** | **51** | 0 |
| 冻结融合排序及拒绝规则 | 16 | 17 | **24** |

融合相对现有产品 Top-3 新命中 5 条、丢掉 3 条；相对同样取消门槛的原 BGE 新命中 4 条、丢掉 3 条。85.0% 低于 T14 的 90% 目标。拒绝规则的代价集中在有答案查询，不能用空结果比例单独判断改进。此处只考察已标注的公开维基百科候选池，真实念匣笔记、全库候选召回及真机时延仍需分别验证。[T14 验收矩阵](../2026-11-26-t14-automatic/acceptance-matrix.md)

融合排序仍有 23 条有答案查询的首条结果被人工判为不相关。其中 5 条的首条结果与某个相关段落共享同一标题和段落 ID 前缀。归档记录了这些查询和段落 ID。即使词项和语义都吻合文章主题，段落仍可能漏掉问题所问的事实。[同标题误判记录](comparison.json)

## 复现

在已有锁定模型与主机 ONNX Runtime 的环境中，使用全新工作目录。探针走现有应用入口产生对照结果，融合与过滤在 Python 中离线计算。

```sh
export DYLD_LIBRARY_PATH=/path/to/onnx-library-directory
run_probe() {
  flutter test --no-pub --reporter expanded \
    --dart-define=NIANXIA_RETRIEVAL_RANK_TRIAL=true \
    --dart-define=NIANXIA_RETRIEVAL_CORPUS="$1" \
    --dart-define=NIANXIA_BGE_FIXTURE=/path/to/pinned-model-root \
    --dart-define=NIANXIA_BGE_DYLIB=/path/to/libonnxruntime.1.15.1.dylib \
    docs/validation/2026-11-29-chinese-retrieval/retrieval_probe_test.dart
}
python3 -m tool.benchmark_chinese_ranking stage dev /path/to/dev
run_probe /path/to/dev
python3 -m tool.benchmark_chinese_ranking freeze /path/to/dev /path/to/selection.json
python3 -m tool.benchmark_chinese_ranking stage test /path/to/test --selection /path/to/selection.json
run_probe /path/to/test
python3 -m tool.benchmark_chinese_ranking compare /path/to/test /path/to/selection.json /path/to/comparison.json
bash tool/check.sh
```

此次冻结选择的 SHA-256 为 `fa09398c1c7c8982902a5ad6a83b7122723a74f7f8d1adc542727b10c7b48cce`。归档提供查询与段落标识、返回项标签、冻结规则和开发／留出记录。语料全文仍留在本地临时目录。

同一留出输入复跑产生逐字节一致的评分报告。默认探针也复现了上轮 60 条查询、两种候选范围及逐条排名。`bash tool/check.sh` 退出码为 0，Python 72 项、Flutter 604 项通过，另有 1 项 Flutter 跳过，静态分析无问题，堆回收专项为 0/48。
