import CoreMedia
import CoreVideo
import Foundation
import QuartzCore
import VideoToolbox

struct RemoteSendablePixelBuffer: @unchecked Sendable {
    let buffer: CVPixelBuffer
}

struct RemoteScaleJob: @unchecked Sendable {
    let source: CVPixelBuffer
    let pool: CVPixelBufferPool
    let session: VTPixelTransferSession
}

struct FlowVectorCalibration: Equatable, Sendable {
    var signX: Float = 1.0
    var signY: Float = 1.0
    var isNormalizedUV: Bool = false
    var isLocked: Bool = false
    var baselineSAD: Float = 0
    var calibratedSAD: Float = 0
    var rawP90: Float = 0
}

enum FlowVectorCalibrator: Sendable {
    static func decodeFloat16(_ bits: UInt16) -> Float {
        let sign = UInt32(bits & 0x8000) << 16
        let exp = Int((bits >> 10) & 0x1F)
        let frac = UInt32(bits & 0x03FF)
        if exp == 0 {
            if frac == 0 {
                return Float(bitPattern: sign)
            }
            var val = Float(frac) / 1024.0 * powf(2.0, -14.0)
            if sign != 0 { val = -val }
            return val
        } else if exp == 31 {
            if frac == 0 {
                return Float(bitPattern: sign | 0x7F800000)
            }
            return Float.nan
        }
        let f32Exp = UInt32(exp + 112) << 23
        let f32Mant = frac << 13
        return Float(bitPattern: sign | f32Exp | f32Mant)
    }

    static func encodeFloat16(_ value: Float) -> UInt16 {
        if value.isNaN { return 0x7E00 }
        let bits = value.bitPattern
        let sign = UInt16((bits >> 16) & 0x8000)
        let exp = Int((bits >> 23) & 0xFF) - 127
        let mant = bits & 0x007FFFFF
        if exp > 15 { return sign | 0x7C00 }
        if exp < -14 {
            if exp < -24 { return sign }
            let shifted = (0x00800000 | mant) >> UInt32(-14 - exp + 13)
            return sign | UInt16(shifted & 0x03FF)
        }
        let hExp = UInt16((exp + 15) & 0x1F) << 10
        let hMant = UInt16((mant >> 13) & 0x03FF)
        return sign | hExp | hMant
    }

    static func selectOptimalFlowSourceFormat(from supportedFormats: [OSType]) -> OSType {
        let priority: [OSType] = [
            kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
            kCVPixelFormatType_32BGRA,
            kCVPixelFormatType_32ARGB
        ]
        for candidate in priority where supportedFormats.contains(candidate) {
            return candidate
        }
        return supportedFormats.first ?? kCVPixelFormatType_32BGRA
    }

    private static func sampleLuma(
        base: UnsafePointer<UInt8>,
        bpr: Int,
        width: Int,
        height: Int,
        u: Float,
        v: Float
    ) -> Float {
        let px = max(0.0, min(Float(width - 1), u * Float(width - 1)))
        let py = max(0.0, min(Float(height - 1), v * Float(height - 1)))
        let x0 = Int(floor(px))
        let y0 = Int(floor(py))
        let x1 = min(width - 1, x0 + 1)
        let y1 = min(height - 1, y0 + 1)
        let fx = px - Float(x0)
        let fy = py - Float(y0)
        let p00 = Float(base[y0 * bpr + x0])
        let p10 = Float(base[y0 * bpr + x1])
        let p01 = Float(base[y1 * bpr + x0])
        let p11 = Float(base[y1 * bpr + x1])
        let top = p00 + (p10 - p00) * fx
        let bot = p01 + (p11 - p01) * fx
        return top + (bot - top) * fy
    }

    static func calibrate(
        prevBuffer: CVPixelBuffer,
        currBuffer: CVPixelBuffer,
        forwardFlow: CVPixelBuffer
    ) -> FlowVectorCalibration? {
        let prevW = CVPixelBufferGetWidth(prevBuffer)
        let prevH = CVPixelBufferGetHeight(prevBuffer)
        let currW = CVPixelBufferGetWidth(currBuffer)
        let currH = CVPixelBufferGetHeight(currBuffer)
        let flowW = CVPixelBufferGetWidth(forwardFlow)
        let flowH = CVPixelBufferGetHeight(forwardFlow)
        guard prevW >= 32, prevH >= 32, currW == prevW, currH == prevH, flowW >= 8, flowH >= 8 else {
            return nil
        }

        let flowFmt = CVPixelBufferGetPixelFormatType(forwardFlow)
        let isHalfFlow = (flowFmt == kCVPixelFormatType_TwoComponent16Half)
        let isFloatFlow = (flowFmt == kCVPixelFormatType_TwoComponent32Float)
        guard isHalfFlow || isFloatFlow else {
            return nil
        }

        let prevFmt = CVPixelBufferGetPixelFormatType(prevBuffer)
        let currFmt = CVPixelBufferGetPixelFormatType(currBuffer)
        let prevIsYUV = RemoteOpticalFlowBudgetPlanner.is8BitSDRBiPlanarFormat(prevFmt)
        let currIsYUV = RemoteOpticalFlowBudgetPlanner.is8BitSDRBiPlanarFormat(currFmt)
        guard prevIsYUV, currIsYUV else {
            return nil
        }

        CVPixelBufferLockBaseAddress(prevBuffer, .readOnly)
        CVPixelBufferLockBaseAddress(currBuffer, .readOnly)
        CVPixelBufferLockBaseAddress(forwardFlow, .readOnly)
        defer {
            CVPixelBufferUnlockBaseAddress(forwardFlow, .readOnly)
            CVPixelBufferUnlockBaseAddress(currBuffer, .readOnly)
            CVPixelBufferUnlockBaseAddress(prevBuffer, .readOnly)
        }

        guard let prevBaseRaw = CVPixelBufferGetBaseAddressOfPlane(prevBuffer, 0),
              let currBaseRaw = CVPixelBufferGetBaseAddressOfPlane(currBuffer, 0) else {
            return nil
        }
        let flowBaseRaw = (CVPixelBufferGetPlaneCount(forwardFlow) > 0)
            ? CVPixelBufferGetBaseAddressOfPlane(forwardFlow, 0)
            : CVPixelBufferGetBaseAddress(forwardFlow)
        guard let flowBaseRaw else {
            return nil
        }

        let prevBase = prevBaseRaw.assumingMemoryBound(to: UInt8.self)
        let currBase = currBaseRaw.assumingMemoryBound(to: UInt8.self)
        let prevBPR = CVPixelBufferGetBytesPerRowOfPlane(prevBuffer, 0)
        let currBPR = CVPixelBufferGetBytesPerRowOfPlane(currBuffer, 0)
        let flowBPR = (CVPixelBufferGetPlaneCount(forwardFlow) > 0)
            ? CVPixelBufferGetBytesPerRowOfPlane(forwardFlow, 0)
            : CVPixelBufferGetBytesPerRow(forwardFlow)

        let gridX = 24
        let gridY = 14
        struct SamplePoint {
            let u: Float
            let v: Float
            let y0: Float
            let dx: Float
            let dy: Float
        }
        var samples: [SamplePoint] = []
        samples.reserveCapacity(gridX * gridY)
        var mags: [Float] = []
        mags.reserveCapacity(gridX * gridY)
        var baselineSum: Float = 0

        for iy in 0..<gridY {
            let v = 0.1 + 0.8 * (Float(iy) / Float(max(1, gridY - 1)))
            let fy = max(0, min(flowH - 1, Int((v * Float(flowH - 1)).rounded())))
            for ix in 0..<gridX {
                let u = 0.1 + 0.8 * (Float(ix) / Float(max(1, gridX - 1)))
                let fx = max(0, min(flowW - 1, Int((u * Float(flowW - 1)).rounded())))
                let dx: Float
                let dy: Float
                if isHalfFlow {
                    let rowPtr = flowBaseRaw.advanced(by: fy * flowBPR + fx * 4).assumingMemoryBound(to: UInt16.self)
                    dx = decodeFloat16(rowPtr[0])
                    dy = decodeFloat16(rowPtr[1])
                } else {
                    let ptr = flowBaseRaw.advanced(by: fy * flowBPR + fx * 8)
                    dx = ptr.loadUnaligned(as: Float.self)
                    dy = ptr.advanced(by: 4).loadUnaligned(as: Float.self)
                }
                guard dx.isFinite, dy.isFinite else { continue }
                let y0 = sampleLuma(base: prevBase, bpr: prevBPR, width: prevW, height: prevH, u: u, v: v)
                let y1Zero = sampleLuma(base: currBase, bpr: currBPR, width: currW, height: currH, u: u, v: v)
                baselineSum += abs(y0 - y1Zero)
                let mag = hypotf(dx, dy)
                mags.append(mag)
                samples.append(SamplePoint(u: u, v: v, y0: y0, dx: dx, dy: dy))
            }
        }

        guard !samples.isEmpty else { return nil }
        let baselineSAD = baselineSum / Float(samples.count)
        let sortedMags = mags.sorted()
        let rawP90 = sortedMags[min(sortedMags.count - 1, Int(Float(sortedMags.count) * 0.9))]
        guard baselineSAD >= 2.5, rawP90 >= 0.002 else {
            return nil
        }

        var unitCandidates: [(isNormalized: Bool, sxScale: Float, syScale: Float)] = [
            (false, 1.0 / Float(flowW), 1.0 / Float(flowH))
        ]
        if rawP90 < 0.25 {
            unitCandidates.append((true, 1.0, 1.0))
        }
        let signPairs: [(Float, Float)] = [(1, 1), (-1, -1), (1, -1), (-1, 1)]

        var bestSAD = Float.greatestFiniteMagnitude
        var bestSignX: Float = 1.0
        var bestSignY: Float = 1.0
        var bestNormalized = false

        for unit in unitCandidates {
            for (sx, sy) in signPairs {
                var sadSum: Float = 0
                for s in samples {
                    let nu = max(0.0, min(1.0, s.u + sx * s.dx * unit.sxScale))
                    let nv = max(0.0, min(1.0, s.v + sy * s.dy * unit.syScale))
                    let y1 = sampleLuma(base: currBase, bpr: currBPR, width: currW, height: currH, u: nu, v: nv)
                    sadSum += abs(s.y0 - y1)
                }
                let meanSAD = sadSum / Float(samples.count)
                if meanSAD < bestSAD {
                    bestSAD = meanSAD
                    bestSignX = sx
                    bestSignY = sy
                    bestNormalized = unit.isNormalized
                }
            }
        }

        guard bestSAD < baselineSAD * 0.90 else {
            return nil
        }
        return FlowVectorCalibration(
            signX: bestSignX,
            signY: bestSignY,
            isNormalizedUV: bestNormalized,
            isLocked: true,
            baselineSAD: baselineSAD,
            calibratedSAD: bestSAD,
            rawP90: rawP90
        )
    }
}

/// 跨平台云端流媒体光流预算与动态送显时钟规划器（可独立在模拟器单测）
enum RemoteOpticalFlowBudgetPlanner: Sendable {
    static func is8BitSDRBiPlanarFormat(_ pixelFormat: OSType) -> Bool {
        pixelFormat == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
            || pixelFormat == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
    }

    static func shouldUseHybridFlowWarp(
        sourceWidth: Int,
        sourceHeight: Int,
        targetFPS: OpticalFlowTargetFPS,
        isHDR: Bool,
        isDolbyVision: Bool,
        is8BitSDRPixelFormat: Bool = true,
        allowExperimentalFlowWarp: Bool = true,
        enginePreference: InterpolationEnginePreference = .gpu4KNative
    ) -> Bool {
        guard allowExperimentalFlowWarp, enginePreference == .gpu4KNative else {
            return false
        }
        guard !isHDR, !isDolbyVision, is8BitSDRPixelFormat else {
            return false
        }
        let longSide = max(sourceWidth, sourceHeight)
        if targetFPS == .x2 {
            return longSide > 1920
        }
        return longSide >= 1280
    }

    static func flowResolutionCaps(forMaxInterpolatedFrames maxInterp: Int) -> [(Int, Int)] {
        _ = maxInterp
        return [(960, 540), (640, 360)]
    }

    static func resolutionCaps(forMaxInterpolatedFrames maxInterp: Int) -> [(Int, Int)] {
        if maxInterp <= 1 {
            return [(1920, 1080), (1440, 810), (1280, 720), (960, 540)]
        }
        if maxInterp == 2 {
            return [(1440, 810), (1280, 720), (960, 540)]
        }
        return [(1280, 720), (960, 540)]
    }

    static func resolutionCaps(
        forTargetFPS targetFPS: OpticalFlowTargetFPS,
        maxInterpolatedFrames maxInterp: Int,
        screenMaxLongSide: Int = 2304,
        screenMaxShortSide: Int = 1296,
        preferQualityEnhancementCoop: Bool = false,
        useArchivedLowResHighFPS: Bool = true
    ) -> [(Int, Int)] {
        switch targetFPS {
        case .x2:
            let isLargeTabletScreen = (screenMaxLongSide >= 2200 && screenMaxShortSide >= 1480)
            let topLong = min(1920, max(1536, screenMaxLongSide))
            let topShort = min(1080, max(864, screenMaxShortSide))
            var caps: [(Int, Int)] = []
            if isLargeTabletScreen { caps.append((2304, 1296)) }
            if topLong > 1536 && topShort > 864 { caps.append((topLong, topShort)) }
            caps.append(contentsOf: [(1536, 864), (1280, 720), (960, 540)])
            return caps
        case .fps60:
            if !useArchivedLowResHighFPS {
                return preferQualityEnhancementCoop
                    ? [(1440, 810), (1280, 720), (960, 540)]
                    : [(1920, 1080), (1440, 810), (1280, 720), (960, 540)]
            }
            return maxInterp <= 2 ? [(1440, 810), (1280, 720)] : [(1280, 720)]
        case .fps120:
            if !useArchivedLowResHighFPS {
                return preferQualityEnhancementCoop
                    ? [(1440, 810), (1280, 720), (960, 540)]
                    : [(1920, 1080), (1440, 810), (1280, 720), (960, 540)]
            }
            if preferQualityEnhancementCoop {
                return [(960, 540), (854, 480)]
            }
            return [(1280, 720), (960, 540), (854, 480)]
        }
    }

    static func shouldForceNormalizeSourceBuffer(hasNormPool: Bool) -> Bool {
        hasNormPool
    }

    static func recommendedFlowQueueCap(targetFPS: Double, maxQueued: Int) -> Int {
        let clampedFPS = max(48.0, min(120.0, targetFPS.isFinite ? targetFPS : 60.0))
        let minSafeFrames = max(24, Int(ceil(clampedFPS * 0.30)))
        return min(max(24, maxQueued), minSafeFrames)
    }

    static func recommendedRemoteANEQueueCap(targetFPS: Double, maxQueued: Int) -> Int {
        let clampedFPS = max(48.0, min(120.0, targetFPS.isFinite ? targetFPS : 60.0))
        let targetCap = max(12, min(18, Int(ceil(clampedFPS * 0.15))))
        return min(max(12, maxQueued), targetCap)
    }

    static func recommendedRemoteANEQueueCap(
        targetFPS: Double,
        maxQueued: Int,
        pacerLagSeconds: Double
    ) -> Int {
        let base = recommendedRemoteANEQueueCap(targetFPS: targetFPS, maxQueued: maxQueued)
        let fps = max(24.0, min(120.0, targetFPS.isFinite ? targetFPS : 60.0))
        let lag = max(0.0, min(0.30, pacerLagSeconds.isFinite ? pacerLagSeconds : 0.11))
        let batch = Int(ceil(fps / 24.0))
        let required = Int(ceil((lag + 0.05) * fps)) + batch + 1
        let upper = min(40, max(12, maxQueued))
        return min(upper, max(base, required))
    }

    static func recommendedRemoteANEQueueCap(
        targetFPS: Double,
        maxQueued: Int,
        pacerLagSeconds: Double,
        decodeLeadSeconds: Double
    ) -> Int {
        let base = recommendedRemoteANEQueueCap(targetFPS: targetFPS, maxQueued: maxQueued)
        let fps = max(24.0, min(120.0, targetFPS.isFinite ? targetFPS : 60.0))
        let lag = max(0.0, min(0.30, pacerLagSeconds.isFinite ? pacerLagSeconds : 0.11))
        let lead = max(0.0, min(0.20, decodeLeadSeconds.isFinite ? decodeLeadSeconds : 0.0))
        let effLag = effectivePacerLagSeconds(pacerLagSeconds: lag, decodeLeadSeconds: lead)
        let totalSpan = max(lag, effLag + lead) + 0.055
        let batch = Int(ceil(fps / 24.0))
        let required = Int(ceil(totalSpan * fps)) + batch + 2
        let upper = min(48, max(12, maxQueued))
        return min(upper, max(base, required))
    }

    static func shouldThrottleLookaheadPull(
        queuedFrames: Int,
        queueCap: Int,
        batchSize: Int
    ) -> Bool {
        guard queuedFrames > 0 else { return false }
        let watermark = max(10, queueCap - max(1, batchSize))
        return queuedFrames >= watermark
    }

    static func shouldAcceptFFmpegDecodedVideoFrame(
        isInterpolationActive: Bool,
        workerPendingInputs: Int,
        queuedFrames: Int,
        queueCap: Int,
        batchSize: Int,
        passthroughCap: Int
    ) -> Bool {
        if !isInterpolationActive {
            return queuedFrames < max(1, passthroughCap)
        }
        if workerPendingInputs >= 2 {
            return false
        }
        let safeBatch = max(1, batchSize)
        let safeCap = max(4, queueCap)
        let highWater = max(2, safeCap - max(3, safeBatch * 2 + 1))
        return queuedFrames < highWater
    }

    static let isDecodeLookaheadEnabled = true

    static func recommendedDecodeLookaheadSeconds(pacerLagSeconds: Double) -> Double {
        guard pacerLagSeconds.isFinite else { return 0 }
        return max(0, min(0.18, pacerLagSeconds - 0.030))
    }

    static func effectivePacerLagSeconds(pacerLagSeconds: Double, decodeLeadSeconds: Double) -> Double {
        let safeLag = pacerLagSeconds.isFinite ? pacerLagSeconds : 0.11
        let safeLead = decodeLeadSeconds.isFinite ? decodeLeadSeconds : 0
        let lead = max(0, min(safeLead, safeLag)) * 0.9
        return max(0.035, safeLag - lead)
    }

    static func canDowngradeResolution(
        usedVTSR: Bool,
        candidateIndex: Int,
        candidateCount: Int
    ) -> Bool {
        usedVTSR || (candidateIndex + 1) < candidateCount
    }

    static let vtsrOverloadStreakLimit = 6

    static func isVTSRPairOverBudget(elapsedMs: Double, sourceIntervalMs: Double) -> Bool {
        elapsedMs > max(4.0, sourceIntervalMs)
    }

    static func doesQualityCooperationAffectPlan(targetFPS: OpticalFlowTargetFPS, useArchivedLowResHighFPS: Bool) -> Bool {
        switch targetFPS {
        case .x2: return false
        case .fps60: return !useArchivedLowResHighFPS
        case .fps120: return true
        }
    }

    static func effectiveFFmpegPacerLagSeconds(
        pacerLagSeconds: Double,
        targetFPS: OpticalFlowTargetFPS
    ) -> Double {
        let safeLag = pacerLagSeconds.isFinite ? pacerLagSeconds : 0.11
        switch targetFPS {
        case .x2:
            return min(0.038, max(0.020, safeLag * 0.28))
        case .fps60:
            return min(0.115, max(0.068, safeLag * 0.68))
        case .fps120:
            return min(0.145, max(0.095, safeLag * 0.88))
        }
    }

    static func effectiveBudgetGuardSourceIntervalMs(
        sourceIntervalMs: Double,
        usedVTSR: Bool,
        targetFPS: OpticalFlowTargetFPS = .x2
    ) -> Double {
        let safe = max(4.0, sourceIntervalMs.isFinite ? sourceIntervalMs : 41.7)
        if usedVTSR {
            return safe * 1.06
        }
        if targetFPS == .fps120 {
            return safe * 0.84
        }
        return safe
    }

    static func recommendedMetalFlowPacerLagSeconds(
        sourceFPS: Double,
        averageFlowMs: Double
    ) -> Double {
        let clampedFPS = max(12.0, min(120.0, sourceFPS.isFinite ? sourceFPS : 24.0))
        let frameInterval = 1.0 / clampedFPS
        let rawFlowMs = (averageFlowMs.isFinite && averageFlowMs > 0) ? averageFlowMs : 4.0
        let flowSec = max(0.002, min(0.030, rawFlowMs / 1000.0))
        return min(0.115, max(0.075, frameInterval + flowSec + 0.030))
    }

    static func shouldEmitPreparedOriginalFrame(
        sourceWidth: Int,
        sourceHeight: Int,
        candidateWidth: Int,
        candidateHeight: Int
    ) -> Bool {
        candidateWidth < sourceWidth || candidateHeight < sourceHeight
    }

    static func shouldEnableANEVTSuperResolution(
        targetFPS: OpticalFlowTargetFPS,
        sourceWidth: Int,
        sourceHeight: Int,
        candidateWidth: Int,
        candidateHeight: Int,
        vtsrDisabledForSession: Bool,
        thermalState: ProcessInfo.ThermalState = .nominal
    ) -> Bool {
        _ = thermalState
        return !vtsrDisabledForSession
            && (targetFPS == .x2 || targetFPS == .fps60)
            && max(sourceWidth, sourceHeight) >= 1920
            && candidateWidth <= 1280
            && candidateHeight <= 1280
            && candidateWidth >= 960
    }

    static func isCatchUpOverload(
        skippedInputs: Int,
        processMs: Double,
        sourceIntervalMs: Double
    ) -> Bool {
        guard skippedInputs > 0 else { return false }
        return processMs > max(4.0, sourceIntervalMs) * 0.85
    }

    static func recommendedPacerLagSeconds(
        sourceFPS: Double,
        averageInterpolationMs: Double,
        targetFPS: OpticalFlowTargetFPS
    ) -> Double {
        let clampedFPS = max(12.0, min(120.0, sourceFPS.isFinite ? sourceFPS : 24.0))
        let frameInterval = 1.0 / clampedFPS
        let defaultInferMs = targetFPS == .x2 ? 18.0 : 28.0
        let rawInferMs = (averageInterpolationMs.isFinite && averageInterpolationMs > 0)
            ? averageInterpolationMs
            : defaultInferMs
        let inferSec = max(0.015, min(0.095, rawInferMs / 1000.0))
        if targetFPS == .x2 {
            return min(0.210, max(0.110, frameInterval + inferSec + 0.055))
        }
        if targetFPS == .fps60 {
            return min(0.205, max(0.125, frameInterval + inferSec + 0.052))
        }
        return min(0.195, max(0.095, frameInterval + inferSec + 0.040))
    }

    static func shouldFallbackFromLookaheadToCurrentTime(
        presentedCount: Int,
        lookaheadHits: Int,
        didLogFirstFrameAfterReset: Bool,
        consecutiveLookaheadMissTicks: Int,
        missThreshold: Int = 8
    ) -> Bool {
        (presentedCount == 0 && lookaheadHits == 0)
            || !didLogFirstFrameAfterReset
            || consecutiveLookaheadMissTicks >= max(1, missThreshold)
    }
}

struct OpticalFlowAnomalyEvent: Sendable {
    let fallbackReason: OpticalFlowFallbackReason
    let isSceneCut: Bool
    let rawSAD: Float
    let warpedSAD: Float
    let outlierRatio: Float
    let nonFiniteCount: Int
    let meanLumaDelta: Float
    let fbInconsistentRatio: Float
    let signedFlashRatio: Float
    let maxFlowMagnitude: Float
}

/// 面向云端流媒体 (`AVPlayerItemVideoOutput`) 的实时 ANE 硬件光流异步工作器
final class RemoteStreamOpticalFlowWorker: @unchecked Sendable {
    typealias FrameBatchCallback = @Sendable (
        _ frames: [RemoteOpticalFlowOutputFrame],
        _ interpolatedDelta: Int,
        _ avgMs: Double,
        _ backendLabel: String
    ) -> Void

    let lock = NSLock()
    private let onBatch: FrameBatchCallback
    private let onTargetDowngrade: (@Sendable (_ newTarget: OpticalFlowTargetFPS, _ reason: String) -> Void)?
    let onSpatial2xChange: (@Sendable (_ active: Bool) -> Void)?
    let onLog: (@Sendable (_ message: String) -> Void)?
    private let onAnomaly: (@Sendable (_ event: OpticalFlowAnomalyEvent) -> Void)?
    private let onInputDrop: (@Sendable (_ droppedCount: Int) -> Void)?

    private var targetFPS: OpticalFlowTargetFPS
    private var sourceFPS: Double
    var playbackSpeed: Double = 1.0
    var isTemporarySpeedBoost: Bool = false
    private var requestedSpatial2x: Bool
    var spatial2xHardwareUnsupported: Bool = false
    private var preferQualityEnhancementCoop: Bool = false
    private var useArchivedLowResHighFPS: Bool = false
    var lastSourceLongSide: Int = 0
    var pendingRenderBusyDrops: Int = 0
    var renderBusyWindowStart: CFTimeInterval = 0
    var renderBusyExemptUntil: CFTimeInterval = 0
    var wantsPoolFlush: Bool = false
    private var enginePreference: InterpolationEnginePreference
    let screenMaxLongSide: Int
    let screenMaxShortSide: Int
    private var generation: UInt64 = 0
    private var activeSeekGeneration: UInt64 = 0
    private var pendingInputs: [(pts: Double, box: RemoteSendablePixelBuffer, seekGeneration: UInt64)] = []
    private var isProcessing = false
    private var isShutDown = false
    private var wantsReconfigure = false
    private var wantsSeekReset = false
    private var droppedInputCounter: Int = 0
    private var sessionMonotonicPTS: Double = 0

    private var previousFrame: (
        pts: Double,
        rawBuffer: CVPixelBuffer,
        preparedBuffer: CVPixelBuffer?,
        preparedWidth: Int,
        preparedHeight: Int,
        preparedFormat: OSType
    )?
    private var phaseScheduler: OpticalFlowPhaseScheduler
    private var budgetGuard = OpticalFlowBudgetGuard(
        windowSize: 10,
        overloadRatioThreshold: 0.86,
        consecutiveOverloadWindowsRequired: 2,
        maxConsecutiveCatchUpSkips: 5,
        cooldownPairs: 24
    )
    var warmupPairsRemaining: Int = 8
    var totalInterpolationMs: Double = 0
    var batchCount: Int = 0
    var abundantUpgradeStreak: Int = 0
    var resolutionUpgradesPerformed: Int = 0
    private var vtsrRetryRequested: Bool = false
    private var stagePrepMs: Double = 0
    private var stageANEMs: Double = 0
    private var stageSRMs: Double = 0
    private var stageTotalMs: Double = 0
    private var stagePairs: Int = 0
    private var wasInSpeedBypass: Bool = false
    var speedBypassFrameCounter: Int = 0
    var lastBypassPoolFlushLogHost: CFTimeInterval = 0
    private var lastBudgetPairCompletedTime: CFTimeInterval = 0
    private var metalFlowEngine: MetalPyramidOpticalFlowEngine?
    private var metalFlowFailedForSession: Bool = false
    private var consecutiveLowLatencyErrors: Int = 0
    var lowLatencyFailedForSession: Bool = false
    private var didLogANEToMetalFallback: Bool = false

#if !targetEnvironment(simulator)
    var processor: VTFrameProcessor?
    var configuration: VTLowLatencyFrameInterpolationConfiguration?
    var isHybridFlowWarpActive: Bool = false
    var flowConfiguration: VTOpticalFlowConfiguration?
    private var flowCandidates: [(width: Int, height: Int)] = []
    private var flowCandidateIndex: Int = 0
    private var flowPlanSignature: String = ""
    var activeFlowWidth: Int = 0
    var activeFlowHeight: Int = 0
    private var activeFlowPixelFormat: OSType = kCVPixelFormatType_TwoComponent16Half
    var flowDestPool: CVPixelBufferPool?
    var flowWarpNeedsRandomSubmission: Bool = true
    private var flowCalibration = FlowVectorCalibration()
    private var hybridFlowWarpFailedForSession: Bool = false
    var activeCandidate: OpticalFlowCandidate?
    var candidates: [OpticalFlowCandidate] = []
    var candidateIndex: Int = 0
    var candidatePlanSignature: String = ""
    var activePixelFormat: OSType = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
    var sourceNormPool: CVPixelBufferPool?
    var sourceTransferSession: VTPixelTransferSession?
    var destPool: CVPixelBufferPool?
    var activeSignature: String = ""
    private var lastErrorLogTime: CFTimeInterval = 0
    var vtsrProcessor: VTFrameProcessor?
    var vtsrDestPool: CVPixelBufferPool?
    var vtsrSignature: String = ""
    var vtsrOutWidth: Int = 0
    var vtsrOutHeight: Int = 0
    var orig1080Pool: CVPixelBufferPool?
    var orig1080TransferSession: VTPixelTransferSession?
    var origSpatial2xPool: CVPixelBufferPool?
    var origSpatial2xTransferSession: VTPixelTransferSession?
    var letterboxCropPool: CVPixelBufferPool?
    var letterboxCropTransferSession: VTPixelTransferSession?
    var letterboxOrigPool: CVPixelBufferPool?
    var letterboxOrigTransferSession: VTPixelTransferSession?
    var vtsrDisabledForSession: Bool = false
    var vtsrOverloadStreak: Int = 0
#endif

    init(
        targetFPS: OpticalFlowTargetFPS,
        sourceFPS: Double,
        playbackSpeed: Double = 1.0,
        spatial2x: Bool = false,
        preferQualityEnhancementCoop: Bool = false,
        useArchivedLowResHighFPS: Bool = true,
        enginePreference: InterpolationEnginePreference = .aneNeural,
        screenMaxLongSide: Int = 2304,
        screenMaxShortSide: Int = 1296,
        onTargetDowngrade: (@Sendable (_ newTarget: OpticalFlowTargetFPS, _ reason: String) -> Void)? = nil,
        onSpatial2xChange: (@Sendable (_ active: Bool) -> Void)? = nil,
        onAnomaly: (@Sendable (_ event: OpticalFlowAnomalyEvent) -> Void)? = nil,
        onInputDrop: (@Sendable (_ droppedCount: Int) -> Void)? = nil,
        onLog: (@Sendable (_ message: String) -> Void)? = nil,
        onBatch: @escaping FrameBatchCallback
    ) {
        self.targetFPS = targetFPS
        let clamped = max(12.0, sourceFPS)
        self.sourceFPS = clamped
        self.playbackSpeed = playbackSpeed.isFinite ? max(0.25, min(3.0, playbackSpeed)) : 1.0
        self.requestedSpatial2x = spatial2x && targetFPS.allowsSpatial2x
        self.preferQualityEnhancementCoop = preferQualityEnhancementCoop
        self.useArchivedLowResHighFPS = useArchivedLowResHighFPS
        self.enginePreference = enginePreference
        self.screenMaxLongSide = screenMaxLongSide
        self.screenMaxShortSide = screenMaxShortSide
        self.phaseScheduler = OpticalFlowPhaseScheduler(targetTier: targetFPS, sourceFPS: clamped)
        self.onTargetDowngrade = onTargetDowngrade
        self.onSpatial2xChange = onSpatial2xChange
        self.onAnomaly = onAnomaly
        self.onInputDrop = onInputDrop
        self.onLog = onLog
        self.onBatch = onBatch
    }

    func reconfigure(
        targetFPS: OpticalFlowTargetFPS,
        sourceFPS: Double,
        spatial2x: Bool? = nil,
        enginePreference: InterpolationEnginePreference? = nil
    ) {
        var shouldLaunchCleanup = false
        lock.lock()
        self.targetFPS = targetFPS
        self.sourceFPS = max(12.0, sourceFPS)
        if let spatial2x {
            self.requestedSpatial2x = spatial2x && targetFPS.allowsSpatial2x
        } else if !targetFPS.allowsSpatial2x {
            self.requestedSpatial2x = false
        }
        if let enginePreference {
            self.enginePreference = enginePreference
        }
        self.generation &+= 1
        self.pendingInputs.removeAll(keepingCapacity: true)
        self.droppedInputCounter = 0
        self.wantsReconfigure = true
        self.vtsrRetryRequested = true
        self.warmupPairsRemaining = 8
        if !self.isProcessing {
            self.isProcessing = true
            shouldLaunchCleanup = true
        }
        lock.unlock()
        if shouldLaunchCleanup {
            Task.detached(priority: .high) { [weak self] in
                await self?.drainLoop()
            }
        }
    }

    private func consumeVTSRRetryRequest() -> Bool {
        lock.lock()
        let requested = vtsrRetryRequested
        vtsrRetryRequested = false
        lock.unlock()
        return requested
    }

    func updateQualityEnhancementCooperation(_ enabled: Bool) {
        var shouldLaunchCleanup = false
        lock.lock()
        let changed = (preferQualityEnhancementCoop != enabled)
        preferQualityEnhancementCoop = enabled
        let shouldReplan = changed && lastSourceLongSide >= 3000 && RemoteOpticalFlowBudgetPlanner.doesQualityCooperationAffectPlan(targetFPS: targetFPS, useArchivedLowResHighFPS: useArchivedLowResHighFPS)
        if shouldReplan {
            generation &+= 1
            pendingInputs.removeAll(keepingCapacity: true)
            droppedInputCounter = 0
            pendingRenderBusyDrops = 0
            wantsReconfigure = true
            warmupPairsRemaining = max(warmupPairsRemaining, 6)
            if !isProcessing {
                isProcessing = true
                shouldLaunchCleanup = true
            }
        }
        lock.unlock()
        if shouldLaunchCleanup {
            Task.detached(priority: .high) { [weak self] in
                await self?.drainLoop()
            }
        }
    }

    func readPreferQualityEnhancementCoop() -> Bool {
        lock.lock()
        let enabled = preferQualityEnhancementCoop
        lock.unlock()
        return enabled
    }

    func updateLabHighFPSLowResFallback(_ enabled: Bool) {
        var shouldLaunchCleanup = false
        lock.lock()
        let changed = (useArchivedLowResHighFPS != enabled)
        useArchivedLowResHighFPS = enabled
        if changed && targetFPS != .x2 {
            generation &+= 1; pendingInputs.removeAll(keepingCapacity: true)
            droppedInputCounter = 0; pendingRenderBusyDrops = 0; wantsReconfigure = true
            warmupPairsRemaining = max(warmupPairsRemaining, 6)
            if !isProcessing { isProcessing = true; shouldLaunchCleanup = true }
        }
        lock.unlock()
        if shouldLaunchCleanup {
            Task.detached(priority: .high) { [weak self] in await self?.drainLoop() }
        }
    }

    func readUseArchivedLowResHighFPS() -> Bool {
        lock.lock(); let v = useArchivedLowResHighFPS; lock.unlock(); return v
    }

    func reset(now: CFTimeInterval = CACurrentMediaTime(), seekGeneration: UInt64? = nil) {
        lock.lock()
        self.generation &+= 1
        if let seekGeneration {
            self.activeSeekGeneration = seekGeneration
        }
        self.pendingInputs.removeAll(keepingCapacity: true)
        self.droppedInputCounter = 0
        self.pendingRenderBusyDrops = 0
        self.renderBusyWindowStart = 0
        self.renderBusyExemptUntil = max(self.renderBusyExemptUntil, now + Self.seekRenderBusyExemptSeconds)
        self.wantsPoolFlush = true
        // Seek / 时钟跳变仅刷新帧序缓存，不重建 VTFrameProcessor/CVPixelBufferPool、也不重置已自适应的降档分辨率
        self.wantsSeekReset = true
        self.warmupPairsRemaining = max(self.warmupPairsRemaining, 6)
        lock.unlock()
    }

    func shutdown() {
        var shouldLaunchCleanup = false
        lock.lock()
        self.isShutDown = true
        self.generation &+= 1
        self.pendingInputs.removeAll(keepingCapacity: false)
        self.droppedInputCounter = 0
        self.wantsReconfigure = true
        if !self.isProcessing {
            self.isProcessing = true
            shouldLaunchCleanup = true
        }
        lock.unlock()
        if shouldLaunchCleanup {
            Task.detached(priority: .utility) { [weak self] in
                await self?.drainLoop()
            }
        }
    }

    private func readIsShutDown() -> Bool {
        lock.lock()
        let closed = isShutDown
        lock.unlock()
        return closed
    }

    func pendingInputCountSnapshot() -> Int {
        lock.lock()
        let count = pendingInputs.count
        lock.unlock()
        return count
    }

    private func releaseAllResources() {
        previousFrame = nil
        metalFlowEngine?.reset()
        metalFlowEngine = nil
#if !targetEnvironment(simulator)
        candidates.removeAll(keepingCapacity: false)
        flowCandidates.removeAll(keepingCapacity: false)
        teardownSession()
#endif
    }

    func submitFrame(pts: Double, box: RemoteSendablePixelBuffer, seekGeneration: UInt64 = 0) {
        var didDropInput = false
        lock.lock()
        guard !isShutDown else {
            lock.unlock()
            return
        }
        if activeSeekGeneration > 0 && seekGeneration != activeSeekGeneration {
            lock.unlock()
            return
        }
        if pendingInputs.count >= 4 {
            pendingInputs.removeFirst()
            droppedInputCounter += 1
            didDropInput = true
        }
        pendingInputs.append((pts: pts, box: box, seekGeneration: seekGeneration))
        let shouldLaunch = !isProcessing
        if shouldLaunch {
            isProcessing = true
        }
        lock.unlock()

        if didDropInput {
            onInputDrop?(1)
        }
        if shouldLaunch {
            Task.detached(priority: .high) { [weak self] in
                await self?.drainLoop()
            }
        }
    }

    private enum WorkerStep {
        case reconfigureOnly(targetFPS: OpticalFlowTargetFPS, sourceFPS: Double)
        case shutdownAndExit
        case job(
            pts: Double,
            box: RemoteSendablePixelBuffer,
            generation: UInt64,
            seekGeneration: UInt64,
            targetFPS: OpticalFlowTargetFPS,
            sourceFPS: Double,
            playbackSpeed: Double,
            spatial2x: Bool,
            enginePreference: InterpolationEnginePreference,
            needsReconfigure: Bool,
            needsSeekReset: Bool,
            skippedCount: Int
        )
    }

    private func popNextWorkerStep() -> WorkerStep? {
        lock.lock()
        defer { lock.unlock() }
        if isShutDown {
            wantsReconfigure = false
            return .shutdownAndExit
        }
        if pendingInputs.isEmpty {
            if wantsReconfigure {
                wantsReconfigure = false
                return .reconfigureOnly(targetFPS: targetFPS, sourceFPS: sourceFPS)
            }
            isProcessing = false
            return nil
        }
        let next = pendingInputs.removeFirst()
        let reconfig = wantsReconfigure
        let seekReset = wantsSeekReset
        wantsReconfigure = false
        wantsSeekReset = false
        let skipped = droppedInputCounter
        droppedInputCounter = 0
        return .job(
            pts: next.pts,
            box: next.box,
            generation: generation,
            seekGeneration: next.seekGeneration,
            targetFPS: targetFPS,
            sourceFPS: sourceFPS,
            playbackSpeed: playbackSpeed,
            spatial2x: requestedSpatial2x,
            enginePreference: enginePreference,
            needsReconfigure: reconfig,
            needsSeekReset: seekReset,
            skippedCount: skipped
        )
    }

    private func markWorkerStopped() {
        lock.lock()
        isProcessing = false
        lock.unlock()
    }

    private func readGeneration() -> UInt64 {
        lock.lock()
        let g = generation
        lock.unlock()
        return g
    }

    private func updateWorkerTargetTier(_ newTier: OpticalFlowTargetFPS) {
        lock.lock()
        self.targetFPS = newTier
        lock.unlock()
    }

    private func clearPendingInputsForTransition() {
        lock.lock()
        pendingInputs.removeAll(keepingCapacity: true)
        droppedInputCounter = 0
        lock.unlock()
    }

    private func applyReconfigureCleanup(targetFPS: OpticalFlowTargetFPS, sourceFPS: Double) {
        autoreleasepool {
            previousFrame = nil
            sessionMonotonicPTS = 0
            phaseScheduler = OpticalFlowPhaseScheduler(targetTier: targetFPS, sourceFPS: sourceFPS)
            budgetGuard.reset()
            lastBudgetPairCompletedTime = 0
            warmupPairsRemaining = 8
            totalInterpolationMs = 0
            batchCount = 0
            stagePrepMs = 0
            stageANEMs = 0
            stageSRMs = 0
            stageTotalMs = 0
            stagePairs = 0
            metalFlowFailedForSession = false
            metalFlowEngine?.reset()
            consecutiveLowLatencyErrors = 0
            lowLatencyFailedForSession = false
            didLogANEToMetalFallback = false
#if !targetEnvironment(simulator)
            candidateIndex = 0
            candidates.removeAll(keepingCapacity: true)
            candidatePlanSignature = ""
            vtsrOverloadStreak = 0
            if consumeVTSRRetryRequest() {
                vtsrDisabledForSession = false
            }
            flowCandidateIndex = 0
            flowCandidates.removeAll(keepingCapacity: true)
            flowPlanSignature = ""
            hybridFlowWarpFailedForSession = false
            flowWarpNeedsRandomSubmission = true
            flowCalibration = FlowVectorCalibration()
            teardownSession()
#endif
        }
    }

    private func drainLoop() async {
        var workingTargetFPS: OpticalFlowTargetFPS?
        while let step = popNextWorkerStep() {
            switch step {
            case .shutdownAndExit:
                autoreleasepool {
                    releaseAllResources()
                }
                markWorkerStopped()
                return
            case .reconfigureOnly(let targetFPS, let sourceFPS):
                workingTargetFPS = targetFPS
                applyReconfigureCleanup(targetFPS: targetFPS, sourceFPS: sourceFPS)
            case .job(
                let pts,
                let box,
                let jobGeneration,
                let jobSeekGeneration,
                let jobTargetFPS,
                let jobSourceFPS,
                let jobPlaybackSpeed,
                let jobSpatial2x,
                let jobEnginePreference,
                let needsReconfigure,
                let needsSeekReset,
                let skippedCount
            ):
                if needsReconfigure {
                    workingTargetFPS = jobTargetFPS
                    applyReconfigureCleanup(targetFPS: jobTargetFPS, sourceFPS: jobSourceFPS)
                } else if needsSeekReset {
                    previousFrame = nil
                    phaseScheduler.reset()
                    wasInSpeedBypass = false
                    speedBypassFrameCounter = 0
                    flushExcessPixelBufferPoolsIfAvailable()
                }
                if consumePendingPoolFlushRequest() {
                    flushExcessPixelBufferPoolsIfAvailable()
                }
                let baseTier = workingTargetFPS ?? jobTargetFPS
                let effectiveTier = OpticalFlowResolutionPlanner.speedCappedTargetTier(
                    requestedTier: baseTier,
                    sourceFPS: jobSourceFPS,
                    playbackSpeed: jobPlaybackSpeed
                )
                if phaseScheduler.targetTier != effectiveTier {
                    phaseScheduler = OpticalFlowPhaseScheduler(targetTier: effectiveTier, sourceFPS: jobSourceFPS)
                }
                let updatedTier = await processSingleFrame(
                    pts: pts,
                    currBuffer: box.buffer,
                    jobGeneration: jobGeneration,
                    jobSeekGeneration: jobSeekGeneration,
                    targetFPS: effectiveTier,
                    sourceFPS: jobSourceFPS,
                    playbackSpeed: jobPlaybackSpeed,
                    requestedSpatial2x: jobSpatial2x && effectiveTier.allowsSpatial2x,
                    enginePreference: jobEnginePreference,
                    skippedInputs: skippedCount
                )
                if let updatedTier {
                    workingTargetFPS = updatedTier
                }
            }
        }
    }

    private func processSingleFrame(
        pts currPTS: Double,
        currBuffer: CVPixelBuffer,
        jobGeneration: UInt64,
        jobSeekGeneration: UInt64,
        targetFPS: OpticalFlowTargetFPS,
        sourceFPS: Double,
        playbackSpeed: Double,
        requestedSpatial2x: Bool,
        enginePreference: InterpolationEnginePreference,
        skippedInputs: Int
    ) async -> OpticalFlowTargetFPS? {
        guard readGeneration() == jobGeneration else { return nil }
        let srcW = CVPixelBufferGetWidth(currBuffer)
        let srcH = CVPixelBufferGetHeight(currBuffer)
        guard srcW >= 64, srcH >= 64 else {
            guard readGeneration() == jobGeneration else { return nil }
            onBatch([RemoteOpticalFlowOutputFrame(pts: currPTS, buffer: currBuffer, seekGeneration: jobSeekGeneration)], 0, 0, "远程·ANE准备中")
            return nil
        }

        if OpticalFlowResolutionPlanner.shouldBypassOpticalFlowForPlaybackSpeed(
            sourceFPS: sourceFPS,
            playbackSpeed: playbackSpeed
        ) {
            let enteringBypass = !wasInSpeedBypass
            wasInSpeedBypass = true
            speedBypassFrameCounter += 1
            previousFrame = (pts: currPTS, rawBuffer: currBuffer, preparedBuffer: nil, preparedWidth: 0, preparedHeight: 0, preparedFormat: 0)
            phaseScheduler.reset()
            budgetGuard.reset()
            warmupPairsRemaining = max(warmupPairsRemaining, 6)
            guard readGeneration() == jobGeneration else { return nil }
            autoreleasepool {
                onBatch([RemoteOpticalFlowOutputFrame(pts: currPTS, buffer: currBuffer, seekGeneration: jobSeekGeneration)], 0, 0, "倍速原画直通")
            }
            flushExcessPixelBufferPoolsForSpeedBypassIfNeeded(enteringBypass: enteringBypass)
            return nil
        } else if wasInSpeedBypass {
            wasInSpeedBypass = false
            speedBypassFrameCounter = 0
            previousFrame = nil
            phaseScheduler.reset()
            budgetGuard.reset()
            flushExcessPixelBufferPoolsIfAvailable()
        }

        if let prev = previousFrame {
            let dt = currPTS - prev.pts
            if dt <= 0.008 || dt >= 0.35 {
                previousFrame = (pts: currPTS, rawBuffer: currBuffer, preparedBuffer: nil, preparedWidth: 0, preparedHeight: 0, preparedFormat: 0)
                phaseScheduler.reset()
                guard readGeneration() == jobGeneration else { return nil }
                onBatch([RemoteOpticalFlowOutputFrame(pts: currPTS, buffer: currBuffer, seekGeneration: jobSeekGeneration)], 0, 0, "远程硬解直通")
                return nil
            }

            let srcFmt = CVPixelBufferGetPixelFormatType(currBuffer)
            let is8BitSDR = RemoteOpticalFlowBudgetPlanner.is8BitSDRBiPlanarFormat(srcFmt)
            let wantsMetalByPreference = RemoteOpticalFlowBudgetPlanner.shouldUseHybridFlowWarp(
                sourceWidth: srcW,
                sourceHeight: srcH,
                targetFPS: targetFPS,
                isHDR: false,
                isDolbyVision: false,
                is8BitSDRPixelFormat: is8BitSDR,
                enginePreference: enginePreference
            )
            let fallbackFromFailedANE = lowLatencyFailedForSession
                && RemoteOpticalFlowBudgetPlanner.shouldUseHybridFlowWarp(
                    sourceWidth: srcW,
                    sourceHeight: srcH,
                    targetFPS: targetFPS,
                    isHDR: false,
                    isDolbyVision: false,
                    is8BitSDRPixelFormat: is8BitSDR,
                    enginePreference: .gpu4KNative
                )
            if !metalFlowFailedForSession, (wantsMetalByPreference || fallbackFromFailedANE) {
                if fallbackFromFailedANE && !didLogANEToMetalFallback {
                    didLogANEToMetalFallback = true
                    onLog?("[remote][warn] ANE 神经光流会话不可用，已自动回退至 Metal 金字塔 GPU 光流")
                }
                let flowEngine: MetalPyramidOpticalFlowEngine
                if let existing = metalFlowEngine {
                    flowEngine = existing
                } else {
                    let created = MetalPyramidOpticalFlowEngine()
                    metalFlowEngine = created
                    flowEngine = created
                }

                let maxSlots = max(1, targetFPS.maxInterpolatedFramesPerPair(sourceFPS: sourceFPS))
                let step = phaseScheduler.planStep(previousPTS: prev.pts, currentPTS: currPTS, maxAllowedSlots: maxSlots)
                let dims = MetalPyramidOpticalFlowEngine.recommendedFlowDimensions(sourceWidth: srcW, sourceHeight: srcH)
                let flowLabelPrefix = max(srcW, srcH) >= 3000 ? "原生4K GPU光流" : "原生GPU光流"
                let emittedLabel = "\(flowLabelPrefix) (矢量\(dims.width)×\(dims.height))"

                if step.interpolatedSlots.isEmpty {
                    previousFrame = (pts: currPTS, rawBuffer: currBuffer, preparedBuffer: nil, preparedWidth: 0, preparedHeight: 0, preparedFormat: 0)
                    guard readGeneration() == jobGeneration else { return nil }
                    let avg = batchCount > 0 ? totalInterpolationMs / Double(batchCount) : 0
                    onBatch([RemoteOpticalFlowOutputFrame(pts: currPTS, buffer: currBuffer, seekGeneration: jobSeekGeneration)], 0, avg, emittedLabel)
                    return nil
                }

                if let flowResult = await flowEngine.estimateFlow(prevBuffer: prev.rawBuffer, currBuffer: currBuffer) {
                    guard readGeneration() == jobGeneration else { return nil }
                    totalInterpolationMs += flowResult.elapsedMs
                    batchCount += 1
                    let avgMs = totalInterpolationMs / Double(max(1, batchCount))
                    if batchCount == 1 {
                        onLog?("[remote][gpu] 已激活零降采样 Metal 金字塔光流 (矢量网格=\(flowResult.flowWidth)×\(flowResult.flowHeight), 原画直采=\(srcW)×\(srcH), 耗时=\(String(format: "%.1f", flowResult.elapsedMs))ms)")
                    }
                    if flowResult.fallbackReason != .none || flowResult.nonFiniteFlowCount > 0 || flowResult.outlierFlowRatio > 0.20 {
                        onAnomaly?(
                            OpticalFlowAnomalyEvent(
                                fallbackReason: flowResult.fallbackReason,
                                isSceneCut: flowResult.isSceneCut,
                                rawSAD: flowResult.rawSAD,
                                warpedSAD: flowResult.warpedSAD,
                                outlierRatio: flowResult.outlierFlowRatio,
                                nonFiniteCount: flowResult.nonFiniteFlowCount,
                                meanLumaDelta: flowResult.meanLumaDelta,
                                fbInconsistentRatio: flowResult.fbInconsistentRatio,
                                signedFlashRatio: flowResult.signedFlashRatio,
                                maxFlowMagnitude: flowResult.maxFlowMagnitude
                            )
                        )
                    }

                    var outFrames: [RemoteOpticalFlowOutputFrame] = []
                    outFrames.reserveCapacity(step.interpolatedSlots.count + 1)
                    for slot in step.interpolatedSlots {
                        outFrames.append(
                            RemoteOpticalFlowOutputFrame(
                                pts: slot.pts,
                                payload: .metalFlowWarped(
                                    prevBuffer: prev.rawBuffer,
                                    currBuffer: currBuffer,
                                    forwardFlow: flowResult.forwardFlow,
                                    backwardFlow: flowResult.backwardFlow,
                                    phase: slot.phase,
                                    isSceneCut: flowResult.isSceneCut
                                ),
                                seekGeneration: jobSeekGeneration
                            )
                        )
                    }
                    if step.shouldEmitOriginalFrame || outFrames.isEmpty {
                        outFrames.append(RemoteOpticalFlowOutputFrame(pts: currPTS, buffer: currBuffer, seekGeneration: jobSeekGeneration))
                    }

                    previousFrame = (pts: currPTS, rawBuffer: currBuffer, preparedBuffer: nil, preparedWidth: 0, preparedHeight: 0, preparedFormat: 0)
                    onBatch(outFrames, step.interpolatedSlots.count, avgMs, emittedLabel)

                    if warmupPairsRemaining > 0 {
                        warmupPairsRemaining -= 1
                        return nil
                    }

                    let sourceIntervalMs = OpticalFlowResolutionPlanner.effectiveWallClockSourceIntervalMs(
                        sourceFPS: sourceFPS,
                        playbackSpeed: playbackSpeed
                    )
                    let canDowngradeFPS = false
                    let catchUpOverload = RemoteOpticalFlowBudgetPlanner.isCatchUpOverload(
                        skippedInputs: skippedInputs,
                        processMs: flowResult.elapsedMs,
                        sourceIntervalMs: sourceIntervalMs
                    )
                    if readIsTemporarySpeedBoost() || OpticalFlowResolutionPlanner.shouldSuppressResolutionDowngradeForPlaybackSpeed(playbackSpeed) {
                        budgetGuard.reset()
                        return nil
                    }
                    let action = budgetGuard.recordPair(
                        processMs: flowResult.elapsedMs,
                        sourceIntervalMs: sourceIntervalMs,
                        skippedForCatchUp: catchUpOverload,
                        canDowngradeResolution: false,
                        canDowngradeTargetFPS: canDowngradeFPS
                    )
                    if action == .downgradeTargetFPS, let lower = targetFPS.nextLowerTier {
                        updateWorkerTargetTier(lower)
                        phaseScheduler = OpticalFlowPhaseScheduler(targetTier: lower, sourceFPS: sourceFPS)
                        totalInterpolationMs = 0
                        batchCount = 0
                        onTargetDowngrade?(lower, "GPU原生光流持续超预算，自动稳帧至 \(lower.shortBadge)")
                        return lower
                    }
                    return nil
                } else {
                    metalFlowFailedForSession = true
                    onLog?("[remote][warn] Metal金字塔光流初始化或执行不可用，回退硬件光流通道: \(flowEngine.shaderInitError ?? "device unavailable")")
                }
            }
        }

#if targetEnvironment(simulator)
        previousFrame = (pts: currPTS, rawBuffer: currBuffer, preparedBuffer: nil, preparedWidth: 0, preparedHeight: 0, preparedFormat: 0)
        guard readGeneration() == jobGeneration else { return nil }
        let avg = batchCount > 0 ? totalInterpolationMs / Double(batchCount) : 0
        onBatch([RemoteOpticalFlowOutputFrame(pts: currPTS, buffer: currBuffer, seekGeneration: jobSeekGeneration)], 0, avg, "远程硬解直通")
        return nil
#else
        if let prev = previousFrame {
            if ensureSession(
                srcWidth: srcW,
                srcHeight: srcH,
                targetFPS: targetFPS,
                sourceFPS: sourceFPS,
                requestedSpatial2x: requestedSpatial2x,
                is10BitSource: Self.isTenBitPixelFormat(CVPixelBufferGetPixelFormatType(currBuffer))
            ),
               let processor,
               let activeCandidate,
               let destPool {
                let maxSlots = max(1, targetFPS.maxInterpolatedFramesPerPair(sourceFPS: sourceFPS))
                let step = phaseScheduler.planStep(previousPTS: prev.pts, currentPTS: currPTS, maxAllowedSlots: maxSlots)
                let pairStartHost = CACurrentMediaTime()
                let reusedPrev: CVPixelBuffer? = (prev.preparedWidth == activeCandidate.width
                    && prev.preparedHeight == activeCandidate.height
                    && prev.preparedFormat == activePixelFormat)
                    ? prev.preparedBuffer
                    : nil
                let rawDelta = max(1.0 / 120.0, min(0.35, currPTS - prev.pts))
                let monoPrevPTS = sessionMonotonicPTS
                let monoCurrPTS = monoPrevPTS + rawDelta
                let prepBundle: (
                    preparedCurr: CVPixelBuffer,
                    destBuffers: [CVPixelBuffer],
                    params: VTLowLatencyFrameInterpolationParameters
                )? = autoreleasepool {
                    guard !step.interpolatedSlots.isEmpty,
                          let preparedPrev = reusedPrev ?? prepareSourceBuffer(
                              prev.rawBuffer,
                              targetWidth: activeCandidate.width,
                              targetHeight: activeCandidate.height,
                              targetFormat: activePixelFormat
                          ),
                          let preparedCurr = prepareSourceBuffer(
                              currBuffer,
                              targetWidth: activeCandidate.width,
                              targetHeight: activeCandidate.height,
                              targetFormat: activePixelFormat
                          ),
                          let prevFrame = VTFrameProcessorFrame(buffer: preparedPrev, presentationTimeStamp: CMTime(seconds: monoPrevPTS, preferredTimescale: 600)),
                          let currFrame = VTFrameProcessorFrame(buffer: preparedCurr, presentationTimeStamp: CMTime(seconds: monoCurrPTS, preferredTimescale: 600)) else {
                        return nil
                    }
                    var phases: [Float] = []
                    var destBuffers: [CVPixelBuffer] = []
                    var destFrames: [VTFrameProcessorFrame] = []
                    phases.reserveCapacity(step.interpolatedSlots.count)
                    destBuffers.reserveCapacity(step.interpolatedSlots.count)
                    destFrames.reserveCapacity(step.interpolatedSlots.count)
                    for slot in step.interpolatedSlots {
                        var destOpt: CVPixelBuffer?
                        let st = CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, destPool, &destOpt)
                        guard st == kCVReturnSuccess, let destBuf = destOpt else { return nil }
                        CVBufferPropagateAttachments(currBuffer, destBuf)
                        let monoDestPTS = monoPrevPTS + rawDelta * Double(slot.phase)
                        guard let destFrame = VTFrameProcessorFrame(buffer: destBuf, presentationTimeStamp: CMTime(seconds: monoDestPTS, preferredTimescale: 600)) else {
                            return nil
                        }
                        phases.append(slot.phase)
                        destBuffers.append(destBuf)
                        destFrames.append(destFrame)
                    }
                    guard let params = VTLowLatencyFrameInterpolationParameters(
                        sourceFrame: currFrame,
                        previousFrame: prevFrame,
                        interpolationPhase: phases,
                        destinationFrames: destFrames
                    ) else {
                        return nil
                    }
                    return (preparedCurr, destBuffers, params)
                }
                if let prepBundle {
                    let preparedCurr = prepBundle.preparedCurr
                    let destBuffers = prepBundle.destBuffers
                    let params = prepBundle.params
                    sessionMonotonicPTS = monoCurrPTS
                    let tAfterPrep = CACurrentMediaTime()
                        let thermalNow = ProcessInfo.processInfo.thermalState
                        let shouldRunVTSR = !activeCandidate.spatial2x
                            && playbackSpeed <= 1.05
                            && RemoteOpticalFlowBudgetPlanner.shouldEnableANEVTSuperResolution(
                                targetFPS: targetFPS,
                                sourceWidth: srcW,
                                sourceHeight: srcH,
                                candidateWidth: activeCandidate.width,
                                candidateHeight: activeCandidate.height,
                                vtsrDisabledForSession: vtsrDisabledForSession,
                                thermalState: thermalNow
                            )
                        if !shouldRunVTSR && vtsrProcessor != nil {
                            teardownVTSRSession()
                        }
                        let wantsVTSR = shouldRunVTSR && ensureVTSRSession(
                            inWidth: activeCandidate.width,
                            inHeight: activeCandidate.height,
                            sourcePixelFormat: activePixelFormat
                        )
                        do {
                            let origJob: RemoteScaleJob?
                            if wantsVTSR,
                               step.shouldEmitOriginalFrame,
                               let origPool = orig1080Pool,
                               let origXfer = orig1080TransferSession {
                                origJob = RemoteScaleJob(source: currBuffer, pool: origPool, session: origXfer)
                            } else if activeCandidate.spatial2x,
                                      step.shouldEmitOriginalFrame,
                                      let origPool = origSpatial2xPool,
                                      let origXfer = origSpatial2xTransferSession {
                                origJob = RemoteScaleJob(source: currBuffer, pool: origPool, session: origXfer)
                            } else if activeCandidate.isLetterboxPadded,
                                      step.shouldEmitOriginalFrame,
                                      let origPool = letterboxOrigPool,
                                      let origXfer = letterboxOrigTransferSession {
                                origJob = RemoteScaleJob(source: currBuffer, pool: origPool, session: origXfer)
                            } else {
                                origJob = nil
                            }
                            async let origScaledBox: RemoteSendablePixelBuffer? = Self.performScale(origJob)
                            _ = try await processor.process(parameters: params)
                            let origBox = await origScaledBox
                            let tAfterANE = CACurrentMediaTime()
                            consecutiveLowLatencyErrors = 0
                            guard readGeneration() == jobGeneration else { return nil }

                            var usedVTSR = false
                            var srFailedThisBatch = false
                            var resolvedOutBuffers: [CVPixelBuffer]
                            if activeCandidate.isLetterboxPadded,
                               let activeW = activeCandidate.letterboxActiveWidth,
                               let activeH = activeCandidate.letterboxActiveHeight {
                                var cropped: [CVPixelBuffer] = []
                                cropped.reserveCapacity(destBuffers.count)
                                for destBuf in destBuffers {
                                    if let croppedBuf = cropLetterboxBuffer(
                                        destBuf,
                                        referenceColorSource: currBuffer,
                                        activeWidth: activeW,
                                        activeHeight: activeH
                                    ) {
                                        cropped.append(croppedBuf)
                                    } else {
                                        cropped.append(destBuf)
                                    }
                                }
                                resolvedOutBuffers = cropped
                            } else {
                                resolvedOutBuffers = destBuffers
                            }
                            var orig1080Buffer: CVPixelBuffer?

                            if wantsVTSR,
                               let srProc = vtsrProcessor,
                               let srPool = vtsrDestPool {
                                var upgraded: [CVPixelBuffer] = []
                                upgraded.reserveCapacity(destBuffers.count)
                                for destBuf in destBuffers {
                                    CVBufferPropagateAttachments(currBuffer, destBuf)
                                    var srOpt: CVPixelBuffer?
                                    let srStatus = CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, srPool, &srOpt)
                                    guard srStatus == kCVReturnSuccess,
                                          let srBuf = srOpt else {
                                        srFailedThisBatch = true
                                        break
                                    }
                                    CVBufferPropagateAttachments(currBuffer, srBuf)
                                    guard let srcFrame = VTFrameProcessorFrame(buffer: destBuf, presentationTimeStamp: CMTime(value: 0, timescale: 600)),
                                          let dstFrame = VTFrameProcessorFrame(buffer: srBuf, presentationTimeStamp: CMTime(value: 0, timescale: 600)) else {
                                        srFailedThisBatch = true
                                        break
                                    }
                                    let srParams = VTLowLatencySuperResolutionScalerParameters(sourceFrame: srcFrame, destinationFrame: dstFrame)
                                    do {
                                        _ = try await srProc.process(parameters: srParams)
                                        CVBufferPropagateAttachments(currBuffer, srBuf)
                                        upgraded.append(srBuf)
                                    } catch {
                                        srFailedThisBatch = true
                                        onLog?("[remote][perf] Apple VTSR AI 超分执行异常，已平滑退回 720p + MetalFX HDR: \(error.localizedDescription)")
                                        break
                                    }
                                }
                                if !srFailedThisBatch && upgraded.count == destBuffers.count {
                                    usedVTSR = true
                                    resolvedOutBuffers = upgraded
                                    if step.shouldEmitOriginalFrame || resolvedOutBuffers.isEmpty {
                                        orig1080Buffer = origBox?.buffer ?? prepareScaledBuffer(
                                            currBuffer,
                                            pool: orig1080Pool,
                                            transferSession: orig1080TransferSession
                                        )
                                    }
                                } else {
                                    vtsrDisabledForSession = true
                                    teardownVTSRSession()
                                }
                            }
                            let tAfterSR = CACurrentMediaTime()

                            guard readGeneration() == jobGeneration else { return nil }
                            let elapsedMs = (tAfterSR - pairStartHost) * 1000.0
                            totalInterpolationMs += elapsedMs
                            batchCount += 1
                            let avgMs = totalInterpolationMs / Double(max(1, batchCount))
                            let sourceIntervalMs = OpticalFlowResolutionPlanner.effectiveWallClockSourceIntervalMs(
                                sourceFPS: sourceFPS,
                                playbackSpeed: playbackSpeed
                            )

                            stagePrepMs += max(0, (tAfterPrep - pairStartHost) * 1000.0)
                            stageANEMs += max(0, (tAfterANE - tAfterPrep) * 1000.0)
                            stageSRMs += max(0, (tAfterSR - tAfterANE) * 1000.0)
                            stageTotalMs += elapsedMs
                            stagePairs += 1
                            if stagePairs >= 240 {
                                let denom = Double(stagePairs)
                                let vtsrState = usedVTSR ? "ON(\(vtsrOutWidth)x\(vtsrOutHeight))" : "OFF"
                                onLog?(String(format: "[remote][stage] pairs=%d prep=%.1fms ane+orig=%.1fms vtsr=%.1fms total=%.1fms budget=%.1fms vtsr=%@ cand=%dx%d", stagePairs, stagePrepMs / denom, stageANEMs / denom, stageSRMs / denom, stageTotalMs / denom, sourceIntervalMs, vtsrState, activeCandidate.width, activeCandidate.height))
                                stagePrepMs = 0
                                stageANEMs = 0
                                stageSRMs = 0
                                stageTotalMs = 0
                                stagePairs = 0
#if !targetEnvironment(simulator)
                                flushExcessPixelBufferPools()
#endif
                            }

                            autoreleasepool {
                                let effCandW = activeCandidate.letterboxActiveWidth ?? activeCandidate.width
                                let effCandH = activeCandidate.letterboxActiveHeight ?? activeCandidate.height
                                let attachRawDetail = (targetFPS == .x2)
                                    && (ProcessInfo.processInfo.physicalMemory >= 6_000_000_000)
                                    && RemoteOpticalFlowBudgetPlanner.shouldAttachRawDetailReference(
                                        sourceWidth: srcW,
                                        sourceHeight: srcH,
                                        candidateWidth: effCandW,
                                        candidateHeight: effCandH
                                    )
                                var outFrames: [RemoteOpticalFlowOutputFrame] = []
                                outFrames.reserveCapacity(step.interpolatedSlots.count + 1)
                                for (slot, frameBuf) in zip(step.interpolatedSlots, resolvedOutBuffers) {
                                    CVBufferPropagateAttachments(currBuffer, frameBuf)
                                    CVBufferRemoveAttachment(frameBuf, kCVImageBufferCleanApertureKey)
                                    if attachRawDetail {
                                        outFrames.append(RemoteOpticalFlowOutputFrame(
                                            pts: slot.pts,
                                            payload: .detailAssistedPixelBuffer(
                                                buffer: frameBuf,
                                                prevRaw: prev.rawBuffer,
                                                currRaw: currBuffer,
                                                phase: slot.phase
                                            ),
                                            seekGeneration: jobSeekGeneration
                                        ))
                                    } else {
                                        outFrames.append(RemoteOpticalFlowOutputFrame(pts: slot.pts, buffer: frameBuf, seekGeneration: jobSeekGeneration))
                                    }
                                }
                                if step.shouldEmitOriginalFrame || outFrames.isEmpty {
                                    let originalOutBuffer: CVPixelBuffer
                                    if usedVTSR, let orig1080Buffer {
                                        originalOutBuffer = orig1080Buffer
                                    } else if activeCandidate.spatial2x,
                                              let scaledSpatialOrig = origBox?.buffer ?? prepareScaledBuffer(
                                                  currBuffer,
                                                  pool: origSpatial2xPool,
                                                  transferSession: origSpatial2xTransferSession
                                              ) {
                                        originalOutBuffer = scaledSpatialOrig
                                    } else if activeCandidate.isLetterboxPadded,
                                              let scaledLBOrig = origBox?.buffer ?? prepareScaledBuffer(
                                                  currBuffer,
                                                  pool: letterboxOrigPool,
                                                  transferSession: letterboxOrigTransferSession
                                              ) {
                                        originalOutBuffer = scaledLBOrig
                                    } else {
                                        originalOutBuffer = RemoteOpticalFlowBudgetPlanner.shouldEmitPreparedOriginalFrame(
                                            sourceWidth: srcW,
                                            sourceHeight: srcH,
                                            candidateWidth: activeCandidate.width,
                                            candidateHeight: activeCandidate.height
                                        ) ? preparedCurr : currBuffer
                                    }
                                    if attachRawDetail && originalOutBuffer !== currBuffer {
                                        outFrames.append(RemoteOpticalFlowOutputFrame(
                                            pts: currPTS,
                                            payload: .detailAssistedPixelBuffer(
                                                buffer: originalOutBuffer,
                                                prevRaw: prev.rawBuffer,
                                                currRaw: currBuffer,
                                                phase: 1.0
                                            ),
                                            seekGeneration: jobSeekGeneration
                                        ))
                                    } else {
                                        outFrames.append(RemoteOpticalFlowOutputFrame(pts: currPTS, buffer: originalOutBuffer, seekGeneration: jobSeekGeneration))
                                    }
                                }
                                let emittedLabel = usedVTSR
                                    ? "ANE神经·\(activeCandidate.displayLabel)+VTSR \(vtsrOutWidth)×\(vtsrOutHeight)"
                                    : "ANE神经·\(activeCandidate.displayLabel)"
                                previousFrame = (
                                    pts: currPTS,
                                    rawBuffer: currBuffer,
                                    preparedBuffer: preparedCurr,
                                    preparedWidth: activeCandidate.width,
                                    preparedHeight: activeCandidate.height,
                                    preparedFormat: activePixelFormat
                                )
                                onBatch(outFrames, step.interpolatedSlots.count, avgMs, emittedLabel)
                            }

                            if warmupPairsRemaining > 0 {
                                clearPendingRenderBusyDrops()
                                if elapsedMs <= max(4.0, sourceIntervalMs) * 2.2 {
                                    warmupPairsRemaining -= 1
                                    return nil
                                }
                                warmupPairsRemaining = 0
                            }

                            if usedVTSR {
                                if RemoteOpticalFlowBudgetPlanner.isVTSRPairOverBudget(
                                    elapsedMs: elapsedMs,
                                    sourceIntervalMs: sourceIntervalMs
                                ) {
                                    vtsrOverloadStreak += 1
                                    if vtsrOverloadStreak >= RemoteOpticalFlowBudgetPlanner.vtsrOverloadStreakLimit {
                                        vtsrDisabledForSession = true
                                        vtsrOverloadStreak = 0
                                        teardownVTSRSession()
                                        clearPendingInputsForTransition()
                                        warmupPairsRemaining = 6
                                        budgetGuard.reset()
                                        totalInterpolationMs = 0
                                        batchCount = 0
                                        onLog?("[remote][perf] VTSR 1080p AI 超分联合耗时超预算 (单对=\(String(format: "%.1f", elapsedMs))ms, 预算=\(String(format: "%.1f", sourceIntervalMs))ms)，自动无缝退回 720p + MetalFX HDR")
                                        return nil
                                    }
                                } else {
                                    vtsrOverloadStreak = 0
                                }
                            }
                            if readIsTemporarySpeedBoost() || OpticalFlowResolutionPlanner.shouldSuppressResolutionDowngradeForPlaybackSpeed(playbackSpeed) {
                                clearPendingRenderBusyDrops()
                                budgetGuard.reset()
                                lastBudgetPairCompletedTime = 0
                                return nil
                            }
                            let canDowngradeRes = RemoteOpticalFlowBudgetPlanner.canDowngradeResolution(
                                usedVTSR: usedVTSR, candidateIndex: candidateIndex, candidateCount: candidates.count
                            )
                            let renderBusyOverload = consumeRenderBusyOverloadAndRecordSource(max(srcW, srcH))
                            let canDowngradeFPS = false
                            let catchUpOverload = RemoteOpticalFlowBudgetPlanner.isCatchUpOverload(
                                skippedInputs: skippedInputs, processMs: elapsedMs, sourceIntervalMs: sourceIntervalMs
                            ) || (renderBusyOverload && canDowngradeRes)
                            let budgetNow = CACurrentMediaTime()
                            if Self.shouldResetBudgetAfterStallGap(lastCompletedTime: lastBudgetPairCompletedTime, now: budgetNow) {
                                budgetGuard.reset()
                                extendRenderBusyExempt(for: Self.stallGapRenderBusyExemptSeconds, now: budgetNow)
                                lastBudgetPairCompletedTime = budgetNow
                                return nil
                            }
                            lastBudgetPairCompletedTime = budgetNow
                            var action = budgetGuard.recordPair(
                                processMs: elapsedMs,
                                sourceIntervalMs: RemoteOpticalFlowBudgetPlanner.effectiveBudgetGuardSourceIntervalMs(
                                    sourceIntervalMs: sourceIntervalMs, usedVTSR: usedVTSR, targetFPS: targetFPS
                                ),
                                skippedForCatchUp: catchUpOverload,
                                canDowngradeResolution: canDowngradeRes,
                                canDowngradeTargetFPS: canDowngradeFPS
                            )
                            if renderBusyOverload && canDowngradeRes { action = .downgradeResolution }
                            switch action {
                            case .keep:
                                handleKeepAndMaybeUpgradeResolution(elapsedMs: elapsedMs, sourceIntervalMs: sourceIntervalMs, thermalNow: thermalNow)
                                return nil
                            case .downgradeResolution:
                                if usedVTSR {
                                    vtsrDisabledForSession = true
                                    vtsrOverloadStreak = 0
                                    teardownVTSRSession()
                                    clearPendingInputsForTransition()
                                    warmupPairsRemaining = 6
                                    budgetGuard.reset()
                                    totalInterpolationMs = 0
                                    batchCount = 0
                                    onLog?(RemoteOpticalFlowBudgetPlanner.vtsrBudgetDisabledLogMessage(
                                        targetTier: targetFPS,
                                        avgMs: avgMs,
                                        sourceIntervalMs: sourceIntervalMs,
                                        renderBusyOverload: renderBusyOverload
                                    ))
                                    return nil
                                } else if candidateIndex + 1 < candidates.count {
                                    let prevLabel = activeCandidate.displayLabel
                                    candidateIndex += 1
                                    abundantUpgradeStreak = 0
                                    let nextLabel = candidates[candidateIndex].displayLabel
                                    if RemoteOpticalFlowBudgetPlanner.shouldDisableVTSROnResolutionDowngrade(renderBusyOverload: renderBusyOverload) {
                                        vtsrDisabledForSession = true
                                        vtsrOverloadStreak = 0
                                        teardownVTSRSession()
                                    }
                                    teardownSession()
                                    totalInterpolationMs = 0
                                    batchCount = 0
                                    let overloadReason = renderBusyOverload ? "GPU渲染拥堵丢帧" : "远程光流超预算"
                                    onLog?("[remote][perf] \(overloadReason) (单对=\(String(format: "%.1f", elapsedMs))ms, 均值=\(String(format: "%.1f", avgMs))ms, 预算=\(String(format: "%.1f", sourceIntervalMs))ms)，\(prevLabel) 自动降分辨率 -> \(nextLabel)")
                                    return nil
                                } else if let lower = targetFPS.nextLowerTier {
                                    updateWorkerTargetTier(lower)
                                    phaseScheduler = OpticalFlowPhaseScheduler(targetTier: lower, sourceFPS: sourceFPS)
                                    candidateIndex = 0
                                    candidates.removeAll(keepingCapacity: true)
                                    candidatePlanSignature = ""
                                    previousFrame = nil
                                    teardownSession()
                                    clearPendingInputsForTransition()
                                    warmupPairsRemaining = 6
                                    budgetGuard.reset()
                                    totalInterpolationMs = 0
                                    batchCount = 0
                                    onSpatial2xChange?(false)
                                    onTargetDowngrade?(lower, "远程光流分辨率已触底，自动稳帧降档至 \(lower.shortBadge)")
                                    return lower
                                }
                            case .downgradeTargetFPS:
                                if let lower = targetFPS.nextLowerTier {
                                    updateWorkerTargetTier(lower)
                                    phaseScheduler = OpticalFlowPhaseScheduler(targetTier: lower, sourceFPS: sourceFPS)
                                    candidateIndex = 0
                                    candidates.removeAll(keepingCapacity: true)
                                    candidatePlanSignature = ""
                                    previousFrame = nil
                                    teardownSession()
                                    clearPendingInputsForTransition()
                                    warmupPairsRemaining = 6
                                    budgetGuard.reset()
                                    totalInterpolationMs = 0
                                    batchCount = 0
                                    onSpatial2xChange?(false)
                                    onTargetDowngrade?(lower, "远程光流持续超预算或追帧跳过，自动稳帧至 \(lower.shortBadge)")
                                    return lower
                                }
                            }
                            return nil
                        } catch {
                            let now = CACurrentMediaTime()
                            if activeCandidate.spatial2x {
                                let prevLabel = activeCandidate.displayLabel
                                spatial2xHardwareUnsupported = true
                                consecutiveLowLatencyErrors = 0
                                if let nonSpatialIndex = candidates.indices.first(where: { $0 >= candidateIndex && !candidates[$0].spatial2x }) {
                                    candidateIndex = nonSpatialIndex
                                    let nextLabel = candidates[nonSpatialIndex].displayLabel
                                    onSpatial2xChange?(false)
                                    onLog?("[remote][warn] 当前机型硬件不支持时空联合 2× 超分 (\(prevLabel): \(error.localizedDescription))，已自动切回标准 ANE 光流 \(nextLabel)")
                                } else {
                                    lowLatencyFailedForSession = true
                                    onSpatial2xChange?(false)
                                    onLog?("[remote][warn] 硬件不支持时空联合 2× 超分且无可用降级候选 (\(prevLabel))，已切回原画直通: \(error.localizedDescription)")
                                }
                            } else {
                                let errMsg = error.localizedDescription
                                let isInitFailure = errMsg.localizedCaseInsensitiveContains("not initialized") || errMsg.contains("-19730")
                                if isInitFailure {
                                    Self.recordInitFailedCandidateSize("\(activeCandidate.width)x\(activeCandidate.height)")
                                }
                                consecutiveLowLatencyErrors += isInitFailure ? 2 : 1
                                if consecutiveLowLatencyErrors >= 2 {
                                    let prevLabel = activeCandidate.displayLabel
                                    if candidateIndex + 1 < candidates.count {
                                        candidateIndex += 1
                                        let nextLabel = candidates[candidateIndex].displayLabel
                                        consecutiveLowLatencyErrors = 0
                                        let nsErr = error as NSError
                                        onLog?("[remote][warn] 远程光流推理异常 (\(prevLabel), fmt=\(HEVCFormatNormalizer.fourCCString(activePixelFormat)), code=\(nsErr.domain):\(nsErr.code))，自动降档切换 -> \(nextLabel): \(error.localizedDescription)")
                                    } else {
                                        lowLatencyFailedForSession = true
                                        onLog?("[remote][warn] 远程光流候选耗尽 (\(prevLabel))，已熔断切回原画直通: \(error.localizedDescription)")
                                    }
                                } else if now - lastErrorLogTime > 2.0 {
                                    lastErrorLogTime = now
                                    onLog?("[remote][warn] 远程光流推理异常 (\(activeCandidate.displayLabel)): \(error.localizedDescription)")
                                }
                            }
                            teardownSession()
                        }
                } else if step.interpolatedSlots.isEmpty {
                    previousFrame = (pts: currPTS, rawBuffer: currBuffer, preparedBuffer: nil, preparedWidth: 0, preparedHeight: 0, preparedFormat: 0)
                    guard readGeneration() == jobGeneration else { return nil }
                    let avg = batchCount > 0 ? totalInterpolationMs / Double(batchCount) : 0
                    onBatch([RemoteOpticalFlowOutputFrame(pts: currPTS, buffer: currBuffer, seekGeneration: jobSeekGeneration)], 0, avg, "ANE神经·\(activeCandidate.displayLabel)")
                    return nil
                }
            }
        }

        let isWarmupSeed = (previousFrame == nil) && !lowLatencyFailedForSession
        previousFrame = (pts: currPTS, rawBuffer: currBuffer, preparedBuffer: nil, preparedWidth: 0, preparedHeight: 0, preparedFormat: 0)
        guard readGeneration() == jobGeneration else { return nil }
        let avg = batchCount > 0 ? totalInterpolationMs / Double(batchCount) : 0
        let fallbackLabel = isWarmupSeed ? "远程·ANE准备中" : "远程硬解直通"
        onBatch([RemoteOpticalFlowOutputFrame(pts: currPTS, buffer: currBuffer, seekGeneration: jobSeekGeneration)], 0, avg, fallbackLabel)
        return nil
#endif
    }

#if !targetEnvironment(simulator)
    private func ensureHybridFlowWarpSession(
        srcWidth: Int,
        srcHeight: Int,
        targetFPS: OpticalFlowTargetFPS,
        sourceFPS: Double,
        srcPixelFormat: OSType,
        enginePreference: InterpolationEnginePreference = .gpu4KNative
    ) -> Bool {
        guard !hybridFlowWarpFailedForSession,
              VTOpticalFlowConfiguration.isSupported,
              RemoteOpticalFlowBudgetPlanner.shouldUseHybridFlowWarp(
                  sourceWidth: srcWidth,
                  sourceHeight: srcHeight,
                  targetFPS: targetFPS,
                  isHDR: false,
                  isDolbyVision: false,
                  is8BitSDRPixelFormat: RemoteOpticalFlowBudgetPlanner.is8BitSDRBiPlanarFormat(srcPixelFormat),
                  enginePreference: enginePreference
              ) else {
            return false
        }

        let maxInterp = max(1, targetFPS.maxInterpolatedFramesPerPair(sourceFPS: sourceFPS))
        let planSig = "flow:\(srcWidth)x\(srcHeight):\(maxInterp)"
        if planSig != flowPlanSignature {
            flowCandidates = RemoteOpticalFlowBudgetPlanner.buildHybridFlowCandidates(
                sourceWidth: srcWidth,
                sourceHeight: srcHeight,
                maxInterpolatedFrames: maxInterp
            )
            flowPlanSignature = planSig
            flowCandidateIndex = 0
        }
        guard flowCandidateIndex < flowCandidates.count else {
            return false
        }

        let sig = "\(planSig):idx\(flowCandidateIndex)"
        if sig == activeSignature, isHybridFlowWarpActive, processor != nil, flowDestPool != nil {
            return true
        }
        teardownSession()

        for index in flowCandidateIndex..<flowCandidates.count {
            let flowDims = flowCandidates[index]
            guard let config = VTOpticalFlowConfiguration(
                frameWidth: flowDims.width,
                frameHeight: flowDims.height,
                qualityPrioritization: .normal,
                revision: VTOpticalFlowConfiguration.defaultRevision
            ) else {
                continue
            }

            let proc = VTFrameProcessor()
            do {
                try proc.startSession(configuration: config)
            } catch {
                proc.endSession()
                continue
            }

            let supportedSourceFormats = Self.extractPixelFormatTypes(from: config.sourcePixelBufferAttributes)
            let chosenSourceFormat: OSType = FlowVectorCalibrator.selectOptimalFlowSourceFormat(from: supportedSourceFormats)
            let supportedSrcDesc = supportedSourceFormats.map { HEVCFormatNormalizer.fourCCString($0) }.joined(separator: ",")

            let supportedFlowFormats = Self.extractPixelFormatTypes(from: config.destinationPixelBufferAttributes)
            let chosenFlowFormat: OSType
            if supportedFlowFormats.contains(kCVPixelFormatType_TwoComponent16Half) {
                chosenFlowFormat = kCVPixelFormatType_TwoComponent16Half
            } else if supportedFlowFormats.contains(kCVPixelFormatType_TwoComponent32Float) {
                chosenFlowFormat = kCVPixelFormatType_TwoComponent32Float
            } else if let first = supportedFlowFormats.first {
                chosenFlowFormat = first
            } else {
                chosenFlowFormat = kCVPixelFormatType_TwoComponent16Half
            }

            let srcPoolAttrs: [String: Any] = [
                kCVPixelBufferPoolMinimumBufferCountKey as String: 6,
                kCVPixelBufferPoolMaximumBufferAgeKey as String: 3.0
            ]
            var srcNormAttrs: [String: Any] = [:]
            for (k, v) in config.sourcePixelBufferAttributes {
                srcNormAttrs[k] = v
            }
            srcNormAttrs[kCVPixelBufferWidthKey as String] = flowDims.width
            srcNormAttrs[kCVPixelBufferHeightKey as String] = flowDims.height
            srcNormAttrs[kCVPixelBufferPixelFormatTypeKey as String] = NSNumber(value: chosenSourceFormat)
            if srcNormAttrs[kCVPixelBufferIOSurfacePropertiesKey as String] == nil {
                srcNormAttrs[kCVPixelBufferIOSurfacePropertiesKey as String] = [:]
            }
            if srcNormAttrs[kCVPixelBufferMetalCompatibilityKey as String] == nil {
                srcNormAttrs[kCVPixelBufferMetalCompatibilityKey as String] = true
            }
            var normPool: CVPixelBufferPool?
            let srcStatus = CVPixelBufferPoolCreate(kCFAllocatorDefault, srcPoolAttrs as CFDictionary, srcNormAttrs as CFDictionary, &normPool)
            guard srcStatus == kCVReturnSuccess, let normPool else {
                proc.endSession()
                continue
            }

            let flowPoolAttrs: [String: Any] = [
                kCVPixelBufferPoolMinimumBufferCountKey as String: 16,
                kCVPixelBufferPoolMaximumBufferAgeKey as String: 3.0
            ]
            var flowDstAttrs: [String: Any] = [:]
            for (k, v) in config.destinationPixelBufferAttributes {
                flowDstAttrs[k] = v
            }
            flowDstAttrs[kCVPixelBufferWidthKey as String] = flowDims.width
            flowDstAttrs[kCVPixelBufferHeightKey as String] = flowDims.height
            flowDstAttrs[kCVPixelBufferPixelFormatTypeKey as String] = NSNumber(value: chosenFlowFormat)
            if flowDstAttrs[kCVPixelBufferIOSurfacePropertiesKey as String] == nil {
                flowDstAttrs[kCVPixelBufferIOSurfacePropertiesKey as String] = [:]
            }
            if flowDstAttrs[kCVPixelBufferMetalCompatibilityKey as String] == nil {
                flowDstAttrs[kCVPixelBufferMetalCompatibilityKey as String] = true
            }
            var flowPool: CVPixelBufferPool?
            let dstStatus = CVPixelBufferPoolCreate(kCFAllocatorDefault, flowPoolAttrs as CFDictionary, flowDstAttrs as CFDictionary, &flowPool)
            guard dstStatus == kCVReturnSuccess, let flowPool else {
                proc.endSession()
                continue
            }

            var xfer: VTPixelTransferSession?
            VTPixelTransferSessionCreate(allocator: kCFAllocatorDefault, pixelTransferSessionOut: &xfer)

            self.processor = proc
            self.flowConfiguration = config
            self.isHybridFlowWarpActive = true
            self.flowCandidateIndex = index
            self.activeFlowWidth = flowDims.width
            self.activeFlowHeight = flowDims.height
            self.activePixelFormat = chosenSourceFormat
            self.activeFlowPixelFormat = chosenFlowFormat
            self.sourceNormPool = normPool
            self.sourceTransferSession = xfer
            self.flowDestPool = flowPool
            self.flowWarpNeedsRandomSubmission = true
            self.flowCalibration = FlowVectorCalibration()
            self.activeSignature = "\(planSig):idx\(index)"
            self.warmupPairsRemaining = 8
            onLog?("[remote][ane] 已激活4K原生光流变形会话 v2: FlowWarp \(flowDims.width)×\(flowDims.height) -> \(srcWidth)×\(srcHeight) (flowFmt=\(HEVCFormatNormalizer.fourCCString(chosenFlowFormat)), srcFmt=\(HEVCFormatNormalizer.fourCCString(chosenSourceFormat)), supportedSrc=[\(supportedSrcDesc)])")
            return true
        }
        return false
    }
#endif
}
