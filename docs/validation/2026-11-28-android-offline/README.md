# Android 断网与本地模型验收

在独立 API 36 ARM64 AVD 安装 Release 测试包 `app.nianxia.nianxia.test`，使用实际 SenseVoice、BGE、SQLite 和 Android 播放器。四个模型文件共 263,562,669 字节，在宿主和设备分别核对仓库固定 SHA-256。录音和语音查询由两条普通话合成 PCM 夹具输入。分别约 4.03 秒和 2.77 秒，具体帧数及摘要已归档。正式包在该 AVD 中前后均未安装，验收结束后关闭专用 AVD。[固定模型清单](../../../assets/models.json) · [夹具摘要](fixtures.json) · [安装包核对](installed-apks.json)

## 系统断网闭环

- 初始默认网络存在，飞行模式关闭，虚拟 Wi-Fi 已禁用。受保护 runner 打开飞行模式，查询到系统无默认网络后再启动应用。应用内没有创建 Dart HTTP 请求。飞行模式和 Wi-Fi 设置与原值一致，默认网络在恢复后重新出现。首跑刚恢复设置时曾观察到默认网络尚未就绪。[系统状态](network.json)
- 保存录音后才执行转写，样本转写耗时 871 ms。文字关键词找到来源。语音查找使用第二条夹具，同一个转写词经关键词路径无结果，BGE 路径返回来源记录且首条类型为语义匹配，没有降级。无关问题也在未降级时返回空结果。
- Android 播放器走到完成状态。真实转写结果在写回前被测试暂缓，期间编辑原文或删除记录。编辑保留，删除记录、音频和查找结果均未重新出现。进程采样峰值 RSS 为 522,133,504 字节。[断网用例回执](offline-release.json)

## 10,000 条合成记录的单次运行

[后续关键词候选投影对照与复验](../2026-11-28-keyword-ranking/README.md)

另一个 Release 用例从固定向量创建合成数据，使用一个真实模型向量重复填充 10,000 条记录，然后测量实际索引与分页路径。20 次关键词请求均为全命中场景，每次首批 40 条。语义请求验证关键词无命中且 BGE 返回语义结果。该用例没有切换系统断网，应用内禁止创建 HTTP 客户端。[性能回执](performance-release.json)

| 指标 | 本轮观测 |
| --- | ---: |
| 索引准备 | 24.36 秒 |
| 关键词首批 P95 | 328 ms |
| 原生模型语义首批 | 51 ms，单次 |
| 性能用例采样峰值 RSS | 262,131,712 字节 |
| 源数据库和音频体积 | 169,154,584 字节 |
| 派生及临时体积 | 87,628,920 字节 |

## 复现与复盘

使用 [Android 独立运行配置](../2026-11-28-android-runtime/README.md) 中的专用 AVD。夹具目录下按模型标识与版本放置四个模型文件，另放 `note.wav`、`query.wav`。两条语音可按 [仓库夹具说明](../../../README.md) 生成，宿主语音版本可能影响样本字节及模型输出。

```sh
python3 docs/validation/2026-11-28-android-offline/stage_fixtures.py /path/to/public-fixtures \
  --device emulator-5558 --evidence /path/to/fixtures.json
python3 tool/run_isolated_validation.py --platform android --device emulator-5558 \
  --target acceptance --case offline-end-to-end --mode release --evidence /path/to/offline.json
python3 tool/run_isolated_validation.py --platform android --device emulator-5558 \
  --target acceptance --case performance --mode release --evidence /path/to/performance.json
bash tool/check.sh
```

关键词和语义流在相同查询词下分别断言，可以发现语义降级后仍靠关键词产生结果的误判。系统网络恢复分为设置复原和默认路由重新建立，本轮分别读取。播放器完成由系统接口报告，启动参数关闭宿主声音输出。真机自然语音、中文检索质量、来电／锁屏、功耗和日历仍待系统实测。iOS 与双端目标手机验收见 [T14 验收矩阵](../2026-11-26-t14-automatic/acceptance-matrix.md)。

主机门禁 `bash tool/check.sh` 退出码为 0。Python 63 项通过，Flutter 593 项通过、1 项跳过，静态分析无问题，另行执行的搜索结果回收用例观测到 0/48 个结果留存。夹具工具针对非模拟器设备和不存在的回执目录分别验证了拒绝行为。

工作区基线提交为 `1ea0cfc873c26d7c1e2ebbc50857978a2897e73f`，Release 验收使用含本地改动的工作区。验收用例 `git diff -- integration_test/app_acceptance_test.dart` 的 SHA-256 为 `c3c402a69ae59af9f1b030929f203622ecb087ff51d16bc3b2a87e709b204218`，归档夹具脚本的 SHA-256 为 `56624fdd6198d34d9fffac0c5c5fd85b0159ee64316041fb632faecd7fcf5b4f`。
