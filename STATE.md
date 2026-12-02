# 🧭 项目状态与会话交接中枢 (STATE.md)
> 🚨 **反重力智能体铁律**：每次开启新会话首轮静默读取本文件，并在回复开头输出 <50 字【现场复原快照】。

## 📌 项目基本元数据
- **工程名称**：`ipa开发`（私有主线 `mistriver-lab/GlassMPV` @ `1c5a546` / 公开 CI 镜像 `mistriver-lab/GlassMPV-Public` @ `1c5a546` | 最新交付 IPA `dist/GlassMPV-0.1.0-beta.37-b112-unsigned.ipa`）
- **当前阶段**：`已完成 v0.1.0-beta.37 (Build 112)：二期 B 双核混合解码架构落地，受控集成 kingslay/FFmpegKit 9.0.2，打通 MKV/WebM/AVI/FLV/TS 解封装、DTS-HD/TrueHD/AC-3/FLAC/Opus 多音轨与内封 ASS/SRT/WebVTT 字幕并直连 VideoToolbox ANE 光流与 Metal Anime4K/EDR 管线；CI Run 46878975515 全绿 95/95`
- **最后活跃时间**：`2026-12-02 20:34:00` | **最近安全快照**：`1c5a546`（CI Run `46878975515` 绿灯出包）
- **运行环境**：`Swift 6.0 / iOS 26+ / XcodeGen + kingslay/FFmpegKit 9.0.2 (SPM) + GitHub Actions macOS CI`

---

## 🎯 当前核心推进焦点 (Active Focus)
`已完成 v0.1.0-beta.37 (Build 112)：二期 B 受控引入 kingslay/FFmpegKit 9.0.2 混合解封装/解码底座；CI Run 46878975515 全绿 95/95`
- 最近交付闭环（更早的历史里程碑已归档至 [CHANGELOG.md](file:///C:/Users/21920/Desktop/ipa开发/CHANGELOG.md)）：
    - **二期 B 受控 `FFmpegKit 9.0.2` 双核混合架构落地 (`v0.1.0-beta.37`, Build 112)**：
      - [project.yml](project.yml)、[.github/workflows/build-ios.yml](.github/workflows/build-ios.yml)、[Sources/Engine/PlaybackBackendProtocol.swift](Sources/Engine/PlaybackBackendProtocol.swift)：在 `.agents/rules/GEMINI.md` 受控规则下接入 `kingslay/FFmpegKit 9.0.2`（`Libavformat` / `Libavcodec` / `Libavutil` / `Libswresample` / `Libswscale`），CI 新增 SPM 依赖缓存与解析步骤；MP4/MOV/HLS 保持零开销 `AVFoundation` 直通，MKV/WebM/AVI/FLV/TS 及非原生魔数流自动路由或热切换至 FFmpeg 内核。
      - [Sources/Engine/FFmpegDemuxDecodeSession.swift](Sources/Engine/FFmpegDemuxDecodeSession.swift)、[Sources/Engine/FFmpegDemuxDecodeSession+MediaDecode.swift](Sources/Engine/FFmpegDemuxDecodeSession+MediaDecode.swift)、[Sources/Engine/OpticalFlowPlayerController+FFmpegBackend.swift](Sources/Engine/OpticalFlowPlayerController+FFmpegBackend.swift)、[Sources/Engine/VTOpticalFlowEngine.swift](Sources/Engine/VTOpticalFlowEngine.swift)：实现 `AV_HWDEVICE_TYPE_VIDEOTOOLBOX` 硬解优先 + `sws_scale` 软解回退、HDR10/HLG 色彩元信息透传、`swr_alloc_set_opts2` 音频重采样 + `AVAudioEngine`/`AVAudioUnitTimePitch` 变速漂移校正时钟、精确 Seek、多音轨热切换与在播在线热开关补帧，像素帧直连 ANE 光流与 Metal Anime4K/EDR 管线。
      - [Sources/Engine/SubtitleManager.swift](Sources/Engine/SubtitleManager.swift)、[Sources/UI/PlayerCoordinator.swift](Sources/UI/PlayerCoordinator.swift)、[tests/FFmpegBackendIntegrationTests.swift](tests/FFmpegBackendIntegrationTests.swift)：接入 MKV 内封 ASS/SSA/SRT/WebVTT 字幕解码与轨切换、原生流失败自动热升级至 FFmpeg 内核（`upgradeCurrentStreamToFFmpeg`）及真值解码集成 XCTest 校验。
    - **纯 Metal 多 Pass Anime4K 超分与 Infuse 级 5 项零依赖标配 (`v0.1.0-beta.36`, Build 110)**：
      - [Sources/Metal/Anime4KSuperRes.metal](Sources/Metal/Anime4KSuperRes.metal)、[Sources/Engine/MetalVideoEnhancer+Anime4K.swift](Sources/Engine/MetalVideoEnhancer+Anime4K.swift)、[Sources/Models/VideoEnhancementOptions.swift](Sources/Models/VideoEnhancementOptions.swift)、[Sources/Engine/MetalVideoEnhancer.swift](Sources/Engine/MetalVideoEnhancer.swift)：3 Pass 半精度 Compute Kernel（`anime4KClampAndLumaGrad` / `anime4KThinLines` / `anime4KRefineAndDarken`），兼容 SDR/EDR 与分屏对比；`recommendedAnime4KTier` 按档位与温控异构调度 `Full`（原画 3-Pass）/ `Fast`（`2×`/`60fps` 2-Pass 协同）/ `Lite`（`120fps`/高温稳帧）。
      - [Sources/Info.plist](Sources/Info.plist)、[Sources/Engine/NowPlayingRemoteControlManager.swift](Sources/Engine/NowPlayingRemoteControlManager.swift)、[Sources/UI/PlayerCoordinator+SystemIntegration.swift](Sources/UI/PlayerCoordinator+SystemIntegration.swift)、[Sources/GlassMPVApp.swift](Sources/GlassMPVApp.swift)：新增 `UIBackgroundModes: audio` + `MPNowPlayingInfoCenter`/`MPRemoteCommandCenter` 锁屏与耳机线控、注册 `glassmpv://play?url=...&title=...&seek=...` 与 `.srt/.ass/.ssa` UTI。
      - [Sources/Models/SubtitleEncodingAndConversion.swift](Sources/Models/SubtitleEncodingAndConversion.swift)、[Sources/Models/SubtitleModels.swift](Sources/Models/SubtitleModels.swift)、[Sources/Engine/SubtitleManager.swift](Sources/Engine/SubtitleManager.swift)、[Sources/UI/PlayerLibraryAndSubtitleSheets.swift](Sources/UI/PlayerLibraryAndSubtitleSheets.swift)：支持 8 种字幕字符编码即时切换与原生 `Hant-Hans` 繁转简。
      - [Sources/Engine/LocalNetworkDiscoveryService.swift](Sources/Engine/LocalNetworkDiscoveryService.swift)、[Sources/UI/LocalNetworkDiscoveryStripView.swift](Sources/UI/LocalNetworkDiscoveryStripView.swift)、[Sources/UI/CloudMediaLibraryView.swift](Sources/UI/CloudMediaLibraryView.swift)：接入 `NWBrowser` Bonjour 自动发现局域网 `_webdav._tcp` / `_http._tcp` 服务。
    - **修复 Seek 后有声定格、打通云端 `spatial2x` 与高刷/MKV 诊断护栏 (`v0.1.0-beta.35`, Build 108)**：
      - CI Run `46857648453` (`b1cdb7e`) 全绿 89/89，详见 [CHANGELOG.md](file:///C:/Users/21920/Desktop/ipa开发/CHANGELOG.md)。

---

## 📚 领域规约与防复发门禁
- 工程专属铁律：[.agents/rules/GEMINI.md](.agents/rules/GEMINI.md)
- 历史踩坑与防复发沉淀：[docs/LESSONS_LEARNED.md](docs/LESSONS_LEARNED.md)
- 工程构建配置：[project.yml](project.yml) | 云端流水线：[.github/workflows/build-ios.yml](.github/workflows/build-ios.yml)

---

## 🧪 最近一次自动化门禁状态 (Latest Verification Gate)
<!-- AGY:REGRESSION:START -->
> 🟢 **[PASS]** `GlassMPV v0.1.0-beta.37`（`mistriver-lab/GlassMPV-Public` @ `1c5a546`，CI Run `46878975515`，Job 耗时 `19m1s`）iOS 模拟器分模块测试全绿 95/95（`Executed 95 tests, with 0 failures (0 unexpected) in 114.482 (115.275) seconds`，含新增 `FFmpegBackendIntegrationTests` 2/2、`CloudMediaAndPersistenceTests` 12/12、`GlassMPVTests` 25/25、`LocalHTTPStreamProxyTests` 12/12、`OpticalFlowAlgorithmTests` 22/22、`OpticalFlowSchedulingTests` 17/17、`RemoteStreamSuperResAndFallbackTests` 1/1、`SuperResAndPlayerSystemTests` 4/4）且 Release `iphoneos` 打包全绿，交付 `dist/GlassMPV-0.1.0-beta.37-b112-unsigned.ipa`（`22,828,520` bytes）；主仓本地 `swift_preflight.py` 0 issues 与 `pytest tests/test_project_integrity.py tests/test_workflow_gates.py -v`（`15 passed in 1.81s`）PASS
<!-- AGY:REGRESSION:END -->
- **门禁评级**：🟢 [PASS]（本地 `pytest 15/15`、远程 macOS `GlassMPVTests 95/95` 与 Release Beta IPA 交付均已绿灯）
- **交付与工作区归档**：
  - 最新交付 IPA：`dist/GlassMPV-0.1.0-beta.37-b112-unsigned.ipa`（`22,828,520` bytes）。
  - 最新实机定因日志：`GlassMPV-Log-20261202-173845.txt`。
- **架构演进路线图**：
  - [x] **一期 A (`v0.1.0-beta.20`, Build 68)**：独立 `.metal` 预编译 `default.metallib` (`MTL_FAST_MATH=NO`) + BT.2020 10-bit P010 真 EDR (`.rgba16Float`) + `PlaybackBackendControlling` 接口抽象 + CI Homebrew 缓存与 `default.metallib` 门禁。
  - [x] **一期 B (`v0.1.0-beta.21`, Build 75)**：将 `VTOpticalFlowEngine.swift`、`LiquidGlassPlayerView.swift`、`LocalHTTPStreamProxy.swift` 与 `GlassMPVTests.swift` 拆分为聚焦单一职责的模块文件与 5 组独立 XCTest 套件。
  - [x] **二期 A (`v0.1.0-beta.21`, Build 75)**：完善 `PlaybackBackendControlling`、`PlaybackBackendCapabilities` 与 `PlaybackBackendRouter` 纯原生后端路由契约（保持零第三方 SPM 合规）。
  - [x] **二期 B (`v0.1.0-beta.37`, Build 112)**：按 `.agents/rules/GEMINI.md` 受控引入 `kingslay/FFmpegKit 9.0.2` 解封装、DTS-HD/TrueHD/AC-3/FLAC 多音轨与内封多轨字幕底座，与自研 VideoToolbox ANE 光流 + Metal Anime4K + `.rgba16Float` EDR 渲染管线融合。
