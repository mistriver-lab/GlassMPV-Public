import CoreVideo
import Foundation
import Metal
#if canImport(MetalFX) && !targetEnvironment(simulator)
import MetalFX
#endif
import QuartzCore
import VideoToolbox

extension MetalVideoEnhancer {
    func process(
        _ sourceBuffer: CVPixelBuffer,
        preset: VideoEnhancementPreset,
        strength: VideoEnhancementStrength,
        isHDRContent: Bool,
        isDolbyVision: Bool,
        bypassForComparison: Bool = false,
        compareMode: VideoEnhancementCompareMode = .off,
        outputFPS: Double = 24.0,
        thermalState: ProcessInfo.ThermalState = .nominal
    ) -> CVPixelBuffer {
        if bypassForComparison || compareMode == .original {
            activePipelineLabel = "原画对比"
            return sourceBuffer
        }
        guard preset != .off else {
            activePipelineLabel = "关闭"
            releaseAnime4KIfAllocated()
            return sourceBuffer
        }
        if VideoEnhancementPlanner.shouldBypassForDolbyVision(isDolbyVision: isDolbyVision) {
            activePipelineLabel = "杜比视界直通"
            return sourceBuffer
        }
        guard let device,
              let commandQueue,
              let textureCache,
              let enhanceLumaPipeline,
              let copyChromaPipeline,
              let enhanceBGRAPipeline,
              let yuvToBGRAPipeline else {
            activePipelineLabel = "Metal不可用"
            return sourceBuffer
        }

        let startHost = CACurrentMediaTime()
        let params = VideoEnhancementPlanner.parameters(for: preset, strength: strength)
        let pixFmt = CVPixelBufferGetPixelFormatType(sourceBuffer)
        let srcW = CVPixelBufferGetWidth(sourceBuffer)
        let srcH = CVPixelBufferGetHeight(sourceBuffer)
        guard srcW >= 2, srcH >= 2 else { return sourceBuffer }

        let is10BitBiPlanar = (pixFmt == kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
            || pixFmt == kCVPixelFormatType_420YpCbCr10BiPlanarFullRange)
        let is8BitBiPlanar = (pixFmt == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
            || pixFmt == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange)
        let isBiPlanarYUV = is8BitBiPlanar || is10BitBiPlanar
        let isBGRA = (pixFmt == kCVPixelFormatType_32BGRA)
        let isVideoRange: UInt32 = (pixFmt == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
            || pixFmt == kCVPixelFormatType_420YpCbCr10BiPlanarFullRange) ? 0 : 1
        let colorMatrix = Self.colorMatrixCode(on: sourceBuffer)
        let compareUniform = compareMode.uniformValue

        let upscaleBudget = VideoEnhancementPlanner.effectiveUpscaleBudget(
            outputFPS: outputFPS,
            thermalState: thermalState
        )

        if params.wantsSpatialUpscale,
           upscaleBudget.allowSpatialUpscale,
           !isHDRContent,
           (is8BitBiPlanar || isBGRA),
           let outDims = VideoEnhancementPlanner.recommendedUpscaleDimensions(
               inputWidth: srcW,
               inputHeight: srcH,
               maxLongSide: upscaleBudget.maxLongSide,
               maxShortSide: upscaleBudget.maxShortSide
           ),
           let result = runSpatialUpscalePass(
               sourceBuffer: sourceBuffer,
               srcW: srcW,
               srcH: srcH,
               outW: outDims.width,
               outH: outDims.height,
               isYUV: is8BitBiPlanar,
               isVideoRange: isVideoRange,
               colorMatrix: colorMatrix,
               compareUniform: compareUniform,
               params: params,
               device: device,
               commandQueue: commandQueue,
               textureCache: textureCache,
               yuvToBGRAPipeline: yuvToBGRAPipeline,
               enhanceBGRAPipeline: enhanceBGRAPipeline
           ) {
            let prefix = isUsingHardwareMetalFX ? "MetalFX" : "Metal超分"
            activePipelineLabel = "\(prefix) \(srcW)×\(srcH)→\(outDims.width)×\(outDims.height)"
            recordTiming(startHost: startHost)
            return result
        }

        if isBiPlanarYUV,
           let result = runBiPlanarLumaPass(
               sourceBuffer: sourceBuffer,
               pixelFormat: pixFmt,
               srcW: srcW,
               srcH: srcH,
               is10Bit: is10BitBiPlanar,
               isVideoRange: isVideoRange,
               colorMatrix: colorMatrix,
               compareUniform: compareUniform,
               params: params,
               commandQueue: commandQueue,
               textureCache: textureCache,
               enhanceLumaPipeline: enhanceLumaPipeline,
               copyChromaPipeline: copyChromaPipeline
           ) {
            if params.wantsSpatialUpscale && !upscaleBudget.allowSpatialUpscale {
                activePipelineLabel = "超分直锐 \(srcW)×\(srcH)"
            } else {
                activePipelineLabel = "\(preset.rawValue) \(srcW)×\(srcH)"
            }
            recordTiming(startHost: startHost)
            return result
        }

        if isBGRA,
           let result = runBGRAPass(
               sourceBuffer: sourceBuffer,
               srcW: srcW,
               srcH: srcH,
               compareUniform: compareUniform,
               params: params,
               commandQueue: commandQueue,
               textureCache: textureCache,
               enhanceBGRAPipeline: enhanceBGRAPipeline
           ) {
            if params.wantsSpatialUpscale && !upscaleBudget.allowSpatialUpscale {
                activePipelineLabel = "超分直锐 \(srcW)×\(srcH)"
            } else {
                activePipelineLabel = "\(preset.rawValue) \(srcW)×\(srcH)"
            }
            recordTiming(startHost: startHost)
            return result
        }

        return sourceBuffer
    }

    private func recordTiming(startHost: CFTimeInterval) {
        let elapsedMs = max(0, (CACurrentMediaTime() - startHost) * 1000.0)
        enhancedFrameCount += 1
        if enhancedFrameCount == 1 {
            averageProcessMs = elapsedMs
        } else {
            averageProcessMs = averageProcessMs * 0.85 + elapsedMs * 0.15
        }
        if enhancedFrameCount % 60 == 0, let textureCache {
            CVMetalTextureCacheFlush(textureCache, 0)
        }
    }

    func makeUniforms(
        params: VideoEnhancementParameters,
        isVideoRange: UInt32,
        colorMatrix: UInt32,
        compareUniform: UInt32,
        transferMode: UInt32 = 0,
        outputEDR: UInt32 = 0,
        edrHeadroom: Float = 1.0,
        detailInjectStrength: Float = 0,
        detailPhase: Float = 1.0,
        rawIsVideoRange: UInt32 = 1,
        rawTransferMode: UInt32 = 0,
        colorPrimaries: UInt32 = 0
    ) -> MetalEnhanceUniforms {
        MetalEnhanceUniforms(
            deblurStrength: params.deblurStrength,
            casStrength: params.casStrength,
            lineDarken: params.lineDarken,
            clarityStrength: params.clarityStrength,
            noiseDeadzone: params.noiseDeadzone,
            isVideoRange: isVideoRange,
            colorMatrix: colorMatrix,
            compareMode: compareUniform,
            splitX: 0.5,
            transferMode: transferMode,
            outputEDR: outputEDR,
            edrHeadroom: edrHeadroom,
            detailInjectStrength: detailInjectStrength,
            detailPhase: detailPhase,
            rawIsVideoRange: rawIsVideoRange,
            rawTransferMode: rawTransferMode,
            colorPrimaries: colorPrimaries
        )
    }

    private func runSpatialUpscalePass(
        sourceBuffer: CVPixelBuffer,
        srcW: Int,
        srcH: Int,
        outW: Int,
        outH: Int,
        isYUV: Bool,
        isVideoRange: UInt32,
        colorMatrix: UInt32,
        compareUniform: UInt32,
        params: VideoEnhancementParameters,
        device: MTLDevice,
        commandQueue: MTLCommandQueue,
        textureCache: CVMetalTextureCache,
        yuvToBGRAPipeline: MTLComputePipelineState,
        enhanceBGRAPipeline: MTLComputePipelineState
    ) -> CVPixelBuffer? {
        ensureScalerResources(device: device, inW: srcW, inH: srcH, outW: outW, outH: outH)
        guard let upscaledTex = scalerOutputTexture,
              let dstBuffer = allocateOutputBuffer(width: outW, height: outH, pixelFormat: kCVPixelFormatType_32BGRA),
              let dstTex = makeTexture(from: dstBuffer, pixelFormat: .bgra8Unorm, plane: 0, cache: textureCache),
              let commandBuffer = commandQueue.makeCommandBuffer() else {
            return nil
        }

        let upscaleInputTex: MTLTexture
        if isYUV {
            guard let preBGRATex = scalerInputTexture,
                  let yTex = makeTexture(from: sourceBuffer, pixelFormat: .r8Unorm, plane: 0, cache: textureCache),
                  let uvTex = makeTexture(from: sourceBuffer, pixelFormat: .rg8Unorm, plane: 1, cache: textureCache),
                  let preEncoder = commandBuffer.makeComputeCommandEncoder() else {
                return nil
            }
            var preUniforms = makeUniforms(
                params: params,
                isVideoRange: isVideoRange,
                colorMatrix: colorMatrix,
                compareUniform: 0,
                transferMode: Self.transferModeCode(on: sourceBuffer)
            )
            preEncoder.setComputePipelineState(yuvToBGRAPipeline)
            preEncoder.setTexture(yTex, index: 0)
            preEncoder.setTexture(uvTex, index: 1)
            preEncoder.setTexture(preBGRATex, index: 2)
            preEncoder.setBytes(&preUniforms, length: MemoryLayout<MetalEnhanceUniforms>.size, index: 0)
            dispatch2D(encoder: preEncoder, pipeline: yuvToBGRAPipeline, width: srcW, height: srcH)
            preEncoder.endEncoding()
            upscaleInputTex = preBGRATex
        } else {
            guard let bgraTex = makeTexture(from: sourceBuffer, pixelFormat: .bgra8Unorm, plane: 0, cache: textureCache) else {
                return nil
            }
            upscaleInputTex = bgraTex
        }

#if canImport(MetalFX) && !targetEnvironment(simulator)
        if let spatialScaler, isUsingHardwareMetalFX {
            spatialScaler.colorTexture = upscaleInputTex
            spatialScaler.outputTexture = upscaledTex
            spatialScaler.encode(commandBuffer: commandBuffer)
        } else if let bicubicBGRAPipeline,
                  let upEncoder = commandBuffer.makeComputeCommandEncoder() {
            upEncoder.setComputePipelineState(bicubicBGRAPipeline)
            upEncoder.setTexture(upscaleInputTex, index: 0)
            upEncoder.setTexture(upscaledTex, index: 1)
            dispatch2D(encoder: upEncoder, pipeline: bicubicBGRAPipeline, width: outW, height: outH)
            upEncoder.endEncoding()
        } else {
            return nil
        }
#else
        if let bicubicBGRAPipeline,
           let upEncoder = commandBuffer.makeComputeCommandEncoder() {
            upEncoder.setComputePipelineState(bicubicBGRAPipeline)
            upEncoder.setTexture(upscaleInputTex, index: 0)
            upEncoder.setTexture(upscaledTex, index: 1)
            dispatch2D(encoder: upEncoder, pipeline: bicubicBGRAPipeline, width: outW, height: outH)
            upEncoder.endEncoding()
        } else {
            return nil
        }
#endif

        guard let finishEncoder = commandBuffer.makeComputeCommandEncoder() else {
            return nil
        }
        var finishUniforms = makeUniforms(
            params: params,
            isVideoRange: 0,
            colorMatrix: colorMatrix,
            compareUniform: compareUniform
        )
        finishEncoder.setComputePipelineState(enhanceBGRAPipeline)
        finishEncoder.setTexture(upscaledTex, index: 0)
        finishEncoder.setTexture(dstTex, index: 1)
        finishEncoder.setBytes(&finishUniforms, length: MemoryLayout<MetalEnhanceUniforms>.size, index: 0)
        dispatch2D(encoder: finishEncoder, pipeline: enhanceBGRAPipeline, width: outW, height: outH)
        finishEncoder.endEncoding()

        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()

        CVBufferPropagateAttachments(sourceBuffer, dstBuffer)
        CVBufferRemoveAttachment(dstBuffer, kCVImageBufferYCbCrMatrixKey)
        if CVBufferCopyAttachment(dstBuffer, kCVImageBufferColorPrimariesKey, nil) == nil {
            CVBufferSetAttachment(dstBuffer, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2, .shouldPropagate)
        }
        if CVBufferCopyAttachment(dstBuffer, kCVImageBufferTransferFunctionKey, nil) == nil {
            CVBufferSetAttachment(dstBuffer, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_709_2, .shouldPropagate)
        }
        return dstBuffer
    }

    private func runBiPlanarLumaPass(
        sourceBuffer: CVPixelBuffer,
        pixelFormat: OSType,
        srcW: Int,
        srcH: Int,
        is10Bit: Bool,
        isVideoRange: UInt32,
        colorMatrix: UInt32,
        compareUniform: UInt32,
        params: VideoEnhancementParameters,
        commandQueue: MTLCommandQueue,
        textureCache: CVMetalTextureCache,
        enhanceLumaPipeline: MTLComputePipelineState,
        copyChromaPipeline: MTLComputePipelineState
    ) -> CVPixelBuffer? {
        let yFmt: MTLPixelFormat = is10Bit ? .r16Unorm : .r8Unorm
        let uvFmt: MTLPixelFormat = is10Bit ? .rg16Unorm : .rg8Unorm
        guard let dstBuffer = allocateOutputBuffer(width: srcW, height: srcH, pixelFormat: pixelFormat),
              let srcY = makeTexture(from: sourceBuffer, pixelFormat: yFmt, plane: 0, cache: textureCache),
              let srcUV = makeTexture(from: sourceBuffer, pixelFormat: uvFmt, plane: 1, cache: textureCache),
              let dstY = makeTexture(from: dstBuffer, pixelFormat: yFmt, plane: 0, cache: textureCache),
              let dstUV = makeTexture(from: dstBuffer, pixelFormat: uvFmt, plane: 1, cache: textureCache),
              let commandBuffer = commandQueue.makeCommandBuffer() else {
            return nil
        }

        if let yEncoder = commandBuffer.makeComputeCommandEncoder() {
            var uniforms = makeUniforms(
                params: params,
                isVideoRange: isVideoRange,
                colorMatrix: colorMatrix,
                compareUniform: compareUniform
            )
            yEncoder.setComputePipelineState(enhanceLumaPipeline)
            yEncoder.setTexture(srcY, index: 0)
            yEncoder.setTexture(dstY, index: 1)
            yEncoder.setBytes(&uniforms, length: MemoryLayout<MetalEnhanceUniforms>.size, index: 0)
            dispatch2D(encoder: yEncoder, pipeline: enhanceLumaPipeline, width: srcW, height: srcH)
            yEncoder.endEncoding()
        }

        if let uvEncoder = commandBuffer.makeComputeCommandEncoder() {
            let uvW = CVPixelBufferGetWidthOfPlane(dstBuffer, 1)
            let uvH = CVPixelBufferGetHeightOfPlane(dstBuffer, 1)
            uvEncoder.setComputePipelineState(copyChromaPipeline)
            uvEncoder.setTexture(srcUV, index: 0)
            uvEncoder.setTexture(dstUV, index: 1)
            dispatch2D(encoder: uvEncoder, pipeline: copyChromaPipeline, width: uvW, height: uvH)
            uvEncoder.endEncoding()
        }

        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()
        CVBufferPropagateAttachments(sourceBuffer, dstBuffer)
        return dstBuffer
    }

    private func runBGRAPass(
        sourceBuffer: CVPixelBuffer,
        srcW: Int,
        srcH: Int,
        compareUniform: UInt32,
        params: VideoEnhancementParameters,
        commandQueue: MTLCommandQueue,
        textureCache: CVMetalTextureCache,
        enhanceBGRAPipeline: MTLComputePipelineState
    ) -> CVPixelBuffer? {
        guard let dstBuffer = allocateOutputBuffer(width: srcW, height: srcH, pixelFormat: kCVPixelFormatType_32BGRA),
              let srcTex = makeTexture(from: sourceBuffer, pixelFormat: .bgra8Unorm, plane: 0, cache: textureCache),
              let dstTex = makeTexture(from: dstBuffer, pixelFormat: .bgra8Unorm, plane: 0, cache: textureCache),
              let commandBuffer = commandQueue.makeCommandBuffer(),
              let encoder = commandBuffer.makeComputeCommandEncoder() else {
            return nil
        }

        var uniforms = makeUniforms(
            params: params,
            isVideoRange: 0,
            colorMatrix: 0,
            compareUniform: compareUniform
        )
        encoder.setComputePipelineState(enhanceBGRAPipeline)
        encoder.setTexture(srcTex, index: 0)
        encoder.setTexture(dstTex, index: 1)
        encoder.setBytes(&uniforms, length: MemoryLayout<MetalEnhanceUniforms>.size, index: 0)
        dispatch2D(encoder: encoder, pipeline: enhanceBGRAPipeline, width: srcW, height: srcH)
        encoder.endEncoding()

        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()
        CVBufferPropagateAttachments(sourceBuffer, dstBuffer)
        return dstBuffer
    }

    func ensureScalerResources(device: MTLDevice, inW: Int, inH: Int, outW: Int, outH: Int, isHDR: Bool = false) {
        let sig = "\(inW)x\(inH)->\(outW)x\(outH):\(isHDR ? "hdr16f" : "sdr8")"
        guard sig != scalerSignature || scalerOutputTexture == nil else { return }
        scalerSignature = sig

        let texFmt: MTLPixelFormat = isHDR ? .rgba16Float : .bgra8Unorm
        let inDesc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: texFmt,
            width: inW,
            height: inH,
            mipmapped: false
        )
        inDesc.usage = [.shaderRead, .shaderWrite]
        inDesc.storageMode = .private
        scalerInputTexture = device.makeTexture(descriptor: inDesc)

        let outDesc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: texFmt,
            width: outW,
            height: outH,
            mipmapped: false
        )
        outDesc.usage = [.shaderRead, .shaderWrite, .renderTarget]
        outDesc.storageMode = .private
        scalerOutputTexture = device.makeTexture(descriptor: outDesc)

#if canImport(MetalFX) && !targetEnvironment(simulator)
        if MTLFXSpatialScalerDescriptor.supportsDevice(device) {
            let fxDesc = MTLFXSpatialScalerDescriptor()
            fxDesc.colorTextureFormat = texFmt
            fxDesc.outputTextureFormat = texFmt
            fxDesc.inputWidth = inW
            fxDesc.inputHeight = inH
            fxDesc.outputWidth = outW
            fxDesc.outputHeight = outH
            fxDesc.colorProcessingMode = isHDR ? .hdr : .perceptual
            if let scaler = fxDesc.makeSpatialScaler(device: device) {
                spatialScaler = scaler
                isUsingHardwareMetalFX = true
                return
            }
        }
        spatialScaler = nil
#endif
        isUsingHardwareMetalFX = false
        releaseAnime4KResources()
    }

    func releaseScalerResources() {
        scalerSignature = ""
        scalerInputTexture = nil
        scalerOutputTexture = nil
#if canImport(MetalFX) && !targetEnvironment(simulator)
        spatialScaler = nil
#endif
        isUsingHardwareMetalFX = false
        releaseAnime4KResources()
    }

    private func allocateOutputBuffer(width: Int, height: Int, pixelFormat: OSType) -> CVPixelBuffer? {
        let sig = "\(width)x\(height):\(pixelFormat)"
        if sig != outputPoolSignature || outputPool == nil {
            let poolAttrs: [String: Any] = [
                kCVPixelBufferPoolMinimumBufferCountKey as String: 2,
                kCVPixelBufferPoolMaximumBufferAgeKey as String: 3.0
            ]
            let bufferAttrs: [String: Any] = [
                kCVPixelBufferWidthKey as String: width,
                kCVPixelBufferHeightKey as String: height,
                kCVPixelBufferPixelFormatTypeKey as String: NSNumber(value: pixelFormat),
                kCVPixelBufferIOSurfacePropertiesKey as String: [:],
                kCVPixelBufferMetalCompatibilityKey as String: true
            ]
            var pool: CVPixelBufferPool?
            let status = CVPixelBufferPoolCreate(
                kCFAllocatorDefault,
                poolAttrs as CFDictionary,
                bufferAttrs as CFDictionary,
                &pool
            )
            if status == kCVReturnSuccess, let pool {
                outputPool = pool
                outputPoolSignature = sig
            } else {
                outputPool = nil
                outputPoolSignature = ""
                return nil
            }
        }
        guard let outputPool else { return nil }
        var buffer: CVPixelBuffer?
        let status = CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, outputPool, &buffer)
        return status == kCVReturnSuccess ? buffer : nil
    }

    func makeTexture(
        from pixelBuffer: CVPixelBuffer,
        pixelFormat: MTLPixelFormat,
        plane: Int,
        cache: CVMetalTextureCache
    ) -> MTLTexture? {
        let width = CVPixelBufferGetPlaneCount(pixelBuffer) > 0
            ? CVPixelBufferGetWidthOfPlane(pixelBuffer, plane)
            : CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetPlaneCount(pixelBuffer) > 0
            ? CVPixelBufferGetHeightOfPlane(pixelBuffer, plane)
            : CVPixelBufferGetHeight(pixelBuffer)
        var cvTexture: CVMetalTexture?
        let status = CVMetalTextureCacheCreateTextureFromImage(
            kCFAllocatorDefault,
            cache,
            pixelBuffer,
            nil,
            pixelFormat,
            width,
            height,
            plane,
            &cvTexture
        )
        guard status == kCVReturnSuccess, let cvTexture else { return nil }
        return CVMetalTextureGetTexture(cvTexture)
    }

    func dispatch2D(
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

    nonisolated static func colorMatrixCode(on pixelBuffer: CVPixelBuffer) -> UInt32 {
        guard let matrix = CVBufferCopyAttachment(pixelBuffer, kCVImageBufferYCbCrMatrixKey, nil) as? String else {
            return 0
        }
        if matrix.contains("2020") {
            return 2
        }
        if matrix.contains("601") {
            return 1
        }
        return 0
    }

    nonisolated static func colorPrimariesCode(on pixelBuffer: CVPixelBuffer) -> UInt32 {
        if let primaries = CVBufferCopyAttachment(pixelBuffer, kCVImageBufferColorPrimariesKey, nil) as? String {
            if primaries.contains("2020") {
                return 2
            }
            if primaries.contains("P3") {
                return 1
            }
            if primaries.contains("709") || primaries.contains("601") || primaries.contains("SMPTE_C") {
                return 0
            }
        }
        if colorMatrixCode(on: pixelBuffer) == 2 || transferModeCode(on: pixelBuffer) != 0 {
            return 2
        }
        return 0
    }

    nonisolated static func transferModeCode(on pixelBuffer: CVPixelBuffer) -> UInt32 {
        guard let transfer = CVBufferCopyAttachment(pixelBuffer, kCVImageBufferTransferFunctionKey, nil) as? String else {
            return 0
        }
        if transfer == (kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ as String)
            || transfer.contains("2084") {
            return 1
        }
        if transfer == (kCVImageBufferTransferFunction_ITU_R_2100_HLG as String)
            || transfer.contains("HLG")
            || transfer.contains("ARIB") {
            return 2
        }
        return 0
    }

    nonisolated static func isPQTransferBuffer(_ pixelBuffer: CVPixelBuffer) -> Bool {
        transferModeCode(on: pixelBuffer) == 1
    }
}
