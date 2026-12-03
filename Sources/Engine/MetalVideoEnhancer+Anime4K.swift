import CoreVideo
import Foundation
import Metal

struct MetalAnime4KUniforms {
    var strength: Float
    var thinStrength: Float
    var darkenStrength: Float
    var noiseDeadzone: Float
    var isHDR: UInt32
    var clampLimit: Float
    var compareMode: UInt32
    var splitX: Float
}

extension MetalVideoEnhancer {
    func loadAnime4KPipelines(library: MTLLibrary, device: MTLDevice) throws {
        if let fn = library.makeFunction(name: "anime4KClampAndLumaGrad") {
            self.anime4KClampGradPipeline = try device.makeComputePipelineState(function: fn)
        }
        if let fn = library.makeFunction(name: "anime4KThinLines") {
            self.anime4KThinPipeline = try device.makeComputePipelineState(function: fn)
        }
        if let fn = library.makeFunction(name: "anime4KRefineAndDarken") {
            self.anime4KRefinePipeline = try device.makeComputePipelineState(function: fn)
        }
    }

    func resetAnime4KPipelines() {
        anime4KClampGradPipeline = nil
        anime4KThinPipeline = nil
        anime4KRefinePipeline = nil
    }

    func releaseAnime4KResources() {
        anime4KTextureSignature = ""
        anime4KSourceTex = nil
        anime4KGradTex = nil
        anime4KTexA = nil
        anime4KTexB = nil
        if let textureCache {
            CVMetalTextureCacheFlush(textureCache, 0)
        }
    }

    func releaseAnime4KIfAllocated() {
        if anime4KTexA != nil || anime4KGradTex != nil {
            releaseAnime4KResources()
        }
    }

    private func ensureAnime4KTextures(
        device: MTLDevice,
        width: Int,
        height: Int,
        isHDR: Bool,
        needsSourceCopy: Bool
    ) {
        let sig = "\(width)x\(height):\(isHDR ? "hdr" : "sdr"):\(needsSourceCopy ? "src" : "nosrc")"
        guard sig != anime4KTextureSignature
            || anime4KGradTex == nil
            || anime4KTexA == nil
            || anime4KTexB == nil
            || (needsSourceCopy && anime4KSourceTex == nil) else {
            return
        }
        anime4KTextureSignature = sig
        let colorFmt: MTLPixelFormat = isHDR ? .rgba16Float : .bgra8Unorm

        func makePrivateTex(format: MTLPixelFormat) -> MTLTexture? {
            let desc = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: format,
                width: width,
                height: height,
                mipmapped: false
            )
            desc.usage = [.shaderRead, .shaderWrite]
            desc.storageMode = .private
            return device.makeTexture(descriptor: desc)
        }

        anime4KGradTex = makePrivateTex(format: .rgba16Float)
        anime4KTexA = makePrivateTex(format: colorFmt)
        anime4KTexB = makePrivateTex(format: colorFmt)
        anime4KSourceTex = needsSourceCopy ? makePrivateTex(format: colorFmt) : nil
    }

    func resolveAnime4KInputTexture(
        commandBuffer: MTLCommandBuffer,
        sourceBuffer: CVPixelBuffer,
        existingBGRA: MTLTexture?,
        yuvFormats: (y: MTLPixelFormat, uv: MTLPixelFormat, isVideoRange: UInt32)?,
        isBGRA: Bool,
        width: Int,
        height: Int,
        isHDR: Bool,
        isVideoRange: UInt32,
        colorMatrix: UInt32,
        colorPrimaries: UInt32,
        transferMode: UInt32,
        outputEDR: UInt32,
        edrHeadroom: Float
    ) -> MTLTexture? {
        guard let device else { return nil }
        let needsSourceCopy = (existingBGRA == nil && yuvFormats != nil)
        ensureAnime4KTextures(
            device: device,
            width: width,
            height: height,
            isHDR: isHDR,
            needsSourceCopy: needsSourceCopy
        )
        if let existingBGRA {
            return existingBGRA
        }
        if let yuvFormats,
           let prePipeline = isHDR ? yuvToLinearEDRPipeline : yuvToBGRAPipeline,
           let textureCache,
           let srcTex = anime4KSourceTex,
           let yTex = makeTexture(from: sourceBuffer, pixelFormat: yuvFormats.y, plane: 0, cache: textureCache),
           let uvTex = makeTexture(from: sourceBuffer, pixelFormat: yuvFormats.uv, plane: 1, cache: textureCache),
           let preEnc = commandBuffer.makeComputeCommandEncoder() {
            var preU = makeUniforms(
                params: VideoEnhancementPlanner.parameters(for: .off, strength: .standard),
                isVideoRange: isVideoRange,
                colorMatrix: colorMatrix,
                compareUniform: 0,
                transferMode: transferMode,
                outputEDR: outputEDR,
                edrHeadroom: edrHeadroom,
                colorPrimaries: colorPrimaries
            )
            preEnc.setComputePipelineState(prePipeline)
            preEnc.setTexture(yTex, index: 0)
            preEnc.setTexture(uvTex, index: 1)
            preEnc.setTexture(srcTex, index: 2)
            preEnc.setBytes(&preU, length: MemoryLayout<MetalEnhanceUniforms>.size, index: 0)
            dispatch2D(encoder: preEnc, pipeline: prePipeline, width: width, height: height)
            preEnc.endEncoding()
            return srcTex
        }
        if isBGRA, let textureCache {
            return makeTexture(from: sourceBuffer, pixelFormat: .bgra8Unorm, plane: 0, cache: textureCache)
        }
        return nil
    }

    func encodeAnime4KPass(
        commandBuffer: MTLCommandBuffer,
        inputTexture: MTLTexture,
        width: Int,
        height: Int,
        isHDR: Bool,
        tier: Anime4KQualityTier,
        strength: VideoEnhancementStrength,
        compareMode: VideoEnhancementCompareMode,
        splitX: Float = 0.5
    ) -> MTLTexture? {
        guard tier == .fast || tier == .full,
              let clampPipeline = anime4KClampGradPipeline,
              let refinePipeline = anime4KRefinePipeline,
              let gradTex = anime4KGradTex,
              let texA = anime4KTexA,
              let texB = anime4KTexB else {
            return nil
        }

        let m = strength.multiplier
        var uniforms = MetalAnime4KUniforms(
            strength: min(1.65, max(0.45, 1.08 * m)),
            thinStrength: tier == .full ? min(1.55, max(0.35, 0.92 * m)) : 0.0,
            darkenStrength: min(1.45, max(0.25, 0.82 * m)),
            noiseDeadzone: isHDR ? 0.013 : 0.016,
            isHDR: isHDR ? 1 : 0,
            clampLimit: isHDR ? 16.0 : 1.0,
            compareMode: compareMode == .split ? 1 : 0,
            splitX: splitX
        )

        guard let enc1 = commandBuffer.makeComputeCommandEncoder() else { return nil }
        enc1.setComputePipelineState(clampPipeline)
        enc1.setTexture(inputTexture, index: 0)
        enc1.setTexture(gradTex, index: 1)
        enc1.setTexture(texA, index: 2)
        enc1.setBytes(&uniforms, length: MemoryLayout<MetalAnime4KUniforms>.size, index: 0)
        dispatch2D(encoder: enc1, pipeline: clampPipeline, width: width, height: height)
        enc1.endEncoding()

        var workingInput: MTLTexture = texA
        var finalOutput: MTLTexture = texB

        if tier == .full,
           let thinPipeline = anime4KThinPipeline,
           let enc2 = commandBuffer.makeComputeCommandEncoder() {
            enc2.setComputePipelineState(thinPipeline)
            enc2.setTexture(texA, index: 0)
            enc2.setTexture(gradTex, index: 1)
            enc2.setTexture(texB, index: 2)
            enc2.setBytes(&uniforms, length: MemoryLayout<MetalAnime4KUniforms>.size, index: 0)
            dispatch2D(encoder: enc2, pipeline: thinPipeline, width: width, height: height)
            enc2.endEncoding()
            workingInput = texB
            finalOutput = texA
        }

        guard let enc3 = commandBuffer.makeComputeCommandEncoder() else { return nil }
        enc3.setComputePipelineState(refinePipeline)
        enc3.setTexture(workingInput, index: 0)
        enc3.setTexture(gradTex, index: 1)
        enc3.setTexture(inputTexture, index: 2)
        enc3.setTexture(finalOutput, index: 3)
        enc3.setBytes(&uniforms, length: MemoryLayout<MetalAnime4KUniforms>.size, index: 0)
        dispatch2D(encoder: enc3, pipeline: refinePipeline, width: width, height: height)
        enc3.endEncoding()

        return finalOutput
    }

    /// 高帧补帧+MetalFX超分并发时，先在源尺寸上运行 Anime4K（显存降 ~75%、GPU降 ~3.8×）再交给 MetalFX 放大
    func applyPreUpscaleAnime4KIfBeneficial(
        commandBuffer: MTLCommandBuffer,
        upscaleInputTexture: MTLTexture,
        width: Int,
        height: Int,
        isHDR: Bool,
        outputFPS: Double,
        preset: VideoEnhancementPreset,
        compareMode: VideoEnhancementCompareMode,
        animeTier: Anime4KQualityTier,
        strength: VideoEnhancementStrength
    ) -> (texture: MTLTexture, applied: Bool) {
        guard outputFPS > 32.0,
              preset == .animeLineArt,
              compareMode != .original,
              animeTier == .fast || animeTier == .full,
              let device else {
            return (upscaleInputTexture, false)
        }
        ensureAnime4KTextures(device: device, width: width, height: height, isHDR: isHDR, needsSourceCopy: false)
        if let aOut = encodeAnime4KPass(
            commandBuffer: commandBuffer,
            inputTexture: upscaleInputTexture,
            width: width,
            height: height,
            isHDR: isHDR,
            tier: animeTier,
            strength: strength,
            compareMode: compareMode
        ) {
            return (aOut, true)
        }
        return (upscaleInputTexture, false)
    }

    func applyAnime4KIfNeeded(
        commandBuffer: MTLCommandBuffer,
        sourceBuffer: CVPixelBuffer,
        renderedBGRAInput: inout MTLTexture?,
        uniforms: inout MetalEnhanceUniforms,
        nextLabel: inout String,
        outDimsApplied: (width: Int, height: Int)?,
        spatialUpscalerTag: String? = nil,
        preUpscaleAnime4KApplied: Bool = false,
        srcW: Int,
        srcH: Int,
        yuvFormats: (y: MTLPixelFormat, uv: MTLPixelFormat, isVideoRange: UInt32)?,
        isBGRA: Bool,
        isDrawableEDR: Bool,
        isVideoRange: UInt32,
        colorMatrix: UInt32,
        colorPrimaries: UInt32,
        transferMode: UInt32,
        resolvedOutputEDR: UInt32,
        clampedHeadroom: Float,
        preset: VideoEnhancementPreset,
        compareMode: VideoEnhancementCompareMode,
        isPassthroughDraw: Bool,
        animeTier: Anime4KQualityTier,
        strength: VideoEnhancementStrength
    ) {
        guard !isPassthroughDraw,
              preset == .animeLineArt,
              compareMode != .original,
              animeTier == .fast || animeTier == .full else {
            return
        }
        if preUpscaleAnime4KApplied {
            uniforms = makeUniforms(
                params: VideoEnhancementPlanner.parameters(for: .off, strength: .standard),
                isVideoRange: 0,
                colorMatrix: colorMatrix,
                compareUniform: isDrawableEDR ? 4 : 2,
                transferMode: 0,
                outputEDR: resolvedOutputEDR,
                edrHeadroom: clampedHeadroom,
                colorPrimaries: colorPrimaries
            )
            let upscalerPrefix = spatialUpscalerTag.map { "\($0)+" } ?? ""
            nextLabel = outDimsApplied.map { "\(upscalerPrefix)\(animeTier.badgeLabel) \(srcW)×\(srcH)→\($0.width)×\($0.height)" }
                ?? "\(animeTier.badgeLabel) \(srcW)×\(srcH)"
            return
        }
        let aW = outDimsApplied?.width ?? srcW
        let aH = outDimsApplied?.height ?? srcH
        guard let aIn = resolveAnime4KInputTexture(
            commandBuffer: commandBuffer,
            sourceBuffer: sourceBuffer,
            existingBGRA: renderedBGRAInput,
            yuvFormats: yuvFormats,
            isBGRA: isBGRA,
            width: aW,
            height: aH,
            isHDR: isDrawableEDR,
            isVideoRange: isVideoRange,
            colorMatrix: colorMatrix,
            colorPrimaries: colorPrimaries,
            transferMode: transferMode,
            outputEDR: resolvedOutputEDR,
            edrHeadroom: clampedHeadroom
        ),
        let aOut = encodeAnime4KPass(
            commandBuffer: commandBuffer,
            inputTexture: aIn,
            width: aW,
            height: aH,
            isHDR: isDrawableEDR,
            tier: animeTier,
            strength: strength,
            compareMode: compareMode
        ) else {
            return
        }
        renderedBGRAInput = aOut
        uniforms = makeUniforms(
            params: VideoEnhancementPlanner.parameters(for: .off, strength: .standard),
            isVideoRange: 0,
            colorMatrix: colorMatrix,
            compareUniform: isDrawableEDR ? 4 : 2,
            transferMode: 0,
            outputEDR: resolvedOutputEDR,
            edrHeadroom: clampedHeadroom,
            colorPrimaries: colorPrimaries
        )
        let upscalerPrefix = spatialUpscalerTag.map { "\($0)+" } ?? ""
        nextLabel = outDimsApplied.map { "\(upscalerPrefix)\(animeTier.badgeLabel) \(srcW)×\(srcH)→\($0.width)×\($0.height)" }
            ?? "\(animeTier.badgeLabel) \(srcW)×\(srcH)"
    }
}
