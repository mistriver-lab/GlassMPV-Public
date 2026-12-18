import Foundation
import VideoToolbox

/// 跨平台分辨率自适应与双后端候选规划器（自动将 4K 降档至 1080p/720p/540p 等比偶对齐档位）
enum OpticalFlowResolutionPlanner: Sendable {
    struct DimensionBounds: Equatable, Sendable {
        let minWidth: Int
        let minHeight: Int
        let maxWidth: Int
        let maxHeight: Int
    }

    static func alignEven(_ value: Int, minimum: Int = 64) -> Int {
        let clamped = max(minimum, value)
        return clamped - (clamped % 2)
    }

    static func fitProportionally(
        width: Int,
        height: Int,
        maxLongSide: Int,
        maxShortSide: Int
    ) -> (width: Int, height: Int) {
        let safeW = max(2, width)
        let safeH = max(2, height)
        let capW = safeW >= safeH ? maxLongSide : maxShortSide
        let capH = safeW >= safeH ? maxShortSide : maxLongSide
        let scale = min(1.0, min(Double(capW) / Double(safeW), Double(capH) / Double(safeH)))
        let scaledW = alignEven(Int(floor(Double(safeW) * scale)))
        let scaledH = alignEven(Int(floor(Double(safeH) * scale)))
        return (scaledW, scaledH)
    }

    static func clampToBounds(
        width: Int,
        height: Int,
        bounds: DimensionBounds?
    ) -> (width: Int, height: Int)? {
        var w = alignEven(width)
        var h = alignEven(height)
        guard let bounds else {
            return (w, h)
        }
        if bounds.maxWidth > 0 && bounds.maxHeight > 0 {
            if w > bounds.maxWidth || h > bounds.maxHeight {
                let scale = min(Double(bounds.maxWidth) / Double(w), Double(bounds.maxHeight) / Double(h))
                w = alignEven(Int(floor(Double(w) * scale)))
                h = alignEven(Int(floor(Double(h) * scale)))
            }
        }
        if bounds.minWidth > 0 && w < bounds.minWidth {
            return nil
        }
        if bounds.minHeight > 0 && h < bounds.minHeight {
            return nil
        }
        return (w, h)
    }

    static func lowLatencyExponent(forInterpolatedFrames count: Int) -> Int {
        if count <= 1 {
            return 1
        }
        if count <= 3 {
            return 2
        }
        return 3
    }

    static func isHeavyPixelFormat(_ format: OSType) -> Bool {
        format == kCVPixelFormatType_64RGBAHalf || format == kCVPixelFormatType_128RGBAFloat
    }

    static func selectOptimalPixelFormat(from supported: [OSType], prefer10Bit: Bool) -> OSType {
        let fallbackDefault = prefer10Bit
            ? kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
            : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        guard !supported.isEmpty else { return fallbackDefault }

        let yuv10: [OSType] = [
            kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange,
            kCVPixelFormatType_420YpCbCr10BiPlanarFullRange
        ]
        let yuv8: [OSType] = [
            kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
        ]
        let lossless10: [OSType] = [
            HEVCFormatNormalizer.fourCCCode("&xv0"),
            HEVCFormatNormalizer.fourCCCode("&xf0")
        ]
        let lossless8: [OSType] = [
            HEVCFormatNormalizer.fourCCCode("&8v0"),
            HEVCFormatNormalizer.fourCCCode("&8f0")
        ]
        let rgb32: [OSType] = [
            kCVPixelFormatType_32BGRA,
            kCVPixelFormatType_32RGBA,
            kCVPixelFormatType_32ARGB,
            HEVCFormatNormalizer.fourCCCode("&BGA")
        ]

        var preferredOrder: [OSType] = []
        if prefer10Bit {
            preferredOrder.append(contentsOf: yuv10)
            preferredOrder.append(contentsOf: yuv8)
            preferredOrder.append(contentsOf: lossless10)
            preferredOrder.append(contentsOf: lossless8)
        } else {
            preferredOrder.append(contentsOf: yuv8)
            preferredOrder.append(contentsOf: yuv10)
            preferredOrder.append(contentsOf: lossless8)
            preferredOrder.append(contentsOf: lossless10)
        }
        preferredOrder.append(contentsOf: rgb32)

        for candidate in preferredOrder where supported.contains(candidate) {
            return candidate
        }
        if let nonHeavy = supported.first(where: { !isHeavyPixelFormat($0) }) {
            return nonHeavy
        }
        if supported.contains(kCVPixelFormatType_64RGBAHalf) {
            return kCVPixelFormatType_64RGBAHalf
        }
        return supported.first ?? fallbackDefault
    }

    static func nativeDecodePixelFormats(prefer10Bit: Bool, preferredPixelFormat: OSType) -> [OSType] {
        let baseOrder: [OSType] = prefer10Bit ? [
            kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange,
            kCVPixelFormatType_420YpCbCr10BiPlanarFullRange,
            kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
            kCVPixelFormatType_32BGRA
        ] : [
            kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
            kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange,
            kCVPixelFormatType_420YpCbCr10BiPlanarFullRange,
            kCVPixelFormatType_32BGRA
        ]

        var result: [OSType] = []
        if !isHeavyPixelFormat(preferredPixelFormat), baseOrder.contains(preferredPixelFormat) {
            result.append(preferredPixelFormat)
        }
        for fmt in baseOrder where !result.contains(fmt) {
            result.append(fmt)
        }
        return result
    }

    static func recommendedQueueLimits(targetFPS: Double, isHeavyPixelFormat: Bool = false) -> (maxQueued: Int, prebuffer: Int) {
        let clampedFPS = max(24.0, min(120.0, targetFPS.isFinite ? targetFPS : 48.0))
        var maxQueued = max(24, min(72, Int((clampedFPS * 0.5).rounded())))
        var prebuffer = max(6, min(18, Int((clampedFPS * 0.15).rounded())))
        if isHeavyPixelFormat {
            maxQueued = min(30, max(16, maxQueued))
            prebuffer = min(10, max(4, prebuffer))
        }
        return (maxQueued: maxQueued, prebuffer: prebuffer)
    }

    static func effectiveDisplayRefreshTargetFPS(
        baseTargetFPS: Double,
        playbackSpeed: Double,
        isPictureInPictureActive: Bool = false
    ) -> Double {
        let safeBase = (baseTargetFPS.isFinite && baseTargetFPS > 1.0) ? baseTargetFPS : 48.0
        let safeSpeed = (playbackSpeed.isFinite && playbackSpeed > 0) ? min(3.0, max(1.0, playbackSpeed)) : 1.0
        let scaled = safeBase * safeSpeed
        if isPictureInPictureActive {
            return min(60.0, scaled)
        }
        return scaled
    }

    static func speedAdjustedMaxLateGraceSeconds(
        baseGraceSeconds: Double = 0.120,
        playbackSpeed: Double
    ) -> Double {
        let safeBase = max(0.040, baseGraceSeconds.isFinite ? baseGraceSeconds : 0.120)
        let safeSpeed = (playbackSpeed.isFinite && playbackSpeed > 0) ? min(3.0, max(1.0, playbackSpeed)) : 1.0
        return safeBase * safeSpeed
    }

    static func effectiveWallClockSourceIntervalMs(
        sourceFPS: Double,
        playbackSpeed: Double
    ) -> Double {
        let safeFPS = max(12.0, sourceFPS.isFinite ? sourceFPS : 24.0)
        let safeSpeed = (playbackSpeed.isFinite && playbackSpeed > 0) ? min(3.0, max(1.0, playbackSpeed)) : 1.0
        return (1000.0 / safeFPS) / safeSpeed
    }

    /// 高倍速光流自动旁路策略：保留 24/30fps @ 1.5x 实时补帧；仅在 >=1.95x 或源帧率×倍速 >=58fps 时直通原画
    static func shouldBypassOpticalFlowForPlaybackSpeed(
        sourceFPS: Double,
        playbackSpeed: Double
    ) -> Bool {
        let safeFPS = max(12.0, sourceFPS.isFinite ? sourceFPS : 24.0)
        let safeSpeed = (playbackSpeed.isFinite && playbackSpeed > 0) ? min(3.0, max(0.25, playbackSpeed)) : 1.0
        guard safeSpeed > 1.05 else { return false }
        return safeSpeed >= 1.95 || (safeFPS * safeSpeed) >= 58.0
    }

    /// 倍速播放时临时封顶光流目标档位，避免媒体时间轴插帧叠加倍速超出物理屏幕上限（如 120fps × 1.5x = 180fps）
    static func speedCappedTargetTier(
        requestedTier: OpticalFlowTargetFPS,
        sourceFPS: Double,
        playbackSpeed: Double,
        maxScreenFPS: Int = 120
    ) -> OpticalFlowTargetFPS {
        let safeSrc = max(12.0, sourceFPS.isFinite ? sourceFPS : 24.0)
        let safeSpeed = (playbackSpeed.isFinite && playbackSpeed > 0) ? min(3.0, max(0.25, playbackSpeed)) : 1.0
        guard safeSpeed > 1.05 else { return requestedTier }
        let capHz = Double(max(60, maxScreenFPS)) + 2.0
        var tier = requestedTier
        while tier.effectiveTargetFPS(sourceFPS: safeSrc) * safeSpeed > capHz,
              let lower = tier.nextLowerTier {
            tier = lower
        }
        return tier
    }

    /// 低倍速（如 1.25x）禁止 budgetGuard 因墙钟预算压缩而永久降分辨率
    static func shouldSuppressResolutionDowngradeForPlaybackSpeed(_ playbackSpeed: Double) -> Bool {
        let safeSpeed = (playbackSpeed.isFinite && playbackSpeed > 0) ? min(3.0, max(0.25, playbackSpeed)) : 1.0
        return safeSpeed > 1.05
    }

    static func recommendedDisplayFrameRateRange(
        targetFPS: Double,
        isInterpolationEnabled: Bool = true,
        maxScreenFPS: Int = 120,
        isLowPowerMode: Bool = false
    ) -> (minimum: Float, maximum: Float, preferred: Float) {
        let safeFPS = (targetFPS.isFinite && targetFPS > 1.0) ? targetFPS : 48.0
        if isInterpolationEnabled {
            if maxScreenFPS >= 120 {
                if safeFPS >= 47.0 && safeFPS <= 48.5 {
                    return (48, 48, 48)
                }
                if isLowPowerMode || safeFPS <= 60.5 {
                    return (60, 60, 60)
                }
                return (120, 120, 120)
            }
            return (60, 60, 60)
        }
        if safeFPS <= 60.0 {
            return (60, 60, 60)
        }
        if maxScreenFPS >= 120 && !isLowPowerMode {
            return (60, 120, 120)
        }
        return (60, 60, 60)
    }

    static func recommendedDecodeDimensions(
        sourceWidth: Int,
        sourceHeight: Int,
        forOpticalFlow: Bool
    ) -> (width: Int, height: Int)? {
        guard forOpticalFlow, sourceWidth >= 2, sourceHeight >= 2 else { return nil }
        if max(sourceWidth, sourceHeight) <= 1920 && min(sourceWidth, sourceHeight) <= 1080 {
            return nil
        }
        return fitProportionally(
            width: sourceWidth,
            height: sourceHeight,
            maxLongSide: 1920,
            maxShortSide: 1080
        )
    }

    /// 仅作为高温 (.serious/.critical) 建议上限评估工具保留；实际运行由 `effectivePowerThermalCap` 控制且当前不强降用户帧率。
    static func thermalMaxTargetTier(for state: ProcessInfo.ThermalState) -> OpticalFlowTargetFPS? {
        switch state {
        case .nominal, .fair:
            return nil
        case .serious, .critical:
            return .x2
        @unknown default:
            return nil
        }
    }

    static func targetTierRank(_ tier: OpticalFlowTargetFPS) -> Int {
        switch tier {
        case .x2: return 0
        case .fps60: return 1
        case .fps120: return 2
        }
    }

    static func exceedsThermalCap(
        active: OpticalFlowTargetFPS,
        thermalState: ProcessInfo.ThermalState
    ) -> OpticalFlowTargetFPS? {
        guard let cap = thermalMaxTargetTier(for: thermalState) else { return nil }
        return targetTierRank(active) > targetTierRank(cap) ? cap : nil
    }

    static func effectivePowerThermalCap(
        active: OpticalFlowTargetFPS,
        thermalState: ProcessInfo.ThermalState,
        isLowPowerMode: Bool
    ) -> (tier: OpticalFlowTargetFPS, reason: String)? {
        // 已取消发热与低电量自动降档限帧：保持用户手动选择的帧率档位，卡顿时由用户自主切换
        _ = active
        _ = thermalState
        _ = isLowPowerMode
        return nil
    }

    static func buildCandidatePlan(
        sourceWidth: Int,
        sourceHeight: Int,
        requestedSpatial2x: Bool,
        lowLatencySupported: Bool,
        frcSupported: Bool,
        lowLatencyBounds: DimensionBounds? = nil,
        frcBounds: DimensionBounds? = nil,
        preferFRC: Bool = false,
        maxInterpolatedFrames: Int = 1
    ) -> [OpticalFlowCandidate] {
        guard lowLatencySupported || frcSupported else { return [] }
        let safeW = max(2, sourceWidth)
        let safeH = max(2, sourceHeight)
        let safeMaxInterp = max(1, maxInterpolatedFrames)

        let caps: [(Int, Int)]
        if safeMaxInterp >= 2 {
            // 2 相及以上（60/72/96/120fps）：统一从 720p 起跑并支持降至 540p/480p，避免 1080p 超预算
            caps = [
                (1280, 720),
                (960, 540),
                (854, 480)
            ]
        } else {
            caps = [
                (1920, 1080),
                (1280, 720),
                (960, 540)
            ]
        }
        var tiers: [(width: Int, height: Int)] = []
        for (longCap, shortCap) in caps {
            let fitted = fitProportionally(
                width: safeW,
                height: safeH,
                maxLongSide: longCap,
                maxShortSide: shortCap
            )
            if !tiers.contains(where: { $0.width == fitted.width && $0.height == fitted.height }) {
                tiers.append(fitted)
            }
        }

        var plan: [OpticalFlowCandidate] = []
        func appendCandidate(_ candidate: OpticalFlowCandidate) {
            if !plan.contains(candidate) {
                plan.append(candidate)
            }
        }

        let allowSpatial2x = requestedSpatial2x
            && !preferFRC
            && safeMaxInterp == 1
            && lowLatencySupported
            && !SuperResolutionPolicy.isAlready4K(width: safeW, height: safeH)

        if allowSpatial2x,
           let topTier = tiers.first,
           let bounded = clampToBounds(width: topTier.width, height: topTier.height, bounds: lowLatencyBounds) {
            appendCandidate(
                OpticalFlowCandidate(
                    backend: .lowLatency,
                    width: bounded.width,
                    height: bounded.height,
                    spatial2x: true,
                    maxInterpolatedFrames: 1
                )
            )
        }

        if preferFRC {
            for tier in tiers {
                if frcSupported,
                   let bounded = clampToBounds(width: tier.width, height: tier.height, bounds: frcBounds) {
                    appendCandidate(
                        OpticalFlowCandidate(
                            backend: .frameRateConversion,
                            width: bounded.width,
                            height: bounded.height,
                            spatial2x: false,
                            maxInterpolatedFrames: safeMaxInterp
                        )
                    )
                }
            }
            for tier in tiers {
                if lowLatencySupported,
                   let bounded = clampToBounds(width: tier.width, height: tier.height, bounds: lowLatencyBounds) {
                    appendCandidate(
                        OpticalFlowCandidate(
                            backend: .lowLatency,
                            width: bounded.width,
                            height: bounded.height,
                            spatial2x: false,
                            maxInterpolatedFrames: safeMaxInterp
                        )
                    )
                }
            }
        } else {
            for tier in tiers {
                if lowLatencySupported,
                   let bounded = clampToBounds(width: tier.width, height: tier.height, bounds: lowLatencyBounds) {
                    appendCandidate(
                        OpticalFlowCandidate(
                            backend: .lowLatency,
                            width: bounded.width,
                            height: bounded.height,
                            spatial2x: false,
                            maxInterpolatedFrames: safeMaxInterp
                        )
                    )
                }
            }
            for tier in tiers {
                if frcSupported,
                   let bounded = clampToBounds(width: tier.width, height: tier.height, bounds: frcBounds) {
                    appendCandidate(
                        OpticalFlowCandidate(
                            backend: .frameRateConversion,
                            width: bounded.width,
                            height: bounded.height,
                            spatial2x: false,
                            maxInterpolatedFrames: safeMaxInterp
                        )
                    )
                }
            }
        }

        return plan
    }
}

/// 单个插帧槽位的归一化相位与对应显示时间戳
struct OpticalFlowPhaseSlot: Equatable, Sendable {
    let phase: Float
    let pts: Double
}

/// 相位调度器针对一对源帧输出的插帧槽位与当前源帧是否送显指令
struct OpticalFlowPhaseStep: Equatable, Sendable {
    let interpolatedSlots: [OpticalFlowPhaseSlot]
    let shouldEmitOriginalFrame: Bool
}

/// 跨平台光流多档位相位调度器（支持整倍等分与非整倍时间栅格重采样，如 24→60/72/96/120）
struct OpticalFlowPhaseScheduler: Sendable {
    let targetTier: OpticalFlowTargetFPS
    let sourceFPS: Double
    let effectiveTargetFPS: Double
    private let exactIntegerMultiplier: Int?
    private var nextGridPTS: Double?

    init(targetTier: OpticalFlowTargetFPS, sourceFPS: Double) {
        let safeSrc = (sourceFPS.isFinite && sourceFPS > 1.0) ? sourceFPS : 24.0
        self.targetTier = targetTier
        self.sourceFPS = safeSrc
        let resolvedTarget = targetTier.effectiveTargetFPS(sourceFPS: safeSrc)
        self.effectiveTargetFPS = resolvedTarget

        if targetTier == .x2 {
            self.exactIntegerMultiplier = 2
        } else {
            let ratio = resolvedTarget / safeSrc
            if ratio <= 1.05 {
                self.exactIntegerMultiplier = 1
            } else {
                let rounded = Int(ratio.rounded())
                if rounded >= 2 && abs(ratio - Double(rounded)) <= 0.03 {
                    self.exactIntegerMultiplier = min(9, rounded)
                } else {
                    self.exactIntegerMultiplier = nil
                }
            }
        }
    }

    mutating func reset() {
        nextGridPTS = nil
    }

    mutating func planStep(
        previousPTS: Double,
        currentPTS: Double,
        maxAllowedSlots: Int = 8
    ) -> OpticalFlowPhaseStep {
        let dt = currentPTS - previousPTS
        guard dt.isFinite, dt > 0 else {
            return OpticalFlowPhaseStep(interpolatedSlots: [], shouldEmitOriginalFrame: true)
        }
        let maxSlots = max(1, maxAllowedSlots)

        if let mult = exactIntegerMultiplier {
            if mult <= 1 {
                return OpticalFlowPhaseStep(interpolatedSlots: [], shouldEmitOriginalFrame: true)
            }
            let count = min(maxSlots, mult - 1)
            var slots: [OpticalFlowPhaseSlot] = []
            slots.reserveCapacity(count)
            for k in 1...count {
                let phase = Float(k) / Float(count + 1)
                let pts = previousPTS + Double(phase) * dt
                slots.append(OpticalFlowPhaseSlot(phase: phase, pts: pts))
            }
            return OpticalFlowPhaseStep(interpolatedSlots: slots, shouldEmitOriginalFrame: true)
        }

        let targetStep = 1.0 / max(effectiveTargetFPS, 1.0)
        let snapEpsilon = min(targetStep * 0.08, dt * 0.04)

        if let existing = nextGridPTS {
            if existing < previousPTS - targetStep * 0.5 || existing > currentPTS + dt {
                nextGridPTS = previousPTS + targetStep
            }
        } else {
            nextGridPTS = previousPTS + targetStep
        }

        var slots: [OpticalFlowPhaseSlot] = []
        var shouldEmitOriginal = false

        while let t = nextGridPTS, t <= currentPTS + snapEpsilon {
            nextGridPTS = t + targetStep
            if abs(t - previousPTS) <= snapEpsilon {
                continue
            }
            if abs(t - currentPTS) <= snapEpsilon {
                shouldEmitOriginal = true
                continue
            }
            var rawPhase = Float((t - previousPTS) / dt)
            rawPhase = min(max(rawPhase, 0.01), 0.99)
            if let lastPhase = slots.last?.phase, rawPhase <= lastPhase {
                rawPhase = min(0.995, lastPhase + 0.001)
            }
            if rawPhase < 0.995, slots.count < maxSlots {
                slots.append(OpticalFlowPhaseSlot(phase: rawPhase, pts: t))
            }
        }

        return OpticalFlowPhaseStep(
            interpolatedSlots: slots,
            shouldEmitOriginalFrame: shouldEmitOriginal
        )
    }
}

/// 跨平台光流算力预算守卫：持续超预算或追帧跳过时执行「先降分辨率，再降目标帧率档位」
struct OpticalFlowBudgetGuard: Sendable {
    enum Action: Equatable, Sendable {
        case keep
        case downgradeResolution
        case downgradeTargetFPS
    }

    let windowSize: Int
    let overloadRatioThreshold: Double
    let consecutiveOverloadWindowsRequired: Int
    let maxConsecutiveCatchUpSkips: Int; let cooldownPairs: Int
    let severeOverloadRatioThreshold: Double; let consecutiveSevereOverloadPairsRequired: Int
    private var windowRatios: [Double] = []
    private var consecutiveOverloadWindows: Int = 0; private var consecutiveSkips: Int = 0
    private var consecutiveSevereOverloadPairs: Int = 0; private var cooldownRemaining: Int = 0

    init(
        windowSize: Int = 12, overloadRatioThreshold: Double = 0.88,
        consecutiveOverloadWindowsRequired: Int = 2, maxConsecutiveCatchUpSkips: Int = 4,
        cooldownPairs: Int = 24, severeOverloadRatioThreshold: Double = 2.2,
        consecutiveSevereOverloadPairsRequired: Int = 3
    ) {
        self.windowSize = max(1, windowSize); self.overloadRatioThreshold = overloadRatioThreshold
        self.consecutiveOverloadWindowsRequired = max(1, consecutiveOverloadWindowsRequired)
        self.maxConsecutiveCatchUpSkips = max(1, maxConsecutiveCatchUpSkips)
        self.cooldownPairs = max(0, cooldownPairs)
        self.severeOverloadRatioThreshold = max(1.5, severeOverloadRatioThreshold)
        self.consecutiveSevereOverloadPairsRequired = max(1, consecutiveSevereOverloadPairsRequired)
    }

    mutating func reset() {
        windowRatios.removeAll(keepingCapacity: true)
        consecutiveOverloadWindows = 0; consecutiveSkips = 0
        consecutiveSevereOverloadPairs = 0; cooldownRemaining = 0
    }

    mutating func recordPair(
        processMs: Double,
        sourceIntervalMs: Double,
        skippedForCatchUp: Bool,
        canDowngradeResolution: Bool,
        canDowngradeTargetFPS: Bool
    ) -> Action {
        if cooldownRemaining > 0 {
            cooldownRemaining -= 1
            return .keep
        }

        if skippedForCatchUp {
            consecutiveSkips += 1
            if consecutiveSkips >= maxConsecutiveCatchUpSkips {
                return triggerDowngrade(
                    canDowngradeResolution: canDowngradeResolution,
                    canDowngradeTargetFPS: canDowngradeTargetFPS
                )
            }
            return .keep
        }

        consecutiveSkips = 0
        let safeInterval = max(sourceIntervalMs, 4.0)
        let ratio = max(0, processMs) / safeInterval
        if ratio >= severeOverloadRatioThreshold {
            consecutiveSevereOverloadPairs += 1
            if consecutiveSevereOverloadPairs >= consecutiveSevereOverloadPairsRequired {
                return triggerDowngrade(
                    canDowngradeResolution: canDowngradeResolution,
                    canDowngradeTargetFPS: canDowngradeTargetFPS
                )
            }
        } else {
            consecutiveSevereOverloadPairs = 0
        }
        windowRatios.append(ratio)

        if windowRatios.count >= windowSize {
            let avgRatio = windowRatios.reduce(0, +) / Double(windowRatios.count)
            windowRatios.removeAll(keepingCapacity: true)
            if avgRatio > overloadRatioThreshold {
                consecutiveOverloadWindows += 1
                if consecutiveOverloadWindows >= consecutiveOverloadWindowsRequired {
                    return triggerDowngrade(
                        canDowngradeResolution: canDowngradeResolution,
                        canDowngradeTargetFPS: canDowngradeTargetFPS
                    )
                }
            } else {
                consecutiveOverloadWindows = 0
            }
        }

        return .keep
    }

    private mutating func triggerDowngrade(canDowngradeResolution: Bool, canDowngradeTargetFPS: Bool) -> Action {
        windowRatios.removeAll(keepingCapacity: true)
        consecutiveOverloadWindows = 0
        consecutiveSkips = 0
        consecutiveSevereOverloadPairs = 0
        cooldownRemaining = cooldownPairs

        if canDowngradeResolution {
            return .downgradeResolution
        }
        if canDowngradeTargetFPS {
            return .downgradeTargetFPS
        }
        return .keep
    }
}
