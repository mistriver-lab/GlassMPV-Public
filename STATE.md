# 🧭 项目状态与会话交接中枢 (STATE.md)
> 🚨 **反重力智能体铁律**：每次开启新会话首轮静默读取本文件，并在回复开头输出 <50 字【现场复原快照】。

## 📌 项目基本元数据
- **工程名称**：`ipa开发`（私有主线 `mistriver-lab/GlassMPV` @ `a00f888` / 公开 CI 镜像 `mistriver-lab/GlassMPV-Public` @ `a00f888` | 最新交付 IPA `dist/GlassMPV-0.1.0-beta.27-b91-unsigned.ipa`）
- **当前阶段**：`已完成 v0.1.0-beta.27 (Build 91)：下线撕裂 4K GPU UI 并自动迁移旧偏好回 ANE 神经；真机硬件自测扩展至 8 项，新增 Apple 原生 AI 超分 VTLowLatencySuperResolutionScaler、2× 时空联合插帧 (spatialScaleFactor: 2) 与 MetalFX HDR 真实毫秒耗时基准探针；CI Run 46796431248 全绿 82/82`
- **最后活跃时间**：`2026-12-02 10:50:30` | **最近安全快照**：`a00f888`（CI Run `46796431248` 绿灯出包）
- **运行环境**：`Swift 6.0 / iOS 26+ / XcodeGen + GitHub Actions macOS CI (无本地 Xcode)`

---

## 🎯 当前核心推进焦点 (Active Focus)
`已完成 v0.1.0-beta.27 (Build 91)：下线易撕裂「4K GPU」UI 选项 + 新增 Apple 原生 ANE 神经视频超分 (VTLowLatencySuperResolutionScaler) 与时空联合 2× 基准探针；CI Run 46796431248 全绿 82/82`
- 最近交付闭环（更早的历史里程碑已归档至 [CHANGELOG.md](CHANGELOG.md)）：
    - **下线撕裂 4K GPU 选项 & Apple 原生 ANE 超分真机基准探针 (`v0.1.0-beta.27`)**：
      - [Sources/UI/PlayerUnifiedSettingsSheet.swift](Sources/UI/PlayerUnifiedSettingsSheet.swift)、[Sources/UI/PlayerDiagnosticAndSettingsSheets.swift](Sources/UI/PlayerDiagnosticAndSettingsSheets.swift)、[Sources/UI/LiquidGlassPlayerView.swift](Sources/UI/LiquidGlassPlayerView.swift)：依据 `GlassMPV-Log-20261202-102626.txt`（矢量 `fbBad=86.1%` 撕裂实证），正式从 UI 移除 `4K GPU` 切换入口，并在进入播放器时自动将历史 `.gpu4KNative` 偏好迁回零撕裂 `ANE 神经`。
      - [Sources/Engine/RealDeviceDiagnosticSuite.swift](Sources/Engine/RealDeviceDiagnosticSuite.swift)、[Sources/UI/PlayerCoordinator.swift](Sources/UI/PlayerCoordinator.swift)、[tests/GlassMPVTests.swift](tests/GlassMPVTests.swift)：真机自测扩展至 8 项，新增 `runANENeuralSuperResolutionBenchmark()` 同场实测 `VTLowLatencySuperResolutionScalerConfiguration`（`720p`/`1080p`）、`VTLowLatencyFrameInterpolationConfiguration(spatialScaleFactor: 2)`（`540p`/`720p`/`1080p`）与 `MetalFX HDR`（`720p→1260p`）的真机支持与单帧耗时。
    - **高刷 MetalFX HDR 清晰度、120fps 队列、热关释放、清晰度标注与代理端口自愈 (`v0.1.0-beta.26`)**：
      - [Sources/Models/VideoEnhancementOptions.swift](Sources/Models/VideoEnhancementOptions.swift)、[Sources/Engine/MetalVideoEnhancer.swift](Sources/Engine/MetalVideoEnhancer.swift)、[Sources/Engine/VTOpticalFlowEngine.swift](Sources/Engine/VTOpticalFlowEngine.swift)：解除 `outputFPS > 65.0` 对 `effectiveUpscaleBudget` 与 `recommendedAutoMetalFXDimensions` 的封锁及 `1600px` 画布倒扣；正常温度 60/96/120fps 全程启用 `MTLFXSpatialScaler(.hdr)` 重建至 `2240×1260`、温热态保底 `1920×1080`，强化线性无光晕 CAS 参数 (`0.52`/`0.42`)，并使全部画质预设兼容降采样光流 MetalFX 重建。
      - [Sources/Engine/RemoteStreamOpticalFlowWorker.swift](Sources/Engine/RemoteStreamOpticalFlowWorker.swift)、[Sources/Engine/OpticalFlowPlayerController+RemoteStream.swift](Sources/Engine/OpticalFlowPlayerController+RemoteStream.swift)：新增 `recommendedRemoteANEQueueCap`（封顶 `12/12/15/18` 帧）收敛 `120fps` 队列滞后与 `late` 丢帧；热关闭补帧通过 `shutdown()` + `releaseScalerResources()` 确定性释放 ANE 与 MetalFX 显存，并用 `remoteInterpolationActiveFlag` 阻止迟到批次覆盖直通状态。
      - [Sources/Engine/LocalHTTPStreamProxy.swift](Sources/Engine/LocalHTTPStreamProxy.swift)、[Sources/UI/PlayerCoordinator.swift](Sources/UI/PlayerCoordinator.swift)、[Sources/UI/LiquidGlassPlayerView.swift](Sources/UI/LiquidGlassPlayerView.swift)、[Sources/UI/PlayerUnifiedSettingsSheet.swift](Sources/UI/PlayerUnifiedSettingsSheet.swift)：新增 `isLoopbackPortAccepting` TCP 回环探活、`restartListener()`/`refreshListenerIfNeeded()`、`scenePhase == .active` 自动重建及 `-1004` 原地重建重试；为 `switchStreamVariant` 引入 `isAutoFallback` 防止回退死循环，同时把不可播 `原画直链` 标注原因并沉底，保持夸克 4K/2K/1080P+/1080P/720P/流畅 全档位自由切换。
    - **代理扩容、实时缓冲网速、HDR/120fps 优化与电影感界面升级 (`v0.1.0-beta.25`)**：

---

## 📚 领域规约与防复发门禁
- 工程专属铁律：[.agents/rules/GEMINI.md](.agents/rules/GEMINI.md)
- 历史踩坑与防复发沉淀：[docs/LESSONS_LEARNED.md](docs/LESSONS_LEARNED.md)
- 工程构建配置：[project.yml](project.yml) | 云端流水线：[.github/workflows/build-ios.yml](.github/workflows/build-ios.yml)

---

## 🧪 最近一次自动化门禁状态 (Latest Verification Gate)
<!-- AGY:REGRESSION:START -->
> 🟢 **[PASS]** `GlassMPV v0.1.0-beta.27`（`mistriver-lab/GlassMPV-Public` @ `a00f888`，CI Run `46796431248`，总耗时 `12m23s`）iOS 模拟器分模块测试全绿 82/82（`Executed 82 tests, with 0 failures (0 unexpected) in 162.882 (165.638) seconds`，覆盖 `GlassMPVTests` 25/25、`OpticalFlowAlgorithmTests` 20/20、`OpticalFlowSchedulingTests` 13/13、`LocalHTTPStreamProxyTests` 12/12、`CloudMediaAndPersistenceTests` 12/12）且 Release `iphoneos` 打包全绿，交付 `dist/GlassMPV-0.1.0-beta.27-b91-unsigned.ipa`（`4,299,035` bytes，`CFBundleIdentifier=com.glassmpv.player`，`CFBundleShortVersionString=0.1.0`，`CFBundleVersion=91`）；主仓本地 `pytest tests/test_project_integrity.py -v`（`6 passed in 0.63s`）PASS
<!-- AGY:REGRESSION:END -->
- **门禁评级**：🟢 [PASS]（本地 `pytest 6/6`、远程 macOS `GlassMPVTests 82/82` 与 Release Beta IPA 交付均已绿灯）
- **交付与工作区归档**：
  - 最新交付 IPA：`dist/GlassMPV-0.1.0-beta.27-b91-unsigned.ipa`（`4,299,035` bytes）。
  - 最新实机定因日志：`GlassMPV-Log-20261202-102626.txt`。
- **架构演进路线图**：
  - [x] **一期 A (`v0.1.0-beta.20`, Build 68)**：独立 `.metal` 预编译 `default.metallib` (`MTL_FAST_MATH=NO`) + BT.2020 10-bit P010 真 EDR (`.rgba16Float`) + `PlaybackBackendControlling` 接口抽象 + CI Homebrew 缓存与 `default.metallib` 门禁。
  - [x] **一期 B (`v0.1.0-beta.21`, Build 75)**：将 `VTOpticalFlowEngine.swift`、`LiquidGlassPlayerView.swift`、`LocalHTTPStreamProxy.swift` 与 `GlassMPVTests.swift` 拆分为聚焦单一职责的模块文件与 5 组独立 XCTest 套件。
  - [x] **二期 A (`v0.1.0-beta.21`, Build 75)**：完善 `PlaybackBackendControlling`、`PlaybackBackendCapabilities` 与 `PlaybackBackendRouter` 纯原生后端路由契约（保持零第三方 SPM 合规）。
  - [ ] **二期 B（可选外部内核扩展，需明确放宽 `.agents/rules/GEMINI.md` 零第三方依赖规则后开启）**：基于 `PlaybackBackendControlling` 引入 `KSPlayer` / `FFmpegKit` 解封装与 DTS/内封多轨字幕底座，与自研 GPU 光流 + `.rgba16Float` EDR 渲染管线融合。
