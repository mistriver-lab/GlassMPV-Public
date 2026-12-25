import Foundation

struct ReleaseNoteEntry: Identifiable, Sendable {
    let version: String
    let date: String
    let highlights: [String]

    var id: String { version }
}

enum AppReleaseInfo {
    static let releaseTag = "0.1.0-beta.80"

    static var shortVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.1.0"
    }

    static var buildNumber: String {
        Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
    }

    static var displayVersion: String {
        "v\(releaseTag) (Build \(buildNumber))"
    }

    static let changelog: [ReleaseNoteEntry] = [
        ReleaseNoteEntry(version: "v0.1.0-beta.80", date: "2026-12-25", highlights: ["iPad Pro 11 寸满血补帧输出分辨率解耦与 ANE 冷编译防误杀 (`RemoteStreamOpticalFlowWorker` + `OpticalFlowPlanningAndBudget` + `SampleBufferDisplayContainerView` + `VideoEnhancementOptions`)：剔除必触发 -19730 拒收的 2304/1536/1440 非标假档，iPad 本地与远程 2×/60fps/120fps 全档解锁标准 16:9 1080p/[LB1080]/[LB720] 与 VTSR 2.0× 真 2K (2560×1440 -> 1080p 双级回退)；新增切档/升档/VTSR 冷编译预热豁免窗防止 0.5s 尖峰误杀；高刷画布解锁 2388/2420px 原生 Retina 并按 ~10:7 屏真实有效视频视口点对点约束 MetalFX"]),
        ReleaseNoteEntry(version: "v0.1.0-beta.79", date: "2026-12-23", highlights: ["优化夸克 4K 直链抗限速并发预取与暂停大缓存 (`ProxyUpstreamRelays` + `FFmpegPacketQueues`)：按设备物理内存分级扩容代理缓存池（≥5.5GB 设备扩至 160MB 缓存池 / 120MB 前瞻），实时播放预取并发槽位由 2 路提升至 4~6 路；收敛 FFmpegRebufferGate 阶梯恢复阈值（stall>=5 从 3.0s/72 包封顶降至 1.5s/45 包）缩短卡顿恢复等待"]),
        ReleaseNoteEntry(version: "v0.1.0-beta.78", date: "2026-12-18", highlights: ["修复谷歌云盘假活登录按钮并新增多方式登录与账号切换 (`GoogleDriveSourceFormSection` + `GoogleDriveClient+OAuth` + `CloudMediaLibraryView`)：新增免建项目的 Google 官方授权页「快捷登录」（一键打开选号 + 剪贴板一键粘贴登录）、自动记住 Client ID 的「OAuth 一键登录」（启用 `select_account` 强制切号）及 `rclone`/JSON 令牌导入；云盘浏览页顶部新增「切换账号」菜单并支持同邮箱重新授权自动去重更新"]),
        ReleaseNoteEntry(version: "v0.1.0-beta.77", date: "2026-12-18", highlights: ["新增原生谷歌云盘 (Google Drive API v3) 片源入口与完整播放闭环 (`GoogleDriveClient` + `CloudMediaLibraryView` + `SubtitleManager` + `PlayerCoordinator`)：与夸克网盘同级展示于首页片源直达与添加片源面板，支持 iOS 原生 `ASWebAuthenticationSession` OAuth 2.0 + PKCE 一键登录、Refresh Token 自动续期、手动令牌导入、我的云端硬盘/与我共享/共享云端硬盘浏览、原画直链流式播放、外挂字幕自动匹配、观看历史续播与离线缓存"]),
        ReleaseNoteEntry(version: "v0.1.0-beta.76", date: "2026-12-18", highlights: ["根治起播/快拖音画不同步定格与 1.5× 倍速补帧误旁路 (`FFmpegDemuxDecodeSession` + `RemoteStreamOpticalFlowWorker` + `OpticalFlowPlanningAndBudget`)：新增两阶段 `seekGeneration` 全链路围栏彻底隔离快拖旧帧；新增 A/V 起播同步双闸门（1.8s 超时兜底）禁止音频抢跑推时钟；将倍速旁路阈值上调至 1.95×/58fps 并新增 `speedCappedTargetTier` 封顶保护，保留 24/30fps @ 1.5× 实时补帧"]),
        ReleaseNoteEntry(version: "v0.1.0-beta.75", date: "2026-12-14", highlights: ["优化限速再缓冲恢复、2×→1×/Seek 冷却豁免窗与倍速直通池回收 (`FFmpegPacketQueues` + `FFmpegAudioCoalescer` + `RemoteStreamOpticalFlowWorker`)：放宽暂停预缓存 `mem-guard` 水位至 1150/680MB 并抬升限速再缓冲阈值与音频背压放行防死锁；新增 2×→1×(3.0s)/Seek(2.5s)/StallGap(2.0s) `renderBusy` 冷却豁免窗与 1.0s 持续跨度门控；2× 原画直通挂载 `autoreleasepool` 并定期/高水位清理多余缓冲池"]),
        ReleaseNoteEntry(version: "v0.1.0-beta.74", date: "2026-12-12", highlights: ["根治长程播放内存爬升、GPU 降档 VTSR 反弹、2× 边界误降档与前台恢复倒退 6.8 秒 (`RemoteStreamOpticalFlowWorker` + `FFmpegDemuxDecodeSession` + `MetalVideoEnhancer`)：为全链路 `CVPixelBufferPool` 启用 3 秒老化上限并每 240 对定期 `flushExcessPixelBufferPools`；GPU 渲染拥堵降档时同步禁用 VTSR 防止画幅反弹回 1080p，且在 2× 倍速期间屏蔽并清零拥堵计数；新增 `FFmpegSeekPrerollPolicy` 精准跳过关键帧前置帧，消除切后台返回前台时的进度回退"]),
        ReleaseNoteEntry(
            version: "v0.1.0-beta.73",
            date: "2026-12-12",
            highlights: [
                "根治消息弹窗卡死与全面体验修复 (`PlayerCoordinator+PictureInPicture` + `RemoteStreamOpticalFlowWorker` + `CloudOfflineDownloader` + `CloudMediaLibraryView`)：移除 `willResignActive` 误切 Metal/flush 渲染管线导致的弹窗爆卡与卡死；3 秒滑动窗口加速 GPU `busy` 拥堵降档；修复网格/首页下拉刷新；升级支持实时进度与取消的大文件离线下载器"
            ]
        ),
        ReleaseNoteEntry(
            version: "v0.1.0-beta.72",
            date: "2026-12-12",
            highlights: [
                "彻底移除残留温控画质回升拦截并消除 2×/60fps MetalFX HDR 掉帧延迟锁死 (`RemoteStreamOpticalFlowWorker+Sessions` + `OpticalFlowSchedulingAndPacing` + `MetalVideoEnhancer`)：取消 `shouldAttemptResolutionUpgrade` 中的 `thermalState == .nominal` 限制，确保温热时仍可自动回升分辨率；为 `2×`/`60fps` 开启 `80ms` 平滑单帧泄压 (`recommendedGentleCatchupLagSeconds`) 防止 `avDelta` 锁死 -140ms；重型 MetalFX/超分管线回归双缓冲 (`2` in-flight drawables) 消除 `busy` 抢占"
            ]
        ),
        ReleaseNoteEntry(
            version: "v0.1.0-beta.71",
            date: "2026-12-12",
            highlights: [
                "根治夸克 4K 小 Range 绕过缓存与单块下载卡死 (`LocalHTTPStreamProxy` + `ProxyUpstreamRelays`)：将所有非 2 字节探针的 Range 请求统一纳入 `ProxyRouteChunkCache` 零延迟复用，避免音频/小块 Range 跌落直连遭遇冷建连与限速；为 `UpstreamChunkFetchTask` 新增 4.0s 停滞看门狗与超时收紧（8s/10s），断流立即自动重试并补齐直传诊断标签"
            ]
        ),
        ReleaseNoteEntry(
            version: "v0.1.0-beta.70",
            date: "2026-12-12",
            highlights: [
                "根治夸克 4K 多路并发缓存抖动与缓冲恢复误降分辨率 (`ProxyUpstreamRelays` + `ProxyParallelChunkedRelay` + `RemoteStreamOpticalFlowWorker`)：为每路主连接登记独立锚点与自适应收束 `effectivePrefetchAhead`、统一 `handleFetchFinished` 保护窗防热块互踢、有实时需求时节流预取并发优先保障播放流、新增 `relays=[start->cur/end]` 诊断，并在 >1.5s 卡顿/画中画恢复后自动重置光流预算窗口防止误降 864p"
            ]
        ),
        ReleaseNoteEntry(
            version: "v0.1.0-beta.69",
            date: "2026-12-12",
            highlights: [
                "根治夸克 4K 缓存卡顿与切流 HLS 400 (`ProxyUpstreamRelays` + `LocalHTTPStreamProxy`)：隔离短 Range 尾读避免驱逐主播放流分块缓存、为 `ParallelChunkedStreamRelay` 挂接客户端断连主动取消防止带宽空转、放宽单块拉取超时至 15s，并为 HLS 分片 400/403 新增补参 + 裸头二阶重试",
                "修复补帧/超分/倍速联动状态与 4K 直绘门控 (`PlaybackTelemetry` + `VideoEnhancementOptions` + `MetalVideoEnhancer`)：`InterpolationVerdict` 新增 `.speedBypassed` 消除 1.5×/2× 倍速直通误报「ANE预热中」；原生 4K 直绘叠加「低清超分」时自动收敛为轻量「4K原生护航直绘」避免无效高开销去糊"
            ]
        ),
        ReleaseNoteEntry(
            version: "v0.1.0-beta.68",
            date: "2026-12-07",
            highlights: [
                "iPad 11 寸/大屏 2K ANE 清晰度适配 (`RemoteOpticalFlowBudgetPlanner` + `RemoteStreamOpticalFlowWorker`)：为短边 >=1480 且长边 >=2200 的 iPad 屏幕在 2× 档解锁 `2304×1296` 原生高分输入，并新增算力长期富余（<52% 预算连续 60 对且温控正常）自动升档恢复机制，避免锁死 720p"
            ]
        ),
        ReleaseNoteEntry(
            version: "v0.1.0-beta.67",
            date: "2026-12-07",
            highlights: [
                "根治 PGS 图形字幕在高缓冲下时隐时现 (`SubtitleManager` + `CachedBitmapSubtitleImageView`)：改用真实播放进度 `lastDisplayMediaTime` 作为淘汰锚点（防止超前 75s demux 预读误删当前字幕），并常驻图形字幕视图消除间隙重建抖动"
            ]
        ),
        ReleaseNoteEntry(
            version: "v0.1.0-beta.66",
            date: "2026-12-07",
            highlights: [
                "消除锁屏/退后台回切重复 Seek 与冗余 `[bg]` 日志（`OpticalFlowPlayerController+PlaybackAndPiP`）：由 `FFmpegPlaybackStateMachine.returnToForeground` 唯一触发 `onVideoDecoderNeedsResync` 单次重同步，缩短回切恢复卡顿",
                "修复停播后 `Self Check` 4K 超分门控状态误判（`PlayerCoordinator+Diagnostics`）：停播时复用 `lastSessionSummary.is4KGated`"
            ]
        ),
        ReleaseNoteEntry(
            version: "v0.1.0-beta.65",
            date: "2026-12-07",
            highlights: [
                "阶段 3 交互状态机收口 (`PlayerInteractionStateMachine`)：将倍速长按、暂停、后台挂起、PiP 与音频断开的跨态竞争统一收敛至纯值类型 `Sendable` 状态机",
                "协调器模块化拆解 (`PlayerCoordinator`)：拆分为云盘切流、观看历史与诊断遥测 3 个聚焦扩展文件，主文件瘦身至 <900 行并收紧行高棘轮门禁"
            ]
        ),
        ReleaseNoteEntry(
            version: "v0.1.0-beta.64",
            date: "2026-12-07",
            highlights: [
                "阶段 2 生命周期状态机收口 (`FFmpegPlaybackStateMachine`)：统一收拢播放/暂停/预缓冲/饥饿/后台挂起/恢复态至唯一纯状态机 `reduce(_ event:)`，消除交叉状态死锁",
                "系统硬件与音频中断全自愈闭环：新增 `AVAudioEngineConfigurationChange`（耳机/蓝牙路由切换）与 `mediaServicesWereResetNotification` 监听及引擎自动重建重同步"
            ]
        ),
        ReleaseNoteEntry(
            version: "v0.1.0-beta.63",
            date: "2026-12-06",
            highlights: [
                "阶段 1 工程防护加固：新增本地静态门禁与云端 `RegressionGuardrailTests` 模拟器实渲染/故障注入单测（覆盖顶栏防挤压、PGS 首帧实绘、暂停饥饿与后台 `VideoToolbox` 重建、长按 2× 不降清）",
                "诊断日志优化 (`DiagnosticLogExporter` + `PlayerCoordinator+CrashBlackbox`)：连续 `已暂停` 遥测自动折叠，崩溃黑盒后置并限幅 `8,000` 字防截断当前光流日志"
            ]
        ),
        ReleaseNoteEntry(
            version: "v0.1.0-beta.62",
            date: "2026-12-06",
            highlights: [
                "根治锁屏/后台回切“声音播放画面定格卡死” (`FFmpegDemuxDecodeSession` + `PlaybackAndPiP`)：非 PiP 后台自动挂起视频解码、前台恢复重建 `VideoToolbox` 会话并按音频时钟重同步；连续硬件解码报错亦自动重建自愈",
                "冻结长按 2× 临时倍速期间 ANE 分辨率降档 (`RemoteStreamOpticalFlowWorker` + `PlayerCoordinator`)，消除短暂快进触发 1080p->652p 永久降清与重建卡顿；并为深色模式设置页及抽屉 Toggle 恢复 `.tint(.green)` 清晰对比"
            ]
        ),
        ReleaseNoteEntry(
            version: "v0.1.0-beta.61",
            date: "2026-12-06",
            highlights: [
                "根治暂停后偶发需连点多次才恢复播放问题（UI 层）：移除 `PlayerMotion.playerGlass` 默认 `.interactive()` 抢占点击事件，去除中央播控外层 `GlassEffectContainer` 合并热区，扩大播放/暂停按钮透明热区并固定 `.allowsHitTesting(false)` 防提示条遮挡",
                "根治暂停恢复底层卡死（引擎层）：解除 `FFmpegDemuxDecodeSession` 恢复播放时遗留 `isAudioStarved` 与初始预缓冲互锁、唤醒前主动激活 `AVAudioSession` 并重建失败的 `AVAudioEngine`、同步即时脉冲唤醒 `UIUpdateLink`"
            ]
        ),
        ReleaseNoteEntry(
            version: "v0.1.0-beta.60",
            date: "2026-12-06",
            highlights: [
                "彻底根治《驯龙高手》等 MKV 内封 PGS 图形字幕隐身与回归问题 (`PlayerThumbnailAndSubtitleHelpers` + `FFmpegDemuxDecodeSession+MediaDecode`)：将 `CachedBitmapSubtitleImageView` 的空 `Group` 替换为常驻 `ZStack` 修复 SwiftUI 吞掉首帧 `.onAppear`/`.onChange`",
                "补齐 `ctx.pointee.pkt_timebase = st.pointee.time_base` 与 `sub.pts = AV_NOPTS_VALUE` 显式初始化，恢复 `pkt.pts` 优先并修正 `end_display_time` 相对基准与 `UINT32_MAX` 防护 (`FFmpegSubtitleTimingPolicy`)"
            ]
        ),
        ReleaseNoteEntry(
            version: "v0.1.0-beta.59",
            date: "2026-12-06",
            highlights: [
                "根治蓝光 MKV 内封 PGS 图形字幕时隐时现问题 (`FFmpegDemuxDecodeSession` + `SubtitleManager` + `SubtitleExtraFormatParsers`)：优先读取 `sub.pts`、放宽无 duration 图形字幕兜底时长至 15s、保护同时间戳分段包不被误截断，并将 PGS 位图滑窗从 48 帧扩至 160 帧",
                "根治画中画（PiP）长播内存线性上涨问题 (`OpticalFlowPlayerController+PlaybackAndPiP` + `VTOpticalFlowEngine`)：退出 PiP 时立即 flush `AVSampleBufferDisplayLayer` 渲染缓冲，并在 PiP 长播期间每 60 秒执行一次无感 flush 防止缓冲累积"
            ]
        ),
        ReleaseNoteEntry(
            version: "v0.1.0-beta.58",
            date: "2026-12-06",
            highlights: [
                "修复播放界面长视频标题挤压右上角时间/电量胶囊导致竖排折行畸形的问题 (`LiquidGlassPlayerView` + `CinemaPlayerComponents` + `PlayerHUDComponents`)",
                "消除 `2×` 补帧模式下切换画质预设时的无谓 ANE 会话重建，消除切换瞬间的 4 秒掉帧抖动与双份内存叠加 (`RemoteStreamOpticalFlowWorker`)",
                "收紧 `2×` 模式 FFmpeg Pacer Lag 至 20–38ms 并保障最小解码前瞻，将常态音画偏移 `avDelta` 从 ~-60ms 压入黄金同步区"
            ]
        ),
        ReleaseNoteEntry(version: "v0.1.0-beta.57", date: "2026-12-04", highlights: [
            "合并顶栏 `...` 与底栏齿轮为唯一右侧半屏设置抽屉，倍速升级为横向药丸条，新增「画质与音效」抽屉与 4 档影院 EQ",
            "超分按场景拆分为 2D/3D 动画/真人/科幻；收紧 FFmpeg 包队列与 `520MB` 缓存水线降低内存"
        ]),
        ReleaseNoteEntry(version: "v0.1.0-beta.56", date: "2026-12-04", highlights: [
            "恢复 60/120fps 默认稳帧分辨率阶梯（720p/540p/480p），并将强制 2× 高清开关收归实验室",
            "对标 Apple TV 重塑夸克网盘与首页海报网格 (`CloudMediaGridCard`)；全量清除 `.shadow(` 并统一 iOS 26 Liquid Glass"
        ]),
        ReleaseNoteEntry(version: "v0.1.0-beta.55", date: "2026-12-04", highlights: [
            "消除设置与菜单滑动卡顿（解除整树高频 `@ObservedObject`）；60/120fps 默认沿用 2× 高清阶梯并将旧档收归实验室",
            "夸克网盘目录浏览优化：目录内存缓存、自动滚动胶囊面包屑、排序/筛选与一键「继续浏览上次目录」"
        ]),
        ReleaseNoteEntry(version: "v0.1.0-beta.54", date: "2026-12-04", highlights: [
            "UI 入口重组（顶栏菜单 / 统一抽屉）+ 叶子视图拆分消除高频重绘 + 系统 Liquid Glass + 首页离线扫描异步化",
            "统一 `PlayerMotion` 动效与 Reduce Motion 降级，移除 `.shadow` 改用 0.8pt 描边，首页升级 iOS 26 `Tab`"
        ]),
        ReleaseNoteEntry(version: "v0.1.0-beta.53", date: "2026-12-04", highlights: [
            "根治 `2× -> 120fps` 偶发 `SIGSEGV`（单消费串行化）；新增 `(960×540, 854×480)` 120fps 降阶梯与 Anime4K 前置提速",
            "修复画中画小窗字幕模糊光晕 (`PiPSubtitleCompositor`) 并完善 MKV 多音轨/字幕热切换与多区域 PGS 合成"
        ]),
        ReleaseNoteEntry(version: "v0.1.0-beta.52", date: "2026-12-03", highlights: [
            "解锁三缓冲 GPU 并发 (`recommendedMaxInFlightDrawables = 3`)；4K 并发分块升至 `2MB` 并瘦身音频队列降内存",
            "底栏新增音轨直切与 `ViewThatFits` 自适应，高刷自动切轻量 HUD 玻璃"
        ]),
        ReleaseNoteEntry(
            version: "v0.1.0-beta.51",
            date: "2026-12-03",
            highlights: [
                "根治 Seek/倍速内存暴涨至 1GB+ 与反复重升超预算过热 (`RemoteStreamOpticalFlowWorker` + `VTOpticalFlowEngine` + `MetalVideoEnhancer`)：Seek/时钟跳变 `reset()` 改为轻量刷新队列，不再销毁重建 `VTFrameProcessor`/`CVPixelBufferPool` 也不重置已降档的安全分辨率（消除 2.0× 快进后反复打回 `1080p` 超预算致 `therm=过热`），并引入会话单调内部 PTS 兼容任意回跳",
                "收紧全链路缓冲与退回首页内存回收：`AVPlayerItem.preferredForwardBufferDuration` 下调至 `35s`，`ProxyUpstreamSessionPool` 禁用内存 `URLCache`，`CVPixelBufferPoolFlush` 与 `autoreleasepool` 清理核心缓冲滞留；退回首页 `stop()` 主动取消资产加载并释放 `MetalVideoEnhancer` 与 `URLCache`",
                "修复《驯龙高手》等 MKV 切换字幕失效与 PGS 图形字幕被提前抹零 (`FFmpegSubtitlePacketCache` + `FFmpegDemuxDecodeSession` + `SubtitleManager`)：保留内封字幕流不丢包并缓存近期 96 包压缩窗口（切换即重放秒出），将 PGS 图形字幕从单帧覆盖升级为时间滑窗队列，且不再因异步目录扫描覆盖手动字幕选择",
                "净化一键诊断导出与黑匣子清理 (`PlayerCoordinator+CrashBlackbox` + `PlayerDiagnosticAndSettingsSheets`)：仅本次启动命中异常时才顶置拼入黑匣子报告，避免历史旧版本崩溃文件干扰正常日志，并在日志中心新增「清空历史闪退档案」按钮"
            ]
        ),
        ReleaseNoteEntry(
            version: "v0.1.0-beta.50",
            date: "2026-12-03",
            highlights: [
                "画中画原生内嵌实时字幕合成 (`PiPSubtitleCompositor` + `OpticalFlowPlayerController+PlaybackAndPiP`)：在小窗/后台停用 Metal 期间自动将文本与图形 PGS 字幕通过缓存纯 CPU 合成器以 <0.5ms 叠加进 `AVSampleBufferDisplayLayer` 视频帧（原生兼容 NV12 / 10-bit P010 HDR10 / BGRA），彻底解决画中画无字幕问题且零后台 GPU 崩溃风险",
                "修复画中画回到 App 停顿与无法自动回切全屏播放 (`PictureInPictureCoordinator` + `PlayerCoordinator+PictureInPicture`)：新增 `isRestoringUserInterface` 护栏防止点击小窗还原按钮时在 `.inactive` 瞬态误触发 `pause()`；从后台点按桌面 App 图标回切时自动调用 `stopForForegroundReturn()` 退出悬浮窗并无缝续播全屏画面与音频",
                "根治 Big5/多语言外挂与 MKV 内封字幕初读乱码 (`SubtitleEncodingAndConversion` + `SubtitleManager`)：在编码评分中引入高频简体/繁体汉字与中文标点加权（解决 Big5 被 `.gb18030` 加分抢占为生僻乱码汉字的问题）并支持奇数尾部 BOM-less UTF-16；切新片时自动重置手动编码锁回 `.auto`，并允许同目录云端匹配字幕自动取代 FFmpeg 默认内封兜底轨"
            ]
        ),
        ReleaseNoteEntry(
            version: "v0.1.0-beta.49",
            date: "2026-12-03",
            highlights: [
                "取消一切温控降档与强制缩分辨率 (`VideoEnhancementOptions` + `MetalVideoEnhancer`)：全温域（含 `.serious`/`.critical`）均满血维持 `MetalFX` 空间超分、Metal 画质增强与 `48/60/120Hz` ANE 光流补帧，彻底告别发热悄悄降糊",
                "物理视口精确像素封顶 (`viewportMatchedUpscaleBudget`)：按屏幕真实显示尺寸（如 iPhone Pro Max 2796×1290 下 1080p→2292×1290 1:1 匹配 OLED 物理行）消除 `2560×1440` 超屏幕像素空算，人眼观感零损失的前提下直接削减 ~20% GPU 与显存带宽热量",
                "消除 MetalFX 后级双倍锐化叠层与 Shader 邻域冗余读取 (`postMetalFXBalancedParameters` + `VideoEnhancer.metal`)：MetalFX 后彻底关闭 `deblur` 避免光晕并裁剪微放大下的 5/9-tap 邻域纹理读取，新增 1-tap `applyClarityFastH` 直通快速路径大幅压低持续功耗与温度"
            ]
        ),
        ReleaseNoteEntry(
            version: "v0.1.0-beta.48",
            date: "2026-12-03",
            highlights: [
                "重塑播放器 Liquid Glass 交互视觉与层级秩序 (`PlayerGestureOverlay` + `PlayerControlDrawers` + `LiquidGlassPlayerView` + `PlayerUnifiedSettingsSheet`)：亮度（左）与音量（右）手势切换为屏幕两侧竖向液态玻璃胶囊，长按倍速升级为液态玻璃胶囊；顶栏移除参数大胶囊并改用清爽 `(i)` 切换圆钮控制参数面板；底栏新增 `SpeedPresetStrip` 可折叠倍速抽屉（`0.5×–2.5×`），并移除冗余的「2× 超分」开关；`waveform.path.ecg` 运行日志入口严格收拢至设置页内部",
                "根治超分误触发规则与温控发热机制 (`MetalVideoEnhancer` + `VideoEnhancementPlanner`)：修复 `1920×816` 2.35:1 4K 超宽屏 ANE 降采样帧在原画模式误触自动 MetalFX 的问题（仅真实 `<1000p` 低清降采样自动启用）；恢复 `effectiveUpscaleBudget` 发热收敛策略（`.serious` 封顶 1080p、`.critical` 收束高帧超分），并新增冗余放大旁路与高帧超分后片元参数裁剪以显著降温",
                "修复外挂与 MKV 内封中文字幕乱码 (`SubtitleEncodingAndConversion` + `SubtitleParser` + `FFmpegDemuxDecodeSession`)：新增高纯度 UTF-8 坏字节容错与 BOM-less UTF-16 探测、改用自动多编码识别解码 FFmpeg `rect.ass`/`rect.text`，精准区分 `Dialogue:` 9 逗号与 `ReadOrder` 8 逗号事件头并规范 PGS 位图 1080p 画布兜底"
            ]
        ),
        ReleaseNoteEntry(
            version: "v0.1.0-beta.47",
            date: "2026-12-03",
            highlights: [
                "新增系统级「后台画中画小窗」播放 (`PictureInPictureCoordinator` + `AVPictureInPictureController` + `SampleBufferDisplayContainerView`)：右上角顶栏与设置面板支持一键切换悬浮小窗，支持「切后台自动开启小窗」及小窗内暂停/继续/快进退 15s/恢复全屏；切小窗与退后台期间自动平滑移交至 `AVSampleBufferDisplayLayer` 直绘与后台定时器驱动，彻底避免 Metal 后台崩溃并支持三内核全格式无缝小窗续播",
                "重绘顶部「Liquid Glass」亮度/音量滑动调节指示器 (`PlayerGestureOverlay`)：由居中黑底旧卡片升级为位于顶部安全区上方的悬浮液态玻璃胶囊（图标渐变光晕 + 顺滑梯度进度条 + 等宽数值），调节过程不再遮挡字幕与画面主体",
                "根治 `beta.46` 实机日志两大隐患 — `1.5×/2.0×` 高倍速卡顿掉帧与 `spatial2x` `-19730` 报错循环 (`OpticalFlowPlanningAndBudget` + `RemoteStreamOpticalFlowWorker`)：`UIUpdateLink`/队列/Pacer 宽限期与墙钟预算按倍速联动放开 `120Hz` 刷新（消除 25fps×2×@1.5× 锁 60Hz 引发的每秒 15 帧 `drop(late=27986)` 与 `avDelta=-156.9ms`）；硬件不支持 `spatialScaleFactor: 2` 时首帧即熔断回退标准 ANE 光流并同步关闭 UI 开关，消除重复 `Processor is not initialized` 告警"
            ]
        ),
        ReleaseNoteEntry(
            version: "v0.1.0-beta.46",
            date: "2026-12-03",
            highlights: [
                "全链路视频分辨率与超分执行方清晰透出 (`PlaybackHUDMetrics.resolveResolutionChainSummary` + `MetalVideoEnhancer`)：左上角展开 HUD 与诊断日志完整显示 `原片 → 降采(ANE) → 超分器(MetalFX / Apple VTSR / ANE 2× / Anime4K) → 目标分辨率`，`Anime4K` 不再覆盖擦除前置 `MetalFX/Bicubic` 超分来源",
                "精简播放器右上角顶栏按钮 (`LiquidGlassPlayerView` + `PlayerUnifiedSettingsSheet`)：顶栏右上角收束为「时钟电量 + 旋转 + 技术参数角标」，将铺满比例与运行日志中心收拢至长按技术角标快捷菜单与设置面板顶栏",
                "根治 `beta.45` 云端 4K MKV `bufStalls=9` 锯齿卡顿与起播冻结 (`FFmpegRebufferGate` + `FFmpegBackpressurePolicy` + `ProxyUpstreamRelays`)：音频高水位扩至 `1.2s–1.5s`、新增起播/Seek `0.4s` 音频预攒闸门与连续卡顿自适应滞回、`isRebuffering` 期间不再冻结视频预解码，并将本地代理预取并发限流为有序 `4` 路窗口；同时释放闲置 `Anime4K` FP16 纹理并优化 Pass 1 整数像素直读"
            ]
        ),
        ReleaseNoteEntry(
            version: "v0.1.0-beta.45",
            date: "2026-12-03",
            highlights: [
                "根治 `beta.44` 黑匣子捕获的 `SIGBUS (10)` 开播闪退（`FFmpegDemuxDecodeSession.runDemuxLoop` 首包触发 `emitBufferedProgress` 局部逃逸闭包 Release `-O` 特化越界）：彻底移除该局部可变捕获闭包，替换为纯值类型 `FFmpegDemuxBufferProgressTracker` 与普通实例方法，并增加 `streamsPtr` 索引边界校验"
            ]
        ),
        ReleaseNoteEntry(
            version: "v0.1.0-beta.44",
            date: "2026-12-03",
            highlights: [
                "上线防闪退「飞行黑匣子 + 崩溃现场归档」(`CrashBlackboxRecorder`)：全链路播放/UI/遥测面包屑实时落盘至 `Documents/CrashLogs/`（同步暴露于系统「文件」App），并挂载 `NSSetUncaughtExceptionHandler` 与无堆分配 POSIX 信号处理器（`SIGABRT`/`SIGSEGV`/`SIGBUS`/`SIGILL`/`SIGTRAP`）及 `active-session.marker` Jetsam 强杀识别；二次启动后首页顶部直接弹出橙色告警横幅与运行日志顶置一键复制/导出入口",
                "根治 `beta.43` 潜在闪退风险 1 — `AVAudioEngine.isRunning` 安全护栏：新增 `safePlayAudioNodeIfRunning()`，杜绝系统音频路由中断/引擎未启状态下调用 `audioPlayerNode.play()` 抛出未捕获 `NSException` 闪退",
                "根治 `beta.43` 潜在闪退风险 2 — iOS Jetsam 内存护栏：将高内存机型暂停预缓存池精准收束至 `128MB` 视频 + `32MB` 音频（<6GB 机型 `72MB + 20MB`），并新增 `850MB`（<6GB `580MB`）实时内存水位刹车与系统 `didReceiveMemoryWarning` 联动响应"
            ]
        ),
        ReleaseNoteEntry(
            version: "v0.1.0-beta.43",
            date: "2026-12-03",
            highlights: [
                "消除 `2×` 补帧叠加 MetalFX HDR 时的 GPU `busy=170` 丢帧（36~41fps 回落）：非 HUD 动画期间将 `MetalVideoEnhancer.recommendedMaxInFlightDrawables` 放开至双缓冲 `2`，稳锁 `48.0fps` 满帧率输出",
                "上线夸克网盘级深度暂停后台缓存与 3 层次级缓存进度条：按真机物理内存动态扩容 FFmpeg 压缩缓冲池（≥6GB 机型达 `240MB` 视频 + `64MB` 音频），本地代理升至 `12` 并发与 `12MB` 预取窗，AVPlayer 远程缓冲升至 `120s`；重绘 `CinemaScrubBar` 为清晰白底灰透次级缓存轨 + 青蓝主进度轨",
                "新增 FFmpeg 断流滞回恢复门控（`FFmpegRebufferGate`）并接入 `isRemoteBuffering` / `bufStalls` 遥测：音频饿死时自动暂停等待重新攒够 `0.5s` 音频与 `18` 包视频再恢复，告别 `q=0` 高频碎卡"
            ]
        ),
        ReleaseNoteEntry(
            version: "v0.1.0-beta.42",
            date: "2026-12-03",
            highlights: [
                "根治 FFmpeg + ANE 补帧「q=13 / qfull=1038 队头驱逐活锁」：为 `canAcceptMoreVideoFrames` 补齐 `worker.pendingInputCountSnapshot() < 2` 与 `highWater` 双级背压门控，对齐 FFmpeg 前瞻解码量与 `effectiveLag`（音画延迟收敛至 ±35ms），并在 `OpticalFlowFramePacer.enqueueWithHeadPreservation` 拒绝挤掉未过期队头帧，彻底消除 14 秒送显冻结与 `drop(in)/drop(qfull)` 卡顿",
                "支持暂停态默认后台继续缓存并实时联动进度条：扩容 FFmpeg 压缩缓冲池（视频 `1,500包/72MB`、音频 `36,000包/24MB`），暂停期间持续拉流解封装直至队列水位蓄满，并通过 `FFmpegBufferedProgressCalculator` 与 `AVPlayerItem.loadedTimeRanges` KVO 实时推高 `bufferedDurationSeconds`",
                "升级进度条缓存可视化 (`CinemaScrubBar`)：采用白青渐变缓冲轨与平滑过渡动画，在长视频小幅预缓存时清晰透出滑块前方已缓存区间"
            ]
        ),
        ReleaseNoteEntry(
            version: "v0.1.0-beta.41",
            date: "2026-12-03",
            highlights: [
                "三线程解耦解封装/解码内核彻底解决 4K HDR 画面定格与音画双卡：新增 `FFmpegPacketQueue` 与独立 `demux` / `videoDecode` / `audioDecode` 三工作线程，分别保留 120 包/24MB 视频与 3,600 包/8MB 音频压缩环形缓冲，HTTP RTT 波动不再拖垮声音与解码",
                "根治 `q=6` 满队列 14.4fps 与定格 2~4 秒缺陷：重构为 `canAcceptMoreVideoFrames` 零驱逐背压等待（安全兜底提至 16），不再用 `removeFirst()` 提前挤毁即将送显的前排视频帧；新增 `FFmpegClockStateBox.setAudioStarved` 在真实断网耗尽音频时冻结时钟防止 `-966ms` 偏移丢帧",
                "提升本地代理预取并新增 `[ffmpeg][perf]` 实时压测遥测：将 `ProxyRouteChunkCache.prefetchAheadCount` 从 6MB 提至 8MB，实时监测压缩队列水位、音频缓冲时长与实测解码 FPS"
            ]
        ),
        ReleaseNoteEntry(
            version: "v0.1.0-beta.40",
            date: "2026-12-03",
            highlights: [
                "根治 4K REMUX TrueHD 7.1 Atmos 音画双卡：新增 `FFmpegAudioPCMCoalescer` 将 40 采样/0.833ms（1,200 帧/秒）微帧聚合为 40ms（25 块/秒）大块异步入队，彻底消除 `audioQueue.sync` 跨线程风暴",
                "消除音画时钟 ~350–500ms 提前漂移：将音频回调从 `.dataConsumed` 改为 `.dataPlayedBack`（对齐 `chunk.endPTS`），1.0× 正常倍速自动旁路 `AVAudioUnitTimePitch`，并将主时钟改为解码出首帧后按真实 PTS 锚定，消除大文件寻址期间时钟空跑与狂丢帧",
                "解决单循环音视频互饿与降低 4K 10-bit 内存压力：新增 `FFmpegBackpressurePolicy` 低水位保护，VideoToolbox 硬解限 `thread_count = 2`，并对未激活的多国语言音轨/字幕轨开启 `AVDISCARD_ALL`"
            ]
        ),
        ReleaseNoteEntry(
            version: "v0.1.0-beta.39",
            date: "2026-12-03",
            highlights: [
                "根治云端 MKV 原画直链 0 帧卡死：修复 `MP4HEV1StreamPatcher` 对 MKV EBML 文件头误判等待并吞掉全部字节的缺陷，并对 FFmpeg 路由流默认关闭 MP4 Box 扫描直接极速透传",
                "解决开启超分后控件开关卡顿与 GPU 过载：将 MetalFX 超分分辨率按屏幕物理 `drawable` 智能封顶（iPhone 1080p 精控至 `2560×1440` 省 56% 填充负载），新增 HUD 显隐/超分背压避让（`recommendedMaxInFlightDrawables` 留出 Drawable 余量）及常驻 `.opacity` HUD 合成层，零销毁重建卡顿",
                "消除高刷帧率波动：暂停与 `UIUpdateLink` 并发竞争的冗余 `CADisplayLink`，并在 Metal 直绘激活时跳过每帧冗余 `pulseProMotionCommit` 事务提交"
            ]
        ),
        ReleaseNoteEntry(
            version: "v0.1.0-beta.38",
            date: "2026-12-02",
            highlights: [
                "彻底打通夸克原画直链：支持 `.mkv/.webm/.avi/.flv/.ts` 默认优先直连原始高码率文件并直进 `FFmpegKit` 硬解与多音轨（不再被迫观看模糊转码流），并在增强面板新增「切换至 FFmpeg 内核重播」手切入口",
                "取消全部发热/低电量自动降档与 120fps 自动稳帧降档，完全交由用户自主控制帧率与超分；大幅强化 `Anime4K`（<=65fps 全程满血 3-Pass 细线重建 + MetalFX 4K 画布放大）与 `MetalFX / VTSR` 超分清晰度（最高解锁至 3840×2160）",
                "全面修补字幕系统：新增蓝光 PGS / DVD VobSub 图形字幕解码叠加、修复 ASS `\\p1` 矢量绘图代码漏屏与双语重叠行闪烁，外挂/云盘支持扩至 16 种格式（SRT/ASS/SSA/VTT/SUB/IDX/SUP/SMI/SAMI/LRC/SBV/TXT/TTML/DFXP/XML/MPL）及同目录智能带语言后缀匹配"
            ]
        ),
        ReleaseNoteEntry(
            version: "v0.1.0-beta.37",
            date: "2026-12-02",
            highlights: [
                "二期 B 架构落地：受控引入 `kingslay/FFmpegKit 9.0.2` SPM 底座，建立原生 `AVFoundation` 优先 + 非原生容器自动无缝接管的混合解码架构",
                "新增 `FFmpegDemuxDecodeSession` 与 `OpticalFlowPlayerController+FFmpegBackend`：全面打通 MKV / WebM / AVI / FLV / TS / REMUX 解封装、DTS-HD / TrueHD / AC-3 / E-AC-3 / FLAC / Opus 多音轨解码及 `AVAudioEngine` 变速音画时钟，并直喂 VideoToolbox ANE 光流补帧与 Metal Anime4K/EDR 管线",
                "补齐 MKV / 非原生封装内封文本字幕（ASS / SRT / SSA / WebVTT）实时解码与动态字幕轨切换，原生流失败或遇非原生魔数时零打断自动热升舱至 FFmpeg 内核"
            ]
        ),
        ReleaseNoteEntry(
            version: "v0.1.0-beta.36",
            date: "2026-12-02",
            highlights: [
                "上线纯 Metal 多 Pass **Anime4K** 超分引擎（[Anime4KSuperRes.metal]：`Clamp+Sobel梯度 -> 梯度细线收敛 -> 切线抗锯齿+描边压实`，支持分屏对比与 EDR 线性管线）与补帧异构分档协同（原画 `Full` 3-Pass、`2×/60fps` 持续 `Fast` 2-Pass、`120fps`/高温自动 `Lite` 稳帧）",
                "补齐 Infuse 级 5 项零依赖成熟播放器标配：后台音频 (`UIBackgroundModes: audio`) + 锁屏/耳机线控 (`MPNowPlayingInfoCenter` / `MPRemoteCommandCenter`)、`glassmpv://play?...` 外部直链拉起与 `.srt/.ass/.ssa` 字幕文件关联",
                "新增同网段 Bonjour NAS 自动发现（`NWBrowser` 扫描 `_webdav._tcp` / `_http._tcp` 一键填充地址）以及字幕 8 种字符编码切换（UTF-8 / GB18030 / Big5 / Shift-JIS / EUC-KR 等）与零依赖系统繁转简开关"
            ]
        ),
        ReleaseNoteEntry(
            version: "v0.1.0-beta.35",
            date: "2026-12-02",
            highlights: [
                "修复云端流 Seek / 缓冲恢复后 `lookahead` 永久锁死导致的 13~25 秒“有声定格”缺陷：重置首帧标记或连续 8 tick 未命中前瞻缓冲时自动回退拉取当前播放点帧（`shouldFallbackFromLookaheadToCurrentTime`）",
                "打通云端流 `2×` 档位非 4K 片源的 ANE `spatial2x` 空间超分（`spatialScaleFactor: 2` + 原帧并行 2× 缩放对齐 + 硬件不可用自动回写状态），彻底消除面板 `spatial2x=ON` 假生效与无效重配",
                "补齐 `[remote][sync]` 显示时钟实测频率与主线程耗时遥测（`tickHz` / `tickMs`），定位高刷掉 VSync 瓶颈；同步修正非原生封装切流报错文案并跳过对 `.mkv/.webm` 文件的无效原画直链兜底"
            ]
        ),
        ReleaseNoteEntry(
            version: "v0.1.0-beta.34",
            date: "2026-12-02",
            highlights: [
                "精简补帧档位聚焦三大核心甜点（`原画 / 2× / 60fps / 120fps`），下线冗余 `96fps` 中间档并集中调优各档位功耗与温控策略",
                "分档定向抗发热降频与防连环降级：1080p 原画输出及温热 `.fair` 下 `120fps` 自动卸载 `MetalFX HDR` 多 Pass 与重型双尺度去模糊改走轻量单 Pass CAS 直绘（根治 GPU 降频三缓冲 `busy=232` 卡顿），`120fps` 与 `60fps+VTSR` 在温热态主动让渡 `.latencyCritical` 锁频并关闭高负载 `VTSR 1080p`",
                "全量降档路径清空输入积压并重置预热窗口 (`clearPendingInputsForTransition` + `warmupPairsRemaining = 6`)，彻底杜绝上一段积压连坐将满血 `60fps 720p` 误杀跌回 `2×`"
            ]
        ),
        ReleaseNoteEntry(
            version: "v0.1.0-beta.33",
            date: "2026-12-02",
            highlights: [
                "消除 120fps `avDelta` 雪崩式滞后与成批丢帧 (`drop(late)`)：将 `120fps` MetalFX HDR 目标收敛至 `1920×1080` 降低 FP16 显存带宽占比，并在 `OpticalFlowFramePacer` 新增 45ms 单帧温和泄压机制（`gentleCatchupLagSeconds`），在积压初期平滑消化 1 帧而非拖到 -200ms 后成批爆丢十余帧",
                "保护 `60fps + VTSR 1080p AI 超分` 不在 `39.3ms < 41.7ms` 满血运行时被误杀关闭 (`effectiveBudgetGuardSourceIntervalMs`)",
                "工程细节与诊断可观测性收敛：去重 `[ane][color]` 每片只输出 1 次、`Self Check` 第 3 行在退回主页后保留 `last-session` 光流计数、历史续播起播前置 `beginSeek` 抑制 `t=0.0s` 首帧闪现与重复重置，并在切档重配时先释放旧显存池降低峰值内存"
            ]
        ),
        ReleaseNoteEntry(
            version: "v0.1.0-beta.32",
            date: "2026-12-02",
            highlights: [
                "彻底对齐补帧与原画直通的 HDR10/HLG 色彩与暗部亮度：为 `CAMetalLayer (.rgba16Float)` 接入与 `AVSampleBufferDisplayLayer` 同源的系统级 `CAEDRMetadata.hdr10(opticalOutputScale: 100.0)` / `.hlg` 影调映射，取消手工 `edrSoftKneeF` 暗场滚降；同时解耦 `colorPrimaries` 与 `YCbCrMatrix`，修复 `Matrix=709 + Primaries=2020` 云盘转码流的色域二次压缩与暗部锐化压黑",
                "补齐光流全链路色彩附件前置传播 (`CVBufferPropagateAttachments`) 与真实位深识别（不再将 8-bit `avc1` HDR 转码流误标为 `10-bit`）",
                "清零 `120fps` 队列溢出掉帧 (`qfull`)、跨 Seek `-2052691ms` 假报警与伪缓冲卡顿：实现单调前瞻取帧与 `shouldThrottleLookaheadPull` 背压、跨段陈旧残帧丢弃、暂停态热切补帧即时同帧刷新、恢复播放渲染器预清理与 `350ms` 缓冲防抖"
            ]
        ),
        ReleaseNoteEntry(
            version: "v0.1.0-beta.31",
            date: "2026-12-02",
            highlights: [
                "稳住 `60fps` 原生 AI 超分 `VTSR (720p→1080p)`：取消 `0.92` 误降档（上调至 `0.97`）并放宽 VTSR 联合超预算判定（>100% 连续 6 对）；若真超预算先关 VTSR 退回 `720p + MetalFX HDR` 保住 60fps 再考虑降档，并支持切档/重配恢复重试与 4K→1080p 原帧并行缩放",
                "消除 `120fps` 队列静默溢出丢帧：按目标帧率与 `pacerLagSeconds` 动态扩容 ANE 送显队列上限（最高 40 帧），溢出现显式计入 `qfull` 遥测而不再无声掉帧至 105fps",
                "引入解码前瞻 (`isDecodeLookaheadEnabled`) 消除 125–184ms 音画滞后：按 lag 动态前瞻取帧并实时折减 `effectivePacerLagSeconds`，同时新增 `[remote][stage]` 分阶段耗时与 `[remote][sync]` 同步遥测日志"
            ]
        ),
        ReleaseNoteEntry(
            version: "v0.1.0-beta.30",
            date: "2026-12-02",
            highlights: [
                "彻底修复「补帧越开越暗 / 高刷比 2× 更暗」四大 HDR 亮度缺陷：打破 `currentEDRHeadroom=1.20x` 按需死锁并主动申请最高 `4.0x` EDR 动态余量 (`resolveTargetEDRHeadroom`)，HDR10 PQ 白点调优至 `125 nits`，消除 `yuvToLinearEDRClean` 前置高光二次滚降，默认原画恢复参数归零暗部压暗 `clarity`，并在 `VTPixelTransferSession` 缩放前前置传播色彩附件",
                "消除 `60fps` 切档 2 秒卡顿与丢帧：移除必超预算的 `1440×810` 起步（24fps→60fps 稳落 `1280×720 [×4]`）",
                "正式为 `60fps` 接入 Apple 原生 AI 视频超分 `VTLowLatencySuperResolutionScaler (720p→1920×1080)`：中间帧走原生 AI 1080p 重建，原帧由 4K 直接缩 1080p 同分辨对齐；同步配置 4 对连续超预算无感退回 `720p + MetalFX HDR` 护栏，Check #8 新增 `ANE60+VTSR2x` 端到端实机耗时探针"
            ]
        ),
        ReleaseNoteEntry(
            version: "v0.1.0-beta.29",
            date: "2026-12-02",
            highlights: [
                "彻底止血发热与丢帧降档：下线会导致 104ms 带宽爆炸与 +180MB 内存暴涨的 4K 原帧盲注入，将 HDR10 感知域锐化精简为超轻 5-tap 感知域双尺度去模糊 + AMD FSR1 RCAS，GPU 渲染耗时压回 ~4ms 凉快区间",
                "全面拉满「60 fps 高清丝滑」体验：24→60fps 起步分辨率提升至 1440×810（像素比 720p +26.6%），正常温度 `MetalFX HDR` 放开至 2560×1440 跑满物理屏并调优 810p 专属 RCAS 参数，同时增厚 60fps 时钟防抖水池消除 59↔63fps 微抖动；档位菜单诚实标注 `60 fps 高清丝滑推荐` 与 `120 fps 720p 极速高刷`",
                "真机 9 项硬件自测升级 (`RealDeviceDiagnosticSuite`)：Check #8 新增 60fps ANE (`720p`/`810p`/`900p`) 多分辨率实测耗时，Check #9 升级为全尺寸 `1440×810→2098×1180` 感知域 HDR RCAS 锐度增益与 GPU 耗时闭环实测"
            ]
        ),
        ReleaseNoteEntry(
            version: "v0.1.0-beta.28",
            date: "2026-12-02",
            highlights: [
                "修复 120fps `MetalFX HDR` 清晰度偏糊缺陷 (`VideoEnhancer.metal` + `MetalVideoEnhancer.swift`)：重构 `compareMode == 4` 线性光输出路径，引入无 `pow` 感知域双尺度去模糊 + AMD FSR1 RCAS 抗振铃自适应锐化与 720p 分档增强，消除线性域柔焦膜感且零黑位抬升",
                "无光流静区 4K 原生高频纹理注入 (`RemoteStreamOpticalFlowWorker.swift` + `MetalVideoEnhancer.swift`)：高刷 ANE 降采样帧零拷贝挂载已解码的原生 4K 前后帧 Y 平面参考，通过 5-tap 严苛静止门限仅向静止/微动区注入真实 4K 高频残差 (`+4K纹理`)，运动区域自动平滑归零，绝对零撕裂、零重影",
                "真机硬件自测套件升级至 9 项 (`RealDeviceDiagnosticSuite.runHDRRCASAnd4KDetailInjectionCheck`)：新增 10-bit PQ BT.2020 静止 4K 高频恢复增益与运动方块零重影离线 GPU 闭环实测"
            ]
        ),
        ReleaseNoteEntry(
            version: "v0.1.0-beta.27",
            date: "2026-12-02",
            highlights: [
                "从设置界面正式下线已实证在复杂镜头剧烈撕裂（fbBad 高达 86.1%）的「4K GPU」选项，老用户启动播放自动回迁至零撕裂 `ANE 神经` 内核",
                "真机硬件自测套件升级至 8 项 (`RealDeviceDiagnosticSuite.runANENeuralSuperResolutionBenchmark`)：新增对 Apple iOS 26 原生 AI 视频超分 `VTLowLatencySuperResolutionScalerConfiguration` 与 2× 时空联合推理 `spatialScaleFactor: 2` 及 `MetalFX HDR` 基准的真机实测探针，为彻底解决补帧变糊采集实机硬指标"
            ]
        ),
        ReleaseNoteEntry(
            version: "v0.1.0-beta.26",
            date: "2026-12-02",
            highlights: [
                "修复 60/96/120fps 与手动「低清超分」反而关闭 MetalFX HDR 且将画布限制在 1600px 的负优化：正常温度下高刷全程启用 2240×1260 贴合手机物理屏的硬件 MetalFX HDR 重建，温热时守住 1920×1080 MetalFX，并强化无光晕线性 CAS 细节恢复，显著改善补帧变糊问题",
                "收紧 120fps 远程 ANE 队列上限至 18 帧 (`recommendedRemoteANEQueueCap`)，消除 q=29 / -273ms 音画滞后积累与连环 late 丢帧",
                "热关闭补帧时立即调用 `shutdown()` 与 `releaseScalerResources()` 释放 ANE 会话、缓冲池与 MetalFX 显存，阻止在途批次覆盖 `远程硬解直通` 状态",
                "原链探测为 MKV/不支持格式时明确标注「原画直链（MKV 不支持）」并沉底排序，夸克 4K/2K/1080P+/1080P/720P/流畅 全档位清晰自由可选",
                "本地代理后台失效自愈 (`LocalHTTPStreamProxy.isLoopbackPortAccepting` + `restartListener` + `-1004` 原地重连)：退后台切微信切回后不再触发 `-1004` 全档位断连与回退死循环"
            ]
        ),
        ReleaseNoteEntry(
            version: "v0.1.0-beta.25",
            date: "2026-12-02",
            highlights: [
                "本地 HTTP 代理分块缓存窗口扩容至 32 chunks（32MB / 预取 6MB），消除多路 Range 并发下 LRU 抖动与 4.4× 流量放大，显著降低云端片源起播耗时与播中缓冲卡顿",
                "全链路实时下载网速显示 (`LocalHTTPStreamProxy` 2s 环形带宽表 + `NetworkSpeedFormatter`)：加载中、播中缓冲浮窗 (`正在缓冲 · x.x MB/s`)、顶栏速率徽章与统计浮层实时同步",
                "播放界面电影感人性化升级 (`CinemaScrubBar` + `PlayerSystemStatusPill`)：自定义双层缓冲进度条与悬浮拖动预览气泡（目标时间 + 偏移量）、顶栏时钟与电量、快捷倍速切换菜单、柔和雾面中央播控键与微震动反馈",
                "修复 HDR10 EDR 手动「低清超分」阻断并真实上报 `MetalFX HDR` GPU 耗时，同步收紧 120fps 输入队列阈值（6→4）与自适应晚帧宽限（160ms）减少滞后与误丢帧，修正退回主界面后 Self Check 一致性"
            ]
        ),
        ReleaseNoteEntry(
            version: "v0.1.0-beta.24",
            date: "2026-12-01",
            highlights: [
                "根治 v0.1.0-beta.23 高刷 ANE 补帧失效/卡顿与双切流卡死：锚定 ANE 硬件安全上限（2× 最高 1080p、24fps→60/96/120fps 锁 720p），96fps→60fps 零停顿复用 ANE 会话（消除 6.4s `q=0` 卡死）；高刷升温时 MetalFX 自动让渡带宽给轻量片元 CAS；`PlayerCoordinator` 增加切流防重入护栏消灭并发双切 `夸克 4K` 卡预热",
                "影院级无框融入字幕渲染 (`CinematicSubtitleBlock`)：去除生硬黑框胶囊，采用默认柔白、影院黑体、8 向柔边细描边 + 双层影院柔和投影，新增双语中大英小自动分层 (`SubtitleTextLayout`)、4 套影院风格预设、实时渐变预览卡与 v1→v2 老配置平滑迁移",
                "历史记录原云盘目录字幕与剧集自动找回 (`hydrateCloudFolderContextAfterResume`)：WatchHistory 持久化云端父目录、缓存字幕与用户选择，并对老版本存量历史记录在续播时自动反查原云盘目录（夸克 `get_path`+`listDirectory` / Emby `fetchItemDetail` / WebDAV 父目录），秒级挂载同目录外挂字幕与上下集列表",
                "智能中文/双语外挂字幕优选 (`SubtitleTrackMatcher`)：识别剧集号防错选串集，并在单片文件夹及多音轨外挂间优先自动选中双语/简体中文字幕"
            ]
        ),
        ReleaseNoteEntry(
            version: "v0.1.0-beta.23",
            date: "2026-12-01",
            highlights: [
                "HDR10 EDR 下全面解锁 FP16 真 HDR MetalFX 硬件超分 (`yuvToLinearEDRClean` + `MTLFXSpatialScaler(.rgba16Float, .hdr)` + 无光晕线性 CAS)：在保持 120fps ANE 零撕裂同时将 720p/810p 神经帧高光无损超分至贴合手机物理分辨率（最高 2240×1260）",
                "ANE 屏幕点对点自适应按档提档：`2×` 优先尝试 `2240×1260`（紧贴手机 1290p 物理显示上限，超预算无感退 1080p），`60fps` 独立升级为 `1600×900 → 1440×810 → 1280×720`",
                "原画直链 50ms 魔数探测与 4K 优先回退 (`StreamContainerMagicProbe`)：本地代理拿到首包即识别 MKV/HTML/AVI/FLV 非原生容器并秒切回最高转码流（优先 `夸克 4K`），告别 18 秒盲等超时"
            ]
        ),
        ReleaseNoteEntry(
            version: "v0.1.0-beta.22",
            date: "2026-12-01",
            highlights: [
                "上线双内核实时热切换 (`InterpolationEnginePreference`)：云端 4K 默认走 Apple ANE 神经网络插帧（零撕裂优先，支持 2×/60/96/120fps + HDR10 EDR 透传），并在播控设置中支持播放中一键切换「ANE 神经」与「4K GPU」",
                "4K GPU 光流全面消除局部闪光灯与运动边缘撕裂并恢复高速渲染：在 256×144 计算层新增 `sanitizeLocalFlowReliability`（精准屏蔽 1%–6% 局部闪光灯与撕裂矢量）及邻域跳变检查，同时移除 4K 片元 4 邻域采样循环将 4K EDR 渲染耗时从 18.01ms 压回 ~5ms",
                "补齐像素级排障闭环：运行日志中心新增「抓拍当前帧四宫格诊断图 (.png)」（Prev / Curr / Interpolated / 光流与残差热力图），真机硬件自测升级至 7 项"
            ]
        ),
        ReleaseNoteEntry(
            version: "v0.1.0-beta.21",
            date: "2026-12-01",
            highlights: [
                "算法级根治「人物运动部位花屏」与「闪光灯/频闪花屏」：在金字塔光流新增低纹理 PQ 暗噪正则锚定、层间 3×3 中值滤波 (`medianFilterFlow3x3`)、5 邻域粗层空间传播及闪光灯/前后一致性 8 项 GPU 统计熔断 (`flashStrobe`/`flowCollapse`)；同步修复中点泼溅优先级反转与 `displayFlowWarpYUVFragment` 局部错配软阻尼",
                "全面补齐日志遥测与真机 6 项硬件自测闭环 (`RealDeviceDiagnosticSuite`)：修复云端补帧 `avDelta` 恒为 `--`、放宽 `[remote][flow-anom]` 日志上限并附带 8 项诊断字段、拆解 `drop(late/busy/in)` 细分计数与本地代理遥测、退回首页自检保留 `[上次会话缓存]`，并在运行日志中心上线一键 6 项硬件与着色器实测",
                "完成演进计划一期 B 模块拆分与二期 A 纯原生路由落地：将 `VTOpticalFlowEngine`、`LiquidGlassPlayerView`、`LocalHTTPStreamProxy` 及 `GlassMPVTests` 拆分为 20+ 单一职责模块与 5 组独立 XCTest 套件，并扩展 `PlaybackBackendControlling` / `PlaybackBackendRouter`"
            ]
        ),
        ReleaseNoteEntry(
            version: "v0.1.0-beta.20",
            date: "2026-12-01",
            highlights: [
                "参考 KSPlayer / Swiftfin 架构完成渲染引擎工程化重构：抽离全部内联着色器字符串为独立 `Sources/Metal/VideoEnhancer.metal` 与 `PyramidOpticalFlow.metal`，由 Xcode 预编译打包为 `default.metallib`（关闭 `MTL_FAST_MATH` 根除驱动层 NaN 优化隐患，冷启动免字符串编译）",
                "升级全链路真 EDR HDR10 / HLG 10-bit P010 渲染与 BT.2020 色彩科学：`CAMetalLayer` 在 HDR 屏幕动态切换 `.rgba16Float` + `extendedLinearITUR_2020` 并支持 `x420`/`xf20` 10-bit 直采样、`edrSoftKneeF` 高光柔和保护及 SDR 下精确 BT.2020→709 色域转换",
                "确立一期向二期平滑演进底座：抽象 `PlaybackBackendControlling` 播放器内核统一接口，CI 新增 Homebrew 缓存加速并强制门禁校验 `default.metallib` 产出"
            ]
        ),
        ReleaseNoteEntry(
            version: "v0.1.0-beta.19",
            date: "2026-12-01",
            highlights: [
                "根治夸克在线 4K HDR10 GPU 补帧「花屏」隐患 (`MetalVideoEnhancer`)：加固 `toneMapPQToSDR709H` 防止 fast-math 负幂 `pow(0)` 溢出 NaN 色块、`yuvSampleToRGBH` 增加 `isfinite` 安全钳位、`splatFlowToMidpoint` 过滤极端离群误差 (`fbErr > 0.08 && mag > 0.12`) 并扩环 `splatSlots` 至 4 槽位防并发复写",
                "根除播放期间「时不时出现缓冲等待」(`LocalHTTPStreamProxy` + `VTOpticalFlowEngine`)：上调 `preferredForwardBufferDuration` 至 `30s`、放宽本地直传背压滞回至 `2MB`、前瞻预取提升至 `4` 路并缩紧连接空闲超时至 `8s`、消除分块启动后挂接订阅器的竞态丢包",
                "补全运行期诊断黑匣子监控：在实时采样 `diag(cut=...,anom=...,stall=...)` 与 `[remote][flow-anom]` / `[remote][stall]` 日志中精确统计切镜次数、光流 NaN/离群比例及 AVPlayer 缓冲停顿次数"
            ]
        ),
        ReleaseNoteEntry(
            version: "v0.1.0-beta.18",
            date: "2026-11-29",
            highlights: [
                "根治「2× 降画质 + 149 帧异常掉帧」：4K/2K 2× 档位全线切换至零降采样原生 GPU 光流 (4.7ms/帧、0 掉帧)，彻底淘汰 `1920×1080` ANE 降采样与 `MetalFX 2560×1440` 二次缩放，同时放宽 1080p 以下 2× ANE Pacer 缓冲裕量至 +55ms",
                "彻底重构本地代理真流式分块直传 (`LocalHTTPStreamProxy`)：升级边下边传订阅模型 (1MB/块、首包 65KB 后再触发 2 路前瞻预取、Seek 立即剪除窗外僵尸任务、10s 空闲超时快速重试)，消除 `bytes=0-1` 探测阶段拥塞与 -1001 缓冲卡顿",
                "消除 Seek 后双重时钟重置导致的卡顿：为 `RemoteClockContinuityGuard` 新增 Seek 落地 1.5s 关键帧回退容忍窗口，阻止同位置对齐重复清空光流管线"
            ]
        ),
        ReleaseNoteEntry(
            version: "v0.1.0-beta.17",
            date: "2026-11-29",
            highlights: [
                "算法级根治 120fps「人物与运动边缘虚影」：升级「中点时刻 Z-Order 前向泼溅 (Midpoint Splatting) + 真方向性可见性遮罩 (vis0, vis1)」+ 边界像素吸附，彻底消灭以 0/1 帧网格互采导致的半透明轮廓及 t<0.5 错选被遮挡帧的双边残影",
                "根治「切换画质 1440×810 后内存飙升至 748MB 与卡顿掉帧」：1440×810 原画 GPU 光流不再膨胀 2560px 画布、Metal 纹理缓存清洗频次加密（4对/12帧及时归还视频解码 IOSurface）、切流即时取消旧 HTTP 代理在途连接与收缩 LRU 缓冲、停播移除 output 并清空 AVPlayerItem",
                "彻底修复 4K HDR10 (`SMPTE_ST_2084_PQ` / `420v`) 60/96/120fps 补帧不生效问题：放行 8-bit 420v/420f HDR10 走 Metal 直绘/光流变形并内置 PQ→SDR 709 色调映射，同时修复重复 seek 时钟二次清零导致的瞬时掉帧",
                "修复超大 4K 原盘 (-1001 超时) 自动降级与「夸克 4K」HLS 分片 HTTP 400 失效问题：load() 切换清晰度保留自动降级回调、按版本 ID 去重防止漏切换、代理预取升至 5 并发 (20s 超时) 且分片 400/403 自动补全父清单鉴权参数单次重试"
            ]
        ),
        ReleaseNoteEntry(
            version: "v0.1.0-beta.16",
            date: "2026-11-29",
            highlights: [
                "大幅提速 4K 原生光流呈现并稳住快速运动场景：精简 displayFlowWarpYUVFragment 无条件梯度全扫与惰性 UV 采样（将平滑/高速横移像素采样从 39 次压降至 5–10 次），同时将金字塔 L0 搜索半径扩至 ±4（覆盖 ±480px@4K）并收紧 isSceneCut 防快速横移误触发",
                "根治「向后拖动进度条后补帧长期失效跌回 25fps」：新增 RemoteClockContinuityGuard 隔离异步 seek 落地前的陈旧 pre-seek 时钟，并在任何向后/跨段时钟跳变时立即清空队列、重置 Pacer 与重开光流批次",
                "全面优化播放器视频信息 HUD 与标签透明度：明确区分「原画直采 (256×144仅计算矢量网格, 原画直采样4K YUV)」与 2× 档「降采样→MetalFX」，新增实时光流耗时/渲染耗时/队列深度/内存占用，并在网络缓冲停滞时自动将冻结 FPS 切换为「缓冲中」"
            ]
        ),
        ReleaseNoteEntry(
            version: "v0.1.0-beta.15",
            date: "2026-11-29",
            highlights: [
                "彻底修复「不补帧时 13–16fps 异常掉帧」：关闭补帧直通态改锁 60Hz（120Hz ProMotion 精确二分频）并保持连续 UIUpdateLink + PTS 去重送显，摆脱静止触控后 LTPO 降至 15Hz 的漏帧",
                "15× 加速 GPU 金字塔光流 (RGBA16F (Y, Gx, Gy) 特征预计算 + 256×144 紧凑金字塔)：计算耗时从 19–28ms 降至毫秒级，消除 60/120fps GPU 抢占波动",
                "根治 120fps「人物虚影」与「运动边缘模糊」：着色器新增 nearest 离散边缘矢量锐选 + 静态零矢量吸附 + 像素级硬切换遮挡守卫（禁止 50/50 叠影），并通过 CI 抗虚影与边缘梯度像素回归测试"
            ]
        ),
        ReleaseNoteEntry(
            version: "v0.1.0-beta.14",
            date: "2026-11-28",
            highlights: [
                "全新零降采样 Metal GPU 金字塔光流引擎 (MetalPyramidOpticalFlow)：60 / 96 / 120fps 彻底摆脱 Apple VTOpticalFlow (RGhA 32–46ms 超预算) 与静态背景符号错锁，在原分辨率 4K/1080p YUV 上实现亚像素真运动追踪、边缘保真与切镜无重影，静止文字背景 100% 锐利直出",
                "根治切画质「1440×810 闪烁式卡顿 + 600MB 内存飙升」：强制经 sourceNormPool 标准化送入 ANE 并为 1440×810 增加 1280×720 降级档与连续异常熔断器，彻底终结 -19740 会话泄漏循环",
                "单调送显时钟守卫 (RemoteDisplayCadenceGuard) + 动态高刷队列扩容（24/30/36 帧替代误丢帧的 14 帧硬上限）：杜绝超前直通帧与延迟队列帧交错倒跳，CI 新增真实 GPU 运动精度像素级回归测试"
            ]
        ),
        ReleaseNoteEntry(
            version: "v0.1.0-beta.13",
            date: "2026-11-28",
            highlights: [
                "全新原生 4K 120fps Flow-Warp v2 架构：60 / 96 / 120fps 全程保留 100% 原生 3840×2160 输出（告别降分辨率 720p/1080p 与 120fps 自动跌档 96fps）—— ANE 每对源码帧仅算 1 次 960×540 双向光流场，源像素格式切换高速 32BGRA（带宽砍半，摆脱 64-bit RGhA 拖慢）",
                "运行时真机光流向量自校准 (FlowVectorCalibrator)：首次出现动态帧即自动实测前后帧 SAD，实时锁定光流分量符号与像素/归一化单位，彻底根治向量轴向偏差引发的轮廓模糊",
                "Metal 5-tap 联合光度边缘吸附着色器 + 14 帧紧凑 4K 解码缓冲上限：边缘与遮挡区域自动对齐前景/背景最清晰原始 4K 纹理消除光晕重影，并释放空闲 4K 硬解表面彻底消除卡顿，日志实测上报真实 GPU 耗时"
            ]
        ),
        ReleaseNoteEntry(
            version: "v0.1.0-beta.12",
            date: "2026-11-28",
            highlights: [
                "画质与流畅度全面止损回稳：默认下线引发边沿重影模糊与 4K 解码池抢占卡顿的试验性 FlowWarp，恢复并强化稳定清晰的 ANE 硬件光流 + MetalFX 通道（2× 1080p、60/96/100fps 810p/720p、120fps 锁定 720p 并全面剔除 540p/480p 糊档）；25fps 片源选择 96fps 档自动对齐 100fps (4×) 整数甜点并解锁最高 2560×1440 MetalFX 重建",
                "彻底修复「无法切换画质流」与「切画质后卡死无画面」：播放器底栏新增一键「画质流切换」胶囊菜单并会在切换夸克片源时自动刷新直链防过期；QuarkDriveClient 按真实 format/扩展名判定 HLS 与 fMP4；LocalHTTPStreamProxy 根据 Content-Type/长度/#EXT 头嗅探自动将误标为 HLS 的二进制流退化为直传并在切流时立即清理旧缓存预读",
                "彻底消除初播界面按钮重叠 + 扩充 macOS 模拟器 E2E 自测门禁：PlayerOverlayLayoutPolicy 统一居中加载态并在预热/报错期避让中央播控按键、顶部续播提示自动避让左上 HUD，且切流不再清空遥测时间线；CI 新增 HLS/误标 fMP4 切换与双流端到端实播自测"
            ]
        ),
        ReleaseNoteEntry(
            version: "v0.1.0-beta.11",
            date: "2026-11-28",
            highlights: [
                "全新混合 4K 原生光流变形架构 (Hybrid 4K Flow-Warp)：彻底根治「60/96/120fps 4K 发糊」与「120fps 自动跌档 96fps」——针对 >1080p SDR 多倍补帧流，ANE 使用 iOS 26 VTOpticalFlowConfiguration 每次仅计算 1 次轻量级双向光流场 (640×360/854×480)，不再受 2^x-1 全像素合成 40ms 算力天花板掣肘",
                "全分辨率 4K 双向遮挡感知 Metal Warp Shader (displayFlowWarpYUVFragment)：GPU 直接以零拷贝采样前后两帧原始 3840×2160 YUV 纹理生成任意中间相位帧（原帧与插帧同为真 4K 原生输出、零降采样糊化），内置前向/后向一致性校验与转场瞬间保护机制防止撕裂重影",
                "保留已被实机验证无损的 2× (LowLatency 1080p + MetalFX 1440p) 及 HDR/Dolby Vision 安全回退通道，并对 4K 原始帧一并解锁 2560px 全屏 Retina 绘制上限"
            ]
        ),
        ReleaseNoteEntry(
            version: "v0.1.0-beta.10",
            date: "2026-11-27",
            highlights: [
                "根治「开 120fps 依然模糊」：RemoteOpticalFlowBudgetPlanner 淘汰 480p 糊档并锁定 120fps 从 720p(1280×720) 起跑、最低 540p；VTOpticalFlowEngine 对降采样光流解除 1600px 图层封顶解锁 2560px 全屏渲染；MetalVideoEnhancer 将原画 MetalFX 重建提升至 1080p/1440p 并叠加零光晕轻量下采样纹理恢复",
                "根治「120fps 仅 28ms 却连降三级到 60fps」与卡顿恢复跌至 2fps：修复降档后误调用 budgetGuard.reset() 抹除 30 对冷却期的 Bug，增加 isCatchUpOverload 耗时门限、6 帧输入队列与 8 对冷启动预热；handleRemoteDisplayTick 冻结缓冲暂停时钟并一次性跳过突发陈旧帧",
                "根治 5.86GB 真 4K 每 9 秒卡死 4~6 秒：LocalHTTPStreamProxy 新增 ProxyRouteChunkCache（4 路并发 2MB 预读 + 32MB LRU 缓存）与 ParallelChunkedStreamRelay 拉取流式直传，修复挂起态 cancel() 连接池锁死并提升前向缓冲至 20s"
            ]
        ),
        ReleaseNoteEntry(
            version: "v0.1.0-beta.9",
            date: "2026-11-27",
            highlights: [
                "彻底消除 4K 高刷「一闪一闪发糊」频闪：RemoteStreamOpticalFlowWorker 原帧输出与插帧同分辨率基准对齐（消除 480p/360p ×4 ↔ 4K ×1 的 25Hz 锐度闪烁），移除 360p/288p 劣化档并抬高底线至 2×(1080p/720p)、60/96fps(720p/540p)、120fps(540p/480p)，同步增加 4 帧对冷启动预热豁免",
                "原画降采样光流自动 MetalFX 重建：MetalVideoEnhancer 针对原画+降采样光流帧自动启用硬件 MTLFXSpatialScaler 零锐化感知重建，显著拉回 4K→720p/540p/480p 补帧观感",
                "彻底优化 5.86GB 真 4K 加载卡顿与开关补帧假死 30s：LocalHTTPStreamProxy 新增 MP4 Box-Aware 状态机零拷贝跳过多 GB mdat 数据块并接入 NWConnection 4MB/1MB 滑动窗口背压；OpticalFlowPlayerController 支持云端流在线热开关补帧、10s 前向缓冲及 0.5s 关键帧快跳"
            ]
        ),
        ReleaseNoteEntry(
            version: "v0.1.0-beta.8",
            date: "2026-11-27",
            highlights: [
                "彻底根治「夸克实时流开 120fps 原画必须开画质增强才能满帧」的三重真因（基于 212117 实机黑匣子日志）：(1) VTOpticalFlowEngine 将 96/120fps 的 ProMotion 刷新率下限由 80Hz 锁死至 120Hz，消除隐藏 HUD 后系统自动跌至 80Hz 的半速掉帧",
                "(2) RemoteStreamOpticalFlowWorker 缓存上一帧 480p 预处理缓冲（eliminating 2× 4K->480p 重复缩放，sourceNormPool 扩容至 6、pendingInputs 扩容至 3），并将预处理耗时纳入 BudgetGuard 真实计时",
                "(3) MetalVideoEnhancer 为 65fps 以上原画接入无锐化无偏色的 3×3 中性 Mitchell-Netravali 立方采样直绘（compareMode == 3，原画高刷直绘），防止极轻 1-tap Shader 导致 GPU/内存总线降频拖慢 ANE 至 35ms+"
            ]
        ),
        ReleaseNoteEntry(
            version: "v0.1.0-beta.7",
            date: "2026-11-27",
            highlights: [
                "深度对标 Infuse 8 商业级信息架构：全新原生 3 Tab 底部导航（「首页」继续观看+收藏夹+本地离线片库 / 「片源」NavigationStack 原生推入浏览 / 「设置」独立分组配置），支持任意云盘/Emby/WebDAV 目录右上角一键星标钉选到首页收藏，两步直达追剧",
                "彻底重塑极简影院级播放 HUD 与统一齿轮面板：移除底部杂乱 10 颗彩色胶囊，引入上下影院暗角渐变、4~5 键克制底栏，将视频增强/画质流切换/多音轨/字幕样式/倍速/片头设定统一收口进 Infuse 风格「⚙️ 视频｜音频｜字幕｜播放」四分区设置面板",
                "补齐核心追剧微交互闭环：默认开启连续播放下一集（片尾 15s 自动浮现「即将播放下一集」倒计时卡片）、双指捏合屏幕缩放比例（适应↔铺满）、可按剧集目录记忆秒数的「跳过片头」胶囊，以及 10s/15s/30s 自定义快进退步长"
            ]
        ),
        ReleaseNoteEntry(
            version: "v0.1.0-beta.6",
            date: "2026-11-27",
            highlights: [
                "根治夸克原画直链请求超时（-1001）与无fallback 卡死：LocalHTTPStreamProxy 升级共享持久连接池（ProxyUpstreamSessionPool，12s 快速失败并回传真实 HTTP 504/502 状态与代理耗时日志）、QuarkDriveClient 透传刷新后的 __puus Cookie 并净化媒体下载请求头",
                "云端主流加载失败秒级自动降级：OpticalFlowPlayerController 新增 onRemoteStreamFailed 回调，原画直链超时或连接失败时自动无感切换至「夸克 4K / 2K / 1080P」HLS 流并保留续播进度",
                "异常提示弹窗新增一键「切换云端清晰度」与「刷新直链重试」恢复入口，无需返回重进片源列表"
            ]
        ),
        ReleaseNoteEntry(
            version: "v0.1.0-beta.5",
            date: "2026-11-27",
            highlights: [
                "根治「原画关闭画质增强掉至 ~100fps、开增强才满 120fps」差异：MetalVideoEnhancer 新增零滤镜 CAMetalLayer 原画直通模式 (allowPassthrough)，SDR 高刷光流 (60/96/120fps) 下的原画不再经过 AVSampleBufferDisplayLayer 分辨率重配置背压，不开滤镜同样锁满 120.0 fps",
                "全面对标 Infuse 8 影院级多手势与防误触体验：支持左/右双击 ±10s 连续叠加快进退、居中双击或双指轻点播放/暂停、长按屏幕 2.0× 临时倍速松手恢复、水平滑动精准拖进度、左半屏上下滑调亮度、右半屏上下滑调系统音量，以及独立防误触屏幕锁",
                "重塑首页与剧集连播体验：首页升级为极简顶栏 + 首屏 C 位「继续观看」宽银幕卡片墙 + 2 列「我的片源」网格 + 紧凑快速打开三联；支持云盘目录选集抽屉、自动连播下一集、多音轨切换、点击切换剩余时长与顶栏影片元数据展示"
            ]
        ),
        ReleaseNoteEntry(
            version: "v0.1.0-beta.4",
            date: "2026-11-27",
            highlights: [
                "根治在线视频 60/96/120fps 补帧掉帧与失效：RemoteStreamOpticalFlowWorker 新增分级分辨率上限（60/96fps 起步 540p、120fps 起步 480p）、有界双帧输入队列、OpticalFlowBudgetGuard 自动降分辨率/降档稳帧，以及动态自适应时钟滞后 (remotePacerLagSeconds) 与切档队列扩容，彻底消除 184353 日志中 978×720 超预算导致的 1222 帧批量丢弃",
                "新增纯原生字幕系统（内嵌软字幕 + 外挂 SRT/ASS/SSA/VTT）：支持云盘同目录字幕自动配对与 Emby 字幕轨发现、本地同目录自动挂载与文件导入，提供字号/底边距/配色/背景不透明度/±0.25s 时间偏移实时调节",
                "新增 Infuse 风格观看记录与断点续播体系：首页「继续观看」16:9 剧照进度卡片墙 +「全部记录」管理面板、云盘列表实时进度条与「续播/已看完」徽章，自动截取高清剧照并在暂停/退后台/返回主页时瞬时持久化进度"
            ]
        ),
        ReleaseNoteEntry(
            version: "v0.1.0-beta.3",
            date: "2026-11-27",
            highlights: [
                "彻底打通夸克网盘原画直链与云端转码播控：LocalHTTPStreamProxy 在线流式将 MP4 容器内的 hev1 SampleEntry 无损改写为 Apple AVPlayer 兼容的 hvc1（严格校验 Box 长度/分辨率/hvcC 避免误改 mdat），根治夸克 MP4 有声黑屏（pres=0, 0×0）",
                "修复云端 AVPlayerItemVideoOutput 输出格式与时序回退：补齐 420v 像素格式声明、移除未挂 AVPlayerLayer 下的 suppressesPlayerRendering 阻塞，并加入 3.5 秒云端黑屏看门狗自动切换至夸克 4K / 1080P HLS 流；同步 AppReleaseInfo.releaseTag 与 VERSION 一致性"
            ]
        ),
        ReleaseNoteEntry(
            version: "v0.1.0-beta.2",
            date: "2026-11-27",
            highlights: [
                "彻底解决 120fps 展开控制栏与超分弹窗掉帧：Frame 级遥测按 4Hz 节流发布、layoutDisplayLayer 全字段幂等防抖、高刷非超分直绘封顶 1600px 并接入 3 缓冲背压、剥离底栏 9 处嵌套 .glassEffect 并启用高刷轻量化描边 HUD",
                "重塑夸克网盘单机登录闭环：接入 uop.quark.cn 原生 CAS 二维码接口，支持一键「保存二维码并打开夸克 App」+ 2 秒自动轮询兑票与首访补齐 __puus；网页登录默认 .mobile 视口并补齐 WKUIDelegate/WKNavigationDelegate 跳转"
            ]
        ),
        ReleaseNoteEntry(
            version: "v0.1.0-beta.1",
            date: "2026-11-27",
            highlights: [
                "版本体系切换为初始 Beta 语义版本（v0.1.0-beta.1，CFBundleShortVersionString=0.1.0，Build 号随 CI 递增）",
                "零拷贝 FP16 Metal 直绘与温控减负：画质增强（非杜比视界/HDR）切换为 CAMetalLayer 全异步直绘，彻底移除每帧 waitUntilCompleted() 主线程阻塞与中间 YUV/UV 拷贝；48fps/60fps 解除 .latencyCritical 锁频，大幅缓解高帧率 + 去糊极速发热",
                "夸克网盘直连架构加固：新增纯原生 Network.framework (NWListener) 127.0.0.1 本地 HTTP Range / HLS 反向代理（跨 302 重定向保留 Cookie/Referer/UA 彻底根治 403）、自动回写 Set-Cookie 中的 __puus 续期，并将夸克登录 WebView 切换为桌面模式强校验凭证"
            ]
        ),
        ReleaseNoteEntry(
            version: "v2026.11.27 及更早历史版本",
            date: "2026-11-23 ~ 2026-11-27",
            highlights: [
                "已完成 v1.0.0 ~ v2026.11.27 早期原生双核播放器、120Hz ProMotion、ANE 光流、Metal 直绘与云端媒体库基建（完整记录见仓库 CHANGELOG.md）"
            ]
        )
    ]
}
