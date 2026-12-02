import AVFoundation
import CoreMedia
import CoreVideo
import Foundation
import QuartzCore
import VideoToolbox

final class VTDecodedFrameCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var frames: [(pts: CMTime, buffer: CVPixelBuffer)] = []
    private var lastStatus: OSStatus = noErr

    func record(status: OSStatus, infoFlags: VTDecodeInfoFlags, imageBuffer: CVImageBuffer?, pts: CMTime) {
        lock.lock()
        if status != noErr {
            lastStatus = status
        } else if !infoFlags.contains(.frameDropped), let buffer = imageBuffer {
            frames.append((pts: pts, buffer: buffer))
        }
        lock.unlock()
    }

    func drain() -> (frames: [(pts: CMTime, buffer: CVPixelBuffer)], lastStatus: OSStatus) {
        lock.lock()
        let outFrames = frames
        let status = lastStatus
        frames.removeAll(keepingCapacity: true)
        lastStatus = noErr
        lock.unlock()
        return (outFrames, status)
    }
}

final class VTDecompressionSessionHolder: @unchecked Sendable {
    private(set) var session: VTDecompressionSession?
    let formatDescription: CMVideoFormatDescription
    let strategy: String
    let isHardwareScaled: Bool
    let collector = VTDecodedFrameCollector()

    init(
        session: VTDecompressionSession,
        formatDescription: CMVideoFormatDescription,
        strategy: String,
        isHardwareScaled: Bool = false
    ) {
        self.session = session
        self.formatDescription = formatDescription
        self.strategy = strategy
        self.isHardwareScaled = isHardwareScaled
    }

    func decode(sampleBuffer: CMSampleBuffer) -> (decodeStatus: OSStatus, drained: (frames: [(pts: CMTime, buffer: CVPixelBuffer)], lastStatus: OSStatus)) {
        guard let session else {
            return (kVTInvalidSessionErr, ([], kVTInvalidSessionErr))
        }
        guard let rewritten = HEVCFormatNormalizer.rewriteSampleBuffer(sampleBuffer, with: formatDescription) else {
            let errStatus: OSStatus = -12902
            return (errStatus, ([], errStatus))
        }
        let localCollector = collector
        let decodeStatus = VTDecompressionSessionDecodeFrame(
            session,
            sampleBuffer: rewritten,
            flags: [],
            infoFlagsOut: nil
        ) { status, infoFlags, imageBuffer, pts, _ in
            localCollector.record(status: status, infoFlags: infoFlags, imageBuffer: imageBuffer, pts: pts)
        }
        let drained = collector.drain()
        return (decodeStatus, drained)
    }

    func waitForAsyncFrames() -> (frames: [(pts: CMTime, buffer: CVPixelBuffer)], lastStatus: OSStatus) {
        if let session {
            VTDecompressionSessionWaitForAsynchronousFrames(session)
        }
        return collector.drain()
    }

    func invalidate() {
        if let session {
            VTDecompressionSessionWaitForAsynchronousFrames(session)
            VTDecompressionSessionInvalidate(session)
            self.session = nil
        }
    }

    deinit {
        invalidate()
    }
}

extension OpticalFlowPlayerController {
    struct SendablePixelBuffer: @unchecked Sendable {
        let buffer: CVPixelBuffer
    }

    func startPassthroughPipeline(
        url: URL,
        sourceFPS: Double,
        startSeconds: Double,
        prefer10Bit: Bool,
        token: UUID
    ) {
        Task.detached(priority: .userInitiated) { [weak self] in
            guard let self else { return }
            await self.runPassthroughTask(
                url: url,
                sourceFPS: sourceFPS,
                startSeconds: startSeconds,
                prefer10Bit: prefer10Bit,
                token: token
            )
        }
    }

    func runPassthroughTask(
        url: URL,
        sourceFPS: Double,
        startSeconds: Double,
        prefer10Bit: Bool,
        token: UUID
    ) async {
        do {
            let asset = AVURLAsset(url: url)
            let tracks = try await asset.loadTracks(withMediaType: .video)
            guard let videoTrack = await Self.selectPrimaryVideoTrack(from: tracks) else {
                Task { @MainActor [weak self] in
                    self?.isLoadingPipeline = false
                    self?.pipelineStatusText = ""
                    self?.errorMessage = "未找到视频轨道。"
                }
                return
            }
            let trackFormatDescriptions = (try? await videoTrack.load(.formatDescriptions)) ?? []
            let fallbackTrackDesc = trackFormatDescriptions.first
            let preferredPixFmt: OSType = prefer10Bit
                ? kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
                : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange

            var didStartAudioClock = false
            var didCachePendingFirstFrame = false

            func emitPassthroughFrame(_ buffer: CVPixelBuffer, ptsSeconds: Double) {
                inspectDecodedBufferColorOnceIfNeeded(buffer, token: token)
                if !didCachePendingFirstFrame {
                    didCachePendingFirstFrame = true
                    cachePendingFirstFrame(buffer, ptsSeconds: ptsSeconds)
                    let previewBox = SendablePixelBuffer(buffer: buffer)
                    Task { @MainActor [weak self] in
                        guard let self,
                              self.isTokenValid(token),
                              self.isPaused,
                              self.rawPresentedFrameCount == 0,
                              let layer = self.displayLayer else { return }
                        self.presentFrame(previewBox.buffer, ptsSeconds: ptsSeconds, on: layer)
                    }
                }
                enqueueDecodedFrame(pts: ptsSeconds, buffer: buffer)
                if !didStartAudioClock && queuedCount() >= readPrebufferFrameTarget() {
                    didStartAudioClock = true
                    Task { @MainActor [weak self] in
                        guard let self, self.isTokenValid(token) else { return }
                        self.isPipelineReadyToPlay = true
                        self.pipelineStatusText = ""
                        self.startActiveClockIfNeeded()
                    }
                }
            }

            var primaryError: Error?
            var openedReader: (reader: AVAssetReader, output: AVAssetReaderTrackOutput, tierLabel: String, pixelFormat: OSType)?
            let forcedPassthrough = isPassthroughForced(for: url)
            if forcedPassthrough {
                logAsync("[pass] 命中片源透传缓存，跳过常规 AVAssetReader 直走压缩透传硬解")
            } else {
                do {
                    openedReader = try openAssetReaderWithFallback(
                        asset: asset,
                        videoTrack: videoTrack,
                        startSeconds: startSeconds,
                        preferredPixelFormat: preferredPixFmt,
                        prefer10Bit: prefer10Bit
                    )
                } catch {
                    primaryError = error
                    markPassthroughRequired(for: url)
                }
            }

            var activeReader: AVAssetReader?
            var decodedAnyPrimaryFrame = false

            if let openedReader {
                let reader = openedReader.reader
                let trackOutput = openedReader.output
                activeReader = reader

                while reader.status == .reading {
                    if !isTokenValid(token) {
                        reader.cancelReading()
                        return
                    }
                    while queuedCount() >= readMaxQueuedFrames() && !hasPendingUserSwitch() {
                        if !isTokenValid(token) {
                            reader.cancelReading()
                            return
                        }
                        try? await Task.sleep(for: .milliseconds(8))
                    }
                    guard let sample = trackOutput.copyNextSampleBuffer(),
                          let currentBuffer = CMSampleBufferGetImageBuffer(sample) else {
                        break
                    }
                    decodedAnyPrimaryFrame = true
                    let pts = CMSampleBufferGetPresentationTimeStamp(sample)
                    if pts.isValid, pts.seconds.isFinite {
                        emitPassthroughFrame(currentBuffer, ptsSeconds: pts.seconds)
                    }
                }

                if !decodedAnyPrimaryFrame && reader.status == .failed && isTokenValid(token) {
                    primaryError = reader.error ?? primaryError
                    markPassthroughRequired(for: url)
                }
            }

            let shouldUsePassthroughFallback = forcedPassthrough
                || (openedReader == nil)
                || (!decodedAnyPrimaryFrame && activeReader?.status == .failed && isTokenValid(token))

            if shouldUsePassthroughFallback {
                if !forcedPassthrough {
                    let reasonText = Self.formatDetailedError(primaryError)
                    logAsync("[pass][warn] 常规 AVAssetReader 失败，切换压缩透传 + VTDecompressionSession 硬解直通: \(reasonText)")
                }

                let passthrough = try openCompressedPassthroughReader(
                    asset: asset,
                    videoTrack: videoTrack,
                    startSeconds: startSeconds
                )
                let passthroughReader = passthrough.reader
                let passthroughOutput = passthrough.output
                activeReader = passthroughReader

                var holder: VTDecompressionSessionHolder?
                defer { holder?.invalidate() }
                var reorderBuffer = OpticalFlowPTSReorderBuffer<CVPixelBuffer>(maxDepth: 6)

                while passthroughReader.status == .reading {
                    if !isTokenValid(token) {
                        passthroughReader.cancelReading()
                        return
                    }
                    while queuedCount() >= readMaxQueuedFrames() && !hasPendingUserSwitch() {
                        if !isTokenValid(token) {
                            passthroughReader.cancelReading()
                            return
                        }
                        try? await Task.sleep(for: .milliseconds(8))
                    }
                    guard let sample = passthroughOutput.copyNextSampleBuffer() else {
                        break
                    }
                    guard CMSampleBufferGetDataBuffer(sample) != nil else {
                        continue
                    }

                    if holder == nil {
                        guard let rawDesc = CMSampleBufferGetFormatDescription(sample) ?? fallbackTrackDesc else {
                            passthroughReader.cancelReading()
                            throw NSError(domain: "GlassMPV.Passthrough.Decompress", code: -202, userInfo: [
                                NSLocalizedDescriptionKey: "压缩透传流缺少视频格式描述，无法建立硬解直通"
                            ])
                        }
                        let leadingData = HEVCFormatNormalizer.copyLeadingData(from: sample)
                        guard let created = createDecompressionSessionWithFallback(
                            rawDesc: rawDesc,
                            fallbackSampleData: leadingData,
                            preferredPixelFormat: preferredPixFmt,
                            prefer10Bit: prefer10Bit
                        ) else {
                            passthroughReader.cancelReading()
                            throw NSError(domain: "GlassMPV.Passthrough.Decompress", code: -203, userInfo: [
                                NSLocalizedDescriptionKey: "VTDecompressionSession 硬解直通创建失败 (\(HEVCFormatNormalizer.describeFormat(rawDesc)))"
                            ])
                        }
                        holder = created
                    }

                    guard let activeHolder = holder else { continue }
                    let decodeResult = activeHolder.decode(sampleBuffer: sample)
                    for frame in decodeResult.drained.frames {
                        guard frame.pts.isValid, frame.pts.seconds.isFinite else { continue }
                        reorderBuffer.insert(pts: frame.pts.seconds, frame: frame.buffer)
                        while let ready = reorderBuffer.popNextIfReady() {
                            if startSeconds > 0.1 && ready.pts < startSeconds - 0.05 {
                                continue
                            }
                            emitPassthroughFrame(ready.frame, ptsSeconds: ready.pts)
                        }
                    }
                }

                if passthroughReader.status != .failed && isTokenValid(token) {
                    if let activeHolder = holder {
                        let tail = activeHolder.waitForAsyncFrames()
                        for frame in tail.frames {
                            guard frame.pts.isValid, frame.pts.seconds.isFinite else { continue }
                            reorderBuffer.insert(pts: frame.pts.seconds, frame: frame.buffer)
                        }
                    }
                    for ready in reorderBuffer.drainAll() {
                        if !isTokenValid(token) { return }
                        if startSeconds > 0.1 && ready.pts < startSeconds - 0.05 {
                            continue
                        }
                        emitPassthroughFrame(ready.frame, ptsSeconds: ready.pts)
                    }
                }
            }

            if let activeReader, activeReader.status == .failed && isTokenValid(token) {
                let errDesc = Self.formatDetailedError(activeReader.error)
                logAsync("[pass][error] 原帧率直通读取异常: \(errDesc)")
                if !didStartAudioClock {
                    Task { @MainActor [weak self] in
                        self?.isLoadingPipeline = false
                        self?.pipelineStatusText = ""
                        self?.errorMessage = "原帧率硬解直通失败：\(errDesc)"
                    }
                }
            } else if isTokenValid(token) {
                markReaderEOF()
                if !didStartAudioClock && queuedCount() > 0 {
                    didStartAudioClock = true
                    Task { @MainActor [weak self] in
                        guard let self, self.isTokenValid(token) else { return }
                        self.isPipelineReadyToPlay = true
                        self.pipelineStatusText = ""
                        self.startActiveClockIfNeeded()
                    }
                } else if queuedCount() == 0 && !didStartAudioClock {
                    Task { @MainActor [weak self] in
                        self?.isLoadingPipeline = false
                        self?.pipelineStatusText = ""
                    }
                }
            }
        } catch {
            let desc = Self.formatDetailedError(error)
            logAsync("[pass][error] 原帧率硬解直通运行异常：\(desc)")
            Task { @MainActor [weak self] in
                self?.isLoadingPipeline = false
                self?.pipelineStatusText = ""
                self?.errorMessage = "原帧率硬解直通运行异常：\(desc)"
            }
        }
    }

    func openAssetReaderWithFallback(
        asset: AVURLAsset,
        videoTrack: AVAssetTrack,
        startSeconds: Double,
        preferredPixelFormat: OSType,
        prefer10Bit: Bool,
        targetDimensions: (width: Int, height: Int)? = nil
    ) throws -> (reader: AVAssetReader, output: AVAssetReaderTrackOutput, tierLabel: String, pixelFormat: OSType) {
        let tiers = Self.buildReaderSettingsTiers(
            preferredFormat: preferredPixelFormat,
            prefer10Bit: prefer10Bit,
            targetDimensions: targetDimensions
        )
        var failures: [String] = []
        for tier in tiers {
            let reader = try AVAssetReader(asset: asset)
            if startSeconds > 0 {
                reader.timeRange = CMTimeRange(
                    start: CMTime(seconds: startSeconds, preferredTimescale: 600),
                    duration: .positiveInfinity
                )
            }
            let output = AVAssetReaderTrackOutput(track: videoTrack, outputSettings: tier.settings)
            output.alwaysCopiesSampleData = false
            guard reader.canAdd(output) else {
                let msg = "tier=\(tier.label): canAdd=false"
                failures.append(msg)
                logAsync("[ane][warn] AVAssetReader \(msg)")
                continue
            }
            reader.add(output)
            if reader.startReading() {
                logAsync("[ane] AVAssetReader 启动成功 (tier=\(tier.label), pixFmt=\(Self.fourCCString(tier.pixelFormat)))")
                return (reader: reader, output: output, tierLabel: tier.label, pixelFormat: tier.pixelFormat)
            } else {
                let errStr = Self.formatDetailedError(reader.error)
                let msg = "tier=\(tier.label): startReading=false (\(errStr))"
                failures.append(msg)
                logAsync("[ane][warn] AVAssetReader \(msg)")
                reader.cancelReading()
            }
        }
        let summary = failures.joined(separator: " | ")
        throw NSError(domain: "GlassMPV.OpticalFlow.Reader", code: -201, userInfo: [
            NSLocalizedDescriptionKey: "所有 AVAssetReader 解码档位均失败: \(summary)"
        ])
    }

    func openCompressedPassthroughReader(
        asset: AVURLAsset,
        videoTrack: AVAssetTrack,
        startSeconds: Double
    ) throws -> (reader: AVAssetReader, output: AVAssetReaderTrackOutput) {
        let reader = try AVAssetReader(asset: asset)
        if startSeconds > 0 {
            reader.timeRange = CMTimeRange(
                start: CMTime(seconds: startSeconds, preferredTimescale: 600),
                duration: .positiveInfinity
            )
        }
        let output = AVAssetReaderTrackOutput(track: videoTrack, outputSettings: nil)
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else {
            throw NSError(domain: "GlassMPV.OpticalFlow.Passthrough", code: -211, userInfo: [
                NSLocalizedDescriptionKey: "压缩透传 AVAssetReaderTrackOutput(outputSettings: nil) 无法挂载"
            ])
        }
        reader.add(output)
        guard reader.startReading() else {
            let errStr = Self.formatDetailedError(reader.error)
            reader.cancelReading()
            throw NSError(domain: "GlassMPV.OpticalFlow.Passthrough", code: -212, userInfo: [
                NSLocalizedDescriptionKey: "压缩透传 AVAssetReader.startReading 失败: \(errStr)"
            ])
        }
        logAsync("[ane] 压缩透传 AVAssetReader 启动成功 (outputSettings=nil, start=\(String(format: "%.2f", startSeconds))s)")
        return (reader: reader, output: output)
    }

    func createDecompressionSessionWithFallback(
        rawDesc: CMVideoFormatDescription,
        fallbackSampleData: Data?,
        preferredPixelFormat: OSType,
        prefer10Bit: Bool,
        targetDimensions: (width: Int, height: Int)? = nil
    ) -> VTDecompressionSessionHolder? {
        let candidates = HEVCFormatNormalizer.makeNormalizedFormatDescriptionCandidates(
            from: rawDesc,
            fallbackSampleData: fallbackSampleData
        )
        let pixelFormats = OpticalFlowResolutionPlanner.nativeDecodePixelFormats(
            prefer10Bit: prefer10Bit,
            preferredPixelFormat: preferredPixelFormat
        )
        let dimensionOptions: [(dims: (width: Int, height: Int)?, scaled: Bool)]
        if let targetDimensions, targetDimensions.width >= 2, targetDimensions.height >= 2 {
            dimensionOptions = [(targetDimensions, true), (nil, false)]
        } else {
            dimensionOptions = [(nil, false)]
        }

        var failures: [String] = []
        for candidate in candidates {
            for dimOption in dimensionOptions {
                for fmt in pixelFormats {
                    var attrs: [String: Any] = [
                        kCVPixelBufferPixelFormatTypeKey as String: NSNumber(value: fmt),
                        kCVPixelBufferIOSurfacePropertiesKey as String: [:],
                        kCVPixelBufferMetalCompatibilityKey as String: true
                    ]
                    if let dims = dimOption.dims {
                        attrs[kCVPixelBufferWidthKey as String] = NSNumber(value: dims.width)
                        attrs[kCVPixelBufferHeightKey as String] = NSNumber(value: dims.height)
                    }
                    var session: VTDecompressionSession?
                    let status = VTDecompressionSessionCreate(
                        allocator: kCFAllocatorDefault,
                        formatDescription: candidate.description,
                        decoderSpecification: nil,
                        imageBufferAttributes: attrs as CFDictionary,
                        outputCallback: nil,
                        decompressionSessionOut: &session
                    )
                    if status == noErr, let session {
                        _ = VTSessionSetProperty(
                            session,
                            key: kVTDecompressionPropertyKey_RealTime,
                            value: kCFBooleanTrue
                        )
                        _ = VTSessionSetProperty(
                            session,
                            key: kVTDecompressionPropertyKey_PropagatePerFrameHDRDisplayMetadata,
                            value: kCFBooleanTrue
                        )
                        let scaleTag = dimOption.dims.map { ", hwScale=\($0.width)x\($0.height)" } ?? ""
                        logAsync("[ane] VTDecompressionSession 硬解兜底已启动 (strategy=\(candidate.strategy), pixFmt=\(Self.fourCCString(fmt))\(scaleTag))")
                        return VTDecompressionSessionHolder(
                            session: session,
                            formatDescription: candidate.description,
                            strategy: candidate.strategy,
                            isHardwareScaled: dimOption.scaled
                        )
                    }
                    let scaleTag = dimOption.dims.map { ":\($0.width)x\($0.height)" } ?? ""
                    failures.append("\(candidate.strategy)/\(Self.fourCCString(fmt))\(scaleTag)=\(status)")
                }
            }
        }
        logAsync("[ane][error] VTDecompressionSession 硬解兜底全部创建失败: \(failures.joined(separator: ", "))")
        return nil
    }

    func backfillHDRColorAttachmentsIfNeeded(on pixelBuffer: CVPixelBuffer) {
        let meta = readColorFallbackMetadata()
        guard meta.isHDR || meta.isDolbyVision else { return }
        if CVBufferCopyAttachment(pixelBuffer, kCVImageBufferTransferFunctionKey, nil) == nil {
            let primaries = meta.colorPrimaries ?? kCVImageBufferColorPrimaries_ITU_R_2020
            let transfer = meta.transferFunction ?? kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ
            let matrix = meta.ycbcrMatrix ?? kCVImageBufferYCbCrMatrix_ITU_R_2020
            CVBufferSetAttachment(pixelBuffer, kCVImageBufferColorPrimariesKey, primaries, .shouldPropagate)
            CVBufferSetAttachment(pixelBuffer, kCVImageBufferTransferFunctionKey, transfer, .shouldPropagate)
            CVBufferSetAttachment(pixelBuffer, kCVImageBufferYCbCrMatrixKey, matrix, .shouldPropagate)
        }
        if let mdcv = meta.masteringDisplayColorVolume,
           CVBufferCopyAttachment(pixelBuffer, kCVImageBufferMasteringDisplayColorVolumeKey, nil) == nil {
            CVBufferSetAttachment(pixelBuffer, kCVImageBufferMasteringDisplayColorVolumeKey, mdcv, .shouldPropagate)
        }
        if let clli = meta.contentLightLevelInfo,
           CVBufferCopyAttachment(pixelBuffer, kCVImageBufferContentLightLevelInfoKey, nil) == nil {
            CVBufferSetAttachment(pixelBuffer, kCVImageBufferContentLightLevelInfoKey, clli, .shouldPropagate)
        }
    }

    func makeSampleBuffer(from pixelBuffer: CVPixelBuffer, ptsSeconds: Double) -> CMSampleBuffer? {
        backfillHDRColorAttachmentsIfNeeded(on: pixelBuffer)
        var formatDesc: CMVideoFormatDescription?
        let descStatus = CMVideoFormatDescriptionCreateForImageBuffer(
            allocator: kCFAllocatorDefault,
            imageBuffer: pixelBuffer,
            formatDescriptionOut: &formatDesc
        )
        guard descStatus == noErr, let formatDesc else { return nil }

        let resolvedPTS: CMTime
        if let displayTimebase {
            resolvedPTS = CMTimebaseGetTime(displayTimebase)
        } else {
            resolvedPTS = CMTime(seconds: ptsSeconds, preferredTimescale: 600)
        }

        var timing = CMSampleTimingInfo(
            duration: CMTime(value: 1, timescale: 120),
            presentationTimeStamp: resolvedPTS,
            decodeTimeStamp: .invalid
        )
        var sampleBuffer: CMSampleBuffer?
        let status = CMSampleBufferCreateReadyWithImageBuffer(
            allocator: kCFAllocatorDefault,
            imageBuffer: pixelBuffer,
            formatDescription: formatDesc,
            sampleTiming: &timing,
            sampleBufferOut: &sampleBuffer
        )
        guard status == noErr, let sampleBuffer else { return nil }

        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: true),
           CFArrayGetCount(attachments) > 0 {
            let dict = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(
                dict,
                Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                Unmanaged.passUnretained(kCFBooleanTrue).toOpaque()
            )
        }
        return sampleBuffer
    }

    static func displayDimensions(naturalSize: CGSize, transform: CGAffineTransform) -> (width: Int, height: Int) {
        let w = Int(abs(naturalSize.width))
        let h = Int(abs(naturalSize.height))
        if SampleBufferDisplayContainerView.isQuarterTurnTransform(transform) {
            return (h, w)
        }
        return (w, h)
    }

    static func shouldPrefer10Bit(
        from metrics: (width: Int, height: Int, codec: String, bitDepth: String, hdrTag: String, isHDR: Bool, isDolbyVision: Bool, transferName: String?)
    ) -> Bool {
        metrics.bitDepth == "10-bit" || metrics.isHDR || metrics.isDolbyVision || metrics.hdrTag != "SDR"
    }

    static func extractTrackMetrics(
        from formatDescription: CMFormatDescription?,
        naturalSize: CGSize
    ) -> (width: Int, height: Int, codec: String, bitDepth: String, hdrTag: String, isHDR: Bool, isDolbyVision: Bool, transferName: String?) {
        let width = Int(abs(naturalSize.width))
        let height = Int(abs(naturalSize.height))
        guard let desc = formatDescription else {
            return (width, height, "", "--", "SDR", false, false, nil)
        }

        let subType = CMFormatDescriptionGetMediaSubType(desc)
        let codec = fourCCString(subType)
        let extensions = CMFormatDescriptionGetExtensions(desc) as? [String: Any]
        let atoms = extensions?[kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms as String] as? [String: Any]
        let isDolbyVision = HEVCFormatNormalizer.isDolbyVision(subType: subType, atoms: atoms)
        let transfer = extensions?[kCMFormatDescriptionExtension_TransferFunction as String] as? String
        let transferLower = (transfer ?? "").lowercased()
        let isHDR = isDolbyVision || transferLower.contains("2084") || transferLower.contains("pq") || transferLower.contains("hlg")
        let hdrTag = PlaybackHUDMetrics.formatHDRTag(
            isHDRContent: isHDR,
            transferName: transfer,
            isHDRActive: false,
            isDolbyVision: isDolbyVision
        )

        let bitDepth: String
        if let bpc = extensions?[kCMFormatDescriptionExtension_BitsPerComponent as String] as? Int, bpc > 0 {
            bitDepth = "\(bpc)-bit"
        } else if isHDR || isDolbyVision {
            let lowerCodec = codec.lowercased()
            let isAVC = (lowerCodec == "avc1" || lowerCodec == "avc3" || lowerCodec == "h264")
            bitDepth = isAVC ? "--" : "10-bit"
        } else {
            bitDepth = "--"
        }

        return (width, height, codec, bitDepth, hdrTag, isHDR, isDolbyVision, transfer)
    }

    nonisolated static func formatDetailedError(_ error: Error?) -> String {
        guard let error else { return "未知错误" }
        let nsErr = error as NSError
        var parts = ["\(nsErr.domain)(\(nsErr.code)): \(nsErr.localizedDescription)"]
        if let reason = nsErr.localizedFailureReason,
           !reason.isEmpty,
           !nsErr.localizedDescription.contains(reason) {
            parts.append("reason: \(reason)")
        }
        if let underlying = nsErr.userInfo[NSUnderlyingErrorKey] as? NSError {
            parts.append("[underlying: \(underlying.domain)(\(underlying.code)): \(underlying.localizedDescription)]")
        }
        return parts.joined(separator: " ")
    }

    nonisolated static func buildReaderSettingsTiers(
        preferredFormat: OSType,
        prefer10Bit: Bool,
        targetDimensions: (width: Int, height: Int)? = nil
    ) -> [(label: String, pixelFormat: OSType, settings: [String: Any])] {
        var tiers: [(label: String, pixelFormat: OSType, settings: [String: Any])] = []
        let ioMetalBase: [String: Any] = [
            kCVPixelBufferIOSurfacePropertiesKey as String: [:],
            kCVPixelBufferMetalCompatibilityKey as String: true
        ]

        func appendTier(
            label: String,
            format: OSType,
            includeIOMetal: Bool,
            dimensions: (width: Int, height: Int)? = nil
        ) {
            var settings: [String: Any] = [
                kCVPixelBufferPixelFormatTypeKey as String: format
            ]
            if let dimensions, dimensions.width >= 2, dimensions.height >= 2 {
                settings[kCVPixelBufferWidthKey as String] = dimensions.width
                settings[kCVPixelBufferHeightKey as String] = dimensions.height
            }
            if includeIOMetal {
                for (k, v) in ioMetalBase {
                    settings[k] = v
                }
                if prefer10Bit && (format == kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange || format == kCVPixelFormatType_32BGRA) {
                    settings[AVVideoAllowWideColorKey] = true
                }
            }
            tiers.append((label: label, pixelFormat: format, settings: settings))
        }

        let format10Bit = kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
        let format8Bit = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        let initialFormat = OpticalFlowResolutionPlanner.isHeavyPixelFormat(preferredFormat)
            ? (prefer10Bit ? format10Bit : format8Bit)
            : preferredFormat

        if let targetDimensions, targetDimensions.width >= 2, targetDimensions.height >= 2 {
            appendTier(
                label: "scaled-preferred(\(fourCCString(initialFormat)))",
                format: initialFormat,
                includeIOMetal: true,
                dimensions: targetDimensions
            )
            if initialFormat != format8Bit {
                appendTier(
                    label: "scaled-420v",
                    format: format8Bit,
                    includeIOMetal: true,
                    dimensions: targetDimensions
                )
            }
        }

        appendTier(label: "preferred(\(fourCCString(initialFormat)))", format: initialFormat, includeIOMetal: true)

        if initialFormat != format8Bit {
            appendTier(label: "fallback-420v", format: format8Bit, includeIOMetal: true)
        } else if prefer10Bit {
            appendTier(label: "fallback-p010", format: format10Bit, includeIOMetal: true)
        }

        let formatBGRA = kCVPixelFormatType_32BGRA
        if initialFormat != formatBGRA {
            appendTier(label: "fallback-BGRA", format: formatBGRA, includeIOMetal: true)
        }

        appendTier(label: "minimal-420v", format: format8Bit, includeIOMetal: false)
        appendTier(label: "minimal-BGRA", format: formatBGRA, includeIOMetal: false)
        return tiers
    }

    nonisolated static func fourCCString(_ code: FourCharCode) -> String {
        let bytes: [UInt8] = [
            UInt8((code >> 24) & 0xFF),
            UInt8((code >> 16) & 0xFF),
            UInt8((code >> 8) & 0xFF),
            UInt8(code & 0xFF)
        ]
        let chars = bytes.map { byte -> Character in
            (32...126).contains(byte) ? Character(UnicodeScalar(byte)) : "?"
        }
        return String(chars).trimmingCharacters(in: .whitespaces)
    }
}
