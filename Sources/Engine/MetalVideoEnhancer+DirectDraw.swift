import CoreVideo
import Foundation
import Metal

extension MetalVideoEnhancer {
    func applyDirectDraw4KGateIfNeeded(
        renderedBGRAInput: MTLTexture?,
        isPassthroughDraw: Bool,
        compareMode: VideoEnhancementCompareMode,
        params: VideoEnhancementParameters,
        preset: VideoEnhancementPreset,
        srcW: Int,
        srcH: Int,
        outputFPS: Double,
        uniforms: inout MetalEnhanceUniforms
    ) -> Bool {
        guard renderedBGRAInput == nil, !isPassthroughDraw, compareMode != .original else {
            return false
        }
        let resolved = VideoEnhancementPlanner.effectiveDirectDrawParameters(
            base: params,
            preset: preset,
            inputWidth: srcW,
            inputHeight: srcH,
            outputFPS: outputFPS
        )
        guard resolved.is4KGatedDirectDraw else { return false }
        uniforms.casStrength = resolved.params.casStrength
        uniforms.lineDarken = resolved.params.lineDarken
        uniforms.clarityStrength = resolved.params.clarityStrength
        uniforms.deblurStrength = resolved.params.deblurStrength
        return true
    }

    func resolveDirectDrawPipelineLabel(
        wantsAutoMetalFX: Bool,
        compareMode: VideoEnhancementCompareMode,
        useHighFPSNeutralCubic: Bool,
        isPassthroughDraw: Bool,
        is4KGatedDirectDraw: Bool,
        preset: VideoEnhancementPreset,
        upscaleBudget: (allowSpatialUpscale: Bool, maxLongSide: Int, maxShortSide: Int),
        params: VideoEnhancementParameters,
        srcW: Int,
        srcH: Int
    ) -> String {
        if wantsAutoMetalFX && compareMode != .original {
            return "原画高刷·超清直绘 \(srcW)×\(srcH)"
        } else if useHighFPSNeutralCubic {
            return "原画高刷直绘 \(srcW)×\(srcH)"
        } else if isPassthroughDraw {
            return preset == .off ? "原画直绘 \(srcW)×\(srcH)" : "原画对比 \(srcW)×\(srcH)"
        } else if is4KGatedDirectDraw {
            return "4K原生护航直绘 \(srcW)×\(srcH)"
        } else if params.wantsSpatialUpscale && !upscaleBudget.allowSpatialUpscale {
            return "直绘 \(srcW)×\(srcH)"
        } else {
            return "\(preset.rawValue)直绘 \(srcW)×\(srcH)"
        }
    }

    func registerYUVDetailPipelines(
        device: MTLDevice,
        library: MTLLibrary,
        vertexFn: MTLFunction
    ) throws {
        if let yuvDetailFrag = library.makeFunction(name: "displayEnhanceYUVWithDetailFragment") {
            let desc = MTLRenderPipelineDescriptor()
            desc.vertexFunction = vertexFn
            desc.fragmentFunction = yuvDetailFrag
            desc.colorAttachments[0].pixelFormat = .bgra8Unorm
            self.displayYUVDetailRenderPipeline = try device.makeRenderPipelineState(descriptor: desc)

            desc.colorAttachments[0].pixelFormat = .rgba16Float
            self.displayYUVDetailRenderPipelineEDR = try device.makeRenderPipelineState(descriptor: desc)
        }
    }

    func encodeBGRAOutputDraw(
        renderEncoder: MTLRenderCommandEncoder,
        bgraPipeline: MTLRenderPipelineState,
        isDrawableEDR: Bool,
        compareMode: VideoEnhancementCompareMode,
        preset: VideoEnhancementPreset,
        wantsAutoMetalFX: Bool,
        bgraTex: MTLTexture,
        detailPrevRawBuffer: CVPixelBuffer?,
        detailCurrRawBuffer: CVPixelBuffer?,
        detailPhase: Float,
        textureCache: CVMetalTextureCache,
        vertexUniforms: inout MetalDisplayVertexUniforms,
        uniforms: inout MetalEnhanceUniforms
    ) {
        let detailPipeline = isDrawableEDR ? displayBGRADetailRenderPipelineEDR : displayBGRADetailRenderPipeline
        if compareMode != .original,
           (preset != .off || wantsAutoMetalFX),
           let detailPipeline,
           let prevRaw = detailPrevRawBuffer,
           let currRaw = detailCurrRawBuffer,
           let prevRawFmts = Self.biPlanarMetalFormats(for: CVPixelBufferGetPixelFormatType(prevRaw)),
           let currRawFmts = Self.biPlanarMetalFormats(for: CVPixelBufferGetPixelFormatType(currRaw)),
           let prevRawY = makeTexture(from: prevRaw, pixelFormat: prevRawFmts.y, plane: 0, cache: textureCache),
           let currRawY = makeTexture(from: currRaw, pixelFormat: currRawFmts.y, plane: 0, cache: textureCache) {
            uniforms.detailInjectStrength = 0.55
            uniforms.detailPhase = max(0.0, min(1.0, detailPhase))
            uniforms.rawIsVideoRange = currRawFmts.isVideoRange
            uniforms.rawTransferMode = Self.transferModeCode(on: currRaw)
            renderEncoder.setRenderPipelineState(detailPipeline)
            renderEncoder.setVertexBytes(&vertexUniforms, length: MemoryLayout<MetalDisplayVertexUniforms>.size, index: 0)
            renderEncoder.setFragmentTexture(bgraTex, index: 0)
            renderEncoder.setFragmentTexture(prevRawY, index: 1)
            renderEncoder.setFragmentTexture(currRawY, index: 2)
            renderEncoder.setFragmentBytes(&uniforms, length: MemoryLayout<MetalEnhanceUniforms>.size, index: 0)
            renderEncoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        } else {
            renderEncoder.setRenderPipelineState(bgraPipeline)
            renderEncoder.setVertexBytes(&vertexUniforms, length: MemoryLayout<MetalDisplayVertexUniforms>.size, index: 0)
            renderEncoder.setFragmentTexture(bgraTex, index: 0)
            renderEncoder.setFragmentBytes(&uniforms, length: MemoryLayout<MetalEnhanceUniforms>.size, index: 0)
            renderEncoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        }
    }

    func encodeYUVDirectDraw(
        renderEncoder: MTLRenderCommandEncoder,
        yuvPipeline: MTLRenderPipelineState,
        isDrawableEDR: Bool,
        compareMode: VideoEnhancementCompareMode,
        yTex: MTLTexture,
        uvTex: MTLTexture,
        detailPrevRawBuffer: CVPixelBuffer?,
        detailCurrRawBuffer: CVPixelBuffer?,
        detailPhase: Float,
        transferMode: UInt32,
        colorMatrix: UInt32,
        textureCache: CVMetalTextureCache,
        vertexUniforms: inout MetalDisplayVertexUniforms,
        uniforms: inout MetalEnhanceUniforms
    ) {
        let yuvDetailPipeline = isDrawableEDR ? displayYUVDetailRenderPipelineEDR : displayYUVDetailRenderPipeline
        if compareMode != .original,
           let yuvDetailPipeline,
           let prevRaw = detailPrevRawBuffer,
           let currRaw = detailCurrRawBuffer,
           let prevRawFmts = Self.biPlanarMetalFormats(for: CVPixelBufferGetPixelFormatType(prevRaw)),
           let currRawFmts = Self.biPlanarMetalFormats(for: CVPixelBufferGetPixelFormatType(currRaw)),
           Self.transferModeCode(on: currRaw) == transferMode,
           Self.colorMatrixCode(on: currRaw) == colorMatrix,
           let prevRawY = makeTexture(from: prevRaw, pixelFormat: prevRawFmts.y, plane: 0, cache: textureCache),
           let currRawY = makeTexture(from: currRaw, pixelFormat: currRawFmts.y, plane: 0, cache: textureCache) {
            uniforms.detailInjectStrength = 1.0
            uniforms.detailPhase = max(0.0, min(1.0, detailPhase))
            uniforms.rawIsVideoRange = currRawFmts.isVideoRange
            uniforms.rawTransferMode = Self.transferModeCode(on: currRaw)
            renderEncoder.setRenderPipelineState(yuvDetailPipeline)
            renderEncoder.setVertexBytes(&vertexUniforms, length: MemoryLayout<MetalDisplayVertexUniforms>.size, index: 0)
            renderEncoder.setFragmentTexture(yTex, index: 0)
            renderEncoder.setFragmentTexture(uvTex, index: 1)
            renderEncoder.setFragmentTexture(prevRawY, index: 2)
            renderEncoder.setFragmentTexture(currRawY, index: 3)
            renderEncoder.setFragmentBytes(&uniforms, length: MemoryLayout<MetalEnhanceUniforms>.size, index: 0)
            renderEncoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        } else {
            renderEncoder.setRenderPipelineState(yuvPipeline)
            renderEncoder.setVertexBytes(&vertexUniforms, length: MemoryLayout<MetalDisplayVertexUniforms>.size, index: 0)
            renderEncoder.setFragmentTexture(yTex, index: 0)
            renderEncoder.setFragmentTexture(uvTex, index: 1)
            renderEncoder.setFragmentBytes(&uniforms, length: MemoryLayout<MetalEnhanceUniforms>.size, index: 0)
            renderEncoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        }
    }
}
