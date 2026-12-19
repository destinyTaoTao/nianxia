# 默认查找漏找诊断与独立留出验证

## 为什么搜不到

用固定的本地 BGE INT8 和实际 `Notebook.searchPage` 重跑 46 条手记的开发集。默认 Top-3 命中 17/34，17 条漏找全部返回空。对原库向量穷举，16 条漏找的目标原本就在余弦前三，只是分数低于 0.60，第 17 条排在前三之外。普通查找与覆盖全库的日期精确查找逐条一致。这批漏找主要发生在接受门槛，同一门槛也确实挡住了部分只有主题相关的候选。[开发集原始回执](../2026-11-29-notebook-retrieval/receipt.json)

复用较早的 36 条手记夹具作第二批开发样本。8 条漏找的正确手记也都在无门槛前三。直接把门槛降到 0.55，两批分别多命中 9 条和 8 条，同时多产生 1 条和 2 条无答案误返回。

## 冻结规则

只对已有本地语义索引且标准结果为空的第一页考虑补一条。带检索前缀的候选需达到 0.52。去掉前缀后，两种编码需选中同一原始记录，第二种分数至少为 0.63，并领先第二名至少 0.03。开发两批各多命中 3 条和 2 条，无答案误返回维持原数。规则、纳入默认查找的条件与评估器摘要在查看新留出集之前冻结。[冻结规则](frozen-rules.json)

近似索引只负责提名。补入前用同一批原库向量精确算两种分数，按日期过滤，核对是否存在已达到标准门槛的记录和近邻第二名。带前缀分数并列时保留空结果。扫描每批最多 64 条，范围限于总计不超过 10,000 条的资料库，另限制问题最多 500 个 UTF-16 单元。第二次编码可取消，期间正文、模型或向量发生变化会使这次确认失效。已有结果、手动扩大和无语义索引时不进入该步骤。[收录规则](../../../lib/data/record_search_store.dart) · [回归](../../../test/search_confirmation_test.dart)

## 独立留出结果

独立编写者闭卷标注 54 条合成手记、69 条查询，未查看现有样本、规则或推理结果。36 条为单记录有答案查询，7 条需要两版原文，16 条主题相关但缺所问事实，10 条无相关主题。样本完成后封存，随后运行本地 BGE。下表的无答案数字表示出现至少一条结果，数值越低越好。

| 方式 | 单记录 Top-3 | 两条冲突原文均进前三 | 近主题无答案误返回 | 无关误返回 |
| --- | ---: | ---: | ---: | ---: |
| 原默认 0.60 | 31/36 | 7/7 | 15/16 | 0/10 |
| 降到 0.55，离线对照 | 34/36 | 7/7 | 16/16 | 0/10 |
| 双编码宽松规则，离线对照 | 35/36 | 7/7 | 16/16 | 0/10 |
| 新默认，实际产品入口 | 33/36 | 7/7 | 15/16 | 0/10 |

实际产品普通和日期查询共核对 69 条，全部符合冻结选择。只在 q05 和 q30 的原空结果补入对应原文，其他查询的前三与结果数一致。新旧完整探针各复跑两次，各自回执逐字节一致。独立留出集中原有 5 条单记录漏找的正确手记也都在无门槛前三。捕获的 Dart HTTP 尝试为 0。[独立样本](independent-holdout.json) · [逐条对照](independent-comparison.json) · [产品校验](product-verification.json)

近主题无答案仍有 15/16 返回手记。这暴露了主题相近和所问事实存在之间的差异。当前结果来自单一编写者的合成语料和主机实跑，不能作为真人自然口述或双端试用验收。

## 设备与边界回归

Android API 36 ARM64 隔离 Release 使用真实 BGE 复跑 q05，原路径返回空，新默认返回胶卷笔记和原文摘录。默认网络断开，Dart HTTP 尝试为 0，结束后还原设备网络设置。主机回归另覆盖近似索引漏掉第二名、重新索引时结果失效、取消、10,001 条时跳过确认及长查询上限。 [离线回执](android-offline.json) · [回归用例](../../../test/search_confirmation_test.dart)

完整主机门禁通过 84 项 Python、703 项 Flutter 测试及静态分析，另有 1 项 Flutter 测试跳过。搜索结果堆回收专项为 0/48。新增确认路径的双端真机耗时仍待测量。

## 复跑

使用固定本地模型和主机 ARM64 ONNX Runtime。采用新的输出路径，先运行探针，再核对冻结规则。回执仅含合成资料的标识、模型摘要与得分。

```sh
export DYLD_LIBRARY_PATH=/path/to/onnx-library-directory
base=docs/validation/2026-11-29-notebook-retrieval
evaluation=docs/validation/2026-11-29-default-search
work=$(mktemp -d)
flutter test --no-pub --reporter expanded \
  --dart-define=NIANXIA_BGE_FIXTURE=/path/to/pinned-model-root \
  --dart-define=NIANXIA_BGE_DYLIB=/path/to/libonnxruntime.1.15.1.dylib \
  --dart-define=NIANXIA_NOTEBOOK_QUERY_FORMS=true \
  --dart-define=NIANXIA_VERIFY_DEFAULT_CONFIRMATION=true \
  --dart-define=NIANXIA_NOTEBOOK_PROBE_INPUT="$evaluation/independent-holdout.json" \
  --dart-define=NIANXIA_NOTEBOOK_PROBE_OUT="$work/product.json" \
  "$base/notebook_probe_test.dart"
python3 "$evaluation/compare.py" "$evaluation/independent-holdout.json" "$work/product.json" 16 > "$work/comparison.json"
python3 "$evaluation/verify_product.py" "$evaluation/frozen-rules.json" "$work/comparison.json" "$work/product.json"
```
