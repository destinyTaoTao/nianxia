# 中文交叉编码器重排模型来源

2026-11-29 核对。`BAAI/bge-reranker-base` 是约 2.78 亿参数的 XLM-RoBERTa 交叉编码器，主要支持中文和英文。BAAI 披露的中文训练来源包括 T2Ranking、mMARCO、DuReader、CMedQA-v2 和中文 NLI，并公开了 C-MTEB 重排结果。原始权重固定到 `2cfc18c9415c912f9d8155881c133215df768a70`，模型卡标注 MIT 并允许商业使用。Xenova 的固定快照将 BAAI 列为原始模型，量化转换仓库未单列许可字段或许可文件。分发前需核清转换产物的授权并随附原始版权与许可声明。[BAAI 固定模型卡](https://huggingface.co/BAAI/bge-reranker-base/blob/2cfc18c9415c912f9d8155881c133215df768a70/README.md) · [BAAI 模型文件元数据](https://huggingface.co/api/models/BAAI/bge-reranker-base/revision/2cfc18c9415c912f9d8155881c133215df768a70?blobs=true) · [FlagEmbedding 训练和评估](https://github.com/FlagOpen/FlagEmbedding/tree/master/research/reranker#fine-tune) · [MIT 许可文本](https://github.com/FlagOpen/FlagEmbedding/blob/master/LICENSE) · [Xenova 固定快照](https://huggingface.co/Xenova/bge-reranker-base/tree/280bcc27a84e0b898c251e06fddb25171bd9b101)

## 固定 ONNX 与分词器

Xenova 修订为 `280bcc27a84e0b898c251e06fddb25171bd9b101`。`model_quantized.onnx` 的发布配置记录 `QInt8` 权重、逐通道量化和 `reduce_range`。两个量化文件的 HEAD 请求从 Hugging Face 302 转向存储端并返回 HTTP 200，修订、大小和摘要响应头与发布元数据一致。`model_int8.onnx` 是同一快照中的独立产物，需按各自摘要固定。ONNX 的 SHA-256 取自发布端，分词文件及小配置逐字节复算。[固定修订文件元数据](https://huggingface.co/api/models/Xenova/bge-reranker-base/revision/280bcc27a84e0b898c251e06fddb25171bd9b101?blobs=true) · [量化配置](https://huggingface.co/Xenova/bge-reranker-base/blob/280bcc27a84e0b898c251e06fddb25171bd9b101/quantize_config.json)

| 文件 | 字节 | SHA-256 |
| --- | ---: | --- |
| [BAAI 原始 model.safetensors](https://huggingface.co/BAAI/bge-reranker-base/blob/2cfc18c9415c912f9d8155881c133215df768a70/model.safetensors) | 1,112,206,140 | `ced967c45fd1902eb92716c9ceeca7c95a936770ea9db611f5a841b926e33fbd` |
| [BAAI 原始 onnx/model.onnx](https://huggingface.co/BAAI/bge-reranker-base/blob/2cfc18c9415c912f9d8155881c133215df768a70/onnx/model.onnx) | 1,112,459,588 | `15b9a8c3da82eddf263df571281166e00e9308fe19d077084b642ebfcaf06d2b` |
| [onnx/model_quantized.onnx](https://huggingface.co/Xenova/bge-reranker-base/resolve/280bcc27a84e0b898c251e06fddb25171bd9b101/onnx/model_quantized.onnx) | 279,301,077 | `dd98f3e67837d23210a6b7550c08cced4f61845b940ac45be3565840a10f3244` |
| [onnx/model_int8.onnx](https://huggingface.co/Xenova/bge-reranker-base/resolve/280bcc27a84e0b898c251e06fddb25171bd9b101/onnx/model_int8.onnx) | 278,825,308 | `2059d8ef0b6e935b4845e11b38c9af9e9e2e7b91f69fc99efe03254e0a7da8d3` |
| [tokenizer.json](https://huggingface.co/Xenova/bge-reranker-base/resolve/280bcc27a84e0b898c251e06fddb25171bd9b101/tokenizer.json) | 17,098,079 | `48564c5c7d3fa64d85d95e65414a542385f88b0f128fd8d4163fd7a57f2be05c` |
| [sentencepiece.bpe.model](https://huggingface.co/Xenova/bge-reranker-base/resolve/280bcc27a84e0b898c251e06fddb25171bd9b101/sentencepiece.bpe.model) | 5,069,051 | `cfc8146abe2a0488e9e2a0c56de7952f7c11ab059eca145a0a727afce0db2865` |
| [tokenizer_config.json](https://huggingface.co/Xenova/bge-reranker-base/blob/280bcc27a84e0b898c251e06fddb25171bd9b101/tokenizer_config.json) | 443 | `a1d6bc8734a6f635dc158508bef000f8e2e5a759c7d92f984b2c86e5ff53425b` |
| [special_tokens_map.json](https://huggingface.co/Xenova/bge-reranker-base/blob/280bcc27a84e0b898c251e06fddb25171bd9b101/special_tokens_map.json) | 279 | `d5469a60db23249c7f8945013d78df30b44b6bf686c6bb4740f4223f77b1b535` |
| [config.json](https://huggingface.co/Xenova/bge-reranker-base/blob/280bcc27a84e0b898c251e06fddb25171bd9b101/config.json) | 782 | `b6575b9d5be20d6747417c8e20c5a0db1636356e0b6d422d7244c628423c4d4c` |

- **输入。** 固定快照的 `tokenizer.json` 是 XLM-R 的 Unigram 分词器，词表含 250,002 项。文本对格式为 `<s> query </s></s> passage </s>`，最大长度 512 token，含特殊 token。应固定查询与段落的次序、截断规则和实际长度预算，并按批次对齐填充和注意力掩码。[模型配置](https://huggingface.co/Xenova/bge-reranker-base/blob/280bcc27a84e0b898c251e06fddb25171bd9b101/config.json) · [分词器配置](https://huggingface.co/Xenova/bge-reranker-base/blob/280bcc27a84e0b898c251e06fddb25171bd9b101/tokenizer_config.json)
- **输出。** BAAI 的 ONNX 和 Transformers 示例读取分类头的 `logits`，每对文本一个相关性分数，越高越相关。Sigmoid 只把无界分数单调映射到 `(0, 1)`，排序等价，概率校准仍需独立证据。拒绝阈值须结合开发集的有答案命中和空结果比例确定。[BAAI ONNX 示例](https://huggingface.co/BAAI/bge-reranker-base/blob/2cfc18c9415c912f9d8155881c133215df768a70/README.md#usage-reranker-with-the-onnx-files) · [FlagEmbedding 打分说明](https://github.com/FlagOpen/FlagEmbedding/tree/master/examples/inference/reranker#using-flagembedding)

## 较小候选与验证边界

| 发布方模型 | 参数与量化文件 | 中文证据及边界 |
| --- | --- | --- |
| [Sentence Transformers mMARCO mMiniLMv2](https://huggingface.co/cross-encoder/mmarco-mMiniLMv2-L12-H384-v1/blob/1427fd652930e4ba29e8149678df786c240d8825/README.md) | 约 1.18 亿参数。发布方提供 [ARM64 QInt8 ONNX](https://huggingface.co/cross-encoder/mmarco-mMiniLMv2-L12-H384-v1/blob/1427fd652930e4ba29e8149678df786c240d8825/onnx/model_qint8_arm64.onnx)，118,620,017 字节，约为 BGE 量化文件的 42.5%。模型卡标注 Apache-2.0。 | 模型卡列出中文，训练语料是机器翻译的 mMARCO；中文念匣查询仍需实测。[语料发布方](https://github.com/unicamp-dl/mMARCO) |
| [Horizon Labs Multilingual Reranker Small](https://huggingface.co/Horizon-Labs/multilingual-reranker-small/blob/23139fec6f1f448cdf89a5ac2d2c6bf5e8c7b398/README.md) | 约 1.41 亿参数，发布方提供 [ONNX](https://huggingface.co/Horizon-Labs/multilingual-reranker-small/blob/23139fec6f1f448cdf89a5ac2d2c6bf5e8c7b398/onnx/model_quantized.onnx)，268,407,694 字节，约为 BGE 量化文件的 96.1%。模型卡标注 Apache-2.0。 | 发布方报告 MIRACL 中文和 T2Reranking；披露使用 MIRACL 训练划分，基于同源维基百科候选的结果需保留此限制。[发布方训练说明](https://huggingface.co/Horizon-Labs/multilingual-reranker-small/blob/23139fec6f1f448cdf89a5ac2d2c6bf5e8c7b398/README.md#training) |

- **移动端成本。** BGE 的 `model_quantized.onnx` 加 `tokenizer.json` 共约 296.4 MB，另有小配置和运行库。交叉编码器对每一个查询和候选的组合前向评分，候选数和实际 token 长度都会影响开销。若进入平台验证，应在同等候选和长度预算下测冷加载、热查询 p95、进程峰值内存和模型总占用。主机吞吐与模型文件大小均无法推定双平台真机表现。[交叉编码器重排说明](https://sbert.net/examples/sentence_transformer/applications/retrieve_rerank/README.html) · [念匣性能与验收预算](../mvp-design.md#7-验收与性能预算)
- **留出集。** 先排除既往评测及本轮开发集重叠的查询 ID 和段落 ID，用开发集冻结模型、token 长度、候选预算和拒绝规则，再运行此前未打开的留出集。BAAI 披露的 reranker 训练清单未列 MIRACL 或 NoMIRACL，公开资料仍无法核实样本级重叠。NoMIRACL 的结论适用于每个查询已人工标注的段落池；T14 的全库找回、冲突记录与真实笔记需要单独验证。[BAAI 训练清单](https://github.com/FlagOpen/FlagEmbedding/tree/master/research/reranker#fine-tune) · [NoMIRACL 论文](https://aclanthology.org/2024.findings-emnlp.730/) · [仓库现有语料边界](chinese-retrieval-baseline-sources.md) · [历次候选冻结](2026-11-29-chinese-ranking/README.md)
