# 查找结果与源记录一致性

源记录提交变更后，查找页撤下旧标题、摘要、所属链接与播放入口，取消进行中的旧查询。列表重建前收到的旧点击也会失效。[T14 验收矩阵](../2026-11-26-t14-automatic/acceptance-matrix.md)

- 输入和日期仍符合上次提交的查询时自动重查。按原查询已加载的页数重新取回结果，尽量恢复滚动位置。新查询加载期间发生源变更，则从新查询首批开始。
- 草稿尚未提交时保留输入和日期，提示提交后更新。仅修改输入时仍能查看上次查询的结果及其标签。
- 源变更后的重查失败时显示重试入口，旧结果保持隐藏。重试成功后显示最新版本。

## 验证

- 47 项定向测试通过。使用真实 SQLite 记录验证删除和编辑、连续变更、重查期间存储故障、跨页回到原位置，以及重查失败后的重试。独立复核发现旧播放回调能在列表重建前加载仍存在的原音。回归确认旧回调无加载，新结果可正常播放。
- `bash tool/check.sh` 通过 56 项 Python 测试、静态分析和 571 项 Flutter 测试。VM 堆回收专项单独运行通过，48 份已完成的历史查找结果均可回收。
- 主机渲染在 360 × 800 逻辑像素、两倍字体下保留查找草稿，变更提示完整换行。[界面截图](search-refresh.png)
- Android ARM64 release APK 通过构建和静态检查。确认包标识、目标 API 36、最低 API 24、备份和明文流量禁用，以及 APK v2 签名。候选包使用 Android Debug 证书，大小 51,794,209 字节，SHA-256 为 `896b7025f88da199eacfaca851b8bf0dc4873941da1ec654c4d0fa65f9a71dba`。本轮未安装候选包，双端真机验收仍待完成。

```sh
flutter test --no-pub --reporter expanded test/explicit_search_test.dart test/search_origin_test.dart test/ui_test.dart
bash tool/check.sh
flutter build apk --release --target-platform android-arm64
```

## 复盘

检查结果一致性时，除了断言旧摘要消失，还要触发源变更前缓存的点击回调，并测试记录仍可读取的情况。删除测试只能验证找不到源记录，无法覆盖编辑后误用仍存在的音频。

工作树基线为 `1ea0cfc873c26d7c1e2ebbc50857978a2897e73f`。`git diff -- lib/ui/search.dart lib/ui/result_playback.dart test/explicit_search_test.dart test/search_origin_test.dart` 的 SHA-256 为 `27a668194651ad87222b984b5e8a2aaf4679f1c6a8799700c271cf9acaa64c6a`。
