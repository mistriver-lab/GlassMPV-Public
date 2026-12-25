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

    static func configureTransferSession(_ session: VTPixelTransferSession?, scalingMode: CFString) {
        guard let session else { return }
        VTSessionSetProperty(session, key: kVTPixelTransferPropertyKey_ScalingMode, value: scalingMode)
        VTSessionSetProperty(session, key: kVTPixelTransferPropertyKey_DownsamplingMode, value: kVTDownsamplingMode_Average)
    }

    static func configureDownsampleTransferSession(_ session: VTPixelTransferSession?) {
        configureTransferSession(session, scalingMode: kVTScalingMode_Normal)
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
        let lbTag = targetCandidate.isLetterboxPadded
            ? ":lb\(targetCandidate.letterboxActiveWidth ?? 0)x\(targetCandidate.letterboxActiveHeight ?? 0)"
            : ""
        let sessionSig = "\(targetCandidate.width)x\(targetCandidate.height)\(lbTag):exp\(exponent):\(targetCandidate.spatial2x ? "s2x" : "s1x"):\(prefer10Bit ? "10b" : "8b")"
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

            let poolAttrs: [String: Any] = [
                kCVPixelBufferPoolMinimumBufferCountKey as String: 6,
                kCVPixelBufferPoolMaximumBufferAgeKey as String: 3.0
            ]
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
            Self.configureTransferSession(
                xfer,
                scalingMode: candidate.isLetterboxPadded ? kVTScalingMode_Letterbox : kVTScalingMode_Normal
            )

            var spatialOrigPool: CVPixelBufferPool?
            var spatialOrigXfer: VTPixelTransferSession?
            if candidate.spatial2x {
                let sPoolAttrs: [String: Any] = [
                    kCVPixelBufferPoolMinimumBufferCountKey as String: 4,
                    kCVPixelBufferPoolMaximumBufferAgeKey as String: 3.0
                ]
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

            var lbCropPool: CVPixelBufferPool?
            var lbCropXfer: VTPixelTransferSession?
            var lbOrigPool: CVPixelBufferPool?
            var lbOrigXfer: VTPixelTransferSession?
            if candidate.isLetterboxPadded,
               let activeW = candidate.letterboxActiveWidth,
               let activeH = candidate.letterboxActiveHeight {
                let lbBufAttrs: [String: Any] = [
                    kCVPixelBufferWidthKey as String: activeW,
                    kCVPixelBufferHeightKey as String: activeH,
                    kCVPixelBufferPixelFormatTypeKey as String: NSNumber(value: chosenDstFormat),
                    kCVPixelBufferIOSurfacePropertiesKey as String: [:],
                    kCVPixelBufferMetalCompatibilityKey as String: true
                ]
                let cropPoolAttrs: [String: Any] = [
                    kCVPixelBufferPoolMinimumBufferCountKey as String: 6,
                    kCVPixelBufferPoolMaximumBufferAgeKey as String: 3.0
                ]
                let origPoolAttrs: [String: Any] = [
                    kCVPixelBufferPoolMinimumBufferCountKey as String: 4,
                    kCVPixelBufferPoolMaximumBufferAgeKey as String: 3.0
                ]
                _ = CVPixelBufferPoolCreate(kCFAllocatorDefault, cropPoolAttrs as CFDictionary, lbBufAttrs as CFDictionary, &lbCropPool)
                VTPixelTransferSessionCreate(allocator: kCFAllocatorDefault, pixelTransferSessionOut: &lbCropXfer)
                Self.configureTransferSession(lbCropXfer, scalingMode: kVTScalingMode_CropSourceToCleanAperture)
                _ = CVPixelBufferPoolCreate(kCFAllocatorDefault, origPoolAttrs as CFDictionary, lbBufAttrs as CFDictionary, &lbOrigPool)
                VTPixelTransferSessionCreate(allocator: kCFAllocatorDefault, pixelTransferSessionOut: &lbOrigXfer)
                Self.configureDownsampleTransferSession(lbOrigXfer)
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
            self.letterboxCropPool = lbCropPool
            self.letterboxCropTransferSession = lbCropXfer
            self.letterboxOrigPool = lbOrigPool
            self.letterboxOrigTransferSession = lbOrigXfer
            let activeLBTag = candidate.isLetterboxPadded
                ? ":lb\(candidate.letterboxActiveWidth ?? 0)x\(candidate.letterboxActiveHeight ?? 0)"
                : ""
            self.activeSignature = "\(candidate.width)x\(candidate.height)\(activeLBTag):exp\(exponent):\(candidate.spatial2x ? "s2x" : "s1x"):\(prefer10Bit ? "10b" : "8b")"
            self.warmupPairsRemaining = 8
            self.budgetGuard.reset()
            self.totalInterpolationMs = 0
            self.batchCount = 0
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
            CVBufferRemoveAttachment(outBuf, kCVImageBufferCleanApertureKey)
            let xferStatus = VTPixelTransferSessionTransferImage(job.session, from: job.source, to: outBuf)
            guard xferStatus == noErr else { return nil }
            CVBufferPropagateAttachments(job.source, outBuf)
            CVBufferRemoveAttachment(outBuf, kCVImageBufferCleanApertureKey)
            return RemoteSendablePixelBuffer(buffer: outBuf)
        }
    }

    func cropLetterboxBuffer(
        _ letterboxBuffer: CVPixelBuffer,
        referenceColorSource: CVPixelBuffer,
        activeWidth: Int,
        activeHeight: Int
    ) -> CVPixelBuffer? {
        guard let pool = letterboxCropPool,
              let xfer = letterboxCropTransferSession else {
            return nil
        }
        return autoreleasepool {
            var outOpt: CVPixelBuffer?
            let status = CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &outOpt)
            guard status == kCVReturnSuccess, let outBuf = outOpt else { return nil }
            CVBufferPropagateAttachments(referenceColorSource, letterboxBuffer)
            let cleanAperture: [String: Any] = [
                kCVImageBufferCleanApertureWidthKey as String: activeWidth,
                kCVImageBufferCleanApertureHeightKey as String: activeHeight,
                kCVImageBufferCleanApertureHorizontalOffsetKey as String: 0,
                kCVImageBufferCleanApertureVerticalOffsetKey as String: 0
            ]
            CVBufferSetAttachment(letterboxBuffer, kCVImageBufferCleanApertureKey, cleanAperture as CFDictionary, .shouldPropagate)
            defer { CVBufferRemoveAttachment(letterboxBuffer, kCVImageBufferCleanApertureKey) }
            CVBufferPropagateAttachments(referenceColorSource, outBuf)
            CVBufferRemoveAttachment(outBuf, kCVImageBufferCleanApertureKey)
            let xferStatus = VTPixelTransferSessionTransferImage(xfer, from: letterboxBuffer, to: outBuf)
            guard xferStatus == noErr else { return nil }
            CVBufferPropagateAttachments(referenceColorSource, outBuf)
            CVBufferRemoveAttachment(outBuf, kCVImageBufferCleanApertureKey)
            return outBuf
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
            // 缩放前先写入色彩附件并剥离源帧 4K CleanAperture，避免误判 SDR 或干扰 Letterbox
            CVBufferPropagateAttachments(buffer, outBuf)
            CVBufferRemoveAttachment(outBuf, kCVImageBufferCleanApertureKey)
            let xferStatus = VTPixelTransferSessionTransferImage(xfer, from: buffer, to: outBuf)
            guard xferStatus == noErr else { return nil }
            CVBufferPropagateAttachments(buffer, outBuf)
            CVBufferRemoveAttachment(outBuf, kCVImageBufferCleanApertureKey)
            return outBuf
        }
    }

    func cropVTSRLetterboxBuffer(
        _ vtsrBuffer: CVPixelBuffer,
        referenceColorSource: CVPixelBuffer
    ) -> CVPixelBuffer? {
        guard vtsrLetterboxActiveWidth > 0,
              vtsrLetterboxActiveHeight > 0,
              let pool = vtsrLetterboxCropPool,
              let xfer = vtsrLetterboxCropTransferSession else {
            return nil
        }
        return autoreleasepool {
            var outOpt: CVPixelBuffer?
            let status = CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &outOpt)
            guard status == kCVReturnSuccess, let outBuf = outOpt else { return nil }
            CVBufferPropagateAttachments(referenceColorSource, vtsrBuffer)
            let cleanAperture: [String: Any] = [
                kCVImageBufferCleanApertureWidthKey as String: vtsrLetterboxActiveWidth,
                kCVImageBufferCleanApertureHeightKey as String: vtsrLetterboxActiveHeight,
                kCVImageBufferCleanApertureHorizontalOffsetKey as String: 0,
                kCVImageBufferCleanApertureVerticalOffsetKey as String: 0
            ]
            CVBufferSetAttachment(vtsrBuffer, kCVImageBufferCleanApertureKey, cleanAperture as CFDictionary, .shouldPropagate)
            defer { CVBufferRemoveAttachment(vtsrBuffer, kCVImageBufferCleanApertureKey) }
            CVBufferPropagateAttachments(referenceColorSource, outBuf)
            CVBufferRemoveAttachment(outBuf, kCVImageBufferCleanApertureKey)
            let xferStatus = VTPixelTransferSessionTransferImage(xfer, from: vtsrBuffer, to: outBuf)
            guard xferStatus == noErr else { return nil }
            CVBufferPropagateAttachments(referenceColorSource, outBuf)
            CVBufferRemoveAttachment(outBuf, kCVImageBufferCleanApertureKey)
            return outBuf
        }
    }

    func ensureVTSRSession(
        inWidth: Int,
        inHeight: Int,
        activeWidth: Int? = nil,
        activeHeight: Int? = nil,
        maxOutWidth: Int = 1920,
        maxOutHeight: Int = 1080,
        preferredScale: Float = 1.5,
        sourcePixelFormat: OSType
    ) -> Bool {
        guard !vtsrDisabledForSession,
              VTLowLatencySuperResolutionScalerConfiguration.isSupported else {
            return false
        }
        let lbKey = (activeWidth != nil && activeHeight != nil) ? ":lb\(activeWidth!)x\(activeHeight!)" : ""
        let sig = "\(inWidth)x\(inHeight)\(lbKey):max\(maxOutWidth)x\(maxOutHeight):\(sourcePixelFormat)"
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
            return $0 > 1.05 && ow <= maxOutWidth && oh <= maxOutHeight
        }
        let chosenScaleOpt = validScales.first(where: { abs($0 - preferredScale) < 0.05 })
            ?? validScales.max()
        guard let chosenScale = chosenScaleOpt else {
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

        let hasLetterboxCrop: Bool
        let finalOutW: Int
        let finalOutH: Int
        if let aw = activeWidth, let ah = activeHeight, aw > 0, ah > 0, (aw < inWidth || ah < inHeight) {
            let rawAW = Int((Double(aw) * Double(chosenScale)).rounded())
            let rawAH = Int((Double(ah) * Double(chosenScale)).rounded())
            finalOutW = min(outW, max(64, rawAW - (rawAW % 2)))
            finalOutH = min(outH, max(64, rawAH - (rawAH % 2)))
            hasLetterboxCrop = (finalOutW < outW || finalOutH < outH)
        } else {
            finalOutW = outW
            finalOutH = outH
            hasLetterboxCrop = false
        }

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
        let poolAttrs: [String: Any] = [
            kCVPixelBufferPoolMinimumBufferCountKey as String: 8,
            kCVPixelBufferPoolMaximumBufferAgeKey as String: 3.0
        ]
        guard CVPixelBufferPoolCreate(kCFAllocatorDefault, poolAttrs as CFDictionary, dstAttrs as CFDictionary, &srPool) == kCVReturnSuccess,
              let srPool else {
            proc.endSession()
            vtsrDisabledForSession = true
            return false
        }

        var srLbCropPool: CVPixelBufferPool?
        var srLbCropXfer: VTPixelTransferSession?
        if hasLetterboxCrop {
            let cropAttrs: [String: Any] = [
                kCVPixelBufferWidthKey as String: finalOutW,
                kCVPixelBufferHeightKey as String: finalOutH,
                kCVPixelBufferPixelFormatTypeKey as String: NSNumber(value: chosenDstFormat),
                kCVPixelBufferIOSurfacePropertiesKey as String: [:],
                kCVPixelBufferMetalCompatibilityKey as String: true
            ]
            let cropPoolAttrs: [String: Any] = [
                kCVPixelBufferPoolMinimumBufferCountKey as String: 6,
                kCVPixelBufferPoolMaximumBufferAgeKey as String: 3.0
            ]
            _ = CVPixelBufferPoolCreate(kCFAllocatorDefault, cropPoolAttrs as CFDictionary, cropAttrs as CFDictionary, &srLbCropPool)
            VTPixelTransferSessionCreate(allocator: kCFAllocatorDefault, pixelTransferSessionOut: &srLbCropXfer)
            Self.configureTransferSession(srLbCropXfer, scalingMode: kVTScalingMode_CropSourceToCleanAperture)
        }

        var origPool: CVPixelBufferPool?
        let origPoolAttrs: [String: Any] = [
            kCVPixelBufferPoolMinimumBufferCountKey as String: 4,
            kCVPixelBufferPoolMaximumBufferAgeKey as String: 3.0
        ]
        let origBufAttrs: [String: Any] = [
            kCVPixelBufferWidthKey as String: finalOutW,
            kCVPixelBufferHeightKey as String: finalOutH,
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
        self.vtsrOutWidth = finalOutW
        self.vtsrOutHeight = finalOutH
        self.vtsrLetterboxCropPool = srLbCropPool
        self.vtsrLetterboxCropTransferSession = srLbCropXfer
        self.vtsrLetterboxActiveWidth = hasLetterboxCrop ? finalOutW : 0
        self.vtsrLetterboxActiveHeight = hasLetterboxCrop ? finalOutH : 0
        self.vtsrActiveScale = chosenScale
        self.vtsrWarmupPairsRemaining = 6
        self.vtsrSignature = sig
        self.orig1080Pool = origPool
        self.orig1080TransferSession = origXfer
        self.vtsrOverloadStreak = 0
        let lbLog = hasLetterboxCrop ? " [LB裁切 \(outW)×\(outH)->\(finalOutW)×\(finalOutH)]" : ""
        onLog?("[remote][ane] 已激活苹果原生 AI 超分 VTSR: \(inWidth)×\(inHeight) -> \(finalOutW)×\(finalOutH) (\(String(format: "%.2g", Double(chosenScale)))x)\(lbLog)")
        return true
    }

    func teardownVTSRSession() {
        vtsrProcessor?.endSession()
        vtsrProcessor = nil
        Self.flushAndClearPool(&vtsrDestPool)
        vtsrSignature = ""
        vtsrOutWidth = 0
        vtsrOutHeight = 0
        vtsrActiveScale = 1.0
        vtsrWarmupPairsRemaining = 0
        vtsrLetterboxActiveWidth = 0
        vtsrLetterboxActiveHeight = 0
        Self.flushAndClearPool(&vtsrLetterboxCropPool)
        if let xfer = vtsrLetterboxCropTransferSession {
            VTPixelTransferSessionInvalidate(xfer)
            vtsrLetterboxCropTransferSession = nil
        }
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
        Self.flushAndClearPool(&letterboxCropPool)
        if let xfer = letterboxCropTransferSession {
            VTPixelTransferSessionInvalidate(xfer)
            letterboxCropTransferSession = nil
        }
        Self.flushAndClearPool(&letterboxOrigPool)
        if let xfer = letterboxOrigTransferSession {
            VTPixelTransferSessionInvalidate(xfer)
            letterboxOrigTransferSession = nil
        }
        activeSignature = ""
    }
}
#endif
