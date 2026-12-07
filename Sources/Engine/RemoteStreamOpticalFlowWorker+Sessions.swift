import CoreMedia
import CoreVideo
import Foundation
import QuartzCore
import VideoToolbox

#if !targetEnvironment(simulator)
private enum RemoteANEInitFailureCache {
    private static let lock = NSLock()
    private nonisolated(unsafe) static var failedSizes: Set<String> = []

    static func contains(_ sizeKey: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return failedSizes.contains(sizeKey)
    }

    static func insert(_ sizeKey: String) {
        lock.lock(); defer { lock.unlock() }
        failedSizes.insert(sizeKey)
    }
}

extension RemoteStreamOpticalFlowWorker {
    static func isTenBitPixelFormat(_ format: OSType) -> Bool {
        format == kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
            || format == kCVPixelFormatType_420YpCbCr10BiPlanarFullRange
    }

    static func isInitFailedCandidateSize(_ sizeKey: String) -> Bool {
        RemoteANEInitFailureCache.contains(sizeKey)
    }

    static func recordInitFailedCandidateSize(_ sizeKey: String) {
        RemoteANEInitFailureCache.insert(sizeKey)
    }

    static func configureDownsampleTransferSession(_ session: VTPixelTransferSession?) {
        guard let session else { return }
        VTSessionSetProperty(session, key: kVTPixelTransferPropertyKey_ScalingMode, value: kVTScalingMode_Normal)
        VTSessionSetProperty(session, key: kVTPixelTransferPropertyKey_DownsamplingMode, value: kVTDownsamplingMode_Average)
    }

    static func extractPixelFormatTypes(from attributes: [String: Any]) -> [OSType] {
        let key = kCVPixelBufferPixelFormatTypeKey as String
        if let list = attributes[key] as? [NSNumber] {
            return list.map(\.uint32Value)
        }
        if let single = attributes[key] as? NSNumber {
            return [single.uint32Value]
        }
        return []
    }

    func ensureSession(
        srcWidth: Int,
        srcHeight: Int,
        targetFPS: OpticalFlowTargetFPS,
        sourceFPS: Double,
        requestedSpatial2x: Bool,
        is10BitSource: Bool = false
    ) -> Bool {
        guard !lowLatencyFailedForSession else {
            return false
        }
        let maxInterp = max(1, targetFPS.maxInterpolatedFramesPerPair(sourceFPS: sourceFPS))
        let exponent = OpticalFlowResolutionPlanner.lowLatencyExponent(forInterpolatedFrames: maxInterp)
        let effectiveSpatial2x = requestedSpatial2x && !spatial2xHardwareUnsupported
        let archivedLowRes = readUseArchivedLowResHighFPS()
        let effectiveQualityCoop = readPreferQualityEnhancementCoop()
            && max(srcWidth, srcHeight) >= 3000
            && RemoteOpticalFlowBudgetPlanner.doesQualityCooperationAffectPlan(
                targetFPS: targetFPS,
                useArchivedLowResHighFPS: archivedLowRes
            )
        let planSig = "\(srcWidth)x\(srcHeight):\(targetFPS.rawValue):\(maxInterp):\(effectiveSpatial2x ? "s2x" : "s1x"):\(effectiveQualityCoop ? "qcoop" : "raw"):\(archivedLowRes ? "lab" : "2xcap"):\(screenMaxLongSide)x\(screenMaxShortSide)"
        if planSig != candidatePlanSignature {
            candidates = RemoteOpticalFlowBudgetPlanner.buildRemoteCandidatePlan(
                sourceWidth: srcWidth,
                sourceHeight: srcHeight,
                targetFPS: targetFPS,
                maxInterpolatedFrames: maxInterp,
                screenMaxLongSide: screenMaxLongSide,
                screenMaxShortSide: screenMaxShortSide,
                requestedSpatial2x: effectiveSpatial2x,
                preferQualityEnhancementCoop: effectiveQualityCoop,
                useArchivedLowResHighFPS: archivedLowRes
            )
            candidatePlanSignature = planSig
            candidateIndex = 0
        }
        guard candidateIndex < candidates.count else {
            return false
        }
        let targetCandidate = candidates[candidateIndex]
        let prefer10Bit = is10BitSource && targetFPS == .x2
        let sessionSig = "\(targetCandidate.width)x\(targetCandidate.height):exp\(exponent):\(targetCandidate.spatial2x ? "s2x" : "s1x"):\(prefer10Bit ? "10b" : "8b")"
        if sessionSig == activeSignature, processor != nil, destPool != nil {
            self.activeCandidate = targetCandidate
            return true
        }
        teardownSession()

        guard VTLowLatencyFrameInterpolationConfiguration.isSupported else {
            return false
        }

        for index in candidateIndex..<candidates.count {
            let candidate = candidates[index]
            let sizeKey = "\(candidate.width)x\(candidate.height)"
            if Self.isInitFailedCandidateSize(sizeKey), index + 1 < candidates.count {
                continue
            }
            let configOpt: VTLowLatencyFrameInterpolationConfiguration?
            if candidate.spatial2x {
                configOpt = VTLowLatencyFrameInterpolationConfiguration(
                    frameWidth: candidate.width,
                    frameHeight: candidate.height,
                    spatialScaleFactor: 2
                )
            } else {
                configOpt = VTLowLatencyFrameInterpolationConfiguration(
                    frameWidth: candidate.width,
                    frameHeight: candidate.height,
                    numberOfInterpolatedFrames: exponent
                )
            }
            guard let config = configOpt else {
                continue
            }
            let proc = VTFrameProcessor()
            do {
                try proc.startSession(configuration: config)
            } catch {
                proc.endSession()
                continue
            }

            let supportedFormats = Self.extractPixelFormatTypes(from: config.sourcePixelBufferAttributes)
            let chosenFormat: OSType = supportedFormats.isEmpty
                ? (prefer10Bit ? kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange)
                : OpticalFlowResolutionPlanner.selectOptimalPixelFormat(from: supportedFormats, prefer10Bit: prefer10Bit)

            let dstSupportedFormats = Self.extractPixelFormatTypes(from: config.destinationPixelBufferAttributes)
            let chosenDstFormat: OSType
            if dstSupportedFormats.isEmpty || dstSupportedFormats.contains(chosenFormat) {
                chosenDstFormat = chosenFormat
            } else {
                chosenDstFormat = OpticalFlowResolutionPlanner.selectOptimalPixelFormat(from: dstSupportedFormats, prefer10Bit: prefer10Bit)
            }

            let poolAttrs: [String: Any] = [kCVPixelBufferPoolMinimumBufferCountKey as String: 6]
            var srcNormAttrs: [String: Any] = [:]
            for (k, v) in config.sourcePixelBufferAttributes {
                srcNormAttrs[k] = v
            }
            srcNormAttrs[kCVPixelBufferWidthKey as String] = candidate.width
            srcNormAttrs[kCVPixelBufferHeightKey as String] = candidate.height
            srcNormAttrs[kCVPixelBufferPixelFormatTypeKey as String] = NSNumber(value: chosenFormat)
            if srcNormAttrs[kCVPixelBufferIOSurfacePropertiesKey as String] == nil {
                srcNormAttrs[kCVPixelBufferIOSurfacePropertiesKey as String] = [:]
            }
            if srcNormAttrs[kCVPixelBufferMetalCompatibilityKey as String] == nil {
                srcNormAttrs[kCVPixelBufferMetalCompatibilityKey as String] = true
            }
            var normPool: CVPixelBufferPool?
            CVPixelBufferPoolCreate(kCFAllocatorDefault, poolAttrs as CFDictionary, srcNormAttrs as CFDictionary, &normPool)

            let dstW = candidate.spatial2x ? candidate.width * 2 : candidate.width
            let dstH = candidate.spatial2x ? candidate.height * 2 : candidate.height
            var dstAttrs: [String: Any] = [:]
            for (k, v) in config.destinationPixelBufferAttributes {
                dstAttrs[k] = v
            }
            dstAttrs[kCVPixelBufferWidthKey as String] = dstW
            dstAttrs[kCVPixelBufferHeightKey as String] = dstH
            dstAttrs[kCVPixelBufferPixelFormatTypeKey as String] = NSNumber(value: chosenDstFormat)
            if dstAttrs[kCVPixelBufferIOSurfacePropertiesKey as String] == nil {
                dstAttrs[kCVPixelBufferIOSurfacePropertiesKey as String] = [:]
            }
            if dstAttrs[kCVPixelBufferMetalCompatibilityKey as String] == nil {
                dstAttrs[kCVPixelBufferMetalCompatibilityKey as String] = true
            }
            var outPool: CVPixelBufferPool?
            let dstStatus = CVPixelBufferPoolCreate(kCFAllocatorDefault, poolAttrs as CFDictionary, dstAttrs as CFDictionary, &outPool)
            guard dstStatus == kCVReturnSuccess, let outPool else {
                proc.endSession()
                continue
            }

            var xfer: VTPixelTransferSession?
            VTPixelTransferSessionCreate(allocator: kCFAllocatorDefault, pixelTransferSessionOut: &xfer)
            Self.configureDownsampleTransferSession(xfer)

            var spatialOrigPool: CVPixelBufferPool?
            var spatialOrigXfer: VTPixelTransferSession?
            if candidate.spatial2x {
                let sPoolAttrs: [String: Any] = [kCVPixelBufferPoolMinimumBufferCountKey as String: 4]
                let sBufAttrs: [String: Any] = [
                    kCVPixelBufferWidthKey as String: dstW,
                    kCVPixelBufferHeightKey as String: dstH,
                    kCVPixelBufferPixelFormatTypeKey as String: NSNumber(value: chosenDstFormat),
                    kCVPixelBufferIOSurfacePropertiesKey as String: [:],
                    kCVPixelBufferMetalCompatibilityKey as String: true
                ]
                _ = CVPixelBufferPoolCreate(kCFAllocatorDefault, sPoolAttrs as CFDictionary, sBufAttrs as CFDictionary, &spatialOrigPool)
                VTPixelTransferSessionCreate(allocator: kCFAllocatorDefault, pixelTransferSessionOut: &spatialOrigXfer)
                Self.configureDownsampleTransferSession(spatialOrigXfer)
            }

            self.processor = proc
            self.configuration = config
            self.candidateIndex = index
            self.activeCandidate = candidate
            self.activePixelFormat = chosenFormat
            self.sourceNormPool = normPool
            self.sourceTransferSession = xfer
            self.destPool = outPool
            self.origSpatial2xPool = spatialOrigPool
            self.origSpatial2xTransferSession = spatialOrigXfer
            self.activeSignature = "\(candidate.width)x\(candidate.height):exp\(exponent):\(candidate.spatial2x ? "s2x" : "s1x"):\(prefer10Bit ? "10b" : "8b")"
            self.warmupPairsRemaining = 8
            onSpatial2xChange?(candidate.spatial2x)
            onLog?("[remote][ane] 已激活苹果 ANE 神经光流会话: \(candidate.displayLabel) (exp=\(exponent), fmt=\(HEVCFormatNormalizer.fourCCString(chosenFormat)))")
            return true
        }
        return false
    }

    func prepareSourceBuffer(
        _ buffer: CVPixelBuffer,
        targetWidth: Int,
        targetHeight: Int,
        targetFormat: OSType
    ) -> CVPixelBuffer? {
        _ = targetWidth
        _ = targetHeight
        _ = targetFormat
        return prepareScaledBuffer(
            buffer,
            pool: sourceNormPool,
            transferSession: sourceTransferSession
        )
    }

    static func flushAndClearPool(_ pool: inout CVPixelBufferPool?) {
        if let existing = pool {
            CVPixelBufferPoolFlush(existing, .excessBuffers)
            pool = nil
        }
    }

    static func performScale(_ job: RemoteScaleJob?) -> RemoteSendablePixelBuffer? {
        guard let job else { return nil }
        return autoreleasepool {
            var outOpt: CVPixelBuffer?
            let status = CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, job.pool, &outOpt)
            guard status == kCVReturnSuccess, let outBuf = outOpt else { return nil }
            CVBufferPropagateAttachments(job.source, outBuf)
            let xferStatus = VTPixelTransferSessionTransferImage(job.session, from: job.source, to: outBuf)
            guard xferStatus == noErr else { return nil }
            CVBufferPropagateAttachments(job.source, outBuf)
            return RemoteSendablePixelBuffer(buffer: outBuf)
        }
    }

    func prepareScaledBuffer(
        _ buffer: CVPixelBuffer,
        pool: CVPixelBufferPool?,
        transferSession: VTPixelTransferSession?
    ) -> CVPixelBuffer? {
        guard RemoteOpticalFlowBudgetPlanner.shouldForceNormalizeSourceBuffer(hasNormPool: pool != nil),
              let pool,
              let xfer = transferSession else {
            return nil
        }
        return autoreleasepool {
            var outOpt: CVPixelBuffer?
            let status = CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &outOpt)
            guard status == kCVReturnSuccess, let outBuf = outOpt else { return nil }
            // 缩放前先写入色彩附件，避免 VTPixelTransferSession 将无附件目标误判为 SDR BT.709 导致二次压暗
            CVBufferPropagateAttachments(buffer, outBuf)
            let xferStatus = VTPixelTransferSessionTransferImage(xfer, from: buffer, to: outBuf)
            guard xferStatus == noErr else { return nil }
            CVBufferPropagateAttachments(buffer, outBuf)
            return outBuf
        }
    }

    func ensureVTSRSession(
        inWidth: Int,
        inHeight: Int,
        sourcePixelFormat: OSType
    ) -> Bool {
        guard !vtsrDisabledForSession,
              VTLowLatencySuperResolutionScalerConfiguration.isSupported else {
            return false
        }
        let sig = "\(inWidth)x\(inHeight):\(sourcePixelFormat)"
        if sig == vtsrSignature, vtsrProcessor != nil, vtsrDestPool != nil {
            return true
        }
        teardownVTSRSession()

        let scales = VTLowLatencySuperResolutionScalerConfiguration.supportedScaleFactors(
            frameWidth: inWidth,
            frameHeight: inHeight
        )
        let validScales = scales.filter {
            let ow = Int((Double(inWidth) * Double($0)).rounded())
            let oh = Int((Double(inHeight) * Double($0)).rounded())
            return $0 > 1.05 && ow <= 1920 && oh <= 1080
        }
        guard let chosenScale = validScales.first(where: { abs($0 - 1.5) < 0.05 }) ?? validScales.max() else {
            vtsrDisabledForSession = true
            return false
        }
        let cfg = VTLowLatencySuperResolutionScalerConfiguration(
            frameWidth: inWidth,
            frameHeight: inHeight,
            scaleFactor: chosenScale
        )
        let srcFmts = Self.extractPixelFormatTypes(from: cfg.sourcePixelBufferAttributes)
        if !srcFmts.isEmpty && !srcFmts.contains(sourcePixelFormat) {
            vtsrDisabledForSession = true
            return false
        }

        let dstFmts = Self.extractPixelFormatTypes(from: cfg.destinationPixelBufferAttributes)
        let chosenDstFormat: OSType
        if dstFmts.isEmpty || dstFmts.contains(sourcePixelFormat) {
            chosenDstFormat = sourcePixelFormat
        } else {
            chosenDstFormat = OpticalFlowResolutionPlanner.selectOptimalPixelFormat(from: dstFmts, prefer10Bit: false)
        }
        guard MetalVideoEnhancer.biPlanarMetalFormats(for: chosenDstFormat) != nil else {
            vtsrDisabledForSession = true
            return false
        }

        let proc = VTFrameProcessor()
        do {
            try proc.startSession(configuration: cfg)
        } catch {
            proc.endSession()
            vtsrDisabledForSession = true
            return false
        }

        let rawOutW = Int((Double(inWidth) * Double(chosenScale)).rounded())
        let rawOutH = Int((Double(inHeight) * Double(chosenScale)).rounded())
        let outW = max(64, rawOutW - (rawOutW % 2))
        let outH = max(64, rawOutH - (rawOutH % 2))

        var dstAttrs: [String: Any] = [:]
        for (k, v) in cfg.destinationPixelBufferAttributes {
            dstAttrs[k] = v
        }
        dstAttrs[kCVPixelBufferWidthKey as String] = outW
        dstAttrs[kCVPixelBufferHeightKey as String] = outH
        dstAttrs[kCVPixelBufferPixelFormatTypeKey as String] = NSNumber(value: chosenDstFormat)
        if dstAttrs[kCVPixelBufferIOSurfacePropertiesKey as String] == nil {
            dstAttrs[kCVPixelBufferIOSurfacePropertiesKey as String] = [:]
        }
        if dstAttrs[kCVPixelBufferMetalCompatibilityKey as String] == nil {
            dstAttrs[kCVPixelBufferMetalCompatibilityKey as String] = true
        }
        var srPool: CVPixelBufferPool?
        let poolAttrs: [String: Any] = [kCVPixelBufferPoolMinimumBufferCountKey as String: 8]
        guard CVPixelBufferPoolCreate(kCFAllocatorDefault, poolAttrs as CFDictionary, dstAttrs as CFDictionary, &srPool) == kCVReturnSuccess,
              let srPool else {
            proc.endSession()
            vtsrDisabledForSession = true
            return false
        }

        var origPool: CVPixelBufferPool?
        let origPoolAttrs: [String: Any] = [kCVPixelBufferPoolMinimumBufferCountKey as String: 4]
        let origBufAttrs: [String: Any] = [
            kCVPixelBufferWidthKey as String: outW,
            kCVPixelBufferHeightKey as String: outH,
            kCVPixelBufferPixelFormatTypeKey as String: NSNumber(value: chosenDstFormat),
            kCVPixelBufferIOSurfacePropertiesKey as String: [:],
            kCVPixelBufferMetalCompatibilityKey as String: true
        ]
        _ = CVPixelBufferPoolCreate(kCFAllocatorDefault, origPoolAttrs as CFDictionary, origBufAttrs as CFDictionary, &origPool)
        var origXfer: VTPixelTransferSession?
        VTPixelTransferSessionCreate(allocator: kCFAllocatorDefault, pixelTransferSessionOut: &origXfer)
        Self.configureDownsampleTransferSession(origXfer)

        self.vtsrProcessor = proc
        self.vtsrDestPool = srPool
        self.vtsrOutWidth = outW
        self.vtsrOutHeight = outH
        self.vtsrSignature = sig
        self.orig1080Pool = origPool
        self.orig1080TransferSession = origXfer
        self.vtsrOverloadStreak = 0
        onLog?("[remote][ane] 已激活苹果原生 AI 超分 VTSR: \(inWidth)×\(inHeight) -> \(outW)×\(outH) (\(String(format: "%.2g", Double(chosenScale)))x)")
        return true
    }

    func teardownVTSRSession() {
        vtsrProcessor?.endSession()
        vtsrProcessor = nil
        Self.flushAndClearPool(&vtsrDestPool)
        vtsrSignature = ""
        vtsrOutWidth = 0
        vtsrOutHeight = 0
        Self.flushAndClearPool(&orig1080Pool)
        if let xfer = orig1080TransferSession {
            VTPixelTransferSessionInvalidate(xfer)
            orig1080TransferSession = nil
        }
    }

    func teardownSession() {
        teardownVTSRSession()
        processor?.endSession()
        processor = nil
        configuration = nil
        flowConfiguration = nil
        isHybridFlowWarpActive = false
        activeFlowWidth = 0
        activeFlowHeight = 0
        Self.flushAndClearPool(&flowDestPool)
        flowWarpNeedsRandomSubmission = true
        activeCandidate = nil
        Self.flushAndClearPool(&sourceNormPool)
        Self.flushAndClearPool(&destPool)
        if let xfer = sourceTransferSession {
            VTPixelTransferSessionInvalidate(xfer)
            sourceTransferSession = nil
        }
        Self.flushAndClearPool(&origSpatial2xPool)
        if let xfer = origSpatial2xTransferSession {
            VTPixelTransferSessionInvalidate(xfer)
            origSpatial2xTransferSession = nil
        }
        activeSignature = ""
    }
}
#endif

extension RemoteStreamOpticalFlowWorker {
    func setTemporarySpeedBoost(_ active: Bool) {
        lock.lock()
        isTemporarySpeedBoost = active
        warmupPairsRemaining = max(warmupPairsRemaining, 6)
        lock.unlock()
    }

    func readIsTemporarySpeedBoost() -> Bool {
        lock.lock()
        let v = isTemporarySpeedBoost
        lock.unlock()
        return v
    }

    func handleKeepAndMaybeUpgradeResolution(
        elapsedMs: Double,
        sourceIntervalMs: Double,
        thermalNow: ProcessInfo.ThermalState
    ) {
        if candidateIndex > 0 && elapsedMs < sourceIntervalMs * 0.52 && thermalNow == .nominal {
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
            let prevLabel = activeCandidate?.displayLabel ?? "\(candidateIndex)"
            candidateIndex -= 1
            resolutionUpgradesPerformed += 1
            abundantUpgradeStreak = 0
            #if !targetEnvironment(simulator)
            teardownSession()
            #endif
            totalInterpolationMs = 0
            batchCount = 0
            onLog?("[remote][perf] 算力长期富余 (单对=\(String(format: "%.1f", elapsedMs))ms < 52%预算)，\(prevLabel) 自动升档恢复 -> \(candidates[candidateIndex].displayLabel)")
        }
    }
}

extension RemoteOpticalFlowBudgetPlanner {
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
        guard candidateIndex > 0,
              upgradesPerformed < maxUpgradesPerSession,
              thermalState == .nominal,
              processMs.isFinite,
              sourceIntervalMs > 1.0,
              processMs < sourceIntervalMs * 0.52 else {
            return false
        }
        return abundantStreak >= 60
    }
}
