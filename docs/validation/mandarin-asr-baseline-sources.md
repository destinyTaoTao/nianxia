# 普通话 ASR 基线语料来源

2026-11-28 核对。选用 AISHELL-1 官方 `test` 划分的小样本，对同一批人声朗读录音运行念匣离线 ASR，作为可复查的字错误率（CER）基线。

## AISHELL-1

- **原始发布。** 北京希尔贝壳在 OpenSLR 发布的 AISHELL-1 为 SLR33。原始 `data_aishell.tgz` 含语音和转写，发布页标注 15G。作者论文 §2–4 记载，发布音频取自安静室内高保真麦克风，重采样为 16 kHz、16-bit WAV。录制方式为按给定文本朗读，涵盖财经、科技、体育、娱乐和新闻。原始 `test` 含 20 位说话人的 7,176 条录音，语料的训练、开发和测试划分按说话人隔离。[OpenSLR SLR33](https://openslr.org/33/) · [语料发布论文](https://arxiv.org/pdf/1709.05522) · [LDC 对同一母语料录制方式的说明](https://catalog.ldc.upenn.edu/LDC2018S14)
- **许可。** OpenSLR 许可栏与语料作者论文均标注 Apache 2.0，OpenSLR 正文另称 “The data is free for academic use.” 本仓库记录来源和评测证据，原始音频、转写用于本地评测。涉及重新分发或商用数据时，应向原始发布方核实两处表述的适用范围。[OpenSLR SLR33](https://openslr.org/33/) · [语料发布论文 §1](https://arxiv.org/pdf/1709.05522#page=1) · [Apache 2.0 许可全文](https://www.apache.org/licenses/LICENSE-2.0)
- **固定版本。** Hugging Face 的 `hf-audio/open-asr-leaderboard-multilingual-datasets` 说明 `aishell1_zh` 的 `test` 沿用 SLR33 的音频和转写。固定修订 `2a6022fd57eea78ca23a54ec4325644fe248edd6` 中的 `data/aishell1/zh_test.parquet` 为 1,136,270,149 字节。测试访问时，Viewer 对应的转换分支 Parquet 与该文件的 Git LFS SHA-256 一致，均为 `8ea99d4855129d8f813e8a309552aebcb0c57f36380053d20493957c3824ddd6`。[固定版本说明](https://huggingface.co/datasets/hf-audio/open-asr-leaderboard-multilingual-datasets/raw/2a6022fd57eea78ca23a54ec4325644fe248edd6/README.md) · [固定版本文件元数据](https://huggingface.co/api/datasets/hf-audio/open-asr-leaderboard-multilingual-datasets/tree/2a6022fd57eea78ca23a54ec4325644fe248edd6/data/aishell1) · [Viewer 文件元数据](https://huggingface.co/api/datasets/hf-audio/open-asr-leaderboard-multilingual-datasets/tree/refs%2Fconvert%2Fparquet/aishell1_zh/test)
- **小批访问。** 实测 Viewer `/rows` 返回总行数 7,176，单行提供 `file_name`、`text`、`duration` 与 `audio` 下载地址。首条音频的 Range 请求返回 HTTP 206 与 `RIFF/WAVE` 文件头。Viewer 分页接口未提供固定修订参数。复跑应以固定 Parquet 为溯源依据，并保存样本行号、文件名与输入摘要，以便校验后续小批获取的音频和参考文本。[试取一行](https://datasets-server.huggingface.co/rows?dataset=hf-audio%2Fopen-asr-leaderboard-multilingual-datasets&config=aishell1_zh&split=test&offset=0&length=1) · [Viewer 分页接口](https://huggingface.co/docs/dataset-viewer/en/rows)

SenseVoice 作者论文在 AISHELL-1 `test` 上报告 SenseVoice-S 的 CER 为 2.96%。这是论文整套测试的结果。念匣使用固定的 Sherpa ONNX INT8 权重，小样本分数受抽样和文本归一化影响。作者公开的训练集说明给出约 30 万小时及语言范围，未披露逐文件清单。训练样本是否与该测试集重叠无法核实，应把结果解读为公开基准上的回归证据。[SenseVoice 论文 §3.1](https://arxiv.org/html/2407.04051v2#S3.SS1) · [论文表 6](https://arxiv.org/html/2407.04051v2#S4.T6) · [念匣模型清单](../../assets/models.json)

## 备选与验收边界

Google FLEURS 的普通话配置为 `cmn_hans_cn`。母语者朗读人工翻译的维基百科句子，发布许可为 CC BY 4.0。固定修订 `70bb2e84b976b7e960aa89f1c648e09c59f894dd` 提供 `test.tsv` 和约 525 MB 的 `audio/test.tar.gz`，本轮测试了 Viewer 单行接口，返回 HTTP 500。SenseVoice 论文的 ASR 评估未列 FLEURS，训练集披露同样不足以核实样本级重叠。[Google 数据卡](https://huggingface.co/datasets/google/fleurs) · [固定版本测试文件元数据](https://huggingface.co/api/datasets/google/fleurs/tree/70bb2e84b976b7e960aa89f1c648e09c59f894dd/data/cmn_hans_cn) · [音频归档元数据](https://huggingface.co/api/datasets/google/fleurs/tree/70bb2e84b976b7e960aa89f1c648e09c59f894dd/data/cmn_hans_cn/audio) · [FLEURS 论文 §2](https://arxiv.org/html/2205.12446v1#S2) · [SenseVoice 论文 §3.1、§4.1](https://arxiv.org/html/2407.04051v2)

T14 的自然口述验收仍需至少 50 条面向念匣场景的样本，覆盖技术术语、混合语言、数字、否定、改口、静音和噪声，并逐例评审关键错误。检索质量需要独立的至少 30 条有答案标注查询和无答案样本，核验 Top-3 命中率目标 90%。荣耀 Magic8 和 iPhone 17 的录音、离线流程及实机性能也需分别验证。[T14 验收条目](https://github.com/destinyTaoTao/nianxia/issues/15) · [项目验收矩阵](2026-11-26-t14-automatic/acceptance-matrix.md) · [MVP 验收与性能预算](../mvp-design.md#7-验收与性能预算)
