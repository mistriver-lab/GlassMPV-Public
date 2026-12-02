# 🧭 项目状态与会话交接中枢 (STATE.md)
> 🚨 **反重力智能体铁律**：每次开启新会话首轮静默读取本文件，并在回复开头输出 <50 字【现场复原快照】。

## 📌 项目基本元数据
- **工程名称**：`ipa开发`（私有主线 `mistriver-lab/GlassMPV` @ `f665fb8` / 公开 CI 镜像 `mistriver-lab/GlassMPV-Public` @ `f665fb8` | 最新交付 IPA `dist/GlassMPV-0.1.0-beta.32-b102-unsigned.ipa`）
- **当前阶段**：`已完成 v0.1.0-beta.32 (Build 102)：对齐补帧 CAMetalLayer 与直通层 HDR10 CAEDRMetadata/暗部锐化亮度（1:1 系统合成器映射）、分离 709Matrix/2020Primaries、修复 120fps 单调前瞻+反压队列溢出(48帧)、跨Seek残留隔离、暂停热切实时重绘、恢复防中断flush、350ms缓冲防抖、8-bit误报与导出前shaderHealth快照；CI Run 46836763853 全绿 86/86`
- **最后活跃时间**：`2026-12-02 16:02:00` | **最近安全快照**：`f665fb8`（CI Run `46836763853` 绿灯出包）
- **运行环境**：`Swift 6.0 / iOS 26+ / XcodeGen + GitHub Actions macOS CI (无本地 Xcode)`

---

## 🎯 当前核心推进焦点 (Active Focus)
`已完成 v0.1.0-beta.32 (Build 102)：修复补帧 HDR10 暗部压暗偏色（CAEDRMetadata.hdr10 + outputEDR=2 线性直交 + 暗部锐化保护）与 120fps 队列丢帧/跨Seek残留等 8 项实机日志问题；CI Run 46836763853 全绿 86/86`
- 最近交付闭环（更早的历史里程碑已归档至 [CHANGELOG.md](file:///C:/Users/21920/Desktop/ipa开发/CHANGELOG.md)）：
    - **补帧 HDR10 色彩/暗部亮度对齐直通层 + 120fps 队列反压与跨 Seek 状态机修复 (`v0.1.0-beta.32`, Build 102)**：
      - [Sources/Engine/SampleBufferDisplayContainerView.swift](Sources/Engine/SampleBufferDisplayContainerView.swift)、[Sources/Metal/VideoEnhancer.metal](Sources/Metal/VideoEnhancer.metal)、[Sources/Engine/MetalVideoEnhancer.swift](Sources/Engine/MetalVideoEnhancer.swift)：为 `CAMetalLayer` 接入 `CAEDRMetadata.hdr10(..., opticalOutputScale: 100.0)` / `hlg` 与 `outputEDR == 2u`（纯线性 `nits/100.0f` 直交系统合成器），彻底对齐 `AVSampleBufferDisplayLayer` 暗部亮度；新增 `colorPrimaries` 独立矩阵分支避免 `Matrix=709 + Primaries=2020` 二次转换；`restoreHDRLinearPerceptualF` 增设 `<4.5 nits` 暗部渐变保护（Ratio 下限提至 `0.86`）并温和化降采样光流 CAS/Deblur。
      - [Sources/Engine/RemoteStreamOpticalFlowWorker.swift](Sources/Engine/RemoteStreamOpticalFlowWorker.swift)、[Sources/Engine/OpticalFlowSchedulingAndPacing.swift](Sources/Engine/OpticalFlowSchedulingAndPacing.swift)、[Sources/Engine/OpticalFlowPlayerController+RemoteStream.swift](Sources/Engine/OpticalFlowPlayerController+RemoteStream.swift)、[Sources/Engine/OpticalFlowPlayerController+LocalDecode.swift](Sources/Engine/OpticalFlowPlayerController+LocalDecode.swift)、[Sources/Engine/VTOpticalFlowEngine.swift](Sources/Engine/VTOpticalFlowEngine.swift)：前置 `CVBufferPropagateAttachments`（ANEs/Transfer 双处）；单调前瞻游标 + `shouldThrottleLookaheadPull` + 4 参 `recommendedRemoteANEQueueCap`（上限 48 帧）消除 `qfull=106` 与 `-168.7ms` 滞后；跨段单帧陈旧丢弃 + Seek 世代/等待期拒绝旧样本污染消除 `-2052691.8ms` 跳变；支持暂停态热切立即重绘、恢复前预 `flush()` 防 `操作已中断`、`.waitingToPlayAtSpecifiedRate` `350ms` 防抖消除假断流、8-bit `avc1` PQ 准确回填 `8-bit`、`closeToHome` 前保留 `shaderHealthSummary` 诊断快照，并将 `seek` 异步回调内 `bufferLock` 收口至同步助手 `setRemoteSeekPendingSnapshots`。
    - **稳住 60fps VTSR 1080p、动态 120fps 队列与解码前瞻 (`v0.1.0-beta.31`, Build 99)**：
      - CI Run `46826902787` (`b340361`) 全绿 84/84，详见 [CHANGELOG.md](file:///C:/Users/21920/Desktop/ipa开发/CHANGELOG.md)。

---

## 📚 领域规约与防复发门禁
- 工程专属铁律：[.agents/rules/GEMINI.md](.agents/rules/GEMINI.md)
- 历史踩坑与防复发沉淀：[docs/LESSONS_LEARNED.md](docs/LESSONS_LEARNED.md)
- 工程构建配置：[project.yml](project.yml) | 云端流水线：[.github/workflows/build-ios.yml](.github/workflows/build-ios.yml)

---

## 🧪 最近一次自动化门禁状态 (Latest Verification Gate)
<!-- AGY:REGRESSION:START -->
> 🟢 **[PASS]** `GlassMPV v0.1.0-beta.32`（`mistriver-lab/GlassMPV-Public` @ `f665fb8`，CI Run `46836763853`，总耗时 `4m50s`）iOS 模拟器分模块测试全绿 86/86（`Executed 86 tests, with 0 failures (0 unexpected) in 115.820 (116.609) seconds`，覆盖 `GlassMPVTests` 25/25、`OpticalFlowAlgorithmTests` 22/22、`OpticalFlowSchedulingTests` 15/15、`LocalHTTPStreamProxyTests` 12/12、`CloudMediaAndPersistenceTests` 12/12）且 Release `iphoneos` 打包全绿，交付 `dist/GlassMPV-0.1.0-beta.32-b102-unsigned.ipa`（`4,354,684` bytes，`CFBundleIdentifier=com.glassmpv.player`，`CFBundleShortVersionString=0.1.0`，`CFBundleVersion=102`）；主仓本地 `pytest tests/test_project_integrity.py -v`（`6 passed in 0.46s`）PASS
<!-- AGY:REGRESSION:END -->
- **门禁评级**：🟢 [PASS]（本地 `pytest 6/6`、远程 macOS `GlassMPVTests 86/86` 与 Release Beta IPA 交付均已绿灯）
- **交付与工作区归档**：
  - 最新交付 IPA：`dist/GlassMPV-0.1.0-beta.32-b102-unsigned.ipa`（`4,354,684` bytes）。
  - 最新实机定因日志：`GlassMPV-Log-20261202-145723.txt`。
- **架构演进路线图**：
  - [x] **一期 A (`v0.1.0-beta.20`, Build 68)**：独立 `.metal` 预编译 `default.metallib` (`MTL_FAST_MATH=NO`) + BT.2020 10-bit P010 真 EDR (`.rgba16Float`) + `PlaybackBackendControlling` 接口抽象 + CI Homebrew 缓存与 `default.metallib` 门禁。
  - [x] **一期 B (`v0.1.0-beta.21`, Build 75)**：将 `VTOpticalFlowEngine.swift`、`LiquidGlassPlayerView.swift`、`LocalHTTPStreamProxy.swift` 与 `GlassMPVTests.swift` 拆分为聚焦单一职责的模块文件与 5 组独立 XCTest 套件。
  - [x] **二期 A (`v0.1.0-beta.21`, Build 75)**：完善 `PlaybackBackendControlling`、`PlaybackBackendCapabilities` 与 `PlaybackBackendRouter` 纯原生后端路由契约（保持零第三方 SPM 合规）。
  - [ ] **二期 B（可选外部内核扩展，需明确放宽 `.agents/rules/GEMINI.md` 零第三方依赖规则后开启）**：基于 `PlaybackBackendControlling` 引入 `KSPlayer` / `FFmpegKit` 解封装与 DTS/内封多轨字幕底座，与自研 GPU 光流 + `.rgba16Float` EDR 渲染管线融合。
