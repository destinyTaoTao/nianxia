# 念下 0.1.0（2）· RC4 发布交接

2026-12-20。Android ARM64 独立体验版已构建，未进入正式发布。检索实现与构建输入来自 `87370db`，包含设置与凭证校验 `d0d23aa`。打包工具见 `b5e7a75`。接手时以远程 `main` 及最新校验结果为准。

## 先看这里

- [检索对照与复现](README.md#出行编号计量与订票来源)涵盖 2,009 道文字问题、1,134 组语音和 260 组朗读对照。相对 `dd3e654` 只移除 4 道文字题、6 组语音的误返。标注的正确记录没有从已有前三结果中掉出。检索范围仍有盲点，尤其开放问题和同一笔记里的多笔费用。
- [公开中文对照](README.md#公开中文候选池)单列统计。人工标注的是百科段落相关性。前三命中由 641 提升至 654 / 877，原先命中的问题无丢失。但有 4 个相关段落从第三位退出前三，另有一题首个相关段落后移。无答案的误返从 1,282 增至 1,284 / 1,375。下一轮单独跟进面积归属与机场、车站、序数混淆。核对来源时可用“只看原词”。漏掉同义改写可主动“查找相近手记”。
- 主机使用 `bash tool/check.sh`。发布工具阶段通过 131 项 Python 测试、Flutter 静态分析、995 项 Flutter 测试。常规测试有一项依赖 VM Service 的条件跳过，随后独立运行通过，搜索结果残留 0 / 48。Android JVM 结果为 27 项通过，无跳过或失败。首次在手头开发目录跑回执时，正在补的“元素”测试先失败。已修正金额边界并在隔离工作树重跑完整门禁。
- iOS 发布准备工具按已提交的源码建立独立副本。离线解析后有 105 个依赖锁定条目与原件一致。临时副本通过 9 个 Swift 直接依赖、4 个 Pod、原生注册及锁文件检查。手工驱动配置探针只验证依赖，不代表 Xcode 构建或 iOS 真机通过。

## Android 交付与复现

已检查下列本地产物的摘要。试用包不上传 Git。它包含独立体验版、离线模型及许可、5 条合成体验手记、旧版本演示、离线试用记录表和说明。解压外层一次，在设置中导入模型和可选样例。表单在浏览器中独立运行，需主动保存进度。模型、录音、原始测试包、隐私资料和密钥均不入库。

| 产物 | 字节数 | SHA-256 |
| --- | ---: | --- |
| RC4 离线试用包 ZIP | 319292191 | `60a470150f3fa6c899c80e4b2cf3a881d343d0153885a9443f8a5cc50cdfafe6` |
| ARM64 体验 APK | 52384853 | `7639c174008a9e9532d579749cf0ccc5d5bb799d8bfeb3489016a89a7032b996` |
| ARM64 未签名 APK | 52376649 | `72c6605e84881d337597f7f5783b1686cd2b6c1d138e058c96af6e24752c5660` |
| ARM64 未签名 AAB | 43478504 | `601d6da5c655fe82aa96783701bdf7c717a4b43cc0588a230ab3d231055de75e` |

三件 Android 产物均有 7 个 ARM64 原生库。校验应用身份、调试签名与未签名状态、模型清单、权限及备份排除、16 KiB 加载段和敏感路径。未签名 APK 与 AAB 还核对了 DEX、原生库和 Flutter 资源。临时打包副本起初漏拷 `tool/check_android_bundle.gradle`，AAB 被拒绝。补齐原提交中的校验脚本后重新构建通过。

另用一次性测试证书在一次性源码副本执行 `python3 -B tool/android_delivery.py store --bundle`，APK 和 AAB 均通过签名及内容校验。该副本、密钥和测试签名包均已删除，未安装或上传。实际发行证书和渠道签名流程尚未验收。

### Android 16 隔离升级

使用本轮创建的 API 36 模拟器，仅安装独立的 `app.nianxia.nianxia.trial`。启用飞行模式、禁用 Wi-Fi，开始与结束时无默认网络。RC3 导入两套模型和合成备份，新增 5 条、跳过 0、冲突 0。再写入文字 `DEMO2026`，不清数据覆盖升级至 RC4。曾出现一次通过 ADB 读取旧 APK 的摘要不符，升级因此中止。设备端校验与主机重新读回均符合已知 RC3 摘要，重新通过旧包校验后才执行安装。装后设备端和主机端摘要均与 RC4 一致。

<img src="release/upgrade-result.png" width="23%" alt="升级后旧记录查询命中一条"> <img src="release/playback.png" width="23%" alt="旧录音正在原位播放"> <img src="release/retry.png" width="23%" alt="旧录音完成离线重新转写"> <img src="release/overnight.png" width="23%" alt="次日上午结束的事项，时长十二小时">

已核对检索命中一条、两条收藏、一次追加、原音波形与播放进度、合成样例重新转写完成、[两套模型就绪](release/offline-models.png)、[版本与备份提示](release/version.png)。日历核对页选择 12 月 21 日 21 时到 22 日 9 时，显示 12 小时，随后退出。没有写入系统日历。模拟器已关闭，本轮未安装正式应用。

## 下一次优先顺序

1. **先复查剩余误匹配。** 保留当前 2,009 个手记文字问题与标注，按[本轮回执](release/preservation.json)逐题复测。重点看[第三批](boundaries.json) n12、n13、n16、n17、n20 的具体营业时段和动作归属，n25、n26 的加工顺序，以及[交易问题](orders.json) n01、n06、n16、n20 的物品和收费归属。新问题在改规则前冻结。重点比较已进入前三的每个正确 ID、第一位、日期精确扫描、主动相近查找。出现丢失先暂停推送并查该题。不要用提高全局阈值掩盖问题。
2. **用实机走通一轮。** 先用可丢弃的隔离资料测试。优先 Magic8 和 iPhone 17。检查首页录音、下滑收起、暂停与继续、拒绝权限、来电、后台、超时、中断找回、编辑并发、导出再恢复、确认与取消日历事件和通知实际送达。核对 TalkBack、VoiceOver、键盘遮挡和大字。保持原生录音和密码备份的试验门禁。隔离验证只用独立测试包与受保护的 runner，正式应用及其数据不能拿来测试。
3. **补自然语音和长用证据。** 按 [T14 验收矩阵](../2026-11-26-t14-automatic/acceptance-matrix.md)维护样本来源。至少 50 条自然口述，独立保留 30 个以上找回问题及无答案近题。记录两端离线成功率、首录延迟、转写与检索 P95、内存和耗电，做两周试用。合成语音、公开朗读和百科段落不能替代这些证据。
4. **补 iOS 构建和签名。** 安装完整 Xcode 和 iPhoneOS SDK 后按[构建说明](../../../README.md)从干净提交重新准备 iOS 发布目录，完成真机签名归档和安装，核对权限、文件备份排除和系统快捷入口。当前主机只有 Command Line Tools，`xcrun` 找不到 `iphoneos` 与 `xcodebuild`。仅在临时副本中用 Flutter 工具代码验证依赖图，未生成可提交的 IPA。
5. **准备正式分发。** 确认渠道、发行主体、真实联系渠道和可公开访问的隐私政策，按渠道核对数据申报、模型许可和适用的备案要求。云整理保持默认关闭。需要单独授权的付费密钥验证、分发签名及商店提交均未执行。签名证书与凭证留在仓库外。使用 Android 交付工具时核对预期证书摘要，体验签名不可用于正式发布。

## 常用验证入口

在仓库根目录运行。Android 构建需 JDK 17、Android SDK、锁定版本的 Flutter 和 Gradle 依赖。以下命令不会提交到应用商店。

```sh
set -e
git status -sb
git fetch origin main
git rev-parse HEAD origin/main
flutter pub get --offline --enforce-lockfile
flutter test --no-pub test/search_field_evidence_test.dart test/search_quantity_scope_test.dart test/search_event_time_test.dart test/search_identity_evidence_test.dart test/search_value_binding_test.dart
bash tool/check.sh
python3 -B tool/android_delivery.py trial
python3 -B tool/android_delivery.py unsigned --bundle
```

仅暂存当前阶段已核对的产品代码、测试和必要说明。保留个人资料、离线模型、设备回执原件、签名材料和临时目录在仓库外。每阶段通过后推送到远程 `main`，并比对远程提交号。
