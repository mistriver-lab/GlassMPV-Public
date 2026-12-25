import Foundation

/// 实时画质增强预设（纯系统 Metal + MetalFX 零依赖管线）
enum VideoEnhancementPreset: String, CaseIterable, Identifiable, Hashable, Sendable {
    case off = "原画"
    case old4KRestore = "老片去糊"
    case animeLineArt = "动漫强化"
    case animation3D = "3D 动画"
    case lowResSuperRes = "低清超分"
    case sciFiCinema = "科幻暗场"

    var id: Self { self }

    var shortBadge: String {
        switch self {
        case .off: return "画质"
        case .old4KRestore: return "去糊"
        case .animeLineArt: return "2D动漫"
        case .animation3D: return "3D动画"
        case .lowResSuperRes: return "真人超分"
        case .sciFiCinema: return "科幻"
        }
    }

    var subtitle: String {
        switch self {
        case .off: return "关闭增强"
        case .old4KRestore: return "假4K修复"
        case .animeLineArt: return "Anime4K"
        case .animation3D: return "FSRCNN质感"
        case .lowResSuperRes: return "真人MetalFX"
        case .sciFiCinema: return "EDR暗场"
        }
    }

    var iconName: String {
        switch self {
        case .off: return "camera.filters"
        case .old4KRestore: return "sparkles.tv"
        case .animeLineArt: return "pencil.and.outline"
        case .animation3D: return "cube.transparent"
        case .lowResSuperRes: return "person.crop.rectangle"
        case .sciFiCinema: return "moon.stars.fill"
        }
    }

    var detailDescription: String {
        switch self {
        case .off:
            return "不额外修改像素，原片直通输出。"
        case .old4KRestore:
            return "专治标称 4K 但高压缩发糊老片：多尺度纯亮度去糊 + 防光晕 CAS 锐化 + 去灰提透。"
        case .animeLineArt:
            return "2D 动画专用：纯 Metal 多 Pass Anime4K 细线重建 + MetalFX 空间放大。"
        case .animation3D:
            return "3D 动画专用：MetalFX 感知重建 + 温和 CAS（关闭黑线加深），保持毛发/布料与 2× 1080p 运动清晰度。"
        case .lowResSuperRes:
            return "真人电影专用：MetalFX 感知重建 + 纯亮度去糊与胶片颗粒保护。"
        case .sciFiCinema:
            return "科幻/特效暗场专用：MetalFX 重建 + EDR 高光保护 + 暗部抗噪微对比度。"
        }
    }
}

/// 影院音频 DSP 预设（零依赖原生 AVAudioUnitEQ 驱动）
enum AudioEnhancementPreset: String, CaseIterable, Identifiable, Hashable, Sendable {
    case standard = "标准音效"
    case clearVoice = "清晰人声"
    case surround = "立体环绕"
    case superBass = "超重低音"

    var id: Self { self }

    var iconName: String {
        switch self {
        case .standard: return "waveform"
        case .clearVoice: return "person.wave.2"
        case .surround: return "hifispeaker.2"
        case .superBass: return "speaker.wave.3"
        }
    }
}

enum Anime4KQualityTier: String, Equatable, Sendable {
    case off
    case lite
    case fast
    case full

    var badgeLabel: String {
        switch self {
        case .off: return ""
        case .lite: return "Anime4K-Lite"
        case .fast: return "Anime4K-Fast"
        case .full: return "Anime4K-Full"
        }
    }
}

/// 画质增强强度档位
enum VideoEnhancementStrength: String, CaseIterable, Identifiable, Hashable, Sendable {
    case subtle = "轻度"
    case standard = "标准"
    case strong = "强力"

    var id: Self { self }

    var multiplier: Float {
        switch self {
        case .subtle: return 0.70
        case .standard: return 1.0
        case .strong: return 1.35
        }
    }
}

/// 画质对比模式（兼容播放中与暂停状态即时刷新）
enum VideoEnhancementCompareMode: String, CaseIterable, Identifiable, Hashable, Sendable {
    case off = "增强效果"
    case split = "分屏对比"
    case original = "全屏原画"

    var id: Self { self }

    var uniformValue: UInt32 {
        switch self {
        case .off: return 0
        case .split: return 1
        case .original: return 2
        }
    }
}

/// 传递给 Metal 着色器的归一化画质参数
struct VideoEnhancementParameters: Equatable, Sendable {
    let denoiseStrength: Float
    let denoiseThreshold: Float
    let casStrength: Float
    let lineDarken: Float
    let clarityStrength: Float
    let wantsSpatialUpscale: Bool
    let deblurStrength: Float
    let noiseDeadzone: Float

    init(
        denoiseStrength: Float,
        denoiseThreshold: Float,
        casStrength: Float,
        lineDarken: Float,
        clarityStrength: Float,
        wantsSpatialUpscale: Bool,
        deblurStrength: Float = 0,
        noiseDeadzone: Float = 0.012
    ) {
        self.denoiseStrength = denoiseStrength
        self.denoiseThreshold = denoiseThreshold
        self.casStrength = casStrength
        self.lineDarken = lineDarken
        self.clarityStrength = clarityStrength
        self.wantsSpatialUpscale = wantsSpatialUpscale
        self.deblurStrength = deblurStrength
        self.noiseDeadzone = noiseDeadzone
    }
}

/// 跨平台画质增强参数与超分热功耗预算规划器
enum VideoEnhancementPlanner: Sendable {
    static func parameters(
        for preset: VideoEnhancementPreset,
        strength: VideoEnhancementStrength
    ) -> VideoEnhancementParameters {
        let m = strength.multiplier
        switch preset {
        case .off:
            return VideoEnhancementParameters(
                denoiseStrength: 0,
                denoiseThreshold: 0,
                casStrength: 0,
                lineDarken: 0,
                clarityStrength: 0,
                wantsSpatialUpscale: false,
                deblurStrength: 0,
                noiseDeadzone: 0
            )
        case .old4KRestore:
            return VideoEnhancementParameters(
                denoiseStrength: 0,
                denoiseThreshold: 0.028,
                casStrength: min(1.0, max(0, 0.92 * m)),
                lineDarken: min(0.22, max(0, 0.10 * m)),
                clarityStrength: min(0.52, max(0, 0.28 * m)),
                wantsSpatialUpscale: false,
                deblurStrength: min(1.45, max(0, 0.85 * m)),
                noiseDeadzone: 0.011
            )
        case .animeLineArt:
            return VideoEnhancementParameters(
                denoiseStrength: 0,
                denoiseThreshold: 0.036,
                casStrength: min(1.0, max(0, 0.95 * m)),
                lineDarken: min(0.85, max(0, 0.55 * m)),
                clarityStrength: min(0.45, max(0, 0.22 * m)),
                wantsSpatialUpscale: true,
                deblurStrength: min(1.30, max(0, 0.72 * m)),
                noiseDeadzone: 0.016
            )
        case .animation3D:
            return VideoEnhancementParameters(
                denoiseStrength: 0,
                denoiseThreshold: 0.032,
                casStrength: min(0.65, max(0, 0.42 * m)),
                lineDarken: 0,
                clarityStrength: min(0.38, max(0, 0.20 * m)),
                wantsSpatialUpscale: true,
                deblurStrength: min(0.85, max(0, 0.45 * m)),
                noiseDeadzone: 0.014
            )
        case .lowResSuperRes:
            return VideoEnhancementParameters(
                denoiseStrength: 0,
                denoiseThreshold: 0.030,
                casStrength: min(1.0, max(0, 0.88 * m)),
                lineDarken: min(0.12, max(0, 0.05 * m)),
                clarityStrength: min(0.44, max(0, 0.24 * m)),
                wantsSpatialUpscale: true,
                deblurStrength: min(1.35, max(0, 0.82 * m)),
                noiseDeadzone: 0.015
            )
        case .sciFiCinema:
            return VideoEnhancementParameters(
                denoiseStrength: 0,
                denoiseThreshold: 0.040,
                casStrength: min(0.75, max(0, 0.48 * m)),
                lineDarken: 0,
                clarityStrength: min(0.55, max(0, 0.38 * m)),
                wantsSpatialUpscale: true,
                deblurStrength: min(0.80, max(0, 0.42 * m)),
                noiseDeadzone: 0.024
            )
        }
    }

    /// 全温域维持满血空间超分预算（已移除发热降档；依靠精确视口像素与后级降采样实现无损降温）
    static func effectiveUpscaleBudget(
        outputFPS: Double,
        thermalState: ProcessInfo.ThermalState
    ) -> (allowSpatialUpscale: Bool, maxLongSide: Int, maxShortSide: Int) {
        _ = thermalState
        if outputFPS > 65.0 {
            return (allowSpatialUpscale: true, maxLongSide: 2560, maxShortSide: 1440)
        }
        return (allowSpatialUpscale: true, maxLongSide: 3840, maxShortSide: 2160)
    }

    static func drawableCappedUpscaleBudget(
        upscaleBudget: (allowSpatialUpscale: Bool, maxLongSide: Int, maxShortSide: Int),
        drawableWidth: Int,
        drawableHeight: Int
    ) -> (allowSpatialUpscale: Bool, maxLongSide: Int, maxShortSide: Int) {
        let drawLong = max(drawableWidth, drawableHeight)
        let drawShort = min(drawableWidth, drawableHeight)
        guard drawLong >= 1280 && drawShort >= 720 else { return upscaleBudget }
        let cappedLong = min(upscaleBudget.maxLongSide, max(2560, drawLong))
        let cappedShort = min(upscaleBudget.maxShortSide, max(1440, drawShort))
        return (upscaleBudget.allowSpatialUpscale, cappedLong, cappedShort)
    }

    /// 贴合有效视频显示视口像素封顶：对 iPad Pro 11 寸 (~10:7, 2388×1668 / 2420×1668) 播放 16:9 / 21:9 影片时按真实画面区封顶，消除黑边区过超分至 2560×1440 后二次缩小的画质柔化与带宽浪费
    static func activeVideoViewportPixels(
        videoWidth: Int,
        videoHeight: Int,
        drawableWidth: Int,
        drawableHeight: Int,
        aspectFill: Bool = false
    ) -> (width: Int, height: Int) {
        guard videoWidth >= 64, videoHeight >= 64, drawableWidth >= 64, drawableHeight >= 64 else {
            return (drawableWidth, drawableHeight)
        }
        if aspectFill {
            return (drawableWidth, drawableHeight)
        }
        let scale = min(Double(drawableWidth) / Double(videoWidth), Double(drawableHeight) / Double(videoHeight))
        guard scale.isFinite, scale > 0 else {
            return (drawableWidth, drawableHeight)
        }
        let rawW = Int(round(Double(videoWidth) * scale))
        let rawH = Int(round(Double(videoHeight) * scale))
        let evenW = min(drawableWidth, max(64, rawW + (rawW % 2)))
        let evenH = min(drawableHeight, max(64, rawH + (rawH % 2)))
        return (evenW, evenH)
    }

    static func viewportMatchedUpscaleBudget(
        upscaleBudget: (allowSpatialUpscale: Bool, maxLongSide: Int, maxShortSide: Int),
        drawableWidth: Int,
        drawableHeight: Int,
        videoWidth: Int = 0,
        videoHeight: Int = 0,
        aspectFill: Bool = false
    ) -> (allowSpatialUpscale: Bool, maxLongSide: Int, maxShortSide: Int) {
        let effectiveViewport = (videoWidth >= 64 && videoHeight >= 64)
            ? activeVideoViewportPixels(
                videoWidth: videoWidth,
                videoHeight: videoHeight,
                drawableWidth: drawableWidth,
                drawableHeight: drawableHeight,
                aspectFill: aspectFill
            )
            : (width: drawableWidth, height: drawableHeight)
        let drawLong = max(effectiveViewport.width, effectiveViewport.height)
        let drawShort = min(effectiveViewport.width, effectiveViewport.height)
        guard max(drawableWidth, drawableHeight) >= 1280 && min(drawableWidth, drawableHeight) >= 720 else {
            return upscaleBudget
        }
        let cappedLong = min(upscaleBudget.maxLongSide, max(1920, drawLong))
        let cappedShort = min(upscaleBudget.maxShortSide, max(800, drawShort))
        return (upscaleBudget.allowSpatialUpscale, cappedLong, cappedShort)
    }

    static func recommendedUpscaleDimensions(
        inputWidth: Int,
        inputHeight: Int,
        maxLongSide: Int = 3840,
        maxShortSide: Int = 2160
    ) -> (width: Int, height: Int)? {
        guard inputWidth >= 64, inputHeight >= 64 else { return nil }
        if max(inputWidth, inputHeight) >= maxLongSide || min(inputWidth, inputHeight) >= maxShortSide {
            return nil
        }

        let isLandscape = inputWidth >= inputHeight
        let capW = isLandscape ? maxLongSide : maxShortSide
        let capH = isLandscape ? maxShortSide : maxLongSide
        let targetScale = min(
            2.0,
            min(Double(capW) / Double(inputWidth), Double(capH) / Double(inputHeight))
        )
        guard targetScale >= 1.08 else { return nil }

        let rawW = Int(floor(Double(inputWidth) * targetScale))
        let rawH = Int(floor(Double(inputHeight) * targetScale))
        let outW = max(64, rawW - (rawW % 2))
        let outH = max(64, rawH - (rawH % 2))
        guard outW > inputWidth && outH > inputHeight else { return nil }
        return (outW, outH)
    }

    static func shouldSkipRedundantMetalFXPass(
        preset: VideoEnhancementPreset,
        inputWidth: Int,
        inputHeight: Int,
        outputWidth: Int,
        outputHeight: Int,
        drawableWidth: Int,
        drawableHeight: Int,
        outputFPS: Double
    ) -> Bool {
        guard preset == .lowResSuperRes || preset == .animation3D || preset == .sciFiCinema, outputFPS > 32.0 else { return false }
        let drawLong = max(drawableWidth, drawableHeight)
        let inLong = max(inputWidth, inputHeight)
        if drawLong >= 1280 && inLong > 0 && Double(drawLong) < Double(inLong) * 1.18 {
            return true
        }
        return Double(max(outputWidth, outputHeight)) < Double(inLong) * 1.15
    }

    static func effectiveMetalFXOutputDimensions(
        preset: VideoEnhancementPreset,
        inputWidth: Int,
        inputHeight: Int,
        drawableWidth: Int,
        drawableHeight: Int,
        outputFPS: Double,
        cappedBudget: (allowSpatialUpscale: Bool, maxLongSide: Int, maxShortSide: Int)
    ) -> (width: Int, height: Int)? {
        let isLargeTablet = OpticalFlowResolutionPlanner.isLargeTabletDisplay(
            screenMaxLongSide: max(drawableWidth, drawableHeight),
            screenMaxShortSide: min(drawableWidth, drawableHeight)
        )
        let highFPSLongCap = isLargeTablet ? max(1920, cappedBudget.maxLongSide) : 1920
        let highFPSShortCap = isLargeTablet ? max(1080, cappedBudget.maxShortSide) : 1080
        let effectiveMaxLong = outputFPS > 95.0 ? min(cappedBudget.maxLongSide, highFPSLongCap) : cappedBudget.maxLongSide
        let effectiveMaxShort = outputFPS > 95.0 ? min(cappedBudget.maxShortSide, highFPSShortCap) : cappedBudget.maxShortSide
        guard let outDims = recommendedUpscaleDimensions(
            inputWidth: inputWidth,
            inputHeight: inputHeight,
            maxLongSide: effectiveMaxLong,
            maxShortSide: effectiveMaxShort
        ) else { return nil }
        if shouldSkipRedundantMetalFXPass(
            preset: preset,
            inputWidth: inputWidth,
            inputHeight: inputHeight,
            outputWidth: outDims.width,
            outputHeight: outDims.height,
            drawableWidth: drawableWidth,
            drawableHeight: drawableHeight,
            outputFPS: outputFPS
        ) {
            return nil
        }
        return outDims
    }

    static func effectiveDirectDrawParameters(
        base: VideoEnhancementParameters,
        preset: VideoEnhancementPreset,
        inputWidth: Int,
        inputHeight: Int,
        outputFPS: Double
    ) -> (params: VideoEnhancementParameters, is4KGatedDirectDraw: Bool) {
        _ = outputFPS
        guard preset == .lowResSuperRes,
              SuperResolutionPolicy.isAlready4K(width: inputWidth, height: inputHeight) else {
            return (base, false)
        }
        let gated = VideoEnhancementParameters(
            denoiseStrength: 0,
            denoiseThreshold: base.denoiseThreshold,
            casStrength: min(base.casStrength, 0.22),
            lineDarken: 0,
            clarityStrength: min(base.clarityStrength, 0.10),
            wantsSpatialUpscale: false,
            deblurStrength: 0,
            noiseDeadzone: base.noiseDeadzone
        )
        return (gated, true)
    }

    static func postMetalFXBalancedParameters(
        base: VideoEnhancementParameters,
        preset: VideoEnhancementPreset,
        outputFPS: Double,
        scaleRatio: Double = 2.0,
        isDownsampledOpticalFlow: Bool = false
    ) -> VideoEnhancementParameters {
        guard preset == .lowResSuperRes || preset == .animation3D || preset == .sciFiCinema, outputFPS > 20.0 else { return base }
        // 4K 降采样光流（如 1920×804 或 1280×536+VTSR→1920×804→2388×998）即使末端 scaleRatio<1.30，仍须保留温和 CAS 与轻度感知去模糊
        if isDownsampledOpticalFlow {
            return VideoEnhancementParameters(
                denoiseStrength: base.denoiseStrength,
                denoiseThreshold: base.denoiseThreshold,
                casStrength: min(max(base.casStrength, 0.42), 0.62),
                lineDarken: 0,
                clarityStrength: base.clarityStrength * 0.35,
                wantsSpatialUpscale: base.wantsSpatialUpscale,
                deblurStrength: outputFPS > 95.0 ? 0 : min(base.deblurStrength * 0.45, 0.32),
                noiseDeadzone: max(0.010, base.noiseDeadzone * 0.85)
            )
        }
        // MetalFX 已完成神经网络边缘与细节重建：始终关闭冗余后级 deblur/lineDarken 防止白边光晕与过热；
        // 小幅度放大 (<1.30×，如 1080p→1290p OLED 1:1) 且 >32fps 时省略 5-tap 邻域 CAS，纹理采样直降 5~9 倍
        let isMildHighFPSUpscale = (scaleRatio < 1.30 && outputFPS > 32.0)
        return VideoEnhancementParameters(
            denoiseStrength: base.denoiseStrength,
            denoiseThreshold: base.denoiseThreshold,
            casStrength: isMildHighFPSUpscale ? 0 : min(base.casStrength, 0.45),
            lineDarken: 0,
            clarityStrength: base.clarityStrength * (isMildHighFPSUpscale ? 0.35 : 0.40),
            wantsSpatialUpscale: base.wantsSpatialUpscale,
            deblurStrength: 0,
            noiseDeadzone: base.noiseDeadzone
        )
    }

    static func shouldBypassForDolbyVision(isDolbyVision: Bool) -> Bool {
        isDolbyVision
    }

    static func recommendedAnime4KTier(
        preset: VideoEnhancementPreset,
        outputFPS: Double,
        thermalState: ProcessInfo.ThermalState,
        isInterpolationEnabled: Bool
    ) -> Anime4KQualityTier {
        _ = thermalState
        _ = isInterpolationEnabled
        guard preset == .animeLineArt else { return .off }
        return outputFPS > 65.0 ? .fast : .full
    }
}
