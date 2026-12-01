# 🧭 项目状态与会话交接中枢 (STATE.md)
> 🚨 **反重力智能体铁律**：每次开启新会话首轮静默读取本文件，并在回复开头输出 <50 字【现场复原快照】。

## 📌 项目基本元数据
- **工程名称**：`ipa开发`（私有主线 `mistriver-lab/GlassMPV` @ `3cf3d7f` / 公开 CI 镜像 `mistriver-lab/GlassMPV-Public` @ `3cf3d7f` | 最新交付 IPA `dist/GlassMPV-0.1.0-beta.20-b68-unsigned.ipa`）
- **当前阶段**：`已完成 v0.1.0-beta.20 (Build 68)：参照 KSPlayer / Swiftfin 完成一期工程化骨架重构——抽离独立预编译 .metal 着色器为 default.metallib（MTL_FAST_MATH=NO）、升级 BT.2020 + 10-bit P010 (x420/xf20) + 真 EDR (.rgba16Float / extendedLinearITUR_2020) HDR10/HLG 管线、定义 PlaybackBackendControlling 双引擎演进接口并接入 CI Homebrew 缓存；CI Run 46599806508 全绿 63/63（10m5s）`
- **最后活跃时间**：`2026-12-01 15:48:00` | **最近安全快照**：`3cf3d7f`（CI Run `46599806508` 绿灯出包）
- **运行环境**：`Swift 6.0 / iOS 26+ / XcodeGen + GitHub Actions macOS CI (无本地 Xcode)`

---

## 🎯 当前核心推进焦点 (Active Focus)
`已完成 v0.1.0-beta.20 (Build 68)：独立 .metal 预编译 default.metallib + BT.2020 10-bit 真 EDR HDR10/HLG 管线 + PlaybackBackendControlling 一期接口抽象；CI Run 46599806508 全绿 63/63`
- 最近交付闭环（更早的历史里程碑已归档至 [CHANGELOG.md](CHANGELOG.md)）：
    - **一期架构基准重构（KSPlayer / Swiftfin 对标）(`v0.1.0-beta.20`)**：将 `MetalVideoEnhancer` 与 `MetalPyramidOpticalFlowEngine` 内的 1,300+ 行内联着色器字符串彻底抽离至 [Sources/Metal/VideoEnhancer.metal](Sources/Metal/VideoEnhancer.metal) 与 [Sources/Metal/PyramidOpticalFlow.metal](Sources/Metal/PyramidOpticalFlow.metal)，通过 [Sources/Metal/MetalShaderLibrary.swift](Sources/Metal/MetalShaderLibrary.swift) 加载 Xcode 预编译产物 `default.metallib`，并在 [project.yml](project.yml) 显式锁定 `MTL_FAST_MATH: "NO"`；`VideoEnhancer.metal` 与 `SampleBufferDisplayContainerView.configureMetalEDR` 升级支持 ITU-R BT.2020 NCL、`x420`/`xf20` 10-bit `.r16Unorm`/`.rg16Unorm` 直采样、ST 2084 PQ / HLG 与 `.rgba16Float` + `extendedLinearITUR_2020` 动态 EDR 高光柔和滚降；新建 [Sources/Engine/PlaybackBackendProtocol.swift](Sources/Engine/PlaybackBackendProtocol.swift)（`PlaybackBackendControlling`）为二期接入 FFmpeg/KSPlayer 内核建立隔离契约，[.github/workflows/build-ios.yml](.github/workflows/build-ios.yml) 新增 Homebrew 缓存与 `default.metallib` 打包门禁。
    - **4K HDR10 防花屏 + 30s 防缓冲 + 运行期黑匣子诊断 (`v0.1.0-beta.19`)**：加固 `toneMapPQToSDR709H` 负幂防 NaN、`yuvSampleToRGBH` 有限值钳位、`splatFlowToMidpoint` 极端离群过滤与 4 槽 `splatSlots`；扩深 `preferredForwardBufferDuration` 至 `30s`、`LocalHTTPStreamProxy` 4 路预取 / `8s` 快速重试 / `2MB` 背压与 `initialSubscribers` 去竞态，并新增 `[remote][flow-anom]` / `[remote][stall]` 诊断监控。
    - **4K 2× 零降采样光流 + 真流式代理 + Seek 双重重置消除 (`v0.1.0-beta.18`)**：`>1920px` 的 `2×` 全线走原生 GPU 光流；`LocalHTTPStreamProxy` 升级 1MB 边下边传订阅模型；`RemoteClockContinuityGuard` 新增 1.5s 关键帧宽限窗。

---

## 📚 领域规约与防复发门禁
- 工程专属铁律：[.agents/rules/GEMINI.md](.agents/rules/GEMINI.md)
- 历史踩坑与防复发沉淀：[docs/LESSONS_LEARNED.md](docs/LESSONS_LEARNED.md)
- 工程构建配置：[project.yml](project.yml) | 云端流水线：[.github/workflows/build-ios.yml](.github/workflows/build-ios.yml)

---

## 🧪 最近一次自动化门禁状态 (Latest Verification Gate)
<!-- AGY:REGRESSION:START -->
> 🟢 **[PASS]** `GlassMPV v0.1.0-beta.20`（`mistriver-lab/GlassMPV-Public` @ `3cf3d7f`，CI Run `46599806508`，总耗时 `10m5s`）iOS 模拟器 `GlassMPVTests` 63/63 通过（`Executed 63 tests, with 0 failures (0 unexpected) in 70.469 (70.544) seconds`，含新增 `testPrecompiledMetallibAndTrueEDRHDR10TenBitPipeline` 预编译 `default.metallib` 与 10-bit PQ BT.2020 真 EDR 验证）且 Release `iphoneos` 打包全绿，交付 `dist/GlassMPV-0.1.0-beta.20-b68-unsigned.ipa`（`4,071,551` bytes，`CFBundleIdentifier=com.glassmpv.player`，`CFBundleShortVersionString=0.1.0`，`CFBundleVersion=68`，含 `Assets.car` 与 `default.metallib`，0 个 `.glsl` 着色器）；主仓本地 `pytest tests/test_project_integrity.py -v`（`6 passed in 0.31s`）PASS
<!-- AGY:REGRESSION:END -->
- **门禁评级**：🟢 [PASS]（本地 `pytest 6/6`、远程 macOS `GlassMPVTests 63/63` 与 Release Beta IPA 交付均已绿灯）
- **交付与工作区归档**：
  - 最新交付 IPA：`dist/GlassMPV-0.1.0-beta.20-b68-unsigned.ipa`（`4,071,551` bytes）。
  - 最新实机定因日志：`GlassMPV-Log-20261201-142751.txt`。
- **架构演进路线图**：
  - [x] **一期 A (`v0.1.0-beta.20`, Build 68)**：独立 `.metal` 预编译 `default.metallib` (`MTL_FAST_MATH=NO`) + BT.2020 10-bit P010 真 EDR (`.rgba16Float`) + `PlaybackBackendControlling` 接口抽象 + CI Homebrew 缓存与 `default.metallib` 门禁。
  - [ ] **一期 B（模块拆分）**：将 `VTOpticalFlowEngine.swift` (6,600+ 行)、`LiquidGlassPlayerView.swift` (4,000+ 行)、`LocalHTTPStreamProxy.swift` (2,400+ 行) 拆分为聚焦单一职责的模块文件，并拆分 XCTest 为分模块测试套件。
  - [ ] **二期（成熟播放内核融合）**：基于 `PlaybackBackendControlling` 接口引入 `KSPlayer` / `FFmpeg` 解封装与缓冲底座（解锁 MKV/DTS/多轨内封字幕/稳定长流缓冲），与自研 GPU 光流 + `.rgba16Float` EDR 渲染管线融合。
