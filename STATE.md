# 🧭 项目状态与会话交接中枢 (STATE.md)
> 🚨 **反重力智能体铁律**：每次开启新会话首轮静默读取本文件，并在回复开头输出 <50 字【现场复原快照】。

## 📌 项目基本元数据
- **工程名称**：`ipa开发`（私有主线 `mistriver-lab/GlassMPV` @ `80ffefe` / 公开 CI 镜像 `mistriver-lab/GlassMPV-Public` @ `80ffefe` | 最新交付 IPA `dist/GlassMPV-0.1.0-beta.57-b155-unsigned.ipa`）
- **当前阶段**：`已完成 v0.1.0-beta.57 (Build 155)：① 夸克风格播放器 UI（合并顶栏 ... 与设置齿轮为右侧半屏抽屉 PlayerRightQuickSettingsDrawer、倍速横向药丸条 PlayerSpeedStripBar、右侧画质/音效卡片抽屉 PlayerRightQualityAudioDrawer 含 SVIP 角标）；② 分场景超分（2D 动画 Anime4K / 3D 动画关闭黑线加深 + 2× 保持 1080p ANE / 真人电影 / 科幻暗场 / 老片去糊）；③ 收紧 FFmpeg 包队列与 520MB 缓存水线大幅降内存；④ AVAudioEngine 挂载 4 段 AVAudioUnitEQ 实现标准/清晰人声/立体环绕/超重低音；CI Run 47286733664 全绿 114/114`
- **最后活跃时间**：`2026-12-04 02:34:00` | **最近安全快照**：`8b30996`（CI Run `47171443758` 绿灯出包）
- **运行环境**：`Swift 6.0 / iOS 26+ / XcodeGen + kingslay/FFmpegKit 9.0.2 (SPM) + GitHub Actions macOS CI`

---

## 🎯 当前核心推进焦点 (Active Focus)
`已完成 v0.1.0-beta.57 (Build 155)：夸克风格右侧抽屉与倍速条、分场景超分+2× 1080p 清晰度优先、内存收紧与原生影院音效；CI Run 47286733664 全绿 114/114`
- 最近交付闭环（更早的 5 项历史里程碑已归档至 [CHANGELOG.md](file:///C:/Users/21920/Desktop/ipa开发/CHANGELOG.md)）：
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
> 🟢 **[PASS]** `GlassMPV v0.1.0-beta.57`（`mistriver-lab/GlassMPV-Public` @ `80ffefe`，CI Run `47286733664`）iOS 模拟器测试全绿 114/114（`Executed 114 tests, with 0 failures (0 unexpected) in 150.430 (150.899) seconds`）且 Release 打包全绿，交付 `dist/GlassMPV-0.1.0-beta.57-b155-unsigned.ipa`（`23,245,233` bytes）
<!-- AGY:REGRESSION:END -->
- **门禁评级**：🟢 [PASS]（本地 `swift_preflight 0 issues`、`pytest 19/19`、远程 macOS `GlassMPVTests 112/112` 与 Release Beta IPA 交付均已绿灯）
- **交付与工作区归档**：
  - 最新交付 IPA：`dist/GlassMPV-0.1.0-beta.57-b155-unsigned.ipa`（`23,245,233` bytes）。
  - 本轮核心闭环：① 消除 `RemoteStreamOpticalFlowWorker.reconfigure()/shutdown()` 与 `drainLoop()` 并发调用 `teardownSession()` 导致的 `VideoToolbox`/`libdispatch` `SIGSEGV`；② `.fps120` 增加 `(960×540, 854×480)` 降阶梯（4K 超分协同直起 `540p`）与 `0.84` 预算门限，修复 FFmpeg 误扣 `decodeLookahead` 引起的 `38ms` 超时爆丢 `1067` 帧并在 `120fps` 封顶 MetalFX 至 `1080p`，同时把 `Anime4K` 前移到 MetalFX 放大前运行节省 ~58MB 显存与 ~3× GPU 耗时（并修剪代理陈旧分块/路由与补齐 `autoreleasepool`）；③ `PiPSubtitleCompositor` 增加 PQ ST 2084 (~220nit LUT) / HLG / BT.2020 转换、`2×2` 色度均值混色与锐化字体解决画中画 HDR 字幕模糊泛光；④ `FFmpegSubtitlePacketCache` 非破坏 `snapshotPackets` 重放、`subtitleGeneration` 隔离及多区域 PGS 合并解决 MKV 来回切轨空白问题。
  - 上一版本归档：`v0.1.0-beta.56`（Build 154，`4b65a87`，CI Run `47261311860` 绿灯 113/113）。
- **架构演进路线图**：
  - [x] **一期 A (`v0.1.0-beta.20`, Build 68)**：独立 `.metal` 预编译 `default.metallib` (`MTL_FAST_MATH=NO`) + BT.2020 10-bit P010 真 EDR (`.rgba16Float`) + `PlaybackBackendControlling` 接口抽象 + CI Homebrew 缓存与 `default.metallib` 门禁。
  - [x] **一期 B (`v0.1.0-beta.21`, Build 75)**：将 `VTOpticalFlowEngine.swift`、`LiquidGlassPlayerView.swift`、`LocalHTTPStreamProxy.swift` 与 `GlassMPVTests.swift` 拆分为聚焦单一职责的模块文件与 5 组独立 XCTest 套件。
  - [x] **二期 A (`v0.1.0-beta.21`, Build 75)**：完善 `PlaybackBackendControlling`、`PlaybackBackendCapabilities` 与 `PlaybackBackendRouter` 纯原生后端路由契约（保持零第三方 SPM 合规）。
  - [x] **二期 B (`v0.1.0-beta.37`, Build 112)**：按 `.agents/rules/GEMINI.md` 受控引入 `kingslay/FFmpegKit 9.0.2` 解封装、DTS-HD/TrueHD/AC-3/FLAC 多音轨与内封多轨字幕底座，与自研 VideoToolbox ANE 光流 + Metal Anime4K + `.rgba16Float` EDR 渲染管线融合。
