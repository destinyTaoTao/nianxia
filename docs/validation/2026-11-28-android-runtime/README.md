# Android 独立运行验收

Android Emulator 37.2.13.0，API 36 Google APIs ARM64，macOS 26.5.1 Apple M4。只在为本次创建的独立 AVD 安装 `app.nianxia.nianxia.test`。三份回执均验证该 APK、一次性运行标识、用例名和通过结果，另外从设备核对安装包的 SHA-256。正式包在专用 AVD 中前后均未安装。日常 AVD 仅核对包身份和启动状态，未安装、启动或改动其中的应用和数据。验收结束后关闭本次创建的 AVD。[T14 验收矩阵](../2026-11-26-t14-automatic/acceptance-matrix.md) · [安装包摘要核对](apk-checks.json)

## Release 运行结果

后续复验覆盖系统断网、真实本地模型和 10,000 条资料性能。[Android 断网与本地模型验收](../2026-11-28-android-offline/README.md)

| 用例 | 观察结果 |
| --- | --- |
| 首页和收藏 | 系统键盘真实弹出，保存按钮避让键盘，切换浅色及两倍字体。85 条记录分 3 页，41 条收藏分 2 页。编辑返回 1 条局部更新，原游标续页顺序正确。[回执](continuous-home.json) · [真实系统键盘截图](android-ime.png) |
| 搜索分页 | 10,001 条合成记录分 251 页完整返回。按实际原文核对末页摘录，源记录更新后验证旧游标失效。首批 109 ms，完整分页 296 ms，最大页面 23,968 字节。单次模拟器采样涵盖关键词查找。[回执](search-paging.json) |
| 密码备份 | 原生 age 加密与认证恢复，3 条记录和追加关系正确，32,044 字节合成原音 SHA-256 一致。尾部损坏拒绝，重复恢复跳过相同内容。使用实验适配器的独立测试包。[回执](backup-matrix.json) |

Release 没有注册 Flutter integration_test 的截图插件，本轮把 `nativeScreenshots` 记为 0。表中的键盘图由独立 AVD 的 `adb screencap` 取得，属于首页用例，显示实际系统 IME 和正常字号。两倍字体和切换浅色有应用内控件断言。正文由测试注入，中文输入法候选与校对仍需实测。

## 启动与验收复盘

- 前四次崩溃报告在 `NetsimWifiForwarder::init` 连接网络模拟器时显示系统启动线程阻塞，由 hang detector 结束。即便独立 netsim 实例也复现退出 139。关闭本次 AVD 的虚拟 Wi-Fi、蓝牙及 UWB 后冷启动成功，观察值 26.463 秒。多项参数同时改动，单一参数的影响待独立验证。[Android 模拟器命令行参考](https://developer.android.com/studio/run/emulator-commandline) · [网络模拟参考](https://developer.android.com/studio/run/emulator-networking-advanced)
- 两次 Profile 驱动在 Dart VM 阶段丢失连接，收尾包查询也收到 `adb: device offline`。Release 从应用内结果提供器读取本轮回执，三条通过均来自真实设备进程。
- runner 只对明确的 ADB 暂时离线重试只读包元数据，保留主任务、网络恢复、包元数据与临时 APK 清理的失败。模拟器身份检查通过才会进入断网步骤，恢复网络前也重新核对身份。回执设置成功链接后若仅临时目录清理失败，将报告清理异常并保留已发布回执。
- `bash tool/check.sh` 通过 63 项 Python 测试、593 项 Flutter 测试、静态分析和堆回收专项。runner 回归覆盖只读重试、保留多重失败、设备身份变化时拒绝网络写操作，以及已发布回执的清理异常处理。

## 复现

在独立 `ANDROID_AVD_HOME` 用 `avdmanager` 新建 `nianxia-acceptance-runtime`，使用 `system-images;android-36;google_apis;arm64-v8a` 和 `pixel_6`，先确认 5558 未使用。首页用例使用该 AVD 的系统输入法，连接硬键盘时在实验 AVD 内启用软键盘。

```sh
NETSIM_INSTANCE=8 emulator -avd nianxia-acceptance-runtime -port 5558 -no-window -no-snapshot \
  -no-audio -no-metrics -gpu swiftshader_indirect -memory 1536 -cores 2 \
  -feature -Vulkan -feature -VirtioWifi -feature -Wifi -feature -WiFiPacketStream \
  -feature -BluetoothEmulation -feature -Uwb
adb -s emulator-5558 shell settings put secure show_ime_with_hard_keyboard 1
python3 tool/run_isolated_validation.py --platform android --device emulator-5558 \
  --target acceptance --case continuous-home --mode release --evidence /path/to/home.json
python3 tool/run_isolated_validation.py --platform android --device emulator-5558 \
  --target acceptance --case search-paging --mode release --evidence /path/to/search.json
python3 tool/run_isolated_validation.py --platform android --device emulator-5558 \
  --target backup --case backup-matrix --mode release --evidence /path/to/backup.json
```

密码备份隔离目标需先按 [age 原型](../../../tool/spikes/backup_crypto/README.md) 构建 Android ARM64 实验库。上述 AVD 未启用虚拟 Wi-Fi，本轮未执行系统断网、自然语音、系统日历和手机能耗测试。iOS 主机仅有 Command Line Tools，`iphoneos` SDK 不可用。双端真机 T14 条目仍待设备实测。

工作树基线为 `1ea0cfc873c26d7c1e2ebbc50857978a2897e73f`。断网与回滚的 guard 复核完成于设备用例之后，三条设备用例均未进入断网分支。本轮结束时 `git diff -- tool/run_isolated_validation.py tool/tests/test_isolated_validation_runner.py integration_test/continuous_home_test.dart` 的 SHA-256 为 `0621a65f7bae3bcfee369205df46ac665350a465deb5164140b8cbcd6022d701`。
