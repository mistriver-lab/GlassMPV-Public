# 🧭 项目状态与会话交接中枢 (STATE.md)
> 🚨 **反重力智能体铁律**：每次开启新会话首轮静默读取本文件，并在回复开头输出 <50 字【现场复原快照】。

## 📌 项目基本元数据
- **工程名称**：`ipa开发`（私有主线 `mistriver-lab/GlassMPV` @ `9dbc0c4` / 公开 CI 镜像 `mistriver-lab/GlassMPV-Public` @ `9dbc0c4` | 最新交付 IPA `dist/GlassMPV-0.1.0-beta.33-b104-unsigned.ipa`）
- **当前阶段**：`已完成 v0.1.0-beta.33 (Build 104)：120fps 新增 45ms 单帧温和泄压 + 1920×1080 MetalFX 带宽收敛消除 avDelta 滚雪球爆丢、60fps+VTSR 1080p 预算守卫防 39.3ms 误杀、去重 [ane][color]、Self Check 第 3 行接入 last-session 快照、历史续播前置 beginSeek 防 t=0 闪现、切档先清旧缓冲降峰值内存；CI Run 46842892057 全绿 88/88`
- **最后活跃时间**：`2026-12-02 16:51:00` | **最近安全快照**：`9dbc0c4`（CI Run `46842892057` 绿灯出包）
- **运行环境**：`Swift 6.0 / iOS 26+ / XcodeGen + GitHub Actions macOS CI (无本地 Xcode)`

---

## 🎯 当前核心推进焦点 (Active Focus)
`已完成 v0.1.0-beta.33 (Build 104)：120fps 单帧温和泄压 + 1080p MetalFX 带宽收敛 + 保住 60fps VTSR 1080p + 4 项诊断/续播细节收口；CI Run 46842892057 全绿 88/88`
- 最近交付闭环（更早的历史里程碑已归档至 [CHANGELOG.md](file:///C:/Users/21920/Desktop/ipa开发/CHANGELOG.md)）：
    - **120fps 单帧温和泄压、1080p MetalFX 带宽收敛、保住 60fps+VTSR 与诊断/续播打磨 (`v0.1.0-beta.33`, Build 104)**：
      - [Sources/Engine/OpticalFlowSchedulingAndPacing.swift](Sources/Engine/OpticalFlowSchedulingAndPacing.swift)、[Sources/Engine/OpticalFlowPlayerController+RemoteStream.swift](Sources/Engine/OpticalFlowPlayerController+RemoteStream.swift)、[Sources/Engine/MetalVideoEnhancer.swift](Sources/Engine/MetalVideoEnhancer.swift)、[Sources/Models/VideoEnhancementOptions.swift](Sources/Models/VideoEnhancementOptions.swift)：`OpticalFlowFramePacer.dequeueNextFrame` 新增 `gentleCatchupLagSeconds`（96/120fps 设为 `45ms`，`dropped == 0` 互斥防双扣）与 `lateGraceSeconds` 收紧至 `115ms`，同时 `120fps` MetalFX HDR 目标收敛为 `1920×1080`（48/60/96fps 保持不变），降低 `8.33ms` 帧预算压力并避免滞后滚雪球至 `-200ms`。
      - [Sources/Engine/RemoteStreamOpticalFlowWorker.swift](Sources/Engine/RemoteStreamOpticalFlowWorker.swift)：新增 `effectiveBudgetGuardSourceIntervalMs`（`usedVTSR ? safe * 1.06 : safe`）防止 `39.3ms < 41.7ms` 满血 `60fps+VTSR` 被误关；`reconfigure` 空闲态即时 `teardownSession()` 并搭配 `releaseScalerResources()` 降低跨档内存峰值。
      - [Sources/Engine/VTOpticalFlowEngine.swift](Sources/Engine/VTOpticalFlowEngine.swift)、[Sources/Models/PlaybackTelemetry.swift](Sources/Models/PlaybackTelemetry.swift)、[Sources/UI/PlayerCoordinator.swift](Sources/UI/PlayerCoordinator.swift)：移除 `clearBufferedFrames()` 中重复重置 `didInspectFirstDecodedColor`、`SessionDiagnosticSummary` 新增 `opticalStatusSummary` 对齐停播后 `Self Check` 第 3 行、历史续播（`startAt > 0.25s`）前置 `beginSeek` 阻止 `t=0` 误呈现。
    - **补帧 HDR10 色彩/暗部亮度对齐直通层 + 120fps 队列反压与跨 Seek 状态机修复 (`v0.1.0-beta.32`, Build 102)**：
      - CI Run `46836763853` (`f665fb8`) 全绿 86/86，详见 [CHANGELOG.md](file:///C:/Users/21920/Desktop/ipa开发/CHANGELOG.md)。

---

## 📚 领域规约与防复发门禁
- 工程专属铁律：[.agents/rules/GEMINI.md](.agents/rules/GEMINI.md)
- 历史踩坑与防复发沉淀：[docs/LESSONS_LEARNED.md](docs/LESSONS_LEARNED.md)
- 工程构建配置：[project.yml](project.yml) | 云端流水线：[.github/workflows/build-ios.yml](.github/workflows/build-ios.yml)

---

## 🧪 最近一次自动化门禁状态 (Latest Verification Gate)
<!-- AGY:REGRESSION:START -->
> 🟢 **[PASS]** `GlassMPV v0.1.0-beta.33`（`mistriver-lab/GlassMPV-Public` @ `9dbc0c4`，CI Run `46842892057`，总耗时 `14m5s`）iOS 模拟器分模块测试全绿 88/88（`Executed 88 tests, with 0 failures (0 unexpected) in 157.541 (176.644) seconds`，覆盖 `CloudMediaAndPersistenceTests` 12/12、`GlassMPVTests` 25/25、`LocalHTTPStreamProxyTests` 12/12、`OpticalFlowAlgorithmTests` 22/22、`OpticalFlowSchedulingTests` 17/17）且 Release `iphoneos` 打包全绿，交付 `dist/GlassMPV-0.1.0-beta.33-b104-unsigned.ipa`（`4,354,909` bytes，`CFBundleIdentifier=com.glassmpv.player`，`CFBundleShortVersionString=0.1.0`，`CFBundleVersion=104`）；主仓本地 `pytest tests/test_project_integrity.py -v`（`6 passed in 0.47s`）PASS
<!-- AGY:REGRESSION:END -->
- **门禁评级**：🟢 [PASS]（本地 `pytest 6/6`、远程 macOS `GlassMPVTests 88/88` 与 Release Beta IPA 交付均已绿灯）
- **交付与工作区归档**：
  - 最新交付 IPA：`dist/GlassMPV-0.1.0-beta.33-b104-unsigned.ipa`（`4,354,909` bytes）。
  - 最新实机定因日志：`GlassMPV-Log-20261202-145723.txt` / 会话 `v0.1.0-beta.32 (Build 102)` 内联遥测。
- **架构演进路线图**：
  - [x] **一期 A (`v0.1.0-beta.20`, Build 68)**：独立 `.metal` 预编译 `default.metallib` (`MTL_FAST_MATH=NO`) + BT.2020 10-bit P010 真 EDR (`.rgba16Float`) + `PlaybackBackendControlling` 接口抽象 + CI Homebrew 缓存与 `default.metallib` 门禁。
  - [x] **一期 B (`v0.1.0-beta.21`, Build 75)**：将 `VTOpticalFlowEngine.swift`、`LiquidGlassPlayerView.swift`、`LocalHTTPStreamProxy.swift` 与 `GlassMPVTests.swift` 拆分为聚焦单一职责的模块文件与 5 组独立 XCTest 套件。
  - [x] **二期 A (`v0.1.0-beta.21`, Build 75)**：完善 `PlaybackBackendControlling`、`PlaybackBackendCapabilities` 与 `PlaybackBackendRouter` 纯原生后端路由契约（保持零第三方 SPM 合规）。
  - [ ] **二期 B（可选外部内核扩展，需明确放宽 `.agents/rules/GEMINI.md` 零第三方依赖规则后开启）**：基于 `PlaybackBackendControlling` 引入 `KSPlayer` / `FFmpegKit` 解封装与 DTS/内封多轨字幕底座，与自研 GPU 光流 + `.rgba16Float` EDR 渲染管线融合。
