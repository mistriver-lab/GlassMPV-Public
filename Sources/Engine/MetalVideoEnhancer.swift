import CoreVideo
import Foundation
import Metal
#if canImport(MetalFX) && !targetEnvironment(simulator)
import MetalFX
#endif
import QuartzCore
import VideoToolbox

struct MetalEnhanceUniforms {
    var deblurStrength: Float
    var casStrength: Float
    var lineDarken: Float
    var clarityStrength: Float
    var noiseDeadzone: Float
    var isVideoRange: UInt32
    var colorMatrix: UInt32
    var compareMode: UInt32
    var splitX: Float
    var transferMode: UInt32
    var outputEDR: UInt32
    var edrHeadroom: Float
    var detailInjectStrength: Float
    var detailPhase: Float
    var rawIsVideoRange: UInt32
    var rawTransferMode: UInt32
    var colorPrimaries: UInt32
}

private struct MetalDisplayVertexUniforms {
    var scaleX: Float
    var scaleY: Float
}

private struct MetalFlowWarpUniforms {
    var phase: Float
    var flowScaleX: Float
    var flowScaleY: Float
    var flowTexelX: Float
    var flowTexelY: Float
    var deblurStrength: Float
    var casStrength: Float
    var lineDarken: Float
    var clarityStrength: Float
    var noiseDeadzone: Float
    var isVideoRange: UInt32
    var colorMatrix: UInt32
    var compareMode: UInt32
    var splitX: Float
    var isSceneCut: UInt32
    var transferMode: UInt32
    var outputEDR: UInt32
    var edrHeadroom: Float
    var colorPrimaries: UInt32
}

private struct MetalFlowSplatUniforms {
    var flowWidth: UInt32
    var flowHeight: UInt32
    var phase: Float
    var flowScaleX: Float
    var flowScaleY: Float
}

private struct FlowSplatSlot {
    let width: Int
    let height: Int
    let splatZ0: MTLBuffer
    let splatZ1: MTLBuffer
    let midFlowVisTexture: MTLTexture
}

enum MetalDirectRenderResult: Equatable, Sendable {
    case rendered
    case skippedBusy
    case unavailable
}

private final class MetalInFlightCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var inFlightCount: Int = 0

    func tryAcquire(maxInFlight: Int) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard inFlightCount < max(1, maxInFlight) else {
            return false
        }
        inFlightCount += 1
        return true
    }

    func release() {
        lock.lock()
        inFlightCount = max(0, inFlightCount - 1)
        lock.unlock()
    }

    func reset() {
        lock.lock()
        inFlightCount = 0
        lock.unlock()
    }
}

private final class MetalGPUTimingTracker: @unchecked Sendable {
    private let lock = NSLock()
    private var averageMs: Double = 0
    private var count: Int = 0

    func record(gpuStart: CFTimeInterval, gpuEnd: CFTimeInterval, fallbackStart: CFTimeInterval) {
        let rawMs: Double
        if gpuEnd > gpuStart {
            rawMs = (gpuEnd - gpuStart) * 1000.0
        } else {
            rawMs = max(0.05, (CACurrentMediaTime() - fallbackStart) * 1000.0)
        }
        let clamped = max(0.05, min(rawMs, 200.0))
        lock.lock()
        count += 1
        averageMs = (count == 1) ? clamped : (averageMs * 0.85 + clamped * 0.15)
        lock.unlock()
    }

    func snapshotAverageMs() -> Double {
        lock.lock()
        let v = averageMs
        lock.unlock()
        return v
    }

    func reset() {
        lock.lock()
        averageMs = 0
        count = 0
        lock.unlock()
    }
}

/// 零第三方依赖的实时 FP16 Metal + MetalFX GPU 画质增强与零拷贝直绘引擎
@MainActor
final class MetalVideoEnhancer {
    private(set) var activePipelineLabel: String = "关闭"
    private(set) var averageProcessMs: Double = 0
    private(set) var enhancedFrameCount: Int = 0
    private(set) var shaderInitError: String?

    private(set) var lastActiveQualityEnhanceMs: Double = 0
    private(set) var lastActiveQualityPipelineLabel: String = ""

    let device: MTLDevice?
    private let commandQueue: MTLCommandQueue?
    var textureCache: CVMetalTextureCache?
    private let gpuTimingTracker = MetalGPUTimingTracker()
    private var hudTransitionUntilHostTime: CFTimeInterval = 0
    private let inFlightCounter = MetalInFlightCounter()

    private var enhanceLumaPipeline: MTLComputePipelineState?
    private var copyChromaPipeline: MTLComputePipelineState?
    private var enhanceBGRAPipeline: MTLComputePipelineState?
    var yuvToBGRAPipeline: MTLComputePipelineState?
    var yuvToLinearEDRPipeline: MTLComputePipelineState?
    private var bicubicBGRAPipeline: MTLComputePipelineState?
    private var bicubicHDRPipeline: MTLComputePipelineState?
    private var clearSplatBuffersPipeline: MTLComputePipelineState?
    private var splatFlowToMidpointPipeline: MTLComputePipelineState?
    private var resolveMidpointFlowPipeline: MTLComputePipelineState?
    var anime4KClampGradPipeline: MTLComputePipelineState?
    var anime4KThinPipeline: MTLComputePipelineState?
    var anime4KRefinePipeline: MTLComputePipelineState?
    var anime4KTexA: MTLTexture?
    var anime4KTexB: MTLTexture?
    var anime4KGradTex: MTLTexture?
    var anime4KSourceTex: MTLTexture?
    var anime4KTextureSignature: String = ""

    private var displayYUVRenderPipeline: MTLRenderPipelineState?
    private var displayBGRARenderPipeline: MTLRenderPipelineState?
    private var displayBGRADetailRenderPipeline: MTLRenderPipelineState?
    private var displayFlowWarpYUVRenderPipeline: MTLRenderPipelineState?
    private var displayYUVRenderPipelineEDR: MTLRenderPipelineState?
    private var displayBGRARenderPipelineEDR: MTLRenderPipelineState?
    private var displayBGRADetailRenderPipelineEDR: MTLRenderPipelineState?
    private var displayFlowWarpYUVRenderPipelineEDR: MTLRenderPipelineState?

    private var outputPool: CVPixelBufferPool?
    private var outputPoolSignature: String = ""
    private var splatSlots: [FlowSplatSlot] = []
    private var splatSlotCursor: Int = 0

#if canImport(MetalFX) && !targetEnvironment(simulator)
    private var spatialScaler: MTLFXSpatialScaler?
#endif
    private var scalerInputTexture: MTLTexture?
    private var scalerOutputTexture: MTLTexture?
    private var scalerSignature: String = ""
    private var isUsingHardwareMetalFX: Bool = false

    init() {
        let dev = MTLCreateSystemDefaultDevice()
        self.device = dev
        self.commandQueue = dev?.makeCommandQueue()
        if let dev {
            var cache: CVMetalTextureCache?
            CVMetalTextureCacheCreate(kCFAllocatorDefault, nil, dev, nil, &cache)
            self.textureCache = cache
            do {
                let library = try MetalShaderLibrary.loadDefaultLibrary(device: dev)
                if let fn = library.makeFunction(name: "enhanceLuma") {
                    self.enhanceLumaPipeline = try dev.makeComputePipelineState(function: fn)
                }
                if let fn = library.makeFunction(name: "copyChroma") {
                    self.copyChromaPipeline = try dev.makeComputePipelineState(function: fn)
                }
                if let fn = library.makeFunction(name: "enhanceBGRA") {
                    self.enhanceBGRAPipeline = try dev.makeComputePipelineState(function: fn)
                }
                if let fn = library.makeFunction(name: "yuvToBGRAClean") {
                    self.yuvToBGRAPipeline = try dev.makeComputePipelineState(function: fn)
                }
                if let fn = library.makeFunction(name: "yuvToLinearEDRClean") {
                    self.yuvToLinearEDRPipeline = try dev.makeComputePipelineState(function: fn)
                }
                if let fn = library.makeFunction(name: "bicubicUpscaleBGRA") {
                    self.bicubicBGRAPipeline = try dev.makeComputePipelineState(function: fn)
                }
                if let fn = library.makeFunction(name: "bicubicUpscaleHDR") {
                    self.bicubicHDRPipeline = try dev.makeComputePipelineState(function: fn)
                }
                if let fn = library.makeFunction(name: "clearSplatBuffers") {
                    self.clearSplatBuffersPipeline = try dev.makeComputePipelineState(function: fn)
                }
                if let fn = library.makeFunction(name: "splatFlowToMidpoint") {
                    self.splatFlowToMidpointPipeline = try dev.makeComputePipelineState(function: fn)
                }
                if let fn = library.makeFunction(name: "resolveMidpointFlowAndVisibility") {
                    self.resolveMidpointFlowPipeline = try dev.makeComputePipelineState(function: fn)
                }
                try loadAnime4KPipelines(library: library, device: dev)

                if let vertexFn = library.makeFunction(name: "fullscreenQuadVertex") {
                    if let yuvFrag = library.makeFunction(name: "displayEnhanceYUVFragment") {
                        let desc = MTLRenderPipelineDescriptor()
                        desc.vertexFunction = vertexFn
                        desc.fragmentFunction = yuvFrag
                        desc.colorAttachments[0].pixelFormat = .bgra8Unorm
                        self.displayYUVRenderPipeline = try dev.makeRenderPipelineState(descriptor: desc)

                        desc.colorAttachments[0].pixelFormat = .rgba16Float
                        self.displayYUVRenderPipelineEDR = try dev.makeRenderPipelineState(descriptor: desc)
                    }
                    if let bgraFrag = library.makeFunction(name: "displayEnhanceBGRAFragment") {
                        let desc = MTLRenderPipelineDescriptor()
                        desc.vertexFunction = vertexFn
                        desc.fragmentFunction = bgraFrag
                        desc.colorAttachments[0].pixelFormat = .bgra8Unorm
                        self.displayBGRARenderPipeline = try dev.makeRenderPipelineState(descriptor: desc)

                        desc.colorAttachments[0].pixelFormat = .rgba16Float
                        self.displayBGRARenderPipelineEDR = try dev.makeRenderPipelineState(descriptor: desc)
                    }
                    if let bgraDetailFrag = library.makeFunction(name: "displayEnhanceBGRAWithDetailFragment") {
                        let desc = MTLRenderPipelineDescriptor()
                        desc.vertexFunction = vertexFn
                        desc.fragmentFunction = bgraDetailFrag
                        desc.colorAttachments[0].pixelFormat = .bgra8Unorm
                        self.displayBGRADetailRenderPipeline = try dev.makeRenderPipelineState(descriptor: desc)

                        desc.colorAttachments[0].pixelFormat = .rgba16Float
                        self.displayBGRADetailRenderPipelineEDR = try dev.makeRenderPipelineState(descriptor: desc)
                    }
                    if let warpFrag = library.makeFunction(name: "displayFlowWarpYUVFragment") {
                        let desc = MTLRenderPipelineDescriptor()
                        desc.vertexFunction = vertexFn
                        desc.fragmentFunction = warpFrag
                        desc.colorAttachments[0].pixelFormat = .bgra8Unorm
                        self.displayFlowWarpYUVRenderPipeline = try dev.makeRenderPipelineState(descriptor: desc)

                        desc.colorAttachments[0].pixelFormat = .rgba16Float
                        self.displayFlowWarpYUVRenderPipelineEDR = try dev.makeRenderPipelineState(descriptor: desc)
                    }
                }
            } catch {
                self.shaderInitError = error.localizedDescription
                self.enhanceLumaPipeline = nil
                self.copyChromaPipeline = nil
                self.enhanceBGRAPipeline = nil
                self.yuvToBGRAPipeline = nil
                self.yuvToLinearEDRPipeline = nil
                self.bicubicBGRAPipeline = nil
                self.bicubicHDRPipeline = nil
                self.clearSplatBuffersPipeline = nil
                self.splatFlowToMidpointPipeline = nil
                self.resolveMidpointFlowPipeline = nil
                self.displayYUVRenderPipeline = nil
                self.displayBGRARenderPipeline = nil
                self.displayBGRADetailRenderPipeline = nil
                self.displayFlowWarpYUVRenderPipeline = nil
                self.displayYUVRenderPipelineEDR = nil
                self.displayBGRARenderPipelineEDR = nil
                self.displayBGRADetailRenderPipelineEDR = nil
                self.displayFlowWarpYUVRenderPipelineEDR = nil
                resetAnime4KPipelines()
            }
        }
    }

    func reset() {
        if let pool = outputPool {
            CVPixelBufferPoolFlush(pool, .excessBuffers)
        }
        outputPool = nil
        outputPoolSignature = ""
#if canImport(MetalFX) && !targetEnvironment(simulator)
        spatialScaler = nil
#endif
        scalerInputTexture = nil
        scalerOutputTexture = nil
        scalerSignature = ""
        isUsingHardwareMetalFX = false
        releaseAnime4KResources()
        splatSlots.removeAll()
        splatSlotCursor = 0
        activePipelineLabel = "关闭"
        lastActiveQualityPipelineLabel = ""
        averageProcessMs = 0
        lastActiveQualityEnhanceMs = 0
        enhancedFrameCount = 0
        gpuTimingTracker.reset()
        inFlightCounter.reset()
        if let textureCache {
            CVMetalTextureCacheFlush(textureCache, 0)
        }
    }

    /// 计算将原始视频帧铺满或等比嵌入 CAMetalLayer 的顶点缩放系数
    nonisolated static func aspectVertexScale(
        videoWidth: Int,
        videoHeight: Int,
        drawableWidth: Int,
        drawableHeight: Int,
        aspectFill: Bool
    ) -> SIMD2<Float> {
        let vw = Float(max(1, videoWidth))
        let vh = Float(max(1, videoHeight))
        let dw = Float(max(1, drawableWidth))
        let dh = Float(max(1, drawableHeight))
        let videoAspect = vw / vh
        let viewAspect = dw / dh
        if aspectFill {
            if videoAspect > viewAspect {
                return SIMD2<Float>(videoAspect / viewAspect, 1.0)
            }
            return SIMD2<Float>(1.0, viewAspect / videoAspect)
        } else {
            if videoAspect > viewAspect {
                return SIMD2<Float>(1.0, viewAspect / videoAspect)
            }
            return SIMD2<Float>(videoAspect / viewAspect, 1.0)
        }
    }

    /// 判断原画模式下是否对降采样后的光流帧自动启用硬件 MetalFX 空间重建
    nonisolated static func shouldAutoMetalFXUpscaleOpticalFlow(
        preset: VideoEnhancementPreset,
        allowPassthrough: Bool,
        isDownsampledOpticalFlow: Bool,
        thermalState: ProcessInfo.ThermalState,
        outputFPS: Double = 60.0,
        inputWidth: Int = 1280,
        inputHeight: Int = 720
    ) -> Bool {
        _ = thermalState
        _ = outputFPS
        guard preset == .off,
              allowPassthrough,
              isDownsampledOpticalFlow else {
            return false
        }
        // 1080p 横向/纵向达标输出（含 1920×816 超宽屏 4K 降采输出）已达清晰基线，原画模式直走单 Pass 直绘降低发热
        if max(inputWidth, inputHeight) >= 1900 || min(inputWidth, inputHeight) >= 1000 {
            return false
        }
        return true
    }

    func markHUDTransitioning(duration: CFTimeInterval = 0.35) {
        hudTransitionUntilHostTime = max(hudTransitionUntilHostTime, CACurrentMediaTime() + duration)
    }

    nonisolated static func recommendedMaxInFlightDrawables(outputFPS: Double, isSpatialUpscale: Bool, isHUDTransitioning: Bool) -> Int {
        _ = (outputFPS, isSpatialUpscale)
        return isHUDTransitioning ? 1 : 3
    }

    /// 根据输入分辨率、屏幕 Drawable 物理像素与输出帧率规划 MetalFX 超分目标尺寸（已取消发热限制）
    nonisolated static func recommendedAutoMetalFXDimensions(
        inputWidth: Int,
        inputHeight: Int,
        drawableWidth: Int,
        drawableHeight: Int,
        outputFPS: Double,
        thermalState: ProcessInfo.ThermalState
    ) -> (width: Int, height: Int)? {
        _ = thermalState
        guard inputWidth >= 64, inputHeight >= 64 else {
            return nil
        }
        let fpsCapLong: Int = outputFPS <= 65.0 ? 3840 : 2560
        let fpsCapShort: Int = outputFPS <= 65.0 ? 2160 : 1440

        let drawLong = max(drawableWidth, drawableHeight)
        let drawShort = min(drawableWidth, drawableHeight)
        let maxLongSide: Int
        let maxShortSide: Int
        if drawLong >= 1280 && drawShort >= 720 {
            maxLongSide = min(fpsCapLong, max(1920, drawLong))
            maxShortSide = min(fpsCapShort, max(1080, drawShort))
        } else {
            maxLongSide = fpsCapLong
            maxShortSide = fpsCapShort
        }

        let isLandscape = inputWidth >= inputHeight
        let capW = isLandscape ? maxLongSide : maxShortSide
        let capH = isLandscape ? maxShortSide : maxLongSide
        let scale = min(2.05, min(Double(capW) / Double(inputWidth), Double(capH) / Double(inputHeight)))
        guard scale >= 1.12 else { return nil }

        let rawW = Int(floor(Double(inputWidth) * scale))
        let rawH = Int(floor(Double(inputHeight) * scale))
        let outW = max(64, rawW - (rawW % 2))
        let outH = max(64, rawH - (rawH % 2))
        guard outW >= inputWidth + 64 || outH >= inputHeight + 64 else { return nil }
        return (outW, outH)
    }

    /// 针对光流降采样帧的轻量无光晕纹理恢复参数（零黑边、不压暗暗部/中灰、增强下采样细节重建）
    nonisolated static func opticalFlowDownsampleRestoreParameters() -> VideoEnhancementParameters {
        VideoEnhancementParameters(
            denoiseStrength: 0,
            denoiseThreshold: 0.028,
            casStrength: 0.44,
            lineDarken: 0.0,
            clarityStrength: 0.0,
            wantsSpatialUpscale: false,
            deblurStrength: 0.30,
            noiseDeadzone: 0.018
        )
    }

    /// 针对光流降采样帧三档纹理恢复参数：clarity 归零彻底消除高刷压暗，720p/810p/1080p 温和恢复防黑边
    nonisolated static func opticalFlowDownsampleRestoreParameters(inputWidth: Int) -> VideoEnhancementParameters {
        if inputWidth <= 1360 {
            return VideoEnhancementParameters(
                denoiseStrength: 0,
                denoiseThreshold: 0.024,
                casStrength: 0.56,
                lineDarken: 0.0,
                clarityStrength: 0.0,
                wantsSpatialUpscale: false,
                deblurStrength: 0.42,
                noiseDeadzone: 0.015
            )
        }
        if inputWidth <= 1520 {
            return VideoEnhancementParameters(
                denoiseStrength: 0,
                denoiseThreshold: 0.026,
                casStrength: 0.50,
                lineDarken: 0.0,
                clarityStrength: 0.0,
                wantsSpatialUpscale: false,
                deblurStrength: 0.36,
                noiseDeadzone: 0.016
            )
        }
        return opticalFlowDownsampleRestoreParameters()
    }

    /// 120fps 或温热 (.fair) 时退为轻量纯 CAS（关闭高开销双尺度 deblur），将渲染 ALU/纹素采样减半并防止 GPU 降频导致 busy 丢帧
    nonisolated static func opticalFlowDownsampleRestoreParameters(
        inputWidth: Int,
        outputFPS: Double,
        thermalState: ProcessInfo.ThermalState
    ) -> VideoEnhancementParameters {
        _ = thermalState
        if outputFPS > 100.0 {
            return VideoEnhancementParameters(
                denoiseStrength: 0,
                denoiseThreshold: 0.024,
                casStrength: inputWidth <= 1360 ? 0.48 : 0.40,
                lineDarken: 0.0,
                clarityStrength: 0.0,
                wantsSpatialUpscale: false,
                deblurStrength: 0.16,
                noiseDeadzone: 0.016
            )
        }
        return opticalFlowDownsampleRestoreParameters(inputWidth: inputWidth)
    }

    nonisolated static func flowMetalPixelFormat(for pixelFormat: OSType) -> MTLPixelFormat? {
        switch pixelFormat {
        case kCVPixelFormatType_TwoComponent16Half:
            return .rg16Float
        case kCVPixelFormatType_TwoComponent32Float:
            return .rg32Float
        default:
            return nil
        }
    }

    nonisolated static func biPlanarMetalFormats(for pixelFormat: OSType) -> (y: MTLPixelFormat, uv: MTLPixelFormat, isVideoRange: UInt32)? {
        switch pixelFormat {
        case kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange:
            return (.r8Unorm, .rg8Unorm, 1)
        case kCVPixelFormatType_420YpCbCr8BiPlanarFullRange:
            return (.r8Unorm, .rg8Unorm, 0)
        case kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange:
            return (.r16Unorm, .rg16Unorm, 1)
        case kCVPixelFormatType_420YpCbCr10BiPlanarFullRange:
            return (.r16Unorm, .rg16Unorm, 0)
        default:
            return nil
        }
    }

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

    /// 零拷贝全异步 FP16 直绘路径：直接由 Fragment Shader 采样解码帧输出至 CAMetalLayer，消除 waitUntilCompleted 与中间像素池拷贝
    func renderToLayer(
        _ sourceBuffer: CVPixelBuffer,
        on metalLayer: CAMetalLayer,
        preset: VideoEnhancementPreset,
        strength: VideoEnhancementStrength,
        aspectFill: Bool,
        compareMode: VideoEnhancementCompareMode = .off,
        outputFPS: Double = 24.0,
        thermalState: ProcessInfo.ThermalState = .nominal,
        allowPassthrough: Bool = false,
        autoOpticalFlowUpscale: Bool = false,
        edrHeadroom: Float = 1.0,
        useSystemToneMapEDR: Bool = false,
        detailPrevRawBuffer: CVPixelBuffer? = nil,
        detailCurrRawBuffer: CVPixelBuffer? = nil,
        detailPhase: Float = 1.0
    ) -> Bool {
        renderToLayerStatus(
            sourceBuffer,
            on: metalLayer,
            preset: preset,
            strength: strength,
            aspectFill: aspectFill,
            compareMode: compareMode,
            outputFPS: outputFPS,
            thermalState: thermalState,
            allowPassthrough: allowPassthrough,
            autoOpticalFlowUpscale: autoOpticalFlowUpscale,
            edrHeadroom: edrHeadroom,
            useSystemToneMapEDR: useSystemToneMapEDR,
            detailPrevRawBuffer: detailPrevRawBuffer,
            detailCurrRawBuffer: detailCurrRawBuffer,
            detailPhase: detailPhase
        ) != .unavailable
    }

    /// 零拷贝全异步 FP16 直绘路径（带三缓冲并发背压状态，防止 120Hz + Liquid Glass 下 `nextDrawable()` 阻塞主线程）
    func renderToLayerStatus(
        _ sourceBuffer: CVPixelBuffer,
        on metalLayer: CAMetalLayer,
        preset: VideoEnhancementPreset,
        strength: VideoEnhancementStrength,
        aspectFill: Bool,
        compareMode: VideoEnhancementCompareMode = .off,
        outputFPS: Double = 24.0,
        thermalState: ProcessInfo.ThermalState = .nominal,
        allowPassthrough: Bool = false,
        autoOpticalFlowUpscale: Bool = false,
        edrHeadroom: Float = 1.0,
        useSystemToneMapEDR: Bool = false,
        detailPrevRawBuffer: CVPixelBuffer? = nil,
        detailCurrRawBuffer: CVPixelBuffer? = nil,
        detailPhase: Float = 1.0
    ) -> MetalDirectRenderResult {
        let isPassthroughDraw = allowPassthrough && (preset == .off || compareMode == .original)
        let useHighFPSNeutralCubic = isPassthroughDraw && preset == .off && compareMode != .original && outputFPS > 65.0
        guard isPassthroughDraw || (preset != .off && compareMode != .original) else {
            activePipelineLabel = compareMode == .original ? "原画对比" : "关闭"
            return .unavailable
        }
        guard let device,
              let commandQueue,
              let textureCache else {
            return .unavailable
        }

        let pixFmt = CVPixelBufferGetPixelFormatType(sourceBuffer)
        let yuvFormats = Self.biPlanarMetalFormats(for: pixFmt)
        let is8BitBiPlanar = (pixFmt == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
            || pixFmt == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange)
        let isBGRA = (pixFmt == kCVPixelFormatType_32BGRA)
        guard yuvFormats != nil || isBGRA else {
            return .unavailable
        }

        let srcW = CVPixelBufferGetWidth(sourceBuffer)
        let srcH = CVPixelBufferGetHeight(sourceBuffer)
        guard srcW >= 2, srcH >= 2 else { return .unavailable }

        let wantsAutoMetalFX = Self.shouldAutoMetalFXUpscaleOpticalFlow(
            preset: preset,
            allowPassthrough: allowPassthrough,
            isDownsampledOpticalFlow: autoOpticalFlowUpscale,
            thermalState: thermalState,
            outputFPS: outputFPS,
            inputWidth: srcW,
            inputHeight: srcH
        )
        if !wantsAutoMetalFX && preset == .off && scalerOutputTexture != nil {
            releaseScalerResources()
        }
        if preset != .animeLineArt || compareMode == .original || isPassthroughDraw {
            releaseAnime4KIfAllocated()
        }

        let isSpatialHeavy = !isPassthroughDraw && (preset == .lowResSuperRes || preset == .animeLineArt || autoOpticalFlowUpscale)
        let maxInFlight = Self.recommendedMaxInFlightDrawables(outputFPS: outputFPS, isSpatialUpscale: isSpatialHeavy, isHUDTransitioning: CACurrentMediaTime() < hudTransitionUntilHostTime)
        guard inFlightCounter.tryAcquire(maxInFlight: maxInFlight) else {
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
        guard let yuvPipeline = isDrawableEDR ? displayYUVRenderPipelineEDR : displayYUVRenderPipeline,
              let bgraPipeline = isDrawableEDR ? displayBGRARenderPipelineEDR : displayBGRARenderPipeline else {
            return .unavailable
        }
        guard let commandBuffer = commandQueue.makeCommandBuffer() else {
            return .unavailable
        }

        let params = VideoEnhancementPlanner.parameters(for: preset, strength: strength)
        let isVideoRange: UInt32 = yuvFormats?.isVideoRange ?? 1
        let colorMatrix: UInt32 = Self.colorMatrixCode(on: sourceBuffer)
        let colorPrimaries: UInt32 = Self.colorPrimariesCode(on: sourceBuffer)
        let transferMode: UInt32 = Self.transferModeCode(on: sourceBuffer)
        let resolvedOutputEDR: UInt32 = isDrawableEDR
            ? ((useSystemToneMapEDR && (transferMode == 1 || transferMode == 2)) ? 2 : 1)
            : 0
        let clampedHeadroom: Float = max(1.0, min(edrHeadroom, 8.0))
        let effectiveCompareUniform: UInt32 = useHighFPSNeutralCubic ? 3 : (isPassthroughDraw ? 2 : compareMode.uniformValue)
        var uniforms = makeUniforms(
            params: params,
            isVideoRange: isVideoRange,
            colorMatrix: colorMatrix,
            compareUniform: effectiveCompareUniform,
            transferMode: transferMode,
            outputEDR: resolvedOutputEDR,
            edrHeadroom: clampedHeadroom,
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

        let upscaleBudget = VideoEnhancementPlanner.effectiveUpscaleBudget(
            outputFPS: outputFPS,
            thermalState: thermalState
        )
        let animeTier = VideoEnhancementPlanner.recommendedAnime4KTier(
            preset: preset,
            outputFPS: outputFPS,
            thermalState: thermalState,
            isInterpolationEnabled: outputFPS > 32.0 || autoOpticalFlowUpscale
        )

        var renderedBGRAInput: MTLTexture?
        var outDimsApplied: (width: Int, height: Int)?
        var spatialUpscalerTag: String?
        var preAnimeApplied = false
        var nextLabel = useHighFPSNeutralCubic
            ? "原画高刷直绘"
            : (isPassthroughDraw ? (preset == .off ? "原画直绘" : "原画对比直绘") : "\(preset.rawValue) 直绘")

        let cappedBudget = VideoEnhancementPlanner.viewportMatchedUpscaleBudget(upscaleBudget: upscaleBudget, drawableWidth: drawable.texture.width, drawableHeight: drawable.texture.height)
        if !isPassthroughDraw,
           (isDrawableEDR ? (yuvFormats != nil) : (is8BitBiPlanar || isBGRA)),
           (params.wantsSpatialUpscale || autoOpticalFlowUpscale || (preset == .animeLineArt && animeTier != .lite)),
           cappedBudget.allowSpatialUpscale,
           let prePassPipeline = isDrawableEDR ? yuvToLinearEDRPipeline : yuvToBGRAPipeline,
           let outDims = VideoEnhancementPlanner.effectiveMetalFXOutputDimensions(
               preset: preset, inputWidth: srcW, inputHeight: srcH,
               drawableWidth: drawable.texture.width, drawableHeight: drawable.texture.height,
               outputFPS: outputFPS, cappedBudget: cappedBudget
           ) {
            ensureScalerResources(device: device, inW: srcW, inH: srcH, outW: outDims.width, outH: outDims.height, isHDR: isDrawableEDR)
            if let upscaledTex = scalerOutputTexture {
                let rawInTex: MTLTexture?
                if let yuvFormats {
                    if let preBGRATex = scalerInputTexture,
                       let yTex = makeTexture(from: sourceBuffer, pixelFormat: yuvFormats.y, plane: 0, cache: textureCache),
                       let uvTex = makeTexture(from: sourceBuffer, pixelFormat: yuvFormats.uv, plane: 1, cache: textureCache),
                       let preEncoder = commandBuffer.makeComputeCommandEncoder() {
                        let preParams = (animeTier == .fast || animeTier == .full) ? VideoEnhancementPlanner.parameters(for: .off, strength: .standard) : params
                        var preUniforms = makeUniforms(
                            params: preParams, isVideoRange: isVideoRange, colorMatrix: colorMatrix,
                            compareUniform: 0, transferMode: transferMode, outputEDR: resolvedOutputEDR,
                            edrHeadroom: clampedHeadroom, colorPrimaries: colorPrimaries
                        )
                        preEncoder.setComputePipelineState(prePassPipeline)
                        preEncoder.setTexture(yTex, index: 0); preEncoder.setTexture(uvTex, index: 1); preEncoder.setTexture(preBGRATex, index: 2)
                        preEncoder.setBytes(&preUniforms, length: MemoryLayout<MetalEnhanceUniforms>.size, index: 0)
                        dispatch2D(encoder: preEncoder, pipeline: prePassPipeline, width: srcW, height: srcH)
                        preEncoder.endEncoding()
                        rawInTex = preBGRATex
                    } else { rawInTex = nil }
                } else {
                    rawInTex = makeTexture(from: sourceBuffer, pixelFormat: .bgra8Unorm, plane: 0, cache: textureCache)
                }

                if let rawInTex {
                    let preRes = applyPreUpscaleAnime4KIfBeneficial(
                        commandBuffer: commandBuffer, upscaleInputTexture: rawInTex, width: srcW, height: srcH,
                        isHDR: isDrawableEDR, outputFPS: outputFPS, preset: preset, compareMode: compareMode,
                        animeTier: animeTier, strength: strength
                    )
                    let upscaleInputTex = preRes.texture
                    preAnimeApplied = preRes.applied
                    var encodedScale = false
                    let fallbackBicubicPipeline = isDrawableEDR ? bicubicHDRPipeline : bicubicBGRAPipeline
#if canImport(MetalFX) && !targetEnvironment(simulator)
                    if let spatialScaler, isUsingHardwareMetalFX {
                        spatialScaler.colorTexture = upscaleInputTex
                        spatialScaler.outputTexture = upscaledTex
                        spatialScaler.encode(commandBuffer: commandBuffer)
                        encodedScale = true
                    } else if let fallbackBicubicPipeline,
                              let upEncoder = commandBuffer.makeComputeCommandEncoder() {
                        upEncoder.setComputePipelineState(fallbackBicubicPipeline)
                        upEncoder.setTexture(upscaleInputTex, index: 0)
                        upEncoder.setTexture(upscaledTex, index: 1)
                        dispatch2D(encoder: upEncoder, pipeline: fallbackBicubicPipeline, width: outDims.width, height: outDims.height)
                        upEncoder.endEncoding()
                        encodedScale = true
                    }
#else
                    if let fallbackBicubicPipeline,
                       let upEncoder = commandBuffer.makeComputeCommandEncoder() {
                        upEncoder.setComputePipelineState(fallbackBicubicPipeline)
                        upEncoder.setTexture(upscaleInputTex, index: 0)
                        upEncoder.setTexture(upscaledTex, index: 1)
                        dispatch2D(encoder: upEncoder, pipeline: fallbackBicubicPipeline, width: outDims.width, height: outDims.height)
                        upEncoder.endEncoding()
                        encodedScale = true
                    }
#endif
                    if encodedScale {
                        renderedBGRAInput = upscaledTex
                        outDimsApplied = outDims
                        spatialUpscalerTag = isUsingHardwareMetalFX ? "MetalFX" : "Bicubic"
                        let scaleRatio = Double(outDims.width) / Double(max(1, srcW))
                        let bal = VideoEnhancementPlanner.postMetalFXBalancedParameters(base: params, preset: preset, outputFPS: outputFPS, scaleRatio: scaleRatio)
                        uniforms.casStrength = bal.casStrength; uniforms.lineDarken = bal.lineDarken
                        uniforms.clarityStrength = bal.clarityStrength; uniforms.deblurStrength = bal.deblurStrength
                        uniforms.isVideoRange = 0
                        uniforms.transferMode = 0
                        if isDrawableEDR {
                            uniforms.compareMode = 4
                            uniforms.outputEDR = resolvedOutputEDR
                            uniforms.edrHeadroom = clampedHeadroom
                        }
                        let prefix = isDrawableEDR
                            ? (isUsingHardwareMetalFX ? "MetalFX HDR直绘" : "HDR超分直绘")
                            : (isUsingHardwareMetalFX ? "MetalFX直绘" : "超分直绘")
                        nextLabel = "\(prefix) \(srcW)×\(srcH)→\(outDims.width)×\(outDims.height)"
                    }
                }
            }
        } else if wantsAutoMetalFX,
                  isDrawableEDR ? (yuvFormats != nil) : (is8BitBiPlanar || isBGRA) {
#if canImport(MetalFX) && !targetEnvironment(simulator)
            if let prePassPipeline = isDrawableEDR ? yuvToLinearEDRPipeline : yuvToBGRAPipeline,
               let outDims = Self.recommendedAutoMetalFXDimensions(
                inputWidth: srcW,
                inputHeight: srcH,
                drawableWidth: drawable.texture.width,
                drawableHeight: drawable.texture.height,
                outputFPS: outputFPS,
                thermalState: thermalState
            ) {
                ensureScalerResources(
                    device: device,
                    inW: srcW,
                    inH: srcH,
                    outW: outDims.width,
                    outH: outDims.height,
                    isHDR: isDrawableEDR
                )
                if let spatialScaler,
                   isUsingHardwareMetalFX,
                   let upscaledTex = scalerOutputTexture {
                    let upscaleInputTex: MTLTexture?
                    if let yuvFormats {
                        if let preBGRATex = scalerInputTexture,
                           let yTex = makeTexture(from: sourceBuffer, pixelFormat: yuvFormats.y, plane: 0, cache: textureCache),
                           let uvTex = makeTexture(from: sourceBuffer, pixelFormat: yuvFormats.uv, plane: 1, cache: textureCache),
                           let preEncoder = commandBuffer.makeComputeCommandEncoder() {
                            var preUniforms = makeUniforms(
                                params: params,
                                isVideoRange: isVideoRange,
                                colorMatrix: colorMatrix,
                                compareUniform: 0,
                                transferMode: transferMode,
                                outputEDR: resolvedOutputEDR,
                                edrHeadroom: clampedHeadroom,
                                colorPrimaries: colorPrimaries
                            )
                            preEncoder.setComputePipelineState(prePassPipeline)
                            preEncoder.setTexture(yTex, index: 0)
                            preEncoder.setTexture(uvTex, index: 1)
                            preEncoder.setTexture(preBGRATex, index: 2)
                            preEncoder.setBytes(&preUniforms, length: MemoryLayout<MetalEnhanceUniforms>.size, index: 0)
                            dispatch2D(encoder: preEncoder, pipeline: prePassPipeline, width: srcW, height: srcH)
                            preEncoder.endEncoding()
                            upscaleInputTex = preBGRATex
                        } else {
                            upscaleInputTex = nil
                        }
                    } else {
                        upscaleInputTex = makeTexture(from: sourceBuffer, pixelFormat: .bgra8Unorm, plane: 0, cache: textureCache)
                    }

                    if let upscaleInputTex {
                        spatialScaler.colorTexture = upscaleInputTex
                        spatialScaler.outputTexture = upscaledTex
                        spatialScaler.encode(commandBuffer: commandBuffer)
                        renderedBGRAInput = upscaledTex
                        let restoreParams = Self.opticalFlowDownsampleRestoreParameters(
                            inputWidth: srcW,
                            outputFPS: outputFPS,
                            thermalState: thermalState
                        )
                        uniforms = makeUniforms(
                            params: restoreParams,
                            isVideoRange: 0,
                            colorMatrix: colorMatrix,
                            compareUniform: isDrawableEDR ? 4 : 0,
                            transferMode: 0,
                            outputEDR: resolvedOutputEDR,
                            edrHeadroom: clampedHeadroom,
                            colorPrimaries: colorPrimaries
                        )
                        nextLabel = isDrawableEDR
                            ? "原画高刷·MetalFX HDR \(srcW)×\(srcH)→\(outDims.width)×\(outDims.height)"
                            : "原画高刷·MetalFX \(srcW)×\(srcH)→\(outDims.width)×\(outDims.height)"
                        spatialUpscalerTag = "MetalFX"
                    }
                }
            }
#endif
        }

        applyAnime4KIfNeeded(
            commandBuffer: commandBuffer, sourceBuffer: sourceBuffer, renderedBGRAInput: &renderedBGRAInput,
            uniforms: &uniforms, nextLabel: &nextLabel, outDimsApplied: outDimsApplied,
            spatialUpscalerTag: spatialUpscalerTag, preUpscaleAnime4KApplied: preAnimeApplied,
            srcW: srcW, srcH: srcH,
            yuvFormats: yuvFormats, isBGRA: isBGRA, isDrawableEDR: isDrawableEDR, isVideoRange: isVideoRange,
            colorMatrix: colorMatrix, colorPrimaries: colorPrimaries, transferMode: transferMode,
            resolvedOutputEDR: resolvedOutputEDR, clampedHeadroom: clampedHeadroom, preset: preset,
            compareMode: compareMode, isPassthroughDraw: isPassthroughDraw, animeTier: animeTier, strength: strength
        )

        if renderedBGRAInput == nil, wantsAutoMetalFX, compareMode != .original {
            let restoreParams = Self.opticalFlowDownsampleRestoreParameters(
                inputWidth: srcW,
                outputFPS: outputFPS,
                thermalState: thermalState
            )
            uniforms = makeUniforms(
                params: restoreParams,
                isVideoRange: isVideoRange,
                colorMatrix: colorMatrix,
                compareUniform: 0,
                transferMode: transferMode,
                outputEDR: resolvedOutputEDR,
                edrHeadroom: clampedHeadroom,
                colorPrimaries: colorPrimaries
            )
        }

        let rpd = MTLRenderPassDescriptor()
        rpd.colorAttachments[0].texture = drawable.texture
        rpd.colorAttachments[0].loadAction = aspectFill ? .dontCare : .clear
        rpd.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        rpd.colorAttachments[0].storeAction = .store

        guard let renderEncoder = commandBuffer.makeRenderCommandEncoder(descriptor: rpd) else {
            return .unavailable
        }

        var usedDirectDrawPath = false
        if let bgraTex = renderedBGRAInput {
            _ = detailPrevRawBuffer
            _ = detailCurrRawBuffer
            _ = detailPhase
            renderEncoder.setRenderPipelineState(bgraPipeline)
            renderEncoder.setVertexBytes(&vertexUniforms, length: MemoryLayout<MetalDisplayVertexUniforms>.size, index: 0)
            renderEncoder.setFragmentTexture(bgraTex, index: 0)
            renderEncoder.setFragmentBytes(&uniforms, length: MemoryLayout<MetalEnhanceUniforms>.size, index: 0)
            renderEncoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        } else if let yuvFormats,
                  let yTex = makeTexture(from: sourceBuffer, pixelFormat: yuvFormats.y, plane: 0, cache: textureCache),
                  let uvTex = makeTexture(from: sourceBuffer, pixelFormat: yuvFormats.uv, plane: 1, cache: textureCache) {
            renderEncoder.setRenderPipelineState(yuvPipeline)
            renderEncoder.setVertexBytes(&vertexUniforms, length: MemoryLayout<MetalDisplayVertexUniforms>.size, index: 0)
            renderEncoder.setFragmentTexture(yTex, index: 0)
            renderEncoder.setFragmentTexture(uvTex, index: 1)
            renderEncoder.setFragmentBytes(&uniforms, length: MemoryLayout<MetalEnhanceUniforms>.size, index: 0)
            renderEncoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
            usedDirectDrawPath = true
        } else if isBGRA,
                  let bgraTex = makeTexture(from: sourceBuffer, pixelFormat: .bgra8Unorm, plane: 0, cache: textureCache) {
            renderEncoder.setRenderPipelineState(bgraPipeline)
            renderEncoder.setVertexBytes(&vertexUniforms, length: MemoryLayout<MetalDisplayVertexUniforms>.size, index: 0)
            renderEncoder.setFragmentTexture(bgraTex, index: 0)
            renderEncoder.setFragmentBytes(&uniforms, length: MemoryLayout<MetalEnhanceUniforms>.size, index: 0)
            renderEncoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
            usedDirectDrawPath = true
        } else {
            renderEncoder.endEncoding()
            return .unavailable
        }

        if usedDirectDrawPath {
            if wantsAutoMetalFX && compareMode != .original {
                nextLabel = "原画高刷·超清直绘 \(srcW)×\(srcH)"
            } else if useHighFPSNeutralCubic {
                nextLabel = "原画高刷直绘 \(srcW)×\(srcH)"
            } else if isPassthroughDraw {
                nextLabel = preset == .off ? "原画直绘 \(srcW)×\(srcH)" : "原画对比 \(srcW)×\(srcH)"
            } else if params.wantsSpatialUpscale && !upscaleBudget.allowSpatialUpscale {
                nextLabel = "直绘 \(srcW)×\(srcH)"
            } else {
                nextLabel = "\(preset.rawValue)直绘 \(srcW)×\(srcH)"
            }
        }

        if isDrawableEDR {
            nextLabel += "·EDR"
        }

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

        activePipelineLabel = nextLabel
        enhancedFrameCount += 1
        let snapMs = gpuTimingTracker.snapshotAverageMs()
        if snapMs > 0 {
            averageProcessMs = snapMs
        }
        if preset != .off && compareMode != .original {
            lastActiveQualityPipelineLabel = nextLabel
            if snapMs > 0 { lastActiveQualityEnhanceMs = snapMs }
        }
        if enhancedFrameCount % 12 == 0 {
            CVMetalTextureCacheFlush(textureCache, 0)
        }
        return .rendered
    }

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

    private func ensureScalerResources(device: MTLDevice, inW: Int, inH: Int, outW: Int, outH: Int, isHDR: Bool = false) {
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
                kCVPixelBufferPoolMinimumBufferCountKey as String: 2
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

    private(set) var lastOffscreenGPUMs: Double = 0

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
