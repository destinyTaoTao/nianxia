# 语音输入校验与推理关闭

覆盖 T14 中的录音完整性、离线转写、语音查询以及备份恢复的音频格式检查。[T14 验收矩阵](../2026-11-26-t14-automatic/acceptance-matrix.md)

- 录音保存、恢复、备份和转写共用一个 WAV 结构检查，使用产品现有的 16 kHz 单声道 PCM16 格式和两分钟上限。校验最多读取 4,120 字节的文件头，遇到短读或损坏直接报错。恢复仍可在明确要求修复时补写 RIFF 和 data 长度。
- 转写从校验时打开的同一描述符读取 PCM。输入损坏、尚未封口、静音或超过时长时在加载原生识别器之前返回，原音频文件保持可供核查。识别流创建失败时也会释放已创建的识别器。
- 关闭资料库后，等待模型文件校验的转写或嵌入任务会停止在原生推理之前。等待语义会话释放的转写也在等待结束时复查关闭状态。已经进入原生推理的请求由现有队列等待释放。

## 验证与性能

Apple M4 主机，轮流处理两条约 4.0 秒和 2.8 秒的既有合成夹具。两份输入的 Float32 PCM 与 Sherpa 原解码逐样本相等，三轮共 12 次真实 SenseVoice 调用前后文本指纹一致。录音文件头的 RIFF 长度被改为 0 时，旧转写仍返回文本，修复后拒绝且原文件字节不变。模型就绪期间关闭的两项回归也从失败变为通过。

热文件系统缓存下，批量检查 960 个独立的一秒录音文件，三轮中位耗时从 240.6 ms 降到 117.8 ms，约减少 51%。该数据只覆盖 WAV 结构检查。两条录音的 SenseVoice 转写中位耗时分别从 726.0 ms 变为 723.2 ms、594.8 ms 变为 593.1 ms。主机进程 RSS 在本轮运行后约为 755 MB，包含 Flutter 测试宿主及原生分配器。设备峰值内存、30 秒及两分钟转写性能、自然语音质量仍需独立验收。[原始样本与文本指纹](runtime-probe.json)

## 复现

真实模型测试使用 `assets/models.json` 固定的 SenseVoice 公开权重和词表。夹具目录还包含此前隔离验收使用的两条合成音频 `note.wav`、`query.wav`，摘要见原始样本。在 macOS 主机上可显式加载锁定的 Sherpa 插件动态库。

```sh
flutter test --no-pub --reporter expanded \
  --dart-define=NIANXIA_SPEECH_FIXTURE=/path/to/public-fixtures \
  --dart-define=NIANXIA_SHERPA_DYLIB=/path/to/libsherpa-onnx-c-api.dylib \
  docs/validation/2026-11-28-speech-runtime/speech_probe_test.dart
flutter test --no-pub --reporter expanded docs/validation/2026-11-28-speech-runtime/wave_probe_test.dart
flutter test --no-pub --reporter expanded test/pcm_wave_test.dart test/inference_lifecycle_test.dart test/recording_search_test.dart test/hold_recording_test.dart test/backup_v2_test.dart test/recovery_catalog_test.dart
bash tool/check.sh
```

## 复盘

- 保存时通过 WAV 校验只能证明当时的文件结构。转写前从同一描述符重验并读样本，避免把未封口或此后损坏的文件交给模型。
- 子任务的 Future 已被关闭取消时，底层 Future 仍可能恢复执行。回归在模型就绪之后检查是否实际访问了模型路径，覆盖只断言取消结果时遗漏的资源行为。
- 81 项定向回归通过，真实 SenseVoice 专项三项通过。基线为 `1ea0cfc873c26d7c1e2ebbc50857978a2897e73f`。新 PCM 模块 SHA-256 为 `b9e379ff0621a66fa68ccb23e553f5835a7aa0db3c2dbd6a7545c4f45164d1fa`。`git diff -- lib/data/capture_store.dart lib/data/pcm_wave_writer.dart lib/platform/local_models.dart test/inference_lifecycle_test.dart` 的 SHA-256 为 `74ca9cb8c89dbb0a96503a0ee13fa951a376f104d7f11e020a9add88b0eba9be`。
- `bash tool/check.sh` 通过 50 项 Python、551 项常规 Flutter 测试和静态分析，VM 堆回收专项保留 0/48 个历史搜索结果。Android ARM64 release APK 通过构建和静态检查，使用 Android Debug 签名。APK 为 51,794,209 字节，SHA-256 为 `658e0619a8ed20fe982d62f02cf18a8e4800bc44d154c0122ca69947256476cd`。
