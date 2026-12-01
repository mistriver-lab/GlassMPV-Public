# 🧭 项目状态与会话交接中枢 (STATE.md)
> 🚨 **反重力智能体铁律**：每次开启新会话首轮静默读取本文件，并在回复开头输出 <50 字【现场复原快照】。

## 📌 项目基本元数据
- **工程名称**：`ipa开发`（私有主线 `mistriver-lab/GlassMPV` @ `c48809a` / 公开 CI 镜像 `mistriver-lab/GlassMPV-Public` @ `c48809a` | 最新交付 IPA `dist/GlassMPV-0.1.0-beta.24-b86-unsigned.ipa`）
- **当前阶段**：`已完成 v0.1.0-beta.24 (Build 86)：上线影院级无框融入字幕（CinematicSubtitleBlock + 双语分层 + 实时预览 + 4 套预设 + v1→v2 迁移）、历史记录原云盘目录字幕/选集自动恢复（hydrateCloudFolderContextAfterResume）及高刷 ANE 卡顿/双切流/OrientationController 后台闪退根治；CI Run 46661566155 全绿 77/77`
- **最后活跃时间**：`2026-12-01 22:13:30` | **最近安全快照**：`c48809a`（CI Run `46661566155` 绿灯出包）
- **运行环境**：`Swift 6.0 / iOS 26+ / XcodeGen + GitHub Actions macOS CI (无本地 Xcode)`

---

## 🎯 当前核心推进焦点 (Active Focus)
`已完成 v0.1.0-beta.24 (Build 86)：影院级无框融入字幕 + 历史记录原云盘目录字幕/选集自动恢复 + 高刷 ANE 稳帧/MetalFX 热节流让渡/MKV 单飞切流护栏/OrientationController Swift 6 后台回调修复；CI Run 46661566155 全绿 77/77`
- 最近交付闭环（更早的历史里程碑已归档至 [CHANGELOG.md](CHANGELOG.md)）：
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
> 🟢 **[PASS]** `GlassMPV v0.1.0-beta.24`（`mistriver-lab/GlassMPV-Public` @ `c48809a`，CI Run `46661566155`，总耗时 `10m46s`）iOS 模拟器分模块测试全绿 77/77（`Executed 77 tests, with 0 failures (0 unexpected) in 122.748 (123.838) seconds`，覆盖 `GlassMPVTests` 23/23、`OpticalFlowAlgorithmTests` 20/20、`OpticalFlowSchedulingTests` 12/12、`LocalHTTPStreamProxyTests` 10/10、`CloudMediaAndPersistenceTests` 12/12）且 Release `iphoneos` 打包全绿，交付 `dist/GlassMPV-0.1.0-beta.24-b86-unsigned.ipa`（`4,243,944` bytes，`CFBundleIdentifier=com.glassmpv.player`，`CFBundleShortVersionString=0.1.0`，`CFBundleVersion=86`，含 `Assets.car` 与 `default.metallib`）；主仓本地 `pytest tests/test_project_integrity.py -v`（`6 passed in 0.37s`）PASS
<!-- AGY:REGRESSION:END -->
- **门禁评级**：🟢 [PASS]（本地 `pytest 6/6`、远程 macOS `GlassMPVTests 77/77` 与 Release Beta IPA 交付均已绿灯）
- **交付与工作区归档**：
  - 最新交付 IPA：`dist/GlassMPV-0.1.0-beta.24-b86-unsigned.ipa`（`4,243,944` bytes）。
  - 最新实机定因日志：`GlassMPV-Log-20261201-210605.txt`。
- **架构演进路线图**：
  - [x] **一期 A (`v0.1.0-beta.20`, Build 68)**：独立 `.metal` 预编译 `default.metallib` (`MTL_FAST_MATH=NO`) + BT.2020 10-bit P010 真 EDR (`.rgba16Float`) + `PlaybackBackendControlling` 接口抽象 + CI Homebrew 缓存与 `default.metallib` 门禁。
  - [x] **一期 B (`v0.1.0-beta.21`, Build 75)**：将 `VTOpticalFlowEngine.swift`、`LiquidGlassPlayerView.swift`、`LocalHTTPStreamProxy.swift` 与 `GlassMPVTests.swift` 拆分为聚焦单一职责的模块文件与 5 组独立 XCTest 套件。
  - [x] **二期 A (`v0.1.0-beta.21`, Build 75)**：完善 `PlaybackBackendControlling`、`PlaybackBackendCapabilities` 与 `PlaybackBackendRouter` 纯原生后端路由契约（保持零第三方 SPM 合规）。
  - [ ] **二期 B（可选外部内核扩展，需明确放宽 `.agents/rules/GEMINI.md` 零第三方依赖规则后开启）**：基于 `PlaybackBackendControlling` 引入 `KSPlayer` / `FFmpegKit` 解封装与 DTS/内封多轨字幕底座，与自研 GPU 光流 + `.rgba16Float` EDR 渲染管线融合。
