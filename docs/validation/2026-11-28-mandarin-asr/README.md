# 真人普通话朗读转写基线

在 Apple M4、macOS 26.5.1、Flutter 3.47.9 上，通过念匣正常的 `LocalModels.transcribe` 调用项目锁定的 SenseVoice INT8 ONNX 权重。Sherpa 插件为锁文件中的 2.0.1，识别配置为单线程 CPU、自动语言识别、启用逆文本规范化。模型文件在运行前由实际 `ModelStore` 验证。整个过程使用独立样本目录，报告只存样本标识、摘要、耗时和错误计数。[真实推理入口](../../../lib/platform/local_models.dart) · [固定模型清单](../../../assets/models.json)

在 AISHELL-1 官方测试集的 7,176 行中，以 `floor((2 × i + 1) × 7176 / 120)` 选取固定的 60 行，`i` 从 0 到 59。样本实际覆盖 20 位说话人，每位 3 条，音频总长 317.69 秒，单条 2.47–10.36 秒。小批获取前后核对镜像修订和 Viewer 使用的 Parquet 摘要，记录逐条 WAV SHA-256。语料是安静环境下的人声朗读。[来源、许可与版本](../mandarin-asr-baseline-sources.md) · [OpenSLR SLR33](https://www.openslr.org/33/)

## 计分与观察

对参考和转写都做 Unicode NFKC 与大小写折叠，然后去除空白和 Unicode `P*` 标点。以全部样本的 Levenshtein 字符编辑数除以全部参考字符数计算 CER。潜在的数字转换、异体字、术语和否定差异仍参与计分。评分拒绝缺失、重复或音频摘要错配的结果。

两轮独立获取的语料清单逐字节一致，60 条转写原文也逐条一致。规范化后 40 条完全一致、0 条为空。904 个参考字符对应 59 次编辑，CER **6.53%**。抽查错误样本发现中文数词与阿拉伯数字的写法差异、专名错认，以及第 1614 行的金额数量级错认。金额错误说明需要独立检查数字、单位和语义，单一 CER 无法表达这些错误的后果。[逐条摘要与两轮原始指标](host-comparison.json)

| 主机观测 | 首轮 | 复跑 |
| --- | ---: | ---: |
| 首次转写 | 758 ms | 729 ms |
| 后 59 次转写 P50 | 831 ms | 835 ms |
| 后 59 次转写 P95 | 1,263 ms | 1,250 ms |
| 50 ms 间隔采样峰值 RSS | 773.4 MiB | 774.0 MiB |
| 总转写耗时／总音频时长 | 0.168 | 0.168 |

表中 P95 取排序后的 nearest-rank 值。两轮探针均记录到 0 次 Dart HTTP 客户端创建尝试，运行前的数据下载另行执行。

SenseVoice 作者论文已在完整 AISHELL-1 测试集报告结果。该 60 条样本用于已知公开基准上的回归，公开资料不足以核实训练样本的逐条重叠。本轮不与论文的整套跑分做直接前后对照。[SenseVoice 论文 §3.1](https://arxiv.org/html/2407.04051v2#S3.SS1) · [SenseVoice 论文表 6](https://arxiv.org/html/2407.04051v2#S4.T6)

## 复现

下载使用公开 Viewer，单独放在项目 `build` 下的全新目录。Flutter 探针开始前校验音频摘要。该探针记录其 Dart 区域的 HTTP 客户端创建尝试，模型和语料事先本地准备。计时只覆盖 `LocalModels.transcribe`，包含每条识别器初始化、音频校验、解码与释放。各文件已读过以校验摘要，系统文件缓存可能为热。进程 RSS 包含 Flutter 主机测试进程与原生库，不代表 Android 或 iOS 应用峰值。

```sh
python3 tool/benchmark_mandarin_asr.py stage /path/to/new-corpus
export DYLD_LIBRARY_PATH=/path/to/sherpa-library-directory
flutter test --no-pub --reporter expanded \
  --dart-define=NIANXIA_ASR_CORPUS=/path/to/new-corpus \
  --dart-define=NIANXIA_SPEECH_FIXTURE=/path/to/pinned-model-root \
  --dart-define=NIANXIA_SHERPA_DYLIB=/path/to/libsherpa-onnx-c-api.dylib \
  docs/validation/2026-11-28-mandarin-asr/asr_probe_test.dart
python3 tool/benchmark_mandarin_asr.py score /path/to/new-corpus /path/to/host-asr.json
bash tool/check.sh
```

完整主机门禁退出码为 0。Python 66 项、Flutter 604 项通过，另有 1 项 Flutter 跳过。静态分析通过，堆回收专项观测到 0/48 个历史搜索结果留存。

T14 自然口述与质量门槛仍需面向灵感记录的独立真实样本，覆盖技术术语、混合语言、数字、环境噪声、否定和改口。至少 30 条独立标注的语义查找、无答案判断、以及真实设备上的耗时与能耗分别需要实测。[T14 验收矩阵](../2026-11-26-t14-automatic/acceptance-matrix.md)

工作树基线为 `1ea0cfc873c26d7c1e2ebbc50857978a2897e73f`。取样和评分脚本 SHA-256 为 `74c0b363cc9b673f468d5c85210c7e1ea1cf20fef2a6f765e5363c50e4b3ee82`，Flutter 探针 SHA-256 为 `d3c567fcaeee94348c93ec1496f1bd539c29958162e4cf597917043916462a1d`。正式推理运行于 ARM64 Flutter 测试宿主。
