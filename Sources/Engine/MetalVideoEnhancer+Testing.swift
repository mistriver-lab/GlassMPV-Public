import CoreVideo
import Foundation
import Metal
#if canImport(MetalFX) && !targetEnvironment(simulator)
import MetalFX
#endif
import QuartzCore
import VideoToolbox

extension MetalVideoEnhancer {
    /// 离屏渲染 Flow-Warp 着色器并返回 BGRA8 像素字节（专用于 XCTest 像素级真实运动插值精度回归）
    func renderFlowWarpedOffscreenForTesting(
        prevBuffer: CVPixelBuffer,
        currBuffer: CVPixelBuffer,
        forwardFlowTexture: MTLTexture,
        backwardFlowTexture: MTLTexture,
        phase: Float,
        isSceneCut: Bool = false
    ) -> [UInt8]? {
        guard let device,
              let commandQueue,
              let textureCache,
              let displayFlowWarpYUVRenderPipeline else {
            return nil
        }
        let srcW = CVPixelBufferGetWidth(currBuffer)
        let srcH = CVPixelBufferGetHeight(currBuffer)
        let flowW = forwardFlowTexture.width
        let flowH = forwardFlowTexture.height
        guard srcW >= 2, srcH >= 2, flowW >= 2, flowH >= 2 else { return nil }

        guard let prevFormats = Self.biPlanarMetalFormats(for: CVPixelBufferGetPixelFormatType(prevBuffer)),
              let currFormats = Self.biPlanarMetalFormats(for: CVPixelBufferGetPixelFormatType(currBuffer)) else {
            return nil
        }

        let outDesc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm,
            width: srcW,
            height: srcH,
            mipmapped: false
        )
        outDesc.usage = [.renderTarget, .shaderRead]
        outDesc.storageMode = .shared
        guard let outTex = device.makeTexture(descriptor: outDesc),
              let prevY = makeTexture(from: prevBuffer, pixelFormat: prevFormats.y, plane: 0, cache: textureCache),
              let prevUV = makeTexture(from: prevBuffer, pixelFormat: prevFormats.uv, plane: 1, cache: textureCache),
              let currY = makeTexture(from: currBuffer, pixelFormat: currFormats.y, plane: 0, cache: textureCache),
              let currUV = makeTexture(from: currBuffer, pixelFormat: currFormats.uv, plane: 1, cache: textureCache),
              let commandBuffer = commandQueue.makeCommandBuffer(),
              let midFlowVis = encodeMidpointFlowSplatting(
                  device: device,
                  commandBuffer: commandBuffer,
                  forwardFlow: forwardFlowTexture,
                  backwardFlow: backwardFlowTexture,
                  phase: phase,
                  flowScaleX: 1.0,
                  flowScaleY: 1.0
              ) else {
            return nil
        }

        var warpUniforms = MetalFlowWarpUniforms(
            phase: max(0.0, min(1.0, phase)),
            flowScaleX: 1.0,
            flowScaleY: 1.0,
            flowTexelX: 1.0 / Float(max(1, midFlowVis.width)),
            flowTexelY: 1.0 / Float(max(1, midFlowVis.height)),
            deblurStrength: 0,
            casStrength: 0,
            lineDarken: 0,
            clarityStrength: 0,
            noiseDeadzone: 0,
            isVideoRange: currFormats.isVideoRange,
            colorMatrix: Self.colorMatrixCode(on: currBuffer),
            compareMode: 0,
            splitX: 0.5,
            isSceneCut: isSceneCut ? 1 : 0,
            transferMode: Self.transferModeCode(on: currBuffer),
            outputEDR: 0,
            edrHeadroom: 1.0,
            colorPrimaries: Self.colorPrimariesCode(on: currBuffer)
        )
        var vertexUniforms = MetalDisplayVertexUniforms(scaleX: 1.0, scaleY: 1.0)

        let rpd = MTLRenderPassDescriptor()
        rpd.colorAttachments[0].texture = outTex
        rpd.colorAttachments[0].loadAction = .clear
        rpd.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        rpd.colorAttachments[0].storeAction = .store

        guard let renderEncoder = commandBuffer.makeRenderCommandEncoder(descriptor: rpd) else {
            return nil
        }
        renderEncoder.setRenderPipelineState(displayFlowWarpYUVRenderPipeline)
        renderEncoder.setVertexBytes(&vertexUniforms, length: MemoryLayout<MetalDisplayVertexUniforms>.size, index: 0)
        renderEncoder.setFragmentTexture(prevY, index: 0)
        renderEncoder.setFragmentTexture(prevUV, index: 1)
        renderEncoder.setFragmentTexture(currY, index: 2)
        renderEncoder.setFragmentTexture(currUV, index: 3)
        renderEncoder.setFragmentTexture(midFlowVis, index: 4)
        renderEncoder.setFragmentBytes(&warpUniforms, length: MemoryLayout<MetalFlowWarpUniforms>.size, index: 0)
        renderEncoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        renderEncoder.endEncoding()

        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()

        let bytesPerRow = srcW * 4
        var result = [UInt8](repeating: 0, count: bytesPerRow * srcH)
        result.withUnsafeMutableBytes { rawBuf in
            if let base = rawBuf.baseAddress {
                outTex.getBytes(base, bytesPerRow: bytesPerRow, from: MTLRegionMake2D(0, 0, srcW, srcH), mipmapLevel: 0)
            }
        }
        return result
    }

    /// 离屏渲染 FP16 EDR Flow-Warp 着色器并返回线性 BT.2020 RGBA Float 数组（专用于 10-bit HDR10/EDR 管线自测）
    func renderFlowWarpedEDROffscreenForTesting(
        prevBuffer: CVPixelBuffer,
        currBuffer: CVPixelBuffer,
        forwardFlowTexture: MTLTexture,
        backwardFlowTexture: MTLTexture,
        phase: Float,
        edrHeadroom: Float = 4.0,
        isSceneCut: Bool = false
    ) -> [Float]? {
        guard let device,
              let commandQueue,
              let textureCache,
              let displayFlowWarpYUVRenderPipelineEDR else {
            return nil
        }
        let srcW = CVPixelBufferGetWidth(currBuffer)
        let srcH = CVPixelBufferGetHeight(currBuffer)
        let flowW = forwardFlowTexture.width
        let flowH = forwardFlowTexture.height
        guard srcW >= 2, srcH >= 2, flowW >= 2, flowH >= 2 else { return nil }

        guard let prevFormats = Self.biPlanarMetalFormats(for: CVPixelBufferGetPixelFormatType(prevBuffer)),
              let currFormats = Self.biPlanarMetalFormats(for: CVPixelBufferGetPixelFormatType(currBuffer)) else {
            return nil
        }

        let outDesc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba16Float,
            width: srcW,
            height: srcH,
            mipmapped: false
        )
        outDesc.usage = [.renderTarget, .shaderRead]
        outDesc.storageMode = .shared
        guard let outTex = device.makeTexture(descriptor: outDesc),
              let prevY = makeTexture(from: prevBuffer, pixelFormat: prevFormats.y, plane: 0, cache: textureCache),
              let prevUV = makeTexture(from: prevBuffer, pixelFormat: prevFormats.uv, plane: 1, cache: textureCache),
              let currY = makeTexture(from: currBuffer, pixelFormat: currFormats.y, plane: 0, cache: textureCache),
              let currUV = makeTexture(from: currBuffer, pixelFormat: currFormats.uv, plane: 1, cache: textureCache),
              let commandBuffer = commandQueue.makeCommandBuffer(),
              let midFlowVis = encodeMidpointFlowSplatting(
                  device: device,
                  commandBuffer: commandBuffer,
                  forwardFlow: forwardFlowTexture,
                  backwardFlow: backwardFlowTexture,
                  phase: phase,
                  flowScaleX: 1.0,
                  flowScaleY: 1.0
              ) else {
            return nil
        }

        var warpUniforms = MetalFlowWarpUniforms(
            phase: max(0.0, min(1.0, phase)),
            flowScaleX: 1.0,
            flowScaleY: 1.0,
            flowTexelX: 1.0 / Float(max(1, midFlowVis.width)),
            flowTexelY: 1.0 / Float(max(1, midFlowVis.height)),
            deblurStrength: 0,
            casStrength: 0,
            lineDarken: 0,
            clarityStrength: 0,
            noiseDeadzone: 0,
            isVideoRange: currFormats.isVideoRange,
            colorMatrix: Self.colorMatrixCode(on: currBuffer),
            compareMode: 0,
            splitX: 0.5,
            isSceneCut: isSceneCut ? 1 : 0,
            transferMode: Self.transferModeCode(on: currBuffer),
            outputEDR: 1,
            edrHeadroom: max(1.0, min(edrHeadroom, 8.0)),
            colorPrimaries: Self.colorPrimariesCode(on: currBuffer)
        )
        var vertexUniforms = MetalDisplayVertexUniforms(scaleX: 1.0, scaleY: 1.0)

        let rpd = MTLRenderPassDescriptor()
        rpd.colorAttachments[0].texture = outTex
        rpd.colorAttachments[0].loadAction = .clear
        rpd.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        rpd.colorAttachments[0].storeAction = .store

        guard let renderEncoder = commandBuffer.makeRenderCommandEncoder(descriptor: rpd) else {
            return nil
        }
        renderEncoder.setRenderPipelineState(displayFlowWarpYUVRenderPipelineEDR)
        renderEncoder.setVertexBytes(&vertexUniforms, length: MemoryLayout<MetalDisplayVertexUniforms>.size, index: 0)
        renderEncoder.setFragmentTexture(prevY, index: 0)
        renderEncoder.setFragmentTexture(prevUV, index: 1)
        renderEncoder.setFragmentTexture(currY, index: 2)
        renderEncoder.setFragmentTexture(currUV, index: 3)
        renderEncoder.setFragmentTexture(midFlowVis, index: 4)
        renderEncoder.setFragmentBytes(&warpUniforms, length: MemoryLayout<MetalFlowWarpUniforms>.size, index: 0)
        renderEncoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        renderEncoder.endEncoding()

        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()

        let componentCount = srcW * srcH * 4
        var rawHalf = [UInt16](repeating: 0, count: componentCount)
        let bytesPerRow = srcW * 8
        rawHalf.withUnsafeMutableBytes { rawBuf in
            if let base = rawBuf.baseAddress {
                outTex.getBytes(base, bytesPerRow: bytesPerRow, from: MTLRegionMake2D(0, 0, srcW, srcH), mipmapLevel: 0)
            }
        }

        func halfToFloat(_ h: UInt16) -> Float {
            let sign = UInt32((h >> 15) & 0x1) << 31
            let exp = UInt32((h >> 10) & 0x1F)
            let mant = UInt32(h & 0x3FF)
            let bits: UInt32
            if exp == 0 {
                if mant == 0 {
                    bits = sign
                } else {
                    var m = mant
                    var e: UInt32 = 127 - 14
                    while (m & 0x400) == 0 {
                        m <<= 1
                        e -= 1
                    }
                    m &= 0x3FF
                    bits = sign | (e << 23) | (m << 13)
                }
            } else if exp == 31 {
                bits = sign | 0x7F80_0000 | (mant << 13)
            } else {
                bits = sign | ((exp + (127 - 15)) << 23) | (mant << 13)
            }
            return Float(bitPattern: bits)
        }

        return rawHalf.map(halfToFloat)
    }

    /// 离屏渲染 FP16 线性 HDR 空间超分与感知域 RCAS 管线（专用于 10-bit PQ HDR MetalFX 闭环自测）
    func renderHDRUpscaleOffscreenForTesting(
        sourceBuffer: CVPixelBuffer,
        outWidth: Int,
        outHeight: Int,
        edrHeadroom: Float = 4.0,
        enableRestore: Bool = true,
        useSystemToneMapEDR: Bool = false
    ) -> [Float]? {
        guard let device,
              let commandQueue,
              let textureCache,
              let yuvToLinearEDRPipeline,
              let bicubicHDRPipeline,
              let displayBGRARenderPipelineEDR,
              let yuvFormats = Self.biPlanarMetalFormats(for: CVPixelBufferGetPixelFormatType(sourceBuffer)) else {
            return nil
        }
        let srcW = CVPixelBufferGetWidth(sourceBuffer)
        let srcH = CVPixelBufferGetHeight(sourceBuffer)
        guard srcW >= 16, srcH >= 16, outWidth >= srcW, outHeight >= srcH else { return nil }

        ensureScalerResources(device: device, inW: srcW, inH: srcH, outW: outWidth, outH: outHeight, isHDR: true)
        guard let inHDR = scalerInputTexture,
              let upHDR = scalerOutputTexture else {
            return nil
        }
        let outDesc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba16Float,
            width: outWidth,
            height: outHeight,
            mipmapped: false
        )
        outDesc.usage = [.renderTarget, .shaderRead]
        outDesc.storageMode = .shared

        guard let outTex = device.makeTexture(descriptor: outDesc),
              let yTex = makeTexture(from: sourceBuffer, pixelFormat: yuvFormats.y, plane: 0, cache: textureCache),
              let uvTex = makeTexture(from: sourceBuffer, pixelFormat: yuvFormats.uv, plane: 1, cache: textureCache),
              let commandBuffer = commandQueue.makeCommandBuffer() else {
            return nil
        }

        let colorMatrix = Self.colorMatrixCode(on: sourceBuffer)
        let colorPrimaries = Self.colorPrimariesCode(on: sourceBuffer)
        let transferMode = Self.transferModeCode(on: sourceBuffer)
        let resolvedOutputEDR: UInt32 = (useSystemToneMapEDR && (transferMode == 1 || transferMode == 2)) ? 2 : 1
        let clampedHeadroom = max(1.0, min(edrHeadroom, 8.0))
        let restoreParams = enableRestore
            ? Self.opticalFlowDownsampleRestoreParameters(inputWidth: srcW)
            : VideoEnhancementParameters(
                denoiseStrength: 0,
                denoiseThreshold: 0.028,
                casStrength: 0,
                lineDarken: 0,
                clarityStrength: 0,
                wantsSpatialUpscale: false,
                deblurStrength: 0,
                noiseDeadzone: 0.018
            )

        if let preEnc = commandBuffer.makeComputeCommandEncoder() {
            var preU = makeUniforms(
                params: restoreParams,
                isVideoRange: yuvFormats.isVideoRange,
                colorMatrix: colorMatrix,
                compareUniform: 0,
                transferMode: transferMode,
                outputEDR: resolvedOutputEDR,
                edrHeadroom: clampedHeadroom,
                colorPrimaries: colorPrimaries
            )
            preEnc.setComputePipelineState(yuvToLinearEDRPipeline)
            preEnc.setTexture(yTex, index: 0)
            preEnc.setTexture(uvTex, index: 1)
            preEnc.setTexture(inHDR, index: 2)
            preEnc.setBytes(&preU, length: MemoryLayout<MetalEnhanceUniforms>.size, index: 0)
            dispatch2D(encoder: preEnc, pipeline: yuvToLinearEDRPipeline, width: srcW, height: srcH)
            preEnc.endEncoding()
        }

        if let upEnc = commandBuffer.makeComputeCommandEncoder() {
            upEnc.setComputePipelineState(bicubicHDRPipeline)
            upEnc.setTexture(inHDR, index: 0)
            upEnc.setTexture(upHDR, index: 1)
            dispatch2D(encoder: upEnc, pipeline: bicubicHDRPipeline, width: outWidth, height: outHeight)
            upEnc.endEncoding()
        }

        var fragU = makeUniforms(
            params: restoreParams,
            isVideoRange: 0,
            colorMatrix: colorMatrix,
            compareUniform: 4,
            transferMode: 0,
            outputEDR: resolvedOutputEDR,
            edrHeadroom: clampedHeadroom,
            colorPrimaries: colorPrimaries
        )
        var vertU = MetalDisplayVertexUniforms(scaleX: 1.0, scaleY: 1.0)
        let rpd = MTLRenderPassDescriptor()
        rpd.colorAttachments[0].texture = outTex
        rpd.colorAttachments[0].loadAction = .clear
        rpd.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        rpd.colorAttachments[0].storeAction = .store
        guard let rEnc = commandBuffer.makeRenderCommandEncoder(descriptor: rpd) else {
            return nil
        }
        rEnc.setRenderPipelineState(displayBGRARenderPipelineEDR)
        rEnc.setVertexBytes(&vertU, length: MemoryLayout<MetalDisplayVertexUniforms>.size, index: 0)
        rEnc.setFragmentTexture(upHDR, index: 0)
        rEnc.setFragmentBytes(&fragU, length: MemoryLayout<MetalEnhanceUniforms>.size, index: 0)
        rEnc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        rEnc.endEncoding()

        let t0 = CACurrentMediaTime()
        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()
        let wallMs = (CACurrentMediaTime() - t0) * 1000.0
        if commandBuffer.gpuEndTime > commandBuffer.gpuStartTime {
            lastOffscreenGPUMs = (commandBuffer.gpuEndTime - commandBuffer.gpuStartTime) * 1000.0
        } else {
            lastOffscreenGPUMs = wallMs
        }

        let halfCount = outWidth * outHeight * 4
        var rawHalfs = [UInt16](repeating: 0, count: halfCount)
        rawHalfs.withUnsafeMutableBytes { ptr in
            if let base = ptr.baseAddress {
                outTex.getBytes(base, bytesPerRow: outWidth * 8, from: MTLRegionMake2D(0, 0, outWidth, outHeight), mipmapLevel: 0)
            }
        }
        return rawHalfs.map { FlowVectorCalibrator.decodeFloat16($0) }
    }

    /// 离屏渲染感知域 HDR RCAS + 无光流 4K 静区高频纹理注入管线（专用于 120fps 清晰度与运动区零重影闭环自测）
    func renderDetailAssistedHDROffscreenForTesting(
        sourceBuffer: CVPixelBuffer,
        prevRawBuffer: CVPixelBuffer,
        currRawBuffer: CVPixelBuffer,
        phase: Float = 0.5,
        outWidth: Int,
        outHeight: Int,
        detailStrength: Float = 0.82,
        edrHeadroom: Float = 4.0
    ) -> [Float]? {
        guard let device,
              let commandQueue,
              let textureCache,
              let yuvToLinearEDRPipeline,
              let bicubicHDRPipeline,
              let displayBGRADetailRenderPipelineEDR,
              let yuvFormats = Self.biPlanarMetalFormats(for: CVPixelBufferGetPixelFormatType(sourceBuffer)),
              let rawPrevFormats = Self.biPlanarMetalFormats(for: CVPixelBufferGetPixelFormatType(prevRawBuffer)),
              let rawCurrFormats = Self.biPlanarMetalFormats(for: CVPixelBufferGetPixelFormatType(currRawBuffer)) else {
            return nil
        }
        let srcW = CVPixelBufferGetWidth(sourceBuffer)
        let srcH = CVPixelBufferGetHeight(sourceBuffer)
        guard srcW >= 16, srcH >= 16, outWidth >= srcW, outHeight >= srcH else { return nil }

        ensureScalerResources(device: device, inW: srcW, inH: srcH, outW: outWidth, outH: outHeight, isHDR: true)
        guard let inHDR = scalerInputTexture,
              let upHDR = scalerOutputTexture else {
            return nil
        }
        let outDesc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba16Float,
            width: outWidth,
            height: outHeight,
            mipmapped: false
        )
        outDesc.usage = [.renderTarget, .shaderRead]
        outDesc.storageMode = .shared

        guard let outTex = device.makeTexture(descriptor: outDesc),
              let yTex = makeTexture(from: sourceBuffer, pixelFormat: yuvFormats.y, plane: 0, cache: textureCache),
              let uvTex = makeTexture(from: sourceBuffer, pixelFormat: yuvFormats.uv, plane: 1, cache: textureCache),
              let prevRawYTex = makeTexture(from: prevRawBuffer, pixelFormat: rawPrevFormats.y, plane: 0, cache: textureCache),
              let currRawYTex = makeTexture(from: currRawBuffer, pixelFormat: rawCurrFormats.y, plane: 0, cache: textureCache),
              let commandBuffer = commandQueue.makeCommandBuffer() else {
            return nil
        }

        let colorMatrix = Self.colorMatrixCode(on: sourceBuffer)
        let colorPrimaries = Self.colorPrimariesCode(on: sourceBuffer)
        let transferMode = Self.transferModeCode(on: sourceBuffer)
        let clampedHeadroom = max(1.0, min(edrHeadroom, 8.0))
        let restoreParams = Self.opticalFlowDownsampleRestoreParameters(inputWidth: 1280)

        if let preEnc = commandBuffer.makeComputeCommandEncoder() {
            var preU = makeUniforms(
                params: restoreParams,
                isVideoRange: yuvFormats.isVideoRange,
                colorMatrix: colorMatrix,
                compareUniform: 0,
                transferMode: transferMode,
                outputEDR: 1,
                edrHeadroom: clampedHeadroom,
                colorPrimaries: colorPrimaries
            )
            preEnc.setComputePipelineState(yuvToLinearEDRPipeline)
            preEnc.setTexture(yTex, index: 0)
            preEnc.setTexture(uvTex, index: 1)
            preEnc.setTexture(inHDR, index: 2)
            preEnc.setBytes(&preU, length: MemoryLayout<MetalEnhanceUniforms>.size, index: 0)
            dispatch2D(encoder: preEnc, pipeline: yuvToLinearEDRPipeline, width: srcW, height: srcH)
            preEnc.endEncoding()
        }

        if let upEnc = commandBuffer.makeComputeCommandEncoder() {
            upEnc.setComputePipelineState(bicubicHDRPipeline)
            upEnc.setTexture(inHDR, index: 0)
            upEnc.setTexture(upHDR, index: 1)
            dispatch2D(encoder: upEnc, pipeline: bicubicHDRPipeline, width: outWidth, height: outHeight)
            upEnc.endEncoding()
        }

        var fragU = makeUniforms(
            params: restoreParams,
            isVideoRange: 0,
            colorMatrix: colorMatrix,
            compareUniform: 4,
            transferMode: 0,
            outputEDR: 1,
            edrHeadroom: clampedHeadroom,
            detailInjectStrength: detailStrength,
            detailPhase: max(0.0, min(1.0, phase)),
            rawIsVideoRange: rawCurrFormats.isVideoRange,
            rawTransferMode: Self.transferModeCode(on: currRawBuffer)
        )
        var vertU = MetalDisplayVertexUniforms(scaleX: 1.0, scaleY: 1.0)
        let rpd = MTLRenderPassDescriptor()
        rpd.colorAttachments[0].texture = outTex
        rpd.colorAttachments[0].loadAction = .clear
        rpd.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        rpd.colorAttachments[0].storeAction = .store
        guard let rEnc = commandBuffer.makeRenderCommandEncoder(descriptor: rpd) else {
            return nil
        }
        rEnc.setRenderPipelineState(displayBGRADetailRenderPipelineEDR)
        rEnc.setVertexBytes(&vertU, length: MemoryLayout<MetalDisplayVertexUniforms>.size, index: 0)
        rEnc.setFragmentTexture(upHDR, index: 0)
        rEnc.setFragmentTexture(prevRawYTex, index: 1)
        rEnc.setFragmentTexture(currRawYTex, index: 2)
        rEnc.setFragmentBytes(&fragU, length: MemoryLayout<MetalEnhanceUniforms>.size, index: 0)
        rEnc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        rEnc.endEncoding()

        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()

        let halfCount = outWidth * outHeight * 4
        var rawHalfs = [UInt16](repeating: 0, count: halfCount)
        rawHalfs.withUnsafeMutableBytes { ptr in
            if let base = ptr.baseAddress {
                outTex.getBytes(base, bytesPerRow: outWidth * 8, from: MTLRegionMake2D(0, 0, outWidth, outHeight), mipmapLevel: 0)
            }
        }
        return rawHalfs.map { FlowVectorCalibrator.decodeFloat16($0) }
    }
}
