# 🧭 项目状态与会话交接中枢 (STATE.md)
> 🚨 **反重力智能体铁律**：每次开启新会话首轮静默读取本文件，并在回复开头输出 <50 字【现场复原快照】。

## 📌 项目基本元数据
- **工程名称**：`ipa开发`（私有主线 `mistriver-lab/GlassMPV` @ `5ec8a9d` / 公开 CI 镜像 `mistriver-lab/GlassMPV-Public` @ `5ec8a9d` | 最新交付 IPA `dist/GlassMPV-0.1.0-beta.68-b195-unsigned.ipa`）
- **当前阶段**：`已完成外脑 P1-P2 全项治理闭环（v0.1.0-beta.68, Build 195）：① CI 升级 Node 24 并拆分为并行双 Job；② swift_preflight.py 新增本机路径与凭据防泄露扫描；③ 收口内存警告双写并抽取 AudioSessionHelper；④ 清理温控死注释与归档 LESSONS_LEARNED.md；⑤ 完成 MetalVideoEnhancer.swift 拆解（2465→993 行 + 3 个职责单一 extension）与 Synchronization.Mutex 迁移，公开仓 CI Run 47963563198 双 Job 全绿出包`
- **最后活跃时间**：`2026-12-08 09:54:39` | **最近安全快照**：`057bc08`（公开仓 CI Run `47775451344` 绿灯出包 / 私有仓 Run `47775436271` 预期 `skipped`）
- **运行环境**：`Swift 6.0 / iOS 26+ / XcodeGen + kingslay/FFmpegKit 9.0.2 (SPM) + GitHub Actions macOS CI`

---

## 🎯 当前核心推进焦点 (Active Focus)
`已完成外脑 P1-P2 全项治理闭环（5ec8a9d）：MetalVideoEnhancer 拆分为 4 个聚焦模块并迁移 Synchronization.Mutex，公开仓 CI Run 47963563198 并行双 Job 全绿交付 Build 195 无签 IPA`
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
> 🟢 **[PASS]** `GlassMPV v0.1.0-beta.68`（`mistriver-lab/GlassMPV-Public` @ `5ec8a9d`，CI Run `47963563198`）`Build Unsigned IPA`（3m55s）与 `Run Simulator XCTest`（12m25s）并行双 Job 全绿，交付 `dist/GlassMPV-0.1.0-beta.68-b195-unsigned.ipa`（`23,376,318` bytes）
<!-- AGY:REGRESSION:END -->
- **门禁评级**：🟢 [PASS]（本地 `swift_preflight 0 issues`、`pytest 20/20`、远程 macOS 并行双 Job 与 Release Beta IPA 交付均已绿灯）
- **交付与工作区归档**：
  - 最新交付 IPA：`dist/GlassMPV-0.1.0-beta.68-b195-unsigned.ipa`（`23,376,318` bytes）。
  - 本轮 iPad 11 寸高分适配与 PGS 字幕修复闭环（`beta.67`~`beta.68`）：① `SubtitleManager` 改用真实播放进度 `lastDisplayMediaTime` 作为淘汰锚点，根治 `vPkt=1800`（超前 75s）提前误删当前 PGS 字幕导致的“时隐时现”，同时让 `CachedBitmapSubtitleImageView` 常驻消除间隙重建抖动；② `RemoteStreamOpticalFlowWorker` 传入真实屏幕 `nativeBounds`，为 iPad 大屏（短边 `>=1480` 且长边 `>=2200`）在 2× 模式解锁 `2304×1296` 2K ANE 档位，并新增算力长期富余（`<52%` 预算连续 60 对且温控正常）自动升档恢复机制；③ 新增 `testSubtitleManagerPreservesLiveBitmapsUnder75sDemuxLead` 与 `testStage4IPadLargeScreen2KPlanAndAbundantUpgrade`。
  - 上一版本归档：`v0.1.0-beta.66`（Build 184，`3b633ef`，CI Run `47736977596` 绿灯 125/125）。
- **架构演进路线图**：
  - [x] **一期 A (`v0.1.0-beta.20`, Build 68)**：独立 `.metal` 预编译 `default.metallib` (`MTL_FAST_MATH=NO`) + BT.2020 10-bit P010 真 EDR (`.rgba16Float`) + `PlaybackBackendControlling` 接口抽象 + CI Homebrew 缓存与 `default.metallib` 门禁。
  - [x] **一期 B (`v0.1.0-beta.21`, Build 75)**：将 `VTOpticalFlowEngine.swift`、`LiquidGlassPlayerView.swift`、`LocalHTTPStreamProxy.swift` 与 `GlassMPVTests.swift` 拆分为聚焦单一职责的模块文件与 5 组独立 XCTest 套件。
  - [x] **二期 A (`v0.1.0-beta.21`, Build 75)**：完善 `PlaybackBackendControlling`、`PlaybackBackendCapabilities` 与 `PlaybackBackendRouter` 纯原生后端路由契约（保持零第三方 SPM 合规）。
  - [x] **二期 B (`v0.1.0-beta.37`, Build 112)**：按 `.agents/rules/GEMINI.md` 受控引入 `kingslay/FFmpegKit 9.0.2` 解封装、DTS-HD/TrueHD/AC-3/FLAC 多音轨与内封多轨字幕底座，与自研 VideoToolbox ANE 光流 + Metal Anime4K + `.rgba16Float` EDR 渲染管线融合。

<!-- AGY_AUTO_RECENT_START -->
## 🔄 最近会话自动同步 (Auto-Sync)
- **时间**: `2026-12-08 09:54:39` | **会话**: `30a49254` | **最新焦点**: `2b2156de-b8de-4909-be1b-1be30fd2bc2d继续这个对话的任务啊` | **近期文件**: `swift_preflight.py, test_project_integrity.py, MetalVideoEnhancer+FlowWarp.swift`
<!-- AGY_AUTO_RECENT_END -->
