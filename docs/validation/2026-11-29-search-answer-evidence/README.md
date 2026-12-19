# 默认查找的无答案误返回

## 成因

之前留出集的 16 个近主题无答案查询中，有 15 个返回了至少一条记录。这 15 个查询的首条余弦为 0.605–0.744，全部由原本的 0.60 门槛直接接纳。模型能把问题与同一事件或物件连起来，却可能把「写了集合时间」当作「记录了全程耗时」，或把「每组一个」当作「记录了实际发放总数」。[16 条逐条诊断](diagnosis.md)

## 实现范围

默认分页查找只对能明确识别为单一类型的时刻、时长、温度、纸张克重、长度、电话号码和总数检查正文线索。语义候选缺少该类型的线索时不进入默认结果。按最多 64 条读取原库正文，在写排名暂存前完成筛选，因此总数、结果顺序和翻页游标使用筛选过的同一份结果。空结果的双编码确认也使用相同的证据判定，缺少线索的候选不会启动额外推理。关键词精确匹配、金额、歧义问法及用户主动扩大时保留原有查找行为。[字段与原文线索](../../../lib/domain/search_answer_evidence.dart) · [分页筛选](../../../lib/data/search_paging_store.dart)

金额规则曾在不同样本中漏掉「上门另付六十」「押金涨到二十二」「补一节一百二」「押金改成每张 50」。省略币种或单位依然能表达完整的金额。最终撤掉金额的默认过滤，并保留这些回归。代码复核补充了列举语境的「几点」、有拨打提示的短号码和长空白检查。总数模式在合计标签后接 16,000 个空格的主机单次负对照中，重复回溯修正前约 5.7 秒，修正后约 2.5 毫秒。该数值只衡量正则负例。[第二批金额反例](second-cohort-before-implicit-amount-fix.json) · [第三批金额反例](third-cohort-with-amount-filter.json) · [最终冻结范围](scope-freeze.json)

## 实际产品前后对照

最终验证集由另一位样本编写者独立制作，包含 50 条合成手记、71 条查询。编写时未见规则、其他语料或推理结果，规则在运行前冻结。对照在临时工程副本关闭新增的值检查，其余产品入口、模型和查找参数一致。该副本在首批独立样本上的回执与实施前回执逐字节一致。标注包含 36 个单答案、5 组两版原文、22 个同主题缺事实及 8 个无关查询。

| 样本 | 同主题无答案误返回 | 单答案 Top-3 | 两版原文均进前三 | 无关误返回 |
| --- | ---: | ---: | ---: | ---: |
| 原 16 条诊断集 | 15/16 → 9/16 | 33/36 → 33/36 | 7/7 → 7/7 | 0/10 → 0/10 |
| 首批独立样本复测 | 28/28 → 21/28 | 48/48 → 48/48 | 6/6 → 6/6 | 0/10 → 0/10 |
| 第二批反例回归 | 23/24 → 19/24 | 34/36 → 34/36 | 4/5 → 4/5 | 0/8 → 0/8 |
| 第三批反例回归 | 25/26 → 20/26 | 39/40 → 39/40 | 5/5 → 5/5 | 0/8 → 0/8 |
| 最终规则冻结后的独立样本 | **20/22 → 16/22** | **36/36 → 36/36** | **4/5 → 4/5** | **0/8 → 0/8** |

所有行均来自实际 `Notebook.searchPage`，逐条核对普通和日期查找的首三结果与总数、模型分数及标注。没有一条原先命中的有答案查询丢失标注原文。最终独立样本的两次产品回执逐字节一致，Dart HTTP 创建尝试为 0。[最终独立样本](release-holdout.json) · [逐条结果](release-comparison.json) · [其他三批实际对照](independent-comparison.json) · [第二批](recheck-comparison.json) · [第三批](final-blind-comparison.json)

仍可能把同一条手记里属于别的事件的数字当作有效线索。最终样本剩余误返回包括只有粥价的油条询价、只有重放次数的间隔查询和缺少曲名的课程记录。覆盖范围之外还有金额、开放名称和部分技术单位问法。从合成样本观察到的 Top-3 保持不能覆盖真实用户笔记、自然口述与双端真机验收。

## 设备验证

Android API 36 ARM64 隔离 Release 断网后，真实 BGE 复跑粗纹纸克重问题。默认查找返回空，主动查找相近手记仍能打开原来的封面材质记录。Dart HTTP 创建尝试为 0，结束后复核网络设置已还原。[设备回执](android-offline.json)

完整主机门禁通过 84 项 Python、711 项 Flutter 测试及静态分析，另有 1 项 Flutter 跳过。堆回收专项保留 0/48 个历史搜索结果。专项覆盖整批筛空后翻页、短号码、口语答案、关键词与手动扩大，以及缺少原文线索时跳过备用编码。[查找回归](../../../test/search_answer_evidence_test.dart) · [备用编码回归](../../../test/search_confirmation_test.dart)

## 复跑

使用项目固定的 BGE 权重和主机 ARM64 ONNX Runtime，在两个不同的资料目录中各跑一次。对照源码在临时项目副本中把 `search_paging_store.dart` 的局部变量 `evidence` 设为 `const SearchAnswerEvidence? evidence = null`，其余源码和固定模型保持相同。将两个回执交给比较器。

```sh
export DYLD_LIBRARY_PATH=/path/to/onnx-library-directory
evaluation=docs/validation/2026-11-29-search-answer-evidence
probe=docs/validation/2026-11-29-notebook-retrieval/notebook_probe_test.dart
flutter test --no-pub --reporter expanded \
  --dart-define=NIANXIA_BGE_FIXTURE=/path/to/pinned-model-root \
  --dart-define=NIANXIA_BGE_DYLIB=/path/to/libonnxruntime.1.15.1.dylib \
  --dart-define=NIANXIA_MEASURE_ANSWER_EVIDENCE=true \
  --dart-define=NIANXIA_VERIFY_DEFAULT_CONFIRMATION=true \
  --dart-define=NIANXIA_NOTEBOOK_QUERY_FORMS=true \
  --dart-define=NIANXIA_NOTEBOOK_PROBE_INPUT="$evaluation/release-holdout.json" \
  --dart-define=NIANXIA_NOTEBOOK_PROBE_OUT=/path/to/product.json \
  "$probe"
python3 "$evaluation/compare.py" "$evaluation/release-holdout.json" \
  /path/to/before.json /path/to/product.json 22
```
