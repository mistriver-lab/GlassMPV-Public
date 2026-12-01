# 🧭 项目状态与会话交接中枢 (STATE.md)
> 🚨 **反重力智能体铁律**：每次开启新会话首轮静默读取本文件，并在回复开头输出 <50 字【现场复原快照】。

## 📌 项目基本元数据
- **工程名称**：`ipa开发`（私有主线 `mistriver-lab/GlassMPV` @ `0034132` / 公开 CI 镜像 `mistriver-lab/GlassMPV-Public` @ `0034132` | 最新交付 IPA `dist/GlassMPV-0.1.0-beta.21-b75-unsigned.ipa`）
- **当前阶段**：`已完成 v0.1.0-beta.21 (Build 75)：根治人物运动区与闪光灯花屏、上线全链路诊断遥测与 6 项真机硬件自测套件 (`RealDeviceDiagnosticSuite`)、完成演进计划一期 B 模块化拆分（20+ 职责模块 + 5 组独立 XCTest 套件）及二期 A 纯原生路由落地；CI Run 46610956385 全绿 69/69（3m19s）`
- **最后活跃时间**：`2026-12-01 17:12:00` | **最近安全快照**：`0034132`（CI Run `46610956385` 绿灯出包）
- **运行环境**：`Swift 6.0 / iOS 26+ / XcodeGen + GitHub Actions macOS CI (无本地 Xcode)`

---

## 🎯 当前核心推进焦点 (Active Focus)
`已完成 v0.1.0-beta.21 (Build 75)：抗人物运动/闪光灯花屏重构 + 6 项真机硬件自测 + 一期 B 全量模块化拆分与二期 A 纯原生路由；CI Run 46610956385 全绿 69/69`
- 最近交付闭环（更早的历史里程碑已归档至 [CHANGELOG.md](CHANGELOG.md)）：
    - **抗运动人物/闪光灯花屏 + 6 项真机硬件自测 + 一期 B 模块拆分 (`v0.1.0-beta.21`)**：
      - [Sources/Metal/PyramidOpticalFlow.metal](Sources/Metal/PyramidOpticalFlow.metal) 与 [Sources/Engine/MetalPyramidOpticalFlow.swift](Sources/Engine/MetalPyramidOpticalFlow.swift)：`patchMatchFeatureCost` 亮度/梯度 `0.50/0.50` 重平衡、`estimateFlowCoarse` 平坦 PQ 暗噪区 `2.4×` 位移正则、层间 3×3 中值滤波 (`medianFilterFlow3x3`)、5 邻域粗层传播、`computeSceneCutStats` 升级 8 指标（新增 `meanLumaDelta` / `signedFlashRatio` / `fbInconsistentRatio` / `maxFlowMag`）驱动 `.flashStrobe` / `.flowCollapse` 自动旁路熔断。
      - [Sources/Metal/VideoEnhancer.metal](Sources/Metal/VideoEnhancer.metal)：`splatFlowToMidpoint` 修复可见性优先级权重并将高 `fbErr` 高速向量降级为 `prio=1`（保露出区覆盖且绝不覆写干净像素），`displayFlowWarpYUVFragment` 新增光度与邻域跳变软阻尼。
      - [Sources/Engine/RealDeviceDiagnosticSuite.swift](Sources/Engine/RealDeviceDiagnosticSuite.swift)、[Sources/UI/PlayerCoordinator.swift](Sources/UI/PlayerCoordinator.swift)、[Sources/UI/PlayerDiagnosticAndSettingsSheets.swift](Sources/UI/PlayerDiagnosticAndSettingsSheets.swift)：修复云端 `avDelta`、`[remote][flow-anom]` 前 20 条全维日志、`drop(late/busy/in)` 细分、代理遥测 `proxyDiagnosticSummary()`、退回首页自检保留 `[上次会话缓存]`，并上线「一键运行真机 6 项硬件自测」。
      - 完成一期 B 全量模块拆分：`VTOpticalFlowEngine.swift` / `LiquidGlassPlayerView.swift` / `LocalHTTPStreamProxy.swift` / `GlassMPVTests.swift` 拆分为单一职责模块与 5 组 XCTest 套件，并完善 [Sources/Engine/PlaybackBackendProtocol.swift](Sources/Engine/PlaybackBackendProtocol.swift)（`PlaybackBackendCapabilities`、`PlaybackBackendRouter`）。
    - **一期架构基准重构（KSPlayer / Swiftfin 对标）(`v0.1.0-beta.20`)**：独立 `.metal` 预编译 `default.metallib` (`MTL_FAST_MATH=NO`)、BT.2020 + 10-bit P010 (`x420`/`xf20`) 真 EDR (`.rgba16Float` / `extendedLinearITUR_2020`) 与 `PlaybackBackendControlling` 接口抽象。

---

## 📚 领域规约与防复发门禁
- 工程专属铁律：[.agents/rules/GEMINI.md](.agents/rules/GEMINI.md)
- 历史踩坑与防复发沉淀：[docs/LESSONS_LEARNED.md](docs/LESSONS_LEARNED.md)
- 工程构建配置：[project.yml](project.yml) | 云端流水线：[.github/workflows/build-ios.yml](.github/workflows/build-ios.yml)

---

## 🧪 最近一次自动化门禁状态 (Latest Verification Gate)
<!-- AGY:REGRESSION:START -->
> 🟢 **[PASS]** `GlassMPV v0.1.0-beta.21`（`mistriver-lab/GlassMPV-Public` @ `0034132`，CI Run `46610956385`，总耗时 `3m19s`）iOS 模拟器分模块测试全绿 69/69（`Executed 69 tests, with 0 failures (0 unexpected) in 38.360 (39.910) seconds`，覆盖 `GlassMPVTests` 23/23、`OpticalFlowAlgorithmTests` 17/17、`OpticalFlowSchedulingTests` 12/12、`LocalHTTPStreamProxyTests` 9/9、`CloudMediaAndPersistenceTests` 8/8）且 Release `iphoneos` 打包全绿，交付 `dist/GlassMPV-0.1.0-beta.21-b75-unsigned.ipa`（`4,126,135` bytes，`CFBundleIdentifier=com.glassmpv.player`，`CFBundleShortVersionString=0.1.0`，`CFBundleVersion=75`，含 `Assets.car` 与 `default.metallib`）；主仓本地 `pytest tests/test_project_integrity.py -v`（`6 passed`）PASS
<!-- AGY:REGRESSION:END -->
- **门禁评级**：🟢 [PASS]（本地 `pytest 6/6`、远程 macOS `GlassMPVTests 69/69` 与 Release Beta IPA 交付均已绿灯）
- **交付与工作区归档**：
  - 最新交付 IPA：`dist/GlassMPV-0.1.0-beta.21-b75-unsigned.ipa`（`4,126,135` bytes）。
  - 最新实机定因日志：`GlassMPV-Log-20261201-155346.txt`。
- **架构演进路线图**：
  - [x] **一期 A (`v0.1.0-beta.20`, Build 68)**：独立 `.metal` 预编译 `default.metallib` (`MTL_FAST_MATH=NO`) + BT.2020 10-bit P010 真 EDR (`.rgba16Float`) + `PlaybackBackendControlling` 接口抽象 + CI Homebrew 缓存与 `default.metallib` 门禁。
  - [x] **一期 B (`v0.1.0-beta.21`, Build 75)**：将 `VTOpticalFlowEngine.swift`、`LiquidGlassPlayerView.swift`、`LocalHTTPStreamProxy.swift` 与 `GlassMPVTests.swift` 拆分为聚焦单一职责的模块文件与 5 组独立 XCTest 套件。
  - [x] **二期 A (`v0.1.0-beta.21`, Build 75)**：完善 `PlaybackBackendControlling`、`PlaybackBackendCapabilities` 与 `PlaybackBackendRouter` 纯原生后端路由契约（保持零第三方 SPM 合规）。
  - [ ] **二期 B（可选外部内核扩展，需明确放宽 `.agents/rules/GEMINI.md` 零第三方依赖规则后开启）**：基于 `PlaybackBackendControlling` 引入 `KSPlayer` / `FFmpegKit` 解封装与 DTS/内封多轨字幕底座，与自研 GPU 光流 + `.rgba16Float` EDR 渲染管线融合。
