# 🧭 项目状态与会话交接中枢 (STATE.md)
> 🚨 **反重力智能体铁律**：每次开启新会话首轮静默读取本文件，并在回复开头输出 <50 字【现场复原快照】。

## 📌 项目基本元数据
- **工程名称**：`ipa开发`（私有主线 `mistriver-lab/GlassMPV` @ `d07fce3` / 公开 CI 镜像 `mistriver-lab/GlassMPV-Public` @ `d07fce3` | 最新交付 IPA `dist/GlassMPV-0.1.0-beta.23-b82-unsigned.ipa`）
- **当前阶段**：`已完成 v0.1.0-beta.23 (Build 82)：上线 FP16 真 HDR MetalFX 空间超分（yuvToLinearEDRClean + .rgba16Float + colorProcessingMode=.hdr + 线性域去光晕 CAS）、屏幕自适应 ANE 梯级分辨率阶梯（2× 探测 2240×1260 / 60fps 1600×900 / 120fps 720p+MetalFX HDR）及 50ms 流容器魔数嗅探秒级切回 夸克 4K；CI Run 46640778297 全绿 74/74`
- **最后活跃时间**：`2026-12-01 20:07:30` | **最近安全快照**：`d07fce3`（CI Run `46640778297` 绿灯出包）
- **运行环境**：`Swift 6.0 / iOS 26+ / XcodeGen + GitHub Actions macOS CI (无本地 Xcode)`

---

## 🎯 当前核心推进焦点 (Active Focus)
`已完成 v0.1.0-beta.23 (Build 82)：FP16 真 HDR MetalFX 空间超分 + 屏幕自适应 ANE 分辨率阶梯 + 50ms MKV/HTML 魔数嗅探直连快退（含 夸克 4K 优先回退）；CI Run 46640778297 全绿 74/74`
- 最近交付闭环（更早的历史里程碑已归档至 [CHANGELOG.md](CHANGELOG.md)）：
    - **HDR MetalFX 超分 + 自适应清晰度阶梯 + 50ms 原画魔数嗅探 (`v0.1.0-beta.23`)**：
      - [Sources/Metal/VideoEnhancer.metal](Sources/Metal/VideoEnhancer.metal) 与 [Sources/Engine/MetalVideoEnhancer.swift](Sources/Engine/MetalVideoEnhancer.swift)：新增 `yuvToLinearEDRClean`、`bicubicUpscaleHDR` 及片元 `compareMode == 4u` 线性 BT.2020 HDR 无光晕 CAS + `edrSoftKneeF`；真机开启 `.rgba16Float` + `MTLFXSpatialScaler` `.hdr` 模式，解除 `isDrawableEDR` 下自动 MetalFX 禁用，让 ANE 1080p/900p/720p HDR 插帧画面实时超分至屏幕分辨率（如 `2293×1290`）。
      - [Sources/Engine/RemoteStreamOpticalFlowWorker.swift](Sources/Engine/RemoteStreamOpticalFlowWorker.swift)：新增 `resolutionCaps(forTargetFPS:maxInterpolatedFrames:screenMaxLongSide:screenMaxShortSide:)`，按帧率预算梯级探测清晰度（`2×` 尝试 `2240×1260 → 1920×1080 → 1440×810`、`60fps` `1600×900 → 1440×810 → 1280×720`、`96fps` `1440×810 → 1280×720`、`120fps` `1280×720` 配 GPU MetalFX HDR）。
      - [Sources/Engine/LocalHTTPStreamProxy.swift](Sources/Engine/LocalHTTPStreamProxy.swift)、[Sources/Engine/ProxyUpstreamRelays.swift](Sources/Engine/ProxyUpstreamRelays.swift)、[Sources/Engine/VTOpticalFlowEngine.swift](Sources/Engine/VTOpticalFlowEngine.swift)、[Sources/Engine/OpticalFlowPlayerController+RemoteStream.swift](Sources/Engine/OpticalFlowPlayerController+RemoteStream.swift)、[Sources/UI/PlayerCoordinator.swift](Sources/UI/PlayerCoordinator.swift)：新增 `StreamContainerMagicProbe` 在首包 `offset 0`（~50ms）即拦截 MKV/HTML/JSON/AVI/FLV 等原生不兼容直链容器并触发单次回退，并在切向 `原画直链` 时清理过期 `夸克 4K` 黑名单。
    - **双引擎路由与局部防撕裂 + 四宫格诊断抓拍 (`v0.1.0-beta.22`)**：
      - [Sources/Models/OpticalFlowOptions.swift](Sources/Models/OpticalFlowOptions.swift)、[Sources/Models/UserPreferencesStore.swift](Sources/Models/UserPreferencesStore.swift)、[Sources/Engine/RemoteStreamOpticalFlowWorker.swift](Sources/Engine/RemoteStreamOpticalFlowWorker.swift)、[Sources/UI/PlayerCoordinator.swift](Sources/UI/PlayerCoordinator.swift)：新增 `InterpolationEnginePreference`（`.aneNeural` 默认 / `.gpu4KNative`），在 [PlayerUnifiedSettingsSheet.swift](Sources/UI/PlayerUnifiedSettingsSheet.swift) 与 [PlayerDiagnosticAndSettingsSheets.swift](Sources/UI/PlayerDiagnosticAndSettingsSheets.swift) 支持播放中分段热切换；4K 云端默认走 Apple ANE 神经网络插帧，失败时自动回退 Metal GPU 光流。
      - [Sources/Metal/PyramidOpticalFlow.metal](Sources/Metal/PyramidOpticalFlow.metal)、[Sources/Engine/MetalPyramidOpticalFlow.swift](Sources/Engine/MetalPyramidOpticalFlow.swift)、[Sources/Metal/VideoEnhancer.metal](Sources/Metal/VideoEnhancer.metal)：在 `computeSceneCutStats` 之后新增 `sanitizeLocalFlowReliability`（`256×144` 清零 1%–6% 局部闪光与错配撕裂矢量）及 `resolveMidpointFlowAndVisibility` 邻域跳变检查，并将 4K 片元 `displayFlowWarpYUVFragment` 降为 O(1) 原位护栏消除 `18.01ms` 渲染瓶颈。
      - [Sources/Engine/RealDeviceDiagnosticSuite.swift](Sources/Engine/RealDeviceDiagnosticSuite.swift) 与 [Sources/Engine/VTOpticalFlowEngine.swift](Sources/Engine/VTOpticalFlowEngine.swift)：新增 `FlowDiagnosticSnapshotBuilder`（1280×720 四宫格 PNG：Prev / Curr / Interpolated / 热力图）并接入日志中心一键导出，真机自测升级至 **7 项**。
    - **抗运动人物/闪光灯花屏 + 6 项真机硬件自测 + 一期 B 模块拆分 (`v0.1.0-beta.21`)**：
      - [Sources/Metal/PyramidOpticalFlow.metal](Sources/Metal/PyramidOpticalFlow.metal) 与 [Sources/Engine/MetalPyramidOpticalFlow.swift](Sources/Engine/MetalPyramidOpticalFlow.swift)：`patchMatchFeatureCost` 亮度/梯度 `0.50/0.50` 重平衡、平坦 PQ 暗噪正则、层间中值滤波、`computeSceneCutStats` 8 维统计。
      - 一期 B 模块拆分与二期 A 路由：[Sources/Engine/PlaybackBackendProtocol.swift](Sources/Engine/PlaybackBackendProtocol.swift)（`PlaybackBackendCapabilities`、`PlaybackBackendRouter`）。

---

## 📚 领域规约与防复发门禁
- 工程专属铁律：[.agents/rules/GEMINI.md](.agents/rules/GEMINI.md)
- 历史踩坑与防复发沉淀：[docs/LESSONS_LEARNED.md](docs/LESSONS_LEARNED.md)
- 工程构建配置：[project.yml](project.yml) | 云端流水线：[.github/workflows/build-ios.yml](.github/workflows/build-ios.yml)

---

## 🧪 最近一次自动化门禁状态 (Latest Verification Gate)
<!-- AGY:REGRESSION:START -->
> 🟢 **[PASS]** `GlassMPV v0.1.0-beta.23`（`mistriver-lab/GlassMPV-Public` @ `d07fce3`，CI Run `46640778297`，总耗时 `11m59s`）iOS 模拟器分模块测试全绿 74/74（`Executed 74 tests, with 0 failures (0 unexpected) in 168.005 (178.209) seconds`，覆盖 `GlassMPVTests` 23/23、`OpticalFlowAlgorithmTests` 20/20、`OpticalFlowSchedulingTests` 12/12、`LocalHTTPStreamProxyTests` 10/10、`CloudMediaAndPersistenceTests` 9/9）且 Release `iphoneos` 打包全绿，交付 `dist/GlassMPV-0.1.0-beta.23-b82-unsigned.ipa`（`4,170,308` bytes，`CFBundleIdentifier=com.glassmpv.player`，`CFBundleShortVersionString=0.1.0`，`CFBundleVersion=82`，含 `Assets.car` 与 `default.metallib`）；主仓本地 `pytest tests/test_project_integrity.py -v`（`6 passed in 0.37s`）PASS
<!-- AGY:REGRESSION:END -->
- **门禁评级**：🟢 [PASS]（本地 `pytest 6/6`、远程 macOS `GlassMPVTests 74/74` 与 Release Beta IPA 交付均已绿灯）
- **交付与工作区归档**：
  - 最新交付 IPA：`dist/GlassMPV-0.1.0-beta.23-b82-unsigned.ipa`（`4,170,308` bytes）。
  - 最新实机定因日志：`GlassMPV-Log-20261201-192342.txt`。
- **架构演进路线图**：
  - [x] **一期 A (`v0.1.0-beta.20`, Build 68)**：独立 `.metal` 预编译 `default.metallib` (`MTL_FAST_MATH=NO`) + BT.2020 10-bit P010 真 EDR (`.rgba16Float`) + `PlaybackBackendControlling` 接口抽象 + CI Homebrew 缓存与 `default.metallib` 门禁。
  - [x] **一期 B (`v0.1.0-beta.21`, Build 75)**：将 `VTOpticalFlowEngine.swift`、`LiquidGlassPlayerView.swift`、`LocalHTTPStreamProxy.swift` 与 `GlassMPVTests.swift` 拆分为聚焦单一职责的模块文件与 5 组独立 XCTest 套件。
  - [x] **二期 A (`v0.1.0-beta.21`, Build 75)**：完善 `PlaybackBackendControlling`、`PlaybackBackendCapabilities` 与 `PlaybackBackendRouter` 纯原生后端路由契约（保持零第三方 SPM 合规）。
  - [ ] **二期 B（可选外部内核扩展，需明确放宽 `.agents/rules/GEMINI.md` 零第三方依赖规则后开启）**：基于 `PlaybackBackendControlling` 引入 `KSPlayer` / `FFmpegKit` 解封装与 DTS/内封多轨字幕底座，与自研 GPU 光流 + `.rgba16Float` EDR 渲染管线融合。
