# PiliPlus 空降助手替换：方案 B 改动说明

## 目标
把 PiliPlus 内置的原「空降助手」（hanydd/BilibiliSponsorBlock，2026-12-04 已停服）对接到社区复活版
`BilibiliSponsorBlock/plugin` + `server`（BiliFlashDrop），采用方案 B：保留 PiliPlus 原有播放器跳过逻辑与 UI，
重写 API 层并加入多节点支持。

## 版本对应
- 源码版本：2.2.1+1，commit `217fb54`（与提供的 `PiliPlus_2.2.1-217fb54f5.apk` 完全一致）
- 上游插件：https://github.com/BilibiliSponsorBlock/plugin
  - 最新 Release：`v0.25.2`（2026-12-15）
  - 最新 master：`47c1c711fd38`（2026-12-19，`perf(video-labels): batch ...`）
- PiliPlus 上游官方适配参考：commit `e80cf062cd`（2026-12-16，`update bsb server / update bsb status api`）
- 上游服务端：https://github.com/BilibiliSponsorBlock/server
- 官方节点列表：https://nkbe.top/bilisponsorblock/servers.v4.json

## 协议核对结论（新旧对比）
| 接口 | PiliPlus 原实现 | 新服务端 | 结论 |
|---|---|---|---|
| `GET /api/skipSegments` | `videoID`+`cid` | 同名，`cid` 可选且有格式校验 | 兼容 |
| 片段字段 | `segment`/`category`/`UUID`/`videoDuration`/`votes` | 同名 | 兼容 |
| `POST/GET /api/voteOnSponsorTime` | `UUID`/`type`/`category`/`userID` | 同名 | 兼容 |
| `viewedVideoSponsorTime` | 同 | 同 | 兼容 |
| `userInfo` | `userID`+`values`(JSON 字符串) | 支持 `userID`，也支持 `publicUserID` | 兼容（保留 userID） |
| 健康检查 | `GET /api/status/uptime` | 新版插件改用 `GET /api/ready`（200 正文 `OK`） | **已改为 `ready`** |
| `portVideo` | 同 | 同 | 兼容 |
| 多节点 | 无（单一手填地址） | 19 个节点，primary+mirror | **新增适配点** |

> 说明（2026-12-21）：服务器状态误报的根因是节点把 `/api/status/uptime` 的
> 响应内容类型改为 `application/json`（正文仍是纯数字），Dio 会把它解析成数字，
> 而旧代码只接受 `String`。现已按上游插件和 PiliPlus 官方提交改用 `/api/ready`。

## 改动文件清单
1. **新增 `lib/http/sponsor_block_servers.dart`** —— 节点管理器：
   - 内置 19 个节点（与 2026-12-17 版 `servers.v4.json` 一致）；支持从 `servers.v4.json` 在线刷新
   - 节点选中/持久化、故障标记（10 分钟冷却）、自动故障转移
   - 健康检查 `/api/ready`（`NoAccount`，不携带 B 站 Cookie）
2. **改 `lib/http/sponsor_block.dart`**：
   - 新增 `_withFailover()`：节点 5xx / 网络失败自动切换重试
   - 所有 8 个 API 调用改为动态节点 URL
   - `uptimeStatus()` 改为 `ready()`，检查 `/api/ready` 的 200 状态
   - 空降请求加 `extra: {'account': NoAccount()}`，与上游一致，不带账号 Cookie
   - 新增 422 / 503 错误信息
   - 类注释从 hanydd 停更项目改为 BiliFlashDrop
3. **改 `lib/http/sponsor_block_api.dart`**：新增 `server`/`bsbUrl`/`ready` 常量，移除 `uptimeStatus`
4. **改 `lib/http/constants.dart`**：默认服务器 `https://www.bsbsb.top` → `https://bsb.prts.cc`
5. **改 `lib/utils/storage_key.dart`**：新增 `blockServers`、`blockServerIndex` 两个存储键
6. **改 `lib/main.dart`**：启动时 `await SponsorBlockServers.init()` 恢复节点配置
7. **改 `lib/pages/sponsor_block/view.dart`**：
   - 新增「节点（N/M）」选择项，可切换节点、在线刷新节点列表、显示冷却状态
   - 保留原「服务器地址」手填框（兼容自定义地址），手填后立即同步节点并重新检查状态
   - 服务器状态检查改用 `SponsorBlock.ready()`
   - 「关于」链接由停更仓库改为新插件仓库

## 如何构建
本机（手机 proot）没有 Flutter / Android SDK，**需要在电脑上构建**：
1. 安装 Flutter 3.47.9（与 `.fvmrc` 一致）与 Android SDK（工程 `compileSdk = 37`）
2. 解压本源码，`flutter pub get`
3. `flutter build apk --release` （产物 `build/app/outputs/flutter-apk/app-release.apk`）
4. 安装到手机，进入 设置 → 空降助手，点「节点」可切换/刷新节点

## 验证清单（请在真机确认）
- [ ] 设置页能看到「节点（1/19）」，显示 `https://bsb.prts.cc`
- [ ] 点节点可看到 19 个节点列表，能切换
- [ ] 「从官方地址刷新节点列表」可成功更新
- [ ] 播放 B 站视频能正常查到片段并空降跳过
- [ ] 投票 / 上报观看功能正常
- [ ] 某节点不可用时能自动切换（可手动选一个失效地址测试）
- [ ] 服务器状态检查显示正常

## 注意事项
- 双方均为 GPLv3，分发修改版须继续以 GPLv3 开源并注明改动。
- 节点为第三方公共服务，稳定性与隐私由对应运营方负责。
- 本改动**不修改用户提供的 APK 文件**，仅修改克隆的源码副本。
