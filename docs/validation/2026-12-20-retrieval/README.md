# 语义查找的误匹配复验

## 比较方法

以 [88ea1f8](https://github.com/destinyTaoTao/nianxia/commit/88ea1f82c320313d21ac77e5cbd4a8d42f224346) 为基准，先在干净工作树复跑[原有 26 组](../2026-12-19-voice-memos/quality-results.json)。使用仓库固定的 BGE 中文模型、macOS ARM64 ONNX Runtime 1.15.1 和[手记探针](../2026-11-29-notebook-retrieval/notebook_probe_test.dart)，逐组核对模型、运行库、输入和结果的 SHA-256。全部回执与上次一致，Dart HTTP 客户端创建尝试均为 0。原有样本作为开发和回归集，包含此前调优用过的用例。

| 模式 | 单条答案在前三 ↑ | 两条版本均在前三 ↑ | 近主题无答案仍有结果 ↓ | 无关查询仍有结果 ↓ |
| --- | ---: | ---: | ---: | ---: |
| 旧版默认 | 708 / 760 | 93 / 98 | 314 / 476 | 6 / 185 |
| 主动查找相近手记 | 755 / 760 | 98 / 98 | 473 / 476 | 112 / 185 |

按 `confirmedUnfiltered` 对照日期过滤精确扫描 `confirmedDateExact`。问题已标注一条或两条原文时，要求全部标注都出现在前三名。没有答案时，返回任意记录就计一次误返回。各组沿用原先的分组边界，其中修理明细首组按[冻结映射](../2026-11-30-search-workpiece-payment/blind-freeze.json)转换编号，只有 n16–n21 属于无关问题。主动查找相近手记单独统计，不替代默认查找。

## 留出样本

在变更规则前固定[新样本](held-out.json)，包含 58 条合成手记和 113 个问题。q01–q48 各标注一条，c01–c05 各标注两个版本，n01–n48 为近主题缺少答案，n49–n60 为无关问题。覆盖物件、型号、时间、金额、日常口述、技术术语和版本变动。样本 SHA-256 为 `e43da6550dabf0fbbe6ad35fa3f4ab40c737b734fdf365f6230f42abfde35617`。

这批样本在候选规则确定前只校验结构和引用关系，不用来选择规则。复验时对两个版本运行相同的探针和样本，列出新增命中、丢失和误返回。它由同一开发者编写，不能代替目标用户的独立标注。逐字命中、编辑删除、分页、日期范围、关闭模型和手动扩大范围另用回归测试核对。

## 首轮冻结结果

[918ab3d](https://github.com/destinyTaoTao/nianxia/commit/918ab3ddfdfc28d28176658832c2ec69bc8d5fb1) 固定后再跑留出集。两次运行沿用同一模型和向量阈值。这版主要核对金额和计量值的归属、时间对应的事件，以及单号、型号和文件格式。只在默认语义查找应用证据过滤。特定编号可从可重建的关键词索引补入候选，仍检查原文、版本、日期和相关性。

| 样本与模式 | 单条前三 ↑ | 两个版本均在前三 ↑ | 近主题误返回 ↓ | 无关误返回 ↓ |
| --- | ---: | ---: | ---: | ---: |
| 回归集默认，旧版 | 708 / 760 | 93 / 98 | 314 / 476 | 6 / 185 |
| 回归集默认，首轮 | 724 / 760 | 94 / 98 | 145 / 476 | 2 / 185 |
| 留出集默认，旧版 | 35 / 48 | 3 / 5 | 28 / 48 | 0 / 12 |
| 留出集默认，首轮 | 33 / 48 | 3 / 5 | 15 / 48 | 0 / 12 |
| 留出集主动扩大范围，两版一致 | 47 / 48 | 5 / 5 | 44 / 48 | 2 / 12 |

[分组结果与变化编号](retrieval-summary.json) 记录了每份输入和前后两份回执的摘要。回归集的单答案首位命中 705 → 723。有答案问题前三中未标注的条目总数 123 → 64，已找回的标注没有丢失。未标注只表示不在预设答案里。每组都核对了扩大范围的列表、未设阈值的前三、标注原文的相似度和日期扫描，没有发现差异。

**新样本中有损失。** q27 找回了到货总量，q03 的押金、q22 的烧制温度和 q26 的风干机设定被过度过滤。14 个近主题问题不再返回记录，n30 新增了把调酱汁当成酱油用量的误返回。单答案首位命中同样是 35 → 33。针对留出集的后续分析只作为查错和回归证据。主动扩大范围可以补回部分遗漏，也会带入大量无答案结果，因此仍由用户选择。

另用 [1,000 条同类工单](../../../integration_test/support/crowded_search.dart) 检查编号召回。在 macOS ARM64 上逐条用 BGE 编码，首查和 20 次热查均返回对应原文，缺号没有误返回。首查 42.0 ms，热查中位数 13.1 ms、P95 14.5 ms。仅代表本次主机测试。

## 转写后再查找

用 macOS Tingting 以语速 185 朗读同一批手记和问题。171 段音频共 693.9 秒，均为 16 kHz 单声道 PCM16。调用应用的 `LocalModels.transcribe` 逐段运行固定 SenseVoice 模型，再用同一批转写替换相应文字，分别在两个版本运行 BGE 和查找。保留原问题的标注，即使识别错了答案也计入端到端损失。模型就绪后，探针观察到的 Dart HTTP 客户端创建尝试均为零，检查范围限于探针所在 isolate。

| 手记 / 问题 | 单条前三（48） | 双版本前三（5） | 近主题误返回（48） | 无关误返回（12） |
| --- | ---: | ---: | ---: | ---: |
| 文字 / 语音 | 34 → 32 | 2 → 2 | 27 → 16 | 0 → 0 |
| 语音 / 文字 | 32 → 30 | 2 → 2 | 27 → 17 | 0 → 0 |
| 语音 / 语音 | 33 → 31 | 3 → 3 | 28 → 18 | 0 → 0 |

[语音复验结果](spoken-summary.json) 使用[项目现有归一化和编辑距离](../../../tool/benchmark_mandarin_asr.py)。手记有 12 / 58 条归一化后完全相同，字符编辑 105 / 1,470。问题有 80 / 113 条完全相同，字符编辑 47 / 1,428。例如 q04 的「一笼虾饺十六」被识别成「一龙虾脚石榴」，金额从文本消失。直接用音频原稿打分会掩盖这类风险。合成语音只验证受控环境下的链路，不能推算真人、方言、远场或噪声环境的识别质量。

## 复跑

在保留本目录的仓库中运行。准备 Flutter 锁文件对应的依赖、macOS ARM64 和两个干净的工作树。四个环境变量都要用绝对路径。`NIANXIA_BGE_FIXTURE` 与 `NIANXIA_SPEECH_FIXTURE` 分别指向包含已就绪模型子目录的父目录，`NIANXIA_BGE_DYLIB` 与 `NIANXIA_SHERPA_DYLIB` 分别指向上面两份摘要记录的动态库。语音步骤还需要 Tingting 语音、`say` 和 `ffmpeg`。不同版本的系统语音可能产生不同的波形。

```sh
set -eu
tools_dir="$PWD/docs/validation/2026-12-20-retrieval"
scratch="$(mktemp -d)"
git worktree add --detach "$scratch/old" 08c7cf1084bc8055ef32f3f525a01a30e2259b0c
git worktree add --detach "$scratch/new" 918ab3ddfdfc28d28176658832c2ec69bc8d5fb1
for rev in old new
do
  (cd "$scratch/$rev" && flutter pub get --offline --enforce-lockfile &&
   python3 -B "$tools_dir/compare.py" measure "$scratch/text-$rev")
done
python3 -B "$tools_dir/compare.py" compare "$scratch/text-old" "$scratch/text-new"

flutter pub get --offline --enforce-lockfile
python3 -B "$tools_dir/spoken.py" prepare "$scratch/speech"
python3 -B "$tools_dir/spoken.py" transcribe "$scratch/speech"
for rev in old new
do
  (cd "$scratch/$rev" && python3 -B "$tools_dir/spoken.py" measure "$scratch/speech" "$scratch/voice-$rev")
done
python3 -B "$tools_dir/spoken.py" compare "$scratch/speech" "$scratch/voice-old" "$scratch/voice-new"
git worktree remove "$scratch/old"
git worktree remove "$scratch/new"
```

`08c7cf1` 在旧版上只增加了固定样本与验证说明。比较工具先核对回执的样本标识、原文引用、模型和运行库，检查日期扫描与未限定范围的名次一致，再汇总两版差异。音频、转写原文、缓存和逐条模型输出只在临时目录生成，仓库保留聚合结果和样本编号。

## 第二轮预留

首轮冻结结果出现漏查，因此在后续修改前另行固定[第二批问题](field-check.json)。50 条手记包括日常口述、灵感、产品交互和技术参数。40 条问题标注一条答案，5 条各标注两个版本，n01–n40 是近主题问题，n41–n50 无关。文件 SHA-256 为 `d30b422ec7609a6215d841a8baf3cd047da7edfdca31c2c1f59db8c267a5f40f`。同一开发者已知首轮薄弱点，选题有所侧重。候选确定前只校验这批样本的数据结构，之后按相同规则一次性对照。
