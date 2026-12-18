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
    static func shouldAttachRawDetailReference(sourceWidth: Int, sourceHeight: Int, candidateWidth: Int, candidateHeight: Int) -> Bool {
        let srcLong = max(sourceWidth, sourceHeight)
        let candLong = max(candidateWidth, candidateHeight)
        return srcLong >= 3000 && candLong > 0 && candLong <= 1920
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
            requestedSpatial2x: requestedSpatial2x && targetFPS.allowsSpatial2x
        )
    }

    static func buildRemoteCandidatePlan(
        sourceWidth: Int,
        sourceHeight: Int,
        maxInterpolatedFrames: Int,
        customCaps: [(Int, Int)]? = nil,
        requestedSpatial2x: Bool = false
    ) -> [OpticalFlowCandidate] {
        let safeW = max(2, sourceWidth)
        let safeH = max(2, sourceHeight)
        let safeMaxInterp = max(1, maxInterpolatedFrames)
        let caps = customCaps ?? resolutionCaps(forMaxInterpolatedFrames: safeMaxInterp)

        var plan: [OpticalFlowCandidate] = []
        let allowSpatial2x = requestedSpatial2x
            && safeMaxInterp == 1
            && !SuperResolutionPolicy.isAlready4K(width: safeW, height: safeH)
        if allowSpatial2x {
            let spatialCaps: [(Int, Int)] = [(1440, 810), (1280, 720)]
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
            // 宽银幕 2× 1920 档位自动封装为标准 1920×1080 Letterbox 送 ANE（规避 M1 对非 16:9 >720p 报 Processor is not initialized），出口硬件裁回 fitted 尺寸
            let useLetterbox1080 = (safeMaxInterp == 1)
                && (safeW >= safeH)
                && (longCap == 1920 && shortCap == 1080)
                && (fitted.width == 1920 && fitted.height < 1080)
            let candidate = OpticalFlowCandidate(
                backend: .lowLatency,
                width: useLetterbox1080 ? 1920 : fitted.width,
                height: useLetterbox1080 ? 1080 : fitted.height,
                spatial2x: false,
                maxInterpolatedFrames: safeMaxInterp,
                letterboxActiveWidth: useLetterbox1080 ? fitted.width : nil,
                letterboxActiveHeight: useLetterbox1080 ? fitted.height : nil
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
}
