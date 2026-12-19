# 首页与收藏的深页加载

首页和收藏按创建时间降序、同时间按记录标识升序。续页在现有索引上分别定位同时间内游标之后的记录和更早的时间段，再合并到单页上限。两个范围在同一条 SQLite 查询中读取，使用同一个读快照。首次加载、追加窗口、正文摘要和源数据格式沿用原有契约。

便笺的打开和收藏回调绑定渲染时的记录及资料库。切换筛选或刷新后，已被替换的行回调会失效。原来的回调在执行时根据列表下标重新取记录，可能打开或取消收藏另一条便笺。[T14 验收矩阵](../2026-11-26-t14-automatic/acceptance-matrix.md)

后续优化覆盖编辑后无需遍历已加载深页的场景。[局部刷新验证](refresh.md) · [Android Release 分页与局部刷新验收](../2026-11-28-android-runtime/README.md)

## 主机压测

Apple M4，SQLite 3.51.0，Dart CLI。每种日期分布各生成 100,000 条合成便笺，其中 25,000 条收藏。深页从各列表第 90 百分位游标开始取 40 条，单次运行取 21 次请求的中位数。完整遍历按顺序逐一核对标识，处理前后源库 SHA-256 一致。

| 数据分布与筛选 | 深页中位耗时 | 完整遍历 |
| --- | ---: | ---: |
| 每 8 条同一时间，全部 | 4.56 → 0.23 ms | 6,149 → 511 ms |
| 每 8 条同一时间，收藏 | 1.04 → 0.19 ms | 408 → 141 ms |
| 10 万条同一时间，全部 | 5.37 → 0.18 ms | 7,134 → 506 ms |
| 10 万条同一时间，收藏 | 1.27 → 0.19 ms | 494 → 142 ms |

深页查询仍有临时排序，候选在数据库端限于两个单页范围。首批请求的取数路径相同，采样为 0.13–0.26 ms。该基准衡量主机 SQLite 仓储路径。主机样本、查询计划与源库摘要均可复核。[改动前](host-before.json) · [改动后](host-after.json)

## 验证与复盘

- 34 项定向测试通过。回归覆盖收藏的追加记录、同时间分页、跨时间续页、游标重置、筛选切换后的旧点击和大字模式。
- 完整 `bash tool/check.sh` 通过 56 项 Python 测试、静态分析、573 项 Flutter 测试和单独运行的堆回收专项。48 份已完成的历史查找结果均可回收。
- 独立复核在 2,000 条合成记录中比较了 600 组随机游标和页长，前后记录顺序一致。索引回归读取实际语句的查询计划，校验两个范围均带时间条件，其中同时间范围还按标识定位。
- 隔离 `continuous-home` 增加首页 85 条、收藏 41 条的分页与顺序断言。尝试启动专用 API 36 ARM64 模拟器时，已有的隔离 AVD 和本轮新建 AVD 均在系统引导期间退出，未进入测试，也未生成验收回执。日常模拟器未用于本次跑测。主机仅发现 Command Line Tools，`iphoneos` SDK 不可用。
- Android ARM64 正式候选和隔离 Profile 测试包通过构建、包身份和静态检查，两者均使用 Android Debug 证书和 APK v2 签名。本轮产物未安装。正式候选为 51,794,209 字节，SHA-256 为 `4b76300ea086bdf2d761e951661fa34da9d0237e6dbd707c41fc8e49dd736aab`。隔离包为 71,746,948 字节，SHA-256 为 `009f2a9bbae6b789cdc5f5130d5e1849ffaf825efbf8a69ccd2250dc3306a008`。
- 执行计划显示已使用索引时，仍需核对用于定位的列。旧计划只使用索引前缀中的父记录或收藏字段，页越深，需要越过的已读记录越多。

```sh
dart run tool/benchmark_record_timeline.dart 100000
flutter test --no-pub --reporter expanded test/storage_isolate_test.dart test/continuous_home_test.dart test/ui_test.dart
bash tool/check.sh
python3 tool/run_isolated_validation.py --platform android --device emulator-5558 \
  --target acceptance --case continuous-home --mode profile \
  --evidence /path/to/existing-directory/record-timeline.json
```

工作树基线为 `1ea0cfc873c26d7c1e2ebbc50857978a2897e73f`。`git diff -- lib/data/record_repository.dart lib/ui/home.dart test/storage_isolate_test.dart test/continuous_home_test.dart integration_test/continuous_home_test.dart` 的 SHA-256 为 `f9f1e96480557e59c3be3b4ddd2fb5c02d0a04e400df03f2bf3c7bc7cbf664e1`。基准脚本 SHA-256 为 `370e57a66b3e638799692b3210be946a1f6a3bfc722dc157039bd34e196a0a2b`。
