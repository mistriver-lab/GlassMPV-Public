# 🧭 项目状态与会话交接中枢 (STATE.md)
> 🚨 **反重力智能体铁律**：每次开启新会话首轮静默读取本文件，并在回复开头输出 <50 字【现场复原快照】。

## 📌 项目基本元数据
- **工程名称**：`ipa开发`（私有主线 `mistriver-lab/GlassMPV` @ `4be5f96` / 公开 CI 镜像 `mistriver-lab/GlassMPV-Public` @ `4be5f96` | 最新交付 IPA `dist/GlassMPV-0.1.0-beta.52-b144-unsigned.ipa`）
- **当前阶段**：`已完成 v0.1.0-beta.52 (Build 144)：① 解锁 GPU 真三缓冲 (maxInFlight=3) + aspectFill `.dontCare` 节省带宽，并在 4K 开启「低清超分/动漫线条」时 2× 光流协同直起 1440×810 + busy 拥堵感知快速收敛（消除 busy=546 掉帧与过热）；② 代理分块升级至 2MB、并发 6 路/预取 14 块、超时间隔 12s 与最多 2 次重试缓解 4K Remux 缓冲断流，并将 FFmpeg audioMaxCount 瘦身为 24,000；③ 播放器底栏新增音轨直切胶囊与 ViewThatFits 防挤压滚动、修复双击动态步长图标、抽屉展开自动抬升跳过片头/下一集浮卡及高刷轻量 HUD；CI Run 47134427881 全绿 110/110`
- **最后活跃时间**：`2026-12-04 00:32:00` | **最近安全快照**：`4be5f96`（CI Run `47134427881` 绿灯出包）
- **运行环境**：`Swift 6.0 / iOS 26+ / XcodeGen + kingslay/FFmpegKit 9.0.2 (SPM) + GitHub Actions macOS CI`

---

## 🎯 当前核心推进焦点 (Active Focus)
`已完成 v0.1.0-beta.52 (Build 144)：Metal 三缓冲零丢帧与 4K 超分协同、2MB 代理抗断流、音频队列瘦身及播放器 HUD/音轨/防遮挡 UI 精修；CI Run 47134427881 全绿 110/110`
- 最近交付闭环（更早的 5 项历史里程碑已归档至 [CHANGELOG.md](file:///C:/Users/21920/Desktop/ipa开发/CHANGELOG.md)）：
    - **纯 Metal 多 Pass Anime4K 超分与 Infuse 级 5 项零依赖标配 (`v0.1.0-beta.36`, Build 110)**：
      - [Sources/Metal/Anime4KSuperRes.metal](Sources/Metal/Anime4KSuperRes.metal)、[Sources/Engine/MetalVideoEnhancer+Anime4K.swift](Sources/Engine/MetalVideoEnhancer+Anime4K.swift)、[Sources/Models/VideoEnhancementOptions.swift](Sources/Models/VideoEnhancementOptions.swift)、[Sources/Engine/MetalVideoEnhancer.swift](Sources/Engine/MetalVideoEnhancer.swift)：3 Pass 半精度 Compute Kernel（`anime4KClampAndLumaGrad` / `anime4KThinLines` / `anime4KRefineAndDarken`），兼容 SDR/EDR 与分屏对比；`recommendedAnime4KTier` 按档位与温控异构调度 `Full`（原画 3-Pass）/ `Fast`（`2×`/`60fps` 2-Pass 协同）/ `Lite`（`120fps`/高温稳帧）。
      - [Sources/Info.plist](Sources/Info.plist)、[Sources/Engine/NowPlayingRemoteControlManager.swift](Sources/Engine/NowPlayingRemoteControlManager.swift)、[Sources/UI/PlayerCoordinator+SystemIntegration.swift](Sources/UI/PlayerCoordinator+SystemIntegration.swift)、[Sources/GlassMPVApp.swift](Sources/GlassMPVApp.swift)：新增 `UIBackgroundModes: audio` + `MPNowPlayingInfoCenter`/`MPRemoteCommandCenter` 锁屏与耳机线控、注册 `glassmpv://play?url=...&title=...&seek=...` 与 `.srt/.ass/.ssa` UTI。
      - [Sources/Models/SubtitleEncodingAndConversion.swift](Sources/Models/SubtitleEncodingAndConversion.swift)、[Sources/Models/SubtitleModels.swift](Sources/Models/SubtitleModels.swift)、[Sources/Engine/SubtitleManager.swift](Sources/Engine/SubtitleManager.swift)、[Sources/UI/PlayerLibraryAndSubtitleSheets.swift](Sources/UI/PlayerLibraryAndSubtitleSheets.swift)：支持 8 种字幕字符编码即时切换与原生 `Hant-Hans` 繁转简。
      - [Sources/Engine/LocalNetworkDiscoveryService.swift](Sources/Engine/LocalNetworkDiscoveryService.swift)、[Sources/UI/LocalNetworkDiscoveryStripView.swift](Sources/UI/LocalNetworkDiscoveryStripView.swift)、[Sources/UI/CloudMediaLibraryView.swift](Sources/UI/CloudMediaLibraryView.swift)：接入 `NWBrowser` Bonjour 自动发现局域网 `_webdav._tcp` / `_http._tcp` 服务。
    - **修复 Seek 后有声定格、打通云端 `spatial2x` 与高刷/MKV 诊断护栏 (`v0.1.0-beta.35`, Build 108)**：
      - CI Run `46857648453` (`b1cdb7e`) 全绿 89/89，详见 [CHANGELOG.md](file:///C:/Users/21920/Desktop/ipa开发/CHANGELOG.md)。

---

## 📚 领域规约与防复发门禁
- 工程专属铁律：[.agents/rules/GEMINI.md](.agents/rules/GEMINI.md)
- 历史踩坑与防复发沉淀：[docs/LESSONS_LEARNED.md](docs/LESSONS_LEARNED.md)
- 工程构建配置：[project.yml](project.yml) | 云端流水线：[.github/workflows/build-ios.yml](.github/workflows/build-ios.yml)

---

## 🧪 最近一次自动化门禁状态 (Latest Verification Gate)
<!-- AGY:REGRESSION:START -->
> 🟢 **[PASS]** `GlassMPV v0.1.0-beta.52`（`mistriver-lab/GlassMPV-Public` @ `4be5f96`，CI Run `47134427881`）iOS 模拟器分模块测试全绿 110/110（`Executed 110 tests, with 0 failures (0 unexpected) in 148.866 (154.705) seconds`）且 Release `iphoneos` 打包全绿，交付 `dist/GlassMPV-0.1.0-beta.52-b144-unsigned.ipa`（`23,072,233` bytes）
<!-- AGY:REGRESSION:END -->
- **门禁评级**：🟢 [PASS]（本地 `pytest 19/19`、远程 macOS `GlassMPVTests 110/110` 与 Release Beta IPA 交付均已绿灯）
- **交付与工作区归档**：
  - 最新交付 IPA：`dist/GlassMPV-0.1.0-beta.52-b144-unsigned.ipa`（`23,072,233` bytes）。
  - 本轮核心闭环：① 解锁 `MetalVideoEnhancer` 硬件三缓冲并发 (`recommendedMaxInFlightDrawables = 3`) 并在铺满全屏时优化 `loadAction = .dontCare`，4K 开启「低清超分/动漫线条」时 `2×` 光流直起 `1440×810` 并打通 `.skippedBusy` 拥堵反馈与 `0.86` 预算门限消除 `busy=546` 掉帧；② `ProxyRouteChunkCache` 升级 `2MB` 分块（6 并发 / 14 预取 / 12s 超时 / 2 次重试）缓解 4K Remux 卡顿，`FFmpegPacketQueueBudget.audioMaxCount` 瘦身至 `24,000`；③ 底栏新增「音轨直切」菜单胶囊与 `ViewThatFits` 竖屏横滑适配、修复双击手势动态步长图标、抽屉展开自动抬升右下角浮卡与字幕防遮挡，且高刷与超分开启时启用轻量 HUD 降 GPU 合成开销。
  - 上一版本归档：`v0.1.0-beta.51`（Build 143，`175efb1`，CI Run `47102542895` 绿灯 110/110，`dist/GlassMPV-0.1.0-beta.51-b143-unsigned.ipa`）。
- **架构演进路线图**：
  - [x] **一期 A (`v0.1.0-beta.20`, Build 68)**：独立 `.metal` 预编译 `default.metallib` (`MTL_FAST_MATH=NO`) + BT.2020 10-bit P010 真 EDR (`.rgba16Float`) + `PlaybackBackendControlling` 接口抽象 + CI Homebrew 缓存与 `default.metallib` 门禁。
  - [x] **一期 B (`v0.1.0-beta.21`, Build 75)**：将 `VTOpticalFlowEngine.swift`、`LiquidGlassPlayerView.swift`、`LocalHTTPStreamProxy.swift` 与 `GlassMPVTests.swift` 拆分为聚焦单一职责的模块文件与 5 组独立 XCTest 套件。
  - [x] **二期 A (`v0.1.0-beta.21`, Build 75)**：完善 `PlaybackBackendControlling`、`PlaybackBackendCapabilities` 与 `PlaybackBackendRouter` 纯原生后端路由契约（保持零第三方 SPM 合规）。
  - [x] **二期 B (`v0.1.0-beta.37`, Build 112)**：按 `.agents/rules/GEMINI.md` 受控引入 `kingslay/FFmpegKit 9.0.2` 解封装、DTS-HD/TrueHD/AC-3/FLAC 多音轨与内封多轨字幕底座，与自研 VideoToolbox ANE 光流 + Metal Anime4K + `.rgba16Float` EDR 渲染管线融合。
