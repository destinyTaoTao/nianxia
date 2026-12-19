# 可选云整理的发送与失败边界

覆盖 T14 用户故事 30–34 的逐条确认、原文保留和费用控制。使用本地 HTTP 回环服务、合成正文、夹具 Token 和临时 SQLite 资料库验证。[T14 验收矩阵](../2026-11-26-t14-automatic/acceptance-matrix.md)

- 按 UTF-8 编码 JSON 字节，明确设置字符集和按字节计的 Content-Length。请求只包含既有整理指令和用户确认的单条正文。凭证只在 Authorization 请求头。走实际 `HttpClient` 回归验证中文、emoji、ASCII 和换行都逐字到达。
- 保留固定 HTTPS 供应商入口和禁止跟随重定向的行为。本地验证使用 Dart 默认会跟随的 POST 303，对照只有生产传输停在原路径。
- 非成功状态只取状态码，收到 429 即可分类。成功响应解压后最多保留 64 KiB，长度明示超限时提前拒绝，流式读取也检查累计长度。无效、超限和超时保留原文，自动重试次数为零。
- 确认快照由当前资料库会话发出，正文和修订仍需与原记录匹配。发请求前同步标记为已用，失败后再次请求需新的核对。关闭后重开资料库会重新建立确认。会话用弱键跟踪快照，调用方释放快照后可回收正文。

## 验证与复盘

旧测试替换了传输对象，能断言 JSON 内容，但绕过了真正写请求的编码路径。固定版本 Dart 的 `HttpClientRequest.write` 默认按 Latin-1 写入无字符集声明的请求，系统整理指令本身就包含中文。局部先修复 UTF-8 后，带损坏 UTF-8 正文的真实 429 仍被归为通用错误。最终按状态分类并覆盖了两个根因。

重定向测试先用默认客户端走到第二路径，再验证生产客户端留在原路径。仅检查 POST 307 会错过 Dart 的默认转发分支。

- 23 项定向回归通过，包括实际 HTTP、版本变更后的迟到回执、编辑或删除及资料库关闭。完整 `bash tool/check.sh` 通过 56 项 Python、565 项 Flutter 测试和静态分析，VM 堆回收专项保留 0/48 个历史搜索结果。
- Android ARM64 release APK 通过构建与静态检查，保留关闭明文流量的配置。候选包使用 Android Debug 签名，大小 51,794,209 字节，SHA-256 为 `2da7f2a462f89cefb9b5ef658af73f83645f14269872a1868d267e4d7c71b28c`。
- 本轮使用本地回环服务。真实计费、供应商语义质量和设备安全存储仍待验收。既有提示继续说明再次发送可能重复计费。

```sh
flutter test --no-pub --reporter expanded test/cloud_transport_test.dart test/cloud_calendar_test.dart test/architecture_contract_test.dart test/storage_lifecycle_race_test.dart
bash tool/check.sh
```

工作树基线为 `1ea0cfc873c26d7c1e2ebbc50857978a2897e73f`。`git diff -- lib/app/notebook.dart lib/platform/organizer.dart test/cloud_calendar_test.dart` 的 SHA-256 为 `68891698a22ae09a89687594880473cebcabbb6bf215644c4abb63a2d2f06c62`，包含资料库此前轮次的改动。新增 `test/cloud_transport_test.dart` 的 SHA-256 为 `e19dc9687be3be86cf8590cde2532870669cad13b87cc9bc8cf8260dd00633bf`。
