# 中文检索基线语料来源

2026-11-28 核对。NoMIRACL 中文提供同一发布版本的查询、人工相关性标注和候选段落，可用约 9.3 MB 的下载量构建测试划分的公开检索基线。[NoMIRACL 发布论文](https://aclanthology.org/2024.findings-emnlp.730/) · [固定版本中文文件元数据](https://huggingface.co/api/datasets/miracl/nomiracl/tree/ecd08778d0426a5ca28ac99763b0c9ddc2c78e68/data/chinese?recursive=true)

## MIRACL 与 NoMIRACL

- **MIRACL 中文（`zh`）。** 母语标注员编写查询并判断维基百科段落与查询是否相关。中文语料来源为 2022-03-01 的中文维基百科快照，发布版含 4,934,368 个段落、1,246,389 篇条目。固定标注修订 `5be20db9509754dadad47689368639fcec739c00` 的中文 `dev` 有 393 条查询、3,928 条判断。官方固定全语料修订 `d921ec7e349ce0d28daf30b2da9da5ee698bef0d` 的中文目录包含 10 个 `docs-*.jsonl.gz` 分片，字段为 `docid`、`title` 和 `text`。[MIRACL 发布论文](https://aclanthology.org/2023.tacl-1.63/) · [官方语料说明](https://github.com/project-miracl/miracl#-corpora) · [固定 dev 查询](https://huggingface.co/datasets/miracl/miracl/resolve/5be20db9509754dadad47689368639fcec739c00/miracl-v1.0-zh/topics/topics.miracl-v1.0-zh-dev.tsv) · [固定 dev 标注](https://huggingface.co/datasets/miracl/miracl/resolve/5be20db9509754dadad47689368639fcec739c00/miracl-v1.0-zh/qrels/qrels.miracl-v1.0-zh-dev.tsv) · [固定全语料文件元数据](https://huggingface.co/api/datasets/miracl/miracl-corpus/tree/d921ec7e349ce0d28daf30b2da9da5ee698bef0d/miracl-corpus-v1.0-zh)
- **NoMIRACL 中文（`chinese`）。** 沿用 MIRACL 的维基百科段落，以 BM25、mDPR 和 mColBERT 融合选出的至多 10 个候选段落为单位逐一人工打标。每个 `relevant` 查询至少有一条 `1`，每个 `non_relevant` 查询的已判断候选均为 `0`。一个段落的标签仅适用于对应查询。正样本的 `dev` 查询沿用 MIRACL `dev`，`test` 查询沿用 MIRACL `test-B`。[NoMIRACL 论文 §3–4.1、附录 C](https://aclanthology.org/2024.findings-emnlp.730.pdf#page=3) · [固定版本数据说明](https://huggingface.co/datasets/miracl/nomiracl/raw/ecd08778d0426a5ca28ac99763b0c9ddc2c78e68/README.md)
- **许可。** MIRACL 作者的早期发布论文将数据集标为 Apache 2.0，官方主题和标注数据卡也标为 Apache 2.0。维基百科段落应遵守原文的署名与相同方式共享条件，中文语料快照早于 Wikimedia 于 2023 年切换 CC BY-SA 4.0，当时适用 CC BY-SA 3.0。NoMIRACL 当前数据卡和 GitHub 代码库标为 Apache 2.0，发表论文附录 B 则将 NoMIRACL 数据集明确标为 CC BY-SA 4.0。若需重分发，需核清作者标注与维基百科原文各自适用的许可。本项目将原始语料用于本地评测，仓库记录来源、标识符和结果。[MIRACL 早期发布论文 §2](https://arxiv.org/pdf/2210.09984#page=2) · [MIRACL 标注数据卡](https://huggingface.co/datasets/miracl/miracl) · [Wikimedia 许可变更说明](https://diff.wikimedia.org/2023/06/29/stepping-into-the-future-wikimedia-projects-transition-to-creative-commons-4-0-license/) · [NoMIRACL 数据卡](https://huggingface.co/datasets/miracl/nomiracl) · [NoMIRACL 论文附录 B](https://aclanthology.org/2024.findings-emnlp.730.pdf#page=15)

## 固定版本与访问

NoMIRACL 固定修订为 `ecd08778d0426a5ca28ac99763b0c9ddc2c78e68`。通过 HTTPS 直接下载下表文件即可。topic TSV 每行包含查询 ID 和文本，qrels TSV 每行包含查询 ID、占位字段、段落 ID 和二元相关性标签。段落为 gzip 压缩的 JSONL，字段同 MIRACL。以下 SHA-256 为实际下载字节的摘要。[固定版本文件元数据](https://huggingface.co/api/datasets/miracl/nomiracl/tree/ecd08778d0426a5ca28ac99763b0c9ddc2c78e68/data/chinese?recursive=true) · [发布方解析代码](https://huggingface.co/datasets/miracl/nomiracl/raw/ecd08778d0426a5ca28ac99763b0c9ddc2c78e68/nomiracl.py)

| 文件 | 字节 | SHA-256 |
| --- | ---: | --- |
| [corpus.jsonl.gz](https://huggingface.co/datasets/miracl/nomiracl/resolve/ecd08778d0426a5ca28ac99763b0c9ddc2c78e68/data/chinese/corpus.jsonl.gz) | 8,657,467 | `d09a33559280fe5e7b4a6ce9330ff9e261906d1ef4bf991ea8c02d309657f9fa` |
| [topics/test.relevant.tsv](https://huggingface.co/datasets/miracl/nomiracl/resolve/ecd08778d0426a5ca28ac99763b0c9ddc2c78e68/data/chinese/topics/test.relevant.tsv) | 39,712 | `6a2dee5462a2247a2b52c49f76cfe6cdef472466814b43210a36a5a1cbf66550` |
| [qrels/test.relevant.tsv](https://huggingface.co/datasets/miracl/nomiracl/resolve/ecd08778d0426a5ca28ac99763b0c9ddc2c78e68/data/chinese/qrels/test.relevant.tsv) | 221,468 | `f4864a8b3801e54c2caa4e0c11719284da823bf5b59cf8ae81981552af4bb253` |
| [topics/test.non_relevant.tsv](https://huggingface.co/datasets/miracl/nomiracl/resolve/ecd08778d0426a5ca28ac99763b0c9ddc2c78e68/data/chinese/topics/test.non_relevant.tsv) | 64,528 | `801868d6e5d8731ed53e0ebd34e70376bd353183b3609155381690dcf1bde100` |
| [qrels/test.non_relevant.tsv](https://huggingface.co/datasets/miracl/nomiracl/resolve/ecd08778d0426a5ca28ac99763b0c9ddc2c78e68/data/chinese/qrels/test.non_relevant.tsv) | 333,913 | `76a31e296e88a0fc7ac53f30bf78ac56e4428828f0c3334c4e1ad7e0d2c90ec0` |
| [topics/dev.relevant.tsv](https://huggingface.co/datasets/miracl/nomiracl/resolve/ecd08778d0426a5ca28ac99763b0c9ddc2c78e68/data/chinese/topics/dev.relevant.tsv) | 16,903 | `5b284a9aabf08bb2d1c88ed7ea276025c9d23846457c5350dc8d391b5e0d0a13` |
| [qrels/dev.relevant.tsv](https://huggingface.co/datasets/miracl/nomiracl/resolve/ecd08778d0426a5ca28ac99763b0c9ddc2c78e68/data/chinese/qrels/dev.relevant.tsv) | 94,264 | `c77ae7e0a18bbdea5544b7745273ee710e3d07d6b208e075e94a7db62f81859c` |
| [topics/dev.non_relevant.tsv](https://huggingface.co/datasets/miracl/nomiracl/resolve/ecd08778d0426a5ca28ac99763b0c9ddc2c78e68/data/chinese/topics/dev.non_relevant.tsv) | 51,292 | `2c1dc3303512ac316bbbbc7d7760fec8b7bf9b6d1a35ffcede2f46d5cc7ab8d0` |
| [qrels/dev.non_relevant.tsv](https://huggingface.co/datasets/miracl/nomiracl/resolve/ecd08778d0426a5ca28ac99763b0c9ddc2c78e68/data/chinese/qrels/dev.non_relevant.tsv) | 262,617 | `3b8471340f47b5aa2ce92214e5e182f51bce4c13c26a1fef958d953cff53729f` |

实测 MIRACL 标注和 NoMIRACL 的 Dataset Viewer `/parquet` 返回 HTTP 501，中文 `/rows` 请求返回 404。MIRACL 全语料 `zh/train` 的 `/rows` 和转换版 Parquet 可用，行接口报告 4,934,368 行。Viewer 行接口适合抽查段落，复跑以固定修订的原始文件为准。[NoMIRACL Parquet 接口](https://datasets-server.huggingface.co/parquet?dataset=miracl%2Fnomiracl) · [MIRACL 标注 Parquet 接口](https://datasets-server.huggingface.co/parquet?dataset=miracl%2Fmiracl) · [MIRACL 全语料单行接口](https://datasets-server.huggingface.co/rows?dataset=miracl%2Fmiracl-corpus&config=zh&split=train&offset=0&length=1) · [MIRACL 全语料 Parquet 接口](https://datasets-server.huggingface.co/parquet?dataset=miracl%2Fmiracl-corpus) · [Viewer 行接口说明](https://huggingface.co/docs/dataset-viewer/en/rows)

## 数据核对与结果边界

逐行核对固定 NoMIRACL 中文文件，段落文件有 37,599 行和 31,826 个唯一 ID。3,919 个重复 ID 的标题与正文一致。下表的“完整查询”要求每条已判断候选均能从该段落文件解析。发布方 loader 会跳过找不到正文的标注，可能改变指标的分母及实际候选池。论文表 1 报告的中文 `dev.non_relevant` 和 `test.non_relevant` 查询数分别为 1,085 和 1,381，复跑按固定文件的实际计数。[固定版本中文文件](https://huggingface.co/api/datasets/miracl/nomiracl/tree/ecd08778d0426a5ca28ac99763b0c9ddc2c78e68/data/chinese?recursive=true) · [发布方解析代码](https://huggingface.co/datasets/miracl/nomiracl/raw/ecd08778d0426a5ca28ac99763b0c9ddc2c78e68/nomiracl.py) · [NoMIRACL 论文表 1](https://aclanthology.org/2024.findings-emnlp.730.pdf#page=4)

| 划分 | 实际查询 | 标注行 | 缺正文的标注行 | 完整查询 |
| --- | ---: | ---: | --- | ---: |
| `dev.relevant` | 393 | 3,928 | 13 相关、19 不相关，涉及 21 条查询 | 372 |
| `dev.non_relevant` | 1,082 | 10,820 | 0 | 1,082 |
| `test.relevant` | 920 | 9,196 | 22 相关、41 不相关，涉及 43 条查询 | 877 |
| `test.non_relevant` | 1,375 | 13,750 | 0 | 1,375 |

- **候选池指标。** 有相关段落的查询可用于衡量在各自标注候选池中的 Top-3 命中率、MRR 或 nDCG。无相关段落的查询可用于衡量系统在同一池上的误返回率。池外段落对当前查询的相关性未知，把其他查询的段落合并索引后，不能把池外命中直接判为错误。候选池范围也限制了对完整语料召回和真正无答案查询的推断。[NoMIRACL 论文 §3–4.1、§10](https://aclanthology.org/2024.findings-emnlp.730.pdf#page=3)
- **模型训练重叠。** 念匣固定使用 Xenova 转换的 `BAAI/bge-small-zh-v1.5` INT8 ONNX。BGE 的 C-Pack 论文 §3.2 给出的中文训练来源含开放网页、Wiki Atomic Edits 和若干标注语料，公开清单未列 MIRACL 或 NoMIRACL。依据公开资料无法核定这一版本的训练样本与测试查询、标注或维基百科段落是否重叠。结果可用作固定公开数据上的回归基线。T14 仍需使用至少 30 条独立人工标注有答案查询检验 Top-3 ≥90%，另测无答案和冲突记录。[念匣模型清单](../../assets/models.json) · [Xenova 模型卡](https://huggingface.co/Xenova/bge-small-zh-v1.5) · [BAAI 模型卡](https://huggingface.co/BAAI/bge-small-zh-v1.5) · [C-Pack §3.2](https://arxiv.org/html/2309.07597#S3.SS2) · [MVP 验收与性能预算](../mvp-design.md#7-验收与性能预算)
