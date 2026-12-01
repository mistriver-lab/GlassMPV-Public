import CoreVideo
import Foundation
import Metal
import QuartzCore

struct SendableMetalTexture: @unchecked Sendable {
    let texture: MTLTexture
}

enum OpticalFlowFallbackReason: String, Sendable {
    case none
    case sceneCut
    case flashStrobe
    case flowCollapse
}

struct MetalOpticalFlowResult: Sendable {
    let forwardFlow: SendableMetalTexture
    let backwardFlow: SendableMetalTexture
    let flowWidth: Int
    let flowHeight: Int
    let isSceneCut: Bool
    let rawSAD: Float
    let warpedSAD: Float
    let outlierFlowRatio: Float
    let nonFiniteFlowCount: Int
    let meanLumaDelta: Float
    let fbInconsistentRatio: Float
    let signedFlashRatio: Float
    let maxFlowMagnitude: Float
    let fallbackReason: OpticalFlowFallbackReason
    let elapsedMs: Double
}

private struct PyramidBuildUniforms {
    var srcWidth: UInt32
    var srcHeight: UInt32
    var dstWidth: UInt32
    var dstHeight: UInt32
    var isVideoRange: UInt32
}

private struct PyramidMatchUniforms {
    var width: UInt32
    var height: UInt32
    var coarseWidth: UInt32
    var coarseHeight: UInt32
    var searchRadius: Int32
    var levelIndex: UInt32
    var outputNormalizedUV: UInt32
    var patchStep: Float
}

private struct PyramidStatsUniforms {
    var width: UInt32
    var height: UInt32
}

/// Pure-Metal 4-level GPU optical flow pyramid engine (256x144 L3 + precomputed RGBA16F (Y, Gx, Gy) feature pyramid -> normalized UV RG16F fields).
/// Compiles and runs on both real iOS devices (iphoneos) and macOS iOS Simulator.
final class MetalPyramidOpticalFlowEngine: @unchecked Sendable {
    private(set) var shaderInitError: String?

    private let lock = NSLock()
    private let device: MTLDevice?
    private let commandQueue: MTLCommandQueue?
    private var textureCache: CVMetalTextureCache?

    private var buildLumaPipeline: MTLComputePipelineState?
    private var downsampleLumaPipeline: MTLComputePipelineState?
    private var buildFeatureFromLumaPipeline: MTLComputePipelineState?
    private var estimateCoarsePipeline: MTLComputePipelineState?
    private var refineFlowPipeline: MTLComputePipelineState?
    private var medianFilterPipeline: MTLComputePipelineState?
    private var bilateralSmoothPipeline: MTLComputePipelineState?
    private var sceneCutStatsPipeline: MTLComputePipelineState?
    private var sanitizeLocalFlowPipeline: MTLComputePipelineState?

    private var allocatedFlowW: Int = 0
    private var allocatedFlowH: Int = 0
    private var prevPyramid: [MTLTexture] = []
    private var currPyramid: [MTLTexture] = []
    private var prevFeaturePyramid: [MTLTexture] = []
    private var currFeaturePyramid: [MTLTexture] = []
    private var fwdScratch: [MTLTexture] = []
    private var bwdScratch: [MTLTexture] = []
    private var fwdFiltered: [MTLTexture] = []
    private var bwdFiltered: [MTLTexture] = []
    private var flowRing: [(fwd: MTLTexture, bwd: MTLTexture)] = []
    private var ringCursor: Int = 0
    private var statsBuffer: MTLBuffer?

    private static let ringCapacity = 16

    init() {
        let dev = MTLCreateSystemDefaultDevice()
        self.device = dev
        self.commandQueue = dev?.makeCommandQueue()
        if let dev {
            var cache: CVMetalTextureCache?
            CVMetalTextureCacheCreate(kCFAllocatorDefault, nil, dev, nil, &cache)
            self.textureCache = cache
            self.statsBuffer = dev.makeBuffer(length: 8 * MemoryLayout<Float>.size, options: .storageModeShared)
            do {
                let library = try MetalShaderLibrary.loadDefaultLibrary(device: dev)
                self.buildLumaPipeline = try library.makeFunction(name: "buildLumaLevel3").map {
                    try dev.makeComputePipelineState(function: $0)
                }
                self.downsampleLumaPipeline = try library.makeFunction(name: "downsampleLuma2x").map {
                    try dev.makeComputePipelineState(function: $0)
                }
                self.buildFeatureFromLumaPipeline = try library.makeFunction(name: "buildFeatureFromLuma").map {
                    try dev.makeComputePipelineState(function: $0)
                }
                self.estimateCoarsePipeline = try library.makeFunction(name: "estimateFlowCoarse").map {
                    try dev.makeComputePipelineState(function: $0)
                }
                self.refineFlowPipeline = try library.makeFunction(name: "refineFlowLevel").map {
                    try dev.makeComputePipelineState(function: $0)
                }
                self.medianFilterPipeline = try library.makeFunction(name: "medianFilterFlow3x3").map {
                    try dev.makeComputePipelineState(function: $0)
                }
                self.bilateralSmoothPipeline = try library.makeFunction(name: "bilateralSmoothFlow").map {
                    try dev.makeComputePipelineState(function: $0)
                }
                self.sceneCutStatsPipeline = try library.makeFunction(name: "computeSceneCutStats").map {
                    try dev.makeComputePipelineState(function: $0)
                }
                self.sanitizeLocalFlowPipeline = try library.makeFunction(name: "sanitizeLocalFlowReliability").map {
                    try dev.makeComputePipelineState(function: $0)
                }
            } catch {
                self.shaderInitError = error.localizedDescription
            }
        }
    }

    static func recommendedFlowDimensions(sourceWidth: Int, sourceHeight: Int) -> (width: Int, height: Int) {
        let safeW = max(64, sourceWidth)
        let safeH = max(64, sourceHeight)
        let isLandscape = safeW >= safeH
        let capW = isLandscape ? 256 : 144
        let capH = isLandscape ? 144 : 256
        let scale = min(1.0, min(Double(capW) / Double(safeW), Double(capH) / Double(safeH)))
        func align8(_ value: Int) -> Int {
            let clamped = max(64, value)
            return clamped - (clamped % 8)
        }
        return (align8(Int(floor(Double(safeW) * scale))), align8(Int(floor(Double(safeH) * scale))))
    }

    func reset() {
        lock.lock()
        ringCursor = 0
        if let textureCache {
            CVMetalTextureCacheFlush(textureCache, 0)
        }
        lock.unlock()
    }

    static func evaluateSceneCut(rawSAD: Float, warpedSAD: Float) -> Bool {
        guard rawSAD.isFinite, warpedSAD.isFinite else { return false }
        return rawSAD > 0.22 && warpedSAD > 0.16 && warpedSAD > rawSAD * 0.78
    }

    static func evaluateFallbackReason(
        rawSAD: Float,
        warpedSAD: Float,
        outlierRatio: Float,
        nonFiniteCount: Int,
        meanLumaDelta: Float,
        fbInconsistentRatio: Float,
        signedFlashRatio: Float
    ) -> OpticalFlowFallbackReason {
        if (meanLumaDelta.isFinite && meanLumaDelta >= 0.065)
            || (signedFlashRatio.isFinite && signedFlashRatio >= 0.16) {
            return .flashStrobe
        }
        if evaluateSceneCut(rawSAD: rawSAD, warpedSAD: warpedSAD) {
            return .sceneCut
        }
        if nonFiniteCount > 0
            || (outlierRatio.isFinite && outlierRatio >= 0.18)
            || (fbInconsistentRatio.isFinite && fbInconsistentRatio >= 0.24) {
            return .flowCollapse
        }
        return .none
    }

    func estimateFlow(prevBuffer: CVPixelBuffer, currBuffer: CVPixelBuffer) async -> MetalOpticalFlowResult? {
        guard let encoded = encodeFlowCommandBuffer(prevBuffer: prevBuffer, currBuffer: currBuffer) else {
            return nil
        }
        let commandBuffer = encoded.commandBuffer
        let statsBuffer = encoded.statsBuffer
        let fwdTex = encoded.fwdTex
        let bwdTex = encoded.bwdTex
        let flowW = encoded.flowW
        let flowH = encoded.flowH
        let startHost = encoded.startHost

        return await withCheckedContinuation { continuation in
            commandBuffer.addCompletedHandler { _ in
                let elapsedMs = (CACurrentMediaTime() - startHost) * 1000.0
                let statsPtr = statsBuffer.contents().assumingMemoryBound(to: Float.self)
                let rawSAD = statsPtr[0]
                let warpedSAD = statsPtr[1]
                let outlierRatio = statsPtr[2].isFinite ? max(0, min(1, statsPtr[2])) : 0
                let nonFiniteCount = statsPtr[3].isFinite ? max(0, Int(statsPtr[3].rounded())) : 0
                let meanLumaDelta = statsPtr[4].isFinite ? max(0, min(1, statsPtr[4])) : 0
                let fbInconsistentRatio = statsPtr[5].isFinite ? max(0, min(1, statsPtr[5])) : 0
                let signedFlashRatio = statsPtr[6].isFinite ? max(0, min(1, statsPtr[6])) : 0
                let maxFlowMagnitude = statsPtr[7].isFinite ? max(0, statsPtr[7]) : 0
                let fallbackReason = Self.evaluateFallbackReason(
                    rawSAD: rawSAD,
                    warpedSAD: warpedSAD,
                    outlierRatio: outlierRatio,
                    nonFiniteCount: nonFiniteCount,
                    meanLumaDelta: meanLumaDelta,
                    fbInconsistentRatio: fbInconsistentRatio,
                    signedFlashRatio: signedFlashRatio
                )
                let isCut = fallbackReason != .none
                continuation.resume(
                    returning: MetalOpticalFlowResult(
                        forwardFlow: SendableMetalTexture(texture: fwdTex),
                        backwardFlow: SendableMetalTexture(texture: bwdTex),
                        flowWidth: flowW,
                        flowHeight: flowH,
                        isSceneCut: isCut,
                        rawSAD: rawSAD,
                        warpedSAD: warpedSAD,
                        outlierFlowRatio: outlierRatio,
                        nonFiniteFlowCount: nonFiniteCount,
                        meanLumaDelta: meanLumaDelta,
                        fbInconsistentRatio: fbInconsistentRatio,
                        signedFlashRatio: signedFlashRatio,
                        maxFlowMagnitude: maxFlowMagnitude,
                        fallbackReason: fallbackReason,
                        elapsedMs: elapsedMs
                    )
                )
            }
            commandBuffer.commit()
        }
    }

    private func encodeFlowCommandBuffer(
        prevBuffer: CVPixelBuffer,
        currBuffer: CVPixelBuffer
    ) -> (
        commandBuffer: MTLCommandBuffer,
        statsBuffer: MTLBuffer,
        fwdTex: MTLTexture,
        bwdTex: MTLTexture,
        flowW: Int,
        flowH: Int,
        startHost: CFTimeInterval
    )? {
        let srcW = CVPixelBufferGetWidth(currBuffer)
        let srcH = CVPixelBufferGetHeight(currBuffer)
        guard srcW >= 64, srcH >= 64 else { return nil }

        let targetDims = Self.recommendedFlowDimensions(sourceWidth: srcW, sourceHeight: srcH)

        lock.lock()
        defer { lock.unlock() }

        guard let device,
              let commandQueue,
              let textureCache,
              let statsBuffer,
              let buildLumaPipeline,
              let downsampleLumaPipeline,
              let buildFeatureFromLumaPipeline,
              let estimateCoarsePipeline,
              let refineFlowPipeline,
              let medianFilterPipeline,
              let bilateralSmoothPipeline,
              let sceneCutStatsPipeline,
              let sanitizeLocalFlowPipeline else {
            return nil
        }

        guard ensureResourcesLocked(device: device, flowW: targetDims.width, flowH: targetDims.height),
              prevPyramid.count == 4,
              currPyramid.count == 4,
              prevFeaturePyramid.count == 4,
              currFeaturePyramid.count == 4,
              fwdScratch.count == 4,
              bwdScratch.count == 4,
              fwdFiltered.count == 4,
              bwdFiltered.count == 4,
              !flowRing.isEmpty else {
            return nil
        }

        let fmt = CVPixelBufferGetPixelFormatType(currBuffer)
        let isVideoRange: UInt32 = (fmt == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
            || fmt == kCVPixelFormatType_420YpCbCr10BiPlanarFullRange) ? 0 : 1

        guard let prevYTex = makeLumaTexture(from: prevBuffer, cache: textureCache),
              let currYTex = makeLumaTexture(from: currBuffer, cache: textureCache),
              let commandBuffer = commandQueue.makeCommandBuffer() else {
            return nil
        }

        let outPair = flowRing[ringCursor % flowRing.count]
        ringCursor &+= 1
        let startHost = CACurrentMediaTime()

        // 1. Build 4-level luma + precomputed RGBA16F (Y, Gx, Gy) feature pyramids
        encodeLumaAndFeaturePyramid(
            srcY: prevYTex,
            srcW: srcW,
            srcH: srcH,
            isVideoRange: isVideoRange,
            lumaPyramid: prevPyramid,
            featurePyramid: prevFeaturePyramid,
            commandBuffer: commandBuffer,
            buildPipeline: buildLumaPipeline,
            downsamplePipeline: downsampleLumaPipeline,
            featurePipeline: buildFeatureFromLumaPipeline
        )
        encodeLumaAndFeaturePyramid(
            srcY: currYTex,
            srcW: srcW,
            srcH: srcH,
            isVideoRange: isVideoRange,
            lumaPyramid: currPyramid,
            featurePyramid: currFeaturePyramid,
            commandBuffer: commandBuffer,
            buildPipeline: buildLumaPipeline,
            downsamplePipeline: downsampleLumaPipeline,
            featurePipeline: buildFeatureFromLumaPipeline
        )

        // 2. Forward flow (prev -> curr): curr(uv + F(uv)) ~= prev(uv)
        encodeFlowEstimation(
            refFeaturePyramid: prevFeaturePyramid,
            tgtFeaturePyramid: currFeaturePyramid,
            guideLumaL3: prevPyramid[3],
            scratchFlows: fwdScratch,
            filteredFlows: fwdFiltered,
            finalFlow: fwdFiltered[3],
            commandBuffer: commandBuffer,
            coarsePipeline: estimateCoarsePipeline,
            refinePipeline: refineFlowPipeline,
            medianPipeline: medianFilterPipeline,
            bilateralPipeline: bilateralSmoothPipeline
        )

        // 3. Backward flow (curr -> prev): prev(uv + B(uv)) ~= curr(uv)
        encodeFlowEstimation(
            refFeaturePyramid: currFeaturePyramid,
            tgtFeaturePyramid: prevFeaturePyramid,
            guideLumaL3: currPyramid[3],
            scratchFlows: bwdScratch,
            filteredFlows: bwdFiltered,
            finalFlow: bwdFiltered[3],
            commandBuffer: commandBuffer,
            coarsePipeline: estimateCoarsePipeline,
            refinePipeline: refineFlowPipeline,
            medianPipeline: medianFilterPipeline,
            bilateralPipeline: bilateralSmoothPipeline
        )

        // 4. Scene-cut, flash/strobe & FB-consistency SAD statistics over raw smoothed flows (before local zeroing)
        if let statsEnc = commandBuffer.makeComputeCommandEncoder() {
            let l0W = prevPyramid[0].width
            let l0H = prevPyramid[0].height
            var statsU = PyramidStatsUniforms(width: UInt32(l0W), height: UInt32(l0H))
            statsEnc.setComputePipelineState(sceneCutStatsPipeline)
            statsEnc.setTexture(prevPyramid[0], index: 0)
            statsEnc.setTexture(currPyramid[0], index: 1)
            statsEnc.setTexture(fwdFiltered[3], index: 2)
            statsEnc.setTexture(bwdFiltered[3], index: 3)
            statsEnc.setBuffer(statsBuffer, offset: 0, index: 0)
            statsEnc.setBytes(&statsU, length: MemoryLayout<PyramidStatsUniforms>.size, index: 1)
            let tgCount = min(256, max(1, sceneCutStatsPipeline.maxTotalThreadsPerThreadgroup))
            let pow2 = tgCount >= 256 ? 256 : (tgCount >= 128 ? 128 : 64)
            statsEnc.dispatchThreadgroups(
                MTLSize(width: 1, height: 1, depth: 1),
                threadsPerThreadgroup: MTLSize(width: pow2, height: 1, depth: 1)
            )
            statsEnc.endEncoding()
        }

        // 5. Local reliability guardrail over 256x144 flow field: zero out localized flashes & broken edge vectors
        if let sanEnc = commandBuffer.makeComputeCommandEncoder() {
            var sanU = PyramidStatsUniforms(width: UInt32(targetDims.width), height: UInt32(targetDims.height))
            sanEnc.setComputePipelineState(sanitizeLocalFlowPipeline)
            sanEnc.setTexture(prevPyramid[3], index: 0)
            sanEnc.setTexture(currPyramid[3], index: 1)
            sanEnc.setTexture(fwdFiltered[3], index: 2)
            sanEnc.setTexture(bwdFiltered[3], index: 3)
            sanEnc.setTexture(outPair.fwd, index: 4)
            sanEnc.setTexture(outPair.bwd, index: 5)
            sanEnc.setBytes(&sanU, length: MemoryLayout<PyramidStatsUniforms>.size, index: 0)
            dispatch2D(encoder: sanEnc, pipeline: sanitizeLocalFlowPipeline, width: targetDims.width, height: targetDims.height)
            sanEnc.endEncoding()
        }

        if ringCursor % 4 == 0 {
            CVMetalTextureCacheFlush(textureCache, 0)
        }

        return (commandBuffer, statsBuffer, outPair.fwd, outPair.bwd, targetDims.width, targetDims.height, startHost)
    }

    private func encodeLumaAndFeaturePyramid(
        srcY: MTLTexture,
        srcW: Int,
        srcH: Int,
        isVideoRange: UInt32,
        lumaPyramid: [MTLTexture],
        featurePyramid: [MTLTexture],
        commandBuffer: MTLCommandBuffer,
        buildPipeline: MTLComputePipelineState,
        downsamplePipeline: MTLComputePipelineState,
        featurePipeline: MTLComputePipelineState
    ) {
        if let enc = commandBuffer.makeComputeCommandEncoder() {
            let fine = lumaPyramid[3]
            var u = PyramidBuildUniforms(
                srcWidth: UInt32(srcW),
                srcHeight: UInt32(srcH),
                dstWidth: UInt32(fine.width),
                dstHeight: UInt32(fine.height),
                isVideoRange: isVideoRange
            )
            enc.setComputePipelineState(buildPipeline)
            enc.setTexture(srcY, index: 0)
            enc.setTexture(fine, index: 1)
            enc.setBytes(&u, length: MemoryLayout<PyramidBuildUniforms>.size, index: 0)
            dispatch2D(encoder: enc, pipeline: buildPipeline, width: fine.width, height: fine.height)
            enc.endEncoding()
        }

        for level in stride(from: 2, through: 0, by: -1) {
            let higher = lumaPyramid[level + 1]
            let lower = lumaPyramid[level]
            if let enc = commandBuffer.makeComputeCommandEncoder() {
                var u = PyramidBuildUniforms(
                    srcWidth: UInt32(higher.width),
                    srcHeight: UInt32(higher.height),
                    dstWidth: UInt32(lower.width),
                    dstHeight: UInt32(lower.height),
                    isVideoRange: isVideoRange
                )
                enc.setComputePipelineState(downsamplePipeline)
                enc.setTexture(higher, index: 0)
                enc.setTexture(lower, index: 1)
                enc.setBytes(&u, length: MemoryLayout<PyramidBuildUniforms>.size, index: 0)
                dispatch2D(encoder: enc, pipeline: downsamplePipeline, width: lower.width, height: lower.height)
                enc.endEncoding()
            }
        }

        for level in 0...3 {
            let lumaTex = lumaPyramid[level]
            let featTex = featurePyramid[level]
            if let enc = commandBuffer.makeComputeCommandEncoder() {
                var u = PyramidStatsUniforms(width: UInt32(featTex.width), height: UInt32(featTex.height))
                enc.setComputePipelineState(featurePipeline)
                enc.setTexture(lumaTex, index: 0)
                enc.setTexture(featTex, index: 1)
                enc.setBytes(&u, length: MemoryLayout<PyramidStatsUniforms>.size, index: 0)
                dispatch2D(encoder: enc, pipeline: featurePipeline, width: featTex.width, height: featTex.height)
                enc.endEncoding()
            }
        }
    }

    private func encodeFlowEstimation(
        refFeaturePyramid: [MTLTexture],
        tgtFeaturePyramid: [MTLTexture],
        guideLumaL3: MTLTexture,
        scratchFlows: [MTLTexture],
        filteredFlows: [MTLTexture],
        finalFlow: MTLTexture,
        commandBuffer: MTLCommandBuffer,
        coarsePipeline: MTLComputePipelineState,
        refinePipeline: MTLComputePipelineState,
        medianPipeline: MTLComputePipelineState,
        bilateralPipeline: MTLComputePipelineState
    ) {
        let l0Ref = refFeaturePyramid[0]
        let l0Tgt = tgtFeaturePyramid[0]
        let l0Out = scratchFlows[0]
        if let enc = commandBuffer.makeComputeCommandEncoder() {
            var u = PyramidMatchUniforms(
                width: UInt32(l0Out.width),
                height: UInt32(l0Out.height),
                coarseWidth: UInt32(l0Out.width),
                coarseHeight: UInt32(l0Out.height),
                searchRadius: 4,
                levelIndex: 0,
                outputNormalizedUV: 0,
                patchStep: 1.0
            )
            enc.setComputePipelineState(coarsePipeline)
            enc.setTexture(l0Ref, index: 0)
            enc.setTexture(l0Tgt, index: 1)
            enc.setTexture(l0Out, index: 2)
            enc.setBytes(&u, length: MemoryLayout<PyramidMatchUniforms>.size, index: 0)
            dispatch2D(encoder: enc, pipeline: coarsePipeline, width: l0Out.width, height: l0Out.height)
            enc.endEncoding()
        }

        if let enc = commandBuffer.makeComputeCommandEncoder() {
            let l0Filt = filteredFlows[0]
            var u = PyramidStatsUniforms(width: UInt32(l0Filt.width), height: UInt32(l0Filt.height))
            enc.setComputePipelineState(medianPipeline)
            enc.setTexture(l0Out, index: 0)
            enc.setTexture(l0Filt, index: 1)
            enc.setBytes(&u, length: MemoryLayout<PyramidStatsUniforms>.size, index: 0)
            dispatch2D(encoder: enc, pipeline: medianPipeline, width: l0Filt.width, height: l0Filt.height)
            enc.endEncoding()
        }

        for level in 1...3 {
            let refL = refFeaturePyramid[level]
            let tgtL = tgtFeaturePyramid[level]
            let coarseF = filteredFlows[level - 1]
            let dstF = scratchFlows[level]
            let radius: Int32 = (level == 3) ? 1 : 2
            if let enc = commandBuffer.makeComputeCommandEncoder() {
                var u = PyramidMatchUniforms(
                    width: UInt32(dstF.width),
                    height: UInt32(dstF.height),
                    coarseWidth: UInt32(coarseF.width),
                    coarseHeight: UInt32(coarseF.height),
                    searchRadius: radius,
                    levelIndex: UInt32(level),
                    outputNormalizedUV: (level == 3) ? 1 : 0,
                    patchStep: 1.0
                )
                enc.setComputePipelineState(refinePipeline)
                enc.setTexture(refL, index: 0)
                enc.setTexture(tgtL, index: 1)
                enc.setTexture(coarseF, index: 2)
                enc.setTexture(dstF, index: 3)
                enc.setBytes(&u, length: MemoryLayout<PyramidMatchUniforms>.size, index: 0)
                dispatch2D(encoder: enc, pipeline: refinePipeline, width: dstF.width, height: dstF.height)
                enc.endEncoding()
            }

            if level < 3, let enc = commandBuffer.makeComputeCommandEncoder() {
                let filtOut = filteredFlows[level]
                var u = PyramidStatsUniforms(width: UInt32(filtOut.width), height: UInt32(filtOut.height))
                enc.setComputePipelineState(medianPipeline)
                enc.setTexture(dstF, index: 0)
                enc.setTexture(filtOut, index: 1)
                enc.setBytes(&u, length: MemoryLayout<PyramidStatsUniforms>.size, index: 0)
                dispatch2D(encoder: enc, pipeline: medianPipeline, width: filtOut.width, height: filtOut.height)
                enc.endEncoding()
            }
        }

        if let enc = commandBuffer.makeComputeCommandEncoder() {
            var u = PyramidStatsUniforms(width: UInt32(finalFlow.width), height: UInt32(finalFlow.height))
            enc.setComputePipelineState(bilateralPipeline)
            enc.setTexture(scratchFlows[3], index: 0)
            enc.setTexture(guideLumaL3, index: 1)
            enc.setTexture(finalFlow, index: 2)
            enc.setBytes(&u, length: MemoryLayout<PyramidStatsUniforms>.size, index: 0)
            dispatch2D(encoder: enc, pipeline: bilateralPipeline, width: finalFlow.width, height: finalFlow.height)
            enc.endEncoding()
        }
    }

    private func ensureResourcesLocked(device: MTLDevice, flowW: Int, flowH: Int) -> Bool {
        if allocatedFlowW == flowW,
           allocatedFlowH == flowH,
           prevPyramid.count == 4,
           currPyramid.count == 4,
           prevFeaturePyramid.count == 4,
           currFeaturePyramid.count == 4,
           fwdScratch.count == 4,
           bwdScratch.count == 4,
           fwdFiltered.count == 4,
           bwdFiltered.count == 4,
           flowRing.count == Self.ringCapacity {
            return true
        }

        prevPyramid.removeAll(keepingCapacity: true)
        currPyramid.removeAll(keepingCapacity: true)
        prevFeaturePyramid.removeAll(keepingCapacity: true)
        currFeaturePyramid.removeAll(keepingCapacity: true)
        fwdScratch.removeAll(keepingCapacity: true)
        bwdScratch.removeAll(keepingCapacity: true)
        fwdFiltered.removeAll(keepingCapacity: true)
        bwdFiltered.removeAll(keepingCapacity: true)
        flowRing.removeAll(keepingCapacity: true)

        func makeTex(format: MTLPixelFormat, w: Int, h: Int, shared: Bool) -> MTLTexture? {
            let desc = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: format,
                width: max(4, w),
                height: max(4, h),
                mipmapped: false
            )
            desc.usage = [.shaderRead, .shaderWrite]
            desc.storageMode = shared ? .shared : .private
            return device.makeTexture(descriptor: desc)
        }

        let dims: [(Int, Int)] = [
            (max(4, flowW / 8), max(4, flowH / 8)),
            (max(8, flowW / 4), max(8, flowH / 4)),
            (max(16, flowW / 2), max(16, flowH / 2)),
            (flowW, flowH)
        ]

        for (_, (w, h)) in dims.enumerated() {
            guard let pL = makeTex(format: .r16Float, w: w, h: h, shared: false),
                  let cL = makeTex(format: .r16Float, w: w, h: h, shared: false),
                  let pF = makeTex(format: .rgba16Float, w: w, h: h, shared: false),
                  let cF = makeTex(format: .rgba16Float, w: w, h: h, shared: false),
                  let fS = makeTex(format: .rg16Float, w: w, h: h, shared: false),
                  let bS = makeTex(format: .rg16Float, w: w, h: h, shared: false),
                  let fF = makeTex(format: .rg16Float, w: w, h: h, shared: false),
                  let bF = makeTex(format: .rg16Float, w: w, h: h, shared: false) else {
                allocatedFlowW = 0
                allocatedFlowH = 0
                return false
            }
            prevPyramid.append(pL)
            currPyramid.append(cL)
            prevFeaturePyramid.append(pF)
            currFeaturePyramid.append(cF)
            fwdScratch.append(fS)
            bwdScratch.append(bS)
            fwdFiltered.append(fF)
            bwdFiltered.append(bF)
        }

        for _ in 0..<Self.ringCapacity {
            guard let fwd = makeTex(format: .rg16Float, w: flowW, h: flowH, shared: true),
                  let bwd = makeTex(format: .rg16Float, w: flowW, h: flowH, shared: true) else {
                allocatedFlowW = 0
                allocatedFlowH = 0
                return false
            }
            flowRing.append((fwd: fwd, bwd: bwd))
        }

        allocatedFlowW = flowW
        allocatedFlowH = flowH
        ringCursor = 0
        return true
    }

    private func makeLumaTexture(from pixelBuffer: CVPixelBuffer, cache: CVMetalTextureCache) -> MTLTexture? {
        let planeCount = CVPixelBufferGetPlaneCount(pixelBuffer)
        let w = planeCount > 0 ? CVPixelBufferGetWidthOfPlane(pixelBuffer, 0) : CVPixelBufferGetWidth(pixelBuffer)
        let h = planeCount > 0 ? CVPixelBufferGetHeightOfPlane(pixelBuffer, 0) : CVPixelBufferGetHeight(pixelBuffer)
        let fmt = CVPixelBufferGetPixelFormatType(pixelBuffer)
        let is10Bit = (fmt == kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
            || fmt == kCVPixelFormatType_420YpCbCr10BiPlanarFullRange)
        let lumaFormat: MTLPixelFormat = is10Bit ? .r16Unorm : .r8Unorm
        var cvTex: CVMetalTexture?
        let status = CVMetalTextureCacheCreateTextureFromImage(
            kCFAllocatorDefault,
            cache,
            pixelBuffer,
            nil,
            lumaFormat,
            w,
            h,
            0,
            &cvTex
        )
        guard status == kCVReturnSuccess, let cvTex else {
            return nil
        }
        return CVMetalTextureGetTexture(cvTex)
    }

    private func dispatch2D(
        encoder: MTLComputeCommandEncoder,
        pipeline: MTLComputePipelineState,
        width: Int,
        height: Int
    ) {
        let tw = max(1, min(16, pipeline.threadExecutionWidth))
        let th = max(1, min(16, pipeline.maxTotalThreadsPerThreadgroup / tw))
        let tgSize = MTLSize(width: tw, height: th, depth: 1)
        let gridSize = MTLSize(
            width: (width + tw - 1) / tw,
            height: (height + th - 1) / th,
            depth: 1
        )
        encoder.dispatchThreadgroups(gridSize, threadsPerThreadgroup: tgSize)
    }
}
