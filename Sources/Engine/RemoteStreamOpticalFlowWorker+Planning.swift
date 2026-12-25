import CoreVideo
import Foundation

enum RemoteOpticalFlowPayload: @unchecked Sendable {
    case pixelBuffer(CVPixelBuffer)
    case detailAssistedPixelBuffer(buffer: CVPixelBuffer, prevRaw: CVPixelBuffer, currRaw: CVPixelBuffer, phase: Float)
    case flowWarped(
        prevBuffer: CVPixelBuffer, currBuffer: CVPixelBuffer,
        forwardFlow: CVPixelBuffer, backwardFlow: CVPixelBuffer,
        phase: Float, flowSignX: Float = 1.0, flowSignY: Float = 1.0, isNormalizedUV: Bool = false
    )
    case metalFlowWarped(
        prevBuffer: CVPixelBuffer, currBuffer: CVPixelBuffer,
        forwardFlow: SendableMetalTexture, backwardFlow: SendableMetalTexture,
        phase: Float, isSceneCut: Bool = false
    )
}

struct RemoteOpticalFlowOutputFrame: @unchecked Sendable {
    let pts: Double
    let payload: RemoteOpticalFlowPayload
    let seekGeneration: UInt64

    init(pts: Double, payload: RemoteOpticalFlowPayload, seekGeneration: UInt64 = 0) {
        self.pts = pts; self.payload = payload; self.seekGeneration = seekGeneration
    }

    init(pts: Double, buffer: CVPixelBuffer, seekGeneration: UInt64 = 0) {
        self.pts = pts; self.payload = .pixelBuffer(buffer); self.seekGeneration = seekGeneration
    }

    var rawFallbackBuffer: CVPixelBuffer {
        switch payload {
        case .pixelBuffer(let buffer): return buffer
        case .detailAssistedPixelBuffer(let buffer, _, _, _): return buffer
        case .flowWarped(_, let currBuffer, _, _, _, _, _, _): return currBuffer
        case .metalFlowWarped(_, let currBuffer, _, _, _, _): return currBuffer
        }
    }
}

extension RemoteOpticalFlowBudgetPlanner {
    static func shouldAttachRawDetailReference(
        sourceWidth: Int,
        sourceHeight: Int,
        candidateWidth: Int,
        candidateHeight: Int,
        isLargeTabletScreen: Bool = false
    ) -> Bool {
        let srcLong = max(sourceWidth, sourceHeight)
        let candLong = max(candidateWidth, candidateHeight)
        let maxCandLong = isLargeTabletScreen ? 2560 : 1920
        return srcLong >= 3000 && candLong > 0 && candLong <= maxCandLong && candLong < srcLong
    }

    static func buildRemoteCandidatePlan(
        sourceWidth: Int,
        sourceHeight: Int,
        targetFPS: OpticalFlowTargetFPS,
        maxInterpolatedFrames: Int,
        screenMaxLongSide: Int = 2304,
        screenMaxShortSide: Int = 1296,
        requestedSpatial2x: Bool = false,
        preferQualityEnhancementCoop: Bool = false,
        useArchivedLowResHighFPS: Bool = true
    ) -> [OpticalFlowCandidate] {
        let isLargeTablet = OpticalFlowResolutionPlanner.isLargeTabletDisplay(
            screenMaxLongSide: screenMaxLongSide,
            screenMaxShortSide: screenMaxShortSide
        )
        let caps = resolutionCaps(
            forTargetFPS: targetFPS,
            maxInterpolatedFrames: max(1, maxInterpolatedFrames),
            screenMaxLongSide: screenMaxLongSide,
            screenMaxShortSide: screenMaxShortSide,
            preferQualityEnhancementCoop: preferQualityEnhancementCoop,
            useArchivedLowResHighFPS: useArchivedLowResHighFPS
        )
        return buildRemoteCandidatePlan(
            sourceWidth: sourceWidth,
            sourceHeight: sourceHeight,
            maxInterpolatedFrames: maxInterpolatedFrames,
            customCaps: caps,
            requestedSpatial2x: requestedSpatial2x && targetFPS.allowsSpatial2x,
            isLargeTabletScreen: isLargeTablet
        )
    }

    static func buildRemoteCandidatePlan(
        sourceWidth: Int,
        sourceHeight: Int,
        maxInterpolatedFrames: Int,
        customCaps: [(Int, Int)]? = nil,
        requestedSpatial2x: Bool = false,
        isLargeTabletScreen: Bool = false
    ) -> [OpticalFlowCandidate] {
        let safeW = max(2, sourceWidth)
        let safeH = max(2, sourceHeight)
        let safeMaxInterp = max(1, maxInterpolatedFrames)
        let caps = customCaps ?? resolutionCaps(forMaxInterpolatedFrames: safeMaxInterp)

        var plan: [OpticalFlowCandidate] = []
        let allowSpatial2x = requestedSpatial2x
            && safeMaxInterp == 1
            && (!SuperResolutionPolicy.isAlready4K(width: safeW, height: safeH) || isLargeTabletScreen)
        if allowSpatial2x {
            let spatialCaps: [(Int, Int)] = isLargeTabletScreen ? [(1280, 720)] : [(1440, 810), (1280, 720)]
            for (longCap, shortCap) in spatialCaps {
                let fitted = OpticalFlowResolutionPlanner.fitProportionally(
                    width: safeW,
                    height: safeH,
                    maxLongSide: longCap,
                    maxShortSide: shortCap
                )
                let candidate = OpticalFlowCandidate(
                    backend: .lowLatency,
                    width: fitted.width,
                    height: fitted.height,
                    spatial2x: true,
                    maxInterpolatedFrames: 1
                )
                if !plan.contains(candidate) {
                    plan.append(candidate)
                }
            }
        }
        for (longCap, shortCap) in caps {
            let fitted = OpticalFlowResolutionPlanner.fitProportionally(
                width: safeW,
                height: safeH,
                maxLongSide: longCap,
                maxShortSide: shortCap
            )
            // 宽银幕自动封装为标准 16:9 (1920×1080 / iPad 1280×720) Letterbox 送 ANE：既规避 M 系对 >720p 非 16:9 报 -19730，也确保 720p+VTSR 命中 Apple 预编译 16:9 极速神经通道
            let useLetterbox1080 = (safeMaxInterp == 1 || isLargeTabletScreen)
                && (safeW >= safeH)
                && (longCap == 1920 && shortCap == 1080)
                && (fitted.width == 1920 && fitted.height < 1080)
            let useLetterbox720 = isLargeTabletScreen
                && (safeW >= safeH)
                && (longCap == 1280 && shortCap == 720)
                && (fitted.width == 1280 && fitted.height < 720)
            let lbWidth: Int? = useLetterbox1080 ? 1920 : (useLetterbox720 ? 1280 : nil)
            let lbHeight: Int? = useLetterbox1080 ? 1080 : (useLetterbox720 ? 720 : nil)
            let candidate = OpticalFlowCandidate(
                backend: .lowLatency,
                width: lbWidth ?? fitted.width,
                height: lbHeight ?? fitted.height,
                spatial2x: false,
                maxInterpolatedFrames: safeMaxInterp,
                letterboxActiveWidth: lbWidth != nil ? fitted.width : nil,
                letterboxActiveHeight: lbHeight != nil ? fitted.height : nil
            )
            if !plan.contains(candidate) {
                plan.append(candidate)
            }
        }
        if safeMaxInterp <= 1 && !plan.contains(where: { !$0.spatial2x && $0.height <= 720 }) {
            let safe720 = OpticalFlowResolutionPlanner.fitProportionally(
                width: safeW,
                height: safeH,
                maxLongSide: 1280,
                maxShortSide: 720
            )
            let fallback720 = OpticalFlowCandidate(
                backend: .lowLatency,
                width: safe720.width,
                height: safe720.height,
                spatial2x: false,
                maxInterpolatedFrames: safeMaxInterp
            )
            if !plan.contains(fallback720) {
                plan.append(fallback720)
            }
        }
        return plan
    }

    static func buildHybridFlowCandidates(
        sourceWidth: Int,
        sourceHeight: Int,
        maxInterpolatedFrames: Int
    ) -> [(width: Int, height: Int)] {
        let safeW = max(2, sourceWidth)
        let safeH = max(2, sourceHeight)
        let caps = flowResolutionCaps(forMaxInterpolatedFrames: max(1, maxInterpolatedFrames))
        var result: [(width: Int, height: Int)] = []
        for (longCap, shortCap) in caps {
            let fitted = OpticalFlowResolutionPlanner.fitProportionally(
                width: safeW,
                height: safeH,
                maxLongSide: longCap,
                maxShortSide: shortCap
            )
            if !result.contains(where: { $0.width == fitted.width && $0.height == fitted.height }) {
                result.append((width: fitted.width, height: fitted.height))
            }
        }
        return result
    }

    static func shouldAttemptResolutionUpgrade(
        candidateIndex: Int,
        processMs: Double,
        sourceIntervalMs: Double,
        thermalState: ProcessInfo.ThermalState,
        abundantStreak: Int,
        upgradesPerformed: Int,
        maxUpgradesPerSession: Int = 2
    ) -> Bool {
        _ = thermalState
        guard candidateIndex > 0,
              upgradesPerformed < maxUpgradesPerSession,
              processMs.isFinite,
              sourceIntervalMs > 1.0,
              processMs < sourceIntervalMs * 0.52 else {
            return false
        }
        return abundantStreak >= 60
    }
}
