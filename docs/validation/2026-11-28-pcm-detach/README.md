# 普通录音 PCM 订阅收尾

录音控制器请求解除 PCM 订阅后，继续排空已接收的写入并封口 WAV。订阅清理的异步错误由原来的诊断通道记录，只使用清理阶段、错误枚举和耗时。物理麦克风释放仍以设备回执为准，录音保存以 WAV 核验和 SQLite 提交为准。[控制器实现](../../../lib/platform/capture_controller.dart)

| 注入场景 | 修复前的表现 | 回归实际核对 |
| --- | --- | --- |
| 设备已确认停止，PCM 订阅取消报错 | `finish()` 抛出异常 | 录音保存一次，验证 100 ms 和全部 PCM 样本字节，释放设备占用。 |
| 设备未确认停止，PCM 订阅取消一直等待 | 两秒内无法结束收尾 | WAV 已封口并列入恢复，源库没有新记录，继续持有设备占用。随后设备确认停止，重试提交一次，即使订阅取消回执仍未到达。 |
| 明确丢弃，PCM 订阅取消报错 | 已写入丢弃意图，但清理流程报告失败 | 丢弃终态、草稿和日志清理、源库记录数和设备占用均符合预期。 |

三个用例先复现失败，再进入 72 项定向测试并全部通过。流程使用受控麦克风、真实 Dart 流、WAV 文件和 SQLite。[回归用例](../../../test/capture_release_safety_test.dart)

## Android Release 验收

专用 API 36 ARM64 模拟器在系统默认网络断开后运行独立测试包。公开普通话夹具经 `DeviceMicrophone` 的平台接口进入普通录音路径，保存的 128,876 字节 PCM 逐字节等于输入，记录时长校验通过。随后本地转写、关键词和语义查找、播放完成和延迟写回断言通过。安装包 SHA-256 与回执一致，测试后关闭专用模拟器。Android 输入来自公开音频夹具，订阅异常由主机测试注入。真机麦克风、平台中断和设备释放仍待双端实测。[设备回执](android-offline.json) · [公开夹具与模拟器配置](../2026-11-28-android-offline/README.md)

## 复现

```sh
flutter test --no-pub test/capture_release_safety_test.dart --plain-name 'PCM 取消'
flutter test --no-pub test/capture_release_safety_test.dart test/capture_controller_test.dart test/recording_search_test.dart test/hold_recording_test.dart
bash tool/check.sh
python3 tool/run_isolated_validation.py --platform android --device emulator-5558 \
  --target acceptance --case offline-end-to-end --mode release --evidence /path/to/offline.json
```

完整主机门禁退出码为 0。Python 63 项、Flutter 600 项通过，Flutter 另有 1 项跳过。静态分析无问题，堆回收专项观测到 0/48 个历史结果留存。

当前工作树基线提交 `1ea0cfc873c26d7c1e2ebbc50857978a2897e73f`。`git diff -- lib/platform/capture_controller.dart test/capture_release_safety_test.dart integration_test/app_acceptance_test.dart` 的 SHA-256 为 `7f8e62eabadd6bf43577bb9ff4408d15eda66f9d371321ba6339636b320f2473`。[原始录音移动协议](../2026-11-28-capture-move/README.md)
