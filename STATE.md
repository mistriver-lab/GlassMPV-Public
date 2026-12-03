# 🧭 项目状态与会话交接中枢 (STATE.md)
> 🚨 **反重力智能体铁律**：每次开启新会话首轮静默读取本文件，并在回复开头输出 <50 字【现场复原快照】。

## 📌 项目基本元数据
- **工程名称**：`ipa开发`（私有主线 `mistriver-lab/GlassMPV` @ `175efb1` / 公开 CI 镜像 `mistriver-lab/GlassMPV-Public` @ `175efb1` | 最新交付 IPA `dist/GlassMPV-0.1.0-beta.51-b143-unsigned.ipa`）
- **当前阶段**：`已完成 v0.1.0-beta.51 (Build 143)：① 根治内存暴涨与 Jetsam/过热风险（区分 Seek 重置与 Session 重建保留 ANE/PixelBuffer 池、前向缓冲 120s->35s、代理 URLCache=nil、CVPixelBufferPoolFlush、退出与内存告警释放 MetalFX 存储）；② 修复《驯龙高手》等 MKV 内封多轨字幕切换失效与 PGS 瞬时清屏（FFmpegSubtitlePacketCache + 90s 滑窗保底 + 手动选轨保护 + 编码设置下发 FFmpeg）；③ 黑匣子仅关联当次崩溃并支持一键清空历史档案；CI Run 47102542895 全绿 110/110`
- **最后活跃时间**：`2026-12-03 20:40:00` | **最近安全快照**：`175efb1`（CI Run `47102542895` 绿灯出包）
- **运行环境**：`Swift 6.0 / iOS 26+ / XcodeGen + kingslay/FFmpegKit 9.0.2 (SPM) + GitHub Actions macOS CI`

---

## 🎯 当前核心推进焦点 (Active Focus)
`已完成 v0.1.0-beta.51 (Build 143)：内存池保活与释放降耗、FFmpeg/PGS 切字幕与编码全链路修复及黑匣子历史档案隔离；CI Run 47102542895 全绿 110/110`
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
> 🟢 **[PASS]** `GlassMPV v0.1.0-beta.51`（`mistriver-lab/GlassMPV-Public` @ `175efb1`，CI Run `47102542895`）iOS 模拟器分模块测试全绿 110/110（`Executed 110 tests, with 0 failures (0 unexpected) in 142.856 (154.017) seconds`）且 Release `iphoneos` 打包全绿，交付 `dist/GlassMPV-0.1.0-beta.51-b143-unsigned.ipa`（`23,051,031` bytes）
<!-- AGY:REGRESSION:END -->
- **门禁评级**：🟢 [PASS]（本地 `pytest 19/19`、远程 macOS `GlassMPVTests 110/110` 与 Release Beta IPA 交付均已绿灯）
- **交付与工作区归档**：
  - 最新交付 IPA：`dist/GlassMPV-0.1.0-beta.51-b143-unsigned.ipa`（`23,051,031` bytes）。
  - 本轮核心闭环：① 拆分 `wantsSeekReset` 与 `wantsReconfigure` 避免 Seek/倍速频繁销毁重建 `VTFrameProcessor` 与缓冲池，下调 `preferredForwardBufferDuration` 至 `35s`、代理池 `urlCache = nil`、`CVPixelBufferPoolFlush` 与 `autoreleasepool` 包裹解码循环，并于退出及内存告警释放 `metalEnhancerStorage` 与 `URLCache`；② 保留 FFmpeg 全部内置字幕流并引入 `FFmpegSubtitlePacketCache`（切换瞬间回放上下文包），修复 `SubtitleManager` 90s 滑窗保底与 PGS 位图清屏时机、手动选轨防被云端扫描覆盖，同时向 FFmpeg 下发字符编码偏好；③ 诊断导出仅附带本次崩溃黑匣子档案，并在设置中提供历史崩溃档案一键清空。
  - 上一版本归档：`v0.1.0-beta.50`（Build 141，`869c540`，CI Run `47077883785` 绿灯 109/109，`dist/GlassMPV-0.1.0-beta.50-b141-unsigned.ipa`）。
- **架构演进路线图**：
  - [x] **一期 A (`v0.1.0-beta.20`, Build 68)**：独立 `.metal` 预编译 `default.metallib` (`MTL_FAST_MATH=NO`) + BT.2020 10-bit P010 真 EDR (`.rgba16Float`) + `PlaybackBackendControlling` 接口抽象 + CI Homebrew 缓存与 `default.metallib` 门禁。
  - [x] **一期 B (`v0.1.0-beta.21`, Build 75)**：将 `VTOpticalFlowEngine.swift`、`LiquidGlassPlayerView.swift`、`LocalHTTPStreamProxy.swift` 与 `GlassMPVTests.swift` 拆分为聚焦单一职责的模块文件与 5 组独立 XCTest 套件。
  - [x] **二期 A (`v0.1.0-beta.21`, Build 75)**：完善 `PlaybackBackendControlling`、`PlaybackBackendCapabilities` 与 `PlaybackBackendRouter` 纯原生后端路由契约（保持零第三方 SPM 合规）。
  - [x] **二期 B (`v0.1.0-beta.37`, Build 112)**：按 `.agents/rules/GEMINI.md` 受控引入 `kingslay/FFmpegKit 9.0.2` 解封装、DTS-HD/TrueHD/AC-3/FLAC 多音轨与内封多轨字幕底座，与自研 VideoToolbox ANE 光流 + Metal Anime4K + `.rgba16Float` EDR 渲染管线融合。
