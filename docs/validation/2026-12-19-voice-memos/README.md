# 念下 0.1.0 试用验收

RC3 对应 [faecb9a](https://github.com/destinyTaoTao/nianxia/commit/faecb9a336fea758c8702d910045cf985906fb3a)。Android ARM64 已生成独立体验包。正式签名、完整 iOS 构建和目标手机验收尚未完成。以下内容均为测试样例。

## 从记录到回听

首次使用可以直接录音。中心圆键开始录音，方键停止并保存。下滑收起录音面板，暂停后可继续录进同一条记录。短句也可按住说话，上滑取消。点列表里的时长回听，拖动波形定位，前后跳 15 秒，点倍速切换 1、1.25、1.5、2、0.75 倍。点击正文进入详情。

<p>
  <img src="empty-light.png" width="31%" alt="首次启动，录音入口在底部">
  <img src="recorder-dark.png" width="31%" alt="展开录音面板，含计时、声音电平、暂停和停止">
  <img src="timeline-dark.png" width="31%" alt="时间线内回放，保留当前阅读位置">
</p>

「石墨」默认跟随系统。配色和明暗可以独立选择。小屏大字下，录音区保留文字标签，减少装饰。下图与上图均由 [Flutter 界面测试](../../../test/visual_test.dart) 生成，本次生成 56 张预览，这里选取 6 张。详见 [交互和配色说明](../../mvp-design.md)。

<p>
  <img src="home-glacier-light.png" width="31%" alt="冰川浅色时间线">
  <img src="palette-nebula-dark.png" width="31%" alt="星云深色外观选择">
  <img src="empty-large-light.png" width="31%" alt="320 宽、双倍字体的首次启动">
</p>

## 核对查找原文

多行清单的第六行或窄屏长标题中，原来的摘要可能在关键词出现之前就结束。用 320 宽、双倍字体和带全角字符的编号重现后，增加了[首尾字符可见性测试](../../../test/explicit_search_test.dart)。现在按实际字号和行宽决定是否省去部分前文。直接命中的文字只在原文上标出，保留大小写、连字符和组合字符。查询尚未提交或失败时，旧记录的标记仍对应上一次查找。

<p>
  <img src="keyword-dark.png" width="31%" alt="星云深色，保留两种不同的原文字形">
  <img src="keyword-large-light.png" width="29%" alt="冰川浅色、320 宽和两倍字号下，换行仍完整展示编号">
</p>

上图来自 Flutter 界面测试。下图均用 [cab2f2a](https://github.com/destinyTaoTao/nianxia/commit/cab2f2a6020d218e1fa94fd7b34dd62c276d3847) 的 Android 16 体验包在飞行模式下从普通入口操作。查「offline」直接命中「Offline」，改成「offline testing」后同一条手记仅标作近似匹配。点「写文字」新建六行测试记录，查「kb-512-v2」，系统字体调到 200% 仍能看到末行编号。点开可核对全部六行。

<p>
  <img src="api36-keyword.png" width="23%" alt="原文命中，保留 Offline 首字母大写">
  <img src="api36-similar.png" width="23%" alt="近似结果只显示核对提示">
  <img src="api36-keyword-large.png" width="23%" alt="Android 16 字体 200% 仍显示末行编号">
  <img src="api36-keyword-detail.png" width="23%" alt="点开可查看原始六行测试清单">
</p>

## 断网录音、确认查找和回放

下列 5 张截图与操作演示取自较早的 [dc2b67f](https://github.com/destinyTaoTao/nianxia/commit/dc2b67f5fc3466a37648e1f0e54f7053ac2af7cd) 普通体验包，使用 Android API 36 ARM64 模拟器。新版的模型整包导入和搜索提示见[交付 APK 复核](#交付-apk-复核)。应用 ID 为 `app.nianxia.nianxia.trial`，入口为 `lib/main.dart`。离线模型已就绪，飞行模式开启，Wi-Fi 关闭，无默认网络。电脑麦克风关闭，Android 模拟器的 `injectAudio` 接口输入 48 kHz 单声道合成中文。未替换应用内的录音、转写、检索、SQLite 或播放实现。

1. 点按录音，说「今天沿河走了一圈」。下滑收起，暂停，再继续说「傍晚再带相机去拍一张照片」。停止后先看到音频已保存，随后本地转写补齐正文。
2. 从顶部查找入口按住说「沿河走了一圈」。识别结果可编辑。点「查找」后只返回前一步的记录，结果标作近似匹配。点开回听，两段声音先后播放。
3. 用系统文件选择器把完整 ZIP 存至本机。校验 20 条测试记录对应的 11 个 WAV，文件集合与清单一致，逐项 SHA-256 相符。清除本轮静音试样后，测试时段内仅上面的录音新增一条，查询没有成为笔记。新 WAV 是 16 kHz、单声道、PCM16，共 122,880 帧，时长 7,680 毫秒。正文和原始转写均为「今天沿河走了一圈，傍晚再带相机去拍一张照片。」

<p>
  <img src="spoken-a.png" width="32%" alt="第一段声音正在写入">
  <img src="spoken-ab.png" width="32%" alt="收起后暂停，保留本次计时">
  <img src="speech-playback.png" width="32%" alt="详情回放，波形能区分两段语音">
</p>

<p>
  <img src="speech-query-editable.png" width="32%" alt="语音识别后待核对的查询文字">
  <img src="speech-query-result.png" width="32%" alt="确认查找后命中一条原始记录">
</p>

交付目录中的 49.2 秒演示保留原始录屏画面。音轨按画面时间后期同步，使用了备份中导出的 WAV 和输入查询时的合成语句。拖动波形期间静音。录音质量应以导出的文件为准。

### 输入环境及限制

原版 API 36 模拟器出现过 `pcm_readi` 超时补静音，部分注入时序还触发模拟器进程退出。上面的有声演示采用[已有工具](../../../tool/emulator_microphone.py)中的镜像摘要验证和私有副本准备逻辑，仅将虚拟音频缓冲倍数从 2 调到 8。没有改写 SDK 镜像，没有启用宿主收音。仅在回环地址使用需要鉴权的模拟器接口，应用开始采集后才输入合成语音。这个结果适用于该模拟器配置。真人口述、外部噪声、真机麦克风和扬声器音质仍需单独实测。

## 主机与交付产物

在仅含待交付代码的工作树中运行 `bash tool/check.sh`。112 项 Python 用例通过，静态分析无问题，Flutter 主套件 853 项通过。主套件中跳过的堆保留检查在独立 VM service 进程通过，48 个已完成查询对象剩余 0 个。Android 原生 JVM 单测 24 项通过。另用交付的 ZIP 运行[完整模型导入测试](../../../test/model_bundle_test.dart)，验证导入、重开和文件校验。两份 APK 和一份 AAB 均检查 ZIP 完整性和 7 个 ARM64 ELF 库的 16 KiB 加载段对齐。

| 产物 | 字节 | SHA-256 |
| --- | ---: | --- |
| 体验 APK，独立 ID，调试签名 | 52,253,913 | `8f3d9d4edebb3b406d1e0f7ca426dac9042ec8116e225ef637b03577362a1e98` |
| 正式 ID，未签名 APK | 52,245,705 | `f91491a7d4bd662f329b09c66930e3c14fb3a2d235001fb5ef61181f6a9af6f7` |
| 正式 ID，未签名 AAB | 43,330,153 | `000b095c65b432328b5eae22f2be0f43ceed22d55890b998e096d33e2baa218f` |
| 离线模型 ZIP，无需解压 | 263,573,888 | `1ea4d3438d847dba6987658541f8dc161acf2b072dd079b7932885a99580ab92` |

RC3 是本轮构建标记，包内版本仍为 `0.1.0`，版本号为 `1`。体验版显示「念下·体验」，应用 ID 为 `app.nianxia.nianxia.trial`。两份 APK 的麦克风、网络、网络状态和应用私有接收器权限符合预期。已核对清单禁用自动备份和明文网络，且不含隔离测试组件。

为排除用户主目录路径，交付脚本在独立临时目录重建了 Android 安装包与应用包。逐项解包扫描，未命中本机用户目录及常见私钥起始标记。三份产物的模型清单与仓库逐字节相同，应用程序的 ARM64 指令段相同。未签名 AAB 通过 bundletool 1.18.1 的 `validate`、配置及清单核验。此前还用一次性测试证书在较早的临时构建走完 APK 和 AAB 签名流程，验证了错误指纹、已签名文件冒充未签名包及新增未签名条目均被拒绝。测试证书和对应包在验证后移除，未使用正式密钥。

[模型打包工具](../../../tool/package_offline_models.py)从固定目录读取四份权重与词表文件，附带导入说明、模型清单和许可。两次打包的 ZIP 摘要相同。将整包留在本机，从「设置 → 离线模型 → 从文件导入」选择。在 Android 文件选择器中可长按该 ZIP 后点「打开」。

以上摘要只对应本次构建。安装试用仅选体验 APK。构建与签名方式见 [Android 交付](../../../README.md#android-交付)，模型文件单独下载或导入。体验包、自动测试包和正式包各有独立数据。普通入口使用兼容录音与未加密备份，原生后台采集和密码备份仍受验证开关控制。

### 交付 APK 复核

本次在 Android 15 上发现一个跨版本恢复问题。用同一段 7.68 秒的合成录音重新转写，原始转写和正文都没变，旧版仍会增加修订号。随后恢复早先导出的 20 条记录，就多了一份录音副本。两份备份在主机上分别正序和逆序恢复，修复前两次都是新增 1 条、跳过 19 条、冲突 1 条。

[重新转写](../../../lib/app/notebook.dart)现在只在正文或原始转写改变时增加修订号。两边都已完成识别、原始转写非空且相同的情况下，[恢复](../../../lib/data/restore_store.dart)只在比较时忽略旧版计数差异，保留设备上的修订号。正文、收藏、时间、关联与 WAV 仍须一致。未完成的转写继续使用原来的判断。针对[编辑与删除并发](../../../test/transcription_recovery_test.dart)、[原音或内容改变、追加关系与反向导入](../../../test/backup_v2_test.dart)增加了回归测试。原先的两份 Android 备份在主机上双向重试，均跳过 20 条，新增与冲突为 0。

#### RC3 的普通入口

在 Android 7.0、15、16 三个独立 ARM64 模拟器上，安装后读回 APK，分别与上表体验包的摘要核对。以下操作均通过普通入口在飞行模式下完成，确认没有默认网络。测试结束已还原各自的网络设置。

- **Android 15，16 KiB 内存页**　在全新模拟器导入旧版重新转写后导出的备份，新增 20 条。再导入重新转写前的原备份，新增 0 条、跳过 20 条、冲突 0 条。重新导出时按记录 ID 映射内部音频文件名，20 条记录的其余字段、父子关系和 11 份 WAV 的长度、摘要及字节全部相同。
- 从文件选择器长按模型 ZIP 导入两套模型。打开同一条 7.68 秒录音，点「重新转写」后回听，再次导出，所有字段包括修订号和内部文件名都没变。再导入原备份仍跳过 20 条。
- 把这条录音加入收藏后，恢复同一份原备份，新增 1 条、跳过 19 条、冲突 1 条。先前收藏的原记录仍在，副本未收藏。再次恢复时跳过全部 20 条。导出后核对 19 条未变、1 条只变了收藏、1 条副本仅重映射标识与音频名，12 份 WAV 内容完全匹配。
- **Android 7.0**　从 444ebc9 覆盖升级，两个模型都保留。重试 10.12 秒全静音输入后提示未检测到有效语音，保留可播放的原音。另一条 4 秒合成语音能重新转写并以 1.25 倍速回听。升级前、升级后、两次转写重试后的三份完整备份中，14 条记录全部字段与 7 份原音摘要一致。
- **Android 16**　从 cab2f2a 覆盖升级，保留冰川浅色和六行清单，时间线能播放暂停后继续录制的样本。升级前后分别导出并核对 21 条记录的全部字段以及 11 个 WAV 的 SHA-256。

<p>
  <img src="api35-before-retry-fix.png" width="23%" alt="修复前，仅因修订号改变就多出一份录音">
  <img src="api35-rc3-skip.png" width="23%" alt="修复后，导入同样两份备份，第二次全部跳过">
  <img src="api35-rc3-repeat-asr.png" width="23%" alt="真实离线模型转写完成后核对原文并回听">
  <img src="api35-rc3-conflict.png" width="23%" alt="真实收藏差异保留为两条，原记录仍是收藏状态">
</p>

下图依次是 Android 7.0 的静音重试和有声样本、Android 15 冷启动后在星云深色的收藏页拖动波形、Android 16 升级后的冰川浅色回放。

<p>
  <img src="api24-rc3-silence.png" width="23%" alt="静音重试失败仍保留原音">
  <img src="api24-rc3-voice.png" width="23%" alt="有效语音转写完成，1.25 倍速回听">
  <img src="api35-rc3-playback.png" width="23%" alt="星云深色下拖动波形定位">
  <img src="api36-rc3-playback.png" width="23%" alt="冰川浅色下在时间线播放暂停续录样本">
</p>

#### 此前的模型导入与兼容性验证

这一组截图和操作来自 [444ebc9](https://github.com/destinyTaoTao/nianxia/commit/444ebc9c8136f79f3fb1b69a22b3a00141f11902)。Android 7、15 和 16 均为隔离 ARM64 模拟器，未连接实体手机。三个环境都从安装位置读回 APK 计算 SHA-256，与该次构建的体验包一致。以下普通入口的手动操作与后面的自动用例分开统计。测试资料均为合成样本。只更改专用模拟器的网络设置，结束后核对已还原。

- Android 15（API 35，16 KiB）全新安装。飞行模式下，先误选一份笔记备份，应用拒绝并提示选择完整模型包。再从「按意思查找 → 从文件导入」选择配套 ZIP，未解压即可导入两套模型。重启后两套模型均就绪。旧的分组导入和上一版 ZIP 也已验证。
- 仍在 Android 15 断网状态，通过文件选择器恢复 API 36 导出的同一份笔记备份两次。第一次新增 20 条、跳过 0 条、冲突 0 条。第二次新增 0 条、跳过 20 条、冲突 0 条。再次导出时，[恢复过程](../../../lib/data/restore_store.dart)为 11 个 WAV 分配了新的本地文件名。按记录 ID 对照，除内部音频名外，全部字段和父子关系一致，每个 WAV 的字节、长度和摘要都相符。回听、重新转写两段语音，整句与原文一致。
- 在同一资料库中，查「Offline」直接命中正文，查「Offline testing」通过语义模型找到同一条记录。仅后者提示「近似匹配 1 条，请核对原文」。开启模型本身不会给直接命中的关键词加上近似匹配提示。
- Android 7（API 24）体验包从 [6d4f850](https://github.com/destinyTaoTao/nianxia/commit/6d4f850c1e729c2ac7259aa4c9c44907a15ebf4c) 经 dc2b67f 升级至 444ebc9。飞行模式下冷启动，原有两个模型均就绪。最后一次升级前后分别通过系统文件选择器导出，14 条记录全部字段及 7 个 WAV 的 SHA-256 逐项一致。时间线可切到 1.25 倍速播放，在详情页重新转写得到「给数据库建立索引，可以加快查询速度。」
- Android 16（API 36 原版镜像）从 dc2b67f 的体验包覆盖升级。断网冷启动后，冰川浅色外观、两个已就绪的模型和暂停续录的样本都已保留，可从时间线回听。升级前后分别经系统文件选择器导出，20 条记录全部字段和 11 个 WAV 的摘要逐项一致。

<p>
  <img src="api35-import.png" width="31%" alt="Android 15 在选择文件前提示长按整包">
  <img src="api35-models.png" width="31%" alt="Android 15 断网从文件导入后，两套模型均已就绪">
  <img src="api35-repeat-restore.png" width="31%" alt="Android 15 重复恢复 20 条全部跳过">
</p>

<p>
  <img src="api35-keyword.png" width="31%" alt="关键词命中时展示命中原文">
  <img src="api35-similar.png" width="31%" alt="语义近似时提醒核对原文">
  <img src="api36-after-update.png" width="31%" alt="Android 16 升级后回放暂停续录的同一条手记">
</p>

<details>
<summary>Android 7 升级后的回听与重新转写</summary>
<img src="api24-after-update.png" width="35%" alt="Android 7 中的倍速与原始转写">
</details>

### 大备份回归

主机和 Android 重负载任务同时运行时，超过 512 MiB 的往返测试曾触发 30 秒超时，单独复测约 29 秒。[回归用例](../../../test/backup_test.dart)现为 140 份两分钟 WAV 分配不同的尾部标记，按记录 ID 逐对比较整个文件，保留 60 条长文本。临时副本中故意取错另一条录音，断言能检出。新用例单独耗时约 17 秒，完整主机检查复跑通过。生产 SHA-256 校验和测试超时均未改变。

## Android 自动验收

[faecb9a 的九份回执](android-latest.json)均来自 API 36 Release 独立测试包。按提交分别保留历次复测，同一用例跨提交会重复出现。

- [断网记查](../../../integration_test/app_acceptance_test.dart)使用固定的 128,876 字节合成 PCM。端上模型完成转写，分别恢复识别前备份和重新转写前的备份，均跳过唯一的录音。核对了原音、转写、修订号、迟到的编辑和删除结果。语义查找与回放通过。连续操作用例也通过，两个场景的 Dart 网络尝试均为 0。
- 后台任务拒绝过期租约，未重放已提交的转写。恢复在准备好原音、事务中、提交后分别终止进程，重开时为 1、1、3 条，重试后均为 3 条。三个场景均核对了已编辑正文、32,044 字节原音、清理意图及幂等性。独立测试入口的备份矩阵也通过。
- 点按录音采样 20 次，另一次收起、暂停与继续。共核验 21 份 WAV。点按至首段 PCM 的 P95 为 459.2 毫秒，停止至可见保存反馈为 420.4 毫秒。两项均慢于下方较早的模拟器采样，不能据此推算真机延迟。
- 详情和编辑用例在深浅外观生成 28 张截图。回放、暂停定位、时间线播放、波形数据源、双向跳转边界、五档倍速以及系统键盘验证通过。

[500ffb1 的六份回执](android-search.json)覆盖显式查找、原文定位、语音查询、万条分页、断网记查和连续操作。对应关键词高亮修复后的 API 36 Release 独立测试包。

[444ebc9 的三份复测回执](android-model-import.json) 均为 API 36 Release。断网端到端场景完成本地转写、语义查找、回放、延迟编辑和删除检查。连续操作场景完成语音和文字追加、失败重试与删除确认。两者 Dart 网络尝试均为 0，运行器已恢复网络设置。单独的搜索交互场景检查确认查找、日期范围、重试及查询不写入手记，未要求断网。

[此前 43 份回执的选定指标](android-results.json) 按用例保留模式、测试 APK 摘要、断网条件和数值。全部使用 ARM64 独立包 `app.nianxia.nianxia.test`，测试前后均核对正式包不存在。每条回执的测试入口和运行标识独立，APK 摘要与体验包不同。只在要求断网的场景检验网络状态。

| 环境 | 覆盖 | 范围 |
| --- | ---: | --- |
| API 36 原版镜像，整包导入前 | 30 Release + 6 Profile | 18 条 Release 交互及离线场景，外观切换，录音生命周期，进程终止，导出恢复与受控备份 |
| API 35，页大小 16,384 字节 | 5 Release | 本轮兼容性阶段验证录音计时、离线记查、详情与回放 |
| API 24 | 2 Release | 本轮兼容性阶段验证离线记查和连续操作，预置并复核断网 |

API 35 和 24 的自动场景运行于最终波形增益调整之前。API 24 另用普通体验包完成了写文字、暂停继续、回听和从 API 36 迁入 ZIP。迁入新增 9 条、跳过重复 3 条、冲突 0 条，合并后 14 条记录、7 个 WAV 经核对保留。以上均为模拟器。

### 早期 43 份回执中的录音与资料完整性

- 普通录音达到写入中或原始记录已提交两个阶段时终止进程。重新打开分别恢复 1 条和 0 条，第二次打开没有重复恢复。语音查询被中断后没有查询记录、残留音频或自动重开麦克风。
- 恢复分别在备好媒体、事务中和提交后终止。第一次重开有 1、1、3 条，重试后都是 3 条。核验了原有编辑、音频字节、清理意图和幂等性。
- API 36 的深浅界面共 28 张详情测试截图覆盖原音回放、5 档变速、暂停拖动、时间线波形、跳转边界与系统键盘。两种外观下，双倍速实测进度比为 2.002 和 2.000。时间线测试检查 85 条连续记录的 3 页和 41 条收藏的 2 页。检索分页遍历 10,001 条的 251 页。
- 独立验证入口覆盖息屏采集、引擎重连、120 秒自动收尾与密码备份。自动收尾时原生计时 120,000 毫秒，音频有效时长 119,936 毫秒。主应用仍使用前台录音，密码备份仍关闭。请勿以这些用例替代普通入口或双平台真机验收。

### 早期 43 份回执中的计时边界

[录音测量](../../../integration_test/memo_capture_test.dart) 每个环境重复 20 次，再用第 21 条验证收起、暂停与继续。录音采集使用系统虚拟麦克风，未评估声音质量。[离线测量](../../../integration_test/app_acceptance_test.dart) 将合成语句重复 6 次，再放入不同的结尾组成 30 秒样本，20 次均验证首尾。检索先预热，以 20 个不同关键词查询 1,000 条合成记录。记录复用向量，结果用于延迟观察。

| P95，毫秒 | API 36 | API 35，16 KiB |
| --- | ---: | ---: |
| 点按录音到首段 PCM | 338.6 | 424.3 |
| 点停止到可见保存反馈 | 378.6 | 413.8 |
| 30 秒合成语音本地转写 | 2,295.8 | 2,511.3 |
| 1,000 条关键词首屏 | 2.0 | 1.4 |
| 1,000 条启用语义模型的首屏 | 9.9 | 7.2 |

API 36 另测一万条语料，同一关键词 20 次首屏 P95 为 91.6 毫秒，一次仅语义检索命中用时 46 毫秒。离线计时用例在 API 36 和 API 35 采到的进程 RSS 分别约为 566 MiB 和 569 MiB。以上数据受宿主负载影响，不能推断目标手机的峰值内存、续航、识别率或检索召回率。

### 复验方法

先运行 `bash tool/check.sh`。Android 使用专用测试模拟器，API 36 的名称为 `nianxia-acceptance-runtime`。按[断网场景的夹具说明](../2026-11-28-android-offline/README.md)准备固定模型与合成音频。以下命令要求预先设置该模拟器的序列号以及夹具目录，每次写入新的临时目录。录音、锁屏和备份都通过[受保护的运行器](../../../tool/run_isolated_validation.py)执行。

```sh
set -e
: "${ANDROID_SERIAL:?请指定专用模拟器}"
: "${MODEL_FIXTURES:?请指定验收夹具目录}"
results="$(mktemp -d)"
python3 docs/validation/2026-11-28-android-offline/stage_fixtures.py \
  "$MODEL_FIXTURES" --device "$ANDROID_SERIAL" --evidence "$results/fixtures.json"
for scenario in memo-capture offline-end-to-end offline-latency explicit-search continuous-workflow detail-edit local-jobs
do
  python3 tool/run_isolated_validation.py --platform android \
    --device "$ANDROID_SERIAL" --target acceptance --mode release \
    --case "$scenario" --evidence "$results/$scenario.json"
done
for scenario in restore-kill-prepared restore-kill-transaction restore-kill-committed backup-matrix
do
  python3 tool/run_isolated_validation.py --platform android \
    --device "$ANDROID_SERIAL" --target backup --mode release \
    --case "$scenario" --evidence "$results/$scenario.json"
done
```

## 其他设备交互

- 在本轮较早的体验构建上，用无账号、断网的 API 36 模拟器和 [Etar 1.0.57](https://f-droid.org/en/packages/ws.xsoh.etar/) 本地日历核对取消、保存和提醒。核对后手动在编辑器将提醒调到事件开始时，21:10 事件在息屏时收到系统通知。Android 交给系统编辑器后仍显示需要核对保存结果。不同日历应用可能调整默认提醒。
- 在 TalkBack 16.0 上使用触摸探索、滑动焦点与双击，检查录音、暂停、继续、保存和时间线内播放、调速、定位、收起。修复了展开播放时的焦点丢失。此处验证焦点与操作反馈，没有评价合成朗读音质。

### iOS 构建预检

在仅有 Command Line Tools 的主机，用锁定的依赖和本地 Flutter 工具生成了临时发布版 Swift 软件包。模拟开启 Swift Package Manager，排除开发插件后，`swift package --disable-automatic-resolution show-dependencies` 解析了八个本地插件和 FlutterFramework。ONNX Runtime 由 CocoaPods 提供，`pod install --deployment --no-repo-update` 后锁文件和安装清单一致。Swift 源码语法、Info.plist、隐私清单及 Xcode 工程结构检查通过。

SherpaOnnxC 是动态框架。Dart 在运行时查找其符号。使用实际 Flutter 与语音框架，分别为 iOS ARM64、模拟器 ARM64 和模拟器 x86_64 链接最小动态库。用 `nm` 确认两套依赖各自导出需要的 C 入口。用 `otool -L` 对照，默认保留语音框架，附加 `-dead_strip_dylibs` 后加载项消失。再显式引用 `_SherpaOnnxCreateOfflineRecognizer`，三个目标均恢复加载项。[共用配置](../../../ios/Flutter/Runtime.xcconfig)保留该引用和 `_OrtGetApiBase`，覆盖正式及隔离入口的六种配置。

此实验只测试链接器选项，没有编译完整 Runner，也无法据此判定特定 Xcode 的默认裁剪设置。本次在干净目录重试了两个入口的无签名构建，均因缺少 `xcodebuild` 中止，`iphoneos` SDK 不可用。iOS 完整编译、签名、运行和模型推理均待实测。

## 离线识别与检索质量

在 macOS ARM64 主机复测应用调用的 SenseVoice 和 BGE，使用这次交付包里的权重与词表。两类探针都记录到 0 次 Dart HTTP 客户端创建尝试。[逐组结果与固定输入摘要](quality-results.json) 不包含音频、逐条转写或用户数据。此次复测时的应用基线为 [f3d7742](https://github.com/destinyTaoTao/nianxia/commit/f3d77424aeaaf456bb9ca60ee748f99747b2aeef)。

**语音转写**　复用 [AISHELL-1 公开朗读基线](../2026-11-28-mandarin-asr/README.md) 的 60 条普通话样本，共 20 位说话人、317.69 秒。运行前核对清单和音频摘要，60 条规范化转写摘要与基线一致。904 个参考字符有 59 次编辑，字符错误率 6.53%。40 条完全一致，0 条为空。首次识别 777 毫秒，其余 59 次的 P95 为 1,257 毫秒。安静环境的朗读没有覆盖自然口述、环境噪声、技术术语和改口。涉及数字或金额应回听原音核对。

**检索**　用 [手记检索探针](../2026-11-29-notebook-retrieval/notebook_probe_test.dart) 逐组新建资料库，覆盖仓库已有的 26 组合成样本，共 1,021 条手记、1,519 条查询。普通查找和覆盖全部样本日期的查找逐条核对了前三条和结果数，全部一致。扩大查找一栏按每次查询都由用户主动点「查找相近手记」测量。

| 指标 | 默认查找 | 主动扩大 |
| --- | ---: | ---: |
| 单答案，目标进入前三 | 708 / 760 | 755 / 760 |
| 两条原文，均进入前三 | 93 / 98 | 98 / 98 |
| 主题相关但缺少所问事实，仍有候选 | 314 / 476 | 473 / 476 |
| 主题无关，仍有候选 | 6 / 185 | 112 / 185 |

后两项越低越好。样本包含多组价格、同工序不同物件及时间归属的难例，部分已用于开发。一次离线对照将最高未筛分数低于 0.65 的整组候选隐藏，单答案命中降至 632，双记录命中降至 90，近主题和无关误返回分别降至 265 和 0。该对照没有进入产品。当前保留默认检索规则，按实际命中提示近似匹配，显示原文和来源。以上数据只衡量已有样本的回归表现，仍需独立人工标注和目标机试用。

对默认查找中本应无答案而返回候选的 320 个问题，另按关键词折叠规则检查了整组原文。没有一条逐字包含完整查询，374 条候选均来自近似查找。本次界面调整只帮助核对来源，未改检索顺序或上述命中率。

**复验范围**　识别沿用公开基线的命令与计分方法。检索沿用手记检索探针，指定 `NIANXIA_BGE_FIXTURE` 和 `NIANXIA_BGE_DYLIB`。将 `NIANXIA_MEASURE_ANSWER_EVIDENCE`、`NIANXIA_VERIFY_DEFAULT_CONFIRMATION`、`NIANXIA_VALIDATE_RELATED_FOR_ALL`、`NIANXIA_VALIDATE_RELATED_BGE` 都设置为 `true`。每组用 `NIANXIA_NOTEBOOK_PROBE_INPUT` 指定输入，`NIANXIA_NOTEBOOK_PROBE_OUT` 指定新的输出文件。结果摘要的 `file` 以 `docs/validation` 为根。物件付款首组需先套用[冻结的五个编号映射](../2026-11-30-search-workpiece-payment/blind-freeze.json)，保持问题和标注内容不变。首轮直接使用原编号时，探针因答案条数与编号类别不符而中止。修正输入后核对了映射前后的两份固定摘要并重跑通过。按 `confirmedUnfiltered` 和 `related` 计分，分别要求单条或两条标注都在前三。无答案按是否返回任意候选计数，分组边界见逐组结果。

## 公开发布前

按 [#15 验收矩阵](../2026-11-26-t14-automatic/acceptance-matrix.md) 继续核对荣耀 Magic8 和 iPhone 17 上的安装升级、离线录音、系统中断、日历提醒、备份排除、数据恢复、读屏、性能和温升。还需要 50 条自然口述、30 条人工标注检索、两周试用和正式发布签名。可选云整理保持默认关闭，本轮没有进行真实付费调用。
