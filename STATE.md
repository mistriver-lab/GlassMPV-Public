# 🧭 项目状态与会话交接中枢 (STATE.md)
> 🚨 **反重力智能体铁律**：每次开启新会话首轮静默读取本文件，并在回复开头输出 <50 字【现场复原快照】。

## 📌 项目基本元数据
- **工程名称**：`ipa开发`（私有主线 `mistriver-lab/GlassMPV` @ `ca980ac` / 公开 CI 镜像 `mistriver-lab/GlassMPV-Public` @ `ca980ac` | 最新交付 IPA `dist/GlassMPV-0.1.0-beta.34-b106-unsigned.ipa`）
- **当前阶段**：`已完成 v0.1.0-beta.34 (Build 106)：精简并聚焦 2× / 60fps / 120fps 三档位（移除 96fps），实装分档抗发热降频与防连环降级（1080p 原画及温热 120fps 卸除 MetalFX 与双尺度 deblur 消 busy=232、温热让渡 .latencyCritical、温热禁用 VTSR 1080p 稳守 60fps 720p、全降档路径清输入积压与重置预热窗口防连坐跌 2×）；CI Run 46848884290 全绿 88/88`
- **最后活跃时间**：`2026-12-02 17:26:00` | **最近安全快照**：`ca980ac`（CI Run `46848884290` 绿灯出包）
- **运行环境**：`Swift 6.0 / iOS 26+ / XcodeGen + GitHub Actions macOS CI (无本地 Xcode)`

---

## 🎯 当前核心推进焦点 (Active Focus)
`已完成 v0.1.0-beta.34 (Build 106)：精简三档位 (2× / 60fps / 120fps) + 分档抗发热降频 (GPU/VTSR/.latencyCritical) 与降档清积压防连坐；CI Run 46848884290 全绿 88/88`
- 最近交付闭环（更早的历史里程碑已归档至 [CHANGELOG.md](file:///C:/Users/21920/Desktop/ipa开发/CHANGELOG.md)）：
    - **精简 2× / 60fps / 120fps 三档定向抗发热降频与防连环降级 (`v0.1.0-beta.34`, Build 106)**：
      - [Sources/Models/OpticalFlowOptions.swift](Sources/Models/OpticalFlowOptions.swift)、[Sources/Engine/OpticalFlowPlanningAndBudget.swift](Sources/Engine/OpticalFlowPlanningAndBudget.swift)、[Sources/Engine/OpticalFlowPlayerController+RemoteStream.swift](Sources/Engine/OpticalFlowPlayerController+RemoteStream.swift)、[Sources/UI/LiquidGlassPlayerView.swift](Sources/UI/LiquidGlassPlayerView.swift)：精简目标档位至 `2×`、`60fps`、`120fps`，移除中间过渡档 `96fps`。
      - [Sources/Engine/MetalVideoEnhancer.swift](Sources/Engine/MetalVideoEnhancer.swift)、[Sources/Models/VideoEnhancementOptions.swift](Sources/Models/VideoEnhancementOptions.swift)、[Sources/Engine/VTOpticalFlowEngine.swift](Sources/Engine/VTOpticalFlowEngine.swift)、[Sources/UI/PlayerCoordinator.swift](Sources/UI/PlayerCoordinator.swift)：`min(inW,inH) >= 1000` 及温热 `.fair` 下的 `120fps` 卸载 `MetalFX HDR` 多 Pass 与双尺度 `deblur`，立即释放冗余纹理消除 `busy=232`；`.latencyCritical` 仅在 `.nominal + .fps120` 挂载并随 `thermalStateDidChangeNotification` 实时同步。
      - [Sources/Engine/RemoteStreamOpticalFlowWorker.swift](Sources/Engine/RemoteStreamOpticalFlowWorker.swift)：`shouldEnableANEVTSuperResolution` 门控仅在 `.nominal` 启用 `VTSR 1080p`；新增 `clearPendingInputsForTransition()`，在 VTSR 回退与 `downgradeTargetFPS` 时清空积压与跳过计数并重置 `warmupPairsRemaining = 6`，根除连坐跌回 `2×`。
    - **120fps 单帧温和泄压、1080p MetalFX 带宽收敛、保住 60fps+VTSR 与诊断/续播打磨 (`v0.1.0-beta.33`, Build 104)**：
      - CI Run `46842892057` (`9dbc0c4`) 全绿 88/88，详见 [CHANGELOG.md](file:///C:/Users/21920/Desktop/ipa开发/CHANGELOG.md)。

---

## 📚 领域规约与防复发门禁
- 工程专属铁律：[.agents/rules/GEMINI.md](.agents/rules/GEMINI.md)
- 历史踩坑与防复发沉淀：[docs/LESSONS_LEARNED.md](docs/LESSONS_LEARNED.md)
- 工程构建配置：[project.yml](project.yml) | 云端流水线：[.github/workflows/build-ios.yml](.github/workflows/build-ios.yml)

---

## 🧪 最近一次自动化门禁状态 (Latest Verification Gate)
<!-- AGY:REGRESSION:START -->
> 🟢 **[PASS]** `GlassMPV v0.1.0-beta.34`（`mistriver-lab/GlassMPV-Public` @ `ca980ac`，CI Run `46848884290`，总耗时 `11m32s`）iOS 模拟器分模块测试全绿 88/88（`Executed 88 tests, with 0 failures (0 unexpected) in 149.525 (149.945) seconds`，覆盖 `CloudMediaAndPersistenceTests` 12/12、`GlassMPVTests` 25/25、`LocalHTTPStreamProxyTests` 12/12、`OpticalFlowAlgorithmTests` 22/22、`OpticalFlowSchedulingTests` 17/17）且 Release `iphoneos` 打包全绿，交付 `dist/GlassMPV-0.1.0-beta.34-b106-unsigned.ipa`（`4,354,192` bytes，`CFBundleIdentifier=com.glassmpv.player`，`CFBundleShortVersionString=0.1.0`，`CFBundleVersion=106`）；主仓本地 `pytest tests/test_project_integrity.py -v`（`6 passed in 0.46s`）PASS
<!-- AGY:REGRESSION:END -->
- **门禁评级**：🟢 [PASS]（本地 `pytest 6/6`、远程 macOS `GlassMPVTests 88/88` 与 Release Beta IPA 交付均已绿灯）
- **交付与工作区归档**：
  - 最新交付 IPA：`dist/GlassMPV-0.1.0-beta.34-b106-unsigned.ipa`（`4,354,192` bytes）。
  - 最新实机定因日志：`GlassMPV-Log-20261202-165603.txt`。
- **架构演进路线图**：
  - [x] **一期 A (`v0.1.0-beta.20`, Build 68)**：独立 `.metal` 预编译 `default.metallib` (`MTL_FAST_MATH=NO`) + BT.2020 10-bit P010 真 EDR (`.rgba16Float`) + `PlaybackBackendControlling` 接口抽象 + CI Homebrew 缓存与 `default.metallib` 门禁。
  - [x] **一期 B (`v0.1.0-beta.21`, Build 75)**：将 `VTOpticalFlowEngine.swift`、`LiquidGlassPlayerView.swift`、`LocalHTTPStreamProxy.swift` 与 `GlassMPVTests.swift` 拆分为聚焦单一职责的模块文件与 5 组独立 XCTest 套件。
  - [x] **二期 A (`v0.1.0-beta.21`, Build 75)**：完善 `PlaybackBackendControlling`、`PlaybackBackendCapabilities` 与 `PlaybackBackendRouter` 纯原生后端路由契约（保持零第三方 SPM 合规）。
  - [ ] **二期 B（可选外部内核扩展，需明确放宽 `.agents/rules/GEMINI.md` 零第三方依赖规则后开启）**：基于 `PlaybackBackendControlling` 引入 `KSPlayer` / `FFmpegKit` 解封装与 DTS/内封多轨字幕底座，与自研 GPU 光流 + `.rgba16Float` EDR 渲染管线融合。
