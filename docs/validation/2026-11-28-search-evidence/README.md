# 搜索原文摘录与关键词分页

对应 T14 的来源可核对、检索分页和索引不可用时的离线降级。完整结果、分页和直接扫原记录使用同一个原文摘录规则。[T14 验收矩阵](../2026-11-26-t14-automatic/acceptance-matrix.md)

- 关键词匹配保留全半角和大小写规则，取原文偏移时保留前导空白。上下文最多向前 30 个 Unicode 码点、总长最多 150 个码点，切片沿码点边界。语义摘录的定位规则见[长手记的语义摘录](#长手记的语义摘录)。
- 关键词全命中分页的排名回调只传记录 ID、创建时间和分数，返回每页时才对这些记录生成摘要。语义候选选择沿用既有路径。存储索引格式、分页游标键、排序规则和原始资料契约沿用现有定义。
- 两条真实 SQLite 回归分别重现历史正文前导空白导致关键词脱离摘录、UTF-16 切片导致不完整的 emoji。未知索引版本测试验证完整结果和分页回退能摘出相同原文，保留未来 sidecar。

## 主机基准

Apple M4，20,000 条固定合成记录全命中，共 500 页。前后各三轮，六轮均无遗漏或重复，原始 SQLite 文件摘要一致，最大页面 JSON 为 27,867 字节。首批结果的中位耗时从 253 ms 变为 251 ms，完整遍历从 506 ms 变为 497 ms。差异较小，测量仅覆盖主机关键词分页。[原始样本](paging-probe.json)

固定版本 Dart 在主机遍历全部有效 Unicode 码点，观察到大小写映射未改变单个码点的 UTF-16 长度。定位保留了逐码点映射路径，用于出现长度改变时回溯到原文位置。

## Android 隔离验收

在专用 API 36 ARM64 AVD 的独立 Profile 包中，10,001 条同分记录经 251 页完整返回。最后一页验证带前导空白和 emoji 的原文摘录，修改源记录后原游标失效。单次首批 139 ms、完整遍历 330 ms，最大页面 JSON 为 23,968 字节。现场比对已安装的隔离 APK 与回执 SHA-256，验收后关闭专用 AVD。该用例使用合成数据和关键词路径，目标手机的自然检索质量和性能仍需实测。[隔离回执](android-receipt.json)

```sh
dart run tool/benchmark_search_paging.dart --records 20000 --output /tmp/nianxia-paging.json
flutter test --no-pub --reporter expanded test/search_pagination_test.dart test/indexed_search_test.dart test/search_index_recovery_test.dart test/architecture_contract_test.dart test/explicit_search_test.dart
bash tool/check.sh
python3 tool/run_isolated_validation.py --platform android --device emulator-5558 \
  --target acceptance --case search-paging --mode profile \
  --evidence /path/to/existing-directory/search-paging.json
```

## 复盘

索引归一化可以删掉前后空白，摘录定位需要保留原文坐标。回归直接核对原文连续子串、响应的 UTF-8 可往返和完整搜索／分页的一致性。几十条短文本只验证排序，不一定会触发摘录跨代理对的情况。

- 57 项定向测试通过，包含覆盖索引降级、源记录编辑和删除、40 条分页以及查询取消的回归。
- `bash tool/check.sh` 通过 56 项 Python、567 项 Flutter 测试和静态分析，堆回收专项保留 0/48 个历史搜索结果。Android ARM64 release 候选通过构建及静态检查，使用 Android Debug 签名。APK 为 51,794,209 字节，SHA-256 为 `5309edfc46acef10bd998891240eb4849f6563e1da34940d2729d39efb0982aa`。

工作树基线为 `1ea0cfc873c26d7c1e2ebbc50857978a2897e73f`。`git diff -- lib/data/record_search_store.dart lib/data/search_index.dart lib/data/search_paging_store.dart test/search_pagination_test.dart test/search_index_recovery_test.dart` 的 SHA-256 为 `77951e505fe09a12eebba6cb5c92fcc6ec2199c494d4c8c82db72a719edaefb3`。本次 `integration_test/search_paging_test.dart` 的 SHA-256 为 `fb01dbe7e9ed00ebbe1469c769d28428f84b148bc954607a0bfea6c612ec4833`。

## 长手记的语义摘录

合成回归把较完整的检索线索放在正文第 150 个字符之后，并在开头放一条更短的同词提示。旧版已返回这条记录，却只显示开头。新版优先定位完整查询。长语义结果通过一次正文扫描定位线索，覆盖 4 至 12 个连续汉字及完整的 ASCII 标识符。找不到线索时摘取开头。摘录保留原文中的大小写、全半角、空白及 emoji，最多 150 个 Unicode 码点。

回归核对普通语义分页、日期精确查找、完整结果和原库回退中的实际排名、匹配类别、游标和原文摘录。独立复核后补上了下划线开头的标识符、增补区汉字、短 emoji 记录，以及只为完整结果最终保留的候选构建摘录。线索用于帮助定位原文，相关性由检索评分决定。

Apple M4 主机的 AOT 微基准为每页 40 条，两种实现交替计时，各 20 次。计时含正文折叠、定位和截取。

| 每条手记的长度和线索 | 旧版摘录 P95 | 最终摘录 P95 |
| --- | ---: | ---: |
| 14 个 UTF-16 单元，短文 | 0.026 ms | 0.033 ms |
| 23,412 个 UTF-16 单元，线索位于末尾 | 12.77 ms | 18.52 ms |
| 99,997 个 UTF-16 单元，找不到线索 | 58.80 ms | 85.55 ms |

逐候选反复搜索正文的中间方案在最长场景耗时 601.09 ms。最终改用一次扫描、有界候选和原文偏移映射。以上测量覆盖摘录阶段。 [微基准](benchmark_semantic_excerpt.dart) · [主机回执](semantic-excerpt.json)

真实锁定 BGE 的 56 条基线复跑与归档逐字节一致。另加一条长手记后，真实模型将目标排在首位，余弦约 0.730，普通分页的摘录包含位于正文后部的实际结论。Android ARM64 隔离 Profile 通过 10,001 条固定记录的 251 页遍历，以及一条固定向量的长手记语义摘录。正式包安装路径复核一致。 [Android 回执](semantic-excerpt-android.json)

查找专项通过 46 项。完整 `bash tool/check.sh` 通过 76 项 Python 和 624 项 Flutter 测试，另有 1 项 Flutter 测试跳过。静态分析通过，搜索结果堆保留为 0/48。
