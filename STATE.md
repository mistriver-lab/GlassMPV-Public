# 🧭 项目状态与会话交接中枢 (STATE.md)
> 🚨 **反重力智能体铁律**：每次开启新会话首轮静默读取本文件，并在回复开头输出 <50 字【现场复原快照】。

## 📌 项目基本元数据
- **工程名称**：`ipa开发`（私有主线 `mistriver-lab/GlassMPV` @ `b42530e` / 公开 CI 镜像 `mistriver-lab/GlassMPV-Public` @ `b42530e` | 最新交付 IPA `dist/GlassMPV-0.1.0-beta.29-b94-unsigned.ipa`）
- **当前阶段**：`已完成 v0.1.0-beta.29 (Build 94)：下线高耗 27-tap +4K纹理注入止血发热（GPU 104ms 压回超轻 5-tap ~4ms 感知域 HDR RCAS，内存回落 ~180MB）；全面拉满「60fps 高清丝滑」体验：24→60fps 起步分辨率提至 1440×810、MetalFX HDR 放开至 2560×1440 并增厚 60fps 防抖缓冲水池，Check #8 新增 60fps 720p/810p/900p 真机耗时探针，Check #9 升级全尺寸 HDR RCAS 实测；CI Run 46804079763 全绿 83/83`
- **最后活跃时间**：`2026-12-02 11:47:35` | **最近安全快照**：`b42530e`（CI Run `46804079763` 绿灯出包）
- **运行环境**：`Swift 6.0 / iOS 26+ / XcodeGen + GitHub Actions macOS CI (无本地 Xcode)`

---

## 🎯 当前核心推进焦点 (Active Focus)
`已完成 v0.1.0-beta.29 (Build 94)：下线高耗 4K 纹理注入止血发热 + 全面拉满 60fps (1440×810 ANE + 2560×1440 MetalFX HDR + 5-tap 感知域 RCAS + 防抖水池)；CI Run 46804079763 全绿 83/83`
- 最近交付闭环（更早的历史里程碑已归档至 [CHANGELOG.md](file:///C:/Users/21920/Desktop/ipa开发/CHANGELOG.md)）：
    - **下线高耗 4K 注入止血发热 & 60fps 清晰度/丝滑度拉满 (`v0.1.0-beta.29`)**：
      - [Sources/Metal/VideoEnhancer.metal](Sources/Metal/VideoEnhancer.metal)、[Sources/Engine/MetalVideoEnhancer.swift](Sources/Engine/MetalVideoEnhancer.swift)：精简 `restoreHDRLinearPerceptualF` 为超轻 5-tap 感知域去模糊 + AMD FSR1 RCAS 抗振铃锐化并停止绑定 4K 原帧纹理；新增 `<=1520px`（`1440×810`）专属三档参数，正常温度 `60fps` `MetalFX HDR` 上限放开至 `2560×1440` 跑满物理屏。
      - [Sources/Engine/RemoteStreamOpticalFlowWorker.swift](Sources/Engine/RemoteStreamOpticalFlowWorker.swift)、[Sources/Models/OpticalFlowOptions.swift](Sources/Models/OpticalFlowOptions.swift)：将 24fps→60fps 起步分辨率提至 `1440×810`（保留 `1280×720` 自动兜底），增厚 `60fps` `recommendedPacerLagSeconds` 防抖水池，UI 菜单同步明确标注 `60 fps 高清丝滑推荐` 与 `120 fps 720p 极速高刷`。
      - [Sources/Engine/RealDeviceDiagnosticSuite.swift](Sources/Engine/RealDeviceDiagnosticSuite.swift)、[tests/OpticalFlowAlgorithmTests.swift](tests/OpticalFlowAlgorithmTests.swift)、[tests/OpticalFlowSchedulingTests.swift](tests/OpticalFlowSchedulingTests.swift)：Check #8 新增 60fps ANE (`720p`/`810p`/`900p`) 实测基准，Check #9 升级 `hdr-rcas-60fps-fullres` 校验全尺寸 10-bit PQ HDR 锐度增益与 GPU `<15ms` 门禁。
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
> 🟢 **[PASS]** `GlassMPV v0.1.0-beta.29`（`mistriver-lab/GlassMPV-Public` @ `b42530e`，CI Run `46804079763`，总耗时 `8m19s`）iOS 模拟器分模块测试全绿 83/83（`Executed 83 tests, with 0 failures (0 unexpected) in 112.517 (113.795) seconds`，覆盖 `GlassMPVTests` 25/25、`OpticalFlowAlgorithmTests` 21/21、`OpticalFlowSchedulingTests` 13/13、`LocalHTTPStreamProxyTests` 12/12、`CloudMediaAndPersistenceTests` 12/12）且 Release `iphoneos` 打包全绿，交付 `dist/GlassMPV-0.1.0-beta.29-b94-unsigned.ipa`（`4,315,229` bytes，`CFBundleIdentifier=com.glassmpv.player`，`CFBundleShortVersionString=0.1.0`，`CFBundleVersion=94`）；主仓本地 `pytest tests/test_project_integrity.py -v`（`6 passed in 0.59s`）PASS
<!-- AGY:REGRESSION:END -->
- **门禁评级**：🟢 [PASS]（本地 `pytest 6/6`、远程 macOS `GlassMPVTests 83/83` 与 Release Beta IPA 交付均已绿灯）
- **交付与工作区归档**：
  - 最新交付 IPA：`dist/GlassMPV-0.1.0-beta.29-b94-unsigned.ipa`（`4,315,229` bytes）。
  - 最新实机定因日志：`GlassMPV-Log-20261202-112616.txt`。
- **架构演进路线图**：
  - [x] **一期 A (`v0.1.0-beta.20`, Build 68)**：独立 `.metal` 预编译 `default.metallib` (`MTL_FAST_MATH=NO`) + BT.2020 10-bit P010 真 EDR (`.rgba16Float`) + `PlaybackBackendControlling` 接口抽象 + CI Homebrew 缓存与 `default.metallib` 门禁。
  - [x] **一期 B (`v0.1.0-beta.21`, Build 75)**：将 `VTOpticalFlowEngine.swift`、`LiquidGlassPlayerView.swift`、`LocalHTTPStreamProxy.swift` 与 `GlassMPVTests.swift` 拆分为聚焦单一职责的模块文件与 5 组独立 XCTest 套件。
  - [x] **二期 A (`v0.1.0-beta.21`, Build 75)**：完善 `PlaybackBackendControlling`、`PlaybackBackendCapabilities` 与 `PlaybackBackendRouter` 纯原生后端路由契约（保持零第三方 SPM 合规）。
  - [ ] **二期 B（可选外部内核扩展，需明确放宽 `.agents/rules/GEMINI.md` 零第三方依赖规则后开启）**：基于 `PlaybackBackendControlling` 引入 `KSPlayer` / `FFmpegKit` 解封装与 DTS/内封多轨字幕底座，与自研 GPU 光流 + `.rgba16Float` EDR 渲染管线融合。
