# BGE 语义推理复用与资源释放

对应 T14 用户故事 20 的语义检索及 AC5 性能证据。查询和建索引前均经现有模型就绪检查，再由专用 isolate 按模型路径、词表路径和清单摘要复用 ONNX 会话。推理队列仍串行执行，查询继续优先于待执行的后台任务。[T14 验收矩阵](../2026-11-26-t14-automatic/acceptance-matrix.md)

- 一个资料库会话持有一个语义 worker。前台空闲 12 秒释放 ONNX 会话和词表，后台每项推理结束就释放。收到内存压力、开始语音推理前也会请求释放。会话关闭等待已开始的工作和 worker 退出。
- 模型代际、分词、查询提示、480 token 窗口、32 token 重叠和向量归一化沿用原有契约。同机真实 BGE 对照包含四条短查询和一条跨窗长文本。15 次前后对照的 512 维向量逐位一致。
- 测试通过受控词表副本复现重复读盘、观察前台缓存并验证在内存压力、后台及空闲释放后可重新加载。未创建 worker 时关闭的回归检查关闭本身是否立即拒绝新请求。

## 性能对照

Apple M4、仓库固定 BGE 权重与 ONNX Runtime 1.15.1，前后各三轮。每轮在模型文件校验完成后计时。前台后续短查询九次，首查和跨窗口长文本各三次。[原始样本与向量摘要](semantic-probe.json)

| 同机中位耗时 | 优化前 | 优化后 |
| --- | ---: | ---: |
| 每轮首查 | 37.6 ms | 42.6 ms |
| 前台后续短查询 | 37.3 ms | 6.0 ms |
| 复用会话的跨窗长文本 | 173.6 ms | 138.6 ms |

短查询后续中位耗时减少约 84%，首查中位增加约 5 ms。计时包括模型就绪调用、isolate 通信与推理。文件系统缓存、系统调度和 native 分配器会影响实测，真机端到端延迟、进程 RSS、休眠恢复和耗电仍待测量。

## 复现

使用独立目录提供 `assets/models.json` 中指定的公开 BGE 权重、词表和就绪标记。测试会核对文件大小和 SHA-256，仅读取模型夹具。macOS 可用锁定的 `onnxruntime` 插件随附动态库绝对路径，测试会在本机加载它。

```sh
flutter test --no-pub --reporter expanded \
  --dart-define=NIANXIA_BGE_FIXTURE=/path/to/public-fixtures \
  --dart-define=NIANXIA_BGE_DYLIB=/path/to/libonnxruntime.1.15.1.dylib \
  docs/validation/2026-11-28-semantic-runtime/semantic_probe_test.dart
flutter test --no-pub --reporter expanded test/inference_lifecycle_test.dart test/models_test.dart test/notebook_session_test.dart test/background_runtime_test.dart test/background_tasks_test.dart
flutter test --no-pub --reporter expanded test/ui_test.dart --plain-name '后台挂载或替换模型立即同步当前生命周期'
bash tool/check.sh
```

## 复盘

- `bash tool/check.sh` 通过 50 项 Python、546 项常规 Flutter 测试和静态分析。堆回收专项保留 0/48 个历史搜索结果。模型、会话、后台任务 27 项定向测试及后台挂载专项通过，真实 BGE 专项两项通过。
- Android ARM64 release APK 通过构建和静态检查，保有锁定的 ONNX Runtime、Sherpa 原生库和模型清单。APK 使用 Android Debug 签名，为 51,794,209 字节，SHA-256 为 `e9b3e5970dda4cf66644552b085fdc80ae45436da1855a7a7faf02872c4021fa`。
- 后台索引会接着领取任务，进入后台时仅释放一次无法限制后续资源保留。保留策略跟随每个请求。页面在后台挂载或切换模型实例时，使用当时的系统生命周期状态同步策略。
- ONNX 环境初始化纳入释放保护。随后定位到锁定绑定分配的原生字符串会随调用次数积累，修复和前后对照见下方原生堆内存一节。

工作树基线为 `1ea0cfc873c26d7c1e2ebbc50857978a2897e73f`。`lib/platform/semantic_model.dart` 的 SHA-256 为 `3c12f217dc4db210cbd8ce39d0546e684fd743bb502324d91f5fa789f580848c`。本轮已有文件差异 SHA-256 为 `12e565b0164eff877804c67ea62eb1e0121a77807c91a4654a25e65cd68ef223`，计算范围如下。

```sh
git diff -- lib/platform/local_models.dart lib/ui/app.dart test/inference_lifecycle_test.dart test/ui_test.dart integration_test/continuous_workflow_test.dart integration_test/indexed_search_test.dart integration_test/local_models_test.dart integration_test/model_flows_test.dart tool/manual_audio_demo.dart | shasum -a 256
```

## 取消等待中的查询

新查找、页面离开和资料库关闭均可结束等待嵌入的分页请求。录音暂停期间取消的查询会从待执行队列移除。模型就绪检查已开始时，检查结束后再次核对请求状态，已取消的请求不再读取模型路径。已经进入原生调用的任务仍串行运行到退出，由原有流程释放资源。外部适配器的迟到结果和错误由查找层接收，取消只记录一个终态，诊断不含原始查询。

- 主机回归在修复前阻塞至 300 毫秒超时。修复后，连续取消 96 条暂停中的查询，旧任务执行次数为 0，随后提交的查询可正常取得队列位置。根据独立评审补了两项回归，覆盖适配器收到取消信号后仍未返回，以及资料库关闭后调用者令牌可继续使用。
- 隔离 Android API 36 ARM64 Release 在模型就绪检查被测试夹具挂起时取消请求，本次测得从发出取消到收到结果为 16 微秒。放行检查后，模型路径读取次数为 0，随后仍完成关键词查找。回执同时记录 10,001 条摘要分 251 页遍历。该计时覆盖一次受控取消，双端真机端到端时延仍待实测。[Android 回执](android-release-search-cancellation.json)
- 主机实跑 56 条固定手记查询，普通页使用真实本地 BGE 与取消令牌。结果和排序回执逐字节一致。[手记查找基线](../2026-11-29-notebook-retrieval/README.md)
- 定向回归 56 项通过。全量 `bash tool/check.sh` 通过 81 项 Python、671 项 Flutter 测试和静态分析，另有 1 项 Flutter 测试跳过。搜索结果堆保留为 0/48。

```sh
flutter test --no-pub --reporter expanded \
  test/search_pagination_test.dart test/inference_queue_test.dart \
  test/operation_diagnostics_test.dart test/inference_lifecycle_test.dart \
  test/explicit_search_test.dart test/notebook_session_test.dart
python3 tool/run_isolated_validation.py --platform android --device emulator-5554 \
  --target acceptance --case search-paging --mode release --evidence /path/to/new-receipt.json
```

## BGE 原生堆内存

锁定的 Dart ONNX 绑定在初始化环境、从文件建会话和运行模型时创建 UTF-8 字符串。模型路径和日志标签随会话重开积累，输入输出名随模型调用积累。BGE 会话现在统一持有这些字符串及原生参数数组，重复调用复用数组，关闭时按会话、环境和内存的顺序释放。推理只请求参与向量生成的输出张量。桥接继续使用已打包的 ONNX C API，张量和模型元数据沿用锁定绑定。[ONNX Runtime C API](https://onnxruntime.ai/docs/api/c/struct_ort_api.html)

| macOS ARM64，真实 BGE | 修复前检出的泄漏 | 修复后检出的泄漏 |
| --- | ---: | ---: |
| 24 次查询，复用会话 | 57 块，1,920 字节 | 0 |
| 240 次查询，复用会话 | 941 块，30,112 字节 | 0 |
| 2,000 次查询，复用会话 | 未测 | 0 |
| 24 次查询，每次重建会话 | 未测 | 0 |

测试在语义 isolate 完全关闭后调用 macOS `leaks`，同时核对输入输出名、模型路径和日志标签。修复前两组均命中目标分配并使断言失败，修复后四组全部通过。扫描结果仅适用于这批运行，计时包含原生分配记录和向量校验。[前后对照回执](native-memory-comparison.json)

四条短查询和一条跨窗口长文本的 512 维向量与归档逐位一致，56 条手记查找的结果、排序和拒绝回执逐字节一致。原生失败测试覆盖损坏模型、错误输入维度、失败后用正确输入继续运行及重复关闭。独立评审发现并复核了分配失败和重复释放两项边界。[手记回执](../2026-11-29-notebook-retrieval/receipt.json)

隔离 Android API 36 ARM64 Release 断开默认网络后，用公开录音夹具完成本地转写和真实 BGE 检索，Dart 网络尝试为 0。运行结束后核对设备网络配置已恢复。主机堆扫描和 Android 功能验证已完成，双端真机长期内存和功耗仍待实测。当前 iOS 主机缺少 `iphoneos` SDK。[隔离 Android Release 回执](android-release-bge-native-memory.json)

定稿版本通过 `bash tool/check.sh` 的 81 项 Python、671 项 Flutter 测试及静态分析，另有 1 项 Flutter 测试跳过。搜索结果堆保留为 0/48。

主机复现需使用同一固定 BGE 模型子目录和随 Dart ONNX 包锁定的 macOS 动态库。对 24、240 和 2,000 次分别生成新的回执。重开场景额外传入 `--dart-define=NIANXIA_MEMORY_REOPEN=true`。

```sh
export DYLD_LIBRARY_PATH=/path/to/onnx-library-directory
MallocStackLogging=1 flutter test --no-pub --reporter expanded \
  --dart-define=NIANXIA_MEMORY_FIXTURE=/path/to/pinned-bge-model-directory \
  --dart-define=NIANXIA_MEMORY_LIBRARY=/path/to/libonnxruntime.1.15.1.dylib \
  --dart-define=NIANXIA_MEMORY_RUNS=240 \
  --dart-define=NIANXIA_MEMORY_OUTPUT=/path/to/new-receipt.json \
  docs/validation/2026-11-28-semantic-runtime/native_memory_probe_test.dart
```

## BGE 只读取首个 token 的输出

当前语义向量使用每个窗口首个 `[CLS]` token 的 512 个分量。会话先检查输出是 float32 且形状为 `[1, token 数, 512]`，再复制 2,048 字节到 Dart 持有的数组，随后释放 ONNX 形状和张量句柄。归一化及跨窗口累加仍按既有浮点顺序执行。原生错误回归覆盖错误张量类型、秩、向量宽度和空序列，并验证失败后可再次运行以及会话关闭后可读取已复制的结果。[ONNX Runtime C API](https://onnxruntime.ai/docs/api/c/struct_ort_api.html)

使用固定 BGE INT8、macOS ARM64 和同一 ONNX 动态库，独立进程交错运行三组前后对照。每轮先预热，再分别执行 12 次短查询和 12 次跨窗口嵌入。VM Service 在每个场景开始前重置 BGE isolate 的分配计数器。耗时中位数和 P95 分别来自每种实现的 36 次主机调用。[样本和源码摘要](cls-output-comparison.json) · [Dart VM Service 分配统计](https://github.com/dart-lang/sdk/blob/main/runtime/vm/service/service.md#getallocationprofile)

| 指标 | 修复前 | 修复后 |
| --- | ---: | ---: |
| 短查询每轮装箱 `double` 对象 | 167,484 | 31,302 |
| 跨窗口嵌入每轮装箱 `double` 对象 | 325,153 | 25,654–31,804 |
| 短查询中位耗时 / P95 | 5.12 / 8.40 ms | 4.93 / 6.43 ms |
| 跨窗口中位耗时 / P95 | 148.28 / 156.61 ms | 134.37 / 142.07 ms |

总堆字节与 List 类累计字节的初测波动较大，归档用装箱 `double` 对象计数衡量此次改动。该计数覆盖预热后 BGE isolate 的对象分配。五条向量样本与既有摘要一致，56 条手记查找回执逐字节一致。双端真机耗时、RSS 和功耗仍需实测。[手记回执](../2026-11-29-notebook-retrieval/receipt.json)

修复版连续运行 2,000 次真实查询，关闭后未检出原生泄漏。隔离 Android API 36 ARM64 Release 完成真实模型的离线转写和检索，Dart 网络尝试为 0。[原生堆和 Android 回执](cls-output-comparison.json)

全量 `bash tool/check.sh` 通过 81 项 Python、671 项 Flutter 测试和静态分析，另有 1 项 Flutter 测试跳过。搜索结果堆保留为 0/48。

```sh
export DYLD_LIBRARY_PATH=/path/to/onnx-library-directory
flutter test --no-pub --enable-vmservice --no-dds --reporter expanded \
  --dart-define=NIANXIA_MEMORY_FIXTURE=/path/to/pinned-bge-model-directory \
  --dart-define=NIANXIA_MEMORY_LIBRARY=/path/to/libonnxruntime.1.15.1.dylib \
  --dart-define=NIANXIA_CLS_PROBE_OUT=/path/to/new-receipt.json \
  docs/validation/2026-11-28-semantic-runtime/cls_allocation_probe_test.dart
```

## 连续查找复用同一个查询向量

标准与相近手记查找使用相同问句和 BGE 输入。语义 worker 可复用当前模型会话最近一次前台查询的向量，匹配模型路径、词表路径和清单摘要后再比较完整问句。每次请求继续通过适配器的模型就绪检查。槽位限定 10,000 个 UTF-16 单元，只留一个向量。新问句、文档嵌入和不保留会话的后台请求会清理或替换槽位。会话切换、内存回收、空闲 12 秒及关闭也会清理。记录匹配、日期和相似度门槛仍在存储 isolate 中执行。

真实模型回归验证返回向量的调用方修改不会影响下次查询，相同文本作为文档时计算独立向量。另在相同文件路径写入测试专用词表，切换代际后重新加载并得到不同向量。固定手记的标准结果和主动扩大结果分别核对 ID、顺序与原文摘录。原生堆对照用尾随空格交替构造两种原始输入，模型收到同样的 token，每次都执行原生推理。

Apple M4、固定 BGE INT8 和 ONNX Runtime 1.15.1。基线与新实现交错运行，每个场景各 36 次调用。计时从发给语义 worker 到收到向量，覆盖 isolate 通信。每组的向量摘要一致。 [原始样本与源码摘要](query-reuse-comparison.json)

| 场景 | 旧版中位数 / P95 | 新版中位数 / P95 |
| --- | ---: | ---: |
| 重复同一个查询 | 4.74 / 5.97 ms | 0.06 / 1.41 ms |
| 交替短查询键，执行原生推理 | 4.81 / 5.70 ms | 4.83 / 5.28 ms |
| 跨窗口文档 | 133.16 / 136.65 ms | 132.46 / 138.86 ms |

三轮重复查询的 worker 累计装箱 `double` 数从 5,666、25,654、9,253 降至每轮 542。基线在原生分配回归中超过预定上限，新实现通过。2,000 次交替查询键的原生堆检查在关闭 worker 后检出 0 个泄漏块。56 条标准和 44 条留出集的真实查找回执均与归档逐字节一致。真实设备的整页时延和功耗仍需实测。

完整分页入口另用 36 条手记和 3 个查询做配对测量。每次先执行标准查找，接着以原文本或尾随空格版本发起相近手记查询。尾随空格使缓存未命中，分词和关键词归一化后输入一致。预热后各取 36 次，含模型就绪检查、存储查询和首屏摘录。结果总数、ID、顺序、命中类型和摘录逐次一致。缓存未命中时中位数 / P95 为 10.12 / 14.21 毫秒，命中时为 1.46 / 3.04 毫秒。 [完整入口探针](query_reuse_page_probe_test.dart)

隔离 Android API 36 ARM64 Release 断网后，用公开音频夹具完成本地转写、标准查找和同词相近查找。后两次返回相同的首条记录和原文摘录。Dart HTTP 尝试为 0，运行器复核默认网络设置已恢复。

查找和推理生命周期专项通过 45 项。完整 `bash tool/check.sh` 通过 84 项 Python、689 项 Flutter 测试及静态分析，另有 1 项 Flutter 测试跳过。历史搜索结果堆保留为 0/48。完整分页探针单独通过静态分析和运行。

复用回归使用上方的 CLS 分配探针，额外传 `--dart-define=NIANXIA_ASSERT_QUERY_REUSE=true`。固定手记探针使用 `NIANXIA_VALIDATE_RELATED_FOR_ALL=true` 和 `NIANXIA_VALIDATE_RELATED_BGE=true`，使标准查询和扩大查找都从真实 BGE 取向量。 [手记探针](../2026-11-29-notebook-retrieval/README.md#问句提炼与手记留出集)

```sh
flutter test --no-pub --reporter expanded \
  --dart-define=NIANXIA_BGE_FIXTURE=/path/to/public-fixtures \
  --dart-define=NIANXIA_BGE_DYLIB=/path/to/libonnxruntime.1.15.1.dylib \
  --dart-define=NIANXIA_PAGE_COMPARE_OUT=/path/to/new-receipt.json \
  docs/validation/2026-11-28-semantic-runtime/query_reuse_page_probe_test.dart
```
