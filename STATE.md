# 🧭 项目状态与会话交接中枢 (STATE.md)
> 🚨 **反重力智能体铁律**：每次开启新会话首轮静默读取本文件，并在回复开头输出 <50 字【现场复原快照】。

## 📌 项目基本元数据
- **工程名称**：`ipa开发`（私有主线 `mistriver-lab/GlassMPV` @ `fcbd807` / 公开 CI 镜像 `mistriver-lab/GlassMPV-Public` @ `fcbd807` | 最新交付 IPA `dist/GlassMPV-0.1.0-beta.30-b97-unsigned.ipa`）
- **当前阶段**：`已完成 v0.1.0-beta.30 (Build 97)：彻底修复补帧越开越暗四大 HDR 亮度缺陷（解锁 4.0x EDR headroom + PQ 白点 125 nits + 消除 MetalFX 前置二次压暗 + 归零 clarity + 前置缩放色彩附件）；消除 60fps 切档 2 秒卡顿（稳落 1280×720）；正式为 60fps 接入 Apple 原生 AI 视频超分 VTLowLatencySuperResolutionScaler (720p→1920×1080) 与超预算无感退回护栏，Check #8 新增 ANE60+VTSR2x 端到端耗时探针；CI Run 46808336131 全绿 83/83`
- **最后活跃时间**：`2026-12-02 12:24:48` | **最近安全快照**：`fcbd807`（CI Run `46808336131` 绿灯出包）
- **运行环境**：`Swift 6.0 / iOS 26+ / XcodeGen + GitHub Actions macOS CI (无本地 Xcode)`

---

## 🎯 当前核心推进焦点 (Active Focus)
`已完成 v0.1.0-beta.30 (Build 97)：修复全档位 HDR 补帧变暗 + 消除 60fps 切档卡顿 + 接入 Apple 原生 AI 超分 VTSR (720p→1080p)；CI Run 46808336131 全绿 83/83`
- 最近交付闭环（更早的历史里程碑已归档至 [CHANGELOG.md](file:///C:/Users/21920/Desktop/ipa开发/CHANGELOG.md)）：
    - **修复 HDR 补帧变暗 & 60fps 接入 Apple 原生 VTSR 1080p AI 超分 (`v0.1.0-beta.30`)**：
      - [Sources/Engine/SampleBufferDisplayContainerView.swift](Sources/Engine/SampleBufferDisplayContainerView.swift)、[Sources/Metal/VideoEnhancer.metal](Sources/Metal/VideoEnhancer.metal)、[Sources/Engine/MetalVideoEnhancer.swift](Sources/Engine/MetalVideoEnhancer.swift)：新增 `resolveTargetEDRHeadroom` 打破 `current=1.20x` 反馈死锁主动申请高达 `4.0x` EDR 动态余量；HDR10 PQ 参考白从 `203.0f` 调优为 `125.0f`；去除 `yuvToLinearEDRClean` 前置 `edrSoftKneeF` 消除二次压暗；归零默认 `clarityStrength`。
      - [Sources/Engine/RemoteStreamOpticalFlowWorker.swift](Sources/Engine/RemoteStreamOpticalFlowWorker.swift)、[Sources/Engine/RealDeviceDiagnosticSuite.swift](Sources/Engine/RealDeviceDiagnosticSuite.swift)：前置 `CVBufferPropagateAttachments`；24fps→60fps 恢复直落 `1280×720` 消除 810p 切档 2s 卡顿；为 `60fps` 接入 `VTLowLatencySuperResolutionScaler (1.5× -> 1920×1080)` 及 4K 原帧同分缩放，配备 4 对超预算无缝回退 `720p + MetalFX HDR` 护栏，Check #8 新增 `ANE60+VTSR2x` 端到端耗时探针。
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
> 🟢 **[PASS]** `GlassMPV v0.1.0-beta.30`（`mistriver-lab/GlassMPV-Public` @ `fcbd807`，CI Run `46808336131`，总耗时 `10m5s`）iOS 模拟器分模块测试全绿 83/83（`Executed 83 tests, with 0 failures (0 unexpected) in 117.245 (118.023) seconds`，覆盖 `GlassMPVTests` 25/25、`OpticalFlowAlgorithmTests` 21/21、`OpticalFlowSchedulingTests` 13/13、`LocalHTTPStreamProxyTests` 12/12、`CloudMediaAndPersistenceTests` 12/12）且 Release `iphoneos` 打包全绿，交付 `dist/GlassMPV-0.1.0-beta.30-b97-unsigned.ipa`（`4,335,089` bytes，`CFBundleIdentifier=com.glassmpv.player`，`CFBundleShortVersionString=0.1.0`，`CFBundleVersion=97`）；主仓本地 `pytest tests/test_project_integrity.py -v`（`6 passed in 0.47s`）PASS
<!-- AGY:REGRESSION:END -->
- **门禁评级**：🟢 [PASS]（本地 `pytest 6/6`、远程 macOS `GlassMPVTests 83/83` 与 Release Beta IPA 交付均已绿灯）
- **交付与工作区归档**：
  - 最新交付 IPA：`dist/GlassMPV-0.1.0-beta.30-b97-unsigned.ipa`（`4,335,089` bytes）。
  - 最新实机定因日志：`GlassMPV-Log-20261202-115136.txt`。
- **架构演进路线图**：
  - [x] **一期 A (`v0.1.0-beta.20`, Build 68)**：独立 `.metal` 预编译 `default.metallib` (`MTL_FAST_MATH=NO`) + BT.2020 10-bit P010 真 EDR (`.rgba16Float`) + `PlaybackBackendControlling` 接口抽象 + CI Homebrew 缓存与 `default.metallib` 门禁。
  - [x] **一期 B (`v0.1.0-beta.21`, Build 75)**：将 `VTOpticalFlowEngine.swift`、`LiquidGlassPlayerView.swift`、`LocalHTTPStreamProxy.swift` 与 `GlassMPVTests.swift` 拆分为聚焦单一职责的模块文件与 5 组独立 XCTest 套件。
  - [x] **二期 A (`v0.1.0-beta.21`, Build 75)**：完善 `PlaybackBackendControlling`、`PlaybackBackendCapabilities` 与 `PlaybackBackendRouter` 纯原生后端路由契约（保持零第三方 SPM 合规）。
  - [ ] **二期 B（可选外部内核扩展，需明确放宽 `.agents/rules/GEMINI.md` 零第三方依赖规则后开启）**：基于 `PlaybackBackendControlling` 引入 `KSPlayer` / `FFmpegKit` 解封装与 DTS/内封多轨字幕底座，与自研 GPU 光流 + `.rgba16Float` EDR 渲染管线融合。
