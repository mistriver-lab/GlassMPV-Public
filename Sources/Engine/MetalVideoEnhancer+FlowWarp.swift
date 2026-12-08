import CoreVideo
import Foundation
import Metal
#if canImport(MetalFX) && !targetEnvironment(simulator)
import MetalFX
#endif
import QuartzCore
import VideoToolbox

extension MetalVideoEnhancer {
    /// 零拷贝原生全分辨率双向遮挡感知光流变形直绘：
    /// 使用 ANE 生成的低分辨率双向位移场直接在 GPU 采样前后两帧原始 4K YUV 纹理，零降采样模糊、零中间 4K 分配。
    func renderFlowWarpedToLayerStatus(
        prevBuffer: CVPixelBuffer,
        currBuffer: CVPixelBuffer,
        forwardFlow: CVPixelBuffer,
        backwardFlow: CVPixelBuffer,
        phase: Float,
        flowSignX: Float = 1.0,
        flowSignY: Float = 1.0,
        isNormalizedUV: Bool = false,
        on metalLayer: CAMetalLayer,
        preset: VideoEnhancementPreset,
        strength: VideoEnhancementStrength,
        aspectFill: Bool,
        compareMode: VideoEnhancementCompareMode = .off,
        outputFPS: Double = 120.0,
        thermalState: ProcessInfo.ThermalState = .nominal,
        edrHeadroom: Float = 1.0,
        useSystemToneMapEDR: Bool = false
    ) -> MetalDirectRenderResult {
        guard let textureCache else {
            return .unavailable
        }
        guard let fwdMetalFmt = Self.flowMetalPixelFormat(for: CVPixelBufferGetPixelFormatType(forwardFlow)),
              let bwdMetalFmt = Self.flowMetalPixelFormat(for: CVPixelBufferGetPixelFormatType(backwardFlow)),
              let fwdTex = makeTexture(from: forwardFlow, pixelFormat: fwdMetalFmt, plane: 0, cache: textureCache),
              let bwdTex = makeTexture(from: backwardFlow, pixelFormat: bwdMetalFmt, plane: 0, cache: textureCache) else {
            return .unavailable
        }
        return renderFlowWarpedTexturesToLayerStatus(
            prevBuffer: prevBuffer,
            currBuffer: currBuffer,
            forwardFlowTexture: fwdTex,
            backwardFlowTexture: bwdTex,
            phase: phase,
            flowSignX: flowSignX,
            flowSignY: flowSignY,
            isNormalizedUV: isNormalizedUV,
            isSceneCut: false,
            pipelinePrefix: nil,
            on: metalLayer,
            preset: preset,
            strength: strength,
            aspectFill: aspectFill,
            compareMode: compareMode,
            outputFPS: outputFPS,
            thermalState: thermalState,
            edrHeadroom: edrHeadroom,
            useSystemToneMapEDR: useSystemToneMapEDR
        )
    }

    /// 原生全分辨率双向遮挡感知 GPU 光流变形直绘（直接消费 MetalPyramidOpticalFlowEngine 归一化 UV 位移纹理）
    func renderFlowWarpedToLayerStatus(
        prevBuffer: CVPixelBuffer,
        currBuffer: CVPixelBuffer,
        forwardFlowTexture: MTLTexture,
        backwardFlowTexture: MTLTexture,
        phase: Float,
        isSceneCut: Bool,
        on metalLayer: CAMetalLayer,
        preset: VideoEnhancementPreset,
        strength: VideoEnhancementStrength,
        aspectFill: Bool,
        compareMode: VideoEnhancementCompareMode = .off,
        outputFPS: Double = 120.0,
        thermalState: ProcessInfo.ThermalState = .nominal,
        edrHeadroom: Float = 1.0,
        useSystemToneMapEDR: Bool = false
    ) -> MetalDirectRenderResult {
        renderFlowWarpedTexturesToLayerStatus(
            prevBuffer: prevBuffer,
            currBuffer: currBuffer,
            forwardFlowTexture: forwardFlowTexture,
            backwardFlowTexture: backwardFlowTexture,
            phase: phase,
            flowSignX: 1.0,
            flowSignY: 1.0,
            isNormalizedUV: true,
            isSceneCut: isSceneCut,
            pipelinePrefix: max(CVPixelBufferGetWidth(currBuffer), CVPixelBufferGetHeight(currBuffer)) >= 3000 ? "4K原生GPU光流变形" : "原生GPU光流变形",
            on: metalLayer,
            preset: preset,
            strength: strength,
            aspectFill: aspectFill,
            compareMode: compareMode,
            outputFPS: outputFPS,
            thermalState: thermalState,
            edrHeadroom: edrHeadroom,
            useSystemToneMapEDR: useSystemToneMapEDR
        )
    }

    private func ensureFlowSplatSlot(device: MTLDevice, width: Int, height: Int) -> FlowSplatSlot? {
        let splatW = max(16, min(256, width))
        let splatH = max(16, min(144, height))
        if splatSlots.count == 4,
           let first = splatSlots.first,
           first.width == splatW,
           first.height == splatH {
            let slot = splatSlots[splatSlotCursor % 4]
            splatSlotCursor &+= 1
            return slot
        }
        splatSlots.removeAll()
        let count = splatW * splatH
        let byteCount = count * MemoryLayout<UInt32>.size
        for _ in 0..<4 {
            let desc = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: .rgba16Float,
                width: splatW,
                height: splatH,
                mipmapped: false
            )
            desc.usage = [.shaderRead, .shaderWrite]
            desc.storageMode = .private
            guard let z0 = device.makeBuffer(length: byteCount, options: .storageModePrivate),
                  let z1 = device.makeBuffer(length: byteCount, options: .storageModePrivate),
                  let midTex = device.makeTexture(descriptor: desc) else {
                splatSlots.removeAll()
                return nil
            }
            splatSlots.append(
                FlowSplatSlot(
                    width: splatW,
                    height: splatH,
                    splatZ0: z0,
                    splatZ1: z1,
                    midFlowVisTexture: midTex
                )
            )
        }
        splatSlotCursor = 1
        return splatSlots[0]
    }

    private func encodeMidpointFlowSplatting(
        device: MTLDevice,
        commandBuffer: MTLCommandBuffer,
        forwardFlow fwdTex: MTLTexture,
        backwardFlow bwdTex: MTLTexture,
        phase: Float,
        flowScaleX: Float,
        flowScaleY: Float
    ) -> MTLTexture? {
        guard let clearPipeline = clearSplatBuffersPipeline,
              let splatPipeline = splatFlowToMidpointPipeline,
              let resolvePipeline = resolveMidpointFlowPipeline,
              let slot = ensureFlowSplatSlot(device: device, width: fwdTex.width, height: fwdTex.height) else {
            return nil
        }

        var u = MetalFlowSplatUniforms(
            flowWidth: UInt32(slot.width),
            flowHeight: UInt32(slot.height),
            phase: max(0.0, min(1.0, phase)),
            flowScaleX: flowScaleX,
            flowScaleY: flowScaleY
        )

        let total = slot.width * slot.height
        if let enc = commandBuffer.makeComputeCommandEncoder() {
            enc.setComputePipelineState(clearPipeline)
            enc.setBuffer(slot.splatZ0, offset: 0, index: 0)
            enc.setBuffer(slot.splatZ1, offset: 0, index: 1)
            enc.setBytes(&u, length: MemoryLayout<MetalFlowSplatUniforms>.size, index: 2)
            let tgW = max(1, min(256, clearPipeline.maxTotalThreadsPerThreadgroup))
            enc.dispatchThreadgroups(
                MTLSize(width: (total + tgW - 1) / tgW, height: 1, depth: 1),
                threadsPerThreadgroup: MTLSize(width: tgW, height: 1, depth: 1)
            )
            enc.endEncoding()
        }

        if let enc = commandBuffer.makeComputeCommandEncoder() {
            enc.setComputePipelineState(splatPipeline)
            enc.setTexture(fwdTex, index: 0)
            enc.setTexture(bwdTex, index: 1)
            enc.setBuffer(slot.splatZ0, offset: 0, index: 0)
            enc.setBuffer(slot.splatZ1, offset: 0, index: 1)
            enc.setBytes(&u, length: MemoryLayout<MetalFlowSplatUniforms>.size, index: 2)
            dispatch2D(encoder: enc, pipeline: splatPipeline, width: slot.width, height: slot.height)
            enc.endEncoding()
        }

        if let enc = commandBuffer.makeComputeCommandEncoder() {
            enc.setComputePipelineState(resolvePipeline)
            enc.setTexture(fwdTex, index: 0)
            enc.setTexture(bwdTex, index: 1)
            enc.setBuffer(slot.splatZ0, offset: 0, index: 0)
            enc.setBuffer(slot.splatZ1, offset: 0, index: 1)
            enc.setTexture(slot.midFlowVisTexture, index: 2)
            enc.setBytes(&u, length: MemoryLayout<MetalFlowSplatUniforms>.size, index: 2)
            dispatch2D(encoder: enc, pipeline: resolvePipeline, width: slot.width, height: slot.height)
            enc.endEncoding()
        }

        return slot.midFlowVisTexture
    }

    private func renderFlowWarpedTexturesToLayerStatus(
        prevBuffer: CVPixelBuffer,
        currBuffer: CVPixelBuffer,
        forwardFlowTexture fwdTex: MTLTexture,
        backwardFlowTexture bwdTex: MTLTexture,
        phase: Float,
        flowSignX: Float,
        flowSignY: Float,
        isNormalizedUV: Bool,
        isSceneCut: Bool,
        pipelinePrefix: String?,
        on metalLayer: CAMetalLayer,
        preset: VideoEnhancementPreset,
        strength: VideoEnhancementStrength,
        aspectFill: Bool,
        compareMode: VideoEnhancementCompareMode,
        outputFPS: Double,
        thermalState: ProcessInfo.ThermalState,
        edrHeadroom: Float = 1.0,
        useSystemToneMapEDR: Bool = false
    ) -> MetalDirectRenderResult {
        _ = outputFPS
        _ = thermalState
        guard let device,
              let commandQueue,
              let textureCache else {
            return .unavailable
        }

        let prevFmt = CVPixelBufferGetPixelFormatType(prevBuffer)
        let currFmt = CVPixelBufferGetPixelFormatType(currBuffer)
        guard let prevFormats = Self.biPlanarMetalFormats(for: prevFmt),
              let currFormats = Self.biPlanarMetalFormats(for: currFmt) else {
            return .unavailable
        }

        let srcW = CVPixelBufferGetWidth(currBuffer)
        let srcH = CVPixelBufferGetHeight(currBuffer)
        let flowW = fwdTex.width
        let flowH = fwdTex.height
        guard srcW >= 2, srcH >= 2, flowW >= 2, flowH >= 2 else {
            return .unavailable
        }

        let flowMaxInFlight = Self.recommendedMaxInFlightDrawables(outputFPS: outputFPS, isSpatialUpscale: false, isHUDTransitioning: CACurrentMediaTime() < hudTransitionUntilHostTime)
        guard inFlightCounter.tryAcquire(maxInFlight: flowMaxInFlight) else {
            return .skippedBusy
        }
        var didCommit = false
        defer {
            if !didCommit {
                inFlightCounter.release()
            }
        }

        guard let drawable = metalLayer.nextDrawable() else {
            return .skippedBusy
        }
        let isDrawableEDR = (drawable.texture.pixelFormat == .rgba16Float)
        guard let flowWarpPipeline = isDrawableEDR
            ? displayFlowWarpYUVRenderPipelineEDR
            : displayFlowWarpYUVRenderPipeline else {
            return .unavailable
        }
        guard let commandBuffer = commandQueue.makeCommandBuffer() else {
            return .unavailable
        }

        guard let prevY = makeTexture(from: prevBuffer, pixelFormat: prevFormats.y, plane: 0, cache: textureCache),
              let prevUV = makeTexture(from: prevBuffer, pixelFormat: prevFormats.uv, plane: 1, cache: textureCache),
              let currY = makeTexture(from: currBuffer, pixelFormat: currFormats.y, plane: 0, cache: textureCache),
              let currUV = makeTexture(from: currBuffer, pixelFormat: currFormats.uv, plane: 1, cache: textureCache) else {
            return .unavailable
        }

        let scaleX = flowSignX * (isNormalizedUV ? 1.0 : (1.0 / Float(max(1, flowW))))
        let scaleY = flowSignY * (isNormalizedUV ? 1.0 : (1.0 / Float(max(1, flowH))))
        guard let midFlowVis = encodeMidpointFlowSplatting(
            device: device,
            commandBuffer: commandBuffer,
            forwardFlow: fwdTex,
            backwardFlow: bwdTex,
            phase: phase,
            flowScaleX: scaleX,
            flowScaleY: scaleY
        ) else {
            return .unavailable
        }

        let params = (preset != .off && compareMode != .original)
            ? VideoEnhancementPlanner.parameters(for: preset, strength: strength)
            : VideoEnhancementPlanner.parameters(for: .off, strength: strength)
        let texelW = 1.0 / Float(max(1, midFlowVis.width))
        let texelH = 1.0 / Float(max(1, midFlowVis.height))
        let transferMode = Self.transferModeCode(on: currBuffer)
        let colorPrimaries = Self.colorPrimariesCode(on: currBuffer)
        let resolvedOutputEDR: UInt32 = isDrawableEDR
            ? ((useSystemToneMapEDR && (transferMode == 1 || transferMode == 2)) ? 2 : 1)
            : 0
        var warpUniforms = MetalFlowWarpUniforms(
            phase: max(0.0, min(1.0, phase)),
            flowScaleX: scaleX,
            flowScaleY: scaleY,
            flowTexelX: texelW,
            flowTexelY: texelH,
            deblurStrength: params.deblurStrength,
            casStrength: params.casStrength,
            lineDarken: params.lineDarken,
            clarityStrength: params.clarityStrength,
            noiseDeadzone: params.noiseDeadzone,
            isVideoRange: currFormats.isVideoRange,
            colorMatrix: Self.colorMatrixCode(on: currBuffer),
            compareMode: compareMode.uniformValue,
            splitX: 0.5,
            isSceneCut: isSceneCut ? 1 : 0,
            transferMode: transferMode,
            outputEDR: resolvedOutputEDR,
            edrHeadroom: max(1.0, min(edrHeadroom, 8.0)),
            colorPrimaries: colorPrimaries
        )

        let scaleVec = Self.aspectVertexScale(
            videoWidth: srcW,
            videoHeight: srcH,
            drawableWidth: drawable.texture.width,
            drawableHeight: drawable.texture.height,
            aspectFill: aspectFill
        )
        var vertexUniforms = MetalDisplayVertexUniforms(scaleX: scaleVec.x, scaleY: scaleVec.y)

        let rpd = MTLRenderPassDescriptor()
        rpd.colorAttachments[0].texture = drawable.texture
        rpd.colorAttachments[0].loadAction = aspectFill ? .dontCare : .clear
        rpd.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        rpd.colorAttachments[0].storeAction = .store

        guard let renderEncoder = commandBuffer.makeRenderCommandEncoder(descriptor: rpd) else {
            return .unavailable
        }

        renderEncoder.setRenderPipelineState(flowWarpPipeline)
        renderEncoder.setVertexBytes(&vertexUniforms, length: MemoryLayout<MetalDisplayVertexUniforms>.size, index: 0)
        renderEncoder.setFragmentTexture(prevY, index: 0)
        renderEncoder.setFragmentTexture(prevUV, index: 1)
        renderEncoder.setFragmentTexture(currY, index: 2)
        renderEncoder.setFragmentTexture(currUV, index: 3)
        renderEncoder.setFragmentTexture(midFlowVis, index: 4)
        renderEncoder.setFragmentBytes(&warpUniforms, length: MemoryLayout<MetalFlowWarpUniforms>.size, index: 0)
        renderEncoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        renderEncoder.endEncoding()

        let commitHost = CACurrentMediaTime()
        let tracker = gpuTimingTracker
        let counter = inFlightCounter
        commandBuffer.addCompletedHandler { cb in
            counter.release()
            tracker.record(gpuStart: cb.gpuStartTime, gpuEnd: cb.gpuEndTime, fallbackStart: commitHost)
        }
        commandBuffer.present(drawable)
        didCommit = true
        commandBuffer.commit()

        let defaultPrefix = max(srcW, srcH) >= 3000 ? "4K原生光流变形" : "原生光流变形"
        let resolvedPrefix = (pipelinePrefix ?? defaultPrefix) + (isDrawableEDR ? "·EDR" : "")
        activePipelineLabel = preset != .off && compareMode != .original
            ? "\(resolvedPrefix)·\(preset.rawValue) \(srcW)×\(srcH)"
            : "\(resolvedPrefix) \(srcW)×\(srcH)"
        enhancedFrameCount += 1
        let snapMs = gpuTimingTracker.snapshotAverageMs()
        if snapMs > 0 {
            averageProcessMs = snapMs
        }
        if enhancedFrameCount % 12 == 0 {
            CVMetalTextureCacheFlush(textureCache, 0)
        }
        return .rendered
    }
}
