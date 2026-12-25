# 更新日志 (Changelog)

本工程采用初始 Beta 语义版本规范（`v0.1.0-beta.x`，Bundle 内部短版本号 `0.1.0` + 递增 Build 号）。

## [v0.1.0-beta.80] - 2026-12-25

### iPad Pro 11 寸满血补帧输出分辨率解耦与 ANE 冷编译防误杀
- **剔除非标 `-19730` 假档与解锁 iPad 全档位高清标准 16:9 阶梯 (`RemoteStreamOpticalFlowWorker` + `RemoteStreamOpticalFlowWorker+Planning` + `OpticalFlowPlanningAndBudget`)**：
  - 针对 iPad 大屏（`shortSide >= 1480 && longSide >= 2200`，含 M1~M5 iPad Pro 11 寸 `2388×1668` / `2420×1668`）与 iPhone 低清表彻底解耦：剔除必触发 Apple ANE 固件 `-19730` 拒收的 `2304×1296` / `1536×864` / `1440×810` 非标档位，在远程与本地 `2×`、`60fps`、`120fps` 全档位统一解锁 `1920×1080` 起跑并彻底淘汰 480p 糊档；
  - 宽银幕片源在 iPad 的 `1080p` 与 `720p` 档自动封装为标准 16:9 `[LB1080]` / `[LB720]` Letterbox 送入 ANE（出口硬件无损裁回原画幅），命中 Apple 预编译 16:9 极速神经通道。
- **解锁 iPad VTSR 2.0× 真 2K (`2560×1440`) 硬件超分与 ANE 冷编译防误杀护栏 (`RemoteStreamOpticalFlowWorker+Sessions` + `RemoteStreamOpticalFlowWorker+HybridAndUpgrade`)**：
  - iPad 处于 `720p` 光流档时，优先启用 Apple 原生 VTSR `2.0×` 硬件超分直出 `2560×1440`（超预算先平滑退 `1.5× 1920×1080`，而非一刀切关停），并为 iPad `120fps` 同步解锁 VTSR `1080p`；
  - 为每次切档、升档及 VTSR 首次建连赋予冷编译预热豁免窗并清空过载均值，同时记录真实超预算档位防乒乓，根治实机开播 0.5 秒内因 ANE JIT 编译尖峰将 `1080p` 与 `VTSR` 连续误杀跌至 `720p/540p` 的缺陷。
- **高刷原生 Retina 画布 (`2388/2420px`) 与 `~10:7` 有效视频视口点对点超分 (`SampleBufferDisplayContainerView` + `VideoEnhancementOptions` + `MetalVideoEnhancer`)**：
  - 解除 iPad 在 `>65fps` 高刷直绘下的 `1920px` 手机封顶，对齐物理屏原生像素（`2420px+`）；
  - 新增 `activeVideoViewportPixels` 按真实有效视频画面像素区（如 `2388×1292` / `2420×1362`）约束 MetalFX 目标尺寸，消除 `~10:7` 屏黑边导致的过超分与二次缩放柔化。

## [v0.1.0-beta.79] - 2026-12-23

### 夸克 4K 直链抗限速并发预取与暂停大缓存优化
- **实时播放并发预取扩容与内存分级缓存 (`ProxyUpstreamRelays`)**：
  - 按设备物理内存分级配置 `ProxyRouteChunkCache` 缓存池（≥5.5GB 设备扩至 `80` 块 / `160 MB` 缓存池、`60` 块 / `120 MB` 前瞻，≤4GB 设备 `36` 块 / `72 MB`、`24` 块 / `48 MB`），显著提升暂停蓄水能力；
  - 解除单路播放时 `effectivePrefetchAhead` 的 `12` 块硬截断，并将实时播放态预取并发槽位由 `2` 路提升至 `4~6` 路（总池 `8` 路），缓解夸克单连接限速导致的卡顿。
- **再缓冲恢复阈值收敛 (`FFmpegPacketQueues`)**：
  - 下调 `FFmpegRebufferGate` 阶梯恢复阈值（`stall >= 5` 从 `3.0s / 72 包` 封顶降至 `1.5s / 45 包`，`stall 3~4` 对齐 `1.2s / 36 包`），缩短高码率 4K 断流恢复时的冻结等待。

## [v0.1.0-beta.78] - 2026-12-18

### 修复谷歌云盘假活登录按钮并新增多方式登录与账号切换
- **三合一登录方式 (`GoogleDriveSourceFormSection` + `GoogleDriveClient+OAuth` + `CloudMediaLibraryView`)**：
  - 修复空 Client ID 时「一键授权登录 Google 账号」按钮被静默禁用却显示亮白色的假活问题，未配置时给出明确提示并自动展开指引；
  - 新增「快捷登录（免建 Google Cloud 项目）」：一键打开 Google 官方 OAuth Playground 授权选号并支持从剪贴板一键粘贴令牌/JSON 登录；
  - 「OAuth 一键登录」新增 Client ID 持久化记忆，并将授权参数升级为 `prompt=select_account consent` 强制支持多账号选择与切换；
  - 「手动 / JSON」全面兼容 `ya29.xxx`、`Bearer`、Google OAuth JSON 与 `rclone` token JSON 自动解析。
- **云盘内多账号秒切与同邮箱去重 (`CloudAccountSwitcherMenu` + `CloudDirectoryBrowserView`)**：
  - 谷歌云盘浏览页顶部新增「切换账号」菜单，支持在已登录的多个 Google 账号间即时切换或一键登录新账号；同一邮箱重新授权自动更新原账号令牌不产生重复条目。

## [v0.1.0-beta.77] - 2026-12-18

### 新增原生谷歌云盘 (Google Drive API v3) 片源入口与完整播放闭环
- **原生 OAuth 2.0 + PKCE 与自动续期 (`GoogleDriveClient` + `GoogleDriveClient+OAuth`)**：
  - 零第三方 SDK 依赖，基于 iOS 原生 `ASWebAuthenticationSession` 实现 Google 账号一键安全授权、Refresh Token 加密存储于系统 Keychain 及 401/临期自动续期；同步支持手动填写 Access Token / Refresh Token。
- **与夸克网盘同级的完整体验 (`CloudMediaLibraryView` + `GoogleDriveSourceFormSection` + `SubtitleManager` + `PlayerCoordinator`)**：
  - 首页「片源直达」、片源列表与「添加云端片源」面板均新增谷歌云盘入口；支持「我的云端硬盘」「与我共享」「共享云端硬盘」浏览、原画直链流式播放、外挂字幕自动匹配、观看历史续播与本地离线缓存。

## [v0.1.0-beta.76] - 2026-12-18

### 根治起播/快拖音画不同步定格与 1.5× 倍速补帧误旁路
- **跨模块 Seek 代次围栏 (`FFmpegDemuxDecodeSession` + `OpticalFlowPlayerController+FFmpegBackend` + `RemoteStreamOpticalFlowWorker`)**：
  - 引入两阶段 `seekGeneration` 围栏（`beginSeekFence` → 重置 worker/队列/单调时钟守卫 → `enqueueSeek`），在解封装、音视频解码、光流 Worker 与入队回调全链路拦截旧代次 PTS 帧，根治快速拖动后旧帧堵塞队列或锁死 `RemoteDisplayCadenceGuard` 导致的“有声无画/定格”。
- **A/V 起播同步双闸门 (`FFmpegDemuxDecodeSession+AudioRebuffer` + `FFmpegDemuxDecodeSession+MediaDecode` + `OpticalFlowPlayerController+RemoteStream`)**：
  - 禁止音频预缓冲在视频/光流首帧就绪前抢跑锚定并推进时钟（附 1.8s 超时兜底防死锁），合闸时以音频首包 PTS 统一锚定 `FFmpegClockStateBox`；
  - 区分 `"远程·ANE准备中"` 种子帧与就绪帧，避免 `startAt == 0` 提前误开同步闸门，并按倍速等比缩放视频背压与 Pacer 容错窗口。
- **1.5× 倍速保留实时补帧与自动封顶 (`OpticalFlowPlanningAndBudget` + `OpticalFlowPlayerController+PlaybackAndPiP` + `RemoteStreamOpticalFlowWorker`)**：
  - 将 `shouldBypassOpticalFlowForPlaybackSpeed` 旁路阈值上调至 `>= 1.95×` 或 `sourceFPS × speed >= 58fps`，保留 24/30fps @ 1.5× 的 2× 补帧；
  - 新增 `speedCappedTargetTier` 在倍速下临时封顶至屏幕物理刷新率上限（如 `120fps × 1.5×` 自动封顶 `60fps` 档），并在倍速期间临时跳过 VTSR 避免永久熔断。

## [v0.1.0-beta.75] - 2026-12-14

### 优化限速再缓冲恢复、2×→1×/Seek 冷却豁免窗与倍速直通池回收
- **限速再缓冲与暂停预缓存水位优化 (`FFmpegPacketQueues.swift` + `FFmpegAudioCoalescer.swift` + `FFmpegDemuxDecodeSession+AudioRebuffer.swift` + `FFmpegDemuxDecodeSession+MediaDecode.swift`)**：
  - 将 `pauseCacheMemoryCeilingMB` 放宽至 `1150.0 / 680.0` 适配 4K+ANE 常驻基线；
  - 抬升 `resumeAudioThreshold` / `resumeVideoThreshold` 阶梯阈值，并增加 `isVideoQueueSaturated` 兜底放行与 `rebufferAudioHardCapSamples`（`168_000`）防止再缓冲背压死锁。
- **2×→1× / Seek 冷却豁免窗与倍速直通池回收 (`RemoteStreamOpticalFlowWorker+PoolAndGuard.swift` + `RemoteStreamOpticalFlowWorker.swift`)**：
  - 新增 `2× → 1×` 恢复（`3.0s`）、Seek（`2.5s`）、StallGap（`2.0s`）`renderBusy` 冷却豁免窗与 `1.0s` 持续跨度门控；
  - `2×` 原画直通挂载 `autoreleasepool`、进入/每 96 帧/高水位（`>= 1350.0MB`）主动 `flushExcessPixelBufferPools()` 并复位退出状态。

## [v0.1.0-beta.74] - 2026-12-12

### 根治长程播放内存爬升、GPU 降档 VTSR 反弹、2× 边界误降档与前台恢复进度倒退
- **抑制长程播放 IOSurface 内存爬升 (`RemoteStreamOpticalFlowWorker+Sessions.swift` + `RemoteStreamOpticalFlowWorker.swift` + `FFmpegDemuxDecodeSession+MediaDecode.swift` + `MetalVideoEnhancer+OffscreenPasses.swift`)**：
  - 为光流、VTSR、Letterbox、FFmpeg NV12 与 MetalFX 离屏 `CVPixelBufferPool` 统一设置 `kCVPixelBufferPoolMaximumBufferAgeKey = 3.0`，并在 `RemoteStreamOpticalFlowWorker` 每完成 240 对调用 `flushExcessPixelBufferPools()` 及时释放多余缓冲区。
- **修复 GPU 拥堵降档 VTSR 反弹、2× 边界误降档与日志硬编码 (`RemoteStreamOpticalFlowWorker.swift` + `RemoteStreamOpticalFlowWorker+Sessions.swift`)**：
  - 因 `GPU渲染拥堵丢帧` 降档分辨率时同步置 `vtsrDisabledForSession = true` 并 teardown VTSR，防止降到 720p 后立刻激活 VTSR 1.5× 弹回 1080p；
  - `notifyRenderBusyDrop()`、`setTemporarySpeedBoost(_:)`、`updatePlaybackSpeed(_:)` 与 `drainLoop` 豁免分支联动屏蔽并清零 2× 倍速期间的拥堵计数；
  - `vtsrBudgetDisabledLogMessage` 使用 `targetTier.shortBadge` 动态输出（修复 `2×` 场景误打印 `60fps`）。
- **修复切后台返回前台 / Seek 倒退约 6.8 秒 (`FFmpegAudioCoalescer.swift` + `FFmpegDemuxDecodeSession.swift` + `FFmpegDemuxDecodeSession+MediaDecode.swift`)**：
  - 新增 `FFmpegSeekPrerollPolicy`（视频容差 `0.12s`、音频容差 `0.08s`、18s 安全上限防卡死），在 `av_seek_frame(..., AVSEEK_FLAG_BACKWARD)` 后静默跳过关键帧到目标 PTS 之间的前置帧，再锚定播放时钟并出帧。

## [v0.1.0-beta.73] - 2026-12-12

### 根治系统弹窗卡死、修复下拉刷新、加速 GPU 拥堵降档并升级离线下载器
- **根治消息弹窗/控制中心触发 `willResignActive` 导致的爆卡与画面卡死 (`PlayerCoordinator+PictureInPicture.swift` + `VTOpticalFlowEngine.swift`)**：
  - 移除 `handleAppWillResignActiveForPiP()` 中误触发的 `prepareForPictureInPictureTransition()`（不再在通知横幅/系统弹窗时隐藏 `CAMetalLayer` 并 flush 渲染器），仅保留 `AVPictureInPictureControllerDelegate.onPrepareStart` 与 `didEnterBackground` 切换 PiP/后台渲染管线；
  - `presentFrame` 中 `shouldBypassMetalForBackgroundOrPiP` 生效时不再走同步 `enhancer.process(...)`，防止主线程阻塞。
- **修复下拉刷新 (`CloudMediaLibraryView.swift` + `InfuseHomeShellView.swift`)**：
  - 为网格视图与首页 `ScrollView` 补充 `.scrollBounceBehavior(.always)`，隔离 `.refreshable` 异步生命周期并忽略取消异常，同时新增右上角菜单「刷新当前目录」兜底入口。
- **GPU 渲染拥堵早降档与暂停尾窗遥测防覆盖 (`RemoteStreamOpticalFlowWorker.swift`)**：
  - `notifyRenderBusyDrop()` 改用 3 秒滑动窗口（累计 `>= 16` 次 `busy` 丢帧即跳过 `budgetGuard` 直接降档分辨率），避免 21 秒持续卡顿；首帧重建兜底不再用 `"远程硬解直通"` 覆盖当前 ANE 后端标签。
- **升级本地离线下载缓存 (`CloudOfflineDownloader.swift` + `CloudMediaLibraryView.swift`)**：
  - 重构为基于 `URLSessionDownloadDelegate` 的大文件下载器（`6 小时` 资源超时、实时进度百分比与大小回传、支持随时取消），解决 4K 大文件 120s 超时问题。

## [v0.1.0-beta.72] - 2026-12-12

### 移除残留温控拦截与消除 2×/60fps MetalFX HDR 掉帧延迟锁死（画质无损）
- **彻底干掉温控画质回升拦截 (`RemoteStreamOpticalFlowWorker+Sessions.swift`)**：
  - 移除 `handleKeepAndMaybeUpgradeResolution` 与 `shouldAttemptResolutionUpgrade` 中的 `thermalState == .nominal` 限制，机身温热时算力富余依然自动回升至高分辨率。
- **消除 `2×`/`60fps` `avDelta=-140ms` 掉帧螺旋 (`OpticalFlowSchedulingAndPacing.swift` + `OpticalFlowPlayerController+FFmpegBackend.swift` + `OpticalFlowPlayerController+RemoteStream.swift`)**：
  - 新增 `OpticalFlowFramePacer.recommendedGentleCatchupLagSeconds`，在 `2×`/`60fps` 下启用 `80ms` 平滑单帧泄压（`120fps` 保持 `45ms`），在积压初期消化 1 帧避免拖到 `-140ms` 后连续丢帧。
- **消除 MetalFX HDR 重型渲染 `busy` 抢占 (`MetalVideoEnhancer.swift`)**：
  - `recommendedMaxInFlightDrawables` 对 `isSpatialUpscale == true` 的重型 MetalFX/超分管线恢复双缓冲 `2`（普通直绘维持 `3`），为 `CAMetalLayer` 留出空闲 drawable 降低排队延迟。

## [v0.1.0-beta.71] - 2026-12-12

### 根治夸克 4K 小 Range 绕过缓存与单块下载卡死
- **小 Range 纳入内存分块缓存复用 (`LocalHTTPStreamProxy.swift`)**：
  - 新增 `shouldUseChunkedCacheRelay`：所有非清单且总长 `>= 4MB`、请求长度 `> 2` 字节的 Range 请求统一走 `ParallelChunkedStreamRelay` + `ProxyRouteChunkCache`，消除 `<= 1MB` 音频/小块 Range 跌落 `UpstreamStreamRelay` 直连夸克 CDN 导致的冷建连与单连接限速卡顿；同时保持 `>= 8MB` 才注册主播放锚点，不污染主播放缓存窗口。
- **4.0s 停滞看门狗与直传诊断标签 (`ProxyUpstreamRelays.swift`)**：
  - `UpstreamChunkFetchTask` 新增 `isChunkFetchStalled` 与 1.0s 周期的 `DispatchSourceTimer` 停滞看门狗（`4.0s` 无新字节即取消并触发自动重试与 `recordProxyRetry` 遥测），同时将 `ProxyUpstreamSessionPool.timeoutIntervalForRequest` 收紧至 `10s`、分块请求超时收紧至 `8s`；
  - `UpstreamStreamRelay` 补齐 `relayDiagnosticTag` (`direct(...)`)，消除 `relays=[]` 诊断盲区。

## [v0.1.0-beta.70] - 2026-12-12

### 根治夸克 4K 多路并发缓存互踢与缓冲恢复误降 ANE 分辨率
- **多路并发缓存防互踢与实时流优先 (`ProxyUpstreamRelays.swift` + `ProxyParallelChunkedRelay.swift` + `LocalHTTPStreamProxy.swift`)**：
  - `ProxyRouteChunkCache` 新增 `activeRelayAnchors` 多路主连接游标跟踪与 `effectivePrefetchAhead` 自适应窗口收缩（单路 `12`、双路 `6`、三路以上按 `maxCachedChunks` 均分），防止多路保护窗总和超过 `24` 块上限触发热块自我驱逐；
  - `handleFetchFinished` 统一复用 `evictExcessChunksLocked` 尊重活跃保护窗，消除无视保护窗直接淘汰首块导致的缓存抖动；
  - 存在实时播放器 `inFlightSubscribers`/`inFlightWaiters` 时将预取并发槽收紧至 `2`，优先保障当前播放点带宽；
  - `CancellableProxyRelay` 新增 `relayDiagnosticTag`并在 `proxyDiagnosticSummary` 输出 `relays=[start->cur/end]` 字节偏移追踪。
- **缓冲/画中画恢复防误降分辨率 (`RemoteStreamOpticalFlowWorker.swift`)**：
  - 新增 `shouldResetBudgetAfterStallGap`：当连续两对光流完成间隔 `> 1.5s`（缓冲卡顿、暂停或 PiP 切换恢复）时自动重置 `budgetGuard` 并跳过恢复首对毛刺记账，避免将正常的 `1080p` 误降为 `864p`。

## [v0.1.0-beta.69] - 2026-12-12

### 根治夸克 4K 缓存卡顿 / HLS 400 与补帧超分倍速联动缺陷
- **夸克 4K 代理分块缓存与断连回收 (`ProxyUpstreamRelays.swift` + `LocalHTTPStreamProxy.swift`)**：
  - `ProxyRouteChunkCache.pruneOutOfWindowTasks` 修复尾读 `moov`（如 `#1619`）误清全量低序号播放流缓存的缺陷，改为保护所有活跃需求窗口并仅在超出 `maxCachedChunks` 时按 LRU 淘汰；
  - `ParallelChunkedStreamRelay` 新增 `isPrimaryStreamRange`（`>=8MB`）隔离短 Range 预取劫持，并挂接 `monitorClientDisconnect()` 在 `AVPlayer` 断连时立即取消上游并发任务，消除 `activeRelays` 残留空转；
  - `ProxyUpstreamSessionPool` 与单分块请求超时放宽至 `15s`，`UpstreamStreamRelay` 新增 HLS 分片 400/403 补参 + 裸头（剥离 `Cookie`/`Referer`）二阶重试。
- **补帧倍速 Verdict 与 4K 原生护航直绘 (`PlaybackTelemetry.swift` + `VideoEnhancementOptions.swift` + `MetalVideoEnhancer.swift`)**：
  - `InterpolationVerdict` 新增 `.speedBypassed`，`1.5×/2×` 倍速主动旁路光流时统一显示「倍速原画直通」，不再因历史帧或重载误报「ANE预热中」或「ANE光流生效」；
  - 原生 4K 帧在直绘路径下选择「低清超分」时由 `effectiveDirectDrawParameters` 收敛为轻度锐化（关闭 `deblurStrength` 与 `lineDarken`）并标注「4K原生护航直绘」。

## [v0.1.0-beta.68] - 2026-12-07

### iPad 11 寸大屏 2K 分辨率适配与算力富余自动回升
- **iPad 大屏解锁 2K ANE 候选 (`RemoteStreamOpticalFlowWorker.swift` + `OpticalFlowPlayerController+RemoteStream.swift`)**：
  - 传入真实屏幕 `nativeBounds` 像素长短边；当 `screenMaxLongSide >= 2200 && screenMaxShortSide >= 1480`（覆盖 11"/12.9" iPad，不影响 iPhone 功耗基线）时，`2×` 模式首档解锁 `2304×1296`（对应 `3840×1632` 片源即 `2304×980` 接近 11 寸屏幕 1:1 像素映射）。
- **算力富余自动升档 (`RemoteStreamOpticalFlowWorker+Sessions.swift`)**：
  - 若因起播/切换瞬间波动降档至 `1280×720`，当温度正常且连续 60 对耗时 `< 52%` 帧预算时，自动平稳升回上一级更高分辨率（单会话最多升 2 次防止震荡）。

## [v0.1.0-beta.67] - 2026-12-07

### 根治 PGS 图形字幕在高缓冲下时隐时现 & 常驻视图防抖
- **修复超前 Demux 误删当前字幕 (`SubtitleManager.swift`)**：
  - `updateFFmpegSubtitleBitmap` / `updateFFmpegEmbeddedLines` 改用真实播放时间 `lastDisplayMediaTime` 与新包时间的较小值作为淘汰锚点，彻底避免 `vPkt=1800`（超前 ~75s）预解码时提前把当前和未来 30s 内的 PGS 字幕误删导致“时隐时现”；同时放宽活队列上限并优先清理已播完条目。
- **常驻图形字幕视图 (`PlayerThumbnailAndSubtitleHelpers.swift` + `PlayerLibraryAndSubtitleSheets.swift`)**：
  - `CachedBitmapSubtitleImageView` 支持可选 `FFmpegSubtitleBitmapFrame?` 并常驻于 `SubtitleOverlayView`，消除相邻字幕间隙视图销毁重建引起的闪烁与主线程微卡顿。

## [v0.1.0-beta.66] - 2026-12-07

### 消除退后台回切双 Seek 卡顿 & 修正停播自检 4K 门控显示
- **去重 `[bg]` 与回切双 Seek (`OpticalFlowPlayerController+PlaybackAndPiP.swift`)**：
  - 仅在首次挂起时记录 `[ffmpeg][bg]` 日志；返回前台时由 `FFmpegPlaybackStateMachine.returnToForeground` 唯一触发 `onVideoDecoderNeedsResync` 执行单次 `seekFFmpeg`，移除 `updateAppBackgroundState(false)` 中的重复 `seekFFmpeg` 调用，避免清空两次缓冲并重拉两次 HTTP Range。
- **修正停播后自检 4K 超分门控显示 (`PlayerCoordinator+Diagnostics.swift`)**：
  - 当 `currentURL == nil` 时复用 `lastSessionSummary.is4KGated`，确保停播后 `Self Check` 与 `4K Super-Res Gated` 保持一致。

## [v0.1.0-beta.65] - 2026-12-07

### 阶段 3 交互状态机收口与协调器模块化拆解
- **收口显式交互状态机 (`PlayerInteractionStateMachine.swift` + `PlayerCoordinator`)**：
  - 将分散在 `PlayerCoordinator`、`+PictureInPicture` 与 `+SystemIntegration` 中的倍速长按、暂停、后台挂起、PiP 激活/关闭与音频路由断开逻辑统一收敛至可单测的纯值类型 `PlayerInteractionStateMachine` (`reduce(_ event:)`)，确保长按 2× 在后台/暂停/切速/断开/退回首页时确定性取消并恢复原倍速。
- **模块化拆解 `PlayerCoordinator.swift`（`1,895 -> 867` 行）**：
  - 拆出 `PlayerCoordinator+CloudAndVariants.swift`、`PlayerCoordinator+WatchHistory.swift` 与 `PlayerCoordinator+Diagnostics.swift`，并在 `scripts/swift_preflight.py` 中将行高棘轮收紧至 `900` 行。
- **补充阶段 3 单测与静态门禁 (`RegressionGuardrailTests.swift` + `test_ui_performance_gates.py`)**：
  - 覆盖 `PlayerInteractionStateMachine` 全事件迁移与新拆分模块结构断言。

## [v0.1.0-beta.64] - 2026-12-07

### 阶段 2 系统稳定性重塑：显式播放生命周期状态机 + 音频配置/媒体服务中断自愈
- **收口显式有限状态机 (`FFmpegPlaybackStateMachine.swift` + `FFmpegDemuxDecodeSession.swift`)**：
  - 将原先分散的 8 个生命周期布尔与状态计数统一收口进可单测的 `FFmpegPlaybackStateMachine`（`idle / prebuffering / playing / paused / rebuffering / backgroundAudioOnly / recovering / stopped`），所有跨态迁移与时钟/预缓冲/解码挂起不变量由单一 `reduce(_ event:)` 确定性输出副作用。
- **补齐系统硬件与媒体服务中断自愈闭环 (`FFmpegDemuxDecodeSession+AudioRebuffer.swift` + `PlayerThumbnailAndSubtitleHelpers.swift`)**：
  - 监听 `AVAudioEngineConfigurationChange`（蓝牙/AirPods 切换、路由采样率变更）与 `AVAudioSession.mediaServicesWereResetNotification`，在暂停态静音重建引擎、在播放态无感重启并重同步视频解码器。
- **补充阶段 2 全量验证 (`RegressionGuardrailTests.swift` + `test_ui_performance_gates.py`)**：
  - 覆盖状态机全路径迁移及 `handleAudioEngineConfigurationChange` / `handleMediaServicesReset` 模拟触发断言。

## [v0.1.0-beta.63] - 2026-12-06

### 阶段 1 稳定性基建：全链路防回归门禁、模拟器实渲染校验与诊断日志折叠
- **新增 3 项本地 1 秒静态防回归门禁 (`tests/test_ui_performance_gates.py`)**：
  - 自动拦截深色模式 `Toggle` 继承 `.tint(.white)`、拦截中央播控键遗漏 `.contentShape(Circle())` 或误挂交互玻璃抢占点击、拦截 FFmpeg/AudioEngine 关键异常路径静默吞错。
- **新增云端模拟器 SwiftUI 实渲染与状态机故障注入测试 (`tests/RegressionGuardrailTests.swift`)**：
  - 实渲染 `PlayerSystemStatusPill` 与 120 字符超长标题验证右上角时间胶囊单行不折行；实渲染 `CachedBitmapSubtitleImageView` 验证 `ZStack` 首帧 PGS 图形字幕可见像素输出；
  - 覆盖暂停-恢复音频饥饿、后台挂起-重建解码器、长按 2× 临时倍速冻结降档与日志折叠回归断言。
- **诊断日志瘦身与黑匣子不截断 (`DiagnosticLogExporter.swift` + `CrashBlackboxRecorder.swift` + `PlayerCoordinator+CrashBlackbox.swift`)**：
  - 连续 ≥4 条同状态 `已暂停` 遥测采样自动折叠为首尾 + 折叠计数字样；
  - 崩溃黑盒改为附在导出报告末尾且内联上限 `8,000` 字符，避免长日志导出粘贴时截断当前会话 `Optical Flow Logs`。

## [v0.1.0-beta.62] - 2026-12-06

### 根治锁屏回切有声无画、长按 2× 快进误降档卡顿与深色开关白底白球
- **根治锁屏/退后台回切“声音正常播放但画面定格卡死” (`FFmpegDemuxDecodeSession` + `+MediaDecode` + `+Workers` + `+FFmpegBackend` + `+PlaybackAndPiP`)**：
  - 退后台/锁屏（非 PiP 场景）主动挂起 `videoDecodingSuspended` 并清空视频包队列防止后台音频连带阻塞；返回前台自动唤醒 `reopenVideoCodec()` 重建 `VideoToolbox` 解码器并同步 `seekFFmpeg(to: clockPTS)`；
  - `decodeSingleVideoPacket` 返回精确错误码，连续 ≥6 帧硬件解码报错自动重建解码器并平滑重同步，不再静默丢包卡死。
- **冻结长按 2× 临时倍速期间 ANE 超预算永久降分辨率 (`RemoteStreamOpticalFlowWorker` + `PlayerCoordinator`)**：
  - 长按临时快进期间激活 `isTemporarySpeedBoost`，跳过 `budgetGuard` 降档判定并保持预热缓冲，避免短短 0.5 秒快进触发不可逆 `1080p -> 810p/652p` 重建卡顿与 `-242ms` 音画跳变。
- **修复深色模式下 Toggle 开关开启态全白看不清圆球 (`InfuseHomeShellView` + `PlayerRightSideDrawers` + `CloudMediaLibraryView`)**：
  - 为设置页、右侧快捷设置抽屉及 Emby 登录开关显式绑定 `.tint(.green)`，保留 `TabView` 导航白调的同时恢复清晰的绿底白球对比度。

## [v0.1.0-beta.61] - 2026-12-06

### 根治暂停后偶发需连点多次才恢复播放问题
- **修复 iOS 26/27 Liquid Glass 交互玻璃抢占点击与中央按钮命中热区 (`PlayerMotion.swift` + `PlayerHUDComponents.swift` + `PlayerHUDOverlayCards.swift` + `LiquidGlassPlayerView.swift`)**：
  - `playerGlass` 默认关闭 `.interactive()` 修饰，避免系统玻璃态与 `Button` + `PlayerChipButtonStyle` 竞争拦截触控；
  - 移除 `PlayerCenterTransportControls` 外层 `GlassEffectContainer`，为播放/暂停及无 HUD 继续播放按钮增加 `8pt` 透明外延热区与 `.contentShape(Circle())`，并为非交互顶部通知条补齐 `.allowsHitTesting(false)`；
  - `optical.$isPaused` 状态变化时实时同步 `lightweightHUD`。
- **修复 FFmpeg 暂停恢复时钟饥饿锁死、预缓冲死锁与音频/VSync 唤醒 (`FFmpegDemuxDecodeSession.swift` + `FFmpegDemuxDecodeSession+AudioRebuffer.swift` + `OpticalFlowPlayerController+FFmpegBackend.swift` + `SampleBufferDisplayContainerView.swift`)**：
  - `setPaused(false)` 清理遗留的 `clockState.isAudioStarved` 并主动触发 `tryFinishInitialAudioPrebufferIfReady()` / `tryResumeFromRebufferingIfReady()`；
  - `toggleFFmpegPlayPause` 恢复时显式激活 `AVAudioSession` 并打点诊断日志；`ensureAudioEngineStarted` 启动失败时自动重建 `AVAudioEngine`；
  - `updateProMotionLink(isActive: true)` 在启用瞬间主动触发 `pulseProMotionCommit()` 即时唤醒渲染循环。

## [v0.1.0-beta.60] - 2026-12-06

### 彻底根治蓝光 PGS 图形字幕隐身与 beta.59 回归问题
- **修复 SwiftUI 空 `Group` 吞掉首帧图形字幕生命周期 (`PlayerThumbnailAndSubtitleHelpers.swift`)**：
  - 将 `CachedBitmapSubtitleImageView` 顶层 `Group` 替换为内置 `Color.clear` 占位的 `ZStack(alignment: .topLeading)`，保证 `cachedImage == nil` 时依然挂载真实视图节点接收 `.onAppear` 与 `.onChange(of: frameKey)`，根治 PGS 图形字幕首帧隐身/时隐时现。
- **修复字幕解码时基与 `sub.pts` 零值回归 (`FFmpegDemuxDecodeSession+MediaDecode.swift` + `SubtitleExtraFormatParsers.swift`)**：
  - `switchSubtitleStream` 打开解码器前补设 `ctx.pointee.pkt_timebase = st.pointee.time_base`；
  - `processSubtitlePacket` 显式初始化 `sub.pts = ffmpegNoPTS`，并通过 `FFmpegSubtitleTimingPolicy` 恢复 `pkt.pts` 优先（过滤 `sub.pts == 0`），修正 `end_display_time` 相对 `basePTS` 计算及 `UINT32_MAX` 溢出防护。

## [v0.1.0-beta.59] - 2026-12-06

### 根治蓝光 PGS 图形字幕时隐时现与画中画长播内存泄漏
- **根治 MKV 内封 PGS 图形字幕“时隐时现” (`FFmpegDemuxDecodeSession+MediaDecode.swift` + `FFmpegDemuxDecodeSession+Workers.swift` + `SubtitleExtraFormatParsers.swift` + `SubtitleManager.swift`)**：
  - `basePTS` 优先读取解码帧自带 `sub.pts`，依次回退 `pkt.pts` → `pkt.dts` → 播放时钟，防止无 PTS 分段包误用滞后时钟导致漏显；
  - 图形字幕无 `duration` 默认兜底从 `4.5s` 放宽至 `15.0s`（正常清屏仍由 PGS clear 包或下句字幕截断）；
  - `trimmedExpires` 增加 40ms 容差避免同时间戳分段包互相截成 0.05s 闪烁；
  - `ffmpegLiveBitmaps` 滑窗上限从 `48` 扩至 `160` 并按 `startTime` 有序插入，防止 25s 超前解封装顶掉当前正在播放的字幕帧。
- **根治画中画（PiP）长播内存线性上涨 (`OpticalFlowPlayerController+PlaybackAndPiP.swift` + `VTOpticalFlowEngine.swift`)**：
  - 退出 PiP 时无条件 `flush(removingDisplayedImage: false)` 释放 `AVSampleBufferDisplayLayer` 积压帧；
  - PiP 活跃播放期间每 60 秒自动执行一次无感 `flush`，阻断长播内存线性攀升。

## [v0.1.0-beta.58] - 2026-12-06

### 顶栏防挤压修复、2× 画质热切换无重建与音画同步收紧
- **修复顶栏长片名挤压时间/电量胶囊畸形 (`LiquidGlassPlayerView.swift` + `CinemaPlayerComponents.swift` + `PlayerHUDComponents.swift`)**：
  - 移除 `PlayerTopInfoBar` 与片名文本的 `.layoutPriority(1)`，为 `PlayerSystemStatusPill` 与 `toolbarActionButtons` 赋予 `.fixedSize(horizontal: true, vertical: true)` 与 `.layoutPriority(2)`，并为时间与电量百分比文本添加 `.lineLimit(1)`，彻底避免超长文件名将右上角时钟压成竖排多行。
- **消除 `2×` 模式下切换画质预设时的无谓 ANE 会话重建 (`RemoteStreamOpticalFlowWorker.swift` + `RemoteStreamOpticalFlowWorker+Sessions.swift`)**：
  - 新增 `RemoteOpticalFlowBudgetPlanner.doesQualityCooperationAffectPlan`，仅在合作状态真正影响分辨率阶梯时（`.fps120` 或未开启低分高帧回退的 `.fps60`）才重建 ANE 会话；`2×` 模式下切换「原画 / 动漫强化」保持零中断、零掉帧、零内存尖峰。
- **收紧 `2×` 模式 FFmpeg 常态音画偏移 (`RemoteStreamOpticalFlowWorker.swift` + `OpticalFlowPlayerController+FFmpegBackend.swift`)**：
  - 将 `.x2` 分支的 `effectiveFFmpegPacerLagSeconds` 收紧至 `[0.020, 0.038]`（`safeLag * 0.28`），并将 `ffmpegDecodeLead` 设为 `max(0.032, effectiveLag * 0.45)`，把常态 `avDelta` 从 `-60ms` 区间进一步收紧。

## [v0.1.0-beta.57] - 2026-12-04

### 夸克风格右侧抽屉与横排倍速条、分场景超分（2D/3D/真人/科幻）、内存队列收紧与原生影院音效
- **合并顶栏 `...` 与设置齿轮，重构夸克风格播放器抽屉 (`PlayerRightSideDrawers.swift` + `LiquidGlassPlayerView.swift`)**：
  - 顶栏右侧统一收敛为唯一 `...` 入口，点开弹出右侧半屏玻璃抽屉（顶部快捷操作行 + 播放方式 / 画面比例 / 双击步长 / 手势开关）；
  - 倍速改为进度条上方横向药丸条 `PlayerSpeedStripBar`；「画质 / 音效」合并为右侧卡片抽屉 `PlayerRightQualityAudioDrawer`（含 SVIP 角标位）。
- **分场景超分重构 + `2×` 清晰度优先协同 (`VideoEnhancementOptions.swift` + `OpticalFlowPlayerController+*.swift`)**：
  - 明确区分 **2D 动画 (`Anime4K`)**、**3D 动画 (`FSRCNN 质感`，关闭 `lineDarken` 防毛发/窗帘糊边)**、**真人电影 (`MetalFX 重建`)**、**科幻暗场 (`EDR 抗噪微对比度`)** 与 **老片去糊**；
  - 仅重度 3-Pass 2D 动漫强化触发 ANE `810p` 降档协同，3D / 真人 / 科幻在 `2×` 下保持 `1080p` ANE 清晰度。
- **内存大幅收紧 (`FFmpegPacketQueues.swift`)**：
  - 高内存设备数据包队列从 `4,800/128MB + 24,000/32MB` 收紧至 `1,800/48MB + 6,000/12MB`，后台缓存内存水线从 `850MB` 降至 `520MB`。
- **零依赖原生影院音效 (`FFmpegDemuxDecodeSession.swift` + `PlayerCoordinator.swift`)**：
  - 在 `AVAudioEngine` 链路挂载 4 段 `AVAudioUnitEQ`，实时支持 **标准音效 / 清晰人声 / 立体环绕 / 超重低音**。

## [v0.1.0-beta.56] - 2026-12-04

### 恢复 60/120fps 稳帧分辨率阶梯、Apple TV 化夸克网盘与首页、全量清理 HUD 阴影与二级 Sheet 统一 Liquid Glass
- **60/120fps 补帧策略回退稳帧方案 (`RemoteStreamOpticalFlowWorker.swift` + `UserPreferencesStore.swift`)**：
  - 针对 `iPhone16,2` 实机 `1440×810 [×4]/[×5]` 超越 `41.7ms` 帧预算导致冻屏的问题，默认恢复经过验证的 `60fps`（`810p/720p`）与 `120fps`（`720p/540p/480p`）阶梯；实验室开关调整为「强制 60/120fps 保持 2× 高清分辨率」。
- **对标 Apple TV 改造夸克网盘目录与首页 (`CloudMediaGridCard.swift` + `CloudMediaLibraryView.swift` + `InfuseHomeShellView.swift`)**：
  - 去除夸克/网盘目录网页感面包屑横条，默认启用 Apple TV 风格 **海报/文件夹玻璃网格 (`CloudMediaGridCard`)**（支持一键切换列表/网格、回到根目录）；
  - 首页新增 `HomeQuickSourcesStrip`（已挂载夸克/Emby/WebDAV 片源一键直达）并将顶栏 `+` 升级为快速打开菜单。
- **全量清理 HUD 阴影、4Hz 重绘与二级弹窗统一 (`PlayerHUDComponents.swift` + `CinemaPlayerComponents.swift` + `PlayerGestureOverlay.swift` + `PlayerDiagnosticAndSettingsSheets.swift` + `PlayerLibraryAndSubtitleSheets.swift`)**：
  - 清除 `CinemaScrubBar`、`BufferingSpeedPill`、`PlayerCompactStatsHUD`、`PlayerGestureFeedbackOverlay` 全部 10 处 `.shadow(` 离屏渲染，解除 `PlayerTopInfoBar` 与 `PlayerCenterTransportControls` 对 4Hz `optical` 的直接订阅；
  - 全部 6 个二级弹窗移除 `.scrollContentBackground(.hidden)` 与深色硬背景，统一为 iOS 26 原生 Liquid Glass 与 `Button(role: .close)`。

## [v0.1.0-beta.55] - 2026-12-04

### 消除设置二级菜单滑动卡顿、60/120fps 默认沿用 2× 高清分辨率（旧方案归入实验室）、夸克网盘目录浏览优化
- **消除播放选项二级菜单滚动卡顿 (`PlayerUnifiedSettingsSheet.swift` + `PlayerControlStrips.swift` + `PlayerLibraryAndSubtitleSheets.swift`)**：
  - `PlayerUnifiedSettingsSheet` 与 `SubtitleSettingsSections` 解除对 `coordinator` 和 `subtitleManager` 的整页 `@ObservedObject` 观察，改由 `onReceive` 精确订阅所需属性，彻底屏蔽播放中 `runtimeTimeline` 与逐句 `embeddedLiveLines` / `ffmpegActiveBitmap` 引发的整表重建；
  - `FrameRatePresetStrip` 与 `QualityPresetStrip` 解除 4Hz `optical` `@ObservedObject` 订阅，并在字幕预览卡片启用 `.drawingGroup()` 离屏缓存。
- **60/120fps 保留 2× 高清分辨率上限 + 实验室备案 (`RemoteStreamOpticalFlowWorker*.swift` + `UserPreferencesStore.swift` + `InfuseHomeShellView.swift`)**：
  - 默认关闭实验室开关时，60fps 与 120fps 均沿用 2× 同级高清分辨率阶梯（`1080p/810p`，协同画质增强时为 `810p/720p`）；
  - 将此前备案的 60/120fps 低分辨率稳帧降档方案（`720p/540p/480p`）收纳至「设置 → 实验室开发功能」开关（`labHighFPSLowResFallbackEnabled`）。
- **夸克网盘进入目录优化 (`CloudMediaLibraryView.swift` + `UserPreferencesStore.swift`)**：
  - 新增 `directoryCache` 目录内存缓存实现返回上一级与重复进入秒开、胶囊式自动滚动面包屑导航、顶栏排序（默认/名称/大小）与筛选（全部/仅文件夹/仅视频）菜单，以及夸克根目录一键「继续浏览上次目录」快捷直达。

## [v0.1.0-beta.54] - 2026-12-04

### UI 入口重组与二级菜单现代 Liquid Glass 改版 + 消除高频重绘与动画卡顿
- **UI 入口重组 (`LiquidGlassPlayerView.swift` + `PlayerHUDComponents.swift` + `InfuseHomeShellView.swift`)**：
  - 顶栏右侧聚合为 `GlassEffectContainer` 组合，原先隐藏于 `(i)` 长按菜单的「画面铺满全屏」「默认展开参数面板」「实时技术参数」及「运行日志与硬件体检」整合进显式「更多 (`ellipsis`)」原生 `Menu`；
  - 底部倍速抽屉升级为原生 `Menu` + `Picker`，片源清晰度切换胶囊补充分组 `Section`，底部各功能胶囊统一接入 `PlayerChipButtonStyle` 按压弹性缩放；
  - 首页重构为系统 iOS 26 `Tab` + `.tabBarMinimizeBehavior(.onScrollDown)`，快速打开与收藏夹磁贴接入 `GlassEffectContainer`。
- **叶子视图拆分与主线程解耦 (`PlayerMotion.swift` + `PlayerHUDComponents.swift` + `PlayerHUDOverlayCards.swift` + `PlayerGestureOverlay.swift` + `PlayerUnifiedSettingsSheet.swift`)**：
  - `LiquidGlassPlayerView` 与 `PlayerUnifiedSettingsSheet` 解除对高频 `OpticalFlowPlayerController` / `SubtitleManager` 的直接 `@ObservedObject` 订阅，改由 `PlayerTopInfoBar`、`PlayerTimelineRow`、`PlayerCenterTransportControls`、`PlayerStatusOverlayLayer`、`PlayerEpisodeOverlayCards`、`PlayerSubtitleLayer`、`PlayerAudioTrackMenu`、`PlayerStatsHUDLayer` 等独立 `struct View` 叶子视图各自吸收更新；
  - 统一 `PlayerMotion` 动画曲线（`.smooth` / `.snappy`）与 `accessibilityReduceMotion` 降级，合并互斥抽屉枚举 `PlayerDrawer`，移除 HUD/浮卡 `.shadow` 改用 0.8pt 描边，保留高帧率 `usesLightweightHighFPSHUD` 轻量实底保护，移除所有弹窗 `.presentationBackground(.ultraThinMaterial)` 改用系统 Liquid Glass；
  - `InfuseHomeShellView` 离线片库目录扫描移入 `Task.detached(priority: .utility)` 消除切 Tab 卡顿。

## [v0.1.0-beta.53] - 2026-12-04

### 根治在线切帧率 `SIGSEGV` 闪退、攻克 `4K -> 120fps` 满帧障碍、精修画中画 HDR 清晰字幕与 MKV 字幕切换闭环
- **修复 `reconfigure` / `shutdown` 并发 `teardownSession()` `SIGSEGV` (`RemoteStreamOpticalFlowWorker.swift`)**：
  - 将 `reconfigure()`、`updateQualityEnhancementCooperation()` 与 `shutdown()` 对 `VTFrameProcessor` 和缓冲池的拆建彻底收口为单消费 `WorkerStep` 串行闭环，杜绝主线程与 `drainLoop()` 并发调用 `processor?.endSession()` 触发 `VideoToolbox` / `libdispatch` 空悬指针崩溃，并在输出帧组装区间补齐 `autoreleasepool`。
- **打通 `4K -> 120fps` 实机满帧与「动漫强化」低显存高帧 (`RemoteStreamOpticalFlowWorker.swift` + `OpticalFlowPlayerController+FFmpegBackend.swift` + `VideoEnhancementOptions.swift` + `MetalVideoEnhancer+Anime4K.swift`)**：
  - `.fps120` 补齐 `(960×540, 854×480)` 降档台阶（开启「低清超分 / 动漫线条」协同时 4K `120fps` 直起 `960×540`），并将 `.fps120` 预算过载判定收紧至 `0.84` 以秒级稳住 ANE；
  - 新增 `effectiveFFmpegPacerLagSeconds`，停止在 FFmpeg 解码路径扣除无效 `decodeLookahead`，将 `120fps` 渲染裕度由 `38ms` 恢复至 `~105ms` 并将解码前向水窗抬高至 `~28–40` 帧，消灭 `drop(late=1080, busy=160)`；
  - `effectiveMetalFXOutputDimensions` 在 `outputFPS > 95` 下封顶 `1920×1080`；高帧激活期间将 `Anime4K` 提前至 MetalFX 放大前的低清原纹理运行，单帧耗时从 `21.09ms` 降至可稳跑 `48fps+`、FP16 显存立省 `~58MB`；同步清理代理陈旧前置缓存与过期路由。
- **修复画中画小窗字幕模糊/PQ HDR10 发虚 (`PiPSubtitleCompositor.swift` + `SubtitleExtraFormatParsers.swift`)**：
  - 精确识别 `420v` 8-bit 与 `P010` 10-bit 挂接的 PQ ST 2084 / HLG / BT.2020 色彩矩阵，通过 256 级 ~220nit PQ LUT 渲染消除 8-bit `420v` PQ 字幕被 SDR `Y=235` 推爆至 10,000 nits 泛光糊字；改用 `2×2` 色度块均值混合、宽屏适配字号放大、像素对齐锐化字体渲染与 `.high` PGS 缩放。
- **修复 MKV 内封字幕切回空白与多区域 PGS 丢行 (`FFmpegPacketQueues.swift` + `FFmpegDemuxDecodeSession*.swift` + `SubtitleManager.swift`)**：
  - `FFmpegSubtitlePacketCache` 同步保留当前激活与未激活字幕流近 `[-18s, +25s]` 滑窗，并用非破坏式 `snapshotPackets` 替代一次性 `popPackets` 销毁，解决 `#7 -> #8 -> #7` 来回切轨出现十几秒无字幕空白的问题；
  - 为字幕发射挂载 `subtitleGeneration` 代数锁与 `FFmpegSubtitleBitmapFrame.merged(_:)` 多区域 PGS 合并，支持异步加载时延迟保留 `ffmpeg-sub:` 历史选择。

## [v0.1.0-beta.52] - 2026-12-03

### 解锁三缓冲零丢帧与 4K 超分协同稳帧、大原盘代理抗断流优化，以及播放器 HUD 交互打磨
- **GPU 三缓冲真并发与 4K HDR 超分协同 (`MetalVideoEnhancer.swift` + `RemoteStreamOpticalFlowWorker*.swift` + `VTOpticalFlowEngine.swift`)**：
  - 将非过渡期的 `recommendedMaxInFlightDrawables` 从 `2` 提升至硬件三缓冲 `3`（对齐 `CAMetalLayer.maximumDrawableCount = 3`），并在 `aspectFill` 满屏渲染时将 `loadAction` 设为 `.dontCare` 节省 tile 内存带宽，根治 `beta.51` 日志中 `busy=546`（掉至 22~34fps）问题；
  - 4K 片源启用「低清超分 / 动漫线条」时，`2×` ANE 光流直起最均衡的 `1440×810`（1.59× 直进 `MetalFX 2292×1290·EDR`，跳过耗时且易过热的 `1920×1080` 前百秒硬扛）；同时将 `budgetGuard` 超载门限收敛至 `0.86` 并打通 `.skippedBusy` 拥堵上报快速降档闭环。
- **高码率 4K Remux 代理提速与队列瘦身 (`ProxyUpstreamRelays.swift` + `LocalHTTPStreamProxy.swift` + `FFmpegPacketQueues.swift`)**：
  - `ProxyRouteChunkCache` 升级为 `2MB` 分块（`maxCachedChunks = 24` / `prefetchAheadCount = 14` / `maxConcurrentPrefetchTasks = 6`），将高码率蓝光原盘的上游 Range 往返请求减半；单分块请求超时由 `8s` 提至 `12s`、断线重试增至最多 2 次，降低夸克长尾断连引起的连环 stall；
  - 将 `FFmpegPacketQueueBudget.audioMaxCount` 从 `96,000` 瘦身为 `24,000`（低内存 `12,000`），避免 TrueHD Atmos 在内存堆积近 80 秒无效数据包。
- **播放器 UI/UX 全面精修 (`LiquidGlassPlayerView.swift` + `PlayerGestureOverlay.swift` + `PlayerCoordinator.swift` + `PlayerControlDrawers.swift`)**：
  - 底部控条引入 `ViewThatFits` 竖屏防挤压横滑适配，并在字幕键旁新增 **音轨一步直切 `Menu`**（支持直切换轨及跳转“更多音频设置”）；
  - 通过 `PlayerOverlayLayoutPolicy.bottomRightCardBottomPadding` 与动态字幕底距在打开底部抽屉时自动避让抬升「跳过片头 / 下一集」卡片，消灭遮挡重叠；
  - 修复双击手势浮层图标硬编码 `.10` 与设置步长不符的问题（新增 `PlayerGestureMath.skipFeedbackSymbolName`）；并将高帧/超分激活期间 HUD 与统计面板切换为轻量玻璃背景减少额外 GPU 重采样竞争。

## [v0.1.0-beta.51] - 2026-12-03

### 根治 Seek/退首页内存暴涨与快进过热、修复 MKV/PGS 切字幕失效、净化诊断日志
- **Seek 轻量刷新与持续内存/散热治理 (`RemoteStreamOpticalFlowWorker.swift` + `RemoteStreamOpticalFlowWorker+Sessions.swift`)**：
  - 将 Seek/时钟跳变调用的 `reset()` 从 `wantsReconfigure = true` 改为轻量 `wantsSeekReset = true`：保留已预热好的 `VTFrameProcessor` 与 `CVPixelBufferPool`（彻底消除长按快进反复毁建 ANE/Espresso 会话造成的内存阶梯式暴涨），同时保留预算守卫已降格的自适应分辨率（不再每 Seek 一次就强制升回 `1080p` 超预算诱发 `therm=过热`）；新增会话内部单调时间戳保障向后 Seek 不触发 `-19730`；
  - 在工作线程缓冲池分配、缩放与释放路径引入 `autoreleasepool` 与 `CVPixelBufferPoolFlush(..., .excessBuffers)`。
- **全链路缓冲收紧与停播/退首页真释放 (`OpticalFlowPlayerController+RemoteStream.swift` + `VTOpticalFlowEngine.swift` + `MetalVideoEnhancer.swift` + `ProxyUpstreamRelays.swift`)**：
  - 将 `AVPlayerItem.preferredForwardBufferDuration` 从 `120.0` 下调至 `35.0`，并在 `ProxyUpstreamSessionPool` 显式禁用 `config.urlCache = nil`；
  - `stopInternal(preservingCallbacks:)` 主动调用 `cancelPendingSeeks()` / `asset.cancelLoading()`，停播退首页时释放 `metalEnhancerStorage = nil` 并清理 `URLCache.shared`；`MetalVideoEnhancer.reset()` 与内存告警同步执行 `CVPixelBufferPoolFlush`。
- **修复《驯龙高手》等 MKV 切字幕失效与 PGS 图形字幕闪灭 (`FFmpegPacketQueues.swift` + `FFmpegDemuxDecodeSession*.swift` + `SubtitleExtraFormatParsers.swift` + `SubtitleManager.swift`)**：
  - `updateStreamDiscardFlags()` 不再对未选中的内封字幕流设 `AVDISCARD_ALL`，新增有界 `FFmpegSubtitlePacketCache`（每轨最多 96 包 / 2MB），切换 `ffmpeg-sub:*` 时立即重放窗口缓存包秒出当前字幕，且支持 `preferredEncoding` 实时传透至 FFmpeg；
  - 将 `SubtitleManager` 图形字幕从单变量 `ffmpegActiveBitmap` 升级为时间滑窗队列 `ffmpegLiveBitmaps` + `FFmpegSubtitleBitmapFrame.clearMarker(atPTS:)`，解决解封装超前读取到 PGS 清屏包或下句时提前抹零的问题；同时阻止异步云盘扫描结束后用旧历史 `preferredTrackID` 覆盖用户手动选择的轨道。
- **诊断日志净化 (`CrashBlackboxRecorder.swift` + `PlayerCoordinator+CrashBlackbox.swift` + `PlayerDiagnosticAndSettingsSheets.swift`)**：
  - `appendCrashBlackboxSectionIfAvailable` 仅在本轮启动确实捕获到上次异常时才顶置拼入黑匣子报告，消除 `beta.44` 旧档案长期占满后续版本正常导出日志开头的问题，并在日志中心新增「清空历史闪退档案」按钮。

## [v0.1.0-beta.50] - 2026-12-03

### 画中画实时字幕、小窗回 App 自动续播，以及 Big5/切新片乱码修复
- **画中画实时字幕 (`Sources/Engine/PiPSubtitleCompositor.swift` + `OpticalFlowPlayerController+PlaybackAndPiP.swift` + `PlayerCoordinator+SystemIntegration.swift`)**：
  - 由于系统 `AVSampleBufferDisplayLayer` 画中画仅显示入队视频缓冲而不渲染 App 上层 SwiftUI 字幕视图，新增 `PiPSubtitleCompositor` 纯 CPU 缓存合成器：只在台词变化时用 CoreGraphics 绘制高对比度圆角字幕条，再将脏矩形行毫秒级合成到 2 缓冲循环 `CVPixelBufferPool`（支持 NV12、10-bit P010 HDR10 与 BGRA，且支持内封图形 PGS 位图），零后台 Metal 提交崩溃风险。
- **修复画中画回到 App 不能自动回到 App 播放 (`PictureInPictureCoordinator.swift` + `PlayerCoordinator+PictureInPicture.swift`)**：
  - 修复点击小窗「恢复 App」按钮时因 `UIApplication.applicationState` 仍短暂处于 `.inactive`，导致 `didStopPictureInPicture` 误调 `onDismissedInBackground()` 把视频暂停的问题；
  - 从后台直接点击桌面 GlassMPV App 图标回到前台时，若后台画中画正在播放，通过 `stopForForegroundReturn()` + `resumeIfNeededFromPiPReturn` 自动收回小窗并立即恢复全屏 Metal 与音视频同步播放。
- **修复外挂/内封中文字幕首次自动读取仍乱码 (`SubtitleEncodingAndConversion.swift` + `SubtitleManager.swift`)**：
  - 在 `readabilityScore` 加入常用简繁汉字与中文标点加权（消除 Big5 繁体字幕被 `.gb18030` 汉字集与 `+5` 偏置抢占导致整轨变生僻汉字乱码的顽疾），并支持尾部奇数字节 BOM-less UTF-16 识别；
  - `SubtitleManager.resetForNewMedia()` 切新片时自动重置手动选择的旧编码回 `.auto`；同时拓展 FFmpeg 中文字幕语言标签匹配（含 `chs`/`cht`/`zh` 与 `detail` 语种识别），并在同目录云盘高匹配字幕就绪时自动取代临时兜底内封轨。

## [v0.1.0-beta.49] - 2026-12-03

### 零温控降档、物理视口 1:1 精确超分与 Shader 单点降耗（不损画质/补帧真降温）
- **全面移除温控限流 (`VideoEnhancementOptions.swift` + `MetalVideoEnhancer.swift`)**：
  - `VideoEnhancementPlanner.effectiveUpscaleBudget` 全温域保持满血输出上限（`.serious`/`.critical` 均不再砍分辨率或关闭 `MetalFX`），并与 `ANE` 补帧策略（`effectivePowerThermalCap` / `shouldEnableANEVTSuperResolution`）一致保证画质与帧率零降档。
- **屏幕物理视口精确像素封顶 (`VideoEnhancementPlanner.viewportMatchedUpscaleBudget`)**：
  - 消除旧版 `max(1440, drawShort)` 将 `1080p/720p` 在 `2796×1290` 屏幕强行放大至 `2560×1440` 再被系统缩回 `2292×1290` 的 ~20%–35% 超屏幕像素空算，精确贴合屏幕物理视口（`2292×1290` 1:1 OLED 行像素），零视觉损失下大幅削减 `MetalFX`、FP16 片元及 `CAMetalLayer` 显存带宽热量；同时在 4K/iPad 大屏维持最高 `3840×2160` 预算。
- **消除 MetalFX 后级冗余采样与双倍去模糊 (`postMetalFXBalancedParameters` + `Sources/Metal/VideoEnhancer.metal`)**：
  - `MetalFX` 已完成神经网络级边缘重建，因此统一关闭后级冗余 `deblur`/`lineDarken`（消除过锐白边光晕与 ALU 热量）；针对 `<1.30×` 轻微放大（如 `1080p→1290p`）同步省略 5/9-tap 邻域 CAS 采样；
  - 在 `displayEnhanceYUVFragment` 与 `displayEnhanceBGRAFragment` 中新增 `applyClarityFastH` 单点直出快速分支，跳过 8 次无效邻域纹理读取，将片元纹理读取量降低 **5×–9×**。

## [v0.1.0-beta.48] - 2026-12-03

### 竖向 Liquid Glass 手势胶囊、顶栏 `(i)` 与倍速抽屉重构、超分降温及中文字幕乱码修复
- **播放器视觉统一与交互重排 (`PlayerGestureOverlay.swift` + `PlayerControlDrawers.swift` + `LiquidGlassPlayerView.swift` + `PlayerControlStrips.swift` + `PlayerUnifiedSettingsSheet.swift` + `InfuseHomeShellView.swift`)**：
  - **边缘竖向手势液态玻璃胶囊**：亮度调节固定左侧边缘竖向暖金渐变 `.glassEffect(.regular, in: .capsule)` 胶囊，音量调节固定右侧边缘竖向冰青渐变竖向胶囊，长按 `2.0× 倍速快进` 升级为半透明液态玻璃胶囊；
  - **顶栏右上角极简 `(i)` 切换与底栏倍速抽屉**：移除顶栏参数大胶囊，统一由 `(i)`（`info.circle` / `info.circle.fill`）液态玻璃圆钮切换左上角硬件参数面板；底栏倍速升级为可折叠 `SpeedPresetStrip`（`0.5×–2.5×` + 一键 `1.0×` 复位），对齐底栏控制胶囊高度并统一深色半透明次级设置面板样式；
  - **下线无效开关与日志收敛**：移出实机恒报错 `-19730` 的 `2× 超分` 开关；将 `waveform.path.ecg` 运行日志入口严格收敛至设置页面内部（移出首页导航栏、播放器顶栏快捷菜单与报错横幅）。
- **超分触发一致性校准与 GPU 发热治理 (`MetalVideoEnhancer.swift` + `VideoEnhancementOptions.swift`)**：
  - 校准 `shouldAutoMetalFXUpscaleOpticalFlow` 为 `max(inputWidth, inputHeight) >= 1900 || min(inputWidth, inputHeight) >= 1000`，消除 `1920×816`（2.35:1 4K 超宽屏 ANE 降采样）在原画模式误触发自动 MetalFX 的差异；
  - 恢复 `effectiveUpscaleBudget` 温控封顶（`.serious` 限幅 `1920×1080`、`.critical` 收束高帧超分），并增加 `shouldSkipRedundantMetalFXPass` 与 `postMetalFXBalancedParameters`（超分后关闭 `lineDarken`、减弱 `clarity`/`deblur`/`cas`），大幅降低 MetalFX 持续功耗与发热。
- **外挂与 MKV 内封字幕防乱码加固 (`SubtitleEncodingAndConversion.swift` + `SubtitleModels.swift` + `FFmpegDemuxDecodeSession+MediaDecode.swift`)**：
  - 新增 BOM-less UTF-16LE/BE 自动探测与 `utf8MultiByteValidityRatio >= 0.85` 容错，避免个别损坏字节拖垮整份 UTF-8 中文字幕；
  - 新增 `SubtitleParser.extractFFmpegASSDialogueText(_:)` 精确切分 `Dialogue:`（9 逗号）与 FFmpeg `ReadOrder`（8 逗号），使用 `decodeFFmpegSubtitleCString` 多编码识别解析 `rect.ass`/`rect.text`，并规范 PGS 位图默认 `1920×1080` 画布。

## [v0.1.0-beta.47] - 2026-12-03

### 后台画中画小窗、液态玻璃亮度/音量胶囊重构与高倍速/超分日志根治
- **系统级「后台画中画小窗」(`PictureInPictureCoordinator.swift` + `OpticalFlowPlayerController+PlaybackAndPiP.swift` + `PlayerCoordinator+PictureInPicture.swift`)**：
  - 基于 `AVPictureInPictureController.ContentSource(sampleBufferDisplayLayer:playbackDelegate:)` 与 `SampleBufferDisplayContainerView` 打通本地、`AVPlayer+ANE` 及 `FFmpegKSPlayer` 全链路后台小窗悬浮播放，支持播放/暂停/快进退/关闭自动暂停及一键恢复全屏；
  - 进入小窗与后台过渡期自动将 `displayLayer` 保持非隐藏并以首帧预热、`shouldBypassMetalForBackgroundOrPiP` 旁路 Metal 显存/着色器避免后台 GPU 中止，并通过主队列后台 60Hz 兜底定时器保活三内核送显；
  - 播放器右上角顶栏新增 `pip.enter`/`pip.exit` 快捷按钮，设置面板新增「切后台自动开启小窗 (画中画)」开关（默认开启，持久化于 `UserPreferencesStore`）。
- **重绘「Liquid Glass」亮度与音量滑动调节悬浮胶囊 (`PlayerGestureOverlay.swift`)**：
  - 移除居中黑底旧方框，重设计为悬浮于顶部区域的 `.glassEffect(.regular, in: .capsule)` 液态玻璃胶囊（图标渐变光圈 + `.symbolEffect(.replace)` + 渐变进度条与阴影 + 等宽数字百分比 + `.move(edge: .top)` 动效），调节时不再遮挡画面中心与字幕。
- **修复 `v0.1.0-beta.46` 真机日志高倍速掉帧与 `spatial2x` `-19730` 告警循环**：
  - **高倍速 `120Hz` 联动调度 (`OpticalFlowPlanningAndBudget.swift` + `VTOpticalFlowEngine.swift` + `OpticalFlowPlayerController+RemoteStream.swift` + `RemoteStreamOpticalFlowWorker.swift`)**：`syncDisplayLinkState` 与队列上限按 `playbackSpeed` 缩放目标刷新率，解除 `25fps×2×@1.5×=75fps` 被锁在 `60Hz` 导致的 `drop(late=27986)` 与 `avDelta=-156.9ms`；Pacer 迟帧宽限期、前瞻解码窗口与 Worker 墙钟预算同步按倍速动态适配，且 `setSpeed` 实时触发 `syncDisplayLinkState()`。
  - **硬件 `spatial2x` (`-19730`) 单次熔断回退 (`RemoteStreamOpticalFlowWorker*.swift` + `VTOpticalFlowEngine.swift`)**：检测到机型不支持 `VTLowLatencyFrameInterpolationConfiguration(spatialScaleFactor: 2)` 抛出 `Processor is not initialized` 时，首次失败即锁定 `spatial2xHardwareUnsupported` 并直接跳过所有 `+2×` 候选恢复标准 ANE 光流，同时回写关闭 `vtSpatial2x` 状态与轻提示。

## [v0.1.0-beta.46] - 2026-12-03

### 全链路分辨率/超分透出、顶栏精简与消除 `bufStalls=9` 断流震荡
- **全链路分辨率与超分执行方透出 (`MetalVideoEnhancer.swift` + `MetalVideoEnhancer+Anime4K.swift` + `PlaybackTelemetry.swift` + `PlayerCoordinator.swift` + `LiquidGlassPlayerView.swift`)**：
  - 保留 `Anime4K` 前置空间超分身份（如 `MetalFX+Anime4K-Full` / `Bicubic+Anime4K-Full`），不再覆盖擦除；
  - 新增 `PlaybackHUDMetrics.resolveResolutionChainSummary` 与增强版 `resolveResolutionModeBadge`，准确透出 `原片 → 降采(ANE) → Apple VTSR / ANE 2× / MetalFX+Anime4K → 目标分辨率`，并直接展示在 `compactStatsHUD`、运行日志中心与诊断导出文本中。
- **播放器顶栏右上角按钮精简 (`LiquidGlassPlayerView.swift` + `PlayerUnifiedSettingsSheet.swift`)**：
  - 将右上角 5 枚按钮/胶囊简化为「时钟电量 + 旋转 + 参数角标」，移除单独占位的高冗余缩放/日志圆钮，将「打开运行日志中心」与「切换铺满/适应画面」整合进长按参数角标快捷菜单，并在设置面板左上角同步提供 2 步直达日志入口。
- **消除 FFmpeg 音频缓冲锯齿卡顿与代理并发冲击 (`FFmpegAudioCoalescer.swift` + `FFmpegPacketQueues.swift` + `FFmpegDemuxDecodeSession*.swift` + `ProxyUpstreamRelays.swift`)**：
  - 将 `FFmpegBackpressurePolicy.audioHighWaterSamples` 提至 `57,600`（`1.2s`）并启用动态 `shouldThrottleAudioDecode`，配合 `0.4s`（`19,200` 采样）起播/Seek 音频预攒闸门与 `FFmpegRebufferGate` 连续卡顿自适应滞回（`0.5s → 0.8s → 1.0s`），彻底打断 `0.5s ↔ 0.8s` 震荡；
  - 移除 `runVideoDecodeLoop` 对 `isRebuffering` 的硬性阻塞，让视频与 ANE 队列在音频重蓄期提前预热；
  - 将 `ProxyRouteChunkCache` 瞬时预取并发由 12 路收束为有序 `4` 路滑窗（维持 12MB 预取跨度）。
- **显存与 Metal 着色器提效 (`MetalVideoEnhancer.swift` + `Anime4KSuperRes.metal`)**：
  - 关闭或切离 `Anime4K` 时立即释放 4 张私有 FP16 纹理；将 `anime4KClampAndLumaGrad` 的 3×3 采样改为整数坐标 `access::read`，降低采样器插值开销。

## [v0.1.0-beta.45] - 2026-12-03

### 精准定位并根治 `runDemuxLoop` 首包 `SIGBUS (10)` 闪退
- **黑匣子直击根因并彻底修复 (`FFmpegPacketQueues.swift` + `FFmpegDemuxDecodeSession+Workers.swift`)**：
  - 由 `v0.1.0-beta.44` 上线的 `CrashBlackboxRecorder` 现场栈直接定位崩溃点：`FFmpegDemuxDecodeSession.runDemuxLoop()` 内局部逃逸闭包 `emitBufferedProgress`（捕获 `[weak self]` 与 4 个可变局部 `var`）在 Swift 6.0 Release `-O` 编译优化后于 ARM64e 首包入队时触发 `SIGBUS (10)`。
  - 删除局部逃逸闭包，改用纯值类型 `FFmpegDemuxBufferProgressTracker` 与普通实例方法 `emitBufferedProgressIfNeeded`，并为 `streamsPtr` 下标访问补充流索引边界校验。

## [v0.1.0-beta.44] - 2026-12-03

### 上线防闪退「飞行黑匣子 + 崩溃归档导出」，并修复音频引擎/Jetsam 闪退隐患
- **闪退黑匣子与崩溃现场持久化 (`CrashBlackboxRecorder.swift` + `GlassMPVApp.swift` + `PlayerCoordinator+CrashBlackbox.swift` + `InfuseHomeShellView.swift` + `PlayerDiagnosticAndSettingsSheets.swift`)**：
  - 实时将引擎日志、UI 操作与每 2s 遥测面包屑追加写入 `Documents/CrashLogs/live-flight-recorder.log`（支持 iOS「文件」App 直接拷贝）；
  - 挂载 `NSSetUncaughtExceptionHandler` 与零堆分配 POSIX 信号处理器（`SIGABRT`/`SIGSEGV`/`SIGBUS`/`SIGILL`/`SIGTRAP`/`SIGFPE`）写入 `crash-signal.txt`，并通过 `active-session.marker` 自动识别 iOS Jetsam 内存强杀；
  - 重启后自动归档为 `Crash-YYYYMMDD-HHmmss.txt`（保留最新 10 份），首页弹出醒目闪退提醒卡片，运行日志中心顶置「🚨 闪退黑匣子日志」支持一键复制与导出 `.txt`。
- **`AVAudioEngine.isRunning` 安全启动护栏 (`FFmpegDemuxDecodeSession.swift` + `FFmpegDemuxDecodeSession+AudioRebuffer.swift`)**：
  - 新增 `safePlayAudioNodeIfRunning()`，每次 `play()` 前校验 `engine.isRunning` 与连接归属并在必要时重拉 `engine.start()`，消除音频路由切换/断流重蓄期触发 `_engine->IsRunning()` `NSException` 闪退。
- **Jetsam 防爆内存安全水位刹车 (`FFmpegPacketQueues.swift` + `FFmpegDemuxDecodeSession+Workers.swift` + `OpticalFlowPlayerController+FFmpegControls.swift`)**：
  - 将暂停预缓存上限调优至 Jetsam 安全值（≥6GB 机型 `4,800包/128MB` 视频 + `96,000包/32MB` 音频；<6GB 机型 `2,400包/72MB` + `48,000包/20MB`），并增加 `850MB`/`580MB` 动态内存水位上限与 `didReceiveMemoryWarning` 响应。

## [v0.1.0-beta.43] - 2026-12-03

### 消除 `busy=170` 降帧、升级夸克级暂停深度缓存与 3 层进度条并修复断流碎卡
- **GPU 双缓冲放行 (`MetalVideoEnhancer.swift`)**：`recommendedMaxInFlightDrawables` 仅在 HUD 过渡动画期间降为 `1`，非过渡帧统一使用 `2`，根除 `2×` + MetalFX HDR (`1920×816→2796×1188·EDR`) 在 `16.7ms` 节拍下频发 `skippedBusy` (`busy=170`) 掉帧至 36~41fps 的问题。
- **夸克网盘级深度暂停缓存与代理提速 (`FFmpegPacketQueues.swift` + `FFmpegDemuxDecodeSession.swift` + `ProxyUpstreamRelays.swift` + `OpticalFlowPlayerController+RemoteStream.swift`)**：
  - 新增 `FFmpegPacketQueueBudget.recommended`，6GB+ 机型解锁 `12,000包/240MB` 视频 + `180,000包/64MB` 音频深度缓存池（<6GB 机型 `5,000包/112MB` + `90,000包/32MB`）；
  - `ProxyUpstreamSessionPool` 单主机连接上限提至 `12`、`ProxyRouteChunkCache.prefetchAheadCount` 提至 `12`（12MB 并发预取）；AVPlayer `preferredForwardBufferDuration` 提至 `120s`。
- **纯粹 3 层结构进度条 (`CinemaPlayerComponents.swift`)**：`CinemaScrubBar` 改用清晰 3 层比例展示（暗底槽 / 白色半透明次级缓存进度条 / 亮青已播主进度条），干净直观反映后台缓存增长。
- **FFmpeg 滞回缓冲恢复与 `bufStalls` 透传 (`FFmpegPacketQueues.swift` + `FFmpegDemuxDecodeSession+MediaDecode.swift` + `FFmpegDemuxDecodeSession+Workers.swift` + `OpticalFlowPlayerController+FFmpegBackend.swift`)**：新增 `FFmpegRebufferGate` 在音频断流后等待重蓄 `≥0.50s`（`24,000` 采样）PCM 与 `≥18` 视频包再恢复输出，并同步驱动播放器缓冲圈与 `bufStalls` 计数。

## [v0.1.0-beta.42] - 2026-12-03

### 根治 FFmpeg+ANE 队头驱逐活锁卡顿，上线暂停默认后台缓存与进度条实时缓存显示
- **FFmpeg ↔ ANE 双级零驱逐背压与防活锁 (`RemoteStreamOpticalFlowWorker.swift` + `OpticalFlowSchedulingAndPacing.swift` + `OpticalFlowPlayerController+FFmpegBackend.swift` + `OpticalFlowPlayerController+RemoteStream.swift`)**：
  - 修复 `canAcceptMoreVideoFrames` 在补帧激活时无条件返回 `true` 导致视频无限灌入、触发 `drop(in)` 与 `q=13 / qfull=1038` 挤毁未播队头帧的活锁缺陷：新增 `RemoteOpticalFlowBudgetPlanner.shouldAcceptFFmpegDecodedVideoFrame` 协同约束 `worker.pendingInputCountSnapshot() < 2` 与送显队列高水位；
  - 对齐 FFmpeg 路径 `decodeLeadSeconds`（取消硬编码 `0`），并新增 `OpticalFlowFramePacer.enqueueWithHeadPreservation` 禁止在队头未过期时覆盖队头，从算法上杜绝 `pres` 冻结与连环卡顿。
- **暂停态默认后台缓存与全内核缓存进度联动 (`FFmpegPacketQueues.swift` + `FFmpegDemuxDecodeSession.swift` + `FFmpegDemuxDecodeSession+Workers.swift` + `VTOpticalFlowEngine.swift`)**：
  - 扩容 FFmpeg 有界压缩环形缓冲（视频 `1,500包/72MB`、音频 `36,000包/24MB`），暂停时只要队列仍有 headroom 即持续拉流解封装缓存；
  - 新增 `FFmpegBufferedProgressCalculator` 与 `AVPlayerItem.loadedTimeRanges` KVO，暂停及播放期间均实时更新 `bufferedDurationSeconds`。
- **进度条缓存段清晰可视化 (`CinemaPlayerComponents.swift`)**：
  - 为 `CinemaScrubBar` 换装白青渐变缓冲轨并支持长片小额缓存前方显式露头与平滑线性过渡。

## [v0.1.0-beta.41] - 2026-12-03

### Infuse/mpv 级三线程解耦流水线：根治 `q=6` 驱逐定格与 4K TrueHD 网络抖动卡顿
- **三线程异步解封装/解码架构 (`FFmpegPacketQueues.swift` + `FFmpegDemuxDecodeSession+Workers.swift` + `FFmpegDemuxDecodeSession.swift`)**：
  - 将原单线程 `runSession()` 拆分为 `demux`（解封装 + 字幕）-> 有界压缩 `FFmpegPacketQueue`（视频 `120包/24MB`、音频 `3,600包/8MB`）-> 独立 `videoDecodeQueue` 与 `audioDecodeQueue`，彻底隔离 HTTP 波动与编码帧间耗时，每 5s 输出 `[ffmpeg][perf]` 队列水位与解码 FPS 遥测。
- **零驱逐视频背压 + 音频饥饿时钟冻结 (`FFmpegDemuxDecodeSession+MediaDecode.swift` + `OpticalFlowPlayerController+FFmpegBackend.swift`)**：
  - 修复 `cap=6` + `removeFirst()` 提前挤毁未播帧导致画面停滞数秒、暴跌至 14.4fps 的问题：解码端改用 `canAcceptMoreVideoFrames` 零驱逐让渡等待（队列保底升至 8~10 帧、兜底 cap=16）；
  - 当真实网络抖动耗尽音频缓冲（`queuedAudioSamples == 0`）时，通过 `FFmpegClockStateBox.setAudioStarved(true, atPTS:)` 暂停主时钟推进，消除 `-966ms` 超前丢帧雪崩。
- **代理预取提速 (`ProxyUpstreamRelays.swift`)**：`ProxyRouteChunkCache.prefetchAheadCount` 从 6MB 提升至 8MB。

## [v0.1.0-beta.40] - 2026-12-03

### 根治 FFmpegKit 4K TrueHD Atmos 音画卡顿、时钟超前丢帧与 10-bit 显存膨胀
- **40ms PCM 聚合 + 纯异步 `.dataPlayedBack` 音频管线 (`FFmpegAudioCoalescer.swift` + `FFmpegDemuxDecodeSession.swift` + `FFmpegDemuxDecodeSession+MediaDecode.swift`)**：
  - 将 Dolby TrueHD 7.1（每帧仅 40 采样 / `0.833ms` / `1,200 帧/秒`）在复用缓冲区中重采样后由 `FFmpegAudioPCMCoalescer` 聚合为 `40ms`（`1920` 采样、`25 块/秒`）`Sendable` PCM 块异步投递给 `AVAudioPlayerNode`，彻底取消 `audioQueue.sync` 跨线程风暴；
  - 改用 `.dataPlayedBack` 精确在扬声器播完 `chunk.endPTS` 后微调时钟，并在 `1.0×` 倍速下自动旁路 `AVAudioUnitTimePitch`，配合 `anchorClockIfNeeded(at:)` 首帧后锚定，根治起播时钟超前 `-356ms ~ -501ms` 导致狂丢帧的问题；
  - 用代数 `audioGeneration` 防止 Seek/切音轨后旧回调错扣样本计数。
- **解封装防互饿与 4K 10-bit 资源治理 (`FFmpegDemuxDecodeSession+MediaDecode.swift` + `OpticalFlowPlayerController+FFmpegBackend.swift`)**：
  - 新增 `FFmpegBackpressurePolicy` 保证音频低于 300ms 时不阻滞视频解封装、视频未超前 200ms 时不因音频堵塞读包；
  - 对未选中的多音轨/字幕轨设置 `AVDISCARD_ALL` 避免无谓解复用开销；VideoToolbox 硬解限制 `thread_count = 2` 并收紧直通队列上限至 `6` 帧（4K），降低 485MB+ 内存膨胀与丢帧毛刺。

## [v0.1.0-beta.39] - 2026-12-03

### 修复 MKV 原画直链卡死、超分控件显隐卡顿与高刷帧率波动
- **本地代理 MKV 字节黑洞根治 (`MP4HEV1StreamPatcher.swift` + `LocalHTTPStreamProxy.swift` + `OpticalFlowPlayerController+FFmpegBackend.swift` + `FFmpegDemuxDecodeSession.swift`)**：
  - 修复 `MP4HEV1StreamPatcher.parseTopBoxHeaderResult` 对 MKV EBML 文件头（`1A 45 DF A3 ...`）误返回 `nil` 导致永久等待并吞掉全流字节的问题，识别非 MP4 头立即永久切换 `.passthrough`；
  - `ProxyRoute` 新增 `enableMP4HEV1Patch`，FFmpeg 内核流显式传 `false` 彻底零扫描直通，并优化 `probesize`/`analyzeduration` 为 `2MB/2s`、`rw_timeout=10s` 加快大体积 MKV 首帧起播。
- **超分显存带宽治理与控件显隐零卡顿 (`VideoEnhancementOptions.swift` + `MetalVideoEnhancer.swift` + `LiquidGlassPlayerView.swift`)**：
  - 新增 `VideoEnhancementPlanner.drawableCappedUpscaleBudget` 按物理 `drawable` 尺寸封顶（iPhone 上 1080p 超分精控至 `2560×1440`，外接 4K 屏仍保留 `3840×2160`）；
  - 新增 `MetalVideoEnhancer.recommendedMaxInFlightDrawables` 与 `markHUDTransitioning()`，将超分/HUD 动画期间在途帧限为 1~2 帧，为系统 Liquid Glass `.glassEffect` 合成留出 `CAMetalLayer` Drawable 余量防 `nextDrawable()` 阻塞主线程；
  - 将 `playerHUDOverlay` 改为常驻视图 + `.opacity`/`.allowsHitTesting` 轻量显隐，消除每次开关控件重建十余个毛玻璃视图树的开销。
- **双时钟消抖 (`SampleBufferDisplayContainerView.swift` + `VTOpticalFlowEngine.swift`)**：
  - `UIUpdateLink` 激活期间自动挂起 `CADisplayLink` 仅保留单主时钟驱动，且在 Metal 叠加层激活时跳过每帧冗余 `pulseProMotionCommit` 事务提交，稳定 `48fps`/`120fps` 刷新步进（保持无发热自动降档）。

## [v0.1.0-beta.38] - 2026-12-02

### 夸克原画直链直通 FFmpegKit、去除发热/稳帧自动降档、4K 强效超分与 PGS/多格式字幕全家桶
- **夸克原画直链默认直通 (`MediaSourceClients.swift` + `PlaybackBackendProtocol.swift` + `VTOpticalFlowEngine.swift` + `PlayerDiagnosticAndSettingsSheets.swift`)**：
  - `.mkv/.webm/.avi/.flv/.ts/.rmvb` 不再强切高压缩“夸克 4K/1080P 转码 MP4”，默认直连 `原画直链` 并直起 `FFmpegKit` 硬解与多音轨/原盘字幕，保留“夸克 4K/1080P”在切换栏，并在画质与增强设置新增一键「切换至 FFmpeg 内核重播」。
- **全面移除发热自动降档与擅自稳帧降 FPS (`OpticalFlowPlanningAndBudget.swift` + `VTOpticalFlowEngine.swift` + `RemoteStreamOpticalFlowWorker.swift`)**：
  - 彻底移除开机/运行中温控与低电量自动限档、过热降分辨率及 `120fps` 自动稳帧跌回 `60fps`/`2×`，用户所选档位全权保持、卡顿时自行切换。
- **4K MetalFX + Anime4K 满血画质强化 (`VideoEnhancementOptions.swift` + `MetalVideoEnhancer.swift` + `Anime4KSuperRes.metal` + `MetalVideoEnhancer+Anime4K.swift` + `SampleBufferDisplayContainerView.swift`)**：
  - 取消 `.fair/.serious/.critical` 对 MetalFX 与 Anime4K 的限缩；MetalFX 上限放开至 `3840×2160`（120fps `2560×1440`），`Anime4K` 在 `<=65fps` 全程满血 3-Pass `ThinLines` 细线重建（增强收细与描边压实）且支持 `MetalFX` 4K 画布放大。
- **全格式与蓝光 PGS 字幕彻底修补 (`SubtitleExtraFormatParsers.swift` + `SubtitleModels.swift` + `SubtitleManager.swift` + `FFmpegDemuxDecodeSession+MediaDecode.swift` + `PlayerLibraryAndSubtitleSheets.swift` + `Info.plist`)**：
  - 剔除 ASS `\\p1` 矢量绘图代码防止几何坐标乱码；改用活跃队列消除 MKV 双语/多行覆盖闪烁并修复 `-16` 回溯漏字；
  - 支持 FFmpegKit 蓝光 PGS / VobSub / DVB 图形字幕 (`SUBTITLE_BITMAP`) RGBA 解码与同比例画布叠加；
  - 扩充至 16 种字幕格式（`srt/ass/ssa/vtt/sub/idx/sup/smi/sami/lrc/txt/sbv/ttml/dfxp/xml/mpl`）并支持同目录带语言后缀智能扫盘匹配。

## [v0.1.0-beta.37] - 2026-12-02

### 二期 B 混合解封装/解码底座：`kingslay/FFmpegKit 9.0.2` 受控集成与 MKV / 多音轨 / 内封字幕全贯通
- **受控 SPM 依赖与双核路由器 (`project.yml` + `build-ios.yml` + `PlaybackBackendProtocol.swift`)**：
  - 按受控外部内核规范接入 `kingslay/FFmpegKit 9.0.2`（`Libavformat` / `Libavcodec` / `Libavutil` / `Libswresample` / `Libswscale`），MP4/MOV/HLS 继续直走零开销原生 `AVFoundation`，MKV/WebM/AVI/FLV/TS 等非原生容器自动路由或热切换至 `FFmpegKit` 混合核。
- **VideoToolbox 优先硬解 + 多音轨 + 音画时钟 (`FFmpegDemuxDecodeSession.swift` + `OpticalFlowPlayerController+FFmpegBackend.swift`)**：
  - 实现 `AV_HWDEVICE_TYPE_VIDEOTOOLBOX` 零拷贝硬件视频解码（辅以 `sws_scale` 软解回退）、HDR/BT.2020/PQ/HLG 色彩元信息透传、`swr_alloc_set_opts2` 重采样至 `AVAudioEngine` + `AVAudioUnitTimePitch` 变速输出与漂移修正时钟，像素帧直连既有 ANE 光流补帧与 Metal Anime4K / MetalFX / EDR 渲染管线；
  - 支持多音轨热切换、精确 Seek、暂停/倍率控制、在播在线热开关补帧与原生流失败零感知自动升级至 FFmpeg 内核（`upgradeCurrentStreamToFFmpeg`）。
- **FFmpeg 内封字幕实时解码 (`SubtitleManager.swift` + `PlayerCoordinator.swift`)**：
  - 自动发现 MKV/AVI/TS 内封 ASS / SSA / SRT / WebVTT 字幕流，支持在字幕面板实时切换并同步显示。

## [v0.1.0-beta.36] - 2026-12-02

### 纯 Metal 多 Pass Anime4K 超分引擎与 Infuse 级 5 项零依赖播放器标配
- **纯 Metal 多 Pass Anime4K 超分 + 异构协同 (`Anime4KSuperRes.metal` + `MetalVideoEnhancer+Anime4K.swift` + `VideoEnhancementOptions.swift`)**：
  - 实现 3 个半精度 Compute Kernel（`anime4KClampAndLumaGrad` 振铃钳制与 Sobel 梯度、`anime4KThinLines` 梯度细线收敛、`anime4KRefineAndDarken` 切线方向反锯齿与描边压实），完整兼容 SDR、EDR 与分屏对比；
  - 按 `recommendedAnime4KTier` 与补帧/热状态异构分档：原画跑满血 3-Pass `Anime4K-Full`，`2×`/`60fps` 跑 2-Pass `Anime4K-Fast` 与 ANE 补帧持续共存，`120fps`/温热自动切换 `Anime4K-Lite` 稳帧；真人写实片源继续走 `VTSR` / `MetalFX` 与去糊抗振铃路径，互不误伤。
- **后台音频与锁屏/耳机线控 (`Info.plist` + `NowPlayingRemoteControlManager.swift` + `PlayerCoordinator+SystemIntegration.swift`)**：
  - 声明 `UIBackgroundModes: audio` 并接入 `MPNowPlayingInfoCenter` 与 `MPRemoteCommandCenter`（支持播放/暂停、进度拖动、快进/快退 15s、剧集上/下一集）。
- **外部 URL Scheme 拉起与字幕文件关联 (`Info.plist` + `PlayerCoordinator+SystemIntegration.swift` + `GlassMPVApp.swift`)**：
  - 注册 `glassmpv://play?url=...&title=...&seek=...` 与 `.srt/.ass/.ssa` UTI，支持从外部 App 一键直链起播或向在播视频热挂载外挂字幕。
- **字幕多字符编码 + 零依赖繁转简 (`SubtitleEncodingAndConversion.swift` + `SubtitleModels.swift` + `SubtitleManager.swift` + `PlayerLibraryAndSubtitleSheets.swift`)**：
  - 支持自动嗅探及手动切换 UTF-8 / GB18030 / Big5 / Shift-JIS / EUC-KR / UTF-16 / Latin-1 并即时重解析缓存字幕，新增系统 `Hant-Hans` 繁转简开关。
- **局域网 Bonjour NAS 自动发现 (`LocalNetworkDiscoveryService.swift` + `LocalNetworkDiscoveryStripView.swift` + `CloudMediaLibraryView.swift`)**：
  - 基于系统 `NWBrowser` 扫描 `_webdav._tcp` 与 `_http._tcp` 服务，在添加 WebDAV / Emby 页面一键填入局域网服务地址。

## [v0.1.0-beta.35] - 2026-12-02

### 修复 Seek 后有声定格、打通云端 `spatial2x` 与补齐高刷/MKV 诊断护栏
- **修复 Seek / 缓冲恢复后 `lookahead` 永不回退导致 13~25 秒“有声定格” (`RemoteStreamOpticalFlowWorker.swift` + `OpticalFlowPlayerController+RemoteStream.swift` + `VTOpticalFlowEngine.swift`)**：
  - `RemoteOpticalFlowBudgetPlanner.shouldFallbackFromLookaheadToCurrentTime` 在重置首帧未吐出或连续 8 tick 未命中前瞻缓冲时，自动回退拉取当前 `queryTime` 视频帧，消除首帧播过后兜底永久失活的锁死问题。
- **真正打通云端流 `spatial2x` 2× 空间超分 (`RemoteStreamOpticalFlowWorker.swift` + `RemoteStreamOpticalFlowWorker+Sessions.swift` + `OpticalFlowPlayerController+RemoteStream.swift` + `PlayerCoordinator.swift`)**：
  - `buildRemoteCandidatePlan` 支持在 `2×` 非 4K 条件下前置 `spatial2x: true` 候选；会话激活走 `VTLowLatencyFrameInterpolationConfiguration(spatialScaleFactor: 2)` 与 2× 目标池并并行 2× 缩放原帧，硬件不支持时通过 `onSpatial2xChange` 回写 UI 状态，消除 `spatial2x=ON` 假生效；热切补帧时同步透传 `vtSpatial2x`。
- **补齐高刷 DisplayLink 遥测与 MKV 切流提示修正 (`OpticalFlowPlayerController+RemoteStream.swift` + `LocalHTTPStreamProxy.swift` + `PlayerCoordinator.swift`)**：
  - `[remote][sync]` 新增 `tickHz` 与 `tickMs` 实测数据定位 `120fps` 掉 VSync 瓶颈；
  - 非原生容器提示改称「当前视频流」，并在文件名已明确为 `.mkv`/`.webm`/`.avi` 等时跳过对 `quark-original` 的无效回退探测。

## [v0.1.0-beta.34] - 2026-12-02

### 聚焦 2× / 60fps / 120fps 三档定向抗发热降频与防连环降级
- **精简并聚焦三档核心档位 (`OpticalFlowOptions.swift` + 全链路)**：
  - 将目标档位精简为 `2×`、`60fps`、`120fps`，移除中间过渡档 `96fps`，集中算力与温控阈值调优。
- **分档 GPU 温控减负 (`MetalVideoEnhancer.swift` + `VideoEnhancementOptions.swift` + `VTOpticalFlowEngine.swift` + `PlayerCoordinator.swift`)**：
  - `min(inputWidth, inputHeight) >= 1000`（如 `2× 1080p` / `60fps+VTSR`）在原画模式不强叠 MetalFX 多 Pass；`120fps` 与 `.fair` 温热态自动切换轻量纯 CAS（关闭双尺度 `deblurStrength`）；
  - `.fair` 温热态下对 `120fps` 停用 `MetalFX HDR` 多 Pass 并立即释放冗余中间纹理，同时仅在 `nominal` 温度 + `120fps` 挂载 `.latencyCritical`，系统热状态变更实时同步活跃标记，彻底消除 GPU 降频导致的 `busy` 丢帧。
- **温热态门控 `VTSR` & 全降级路径清积压防连坐 (`RemoteStreamOpticalFlowWorker.swift`)**：
  - `shouldEnableANEVTSuperResolution` 门控仅在 `.nominal` 常温下开启 `VTSR 1080p`，温热态切 `60fps` 无缝卸载 `VTSR` 稳跑 `720p`；
  - 新增 `clearPendingInputsForTransition()`，在 VTSR 回退与 `downgradeTargetFPS` 时清空积压帧、归零跳过计数并重置 `warmupPairsRemaining = 6`，阻止上档位积压连坐导致 `60fps` 误跌 `2×`。

## [v0.1.0-beta.33] - 2026-12-02

### 120fps 单帧温和泄压稳帧、保住 60fps+VTSR 1080p 与诊断/续播体验打磨
- **消除 `120fps` `avDelta` 雪崩滞后与成批丢帧 (`OpticalFlowSchedulingAndPacing.swift` + `OpticalFlowPlayerController+RemoteStream.swift` + `MetalVideoEnhancer.swift` + `VideoEnhancementOptions.swift`)**：
  - 将 `120fps` MetalFX HDR 重建目标从 `2240×1260` 收敛至 `1920×1080`（保持 48/60/96fps 不变），降低 8.33ms 帧周期内的 GPU 带宽占比；
  - `OpticalFlowFramePacer.dequeueNextFrame` 新增 `gentleCatchupLagSeconds`（96/120fps 设为 `45ms`）并将硬超时从 `160ms` 收紧至 `115ms`，在滞后初露苗头时每拍温和跳过至多 1 帧中间帧，避免滞后滚雪球到 `-200ms` 成批丢帧。
- **保护健康运行的 `60fps + VTSR 1080p` (`RemoteStreamOpticalFlowWorker.swift`)**：
  - 新增 `effectiveBudgetGuardSourceIntervalMs` 为 VTSR 档位提供 `+6%` 滑窗容差，防止 `39.3ms < 41.7ms`（稳跑 `60.0fps` 0 丢帧）在 3.3 秒后被 `budgetGuard` 误判关闭。
- **去重日志、对齐停播快照与消除历史续播误重置 (`VTOpticalFlowEngine.swift` + `PlaybackTelemetry.swift` + `PlayerCoordinator.swift` + `OpticalFlowPlayerController+RemoteStream.swift`)**：
  - 仅在片源加载/停播时重置 `didInspectFirstDecodedColor`，消除切档/Seek 刷屏 `[ane][color]`；
  - `SessionDiagnosticSummary` 缓存 `opticalStatusSummary`，退回主页导出日志时 `Self Check` 第 3 行与顶部缓存完全一致；
  - 历史续播（`startAt > 0.25s`）前置 `beginSeek` 抑制 `t=0.0s` 首帧误呈现与二次重置；远程切档前先释放旧 MetalFX 与 ANE 会话帧池，削减跨档峰值内存。

## [v0.1.0-beta.32] - 2026-12-02

### 对齐补帧与原画直通 HDR10 色彩亮度，清零 120fps 队列溢出、跨 Seek 异常与假缓冲卡顿
- **接入 Apple 原生系统级 `CAEDRMetadata` HDR10/HLG 影调映射与色域解耦 (`SampleBufferDisplayContainerView.swift` + `VideoEnhancer.metal` + `MetalVideoEnhancer.swift` + `VTOpticalFlowEngine.swift`)**：
  - 为 `.rgba16Float` `CAMetalLayer` 动态挂载 `CAEDRMetadata.hdr10(displayInfo:contentInfo:opticalOutputScale: 100.0)` 与 `CAEDRMetadata.hlg`，配合着色器 `outputEDR == 2u` 线性 `100 nits = 1.0` 通道（取消前置/后置 `edrSoftKneeF` 暗部压暗），让补帧路径与 `AVSampleBufferDisplayLayer` 原画直通走同一套 iOS 硬件 HDR10 影调映射；
  - 分离 `colorPrimariesCode` 与 `colorMatrixCode` 避免 `Matrix=709 + Primaries=2020` 转码流被二次压缩色域，并将 720p 感知域锐化的暗部保护与下限（`0.86x`）调优，同时补齐 `VTFrameProcessor` 分配前及 `VTPixelTransferSession` 缩放前 `CVBufferPropagateAttachments` 传播与首帧真实位深识别。
- **清零 `120fps` 队列 `qfull` 丢帧、跨 Seek 异常、暂停热切未刷新与假 `bufStalls` (`OpticalFlowPlayerController+RemoteStream.swift` + `RemoteStreamOpticalFlowWorker.swift` + `OpticalFlowSchedulingAndPacing.swift` + `VTOpticalFlowEngine.swift` + `PlayerCoordinator.swift`)**：
  - `handleRemoteDisplayTick` 改用单调前瞻取帧并引入 `shouldThrottleLookaheadPull` 背压与 4 参数 `recommendedRemoteANEQueueCap`，仅在真正提交新源帧时更新 `remoteDecodeLeadSeconds`；
  - `OpticalFlowFramePacer` 立即丢弃跨 Seek 陈旧残帧，`RemoteClockContinuityGuard` 在 `isSeekPending` 解锁时过滤过期 `pre-seek` 样本；
  - 支持暂停态在线热开关补帧即时刷新当前帧、恢复播放预清理 `sampleBufferRenderer`、`350ms` 缓冲等待防抖，并在 `SessionDiagnosticSummary` 中缓存停播前着色器管线状态。

## [v0.1.0-beta.31] - 2026-12-02

### 稳住 60fps VTSR 1080p、修复 120fps 队列溢出丢帧与解码前瞻音画同步
- **稳住 `60fps` VTSR 1080p 补帧 (`RemoteStreamOpticalFlowWorker.swift`)**：
  - 将 `OpticalFlowBudgetGuard` 阈值从 `0.92` 上调至 `0.97`（消除 38.1ms / 41.7ms = 91.4% 误降档），VTSR 连续超预算判定放宽至 `>100%` 连续 6 对；
  - `canDowngradeResolution` 优先将退回 720p（关闭 VTSR）视为降分辨率，保住 `60fps` 不再直接跌回 `2×`，并支持切档/重配时复位重试 VTSR；同时用 `async let` 并行执行 4K→1080p 原帧缩放与 ANE 推理，新增 `[remote][stage]` 240 对分阶段耗时日志。
- **修复 `120fps` 队列静默溢出丢帧 (`RemoteStreamOpticalFlowWorker.swift` + `OpticalFlowPlayerController+RemoteStream.swift` + `VTOpticalFlowEngine.swift` + `PlayerCoordinator.swift`)**：
  - 新增 `recommendedRemoteANEQueueCap(targetFPS:maxQueued:pacerLagSeconds:)`，按实际 lag 与批大小动态扩容队列上限（封顶 40 帧），消除 18 帧封顶导致的 105–116fps 静默掉帧；新增 `dropQueueOverflowCount` (`qfull`) 显式统计队列溢出。
- **解码前瞻音画同步 (`OpticalFlowPlayerController+RemoteStream.swift` + `RemoteStreamOpticalFlowWorker.swift`)**：
  - 开启 `isDecodeLookaheadEnabled`，按 `recommendedDecodeLookaheadSeconds` 提前向 `AVPlayerItemVideoOutput` 取帧并折减 `effectivePacerLagSeconds`（底线 35ms），消除 125–184ms 音画滞后；每 15s 输出 `[remote][sync]` 前瞻命中与 lag 遥测。

## [v0.1.0-beta.30] - 2026-12-02

### 修复全档位 HDR 补帧越开越暗 & 60fps 接入 Apple 原生 VTSR 1080p AI 超分
- **四大 HDR 补帧变暗根因修复 (`SampleBufferDisplayContainerView.swift` + `VideoEnhancer.metal` + `MetalVideoEnhancer.swift` + `RemoteStreamOpticalFlowWorker.swift`)**：
  - `resolveTargetEDRHeadroom` 解除系统 `currentEDRHeadroom=1.20x` 按需反馈死锁，主动申请 `min(potential, 4.0)x` HDR 峰值窗口；
  - HDR10 PQ 参考白从 `/ 203.0f` 优化为 `/ 125.0f` 对齐原生电影亮度，同时消除 `yuvToLinearEDRClean` 前置 `edrSoftKneeF` 造成的 `60/120fps MetalFX HDR` 双次高光压扁；
  - 将 `opticalFlowDownsampleRestoreParameters` 默认 `clarityStrength` 归零不再压暗电影暗部/中灰，并前置 `CVBufferPropagateAttachments` 确保缩放不误转 SDR。
- **消除 `60fps` 切档 2 秒卡顿 (`RemoteStreamOpticalFlowWorker.swift`)**：
  - 24fps→60fps 恢复直接稳落 `1280×720 [×4]`，彻底消除 `1440×810` 超预算触发的 82 次丢帧与 2 秒降档卡顿。
- **为 `60fps` 接入 Apple 原生 AI 视频超分 `VTSR (720p→1080p)` + Check #8 联合探针 (`RemoteStreamOpticalFlowWorker.swift` + `RealDeviceDiagnosticSuite.swift`)**：
  - 在 24fps→60fps 降采样 ANE 会话中自动挂载 `VTLowLatencySuperResolutionScaler (1.5×)` 将 2 张 720p 中间帧重建为 `1920×1080`，原帧同步从 4K 缩至 `1920×1080`；若联合耗时连续 4 对超过 94% 预算，自动无缝退回 `720p + MetalFX HDR` 不掉帧；Check #8 新增 `ANE60+VTSR2x` 真机端到端耗时探针。

## [v0.1.0-beta.29] - 2026-12-02

### 下线高耗 4K 盲注入止血发热 & 全面拉满 60fps 清晰度与丝滑度
- **彻底解决 `beta.28` 发热与带宽拥堵 (`VideoEnhancer.metal` + `MetalVideoEnhancer.swift` + `RemoteStreamOpticalFlowWorker.swift`)**：
  - 下线每帧绑定 4K `prevRaw/currRaw` 引发的 27-tap 缓存击穿（104ms GPU、531MB 内存与 45s 后拖崩 ANE）；
  - 将 `compareMode == 4u` 精简为 **超轻 5-tap 感知域去模糊 + AMD FSR1 RCAS 抗振铃自适应锐化**（保留感知亮度映射、零黑位抬升与真 EDR 峰值保护，把 GPU 压回 ~4ms 低功耗区间）。
- **「60 fps 高清丝滑」专项拉满 (`RemoteStreamOpticalFlowWorker.swift` + `MetalVideoEnhancer.swift` + `OpticalFlowOptions.swift`)**：
  - 24fps→60fps 起步分辨率提清至 **`1440×810`**（+26.6% 像素，并保留 `1280×720` 自动稳帧兜底）；
  - 为 `<=1520px`（`1440×810`）新增专属纹理恢复参数（`cas=0.64 / deblur=0.48 / clarity=0.15`），正常温度 `60fps` `MetalFX HDR` 目标上限放开至 **`2560×1440`** 跑满物理屏；
  - `recommendedPacerLagSeconds` 为 `60fps` 增厚防抖缓冲水池，消除输出帧率在 `59↔63fps` 间的微抖动；UI 菜单同步明确标注 `高清丝滑推荐`（60fps）与 `720p 极速高刷`（120fps）。
- **Check #8 / Check #9 升级 (`RealDeviceDiagnosticSuite.swift` + `OpticalFlowAlgorithmTests.swift`)**：
  - Check #8 新增 60fps ANE (`720p` / `810p` / `900p`) 实测耗时探针 (`benchmarkLowLatency60fps`)；
  - Check #9 (`hdr-rcas-60fps-fullres`) 实测真机全尺寸 `1440×810 → 2098×1180` 10-bit PQ BT.2020 感知域 HDR RCAS 梯度增益与真实 GPU 帧耗（`<15ms`）。

## [v0.1.0-beta.28] - 2026-12-02

### 120fps 感知域 HDR RCAS + 无光流静区 4K 原生高频纹理注入
- **修复 `120fps` MetalFX HDR 线性域柔焦缺陷 (`VideoEnhancer.metal` + `MetalVideoEnhancer.swift`)**：
  - 将 `compareMode == 4u` 由原先仅 0.55× 强度的线性域轻量 CAS 升级为 `restoreHDRLinearPerceptualF`（快速可逆平方根感知亮度映射 -> 1.65× 广域 + 1.0× 精细双尺度去模糊 -> AMD FSR1 RCAS 抗振铃自适应锐化 -> 轻量清晰度与暗部平滑保护），并为 `<=1360px`（720p）高刷 ANE 输入单独强化恢复参数（`cas=0.72 / deblur=0.62`）。
- **无光流 4K 静区高频细节注入 (`displayEnhanceBGRAWithDetailFragment` + `RemoteStreamOpticalFlowWorker.swift` + `VTOpticalFlowEngine.swift`)**：
  - 为 `720p/1080p` 降采样 ANE 高刷输出自动挂载已解码的原片 4K `prevRaw` / `currRaw` Y 平面纹理参考，在 GPU 渲染 Pass 用 5-tap 最大差置信度 `wStatic` 识别静止/微动背景（`wStatic → 1`）并提取原生 4K 高频残差注入画质；高速运动区域 `wStatic → 0` 自动归零，全程不使用光流位移，实现静止纹理准 4K 清晰度与运动区绝对零撕裂、零重影。
- **第 9 项真机/模拟器 GPU 闭环自测 (`RealDeviceDiagnosticSuite.swift` + `OpticalFlowAlgorithmTests.swift`)**：
  - 新增 `runHDRRCASAnd4KDetailInjectionCheck()`（`hdr-rcas-4k-detail`），确定性验证 10-bit PQ BT.2020 下静止细条纹梯度恢复（>1.45×）与高速运动物体边缘零重影（`ghostDelta < 0.03`）。

## [v0.1.0-beta.27] - 2026-12-02

### 下线撕裂 4K GPU 选项 & 新增 Apple 原生 ANE 神经超分真机基准探针
- **下线撕裂 4K GPU UI 并自动迁移 (`PlayerUnifiedSettingsSheet.swift` + `PlayerDiagnosticAndSettingsSheets.swift` + `LiquidGlassPlayerView.swift`)**：
  - 依据真机日志 `GlassMPV-Log-20261202-102626.txt`（矢量前后向不一致达 `86.1%`），从播放设置面板移除 `4K GPU` 切换入口，并在进入播放器时将旧 `.gpu4KNative` 偏好自动迁回零撕裂 `ANE 神经`。
- **第 8 项真机神经超分与时空联合基准探针 (`RealDeviceDiagnosticSuite.swift`)**：
  - 新增 `runANENeuralSuperResolutionBenchmark()`：实测本机对 Apple 原生 ML 视频超分 `VTLowLatencySuperResolutionScalerConfiguration`（`720p` / `1080p`）、时空联合 2× 超分插帧 `VTLowLatencyFrameInterpolationConfiguration(spatialScaleFactor: 2)`（`540p` / `720p` / `1080p`）及 `MetalFX HDR`（`720p→1260p`）的支持状态与真实单帧/每对毫秒耗时。

## [v0.1.0-beta.26] - 2026-12-02

### 高刷 MetalFX HDR 清晰度修复、120fps 队列滞后收敛、热关补帧内存释放与多档位清晰度标识
- **解除高刷与手动「低清超分」画质负优化 (`VideoEnhancementOptions.swift` + `MetalVideoEnhancer.swift` + `VTOpticalFlowEngine.swift`)**：
  - 解除 `outputFPS > 65.0` 对 `effectiveUpscaleBudget` 与 `recommendedAutoMetalFXDimensions` 的强阻断及 `allowMetalCapRaise` 误落回 `1600px` 画布的问题：正常温度全档位（含 60/96/120fps）均可利用硬件 `MTLFXSpatialScaler(.hdr)` 将 ANE 神经帧重建至贴合手机物理屏的 **`2240×1260`**，温热态保底 `1920×1080`；同时提高线性 CAS / 纹理恢复强度并让所有画质预设兼容降采样光流的 MetalFX 放大。
- **120fps 队列收敛与热关补帧内存确定性释放 (`RemoteStreamOpticalFlowWorker.swift` + `OpticalFlowPlayerController+RemoteStream.swift`)**：
  - 新增 `recommendedRemoteANEQueueCap`（`48/60/96/120fps` 分别封顶 `12/12/15/18` 帧），压低音画滞后与晚帧误丢；热关闭补帧时通过 `shutdown()` 与 `releaseScalerResources()` 同步清理 ANE 会话、缓冲池与 MetalFX 显存，并以 `remoteInterpolationActiveFlag` 阻止迟到批次污染直通状态。
- **不可播原链清晰度标注与档位排序 (`PlayerCoordinator.swift` + `LiquidGlassPlayerView.swift` + `PlayerUnifiedSettingsSheet.swift`)**：
  - 自动拦截不可播 `原画直链` 时记录可读原因（如 `MKV 不支持`），将 `夸克 4K / 2K / 1080P+ / 1080P / 720P / 流畅` 全档位前置保持自由切换，原链带警示标识沉底保留重试入口。
- **本地代理后台端口自愈与防回退循环 (`LocalHTTPStreamProxy.swift` + `PlayerCoordinator.swift`)**：
  - 新增 `isLoopbackPortAccepting` TCP 回环探活与 `restartListener()`/`refreshListenerIfNeeded()`：当从微信等后台切回前台且旧 `127.0.0.1` 监听端口被系统回收时，自动重建代理端口并原地重试当前画质，彻底消除 `-1004` 全档位无法播放及 `isAutoFallback` 重清黑名单引起的循环切流。

## [v0.1.0-beta.25] - 2026-12-02

### 代理缓存扩容、全链路缓冲网速显示、HDR/120fps 修复与电影感人性化播放界面升级
- **代理缓存扩容与实时下载速率监控 (`ProxyUpstreamRelays.swift` + `LocalHTTPStreamProxy.swift`)**：
  - 将 `ProxyRouteChunkCache` 缓存窗口由 10MB 提升至 **32MB**（32×1MB 分块，预取前瞻 6 块），解决 `AVPlayer` 多路 Range 请求引发的 LRU 频繁淘汰与重复下载放大；新增 `NetworkSpeedFormatter` 与 `ProxySessionMux` 2.0s 环形带宽采样表。
- **全链路缓冲与加载网速提示 (`OpticalFlowPlayerController+RemoteStream.swift` + `PlaybackTelemetry.swift`)**：
  - 实时发布 `isRemoteBuffering`、`bufferedDurationSeconds` 与 `networkBytesPerSecond`，片源加载中与播中网络波动缓冲自动显示实时下载速率（如 `正在缓冲 · 6.4 MB/s`）。
- **HDR10 手动「低清超分」、真实渲染耗时、120fps 队列调优与 Self Check 一致性 (`MetalVideoEnhancer.swift` + `VTOpticalFlowEngine.swift` + `RemoteStreamOpticalFlowWorker.swift` + `PlayerCoordinator.swift`)**：
  - 解除 HDR10 EDR 下手动空间超分阻断并切换线性 HDR CAS (`compareMode = 4`)，同步放开 MetalFX HDR 真实 GPU 耗时上报；将 `pendingInputs` 上限收紧为 4 帧且高刷（96/120fps）晚帧宽限调整为 `0.160s`；修正 `closeToHome()` 停播后 `Self Check` 首行误报预热中状态。
- **电影感人性化播放界面升级 (`CinemaPlayerComponents.swift` + `LiquidGlassPlayerView.swift`)**：
  - 以自定义 `CinemaScrubBar` 替换系统滑杆，支持缓冲轨道显示与拖动悬浮时间/偏移气泡；顶栏新增系统时钟与电量胶囊 (`PlayerSystemStatusPill`) 与分组元数据徽章；底栏新增快捷倍速切换菜单（`0.75×–2.0×`）；中央播控键改用柔和雾面玻璃质感并加入轻触觉反馈。

## [v0.1.0-beta.24] - 2026-12-01

### 影院级无框融入字幕、历史原云盘目录字幕找回 & 高刷 ANE 卡顿与双切流根治
- **高刷 ANE 补帧失效/卡顿与双切流死锁根治 (`RemoteStreamOpticalFlowWorker.swift` + `MetalVideoEnhancer.swift` + `PlayerCoordinator.swift`)**：
  - 根据实机日志 `GlassMPV-Log-20261201-210605.txt` 定位并消除 4 项卡顿根因：移除 A17 Pro `VTLowLatencyFrameInterpolation` 必败的 `2240×1260` 档与超 2×–3× 预算的 `1600×900/1440×810 [×4]`，24fps→`60/96/120fps` 稳定直落 `1280×720`；`ensureSession` 改按真实硬件会话签名 `(W×H, exp)` 复用，消除 `96fps→60fps` 切档 6.4s `q=0` 卡顿。
  - `recommendedAutoMetalFXDimensions` 在高刷（`>65fps`）非 `.nominal` 热态时自动退避为 0.5ms 轻量化 YUV→EDR 片元 CAS，避免 GPU MetalFX 与高刷 ANE 抢占统一内存带宽引发过热雪崩；同时为 `onRemoteVideoTrackUnplayable` / `onRemoteStreamFailed` 增加 `isStreamFallbackInFlight` + `streamSwitchGeneration` 单飞护栏，根治 MKV 秒探切流与 `-1005` 并发重入导致卡死 `远程·ANE准备中`。
- **影院级自然融入字幕渲染 (`SubtitleModels.swift` + `SubtitleManager.swift` + `PlayerLibraryAndSubtitleSheets.swift`)**：
  - 废除默认黑底胶囊圆角体：默认切换为无边框柔白 (`#F0F0EB`) 影院黑体，采用 8 向高斯微柔边细描边 + 双层影院环境投影 (`CinematicSubtitleBlock`)，在亮部与暗部画面中都自然融入。
  - 新增 `SubtitleTextLayout` 双语自动分层（中文主行稳重清晰、英文/拉丁次行 `0.78×` 字号 + `0.84` 不透明度轻量排版）、4 套影院风格预设（`影院柔边` / `院线柔黄` / `轻雾柔衬` / `极简净透`）、设置面板实时效果预览卡，以及 `v1 → v2` 老配置自动升级迁移。
- **历史记录原云盘目录字幕与选集列表自动恢复 (`WatchHistoryStore.swift` + `MediaSourceClients.swift` + `PlayerCoordinator.swift`)**：
  - `WatchHistoryEntry` 新增持久化 `cloudParentFolderKey`、`folderKey`、`cachedSubtitleCandidates` 与 `selectedSubtitleTrackID`。
  - 新增 `hydrateCloudFolderContextAfterResume`：无论是新播放还是老版本遗留的无目录字段历史记录，从历史续播夸克/Emby/WebDAV 时都会立即异步反查原所在文件夹（夸克 `pdir_fid` / `/1/clouddrive/file/get_path`、Emby `ParentId` / `fetchItemDetail`、WebDAV 父目录 `PROPFIND`），自动扫描挂载同目录外挂字幕并恢复上下集列表。
- **中文/双语字幕智能匹配 (`SubtitleTrackMatcher`)**：
  - 按片名词干与剧集号（`SxxExx` / `Exx` / `第x集`）防止多集目录误选错集，在单片目录及多语言候选间优先自动选中双语或简体中文字幕，同时在字幕设置界面展示原云盘目录扫描状态。

## [v0.1.0-beta.23] - 2026-12-01

### HDR10 FP16 MetalFX 硬件超分、ANE 屏幕点对点提档与原画直链 50ms 魔数探测
- **FP16 真 HDR MetalFX 空间超分与无光晕线性 CAS (`VideoEnhancer.metal` + `MetalVideoEnhancer.swift`)**：
  - 解除 EDR 下 `!isDrawableEDR` 对 `MTLFXSpatialScaler` 的封锁：新增 `yuvToLinearEDRClean`（`.rgba16Float` BT.2020 线性输出）与 `bicubicUpscaleHDR`，真机采用 `.rgba16Float` + `colorProcessingMode = .hdr`，并由 `displayEnhanceBGRAFragment (compareMode=4)` 执行线性域轻量 CAS 与 `edrSoftKneeF` 滚降。
  - 新增 `recommendedAutoMetalFXDimensions`，将 `720p/810p` ANE 输出精确超分重建至贴合手机物理分辨率（120fps `.nominal` 封顶 `2240×1260`，`.fair` 封顶 `1920×1080`）。
- **ANE 按档自适应屏幕点对点提档 (`RemoteStreamOpticalFlowWorker.swift`)**：
  - `2×`（实测 1080p 仅耗 29.5ms）新增首档 `2240×1260` 探测（`2240×1260 → 1920×1080 → 1440×810`），`60fps` 独立拆出 `1600×900 → 1440×810 → 1280×720`，`96fps` `1440×810 → 1280×720`，`120fps` 稳跑 `1280×720` 并由 GPU 硬件超分拉齐清晰度。
- **原画直链 50ms 魔数秒探与 4K 优先回退 (`LocalHTTPStreamProxy.swift` + `ProxyUpstreamRelays.swift` + `PlayerCoordinator.swift`)**：
  - 本地代理新增 `StreamContainerMagicProbe`（同时覆盖直传 `UpstreamStreamRelay` 与分块 `ParallelChunkedStreamRelay`），offset=0 首包识别 MKV/HTML/JSON/AVI/FLV 即立即终止拉流并秒切转码流；人工切试原画时自动清除陈旧临时黑名单，确保优先回退 `夸克 4K`。

## [v0.1.0-beta.22] - 2026-12-01

### 苹果 ANE 神经光流双引擎热切换、4K GPU 局部零变形护栏与四宫格帧抓拍
- **双引擎路由与实时热切换 (`InterpolationEnginePreference` + `RemoteStreamOpticalFlowWorker` + `PlayerCoordinator`)**：
  - 默认启用 **ANE 神经光流（零撕裂优先）**，4K `2×`/高刷云端流路由至 Apple `VTLowLatencyFrameInterpolation` 神经网络插帧（BT.2020/PQ 元数据透传支持真 EDR；若极端片源不支持 ANE 会话则自动回退 Metal GPU 光流）。
  - 在统一设置面板与播控设置面板开放「**ANE 神经** / **4K GPU**」分段热开关，播放中可原地无缝切换并记入 UI 审计与 `Engine Preference` 诊断摘要。
- **4K GPU 光流局部防撕裂护栏与渲染提速 (`PyramidOpticalFlow.metal` + `MetalPyramidOpticalFlow` + `VideoEnhancer.metal`)**：
  - 在 `256×144` 计算层新增 `sanitizeLocalFlowReliability`（精准识别并清零 1%–6% 局部闪光灯与高速错配撕裂矢量）及 `resolveMidpointFlowAndVisibility` 邻域跳变抑制；同时收紧全局熔断线（`outlier >= 18%` / `fbBad >= 24%`）。
  - 移除 `displayFlowWarpYUVFragment` 昂贵的 4 邻域采样循环，替换为 O(1) 原位光度崩溃直出护栏，将 4K EDR 渲染耗时从 `18.01ms` 压回 `~5ms`。
- **像素级四宫格诊断抓拍 (`FlowDiagnosticSnapshotBuilder` + `RealDeviceDiagnosticSuite`)**：
  - 运行日志中心新增「**抓拍当前帧四宫格诊断图 (.png)**」（Prev / Curr / Interpolated / 光流与残差热力图），真机硬件与着色器自测扩展至 **7 项**（新增 2.3% 局部闪光灯零外溢实测）。

## [v0.1.0-beta.21] - 2026-12-01

### 运动人物/闪光灯抗花屏重构、诊断遥测自测升级与一期B模块化拆分
- **根治「人物运动处花屏」与「闪光灯/频闪花屏」(`PyramidOpticalFlow.metal` + `VideoEnhancer.metal` + `MetalPyramidOpticalFlow`)**：
  - `patchMatchFeatureCost` 将亮度与梯度权重重平衡为 `0.50/0.50` 抗亮度跳变干扰；`estimateFlowCoarse` 为平坦/低照度 PQ 暗噪区增加 `2.4×` 位移正则防乱跳；金字塔层间新增 `medianFilterFlow3x3` 消除孤立飞点；`refineFlowLevel` 新增 5 邻域粗层空间传播消除运动轮廓半速光环。
  - `computeSceneCutStats` 升级为 8 指标核（含 `meanLumaDelta`、`signedFlashRatio`、`fbInconsistentRatio`、`maxFlowMag`），在全屏闪光灯/频闪或光流崩溃时自动触发 `.flashStrobe` / `.flowCollapse` 旁路直出清晰帧；`splatFlowToMidpoint` 拦截高速错配向量 (`fbErr > 0.035 && mag > 0.025`) 并修复可见性优先级权重；`displayFlowWarpYUVFragment` 新增光度与空间邻域一致性软阻尼，抑制局部闪光与错配重影。
- **诊断日志全链路补全与 6 项真机硬件自测 (`RealDeviceDiagnosticSuite` + `PlayerCoordinator` + `LocalHTTPStreamProxy`)**：
  - 修复云端补帧 `avDelta` 恒为 `--` 的采集缺失；升级 `[remote][flow-anom]` 记录前 20 条及每 10 条的完整 8 维诊断指标；新增 `flashBypassCount`、`flowCollapseCount`、`peakOutlierRatio`、`peakFBInconsistentRatio`、`drop(late/busy/in)` 细分及本地代理 `proxyDiagnosticSummary()`；退回首页后自检保留 `[上次会话缓存]`。
  - 新增 `RealDeviceDiagnosticSuite` 并在「运行日志中心」提供「一键运行真机 6 项硬件自测」（`default.metallib`、ProMotion/EDR、运动人物抗花屏、闪光灯熔断、10-bit PQ EDR 零 NaN、本地代理环回与沙盒读写）。
- **完成演进计划一期 B（模块拆分）与二期 A（纯原生后端路由）**：
  - 将 `VTOpticalFlowEngine.swift`、`LiquidGlassPlayerView.swift`、`LocalHTTPStreamProxy.swift` 与 `GlassMPVTests.swift` 拆分为聚焦单一职责的模块文件与 5 组独立 XCTest 套件，并扩展 `PlaybackBackendControlling`、`PlaybackBackendCapabilities` 与 `PlaybackBackendRouter`。

## [v0.1.0-beta.20] - 2026-12-01

### 预编译 Metal 着色器管线、真 EDR HDR10 10-bit 升级与后端抽象一期 (KSPlayer / Swiftfin Architecture Benchmark)
- **独立 `.metal` 预编译管线与严格 IEEE 浮点开关 (`Sources/Metal/` + `project.yml`)**：
  - 将 `MetalVideoEnhancer` 与 `MetalPyramidOpticalFlow` 中的 1,300+ 行内联 MSL 字符串抽离为独立编译单元 `Sources/Metal/VideoEnhancer.metal` 与 `Sources/Metal/PyramidOpticalFlow.metal`，经由 `MetalShaderLibrary.loadDefaultLibrary` 加载 Xcode 预编译的 `default.metallib`，并关闭 `MTL_FAST_MATH` 杜绝激进浮点重写引起的着色器 NaN 隐患。
- **全链路 BT.2020 / 10-bit (`x420`) / 真 EDR (`.rgba16Float`) 渲染管线**：
  - `VideoEnhancer.metal` 新增 ITU-R BT.2020 NCL YUV 矩阵、ST 2084 PQ (`pqToLinearNitsF`) / HLG (`hlgToLinearEDRF`) 光电传递、线性 BT.709↔BT.2020 色域转换、`edrSoftKneeF` 高光柔和滚降及 `toneMapPQToSDR709H` 精确 BT.2020→BT.709 映射。
  - `SampleBufferDisplayContainerView.configureMetalEDR` 在 HDR 屏幕动态开启 `wantsExtendedDynamicRangeContent = true` + `.rgba16Float` + `extendedLinearITUR_2020`；同步放行 10-bit P010 (`420YpCbCr10BiPlanar`) 走 `.r16Unorm`/`.rg16Unorm` 原生 GPU 光流与零拷贝直绘。
- **双引擎演进协议与 CI 提速 (`PlaybackBackendProtocol.swift` + `build-ios.yml`)**：
  - 定义 `PlaybackBackendControlling` / `PlaybackBackendKind` 并由 `OpticalFlowPlayerController` 率先遵循，为二期接入 FFmpeg/KSPlayer 内核预留零破坏切换边界；CI 增加 Homebrew 缓存并强制校验 IPA 内含 `default.metallib`。

## [v0.1.0-beta.19] - 2026-12-01

### 花屏根治、长片缓冲防抖与诊断可观测性升级 (Anti-Garble, Anti-Stall & Anomaly Telemetry)
- **消除在线 4K HDR10 GPU 补帧偶发「花屏」(`MetalVideoEnhancer`)**：
  - 加固 `toneMapPQToSDR709H` 全部三处 `pow(...)` 与 `yuvSampleToRGBH` 的 zero/fast-math 安全防护（`select(..., n > 1e-6f)` + `isfinite` 拦截），杜绝低黑电平像素在 HDR10 PQ 映射下的 NaN 荧光色块。
  - 在 `splatFlowToMidpoint` 过滤极端离群光流误差（`fbErr > 0.08 && mag > 0.12`）同时保留前景速度主导写入，并将 `splatSlots` 三缓冲扩充为 4 槽防 GPU/CPU 并发复写。
- **消除播放期「时不时缓冲」并封堵首块竞态 (`LocalHTTPStreamProxy` + `VTOpticalFlowEngine`)**：
  - 将 `AVPlayerItem.preferredForwardBufferDuration` 扩深至 `30s`，并同步放宽 `ParallelChunkedStreamRelay` 写入背压上限至 `2MB`。
  - 本地代理请求空闲超时缩至 `8s` 快速切换重连、前瞻预取路数升至 `4` 路，并在 `launchFetchTask` 启动任务前先完成 `initialSubscribers` 挂接。
- **新增「花屏异常 / 缓冲卡顿」黑匣子实测监控 (`MetalPyramidOpticalFlow` + `VTOpticalFlowEngine` + `PlaybackTelemetry`)**：
  - 在 GPU 统计核复用遍历零开销统计 `outlierFlowRatio` 与 `nonFiniteFlowCount`，并监听 `AVPlayer.timeControlStatus` 进入 `.waitingToPlayAtSpecifiedRate` 记录 `[remote][flow-anom]` / `[remote][stall]` 与采样尾标 `diag(cut=,anom=,stall=)`。

## [v0.1.0-beta.18] - 2026-12-01

### 原画光流统一、真流式代理与零掉帧重构 (Zero-Downsample 2× & Streaming Proxy)
- **根治「4K 2× 降画质 + 异常掉帧 149 帧」(`RemoteStreamOpticalFlowWorker` + `VTOpticalFlowEngine`)**：
  - 根因定位自真机日志 `GlassMPV-Log-20261129-022714.txt`：此前 `2×` 强制关闭混合 GPU 光流，导致 4K 片源退化为 `3840×2160 → 1920×1080` ANE 降采样（平均 `30.0ms` 耗时）+ `MetalFX 2560×1440` 缩放并伴随 149 帧迟到丢帧，而同片源切至 `60/96fps` GPU 原画直采平均耗时仅 `4.7–5.6ms` 且零掉帧。
  - 修复：`shouldUseHybridFlowWarp` 对 `>1920px` 片源在 `2×` 档位全线启用零降采样原生 GPU 光流，并将 `2×` 加入高刷直绘层保持列表消除原帧/插帧图层切换；同时为 `≤1920px` 片源的 2× ANE 放宽 `recommendedPacerLagSeconds` 安全裕量。
- **彻底解决大电影 `HTTP 206` 缓冲卡顿与 `-1001` 超时 (`LocalHTTPStreamProxy`)**：
  - 将 `ProxyRouteChunkCache` + `ParallelChunkedStreamRelay` 从「整块拉完再吐」升级为**真边下边传订阅模型 (`streamChunk` + `ChunkStreamSubscriber`)**（1MB/块、10s 请求空闲超时快速重试），并移除 `bytes=0-1` 探测时盲目触发的多路下载。
  - 新增反饥饿门控（首块吐出 65KB 后再开启 2 路前瞻预取）、`pruneOutOfWindowTasks` 自动剪除 Seek 遗留的窗外僵尸预取连接，并将 `AVPlayerItem.preferredForwardBufferDuration` 适度上调至 `15s`。
- **消除 Seek 后双重重置卡顿 (`RemoteClockContinuityGuard`)**：
  - 新增 1.5s `postSeekKeyframeGraceUntilPTS` 关键帧落地宽限窗口，避免音频同步到关键帧期间因 `samplePTS` 微幅前调而触发第二次整管线清空。

## [v0.1.0-beta.17] - 2026-11-29

### 算法升级与内存专项治理 (Algorithm Upgrade & Memory Fixes)
- **算法级根治高刷（60/96/120fps）「人物与运动物体边缘虚影」(`MetalVideoEnhancer`)**：
  - 根因定位：此前的 `displayFlowWarpYUVFragment` 在未知中间时刻 `t` 的第 0/1 帧坐标系直接采样 `F` / `B` 光流并做 `0.5*(fRef - bRef)` 平均，在运动轮廓处形成半速光环；同时 `hardPick = (t < 0.5 ? 0 : 1)` 会在 `t=0.2/0.4` 对后方露出区错选第 0 帧、在 `t=0.6/0.8` 对前方遮挡区错选第 1 帧，帧率越高可见残影帧占比越多（4/5 帧）。
  - 方案：在 GPU 上引入 3-Pass 轻量级 **中点时刻 Z-Order 前向泼溅 (`clearSplatBuffers` + `splatFlowToMidpoint` + `resolveMidpointFlowAndVisibility`)**，将第 0/1 帧向量按前景速度和无遮挡度从 `0/1` 投影至真实中间帧 `t` 坐标系并填充 `vis0 / vis1` 物理单向可见性；前后遮挡/露出区全相位严格锁定唯一无遮挡参考帧（不再按 `t<0.5` 反转），4K 边界再用 4 邻域 `nearest` + 静态矢量像素吸附对齐。
- **根治「切换 1440×810 画质后内存飙升至 748MB」(`VTOpticalFlowEngine` + `MetalPyramidOpticalFlow` + `MetalVideoEnhancer` + `LocalHTTPStreamProxy`)**：
  - `CVMetalTextureCacheFlush` 清洗周期由 `32/60` 加密至 `4 对光流 / 12 帧呈现`，立即释放滞留的视频解码 `IOSurface`。
  - `VTOpticalFlowEngine` 收紧远端前向缓冲 `preferredForwardBufferDuration` 至 `10s`，`stop()` 移除 `AVPlayerItemVideoOutput` 并 `replaceCurrentItem(with: nil)`，并为 `1440×810` 等非 4K 原画 GPU 光流新增 `recommendedFlowWarpMetalMaxLongSide` 按原分辨率 `1440px` 封顶绘制，避免分配 `2560×1440` 三重画布。
  - `LocalHTTPStreamProxy` 切流立即通过 `cancelActiveChunkCaches()` 终止残留 `UpstreamStreamRelay`/`ParallelChunkedStreamRelay` 连接并仅保留当前流 20MB (`10×2MB`) 缓存。
- **增强「夸克 4K」HLS 分片 `HTTP 400` 恢复与 4K 超大文件自动降级能力 (`LocalHTTPStreamProxy` + `VTOpticalFlowEngine` + `LiquidGlassPlayerView`)**：
  - 子分片遭遇 `HTTP 400/403` 时自动借助 `buildHLSSegmentRetryURL` 继承父 `.m3u8` 鉴权参数或剥离冗余 Cookie 执行 1 次无感重试；并发预取块升至 5 块 / 单块超时放宽至 20s。
  - 修复 `OpticalFlowPlayerController.load(...)` 误清空 `onRemoteStreamFailed` / `onRemoteVideoTrackUnplayable` 回调导致 `-1001` 超时后自动切换清晰度完全不触发的问题，并按版本 ID 精确去重降级。
- **修复 4K HDR10 (`SMPTE_ST_2084_PQ` + `420v`) 补帧与画质失效并消除双重 Seek 重置 (`VTOpticalFlowEngine` + `MetalVideoEnhancer`)**：
  - 新增 `canUseMetalDirectPath` 放行 8-bit 420v/420f HDR10 走 GPU 光流变形与高刷直绘，并在 Metal 着色器内对 `SMPTE_ST_2084_PQ` 执行 PQ→SDR 709 色调映射，彻底解决 `60/96/120fps` 补帧帧无渲染的问题；同时守卫 `audioPlayer.seek` 完成回调仅在 `isSeekPending` 时清理一次时钟，杜绝双重跳变清空队列。

## [v0.1.0-beta.16] - 2026-11-29

### 修复与体验优化 (Fixed & Optimized)
- **消除「快速运动镜头波动、队列积压与跟不上」(`MetalVideoEnhancer` + `MetalPyramidOpticalFlow`)**：
  - 根因定位自真机日志 `GlassMPV-Log-20261129-003610.txt`：`displayFlowWarpYUVFragment` 均值耗时 `4.79ms`（120Hz 预算仅 `8.33ms`），在高速运动画面因每像素 39 次采样与无条件梯度预扫突破 `8.33ms` 引发 `.skippedBusy`、队列胀至 `21–22` 帧、实测帧率跌至 `105–113fps`。
  - 修复：惰性化 `nearestUV` 采样、静止零位移 5-tap 直出、删除无条件 5-tap `flowGrad` 预扫、将边缘候选改为仅针对高 `bestDiff / fbErr` 遮挡边缘；同时将 `L0 (32×18)` `searchRadius` 从 `3` 拓宽至 `4`（覆盖 ±480px@4K）并强化 `evaluateSceneCut`（仅 `warpedSAD > rawSAD * 0.78` 时触发切镜），防止高速横移误触发切镜跌回 25fps。
- **彻底修复「向后拖动进度条后补帧失效跌至 25fps」(`VTOpticalFlowEngine`)**：
  - 根因：异步 `audioPlayer.seek` 落地前，下一帧 VSync 立即读取 pre-seek 陈旧 `mediaClock`（如 `2940.3s`）并永久锁死 `lastRemoteClockPTS`，导致落地 `1601.6s` 后的 120fps 批次被 `OpticalFlowFramePacer` 判定延迟上千秒而批量丢帧。
  - 修复：引入 `RemoteClockContinuityGuard` 与 `audioPlayer.seek` 完成回调代数锁，彻底阻断 pre-seek 时钟污染，并在任何向后/跨段跳变时自动重置 `remoteFrameQueue`、`RemoteDisplayCadenceGuard` 与 `RemoteStreamOpticalFlowWorker`。
- **最优化视频信息 HUD 与消除「降分辨率再升分辨率」误导标签 (`PlaybackTelemetry` + `LiquidGlassPlayerView` + `RemoteStreamOpticalFlowWorker`)**：
  - 60/96/120fps 重命名为「原生4K GPU光流 (矢量256×144)」与「原画直采」绿标（明确标注仅光流矢量场为 256×144，视频像素全程原画直采样），区分于 2× 档「降采样→MetalFX」；HUD 新增实时引擎角标（GPU/ANE/PASS）、流信息、光流/渲染耗时、队列深度、内存 MB 与缓冲停滞 FPS 自衰减（「缓冲中」）。

## [v0.1.0-beta.15] - 2026-11-29

### 修复与性能画质双突破 (Fixed & Optimized)
- **彻底解决「不补帧时掉帧至 13–16fps」(`OpticalFlowResolutionPlanner` + `VTOpticalFlowEngine`)**：
  - 根因定位自 `GlassMPV-Log-20261129-000721.txt`：关闭补帧直通时刷新率范围被设为 `(24, 60, preferred=25)` 且停用 `UIUpdateLink`，iPhone ProMotion 屏脱离触控后自动将 `25Hz` 节流至 `15Hz` 导致丢帧。
  - 修复：直通模式锁定 `60Hz` 整除轮询基准（60fps = 120Hz 精确二分频）并保持连续 `UIUpdateLink` 回调与 `samplePTS` 去重直出，彻底稳住原生 `25fps/24fps` 零掉帧。
- **15× 加速 GPU 金字塔光流消除「120fps 算力卡顿波动」(`MetalPyramidOpticalFlow`)**：
  - 将金字塔规格收敛至 `256×144` 并预计算 `RGBA16F` `(Y, Gx, Gy)` 特征金字塔（每拍纹理读取由 10 次 FP32 降至 2 次 FP16），消除 `19–28ms` GPU 阻塞对 120Hz 前台呈现的抢占与波动。
- **彻底消除 120fps「人物虚影」与「运动边缘模糊」(`MetalVideoEnhancer`)**：
  - `displayFlowWarpYUVFragment` 引入 `nearest` 离散光流梯度检测与显式静态零矢量 `(0,0)` 候选，边界区域不再使用平滑内插半速向量，并加入静态背景保护、将 `fbErr/bestDiff` 遮挡阈值收紧 4× 至像素级、超出即硬切单帧像素彻底终结半透明叠影。

## [v0.1.0-beta.14] - 2026-11-28

### 修复与架构重构 (Fixed & Re-architected)
- **彻底解决「切画质闪烁式卡顿 + 600MB 内存泄漏」(`RemoteStreamOpticalFlowWorker` + `VTOpticalFlowEngine`)**：
  - 根因定位自真机日志 `GlassMPV-Log-20261128-230804.txt`：切流至 `夸克 1080P+ (1440×810)` 时，因分辨率与候选完全一致，`prepareSourceBuffer` 绕过 `sourceNormPool` 直接将解码器私有缓冲送入 `VTFrameProcessor`，触发每秒数十次 `VTFrameProcessorErrorDomain -19740`，`catch` 又原地重建会话不进位，18 秒泄露 324 个会话（AppMem 飙升至 821MB）；同时 `handleRemoteDisplayTick` 将实时解码超前帧与延迟队列回退帧混播导致画面倒跳闪烁。
  - 修复：强制所有待送入 ANE 的远端缓冲经 `sourceNormPool` + `VTPixelTransferSession` 标准化、`1440×810` 补充 `1280×720` 安全降级候选并加入连续 2 次异常自动降级/熔断器；新增 `RemoteDisplayCadenceGuard` 强制单调 PTS 呈递，彻底根除闪烁倒跳。
- **彻底解决「60 / 96 / 120fps 原画不降分辨率且不卡顿、真光流生效」(`MetalPyramidOpticalFlowEngine` + `MetalVideoEnhancer` + `VTOpticalFlowEngine`)**：
  - 下线 iOS 26/27 真机强制 `64RGBAHalf (RGhA)` 且耗时高达 `32.5–45.9ms` 还会在静态背景随机锁错正负号的 `VTOpticalFlowConfiguration` + 14 帧误丢弃队列。
  - 全新上线 4 级纯 Metal GPU 金字塔光流引擎 (`L0→L3`, 梯度+亮度 SAD、零运动静态铆定、抛物线亚像素细化、双边保边平滑与切镜 `sceneCut` 检测)，直接对原始分辨率 YUV 纹理（`3840×2160` / `1440×810`）生成清晰中间帧、零降采样糊化、静止区域 0 模糊，并将高刷动态队列上限恢复至 24/30/36 帧消除静默抽帧。

## [v0.1.0-beta.13] - 2026-11-28

### 重大架构演进 (Major Architecture Upgrade)
- **原生 4K 120fps Flow-Warp v2（无损原分辨率 + 120fps 满血稳帧）**：
  - **运行时光流向量自校准 (`FlowVectorCalibrator`)**：首次检测到动态画面时即对 `prev / curr` 原始亮度网格与 `forwardFlow` 联合计算最小 SAD，自动锁定精确 `(signX, signY)` 与坐标单位，彻底消除此前坐标系正负号未知导致的运动重影发糊。
  - **ANE 源格式减半 + 960×540 高精度单次光流**：优先选择 `420v` / `32BGRA` 替代 64-bit `RGhA`（带宽减半）并将光流场精度升至 `960×540`，每对帧仅需 1 次 ANE 调用，彻底突破 `120fps` 算力瓶颈、不再跌档至 `96fps`。
  - **Metal 5-tap 联合光度边缘吸附 Warp + 紧凑 14 帧队列 (`MetalVideoEnhancer` + `VTOpticalFlowEngine`)**：在运动轮廓/遮挡像素从邻域挑选光度最佳向量采样原生 `3840×2160` 纹理，同步将 `remoteFrameQueue` 收紧至 `14` 帧释放 4K 硬解 Surface 池消除卡顿，并向黑匣子日志上报真实 GPU 耗时。

## [v0.1.0-beta.12] - 2026-11-28

### 修复与架构稳态升级 (Fixed & Stabilized)
- **画质与流畅度全面止损 (`RemoteStreamOpticalFlowWorker` + `OpticalFlowOptions` + `MetalVideoEnhancer`)**：
  - `RemoteOpticalFlowBudgetPlanner.shouldUseHybridFlowWarp` 新增 `allowExperimentalFlowWarp` 开关并默认关闭试验性 `FlowWarp`，彻底消除 b38 因 `RGhA` 转码 + `640×360` 原始向量直接 Warp 导致的重影发糊与 4K 解码 Surface 池卡顿。
  - 全档位淘汰 `540p`/`480p` 糊档（`2×`: `1080p→810p`、`60/96/100fps`: `810p→720p`、`120fps`: 锁定 `720p` 超限稳帧降至 `96/100fps`）；25fps 片源在 `fps96` 自动映射至 `100.0fps (4×, exp=2)`，并在 `<= 105fps` 下将 `MetalFX` 重建上限放开至 **`2560×1440`**。
- **彻底修复「切画质卡死不播」与底栏直接换源 (`LocalHTTPStreamProxy` + `MediaSourceClients` + `LiquidGlassPlayerView`)**：
  - `QuarkDriveClient` 改用 `m3u8,fmp4` 优先序并根据真实 `format` 与扩展名区分 `isHLS`；`LocalHTTPStreamProxy` 在 `UpstreamStreamRelay` 内依据响应头与首包 `#EXT` 前缀探测，即使转码流被误标为 `isHLS` 也能毫秒级无缝切换为二进制直传，并在切流时立即调用 `cancelActiveChunkCaches()` 停止旧片源 2MB 预读。
  - `LiquidGlassPlayerView` 底部播放栏直接内置「画质流切换」菜单，切换夸克画质时先后台刷新未过期直链并保留 `runtimeTimeline` 黑匣子遥测。
- **消除初播界面控件重叠 & 扩充 macOS 模拟器 E2E 自测 (`LiquidGlassPlayerView` + `GlassMPVTests`)**：
  - 引入 `PlayerOverlayLayoutPolicy`：居中加载提示与中央播控按钮严格互斥，顶部续播提示自动避让左上统计 HUD，且仅在首帧呈递后显示。
  - 在 GitHub Actions macOS iOS 26 模拟器 CI 新增 `testLocalHTTPStreamProxyHLSAndMislabeledFMP4VariantSwitch`、`testEndToEndSimulatorRemoteVariantSwitchPlayback` 与 `testPlayerOverlayNonOverlapAndTimelineRetention` 端到端测试。

## [v0.1.0-beta.11] - 2026-11-28

### 重大架构升级 (Major Upgrade)
- **全新混合 4K 原生光流变形引擎 (`RemoteStreamOpticalFlowWorker` + `MetalVideoEnhancer` + `VTOpticalFlowEngine`)**：
  - **彻底告别 60/96/120fps 降分辨率发糊与 120fps 撞墙跌 96fps**：针对 SDR 8-bit 多倍高刷流，借鉴 `MetalDuck` / `Practical-RIFE --UHD` 业界方案与 iOS 26 原生 `VTOpticalFlowConfiguration` + `VTOpticalFlowParameters` + `VTFrameProcessorOpticalFlow`，ANE 每对源码帧仅运行 **1 次**轻量级双向光流估计（`640×360` / `854×480`），耗时与目标帧率解耦，彻底避开 `VTLowLatencyFrameInterpolation` $2^x - 1$ 全像素合成在 120fps 撞 `40.0ms` 天花板的问题。
  - **真 4K 原生纹理 GPU 变形直绘 (`displayFlowWarpYUVFragment`)**：GPU 片段着色器以 1 步中点细化、前向/后向一致性权重与转场防撕裂护栏直接采样原始 `3840×2160` 前后帧 YUV 纹理即时生成中间帧，零中间 4K 像素池分配、原帧与补帧共享真 4K 锐度，并统一解锁 `2560px` 全屏 Retina 渲染。
  - **智能分层与安全回退**：`2×` 保持已实机验证无损的 `LowLatency 1080p + MetalFX 1440p`；HDR / Dolby Vision 继续安全直通或 `LowLatency`；若硬件不支持或异常自动回退 `LowLatency`。

## [v0.1.0-beta.10] - 2026-11-27

### 修复与增强 (Fixed & Improved)
- **彻底解决「开 120fps 依然模糊」(`RemoteStreamOpticalFlowWorker` + `MetalVideoEnhancer` + `VTOpticalFlowEngine`)**：
  - **淘汰 480p 糊档**：120fps 远程光流直接从 `1280×720` 起步、最低 `960×540`（`60/96fps` 升级 `1440×810 → 1280×720 → 960×540`）。
  - **解锁 2560px 图层渲染 + 原画 MetalFX 纹理还原**：`VTOpticalFlowEngine` 对降采样光流解除 `1600px` 封顶；`MetalVideoEnhancer.opticalFlowDownsampleRestoreParameters()` 与自动硬件 `MTLFXSpatialScaler`（最高 `1920×1080 / 2560×1440`）轻量还原下采样流失细节，零白边零过锐。
- **彻底修复「120fps 误降档到 60fps」与缓冲恢复跌至 2.0fps (`RemoteStreamOpticalFlowWorker` + `VTOpticalFlowEngine`)**：
  - 删除降档分支误抹除 `30` 对冷却期的 `budgetGuard.reset()`，新增 `isCatchUpOverload` 真实耗时门限（仅在 `processMs > 0.85 * sourceIntervalMs` 时算追帧过载），`pendingInputs` 扩至 `6`、冷启动预热扩至 `8` 对。
  - `handleRemoteDisplayTick` 统一 `mediaClock` 并在 `AVPlayer` 等待网络缓冲时冻结送显时钟，恢复播放时一次性清理陈旧突发帧并放宽容限至 `120ms`。
- **彻底突破 5.86GB 真 4K 周期性卡死 (`LocalHTTPStreamProxy` + `VTOpticalFlowEngine`)**：
  - 新增 `ProxyRouteChunkCache`（`2MB × 4` 路并发预读 + `32MB` 固定片头 LRU 缓存）与 `ParallelChunkedStreamRelay` Pull 式流控直传，修复 `UpstreamStreamRelay.cancelAll()` 挂起态取消锁死 `CFNetwork` 连接池的问题，并将 `preferredForwardBufferDuration` 提升至 `20s`。

## [v0.1.0-beta.9] - 2026-11-27

### 修复与增强 (Fixed & Improved)
- **彻底根治真 4K 高刷「一闪一闪发糊」(`RemoteStreamOpticalFlowWorker` + `MetalVideoEnhancer` + `VTOpticalFlowEngine`)**：
  - **消除 25Hz 锐度频闪**：`RemoteStreamOpticalFlowWorker` 在分辨率降采样区间发射原帧时对齐输出 `preparedCurr`（并与 `shouldEmitPreparedOriginalFrame` 配合），彻底消除 `540p/480p ×4 ↔ 3840×2160 ×1` 交替闪烁导致的间歇发糊；同步移除 `640×360` / `512×288` 马赛克档（`2×` 抬高至 `1080p→720p`、`60/96fps` `720p→540p`、`120fps` `540p→480p`），并新增 4 对冷启动预热豁免避免首波编译尖峰误降画质。
  - **原画降采样自动 MetalFX 重建**：`MetalVideoEnhancer.renderToLayerStatus` 在 `preset == .off` 且接收降采样光流帧（非过热状态）时，自动调用硬件 `MTLFXSpatialScaler`（零锐化滤镜、`compareMode == 2`）重建画面细节（`1600×900` / `1920×1080`）。
- **彻底解决 5.86GB 真 4K 加载卡顿与开关补帧 24~32 秒假死 (`LocalHTTPStreamProxy` + `VTOpticalFlowEngine` + `LiquidGlassPlayerView`)**：
  - **MP4 Box-Aware 零扫描直通 + NWConnection 滑动窗口背压**：`MP4HEV1StreamPatcher(startsAtFileOffsetZero:)` 解析顶层 Box 边界，对 multi-GB `mdat` 负载零扫描、零拷贝透传并准确接管尾部 `moov`，对中途 Range 探测后直接 `.passthrough`；`UpstreamStreamRelay` 接入 `4MB / 1MB` `inFlightBytes` 滑动窗口控制 `URLSessionDataTask` `suspend()/resume()` 防止堆积卡死。
  - **云端流热切换补帧 + 快速关键帧 Seek**：`OpticalFlowPlayerController.setRemoteInterpolationEnabled` 与 `LiquidGlassPlayerView.setInterpolation` 支持云端播放中零断流无缝热开关补帧（不再销毁重构 `AVPlayer`），开启 `preferredForwardBufferDuration = 10s` 并将云端 Seek 容差设为 `0.5s` 关键帧快跳。

## [v0.1.0-beta.8] - 2026-11-27

### 修复 (Fixed)
- **彻底根治夸克在线流「原画必须开增强才满 120fps」三重瓶颈 (`VTOpticalFlowEngine` + `RemoteStreamOpticalFlowWorker` + `MetalVideoEnhancer`)**：
  - **锁定 ProMotion `minimum = 120Hz`**：`OpticalFlowResolutionPlanner.recommendedDisplayFrameRateRange` 针对 96/120fps 将下限从 `80Hz` 提升为 `120Hz`（非低电量模式），防止隐去控制栏后系统滑落至 `80Hz` 丢弃 `40fps`。
  - **消除重复 4K 缩帧与真实预算计时**：`RemoteStreamOpticalFlowWorker` 为 `previousFrame` 缓存归一化后的 `preparedBuffer`（6.4MP 原帧每对少做一次 480p 缩放，`sourceNormPool` 增至 6、`pendingInputs` 上限增至 3），同时将缩放耗时计入 `BudgetGuard` 闭环。
  - **高刷原画 3×3 中性 Mitchell 直绘保活 (`compareMode == 3u`)**：针对 `>65fps` 原画关闭增强路径启用无振铃、零偏色、均值守恒的 3×3 Mitchell-Netravali 重采样直绘，维持共享 GPU/内存总线频点，避免 ANE 推理受总线降频拖累跌至 `35ms+`。

## [v0.1.0-beta.7] - 2026-11-27

### 新增与重塑 (Added & Redesigned)
- **原生 3 Tab Infuse 8 信息架构与首页收藏夹 (`InfuseHomeShellView` + `CloudDirectoryBrowserView` + `UserPreferencesStore`)**：
  - 摒弃单页模态弹窗，重构为原生底部三 Tab 架构：**首页**（「继续观看」剧照卡片墙 + 「收藏夹」钉选目录网格 + 快速打开 + 「本地离线片库」）、**片源**（`NavigationStack` 原生推入浏览夸克/Emby/WebDAV）、**设置**（追剧/手势/默认画质/离线缓存与诊断独立分组页）。
  - 支持将任意网盘/Emby/WebDAV 目录右上角标星（或长按）钉选到「首页 -> 收藏夹」，进 App 两步直接看剧。
- **极简影院 HUD 与统一 `⚙️` 四分区设置面板 (`LiquidGlassPlayerView` + `PlayerUnifiedSettingsSheet`)**：
  - 移除底栏 10 键高噪点彩色胶囊条，加入上下影院暗角渐变与克制底栏，默认隐藏顶部工程师参数角标（可在「设置」或播放面板按需开启）；右侧 `⚙️` 呼出「**视频 \| 音频 \| 字幕 \| 播放**」统一分层面板。
- **追剧微交互闭环 (`PlayerGestureOverlay` + `UserPreferencesStore` + `LiquidGlassPlayerView`)**：
  - **双指捏合缩放**：随时捏合切换「原始比例 / 充满屏幕」并带震动与胶囊反馈。
  - **默认连续播放 + Up Next 卡片**：默认关闭单集循环（可随时开启），片尾最后 15 秒右下角浮现「即将播放下一集」倒计时与立即跳转卡片。
  - **跳过片头 & 自定义快进退**：片头区间右上角/右下角智能浮现「跳过片头」胶囊，支持按文件夹记住专属片头时长，支持 10s / 15s / 30s 双击与按钮步长切换。

## [v0.1.0-beta.6] - 2026-11-27

### 修复与增强 (Fixed & Improved)
- **根治夸克原画直链 `-1001` 请求超时与无感知失败 (`LocalHTTPStreamProxy` + `MediaSourceClients`)**：
  - `LocalHTTPStreamProxy` 将逐 Range 新建 `URLSession(.ephemeral)` 重构为复用底层连接与 TLS 会话的共享持久连接池 `ProxyUpstreamSessionPool`（`timeoutIntervalForRequest = 12s`、`httpMaximumConnectionsPerHost = 6`、`httpShouldSetCookies = false`），上游建连或首包失败立即返回标准 `504 Gateway Timeout` / `502 Bad Gateway` 并向诊断黑匣子输出首包耗时与 `[proxy][error]` 状态码日志。
  - `QuarkDriveClient.resolvePlaybackStream` 修复 API 响应中 `Set-Cookie: __puus` 滚动续期未回写到下载头的问题，并拆分 `mediaHeaders(cookie:)` 剔除多余 `Origin` / `application/json` 头部。
- **主流失败自动降级与弹窗一键恢复 (`VTOpticalFlowEngine` + `LiquidGlassPlayerView`)**：
  - `OpticalFlowPlayerController` 在 `AVPlayerItem.status == .failed` 时触发 `onRemoteStreamFailed` 回调，存在备选流时自动保留续播起点无感切换至「夸克 4K / 2K / 1080P」HLS 流并弹出顶部切换提示；异常横幅同步提供「切换画质流」与「刷新直链重试」一键自救。

## [v0.1.0-beta.5] - 2026-11-27

### 新增与优化 (Added & Improved)
- **零滤镜 `CAMetalLayer` 原画 120fps 直通 (`MetalVideoEnhancer` + `VTOpticalFlowEngine`)**：
  - 针对 `192203` 实机日志定位的「关闭画质增强时 `AVSampleBufferDisplayLayer` 因 `656×480 ↔ 2960×2160` 分辨率频繁切换产生背压导致帧率跌至 ~100fps」，为 `renderToLayerStatus` 新增 `allowPassthrough` 零滤镜直绘路径（命中 Shader `compareMode == 2` 纯 YUV→RGB/BGRA 硬件直出），使高刷原画与原画对比同样全程稳定锁满 `120.0 fps`。
- **对标 Infuse 8 的完整影院手势与防误触锁 (`PlayerGestureOverlay` + `PlayerGestureFeedbackOverlay`)**：
  - 实现 5 路协调原生手势：左/右双击 ±10s 连击叠加、中间双击 / 双指轻点播放暂停、长按 2.0× 临时快进（松手自动恢复）、水平滑动非线性精准 Seek、左半屏上下滑调亮度、右半屏上下滑调系统音量，并配备独立屏幕锁与精美半透明反馈浮层。
- **全面对标 Infuse 8 首页、剧集连播与多音轨 (`LiquidGlassPlayerView` + `CloudMediaLibraryView` + `MediaSourceModels`)**：
  - **首页重塑**：极简顶栏 + 首屏 C 位 `248×140`「继续观看」卡片墙 + 2 列「我的片源」网格 + 紧凑三联快速打开 + 单行增强预设胶囊。
  - **播放体验细节**：顶栏展示影片标题与来源/分辨率/HDR 标签；居中大号盲按播控（快退/播放/快进/上集/下集）；底栏支持点击切换总时长/剩余时长、多音轨选择（`AVMediaSelectionGroup.audible`）与云盘目录剧集抽屉（`EpisodePlaylistSheet`），非循环模式下播完自动连播下一集。

## [v0.1.0-beta.4] - 2026-11-27

### 新增与修复 (Added & Fixed)
- **根治 `184353` 实机日志定位的在线视频高刷补帧失效 (`RemoteStreamOpticalFlowWorker` + `VTOpticalFlowEngine`)**：
  - **分级远程分辨率规划 (`RemoteOpticalFlowBudgetPlanner`)**：`2×` 保持 720p 起步；`60fps / 96fps` 收敛至 `540p → 480p → 360p`；`120fps` 收敛至 `480p → 360p → 288p`，并接入 `OpticalFlowBudgetGuard` 在推理超源帧间隔时自动降分辨率或降档稳帧，防止 `58~61ms` 推理打穿 `41.7ms` 帧预算。
  - **有界双帧输入队列 + 动态 Pacer 时钟滞后 + 切档扩容**：将单槽覆盖升级为 2 帧 FIFO；在 `enqueueRemoteInterpolatedFrames` 根据实测 `avgMs` 平滑调节 `remotePacerLagSeconds`（`0.095~0.195s`）并放宽 `OpticalFlowFramePacer` 宽限窗至 `75ms`，同步在在线切换档位时重算 `maxQueuedFrames`，彻底消除成批丢帧与帧率坍缩。
- **新增纯原生字幕系统 (`SubtitleModels` + `SubtitleManager` + `LiquidGlassPlayerView` + `MediaSourceClients`)**：
  - 支持 UTF-8 / UTF-16 / GB18030 自动解码与 `.srt` / `.vtt` / `.ass` / `.ssa` 完整解析、二分检索区间匹配；支持视频内嵌 `legible` 软字幕（远程 `AVPlayerItemLegibleOutput` + 本地 `AVAssetReader`）、云盘同目录字幕自动发现（夸克 / WebDAV / Emby）及外挂文件导入。
  - 播放底栏新增「字幕」面板，支持开关、轨道切换及字号/底边距/颜色/背景不透明度/时间偏移（±0.25s）实时调节。
- **新增 Infuse 风格直观观看记录 (`WatchHistoryStore` + `LiquidGlassPlayerView` + `CloudMediaLibraryView`)**：
  - 首页新增「继续观看」横向 16:9 剧照卡片墙（显示片源标签、剩余时长、进度条与上下文菜单）及「全部记录」管理面板；云盘目录行内置进度条与「续播 MM:SS / ✓ 已看完」标记。
  - 自动截取播放画面剧照、每 6 秒及暂停/切后台/退出时实时落盘 `watch_history.json`，支持点击一键断点续播或从头播放。

## [v0.1.0-beta.3] - 2026-11-27

### 变更与修复 (Changed & Fixed)
- **彻底解决 `172520` 实机日志定位的夸克云端原画有声黑屏 (`Decoder: hev1`, `pres=0`, `0×0`) (`LocalHTTPStreamProxy` + `VTOpticalFlowEngine` + `LiquidGlassPlayerView` + `MediaSourceModels`)**：
  - **流式 MP4 `hev1 → hvc1` 在线重封装 (`patchHEV1ToHVC1` + `MP4HEV1StreamPatcher`)**：基于 ISO BMFF `VisualSampleEntry` 结构约束（Box 长度、`reserved[6]`、`data_reference_index`、合理分辨率、`depth=0x0018`、`pre_defined=0xFFFF` 与 `hvcC`）在 `127.0.0.1` 代理滑动窗口内将 `hev1` 原地改写为 `hvc1`（零长度漂移、零 `mdat` 误伤），使 `AVPlayer` 可直接硬解夸克 `hev1` HEVC MP4。
  - **云端 `AVPlayerItemVideoOutput` 与黑屏看门狗自动切流**：为 `AVPlayerItemVideoOutput` 显式声明 `kCVPixelBufferPixelFormatTypeKey = 420v`、移除无 `AVPlayerLayer` 时的 `suppressesPlayerRendering`、在 `.readyToPlay` 按轨道 `naturalSize` 兜底元数据，并在 `itemTime(forHostTime:)` 无效时回退 `player.currentTime()`；新增 3.5s 无画面看门狗，自动切换至未尝试的 `夸克 4K / 1080P` HLS 流或给出精准引导；全面传递 `PlaybackMediaRequest.isHLS`。
  - **版本一致性加固 (`AppReleaseInfo` + `test_project_integrity.py`)**：将 `AppReleaseInfo.releaseTag` 同步至 `0.1.0-beta.3` 并补全 `beta.2`/`beta.3` 更新日志，门禁新增 `VERSION` 与 `AppReleaseInfo.releaseTag` 强一致断言。

## [v0.1.0-beta.2] - 2026-11-27

### 变更与修复 (Changed & Fixed)
- **彻底解决 `164451` 实机日志定位的展开控制栏掉帧 (`120fps → 81.4/46.5fps`) (`MetalVideoEnhancer` + `VTOpticalFlowEngine` + `LiquidGlassPlayerView`)**：
  - **遥测 4Hz 节流 + 布局幂等防抖**：将 `presentedFrameCount`/`droppedFrames`/`interpolatedFrameCount`/`skippedInterpolationCount`/`averageInterpolationMs`/`actualOutputFPS`/`latestAVDeltaMs`/`averageQualityEnhanceMs` 收敛至内部 `raw*` 计数器，统一按 4Hz（0.25s）节流发布 `@Published`（仅首帧、暂停、切换对比或导出采样强制全量刷新），同时将音频周期时间观察器与合成时钟同步降至 4Hz，彻底消除开启 HUD 时每帧触发 SwiftUI 重排与 120×/s 无效重绘 `metalLayer`。
  - **高刷直绘分辨率上限 + 3 缓冲背压保护 (`renderToLayerStatus`)**：96/120fps 非超分直绘将 `CAMetalLayer` 长边上限从 `2560px`（~3.0M 像素）降至 `1600px`（~1.15M 像素）降低 60% 片元与合成带宽，并通过 `MetalInFlightCounter` + `renderToLayerStatus` 在 3 帧在途忙碌时跳过冗余编码（`.skippedBusy`），杜绝主线程被 `nextDrawable()` 阻塞。
  - **去嵌套高刷轻量化 HUD**：移除底栏内部 9 处嵌套 `.glassEffect(...)` 避免双层毛玻璃模糊叠加，在 96/120fps 播放期将底部控制栏与帧率/画质弹窗切换为与左上角悬浮窗同款低开销半透明描边卡片，彻底释放 GPU 合成压力。
- **重塑单台手机可用的夸克网盘扫码/网页登录与 `__puus` 兜底 (`MediaSourceClients` + `CloudMediaLibraryView` + `Info.plist`)**：
  - **原生夸克 CAS 扫码通道 (`uop.quark.cn`)**：新增 `requestQRLoginToken`、`pollQRLoginTicket` 与 `exchangeServiceTicketForCookie` 完整原生链路，内置 CoreImage 清晰二维码生成、一键「保存二维码并打开夸克 App (`quark://`)」及后台切回自动 2s 轮询兑票，无需第二台手机即可单机完成登录，并声明 `NSPhotoLibraryAddUsageDescription` 与 `LSApplicationQueriesSchemes`。
  - **移动端网页登录与 `__puus` 自动补齐 (`bootstrapSessionCookie`)**：`QuarkWebLoginSheet` 网页标签默认启用 `.mobile` 视口并补齐 `WKUIDelegate`/`WKNavigationDelegate`（支持弹窗跳转与外链拉起 `quark://`/`weixin://`），提取或验证时自动调用根目录首访触发 `Set-Cookie: __puus` 滚动补齐与持久化，扫码/提取完成后自动触发账号校验并保存退出。

## [v0.1.0-beta.1] - 2026-11-27

### 变更与修复 (Changed & Fixed)
- **切换初始 Beta 版本体系 (`VERSION` + `project.yml` + `build-ios.yml` + `AppReleaseInfo`)**：
  - 停止使用日期版本号，统一切换为 `v0.1.0-beta.1`（`MARKETING_VERSION = 0.1.0`、`CURRENT_PROJECT_VERSION` 随 CI Run Number 自动递增），IPA 统一命名为 `GlassMPV-0.1.0-beta.1-b<N>-unsigned.ipa`。
- **零拷贝异步 FP16 `CAMetalLayer` 直绘与温控重构 (`MetalVideoEnhancer` + `VTOpticalFlowEngine`)**：
  - 针对 `160642` 实机日志反馈的画质增强极速发热（`5.55ms` 同步等待 + `+36MB` 中间拷贝），将非 HDR/杜比视界画质增强切换为 `CAMetalLayer` 异步 Fragment Shader 直绘：移除 `waitUntilCompleted()` 与冗余 `copyChroma` / 中间 `CVPixelBufferPool`，采用 16-bit `half` 硬件双线性 5 点多尺度采样；`2× (48fps)` 与 `60fps` 不再锁死 `.latencyCritical`，显著降低功耗与机身发热。
- **纯原生 `LocalHTTPStreamProxy` 根治夸克 403 与 `__puus` 续期 (`LocalHTTPStreamProxy` + `MediaSourceClients` + `CloudMediaLibraryView`)**：
  - 基于 Apple `Network.framework` (`NWListener`) 构建轻量 `127.0.0.1` HTTP Range / HLS 代理，在 302 重定向与 `.m3u8` 分片期间完整透传 `Cookie / Referer / User-Agent`，并自动捕获响应头 `Set-Cookie` 回写 `__puus` 续期至 Keychain；夸克登录 WebView 切换至 `.desktop` 桌面模式并强校验 `__puus`/`__pus`。

## [v2026.11.27] - 2026-11-27

### 变更与修复 (Changed & Fixed)
- **新增原生云端片源体系：夸克网盘 / Emby / WebDAV・Alist (`MediaSourceModels` + `MediaSourceClients` + `RemoteStreamOpticalFlowWorker` + `CloudMediaLibraryView` + `VTOpticalFlowEngine`)**：
  - **夸克网盘**：内置 `WKWebView` 网页一键登录提取 Cookie（存系统 Keychain），调用 `drive-pc.quark.cn` 浏览目录与 `file/download` + `file/v2/play`，`MP4/MOV` 优先原画直链，播放底栏支持一键切换「原画直链 / 夸克 4K / 1080P」，非原生封装自动切云端流，亦支持离线高速缓存至本地以解锁完整 `AVAssetReader` 120fps。
  - **Emby & WebDAV / Alist**：支持 LAN/HTTP（配置 `NSAppTransportSecurity`）与 HTTPS 登录、海报墙、剧集季集浏览、`原画直链 / 无损 HLS` 智能切换与 `PROPFIND` 目录解析。
  - **云端流媒体 ANE + Metal 管线**：通过 `AVPlayerItemVideoOutput` + 独立并发 `RemoteStreamOpticalFlowWorker` 接入，确保远程 HTTP/HLS 视频流同样支持实时 Metal 画质增强与 ANE 光流补帧。
- **彻底修复 `153158` 实机日志反馈的过热、超分去糊微弱与对比原画不生效 (`VideoEnhancementOptions` + `MetalVideoEnhancer` + `VTOpticalFlowEngine` + `LiquidGlassPlayerView`)**：
  - 移除高耗时 8 邻域双边 `exp()`，重构为**单遍多尺度（1px+2px 半径）邻域限幅 Luma 去糊 + 死区抑制 + 防光晕 CAS + 深色描边**；`MetalFX` 新增热功耗预算守卫（`outputFPS > 65` 或过热自动降为省电直锐，日常 60fps 封顶 1080p）。
  - 修复过热保护档位：`ThermalState.serious` 由 `60fps [×4]` 下调至 `2×(48fps)` 以快速降温并保持高清晰度；`presentFrame` 缓存最近原始帧，无论**暂停或播放中**切换预设、强度、「**分屏对比（左原画|右增强）**」或「**原画对比**」均可零延迟即时刷新屏幕。
- **新增实时 Metal + MetalFX GPU 画质增强引擎 (`VideoEnhancementOptions` + `MetalVideoEnhancer` + `VTOpticalFlowEngine` + `LiquidGlassPlayerView`)**：
  - 针对「假 4K 高压缩发糊老片」：上线纯亮度通道（Y-Plane）保边双边去噪 + 对比度自适应锐化（Luma CAS）+ 去灰微反差管线，直通 `420v/420f/x420/xf20`（零彩边光晕且完整保留 10-bit HDR10/HLG 亮度空间）。
  - 针对「480p/720p/1080p 低清视频」及「60/96/120fps 高帧率 720p 光流帧」：在 `MTLCommandBuffer` 单次提交链中串联 `YUV→BGRA 预降噪` → `MTLFXSpatialScaler` 感知重建（最高 2560×1440，模拟器自动回退双三次超分）→ `CAS` 收尾锐化。
  - 提供「原画 / 老片去糊 / 动漫强化 / 低清超分」4 档预设 + 「轻度 / 标准 / 强力」3 级强度及底栏 **`画质` 快捷弹窗 + `按住对比原画`**，杜比视界自动旁路保护原厂映射。
- **最终敲定实用帧率档位体系、按档位精准锁屏与低电量保护 (`OpticalFlowOptions` + `VTOpticalFlowEngine` + `LiquidGlassPlayerView`)**：
  - 结合 ProMotion 物理分频（`240Hz` 整除限制）与 A17 Pro ANE 指数算力阶梯，正式移除非整除微颤的 `72fps` 鸡肋档位，确立「24p→原画 / 48(2×清晰省电) / 60 / 96(4×高刷甜点) / 120 fps；30p→原画 / 60 / 120 fps；60p→原画 / 120 fps」最终矩阵。
  - `recommendedDisplayFrameRateRange` 改为按档位精准锁频：`48fps` 锁原生 `(48, 48, 48)`、`60fps` 锁原生 `(60, 60, 60)`、`96/120fps` 锁 `(80, 120, 120)`，减少中低档 50%~60% 主线程唤醒与屏幕功耗；新增 `effectivePowerThermalCap` 监听 `NSProcessInfoPowerStateDidChange`，iOS 低电量模式下自动封顶 `60fps` 并锁 60Hz，杜绝 60Hz 屏幕上限下 ANE 白烧 `120fps` 算力；`OpticalFlowFramePacer` 同步将 `earlySnapSeconds` 微调至 `0.006s` 巩固 48/60Hz 锁相。
- **彻底解决隐藏操作栏掉帧与「截图后短暂恢复又降回 24fps」问题 (`VTOpticalFlowEngine`)**：
  - `131253` 实机日志证实：一方面 `handleUpdateLinkTick()` 与 `onDisplayTick()` 在同一 RunLoop 事务内双次调用 `pulseProMotionCommit()` 导致透明度翻转互相抵消且 `(0,0,1,1)` 被 OLED 圆角裁切；另一方面 HID/HUD 隐去后系统 CLPC 降低能效配额，使 4K 串行「硬解→缩放→ANE」单对周期从 `<35ms` 滑向 `>42ms`，队列耗尽后批量到达的帧在 `onDisplayTick` 同帧丢光中间帧导致帧率悬崖坍缩。
  - 修复：① 将 `proMotionPulseLayer` 移至安全区活跃视口内（`x >= 64, y >= 12, 2×2`）并确保每 VSync 仅提交 1 次位姿+透明度变化；② 开启光流期间激活 `.latencyCritical` Activity、4K 解码期即启用 `1920×1080` 硬件缩放、通过 `OpticalFlowDecodedFramePipe` 将硬解 (VDEC) 与 ANE 推理拆分为高优先级并行生产者-消费者流水线；③ 新增 `OpticalFlowFramePacer`（55ms 容错 + 每 VSync 至多送显 1 帧）与 `-45ms / +85ms` 迟滞追赶，并在预算守卫计入全周期墙钟耗时。
- **根治隐藏控制栏后掉回 24Hz 与 `72fps` 起步分辨率过高，重构智能源适配帧率菜单 (`OpticalFlowOptions` + `VTOpticalFlowEngine` + `LiquidGlassPlayerView`)**：
  - 实机截图证实隐藏控制栏（`showHUD = false`）后 `AVSampleBufferDisplayLayer` 未产生 CoreAnimation 图层提交，导致 iPhone 15 Pro Max ProMotion 与 `CADisplayLink` 被系统降至 24Hz（`actualOutputFPS` 从 `57.9` 跌至 `23.4` 而 `droppedFrames` 暴涨）。现通过 `UIUpdateLink(requiresContinuousUpdates=true, wantsImmediatePresentation=true)` + `1×1` 微扰层保活，并在开启补帧且 120Hz 屏幕下锁定 `(80, 120, 120)` 刷新率区间，彻底消除 HUD 隐藏退化与 60Hz 拍频丢帧。
  - 修复 `buildCandidatePlan` 中 `maxInterpolatedFrames == 2`（`72fps`/`3×`）误从 `1080p` 起步问题（现与 `60/96/120fps` 一致从 `720p` 起跑），降档链 `120 -> 96 -> 60 -> 2×` 自动避开非 120Hz 整除的 `72fps`。
  - 播放底栏精简为两行 + 弹出式 **智能源适配帧率选单 (`FrameRatePresetStrip`)**：自动按片源帧率展示清晰目标帧率卡片（24p→原画/48/60/96/120 fps；30p→原画/60/120 fps；60p→原画/120 fps），支持原地无感热切换与重启保留上次完整运行黑匣子日志。
- **根治补帧档位切换失效与热切换卡顿 (`OpticalFlowOptions` + `VTOpticalFlowEngine` + `LiquidGlassPlayerView`)**：
  - `095509` 实机日志证实 `UI Switch Audit` 零条 `setOpticalFlowTargetFPS` 记录，根因为 `OpticalFlowTargetFPS`/`InterpolationMode` 的 `id: String` 导致 SwiftUI `Picker + ForEach` 隐式 Tag 失配、点选 `60/72/96/120` 全部静默丢弃。现将 `id` 改为 `Self`，全面撤除 `Picker` 并改用直点式 `FrameRatePillStrip` 胶囊按钮条（支持首页预设、控制栏直切与控制台同步联动）。
  - 新增 `updateTargetConfiguration` + `applyUserSwitchInPlace`，播放中切换 `2×/60/72/96/120` 与 `2×超分` 时原地热替换 `VTFrameProcessor` 会话，不再重建 `AVPlayer` 音轨与 `AVAssetReader`。
- **全面打通杜比视界 (Dolby Vision) 与 HDR10 / HLG 播放 (`VTOpticalFlowEngine` + `PlaybackTelemetry` + `Info.plist`)**：
  - `HEVCFormatNormalizer` 优先保留 `dvh1` / `dvcC` / `dvvC` / `dvwC` 与主控/亮度静动态元数据（`MasteringDisplayColorVolume`、`ContentLightLevelInfo`、`AmbientViewingEnvironment`），`VTDecompressionSession` 启用 `kVTDecompressionPropertyKey_PropagatePerFrameHDRDisplayMetadata`。
  - 修复 Profile 5 杜比视界（无显式 PQ Transfer）被误判为 8-bit SDR 的问题，解码输出强制 `10-bit`（`x420`）并在缺失色彩附件时回填 BT.2020/PQ；`AVSampleBufferDisplayLayer` 开启 `preferredDynamicRange = .high` 与防休眠。
- **重塑美观极简 Liquid Glass 界面并移除内置 3 秒测试 (`LiquidGlassPlayerView`)**：
  - 移除首页与诊断中心中的「内置 3 秒自测视频」入口；默认隐藏参数浮窗（点右上角分辨率/杜比视界徽章显隐），控制栏播放 4.5s 自动淡出，并新增 `HDR/EDR`、`铺满全屏 (AspectFill)` 与 `循环播放` 快捷开关。
- **彻底移除 MPV 引擎与着色器 (`project.yml` + `VTOpticalFlowEngine`)**：
  - 移除 `MPVUI`/`MPVKit`、`MPVPlayerCore.swift` 与 58 个 `.glsl` 着色器；`120fps` 与全档位优先 `LowLatency (420v)`，关闭补帧时走跨平台 `AVAssetReader + VTDecompressionSession` 原帧率硬解直通。

## [v2026.11.26] - 2026-11-26

### 修复与增强 (Fixed & Enhanced)
- **ANE 光流能效优化、降档风暴治理与 4K 开关/日志全链路升级 (`ShaderPreset` + `PlaybackTelemetry` + `DiagnosticLogExporter` + `MPVPlayerCore` + `VTOpticalFlowEngine` + `LiquidGlassPlayerView`)**：
  - 修复 `VTLowLatencyFrameInterpolationConfiguration` 帧数参数按 Apple $2^x - 1$ 指数规则传值，避免 96fps 误开 7 级流水线；补齐 `selectOptimalPixelFormat`（`xf20`/`420f`/Lossless YUV/`32-bit` 优先，将 `RGhA`/`RGfA` 置末），强制 `VTDecompressionSession` 使用原生 `420v`/`x420` 硬解 4K，FRC 多相仅支持 `RGhA` 时直接从 720p 候选起跑并收敛队列上限（`<= 30`），消除 `processDecodedFrame` 双次 `VTPixelTransferSession` 冗余拷贝，并按片源 URL 缓存 `-12906` 透传跳过重复试探。
  - 移除降档后的 `budgetGuard.reset()` 保留冷却计数并新增 `awaitingClockCatchUpAfterSwitch` 护栏消除降档风暴；暂停时挂起 `CADisplayLink` 并按目标帧率动态设置 `preferredFrameRateRange`；接入 `ProcessInfo.ThermalState` `.serious`/`.critical` 主动限档。
  - 精细化 4K 门控（保留 `2960×2160` 判定，放行 `KrigBilateral`/`Adaptive Sharpen` 非放大着色器并同步复位 `coordinator` 预设），修复 MPV ↔ ANE 切换覆盖 `.off` 与暂停态调节设置擅自起播。
  - 升级诊断系统：新增 `DeviceDiagnosticsSampler`（`task_self_trap()` 内存采样与设备型号）、`lastSessionSummary` 停播防归零、`[ui-switch]` 交互审计流、Timeline 补齐 `backend`/`q`/`avDelta`/`mem`、日志精确至 `HH:mm:ss.SSS` 并扩容环形缓冲至 500 条。
- **新增 ANE 光流核多档位目标帧率（`2× / 60 / 72 / 96 / 120fps`）、相位时间栅格重采样与算力预算守卫 (`ShaderPreset` + `VTOpticalFlowEngine` + `PlaybackTelemetry` + `LiquidGlassPlayerView`)**：
  - 新增 `OpticalFlowTargetFPS` 五档目标帧率选择器，约束仅 `2×` 允许 `spatial2x` 空间超分，并按倍率自动调度双后端优先级（2 的幂倍率优先 `LowLatency`，非 2 的幂如 `24→60/72/120` 优先 `FRC`）。
  - 新增跨平台 `OpticalFlowPhaseScheduler`（整倍等分 + 非整倍时间栅格重采样）与单次多缓冲 `process` 调用，配合 `OpticalFlowResolutionPlanner.recommendedQueueLimits` 动态队列上限与 `OpticalFlowBudgetGuard`（「先降分辨率、再降帧率档位」滑窗过载/追帧自愈）。
  - 在控制台（分段选择器）、HUD、黑匣子采样、真机 5 项体检与诊断导出中全链路透出目标/实测档位（如 `120fps→96fps`）。
- **根治 ANE 4K 光流 `-19730` (`Processor is not initialized`) 与双后端自适应自愈 (`VTOpticalFlowEngine` + `LiquidGlassPlayerView`)**：
  - 新增跨平台 `OpticalFlowResolutionPlanner` 与 `OpticalFlowCandidate`，自动将 4K 片源（如 `2960×2160`、`3840×2160`）等比偶对齐降档至 `1080p` / `720p` / `540p`，并结合 `VTFrameProcessorConfiguration.minimumDimensions`/`maximumDimensions` 边界过滤。
  - 打通 `VTLowLatencyFrameInterpolationConfiguration` 与 `VTFrameRateConversionConfiguration`（`VTFrameRateConversionParameters` `.sequential`/`.random` 提交模式）双后端协商及 `ActiveOpticalFlowConfiguration` 状态机；修复 `CVPixelBufferPool` 池属性不覆盖 `IOSurfaceProperties`，并升级 `normalizeSourceBufferIfNeeded` 支持尺寸不匹配时硬件缩放对齐。
  - 新增首帧 `-19730` 运行期自动自愈链路（先启用源帧标准化池重试，再逐级降档并切换 FRC 后端，全部耗尽后熔断直通且防刷屏节流日志），并在 HUD、真机 5 项体检与诊断中心实时透出 `activeBackendLabel`。

## [v2026.11.25] - 2026-11-25

### 变更与修复 (Changed & Fixed)
- **修复 iOS 26 本地视频选择器点击无反应 (`NativeDocumentPickerPresenter` + `LocalMediaImporter` + `Info.plist`)**：移除在 Liquid Glass 与多层弹窗下偶发失效的 SwiftUI `.fileImporter`，改用原生 `UIDocumentPickerViewController(asCopy: true)` 并扩展 `.contentShape` 点击热区；补齐 `NSPhotoLibraryUsageDescription` 相册权限描述，同时收敛 `LocalMediaImporter` 缓存命中路径确保 Inbox 临时副本必经文件名净化拷贝至沙盒目录。
- **新增 MPV 风格常驻关键信息 HUD (`PlaybackTelemetry` + `LiquidGlassPlayerView`)**：在未开启补帧（原帧率）状态下亦可实时显示视频编码、分辨率、原帧率/实时输出帧率（补齐 `estimatedDecodedFramesPerSecond` 与 `AVSampleBufferDisplayLayer` 实测帧率采样）、色深/HDR（10-bit / HDR10 / HLG）、硬解/软解状态、丢帧计数与设备实时温度（`ProcessInfo.ThermalState`），精简布局且不受主控制栏自动隐藏影响，支持顶部 `info.circle` 按钮或右上角参数徽章一键显隐。
- **沉淀桌面端插帧深度剖析与 iOS 端稳定架构调研 (`docs/INTERPOLATION_ARCHITECTURE_RESEARCH.md`)**：完整拆解 `mpvnet-20231122.zip`（`mpv.conf` / `profiles.conf` / `k7sfunc.py` + `MVTools`/`SVPFlow`/`RIFE` 四套 VapourSynth `.vpy` 管线），横向对比 `MPVUI`、`VideoToolbox VTFrameProcessor`、`CoreML RIFE` 与 `MetalFX`，确立「MPV 时域平滑全格式主轨 + VideoToolbox ANE 硬件光流真补帧轨 + `k7sfunc` 护栏移植」的 iOS 端稳定落地架构。
- **全面切换日期时间版本号体系 (CalVer)**：工作流与构建规则统一采用东八区 `YYYY.MM.DD` 作为 `MARKETING_VERSION`、`YYYYMMDDHHMM` 作为 `CURRENT_PROJECT_VERSION`，IPA 产物命名为 `GlassMPV-YYYY.MM.DD-YYYYMMDDHHMM-unsigned.ipa`。
- **修复系统 VT ML (`systemML-fi`) `Processor is not initialized` 死循环阻塞**：移除每帧 `usleep(30000)` 同步死等重试，失败时立即销毁重建会话并自动降级 2×；连续失败 3 次触发 15 秒熔断直通冷却，消除 38–39ms/帧零产出白烧发热。
- **优化 RIFE 多帧缩放与帧预算稳帧**：iOS 端在 `insertedCount >= 2` 时进一步降低推理长边并收紧过载保护阈值，新增多帧帧预算超时自动降倍（3× → 2×），防止 24fps 4K 视频因超预算阻塞把输入帧率拖垮至 ~13fps。
- **修复 MPV 120Hz 时域平滑与 ANE 光流真补帧不生效**：`MPVPlayerController` 启用 `interpolation-threshold=-1` 与 `tscale=linear`（解除整数倍刷新率如 24fps@120Hz 不插帧限制）；`OpticalFlowPlayerController` 修复 `destinationPixelBufferAttributes` 数组像素格式、自动降级 `spatialScaleFactor=2` 失败回退、按首帧实测分辨率重建会话、延迟音频时钟启动至首帧入队并补全完整诊断日志采集。
- **新增 4K 片源自动禁用超分门控 (`SuperResolutionPolicy`)**：片源长边 ≥ 3840 或短边 ≥ 2160 时自动禁用 MPV GLSL 超分与 ANE 2× 空间超分，UI 控制台与 HUD 同步提示门控原因。
- **新增默认横屏、返回主界面与 `.txt` 诊断日志导出 (`OrientationController` + `DiagnosticLogExporter`)**：进入播放页默认横屏并支持手动旋转切换；支持一键返回主界面并恢复竖屏；诊断中心支持导出包含自检报告、MPV 日志与 ANE 光流日志的 `.txt` 文件并调起系统分享表单。
- **消除播放页顶部 Liquid Glass 粘黏并精简顶栏 (`LiquidGlassPlayerView`)**：移除导致邻近胶囊融合的 `GlassEffectContainer`，将双核切换改为一体化单胶囊分段控件；移除顶栏中与首页重复的打开文件/相册/串流按钮，保留返回、旋转、诊断与信息显隐 4 颗简洁按钮（10pt 间距）。
- **根治 ANE 光流核黑屏失效并升级 MPV 时域平滑 (`VTOpticalFlowEngine` + `MPVPlayerCore`)**：为 `AVSampleBufferDisplayLayer` 绑定 `controlTimebase` 并对齐送显 PTS，修复切换引擎时 `load()` 与 `seek()` 竞态、规范源像素格式选择、检查 `AVAssetReader.startReading()`、传播 `CVBufferPropagateAttachments` 色彩附件并加入追帧跳过插帧保护；HUD 如实显示实测帧率；MPV 核升级 `tscale=mitchell` + `interpolation-preserve=yes`。
- **双引擎补帧架构深度重构与真实遥测闭环 (`VTOpticalFlowEngine` + `MPVPlayerCore` + `LiquidGlassPlayerView`)**：ANE 光流核改用子图层宿主支持 `preferredTransform` 旋转排版、新增无音轨单调合成时钟 (`OpticalFlowSyntheticClock`) 与自动循环重播、修复首帧早于图层挂载的竞态 (`pendingFirstFrame`)、补齐 `requiresFlushToResumeDecoding` 自动恢复、10-bit 像素格式与对齐属性继承及 6 帧预缓冲；MPV 核新增播放期 `ProMotionDisplayLinkKeeper` 120Hz 刷新率保活，移除 `displaySyncFPS` 屏幕上限伪造兜底，透出重绘 Pass/失步帧/延迟帧及 ANE 加载态与平均耗时遥测。
- **运行期黑匣子采样、MPV 探针判定与 ANE 解码链路加固 (`PlaybackTelemetry` + `MPVPlayerCore` + `VTOpticalFlowEngine` + `LiquidGlassPlayerView`)**：新增每 2 秒采集一次且停播不清空的 `RuntimeTelemetrySample` 黑匣子时间轴；`MPVPlayerController` 启用 `logLevel: .info` 过滤采样 `[mpv-probe]`（`display-sync-active`/`interpolation`/`tscale`/`vsync-ratio`）与客观判定 `InterpolationVerdict`，4K 片源自适应切为 `tscale=linear`，切入 ANE 时调用 `releaseMediaForExternalEngine()` 彻底释放硬解会话；`OpticalFlowPlayerController` 改用纯音轨 `AVMutableComposition`、移除违规对齐键的 5 级 `AVAssetReader` 安全回退与源帧标准化缓冲池。
- **ANE `-11833/-12906` 压缩透传硬解兜底与双核补帧语义澄清 (`VTOpticalFlowEngine` + `PlaybackTelemetry` + `MPVPlayerCore` + `LiquidGlassPlayerView`)**：在常规 `AVAssetReader` 全档位失败时自动切换为压缩透传（`outputSettings=nil`）+ `HEVCFormatNormalizer`（`hev1→hvc1`/参数集重建）+ `VTDecompressionSession` 硬解兜底与 `OpticalFlowPTSReorderBuffer` B 帧 PTS 重排；新增轨道 `describeFormat` 日志、去重 `stopInternal()`/`releaseMediaForExternalEngine()` 重复日志，并将 `InterpolationVerdict` 与控制台文案明确区分为「MPV 时域平滑」与「ANE 硬件光流真补帧」。

## [v1.1.0] - 2026-11-24

### 重构与变更 (Changed)
- **切换成熟开源播放器底座 `LePips/MPVUI (0.11.0)`**：以 Swift 6 原生 `MPVPlayer` / `MPVVideoPlayer`（`videoOutput: .metal`）替代手写 C 回调桥接与自定义 `MPVMetalLayer`，消除跨线程回调隐患并保持 58 个 GLSL 着色器与 `display-fps-override=120` 完整兼容。

### 新增 (Added)
- **系统相册视频直选 (`PhotosPicker`) 与异步文件导入引擎 (`LocalMediaImporter`)**：新增 `MovieFileTransferable` 流式拷贝与后台 `NSFileCoordinator` 协调读取，支持含中文/空格/`#` 等特殊字符路径及 iCloud/FileProvider 文件，杜绝主线程卡顿与沙盒权限拦截。
- **端内「一键真机 5 项体检」台**：在播放诊断中心支持一键校验屏幕 ProMotion 最大帧率、58 个 GLSL 着色器完整性、MPVUI 解码器/硬解状态、ANE 光流支持性与补帧成功/失败实测计数，支持一键复制完整体检报告。

### 修复 (Fixed)
- **修复 ANE 硬件光流渲染同步与静默吞错 (`VTOpticalFlowEngine`)**：为送入 `AVSampleBufferDisplayLayer` 的 `CMSampleBuffer` 挂载 `kCMSampleAttachmentKey_DisplayImmediately`，并实时暴露 `interpolatedFrameCount`、`failedInterpolationCount` 与 `lastInterpolationError`，连续失败主动弹窗告知原因；同时确保 `spatial2x` 模式下输出分辨率一致。

## [v1.0.2] - 2026-11-24

### 修复 (Fixed)
- **根治“能进入但无法播放”与主线程死锁隐患**：移除 `MPVMetalLayer` 中 `DispatchQueue.main.sync` 同步切主线程逻辑（改用 `DispatchQueue.main.async`），消除 MoltenVK 渲染线程与主线程互等死锁风险。
- **对齐 MPVKit 官方子图层模型**：`MPVMetalContainerView` 改用 `layer.addSublayer(metalLayer)` 独立子图层宿主并显式关闭隐式动画与同步 `drawableSize`，替代覆写 `layerClass`。
- **补齐非阻塞命令与全生命周期事件监听**：将 `loadfile`、`seek`、`change-list` 改为 `mpv_command_async`；新增 `MPV_EVENT_START_FILE`、`MPV_EVENT_FILE_LOADED`、`MPV_EVENT_PLAYBACK_RESTART`、`MPV_EVENT_END_FILE`、`MPV_EVENT_LOG_MESSAGE` 事件解析；`hwdec` 改为 `auto-safe` 并在默认状态启用原画直出，避免无报错静默黑屏。
- **修复本地 FileProvider 权限文件读取**：当文件选择器返回的路径暂不可直读时，自动通过 `NSFileCoordinator` 协调拷贝至沙盒临时区再播放。

### 新增 (Added)
- **内置 3 秒测试视频生成器与一键自测**：新增 `TestVideoGenerator`，首页与诊断面板均可一键生成 640×360 H.264 MP4 彩条测试片并拉起播放。
- **端内播放诊断中心 (`DiagnosticLogSheet`) & 错误横幅**：实时显示内核状态、分辨率、FPS、着色器计数与最近 100 条 `libmpv` 警告日志，支持一键关闭超分重试与一键复制诊断日志。
- **CI iOS 模拟器 `xcodebuild test` 自测**：新增 `GlassMPVTests` 单元测试靶标，每次 CI 打包前自动在可用最高版本 iPhone 模拟器上运行 58 个着色器解析、MP4 生成、Headless 实播解码及 EDR 线程安全测试。
- **踩坑经验沉淀文档**：新增 `docs/LESSONS_LEARNED.md`，系统归纳 7 类核心踩坑与防复发门禁。

## [v1.0.1] - 2026-11-24

### 新增 (Added)
- 新增 iOS 26 Liquid Glass 晶透质感应用图标（`Assets.xcassets/AppIcon` 1024×1024）。
- 建立仓库级 `VERSION` 与 `CHANGELOG.md` 版本管理体系，CI 构建自动按 `github.run_number` 递增 `CFBundleVersion` 并输出带版本号的 IPA 产物（`GlassMPV-v{VERSION}-b{BUILD}-unsigned.ipa`）。
- 应用首页与控制台新增当前版本号展示及可点击的「更新日志」弹窗面板。

### 修复 (Fixed)
- 修复启动闪退问题：延迟挂载视频表面至实际打开视频、确保图层接入 `UIWindow` 且尺寸有效后才初始化 `mpv`，并补齐 `setlocale(LC_NUMERIC, "C")` 与前后台切换生命周期管理。
- 修复 `project.yml` 导致 `Sources/Info.plist` 被覆盖及 58 个 GLSL 着色器未打入 IPA 的构建配置缺陷。
- 在 GitHub Actions 打包阶段核验静态链接并剔除 26 个无用的 `MinimumOSVersion: 100.0` 占位 `.framework`。
- 将 `VTLowLatencyFrameInterpolationConfiguration.isSupported` 探测延后至实际进入 ANE 光流核加载时执行。

## [v1.0.0] - 2026-11-23

### 新增 (Added)
- 初始化 iOS 26+ 双核播放器架构：
  - **MPV 超分核**：基于 `MPVKit` (`libmpv` + `MoltenVK` + `gpu-next` + `VideoToolbox`)，内置 58 个 Anime4K / FSRCNNX / AMD FSR / KrigBilateral / NNEDI3 / RAVU GLSL 着色器与 120Hz 时域平滑插帧。
  - **ANE 光流核**：基于 Apple `VideoToolbox` `VTFrameProcessor` 硬件光流真补帧 (2×) 与 ANE 2× 硬件超分。
- 构建 iOS 26 Liquid Glass 悬浮控制台、本地文件导入、网络串流与横竖屏自适应界面。

- [x] **已完成事项**：

- [x] `GlassMPV v1.1.0` 通过本地 `pytest`（7/7）与 CI Run `45319794144`（5/5 `XCTest`），无签 IPA 已下载至 [dist/GlassMPV-v1.1.0-b16-unsigned.ipa](dist/GlassMPV-v1.1.0-b16-unsigned.ipa)（`21,599,242` bytes）。

- [x] 已将 `cinemore/CinePlayer` Fork 至 GitHub `mistriver-lab/CinePlayer`（默认分支 `main`）。

- [x] 完成 `CinePlayer v2.0.0` 排障确认：Run `45322902101` 缺失 iOS 27.1 API（commit `9d75acb` 隔离后通过类型检查），Run `45323578930` 在 `Xcode 26.6`（Swift `6.3.3`）触发 `swift-frontend` IRGen 内部崩溃；经用户确认改建 `v1.0.1` + `v1.0.0/Frameworks.zip`。

- [x] 已定位 `b7` 根因并推送补丁 commit `3d565f8` 至 `mistriver-lab/CinePlayer` `main`（将 `.fileImporter([.item])` 改为原生 `UIDocumentPickerViewController(..., asCopy: true)` 放开 `[.movie, .video, .audiovisualContent, .data]`、在 `.sheet(onDismiss:)` 退场后打开、新增 `PhotosPicker` 相册选片及 `lastOpenError` 可视化告警）。

- [x] 首版 `v1.0.1` 构建 Run `45341593198`（`fc71cb8`）全绿通过并下载 [dist/CinePlayer-v1.0.1-b6-unsigned.ipa](dist/CinePlayer-v1.0.1-b6-unsigned.ipa)（`29,122,357` bytes）。

- [x] 修复 iOS 真机本地视频打开并发报错、退场竞态与相册直读通道（`mistriver-lab/CinePlayer` commit `e1a639b`，CI Run `45355868539` `https://github.com/mistriver-lab/CinePlayer/actions/runs/45355868539` 全绿耗时 `18m19s`）：
    - 在 `PlayerOpenView.swift` 为 `cinePlayerImportsDirectory`、`sanitizeCinePlayerFilename`、`pruneCinePlayerImports`、`stageCinePlayerImportedFile` 与 `CinePlayerMovieTransferable`（增补 `.audiovisualContent` 回退）全面标记 `nonisolated`，`stageCinePlayerImportedFile` 先尝试可读直拷（APFS clonefile）再回退 `NSFileCoordinator`，编译期 `PlayerOpenView`/`PlayerSessionStore` 报错与并发警告清零（0 diagnostics）。
    - 新增 `PhotosPickerLabelView`（`nonisolated init`）承接非隔离 `PhotosPicker` label 闭包，去除 `photoLibrary: .shared()` 并启用 `preferredItemEncoding: .current` 原编码直读；新增 `schedulePickedFileOpen` 消除 `UIDocumentPickerViewController(asCopy: true)` 与 `.sheet(onDismiss:)` 退场竞态；`Info.plist` 增补 `NSPhotoLibraryUsageDescription`。

- [x] 新版无签 IPA 已下载并校验：[dist/CinePlayer-v1.0.1-b13-unsigned.ipa](dist/CinePlayer-v1.0.1-b13-unsigned.ipa)（`29,174,763` bytes / `27.82 MiB`；主二进制 `28,771,744` bytes；`Info.plist` 含 `UIFileSharingEnabled: True`、`LSSupportsOpeningDocumentsInPlace: True`、`NSPhotoLibraryUsageDescription`）。

- [x] `GlassMPV v1.2.0-b21` 全流水线通过（`mistriver-lab/CinePlayer` `glassmpv-ios` @ `e6c81ac`，CI Run `45388180829`，耗时 `5m21s`）：`085f964` 增加 per-round 日志采集后精确定位 Round 4 RIFE 崩溃为 iOS Simulator 上 `MPSGraphDevice(mtlDevice:)` 触发 `NSInvalidArgumentException`；`e6c81ac` 在 `RifeFrameInterpolationAdapter.swift` 为 Simulator 添加安全 passthrough 防护（真机 `iphoneos` 保留完整 `RifeInterpolator` + `rife-v4.26.rmw` 推理），随后 5 轮模拟器冒烟（`cold launch` / `baseline` / `anime4k` / `rife` / `opticalFlow`）全部存活且无崩溃报告，已落地 `dist/GlassMPV-v1.2.0-b21-unsigned.ipa`（`36,402,674` bytes）。

- [x] 抑制系统「安装字体?」弹窗：新增 `CinePlayer/Player/App/CTFontDownloadSuppressor.m`（iOS 下覆盖 `CTFontDescriptorMatchFontDescriptorsWithProgressHandler` 异步回调完成态），并在 `.github/workflows/build-ios-ipa.yml` 增加模拟器/Release 二进制 `nm -u` 符号校验。

- [x] 修复 `RifeFrameInterpolationAdapter.swift` 第 361 行作用域遮蔽编译错误（`8c03150` 在 `processTemporalOnQueue` 中 `stream = nil` 误引用局部 `let stream` 导致 Run `45419757937` 报错；`397db87` 改为 `self.stream = nil` / `self.streamKey = nil` 后全绿通过）。

- [x] 核验 CoreText 弹窗拦截与 4K RIFE 优化发布：`CTFontDownloadSuppressor.m` 已在 Release 二进制静态定义 `_CTFontDescriptorMatchFontDescriptorsWithProgressHandler`，5 轮模拟器冒烟无崩溃，`dist/GlassMPV-v1.2.0-b24-unsigned.ipa` 校验通过。

- [x] **本轮已实证排查结论（来源：`GlassMPV-Diagnostics 2.txt`（实机导出日志） + `CinePlayer-repo` 源码与 IPA 二进制核验）**：
  1. **1080p 杜比视界全部增强 `inFrames=0` 不生效**：片源 `hevc 1920x1080 @ 30.00fps 10bit Dolby Vision`（`iPhone16,2` / iOS `27.0.1` / `thermal=serious`）。`CinePlayerSDK` 架构对杜比视界默认走 AVFoundation `AVPlayer` 原生直通（见 `README-zh.md:36`），`FrameCallbackCenter` 跳过 `isDovi` 回调，故 `metalFX`/`systemML-fi`/`opticalFlow` 即使 `warmupReady` 也全程 `inFrames=0`。已核验 `CinePlayerConfig.dynamicRange`（`DynamicRange?` 含 `.sdr`）可写、`controller.currentPlaybackTime` 可取，可通过「转 SDR 兼容增强」按当前进度 `controller.replace(config:)` 重载为 SDR 解锁全链路增强。
  2. **功能被置灰禁用**：`PlayerEnhancementModel.swift:786` `rifeSectionVisible = !isHDR && ...` 禁用 HDR/DV 的 RIFE；`:842` `width * height < 1920 * 1080` 严格小于导致 1080p 直接禁用 Anime4K（需改为 `<=`）。
  3. **策略切换 6 连击重置 Bug**：`applyMutualExclusion(for:)` 修改多个 `@Published` 属性未抑制 `notifyRuntimeConfigChanged`，且 `SiderEnhancementView` 二次赋值子开关，导致每次切策略同一毫秒触发 5–6 次 `makeFrameCallbackConfiguration` 与 `EnhancementTelemetryCollector.reset`。
  4. **多帧 API 已核验**：`RifeStream.push(_ frame: CVPixelBuffer, timesteps: [Float]) throws -> [CVPixelBuffer]` 可直接支持多相位（首帧返回 `[]` 需走 anchor 段，空 `timesteps` 做 cache-rebase）。
  5. **当前代码状态**：`CinePlayer-repo` 工作区干净无未提交修改（HEAD `397db87`），已完成全量方案定稿。

- [x] **修复 MPV 120Hz 时域平滑与 ANE 光流真补帧不生效**：`MPVPlayerCore.swift` 配置 `interpolation-threshold=-1` + `tscale=linear`（解除整数倍刷新率屏蔽插帧）；`VTOpticalFlowEngine.swift` 修复像素格式池数组键异常、`spatialScaleFactor=2` 失败回退、按实测解码尺寸重建会话、首帧入队后再启动音频时钟，并补全 ANE 诊断日志采集。

- [x] **新增 4K 片源自动禁用超分门控 (`SuperResolutionPolicy`)**：`width/height` 达 `3840×2160` 及以上时自动屏蔽 MPV GLSL 超分与 ANE 2× 空间超分，UI 控制台、HUD 与自检报告同步透出原因。

- [x] **新增默认横屏起播、手动旋转、返回主界面与 `.txt` 诊断日志导出 (`OrientationController` + `DiagnosticLogExporter` + `LiquidGlassPlayerView`)**：打开视频默认进横屏并支持工具栏旋转切换；支持一键返回主界面与错误横幅返回；诊断中心支持分享/导出完整 `.txt` 日志文件。

- [x] **已验证交付（`fe9fdf4` / CI Run `45558978591`）**：修复 `VTOpticalFlowEngine.swift` Swift 6 `noasync` 锁与 `nonisolated` 并发编译，CI 全绿（`10m17s`，`GlassMPVTests` 15/15 PASS），产出并校验 `dist/GlassMPV-2026.11.25-202611251421-unsigned.ipa`。

- [x] **最新实机日志（`GlassMPV-Log-20261125-153115.txt`）双根因定位结论**：
  1. **MPV 120Hz 模式**：实机探针 `sync_active=yes video_sync=display-resample interp=yes tscale=linear vsync_ratio=5.00 disp_fps=120.0Hz est_disp=119.5Hz` 已实际运行，但 `libmpv` 的 `tscale` 属于无运动矢量时域帧混合（去 3:2 抖动），24fps 在 120Hz（精确 5 倍整数倍）下无运动补偿光流果冻感且 HUD `estimated-vf-fps` 恒报 `24.0`，旧标签“MPV补帧生效”造成误解。
  2. **ANE 光流真补帧核**：`VTFrameProcessor` 已为 `2960×2160` 成功启动，但 `AVAssetReader` 4 个输出档位均报 `-11833 / NSOSStatusErrorDomain(-12906)`；原因是该 HEVC MP4 容器标签为 `hev1`（苹果 `AVAssetReader` 要求 `hvc1`），须通过 `outputSettings: nil` 压缩透传 + `HEVCFormatNormalizer`（`hev1→hvc1`）+ `VTDecompressionSession` + `OpticalFlowPTSReorderBuffer` 硬解兜底。

- [x] **当前代码改动进度（工作区未提交 WIP，新窗可直接接续，无需从头重读文件）**：

- [x] 修复 `VTOpticalFlowEngine.swift` `VTDecompressionSessionCreate` 参数标签与 `test_project_integrity.py` 断言（`b4676df`）；CI Run `45588353144` 全绿出包并交付微信「文件传输助手」。

- [x] 修复 `OpticalFlowCandidate` / `OpticalFlowBackendKind` `Hashable`（`42a9739`）与 `testMPVUIControllerPlaybackWithWindowHost` 慢跑器轮询窗口放宽至 30s（`1014b2b`），CI Run `45737880768` 全绿出包并交付微信「文件传输助手」。

- [x] 响应 `095509` 实机日志（`3a30121` / `ed3e252`）：修复 `OpticalFlowTargetFPS` `id: Self` 切档失效、新增热切换与杜比视界/HDR EDR 支持、移除内置 3 秒测试并重塑 UI（CI Run `45927575289`，22/22 PASS）。

- [x] Phase 1 实时 Metal + MetalFX 画质增强引擎上线（`ba872d4` / 公开镜像 `3f51ddf`）：支持「原画 / 老片去糊 / 动漫强化 / 低清超分」，CI Run `45957449192`（24/24 PASS）。

- [x] 响应 `153158` 实机日志专项优化 + Phase 2 云端片源库上线（`a956a5c` / 公开镜像 `00fae3e`）：

- [x] **实机过热/去糊/对比修复**：移除高耗时 8 邻域双边 `exp()`，改为单遍多尺度（1px+2px）邻域限幅 Luma 去糊 + 死区门控 + 防光晕 CAS；`MetalFX` 新增高刷/高温保护（`outputFPS > 65` 或过热自动切省电直锐，60fps 封顶 1080p）；`ThermalState.serious` 限档由 `60fps` 调整为 `2×(48fps)` 快速降温；新增可点击「**分屏对比（左原画｜右增强）**」与「**对比原画**」并缓存最近原始帧以支持暂停态零延迟刷新。

- [x] Phase 1 实时 Metal + MetalFX 画质增强引擎上线（`ba872d4` / 公开镜像 `3f51ddf`）：支持「原画 / 老片去糊 / 动漫强化 / 低清超分」，CI Run `45957449192`（24/24 PASS）。

- [x] 响应 `153158` 实机日志专项优化 + Phase 2 云端片源库上线（`a956a5c` / 公开镜像 `00fae3e`）：

- [x] **实机过热/去糊/对比修复**：移除高耗时 8 邻域双边 `exp()`，改为单遍多尺度（1px+2px）邻域限幅 Luma 去糊 + 死区门控 + 防光晕 CAS；`MetalFX` 新增高刷/高温保护（`outputFPS > 65` 或过热自动切省电直锐，60fps 封顶 1080p）；`ThermalState.serious` 限档由 `60fps` 调整为 `2×(48fps)` 快速降温；新增可点击「**分屏对比（左原画｜右增强）**」与「**对比原画**」并缓存最近原始帧以支持暂停态零延迟刷新。

- [x] 响应 `153158` 实机日志专项优化 + Phase 2 云端片源库上线（`a956a5c` / 公开镜像 `00fae3e`）：重构多尺度 Luma 去糊、`.serious` 降档至 `2×(48fps)`、可点选「分屏对比 / 对比原画」暂停即时刷新及 夸克/Emby/WebDAV 云端片源（CI Run `45961120348`，28/28 PASS）。

- [x] `v0.1.0-beta.1 (Build 18)` 性能温控与夸克代理架构重构（`399bd85` / 公开镜像 `08be28d`）：

- [x] **零拷贝异步 FP16 直绘与温控减负**：针对 `160642` 日志暴露的 `waitUntilCompleted()` 与 `+36MB` 冗余拷贝，新增 `CAMetalLayer` 全异步 Fragment Shader（16-bit `half` 5 点硬件双线性采样、零 `copyChroma`、零中间缓冲池、`addCompletedHandler` 非阻塞统计 GPU 耗时）；`48/60fps` 释放 `.latencyCritical`。

- [x] **HDR MetalFX 超分 + 自适应清晰度阶梯 + 50ms 原画魔数嗅探 (`v0.1.0-beta.23`)**：
      - [Sources/Metal/VideoEnhancer.metal](Sources/Metal/VideoEnhancer.metal) 与 [Sources/Engine/MetalVideoEnhancer.swift](Sources/Engine/MetalVideoEnhancer.swift)：新增 `yuvToLinearEDRClean`、`bicubicUpscaleHDR` 及片元 `compareMode == 4u` 线性 BT.2020 HDR 无光晕 CAS + `edrSoftKneeF`；真机开启 `.rgba16Float` + `MTLFXSpatialScaler` `.hdr` 模式，解除 `isDrawableEDR` 下自动 MetalFX 禁用，让 ANE 1080p/900p/720p HDR 插帧画面实时超分至屏幕分辨率（如 `2293×1290`）。
      - [Sources/Engine/RemoteStreamOpticalFlowWorker.swift](Sources/Engine/RemoteStreamOpticalFlowWorker.swift)：新增 `resolutionCaps(forTargetFPS:maxInterpolatedFrames:screenMaxLongSide:screenMaxShortSide:)`，按帧率预算梯级探测清晰度（`2×` 尝试 `2240×1260 → 1920×1080 → 1440×810`、`60fps` `1600×900 → 1440×810 → 1280×720`、`96fps` `1440×810 → 1280×720`、`120fps` `1280×720` 配 GPU MetalFX HDR）。
      - [Sources/Engine/LocalHTTPStreamProxy.swift](Sources/Engine/LocalHTTPStreamProxy.swift)、[Sources/Engine/ProxyUpstreamRelays.swift](Sources/Engine/ProxyUpstreamRelays.swift)、[Sources/Engine/VTOpticalFlowEngine.swift](Sources/Engine/VTOpticalFlowEngine.swift)、[Sources/Engine/OpticalFlowPlayerController+RemoteStream.swift](Sources/Engine/OpticalFlowPlayerController+RemoteStream.swift)、[Sources/UI/PlayerCoordinator.swift](Sources/UI/PlayerCoordinator.swift)：新增 `StreamContainerMagicProbe` 在首包 `offset 0`（~50ms）即拦截 MKV/HTML/JSON/AVI/FLV 等原生不兼容直链容器并触发单次回退，并在切向 `原画直链` 时清理过期 `夸克 4K` 黑名单。

- [x] **代理扩容、实时缓冲网速、HDR/120fps 优化与电影感界面升级 (`v0.1.0-beta.25`)**：
      - [Sources/Engine/ProxyUpstreamRelays.swift](Sources/Engine/ProxyUpstreamRelays.swift)、[Sources/Engine/LocalHTTPStreamProxy.swift](Sources/Engine/LocalHTTPStreamProxy.swift)：`ProxyRouteChunkCache.maxCachedChunks` 由 10 扩容至 32（32MB 窗口 / 预取 6 块），消除多路 Range 并发下 LRU 抖动与 4.4× 流量放大；新增 `NetworkSpeedFormatter` 与 `ProxySessionMux` 2.0s 环形带宽采样表（真实上游拉流测速，不受内存命中虚高影响）。
      - [Sources/Engine/OpticalFlowPlayerController+RemoteStream.swift](Sources/Engine/OpticalFlowPlayerController+RemoteStream.swift)、[Sources/Engine/VTOpticalFlowEngine.swift](Sources/Engine/VTOpticalFlowEngine.swift)、[Sources/Engine/RemoteStreamOpticalFlowWorker.swift](Sources/Engine/RemoteStreamOpticalFlowWorker.swift)、[Sources/Engine/MetalVideoEnhancer.swift](Sources/Engine/MetalVideoEnhancer.swift)：实时发布 `isRemoteBuffering` / `bufferedDurationSeconds` / `networkBytesPerSecond`；解除 HDR10 EDR 下手动「低清超分」阻断（走线性 BT.2020 EDR `compareMode=4` + MetalFX/Bicubic HDR）并真实上报 `MetalFX HDR` GPU `avgMs`；`pendingInputs` 上限 6→4 搭配 96/120fps `0.160s` 晚帧宽限改善滞后与误丢帧；[Sources/UI/PlayerCoordinator.swift](Sources/UI/PlayerCoordinator.swift) 修正停播回主界面后 `Self Check` 首行一致性。
      - [Sources/UI/CinemaPlayerComponents.swift](Sources/UI/CinemaPlayerComponents.swift)、[Sources/UI/LiquidGlassPlayerView.swift](Sources/UI/LiquidGlassPlayerView.swift)、[Sources/Models/PlaybackTelemetry.swift](Sources/Models/PlaybackTelemetry.swift)：新增支持缓冲轨+悬浮时间偏移气泡的 `CinemaScrubBar`、顶栏时间与电量胶囊 `PlayerSystemStatusPill`、实时网速缓冲胶囊 `BufferingSpeedPill`、快捷倍速切换菜单（`0.75×–2.0×`）、雾面中央播控键与微震动触觉反馈。

- [x] **影院融入字幕 + 历史云盘字幕找回 + 高刷 ANE 卡顿与切流死锁根治 (`v0.1.0-beta.24`)**：
      - [Sources/Models/SubtitleModels.swift](Sources/Models/SubtitleModels.swift)、[Sources/Engine/SubtitleManager.swift](Sources/Engine/SubtitleManager.swift)、[Sources/UI/PlayerLibraryAndSubtitleSheets.swift](Sources/UI/PlayerLibraryAndSubtitleSheets.swift)：新增 `CinematicSubtitleBlock`（默认无框柔白影院黑体、8 向微柔边细描边 + 双层环境阴影、双语主大次小分层 `SubtitleTextLayout`、4 套影院预设、设置页渐变预览卡及 `v1→v2` 自动迁移）与 `SubtitleTrackMatcher`（按片名词干与剧集号+中英双语权重优选）。
      - [Sources/Models/WatchHistoryStore.swift](Sources/Models/WatchHistoryStore.swift)、[Sources/Engine/MediaSourceClients.swift](Sources/Engine/MediaSourceClients.swift)、[Sources/UI/PlayerCoordinator.swift](Sources/UI/PlayerCoordinator.swift)：`WatchHistoryEntry` 持久化 `cloudParentFolderKey`/`folderKey`/`cachedSubtitleCandidates`/`selectedSubtitleTrackID`，并新增 `hydrateCloudFolderContextAfterResume` 对新旧历史续播异步反查原云盘文件夹（夸克 `pdir_fid`/`get_path`、Emby `fetchItemDetail`、WebDAV 父目录），秒级找回同目录外挂字幕与选集列表。
      - [Sources/Engine/RemoteStreamOpticalFlowWorker.swift](Sources/Engine/RemoteStreamOpticalFlowWorker.swift)、[Sources/Engine/MetalVideoEnhancer.swift](Sources/Engine/MetalVideoEnhancer.swift)、[Sources/UI/PlayerCoordinator.swift](Sources/UI/PlayerCoordinator.swift)、[Sources/UI/OrientationController.swift](Sources/UI/OrientationController.swift)：依据实机日志 `GlassMPV-Log-20261201-210605.txt` 锚定 A17 Pro ANE 档位（2×≤1080p、24fps→60/96/120fps 锁 720p）并按 `(W×H, exp)` 复用会话消除 6.4s `q=0` 卡顿；高刷升温时 MetalFX 自动让路给 0.5ms 轻量化片元 CAS；增加 `isStreamFallbackInFlight` 单飞护栏消灭双切 `夸克 4K` 卡死；`requestGeometryUpdate(..., errorHandler: nil)` 根除 Swift 6 后台超时断言崩溃。

- [x] **HDR MetalFX 超分 + 自适应清晰度阶梯 + 50ms 原画魔数嗅探 (`v0.1.0-beta.23`)**：
      - [Sources/Metal/VideoEnhancer.metal](Sources/Metal/VideoEnhancer.metal) 与 [Sources/Engine/MetalVideoEnhancer.swift](Sources/Engine/MetalVideoEnhancer.swift)：`yuvToLinearEDRClean`、`bicubicUpscaleHDR`、`.rgba16Float` `MTLFXSpatialScaler(.hdr)` 与线性域无光晕 CAS (`compareMode=4`)。
      - [Sources/Engine/LocalHTTPStreamProxy.swift](Sources/Engine/LocalHTTPStreamProxy.swift) 与 [Sources/Engine/ProxyUpstreamRelays.swift](Sources/Engine/ProxyUpstreamRelays.swift)：`StreamContainerMagicProbe` 首包 50ms 拦截 MKV/HTML 等非原生封装秒切 `夸克 4K`。

- [x] **下线撕裂 4K GPU 选项 & Apple 原生 ANE 超分真机基准探针 (`v0.1.0-beta.27`)**：
      - [Sources/UI/PlayerUnifiedSettingsSheet.swift](Sources/UI/PlayerUnifiedSettingsSheet.swift)、[Sources/UI/PlayerDiagnosticAndSettingsSheets.swift](Sources/UI/PlayerDiagnosticAndSettingsSheets.swift)、[Sources/UI/LiquidGlassPlayerView.swift](Sources/UI/LiquidGlassPlayerView.swift)：依据 `GlassMPV-Log-20261202-102626.txt`（矢量 `fbBad=86.1%` 撕裂实证），正式从 UI 移除 `4K GPU` 切换入口，并在进入播放器时自动将历史 `.gpu4KNative` 偏好迁回零撕裂 `ANE 神经`。
      - [Sources/Engine/RealDeviceDiagnosticSuite.swift](Sources/Engine/RealDeviceDiagnosticSuite.swift)、[Sources/UI/PlayerCoordinator.swift](Sources/UI/PlayerCoordinator.swift)、[tests/GlassMPVTests.swift](tests/GlassMPVTests.swift)：真机自测扩展至 8 项，新增 `runANENeuralSuperResolutionBenchmark()` 同场实测 `VTLowLatencySuperResolutionScalerConfiguration`（`720p`/`1080p`）、`VTLowLatencyFrameInterpolationConfiguration(spatialScaleFactor: 2)`（`540p`/`720p`/`1080p`）与 `MetalFX HDR`（`720p→1260p`）的真机支持与单帧耗时。

- [x] **稳住 60fps VTSR 1080p、修复 120fps 队列溢出与解码前瞻音画同步 (`v0.1.0-beta.31`)**：
      - [Sources/Engine/RemoteStreamOpticalFlowWorker.swift](Sources/Engine/RemoteStreamOpticalFlowWorker.swift)：将 `OpticalFlowBudgetGuard` 阈值从 `0.92` 上调至 `0.97`（消除 38.1ms / 41.7ms = 91.4% 误降档），VTSR 连续超预算放宽至 `>100%` 连续 6 对；`canDowngradeResolution` 优先退回 720p（关闭 VTSR）保住 60fps 不直接跌回 2×，切档/重配支持复位重试 VTSR；`async let` 并行执行 4K→1080p 原帧缩放与 ANE 推理，并新增 240 对 `[remote][stage]` 分阶段耗时日志；新增 `recommendedRemoteANEQueueCap(targetFPS:maxQueued:pacerLagSeconds:)`、`recommendedDecodeLookaheadSeconds`、`effectivePacerLagSeconds`。
      - [Sources/Engine/OpticalFlowPlayerController+RemoteStream.swift](Sources/Engine/OpticalFlowPlayerController+RemoteStream.swift)、[Sources/Engine/VTOpticalFlowEngine.swift](Sources/Engine/VTOpticalFlowEngine.swift)、[Sources/UI/PlayerCoordinator.swift](Sources/UI/PlayerCoordinator.swift)：ANE 送显队列按实时 lag 与批大小动态扩容（封顶 40 帧），溢出显式计入 `dropQueueOverflowCount` (`qfull`)；开启 `isDecodeLookaheadEnabled` 前瞻取帧并折减 `effectivePacerLagSeconds`（底线 35ms），每 15s 输出 `[remote][sync]` 同步遥测。

- [x] **二期 B 受控 `FFmpegKit 9.0.2` 双核混合架构落地 (`v0.1.0-beta.37`, Build 112)**：
      - [project.yml](project.yml)、[.github/workflows/build-ios.yml](.github/workflows/build-ios.yml)、[Sources/Engine/PlaybackBackendProtocol.swift](Sources/Engine/PlaybackBackendProtocol.swift)：在 `.agents/rules/GEMINI.md` 受控规则下接入 `kingslay/FFmpegKit 9.0.2`（`Libavformat` / `Libavcodec` / `Libavutil` / `Libswresample` / `Libswscale`），CI 新增 SPM 依赖缓存与解析步骤；MP4/MOV/HLS 保持零开销 `AVFoundation` 直通，MKV/WebM/AVI/FLV/TS 及非原生魔数流自动路由或热切换至 FFmpeg 内核。
      - [Sources/Engine/FFmpegDemuxDecodeSession.swift](Sources/Engine/FFmpegDemuxDecodeSession.swift)、[Sources/Engine/FFmpegDemuxDecodeSession+MediaDecode.swift](Sources/Engine/FFmpegDemuxDecodeSession+MediaDecode.swift)、[Sources/Engine/OpticalFlowPlayerController+FFmpegBackend.swift](Sources/Engine/OpticalFlowPlayerController+FFmpegBackend.swift)、[Sources/Engine/VTOpticalFlowEngine.swift](Sources/Engine/VTOpticalFlowEngine.swift)：实现 `AV_HWDEVICE_TYPE_VIDEOTOOLBOX` 硬解优先 + `sws_scale` 软解回退、HDR10/HLG 色彩元信息透传、`swr_alloc_set_opts2` 音频重采样 + `AVAudioEngine`/`AVAudioUnitTimePitch` 变速漂移校正时钟、精确 Seek、多音轨热切换与在播在线热开关补帧，像素帧直连 ANE 光流与 Metal Anime4K/EDR 管线。
      - [Sources/Engine/SubtitleManager.swift](Sources/Engine/SubtitleManager.swift)、[Sources/UI/PlayerCoordinator.swift](Sources/UI/PlayerCoordinator.swift)、[tests/FFmpegBackendIntegrationTests.swift](tests/FFmpegBackendIntegrationTests.swift)：接入 MKV 内封 ASS/SSA/SRT/WebVTT 字幕解码与轨切换、原生流失败自动热升级至 FFmpeg 内核（`upgradeCurrentStreamToFFmpeg`）及真值解码集成 XCTest 校验。

- [x] **夸克原画直链、去发热降档、4K 超分与 PGS/16 种字幕升级 (`v0.1.0-beta.38`, Build 115)**：
      - [Sources/Engine/MediaSourceClients.swift](Sources/Engine/MediaSourceClients.swift)、[Sources/Engine/PlaybackBackendProtocol.swift](Sources/Engine/PlaybackBackendProtocol.swift)、[Sources/Engine/VTOpticalFlowEngine.swift](Sources/Engine/VTOpticalFlowEngine.swift)、[Sources/UI/PlayerDiagnosticAndSettingsSheets.swift](Sources/UI/PlayerDiagnosticAndSettingsSheets.swift)：夸克 `.mkv/.webm/.avi/.flv/.ts` 默认直选 `原画直链` 直起 `FFmpegKit` 硬解（不再强转模糊的“夸克 4K/1080P 转码流”），并新增一键「切换至 FFmpeg 内核重播」。
      - [Sources/Engine/OpticalFlowPlanningAndBudget.swift](Sources/Engine/OpticalFlowPlanningAndBudget.swift)、[Sources/Engine/RemoteStreamOpticalFlowWorker.swift](Sources/Engine/RemoteStreamOpticalFlowWorker.swift)、[Sources/Models/VideoEnhancementOptions.swift](Sources/Models/VideoEnhancementOptions.swift)、[Sources/Engine/MetalVideoEnhancer.swift](Sources/Engine/MetalVideoEnhancer.swift)、[Sources/Engine/MetalVideoEnhancer+Anime4K.swift](Sources/Engine/MetalVideoEnhancer+Anime4K.swift)、[Sources/Metal/Anime4KSuperRes.metal](Sources/Metal/Anime4KSuperRes.metal)、[Sources/Engine/SampleBufferDisplayContainerView.swift](Sources/Engine/SampleBufferDisplayContainerView.swift)：全面撤销发热/低电量自动降档与 120fps 自动稳帧降 FPS；`MetalFX` 升维至 3840×2160（120fps 2560×1440），`Anime4K` 在 <=65fps 全程满血 3-Pass 且显著强化细线收缩与边缘压实。
      - [Sources/Models/SubtitleExtraFormatParsers.swift](Sources/Models/SubtitleExtraFormatParsers.swift)、[Sources/Models/SubtitleModels.swift](Sources/Models/SubtitleModels.swift)、[Sources/Models/MediaSourceModels.swift](Sources/Models/MediaSourceModels.swift)、[Sources/Engine/SubtitleManager.swift](Sources/Engine/SubtitleManager.swift)、[Sources/Engine/SubtitleManager+Extractors.swift](Sources/Engine/SubtitleManager+Extractors.swift)、[Sources/Engine/FFmpegDemuxDecodeSession+MediaDecode.swift](Sources/Engine/FFmpegDemuxDecodeSession+MediaDecode.swift)、[Sources/UI/PlayerLibraryAndSubtitleSheets.swift](Sources/UI/PlayerLibraryAndSubtitleSheets.swift)、[Sources/Info.plist](Sources/Info.plist)：剔除 ASS `\p1` 矢量绘图代码防止乱码、修复双语/多行覆盖闪烁、打通蓝光 PGS/VobSub 图形字幕 RGBA 渲染、支持 16 种字幕格式与带语言后缀同目录自动匹配。

- [x] **二期 B 受控 `FFmpegKit 9.0.2` 双核混合架构落地 (`v0.1.0-beta.37`, Build 112)**：
      - CI Run `46878975515` (`1c5a546`) 全绿 95/95，交付 `dist/GlassMPV-0.1.0-beta.37-b112-unsigned.ipa`。

- [x] **修复 MKV 原画直链卡死、超分控件显隐卡顿与高刷帧率波动 (`v0.1.0-beta.39`, Build 116)**：
      - [Sources/Engine/MP4HEV1StreamPatcher.swift](Sources/Engine/MP4HEV1StreamPatcher.swift)、[Sources/Engine/LocalHTTPStreamProxy.swift](Sources/Engine/LocalHTTPStreamProxy.swift)、[Sources/Engine/OpticalFlowPlayerController+FFmpegBackend.swift](Sources/Engine/OpticalFlowPlayerController+FFmpegBackend.swift)、[Sources/Engine/FFmpegDemuxDecodeSession.swift](Sources/Engine/FFmpegDemuxDecodeSession.swift)：修复 `parseTopBoxHeaderResult` 对 MKV EBML 文件头误判等待并吞流死锁，非 MP4 头立即转入 `.passthrough`，FFmpeg 路由显式 `enableMP4HEV1Patch: false` 直通并收敛 `probesize=2MB/rw_timeout=10s`。
      - [Sources/Models/VideoEnhancementOptions.swift](Sources/Models/VideoEnhancementOptions.swift)、[Sources/Engine/MetalVideoEnhancer.swift](Sources/Engine/MetalVideoEnhancer.swift)、[Sources/UI/LiquidGlassPlayerView.swift](Sources/UI/LiquidGlassPlayerView.swift)：`drawableCappedUpscaleBudget` 按物理 drawable 封顶（iPhone 1080p 精控至 `2560×1440`），`recommendedMaxInFlightDrawables` 为 HUD 动画/超分留出 Drawable 余量，`playerHUDOverlay` 常驻 `.opacity` 显隐消除重建卡顿。
      - [Sources/Engine/SampleBufferDisplayContainerView.swift](Sources/Engine/SampleBufferDisplayContainerView.swift)、[Sources/Engine/VTOpticalFlowEngine.swift](Sources/Engine/VTOpticalFlowEngine.swift)：`UIUpdateLink` 激活期间自动暂停冗余 `CADisplayLink`，并在 Metal 直绘激活时跳过每帧冗余 `pulseProMotionCommit` 提交。

- [x] **根治 FFmpegKit 4K TrueHD Atmos 音画双卡、时钟超前丢帧与 10-bit 内存膨胀 (`v0.1.0-beta.40`, Build 118)**：
      - [Sources/Engine/FFmpegAudioCoalescer.swift](Sources/Engine/FFmpegAudioCoalescer.swift)、[Sources/Engine/FFmpegDemuxDecodeSession.swift](Sources/Engine/FFmpegDemuxDecodeSession.swift)、[Sources/Engine/FFmpegDemuxDecodeSession+MediaDecode.swift](Sources/Engine/FFmpegDemuxDecodeSession+MediaDecode.swift)、[Sources/Engine/OpticalFlowPlayerController+FFmpegBackend.swift](Sources/Engine/OpticalFlowPlayerController+FFmpegBackend.swift)：将 40 采样/0.833ms TrueHD 微帧聚合为 40ms（1920 采样）纯异步投递，改用 `.dataPlayedBack`（`endPTS`）修正时钟与 `1.0×` 旁路 `AVAudioUnitTimePitch`、首帧后再锚定主时钟、多闲置流 `AVDISCARD_ALL` 与硬解 `thread_count = 2`。

- [x] **Infuse/mpv 级三线程解耦流水线与零驱逐视频背压 (`v0.1.0-beta.41`, Build 124)**：
      - [Sources/Engine/FFmpegPacketQueues.swift](Sources/Engine/FFmpegPacketQueues.swift)、[Sources/Engine/FFmpegDemuxDecodeSession+Workers.swift](Sources/Engine/FFmpegDemuxDecodeSession+Workers.swift)、[Sources/Engine/FFmpegDemuxDecodeSession.swift](Sources/Engine/FFmpegDemuxDecodeSession.swift)、[Sources/Engine/FFmpegDemuxDecodeSession+MediaDecode.swift](Sources/Engine/FFmpegDemuxDecodeSession+MediaDecode.swift)、[Sources/Engine/OpticalFlowPlayerController+FFmpegBackend.swift](Sources/Engine/OpticalFlowPlayerController+FFmpegBackend.swift)、[Sources/Engine/ProxyUpstreamRelays.swift](Sources/Engine/ProxyUpstreamRelays.swift)：拆分为 `demux` / `videoDecode` / `audioDecode` 三线程 + 有界环形压缩包队列（`120包/24MB` 视频、`3,600包/8MB` 音频）；`canAcceptMoreVideoFrames` 零驱逐等待（队列保底 8~10、兜底 16），消除 `q=6` 提前挤毁未播帧导致定格的问题；新增 `setAudioStarved` 断流冻结时钟，代理 `prefetchAheadCount` 提至 8MB。
