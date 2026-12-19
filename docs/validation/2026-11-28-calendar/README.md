# 日历核对与系统回执

覆盖 T14 用户故事 35–39 中的手动核对、时间校验、提交字段和保存状态。[T14 验收矩阵](../2026-11-26-t14-automatic/acceptance-matrix.md)

- 复制与打开系统日历共用校验。按设备本地时区解释手选日期和时间，拒绝时钟调整导致的缺失或重叠时刻。跨夏令时切换且两端明确时，界面显示实际经过的时长，传给系统的时间按毫秒校验。
- 同一 Flutter 引擎只发起一个在途系统编辑请求。原生确认保存后，当前表单保持已发送的字段。忙碌、取消、未打开、保存未确认和已保存各有反馈。异常类型或损坏回执归为保存未确认。
- 未确认的提交在当前表单内持续提示核对。后续尝试取消或未打开，先前的未确认状态仍然存在。再次发送需要明确同意。应用仅传标题、地点、开始、结束和提醒字段。
- 剪贴板确认写入成功后才提示复制完成。平台拒绝写入会显示可重试的错误。

## 证据

- 专项使用 Flutter 控件与可控 MethodChannel。纽约时区验证 2026 年春季跳时、秋季重叠和跨切换的 120 分钟时长。实际系统编辑器保存、取消、提醒触发及 OEM 行为仍需要目标设备验收。
- 纽约时区专项 11 项通过，日历与相关界面定向测试 36 项通过。完整 `bash tool/check.sh` 通过 56 项 Python、559 项 Flutter 测试及静态分析，VM 堆回收专项保留 0/48 个历史搜索结果。
- 使用主机渲染检查 360 × 800 逻辑像素和两倍字体下的回执、确认按钮及长文案换行。[保存未确认](unconfirmed.png) · [再次打开确认](reopen-confirmation.png)
- Android ARM64 release APK 通过构建和静态检查，确认未声明日历读取或写入权限。候选包使用 Android Debug 签名，大小 51,794,209 字节，SHA-256 为 `6112c3cd85bc3c64f15b9424e0e924bc48e97fd939aeea7a1d796bd239e827f3`。
- 当前 iOS 构建仍依赖完整 Xcode 和相应 SDK。本轮未写入真实日历。

```sh
TZ=America/New_York flutter test --no-pub --reporter expanded \
  --dart-define=NIANXIA_CALENDAR_DST=true test/calendar_test.dart
flutter test --no-pub --reporter expanded test/calendar_test.dart test/cloud_calendar_test.dart test/ui_test.dart
bash tool/check.sh
```

## 复盘

对已收到的最新回执和此前仍待核实的提交分别保存状态。单次往返的测试无法覆盖未确认之后取消或未打开的序列，因此专项逐步断言调用次数、提示和再次确认。

工作树基线为 `1ea0cfc873c26d7c1e2ebbc50857978a2897e73f`。`git diff -- lib/platform/calendar.dart lib/ui/calendar_form.dart` 的 SHA-256 为 `f9a5f02b31e9eba8801106754710c2cfc1a0d2937fc9b29e5368776e24295252`。新增 `test/calendar_test.dart` 的 SHA-256 为 `e88d2e1d007cfe838fa31eda5652ccbc4b2a6452b3877b6df347391c0a78af27`。
