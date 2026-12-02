# 🧭 项目状态与会话交接中枢 (STATE.md)
> 🚨 **反重力智能体铁律**：每次开启新会话首轮静默读取本文件，并在回复开头输出 <50 字【现场复原快照】。

## 📌 项目基本元数据
- **工程名称**：`ipa开发`（私有主线 `mistriver-lab/GlassMPV` @ `4fed83f` / 公开 CI 镜像 `mistriver-lab/GlassMPV-Public` @ `4fed83f` | 最新交付 IPA `dist/GlassMPV-0.1.0-beta.41-b124-unsigned.ipa`）
- **当前阶段**：`已完成 v0.1.0-beta.41 (Build 124)：FFmpeg 三线程异步解耦、零驱逐视频背压与音频饥饿时钟冻结；CI Run 46950075068 全绿 99/99`
- **最后活跃时间**：`2026-12-03 03:35:00` | **最近安全快照**：`4fed83f`（CI Run `46950075068` 绿灯出包）
- **运行环境**：`Swift 6.0 / iOS 26+ / XcodeGen + kingslay/FFmpegKit 9.0.2 (SPM) + GitHub Actions macOS CI`

---

## 🎯 当前核心推进焦点 (Active Focus)
`已完成 v0.1.0-beta.41 (Build 124)：三线程解耦压缩队列、零驱逐背压与断流时钟保护；CI Run 46950075068 全绿 99/99`
- 最近交付闭环（更早的 4 项历史里程碑已归档至 [CHANGELOG.md](file:///C:/Users/21920/Desktop/ipa开发/CHANGELOG.md)）：
    - **Infuse/mpv 级三线程解耦流水线与零驱逐视频背压 (`v0.1.0-beta.41`, Build 124)**：
      - [Sources/Engine/FFmpegPacketQueues.swift](Sources/Engine/FFmpegPacketQueues.swift)、[Sources/Engine/FFmpegDemuxDecodeSession+Workers.swift](Sources/Engine/FFmpegDemuxDecodeSession+Workers.swift)、[Sources/Engine/FFmpegDemuxDecodeSession.swift](Sources/Engine/FFmpegDemuxDecodeSession.swift)、[Sources/Engine/FFmpegDemuxDecodeSession+MediaDecode.swift](Sources/Engine/FFmpegDemuxDecodeSession+MediaDecode.swift)、[Sources/Engine/OpticalFlowPlayerController+FFmpegBackend.swift](Sources/Engine/OpticalFlowPlayerController+FFmpegBackend.swift)、[Sources/Engine/ProxyUpstreamRelays.swift](Sources/Engine/ProxyUpstreamRelays.swift)：拆分为 `demux` / `videoDecode` / `audioDecode` 三线程 + 有界环形压缩包队列（`120包/24MB` 视频、`3,600包/8MB` 音频）；`canAcceptMoreVideoFrames` 零驱逐等待（队列保底 8~10、兜底 16），消除 `q=6` 提前挤毁未播帧导致定格的问题；新增 `setAudioStarved` 断流冻结时钟，代理 `prefetchAheadCount` 提至 8MB。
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
> 🟢 **[PASS]** `GlassMPV v0.1.0-beta.41`（`mistriver-lab/GlassMPV-Public` @ `4fed83f`，CI Run `46950075068`，Job 耗时 `15m45s`）iOS 模拟器分模块测试全绿 99/99（`Executed 99 tests, with 0 failures (0 unexpected) in 158.177 (172.444) seconds`）且 Release `iphoneos` 打包全绿，交付 `dist/GlassMPV-0.1.0-beta.41-b124-unsigned.ipa`（`22,873,454` bytes）；主仓本地 `swift_preflight.py` 0 issues 与 `pytest tests/test_project_integrity.py tests/test_workflow_gates.py -v`（`15 passed in 1.91s`）PASS
<!-- AGY:REGRESSION:END -->
- **门禁评级**：🟢 [PASS]（本地 `pytest 15/15`、远程 macOS `GlassMPVTests 99/99` 与 Release Beta IPA 交付均已绿灯）
- **交付与工作区归档**：
  - 最新交付 IPA：`dist/GlassMPV-0.1.0-beta.41-b124-unsigned.ipa`（`22,873,454` bytes）。
  - 最新实机定因日志：`GlassMPV v0.1.0-beta.40 (Build 118) 粘贴诊断摘要`。
- **架构演进路线图**：
  - [x] **一期 A (`v0.1.0-beta.20`, Build 68)**：独立 `.metal` 预编译 `default.metallib` (`MTL_FAST_MATH=NO`) + BT.2020 10-bit P010 真 EDR (`.rgba16Float`) + `PlaybackBackendControlling` 接口抽象 + CI Homebrew 缓存与 `default.metallib` 门禁。
  - [x] **一期 B (`v0.1.0-beta.21`, Build 75)**：将 `VTOpticalFlowEngine.swift`、`LiquidGlassPlayerView.swift`、`LocalHTTPStreamProxy.swift` 与 `GlassMPVTests.swift` 拆分为聚焦单一职责的模块文件与 5 组独立 XCTest 套件。
  - [x] **二期 A (`v0.1.0-beta.21`, Build 75)**：完善 `PlaybackBackendControlling`、`PlaybackBackendCapabilities` 与 `PlaybackBackendRouter` 纯原生后端路由契约（保持零第三方 SPM 合规）。
  - [x] **二期 B (`v0.1.0-beta.37`, Build 112)**：按 `.agents/rules/GEMINI.md` 受控引入 `kingslay/FFmpegKit 9.0.2` 解封装、DTS-HD/TrueHD/AC-3/FLAC 多音轨与内封多轨字幕底座，与自研 VideoToolbox ANE 光流 + Metal Anime4K + `.rgba16Float` EDR 渲染管线融合。
