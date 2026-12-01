# 🧭 项目状态与会话交接中枢 (STATE.md)
> 🚨 **反重力智能体铁律**：每次开启新会话首轮静默读取本文件，并在回复开头输出 <50 字【现场复原快照】。

## 📌 项目基本元数据
- **工程名称**：`ipa开发`（私有主线 `mistriver-lab/GlassMPV` @ `e65b11e` / 公开 CI 镜像 `mistriver-lab/GlassMPV-Public` @ `e65b11e` | 最新交付 IPA `dist/GlassMPV-0.1.0-beta.22-b79-unsigned.ipa`）
- **当前阶段**：`已完成 v0.1.0-beta.22 (Build 79)：上线 ANE 神经光流 / 4K 原生 GPU 光流双引擎实时热切换、256×144 局部闪光/撕裂零变形护栏 (`sanitizeLocalFlowReliability`)、4K EDR 片元 O(1) 提速及四宫格帧对比图 (.png) 抓拍导出（7 项硬件自测）；CI Run 46623185863 全绿 72/72`
- **最后活跃时间**：`2026-12-01 18:18:00` | **最近安全快照**：`e65b11e`（CI Run `46623185863` 绿灯出包）
- **运行环境**：`Swift 6.0 / iOS 26+ / XcodeGen + GitHub Actions macOS CI (无本地 Xcode)`

---

## 🎯 当前核心推进焦点 (Active Focus)
`已完成 v0.1.0-beta.22 (Build 79)：双引擎热切换（ANE 神经光流默认 zero-tearing + 4K GPU 锐度模式）+ 局部闪光零变形护栏与 4K 渲染提速 + 四宫格诊断 PNG 抓拍 + 7 项硬件自测；CI Run 46623185863 全绿 72/72`
- 最近交付闭环（更早的历史里程碑已归档至 [CHANGELOG.md](CHANGELOG.md)）：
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
> 🟢 **[PASS]** `GlassMPV v0.1.0-beta.22`（`mistriver-lab/GlassMPV-Public` @ `e65b11e`，CI Run `46623185863`，总耗时 `11m15s`）iOS 模拟器分模块测试全绿 72/72（`Executed 72 tests, with 0 failures (0 unexpected) in 47.574 (47.727) seconds`，覆盖 `GlassMPVTests` 23/23、`OpticalFlowAlgorithmTests` 19/19、`OpticalFlowSchedulingTests` 12/12、`LocalHTTPStreamProxyTests` 9/9、`CloudMediaAndPersistenceTests` 9/9）且 Release `iphoneos` 打包全绿，交付 `dist/GlassMPV-0.1.0-beta.22-b79-unsigned.ipa`（`4,159,470` bytes，`CFBundleIdentifier=com.glassmpv.player`，`CFBundleShortVersionString=0.1.0`，`CFBundleVersion=79`，含 `Assets.car` 与 `default.metallib`）；主仓本地 `pytest tests/test_project_integrity.py -v`（`6 passed`）PASS
<!-- AGY:REGRESSION:END -->
- **门禁评级**：🟢 [PASS]（本地 `pytest 6/6`、远程 macOS `GlassMPVTests 72/72` 与 Release Beta IPA 交付均已绿灯）
- **交付与工作区归档**：
  - 最新交付 IPA：`dist/GlassMPV-0.1.0-beta.22-b79-unsigned.ipa`（`4,159,470` bytes）。
  - 最新实机定因日志：`GlassMPV-Log-20261201-171653.txt`。
- **架构演进路线图**：
  - [x] **一期 A (`v0.1.0-beta.20`, Build 68)**：独立 `.metal` 预编译 `default.metallib` (`MTL_FAST_MATH=NO`) + BT.2020 10-bit P010 真 EDR (`.rgba16Float`) + `PlaybackBackendControlling` 接口抽象 + CI Homebrew 缓存与 `default.metallib` 门禁。
  - [x] **一期 B (`v0.1.0-beta.21`, Build 75)**：将 `VTOpticalFlowEngine.swift`、`LiquidGlassPlayerView.swift`、`LocalHTTPStreamProxy.swift` 与 `GlassMPVTests.swift` 拆分为聚焦单一职责的模块文件与 5 组独立 XCTest 套件。
  - [x] **二期 A (`v0.1.0-beta.21`, Build 75)**：完善 `PlaybackBackendControlling`、`PlaybackBackendCapabilities` 与 `PlaybackBackendRouter` 纯原生后端路由契约（保持零第三方 SPM 合规）。
  - [ ] **二期 B（可选外部内核扩展，需明确放宽 `.agents/rules/GEMINI.md` 零第三方依赖规则后开启）**：基于 `PlaybackBackendControlling` 引入 `KSPlayer` / `FFmpegKit` 解封装与 DTS/内封多轨字幕底座，与自研 GPU 光流 + `.rgba16Float` EDR 渲染管线融合。
