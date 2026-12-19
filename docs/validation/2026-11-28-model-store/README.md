# 离线模型下载、校验与关闭

对应 T14 用户故事 11、27 和 28 中的离线模型准备。[T14 验收矩阵](../2026-11-26-t14-automatic/acceptance-matrix.md)

- 缺少某个模型时该能力返回不可用，其他能力可以继续独立检查。首次使用时校验落盘文件的大小和 SHA-256，进程内以文件大小、修改时间、状态变更时间和预期 SHA-256 判定是否可重用校验结果。
- 同一模型的并发调用共享下载完成结果。当前应用 isolate 内，指向同一版本目录的替换实例等前一次清理完成才使用暂存路径。进程中断留下的暂存目录在重试时清理。下载完成后用同目录原子重命名发布，最后一次取消检查与发布在同一个执行轮次内完成。会话关闭会等待已开始的下载清理。
- 大文件的完整 SHA-256 在工作 isolate 执行，仍从已写入的文件流读取。下载进度按整个百分点通知，写入仍保有背压。现有版本目录与 `.ready` 标记可继续使用。

## 复现与微基准

六个新增回归在修复前重现问题，修复后加上现有模型、会话和后台推理用例共 23 项通过。下载用例使用本地 HTTP 回环地址，文件位于临时目录。

Apple M4 主机上，使用 239,233,841 字节的合成权重文件、热文件系统缓存、空进程内校验缓存，各运行三次。冷校验总耗时中位数从 1.293 s 变为 1.155 s。2 ms 观察定时器的单轮最大间隔取中位数，从 4.390 ms 变为 3.901 ms。间隔是事件循环的观测值，真机 UI 帧与冷存储读取仍待实测。[原始数据](hash-probe.json)

```sh
flutter test --no-pub --reporter expanded test/models_test.dart test/notebook_session_test.dart test/inference_lifecycle_test.dart test/background_runtime_test.dart
flutter test --no-pub --reporter expanded docs/validation/2026-11-28-model-store/hash_probe_test.dart
bash tool/check.sh
```

## 复盘

- `bash tool/check.sh` 通过 50 项 Python、544 项常规 Flutter 测试和静态分析，VM 堆回收专项保留 0/48 个历史搜索结果。
- Android ARM64 release APK 通过构建及应用 ID、SDK 范围、备份与明文流量开关、内置模型清单和 v2 签名静态检查。产物使用 Android Debug 签名，大小为 51,794,209 字节，SHA-256 为 `39250747bed834ff8d502e6bfea5d380e85e1f908dbd06e047ad6f2d0b79b5aa`。
- 测关闭时先等关闭本身返回，再检查暂存目录，然后观察原下载调用的失败。直接等待下载失败会掩盖关闭提前返回的问题。
- 文件大小相同、预期 SHA 变化和两个实例共用暂存路径需要单独回归。单实例成功下载用例无法覆盖这些竞争。
- 同一路径的排队实例关闭时会等待前一实例退出。会话切换调用 `close()` 时会先取消所属下载，待在途写入和清理结束后返回。
- CDN 下载、真机休眠和网络重连、两端录音与语义检索仍待平台验收。

工作树基线为 `1ea0cfc873c26d7c1e2ebbc50857978a2897e73f`。本轮代码和回归的差异 SHA-256 为 `a784bb41a0f2fa38e6f9c4fdfd27933ed9baccf47e584b81b5449c89d2812bef`，计算范围为 `git diff -- lib/data/model_store.dart lib/platform/local_models.dart test/models_test.dart`。
