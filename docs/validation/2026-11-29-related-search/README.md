# 主动查找相近手记

标准查找按 0.60 筛选语义结果。本次评分用过范围内的有效向量时，空态或结果区提供“查找相近手记”。用户点按后沿用已提交的问题和日期，使用 0.50，列表上方标明“相近手记，供参考”。摘要、日期和原文入口沿用项目现有组件。重新使用“查找”或调整日期执行标准查找。[查找页面](../../../lib/ui/search.dart) · [查询模式](../../../lib/domain/search_page.dart)

沿用念匣的深浅中性色、14 号辅助文字和现有按钮层级。空态的两个动作可以换行，320 宽度及双倍字体下通过触达检查。切换模式创建新的查询，分页游标按问题、日期和模式识别。修改草稿会作废已经发出的相近查询。原库回退沿用本次模式。查询范围内实际用过向量与全库索引可用性分别记录，空日期范围可以正常显示空结果。[分页及回退实现](../../../lib/data/search_paging_store.dart) · [交互回归](../../../test/explicit_search_test.dart)

## 真实 BGE 回放

复用 46 条自编手记和 56 个查询。最终版默认结果逐条复现原回执。探针对每个默认空结果调用实际的相近分页入口，另用源向量穷举核对返回总数和前三顺序。

| 场景 | 默认查找 | 默认为空时主动追加相近查找 |
| --- | ---: | ---: |
| 有答案，Top-3 命中 | 17/34 | 31/34 |
| 近主题但缺事实，返回空 | 7/10 | 3/10 |
| 无相应主题，返回空 | 6/6 | 6/6 |
| 冲突，两条原文均进前三 | 6/6 | 6/6 |

主动扩大后多找回 14 个答案，也多返回 4 个只沾主题、缺少所问事实的手记。表中扩大栏按所有默认空结果都主动点按计算。样本是自编手记，双端真机、独立人工标注和自然口述仍待验收。[逐条实际回执](real-bge.json) · [原始语料和默认基线](../2026-11-29-notebook-retrieval/README.md)

## Android 界面

API 36 模拟器的隔离 Profile 包通过显式查找完整流程。验证使用固定向量，覆盖空态点按扩大、日期保持、返回标准查找、打开原文和错误重试。共捕获 22 张截图，以下选取新流程的四张。受保护 runner 核对了正式包安装路径。[Android 回执](android.json)

| 状态 | 浅色 | 深色 |
| --- | --- | --- |
| 标准空结果 | [查看](empty-light.png) | [查看](empty-dark.png) |
| 相近手记 | [查看](related-light.png) | [查看](related-dark.png) |

查找专项 40 项通过。`bash tool/check.sh` 通过，Python 75 项、Flutter 614 项通过，另有 1 项跳过，静态分析无问题，结果堆保留为 0/48。

## 复现

用[真实 BGE 基线命令](../2026-11-29-notebook-retrieval/README.md#复现)，额外传入 `--dart-define=NIANXIA_VALIDATE_RELATED_SEARCH=true`，指定新的回执输出路径。

```sh
flutter test --no-pub test/explicit_search_test.dart test/search_pagination_test.dart \
  test/search_index_recovery_test.dart test/search_paging_store_test.dart
python3 tool/run_isolated_validation.py --platform android --device emulator-5554 \
  --target acceptance --mode profile --case explicit-search --evidence /path/to/android-receipt.json
bash tool/check.sh
```

## 从已有结果主动扩大

新合成手记留出集中，两条需要对照前后版本的问题在标准查找中分别只找到一份。结果区将“查找相近手记”作为记录列表前的次级动作。仅在当前结果已经使用语义、对应已提交的查询且可操作时显示。修改草稿会隐藏该动作，点按后沿用当前日期，重新提交会回到标准查找。回归确认先出现一条标准命中，主动扩大后找回另一条原文，当日范围继续生效。 [交互测试](../../../test/explicit_search_test.dart)

| 新手记留出集 | 标准查找 | 每条主动扩大后的查找 |
| --- | ---: | ---: |
| 有答案，Top-3 命中 | 16/24 | 24/24 |
| 近主题缺事实，返回空 | 3/10 | 0/10 |
| 无相应主题，返回空 | 6/6 | 4/6 |
| 冲突，两条原文均进前三 | 2/4 | 4/4 |

探针对全部 44 条查询调用实际的分页入口。门槛降至 0.50 会增加仅在主题上相关的手记，因此扩大由用户发起，结果明确标为参考。 [逐条产品回执](../2026-11-29-notebook-retrieval/notebook-holdout-receipt.json)

Android API 36 ARM64 隔离 Release 和 Profile 均通过标准部分命中、主动扩大及日期保持，固定向量用于控制两个记录的相似度。Profile 的四张界面样本已检查。 [隔离回执与截图摘要](partial-android.json)

| 状态 | 浅色 | 深色 |
| --- | --- | --- |
| 已有一条标准结果 | [查看](partial-light.png) | [查看](partial-dark.png) |
| 扩大后找到两个版本 | [查看](broadened-partial-light.png) | [查看](broadened-partial-dark.png) |

查找专项 63 项通过。`bash tool/check.sh` 通过 84 项 Python、689 项 Flutter 测试和静态分析，另有 1 项 Flutter 测试跳过。历史搜索结果堆保留为 0/48。
