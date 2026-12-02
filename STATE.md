# 🧭 项目状态与会话交接中枢 (STATE.md)
> 🚨 **反重力智能体铁律**：每次开启新会话首轮静默读取本文件，并在回复开头输出 <50 字【现场复原快照】。

## 📌 项目基本元数据
- **工程名称**：`ipa开发`（私有主线 `mistriver-lab/GlassMPV` @ `098dc1b` / 公开 CI 镜像 `mistriver-lab/GlassMPV-Public` @ `098dc1b` | 最新交付 IPA `dist/GlassMPV-0.1.0-beta.25-b87-unsigned.ipa`）
- **当前阶段**：`已完成 v0.1.0-beta.25 (Build 87)：代理分块缓存扩容 32MB、全链路实时下载网速与播中缓冲提示、HDR10 手动「低清超分」与 MetalFX GPU 耗时修复、120fps 队列/滞后优化及电影感人性化播放界面升级；CI Run 46787351258 全绿 79/79`
- **最后活跃时间**：`2026-12-02 09:40:00` | **最近安全快照**：`098dc1b`（CI Run `46787351258` 绿灯出包）
- **运行环境**：`Swift 6.0 / iOS 26+ / XcodeGen + GitHub Actions macOS CI (无本地 Xcode)`

---

## 🎯 当前核心推进焦点 (Active Focus)
`已完成 v0.1.0-beta.25 (Build 87)：本地代理 32MB 分块缓存扩容 + 全链路实时缓冲网速显示 + HDR10 手动低清超分/MetalFX avgMs/120fps 队列滞后与 Self Check 一致性修复 + Infuse/Apple TV+ 风格电影感播放界面升级；CI Run 46787351258 全绿 79/79`
- 最近交付闭环（更早的历史里程碑已归档至 [CHANGELOG.md](CHANGELOG.md)）：
    - **代理扩容、实时缓冲网速、HDR/120fps 优化与电影感界面升级 (`v0.1.0-beta.25`)**：
      - [Sources/Engine/ProxyUpstreamRelays.swift](Sources/Engine/ProxyUpstreamRelays.swift)、[Sources/Engine/LocalHTTPStreamProxy.swift](Sources/Engine/LocalHTTPStreamProxy.swift)：`ProxyRouteChunkCache.maxCachedChunks` 由 10 扩容至 32（32MB 窗口 / 预取 6 块），消除多路 Range 并发下 LRU 抖动与 4.4× 流量放大；新增 `NetworkSpeedFormatter` 与 `ProxySessionMux` 2.0s 环形带宽采样表（真实上游拉流测速，不受内存命中虚高影响）。
      - [Sources/Engine/OpticalFlowPlayerController+RemoteStream.swift](Sources/Engine/OpticalFlowPlayerController+RemoteStream.swift)、[Sources/Engine/VTOpticalFlowEngine.swift](Sources/Engine/VTOpticalFlowEngine.swift)、[Sources/Engine/RemoteStreamOpticalFlowWorker.swift](Sources/Engine/RemoteStreamOpticalFlowWorker.swift)、[Sources/Engine/MetalVideoEnhancer.swift](Sources/Engine/MetalVideoEnhancer.swift)：实时发布 `isRemoteBuffering` / `bufferedDurationSeconds` / `networkBytesPerSecond`；解除 HDR10 EDR 下手动「低清超分」阻断（走线性 BT.2020 EDR `compareMode=4` + MetalFX/Bicubic HDR）并真实上报 `MetalFX HDR` GPU `avgMs`；`pendingInputs` 上限 6→4 搭配 96/120fps `0.160s` 晚帧宽限改善滞后与误丢帧；[Sources/UI/PlayerCoordinator.swift](Sources/UI/PlayerCoordinator.swift) 修正停播回主界面后 `Self Check` 首行一致性。
      - [Sources/UI/CinemaPlayerComponents.swift](Sources/UI/CinemaPlayerComponents.swift)、[Sources/UI/LiquidGlassPlayerView.swift](Sources/UI/LiquidGlassPlayerView.swift)、[Sources/Models/PlaybackTelemetry.swift](Sources/Models/PlaybackTelemetry.swift)：新增支持缓冲轨+悬浮时间偏移气泡的 `CinemaScrubBar`、顶栏时间与电量胶囊 `PlayerSystemStatusPill`、实时网速缓冲胶囊 `BufferingSpeedPill`、快捷倍速切换菜单（`0.75×–2.0×`）、雾面中央播控键与微震动触觉反馈。
    - **影院融入字幕 + 历史云盘字幕找回 + 高刷 ANE 卡顿与切流死锁根治 (`v0.1.0-beta.24`)**：
      - [Sources/Models/SubtitleModels.swift](Sources/Models/SubtitleModels.swift)、[Sources/Engine/SubtitleManager.swift](Sources/Engine/SubtitleManager.swift)、[Sources/UI/PlayerLibraryAndSubtitleSheets.swift](Sources/UI/PlayerLibraryAndSubtitleSheets.swift)：新增 `CinematicSubtitleBlock`（默认无框柔白影院黑体、8 向微柔边细描边 + 双层环境阴影、双语主大次小分层 `SubtitleTextLayout`、4 套影院预设、设置页渐变预览卡及 `v1→v2` 自动迁移）与 `SubtitleTrackMatcher`（按片名词干与剧集号+中英双语权重优选）。
      - [Sources/Models/WatchHistoryStore.swift](Sources/Models/WatchHistoryStore.swift)、[Sources/Engine/MediaSourceClients.swift](Sources/Engine/MediaSourceClients.swift)、[Sources/UI/PlayerCoordinator.swift](Sources/UI/PlayerCoordinator.swift)：`WatchHistoryEntry` 持久化 `cloudParentFolderKey`/`folderKey`/`cachedSubtitleCandidates`/`selectedSubtitleTrackID`，并新增 `hydrateCloudFolderContextAfterResume` 对新旧历史续播异步反查原云盘文件夹（夸克 `pdir_fid`/`get_path`、Emby `fetchItemDetail`、WebDAV 父目录），秒级找回同目录外挂字幕与选集列表。
      - [Sources/Engine/RemoteStreamOpticalFlowWorker.swift](Sources/Engine/RemoteStreamOpticalFlowWorker.swift)、[Sources/Engine/MetalVideoEnhancer.swift](Sources/Engine/MetalVideoEnhancer.swift)、[Sources/UI/PlayerCoordinator.swift](Sources/UI/PlayerCoordinator.swift)、[Sources/UI/OrientationController.swift](Sources/UI/OrientationController.swift)：依据实机日志 `GlassMPV-Log-20261201-210605.txt` 锚定 A17 Pro ANE 档位（2×≤1080p、24fps→60/96/120fps 锁 720p）并按 `(W×H, exp)` 复用会话消除 6.4s `q=0` 卡顿；高刷升温时 MetalFX 自动让路给 0.5ms 轻量化片元 CAS；增加 `isStreamFallbackInFlight` 单飞护栏消灭双切 `夸克 4K` 卡死；`requestGeometryUpdate(..., errorHandler: nil)` 根除 Swift 6 后台超时断言崩溃。
    - **HDR MetalFX 超分 + 自适应清晰度阶梯 + 50ms 原画魔数嗅探 (`v0.1.0-beta.23`)**：
      - [Sources/Metal/VideoEnhancer.metal](Sources/Metal/VideoEnhancer.metal) 与 [Sources/Engine/MetalVideoEnhancer.swift](Sources/Engine/MetalVideoEnhancer.swift)：`yuvToLinearEDRClean`、`bicubicUpscaleHDR`、`.rgba16Float` `MTLFXSpatialScaler(.hdr)` 与线性域无光晕 CAS (`compareMode=4`)。
      - [Sources/Engine/LocalHTTPStreamProxy.swift](Sources/Engine/LocalHTTPStreamProxy.swift) 与 [Sources/Engine/ProxyUpstreamRelays.swift](Sources/Engine/ProxyUpstreamRelays.swift)：`StreamContainerMagicProbe` 首包 50ms 拦截 MKV/HTML 等非原生封装秒切 `夸克 4K`。

---

## 📚 领域规约与防复发门禁
- 工程专属铁律：[.agents/rules/GEMINI.md](.agents/rules/GEMINI.md)
- 历史踩坑与防复发沉淀：[docs/LESSONS_LEARNED.md](docs/LESSONS_LEARNED.md)
- 工程构建配置：[project.yml](project.yml) | 云端流水线：[.github/workflows/build-ios.yml](.github/workflows/build-ios.yml)

---

## 🧪 最近一次自动化门禁状态 (Latest Verification Gate)
<!-- AGY:REGRESSION:START -->
> 🟢 **[PASS]** `GlassMPV v0.1.0-beta.25`（`mistriver-lab/GlassMPV-Public` @ `098dc1b`，CI Run `46787351258`，总耗时 `11m19s`）iOS 模拟器分模块测试全绿 79/79（`Executed 79 tests, with 0 failures (0 unexpected) in 171.737 (180.681) seconds`，覆盖 `GlassMPVTests` 24/24、`OpticalFlowAlgorithmTests` 20/20、`OpticalFlowSchedulingTests` 12/12、`LocalHTTPStreamProxyTests` 11/11、`CloudMediaAndPersistenceTests` 12/12）且 Release `iphoneos` 打包全绿，交付 `dist/GlassMPV-0.1.0-beta.25-b87-unsigned.ipa`（`4,286,127` bytes，`CFBundleIdentifier=com.glassmpv.player`，`CFBundleShortVersionString=0.1.0`，`CFBundleVersion=87`）；主仓本地 `pytest tests/test_project_integrity.py -v`（`6 passed in 1.45s`）PASS
<!-- AGY:REGRESSION:END -->
- **门禁评级**：🟢 [PASS]（本地 `pytest 6/6`、远程 macOS `GlassMPVTests 79/79` 与 Release Beta IPA 交付均已绿灯）
- **交付与工作区归档**：
  - 最新交付 IPA：`dist/GlassMPV-0.1.0-beta.25-b87-unsigned.ipa`（`4,286,127` bytes）。
  - 最新实机定因日志：`GlassMPV-Log-20261202-091045.txt`。
- **架构演进路线图**：
  - [x] **一期 A (`v0.1.0-beta.20`, Build 68)**：独立 `.metal` 预编译 `default.metallib` (`MTL_FAST_MATH=NO`) + BT.2020 10-bit P010 真 EDR (`.rgba16Float`) + `PlaybackBackendControlling` 接口抽象 + CI Homebrew 缓存与 `default.metallib` 门禁。
  - [x] **一期 B (`v0.1.0-beta.21`, Build 75)**：将 `VTOpticalFlowEngine.swift`、`LiquidGlassPlayerView.swift`、`LocalHTTPStreamProxy.swift` 与 `GlassMPVTests.swift` 拆分为聚焦单一职责的模块文件与 5 组独立 XCTest 套件。
  - [x] **二期 A (`v0.1.0-beta.21`, Build 75)**：完善 `PlaybackBackendControlling`、`PlaybackBackendCapabilities` 与 `PlaybackBackendRouter` 纯原生后端路由契约（保持零第三方 SPM 合规）。
  - [ ] **二期 B（可选外部内核扩展，需明确放宽 `.agents/rules/GEMINI.md` 零第三方依赖规则后开启）**：基于 `PlaybackBackendControlling` 引入 `KSPlayer` / `FFmpegKit` 解封装与 DTS/内封多轨字幕底座，与自研 GPU 光流 + `.rgba16Float` EDR 渲染管线融合。
