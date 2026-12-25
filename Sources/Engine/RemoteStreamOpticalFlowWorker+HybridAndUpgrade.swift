import CoreMedia
import CoreVideo
import Foundation
import VideoToolbox

extension RemoteStreamOpticalFlowWorker {
    func handleKeepAndMaybeUpgradeResolution(
        elapsedMs: Double,
        sourceIntervalMs: Double,
        thermalNow: ProcessInfo.ThermalState
    ) {
#if !targetEnvironment(simulator)
        if candidateIndex > 0 && elapsedMs < sourceIntervalMs * 0.52 {
            abundantUpgradeStreak += 1
        } else {
            abundantUpgradeStreak = 0
        }
        if RemoteOpticalFlowBudgetPlanner.shouldAttemptResolutionUpgrade(
            candidateIndex: candidateIndex,
            processMs: elapsedMs,
            sourceIntervalMs: sourceIntervalMs,
            thermalState: thermalNow,
            abundantStreak: abundantUpgradeStreak,
            upgradesPerformed: resolutionUpgradesPerformed
        ) {
            var targetIdx = candidateIndex - 1
            while targetIdx >= 0 && (
                Self.isInitFailedCandidateSize("\(candidates[targetIdx].width)x\(candidates[targetIdx].height)")
                    || overBudgetCandidateIndices.contains(targetIdx)
            ) {
                targetIdx -= 1
            }
            if targetIdx >= 0 {
                let prevLabel = activeCandidate?.displayLabel ?? "\(candidateIndex)"
                candidateIndex = targetIdx
                resolutionUpgradesPerformed += 1
                abundantUpgradeStreak = 0
                teardownSession()
                clearPendingInputsForTransition()
                warmupPairsRemaining = 8
                budgetGuard.reset()
                totalInterpolationMs = 0
                batchCount = 0
                onLog?("[remote][perf] 算力长期富余 (单对=\(String(format: "%.1f", elapsedMs))ms < 52%预算)，\(prevLabel) 自动升档恢复 -> \(candidates[candidateIndex].displayLabel)")
            } else {
                abundantUpgradeStreak = 0
            }
        }
#endif
    }

#if !targetEnvironment(simulator)
    func ensureHybridFlowWarpSession(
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
