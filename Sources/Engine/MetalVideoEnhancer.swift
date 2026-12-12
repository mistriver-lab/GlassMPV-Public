import CoreVideo
import Foundation
import Metal
#if canImport(MetalFX) && !targetEnvironment(simulator)
import MetalFX
#endif
import QuartzCore
import Synchronization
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

struct MetalDisplayVertexUniforms {
    var scaleX: Float
    var scaleY: Float
}

struct MetalFlowWarpUniforms {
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

struct MetalFlowSplatUniforms {
    var flowWidth: UInt32
    var flowHeight: UInt32
    var phase: Float
    var flowScaleX: Float
    var flowScaleY: Float
}

struct FlowSplatSlot {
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

final class MetalInFlightCounter: Sendable {
    private let count = Mutex<Int>(0)

    func tryAcquire(maxInFlight: Int) -> Bool {
        count.withLock { current in
            guard current < max(1, maxInFlight) else {
                return false
            }
            current += 1
            return true
        }
    }

    func release() {
        count.withLock { current in
            current = max(0, current - 1)
        }
    }

    func reset() {
        count.withLock { $0 = 0 }
    }
}

final class MetalGPUTimingTracker: Sendable {
    private struct State {
        var averageMs: Double = 0
        var count: Int = 0
    }

    private let state = Mutex<State>(State())

    func record(gpuStart: CFTimeInterval, gpuEnd: CFTimeInterval, fallbackStart: CFTimeInterval) {
        let rawMs: Double
        if gpuEnd > gpuStart {
            rawMs = (gpuEnd - gpuStart) * 1000.0
        } else {
            rawMs = max(0.05, (CACurrentMediaTime() - fallbackStart) * 1000.0)
        }
        let clamped = max(0.05, min(rawMs, 200.0))
        state.withLock { s in
            s.count += 1
            s.averageMs = (s.count == 1) ? clamped : (s.averageMs * 0.85 + clamped * 0.15)
        }
    }

    func snapshotAverageMs() -> Double {
        state.withLock { $0.averageMs }
    }

    func reset() {
        state.withLock { s in
            s.averageMs = 0
            s.count = 0
        }
    }
}

/// 零第三方依赖的实时 FP16 Metal + MetalFX GPU 画质增强与零拷贝直绘引擎
@MainActor
final class MetalVideoEnhancer {
    var activePipelineLabel: String = "关闭"
    var averageProcessMs: Double = 0
    var enhancedFrameCount: Int = 0
    private(set) var shaderInitError: String?
    var lastOffscreenGPUMs: Double = 0

    var lastActiveQualityEnhanceMs: Double = 0
    var lastActiveQualityPipelineLabel: String = ""

    let device: MTLDevice?
    let commandQueue: MTLCommandQueue?
    var textureCache: CVMetalTextureCache?
    let gpuTimingTracker = MetalGPUTimingTracker()
    var hudTransitionUntilHostTime: CFTimeInterval = 0
    let inFlightCounter = MetalInFlightCounter()

    var enhanceLumaPipeline: MTLComputePipelineState?
    var copyChromaPipeline: MTLComputePipelineState?
    var enhanceBGRAPipeline: MTLComputePipelineState?
    var yuvToBGRAPipeline: MTLComputePipelineState?
    var yuvToLinearEDRPipeline: MTLComputePipelineState?
    var bicubicBGRAPipeline: MTLComputePipelineState?
    var bicubicHDRPipeline: MTLComputePipelineState?
    var clearSplatBuffersPipeline: MTLComputePipelineState?
    var splatFlowToMidpointPipeline: MTLComputePipelineState?
    var resolveMidpointFlowPipeline: MTLComputePipelineState?
    var anime4KClampGradPipeline: MTLComputePipelineState?
    var anime4KThinPipeline: MTLComputePipelineState?
    var anime4KRefinePipeline: MTLComputePipelineState?
    var anime4KTexA: MTLTexture?
    var anime4KTexB: MTLTexture?
    var anime4KGradTex: MTLTexture?
    var anime4KSourceTex: MTLTexture?
    var anime4KTextureSignature: String = ""

    var displayYUVRenderPipeline: MTLRenderPipelineState?; var displayYUVDetailRenderPipeline: MTLRenderPipelineState?
    var displayBGRARenderPipeline: MTLRenderPipelineState?; var displayBGRADetailRenderPipeline: MTLRenderPipelineState?
    var displayFlowWarpYUVRenderPipeline: MTLRenderPipelineState?
    var displayYUVRenderPipelineEDR: MTLRenderPipelineState?; var displayYUVDetailRenderPipelineEDR: MTLRenderPipelineState?
    var displayBGRARenderPipelineEDR: MTLRenderPipelineState?; var displayBGRADetailRenderPipelineEDR: MTLRenderPipelineState?
    var displayFlowWarpYUVRenderPipelineEDR: MTLRenderPipelineState?

    var outputPool: CVPixelBufferPool?
    var outputPoolSignature: String = ""
    var splatSlots: [FlowSplatSlot] = []
    var splatSlotCursor: Int = 0

#if canImport(MetalFX) && !targetEnvironment(simulator)
    var spatialScaler: MTLFXSpatialScaler?
#endif
    var scalerInputTexture: MTLTexture?
    var scalerOutputTexture: MTLTexture?
    var scalerSignature: String = ""
    var isUsingHardwareMetalFX: Bool = false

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
                    try self.registerYUVDetailPipelines(device: dev, library: library, vertexFn: vertexFn)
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
                self.displayYUVRenderPipeline = nil; self.displayYUVDetailRenderPipeline = nil
                self.displayBGRARenderPipeline = nil; self.displayBGRADetailRenderPipeline = nil
                self.displayFlowWarpYUVRenderPipeline = nil
                self.displayYUVRenderPipelineEDR = nil; self.displayYUVDetailRenderPipelineEDR = nil
                self.displayBGRARenderPipelineEDR = nil; self.displayBGRADetailRenderPipelineEDR = nil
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
        _ = outputFPS
        if isHUDTransitioning { return 1 }
        return isSpatialUpscale ? 2 : 3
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

    /// 120fps 时退为轻量纯 CAS（关闭高开销双尺度 deblur），将渲染 ALU/纹素采样减半并防止 GPU 降频导致 busy 丢帧（已取消温控自动降档）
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

        let isNative4KInput = SuperResolutionPolicy.isAlready4K(width: srcW, height: srcH)
        let isSpatialHeavy = !isPassthroughDraw && ((!isNative4KInput && preset == .lowResSuperRes) || preset == .animeLineArt || autoOpticalFlowUpscale)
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
                        let bal = VideoEnhancementPlanner.postMetalFXBalancedParameters(
                            base: params,
                            preset: preset,
                            outputFPS: outputFPS,
                            scaleRatio: scaleRatio,
                            isDownsampledOpticalFlow: autoOpticalFlowUpscale
                        )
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

        let is4KGatedDirectDraw = applyDirectDraw4KGateIfNeeded(
            renderedBGRAInput: renderedBGRAInput, isPassthroughDraw: isPassthroughDraw,
            compareMode: compareMode, params: params, preset: preset,
            srcW: srcW, srcH: srcH, outputFPS: outputFPS, uniforms: &uniforms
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
        } else if let yuvFormats,
                  let yTex = makeTexture(from: sourceBuffer, pixelFormat: yuvFormats.y, plane: 0, cache: textureCache),
                  let uvTex = makeTexture(from: sourceBuffer, pixelFormat: yuvFormats.uv, plane: 1, cache: textureCache) {
            encodeYUVDirectDraw(
                renderEncoder: renderEncoder, yuvPipeline: yuvPipeline, isDrawableEDR: isDrawableEDR,
                compareMode: compareMode, yTex: yTex, uvTex: uvTex,
                detailPrevRawBuffer: detailPrevRawBuffer, detailCurrRawBuffer: detailCurrRawBuffer,
                detailPhase: detailPhase, transferMode: transferMode, colorMatrix: colorMatrix,
                textureCache: textureCache, vertexUniforms: &vertexUniforms, uniforms: &uniforms
            )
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
            nextLabel = resolveDirectDrawPipelineLabel(
                wantsAutoMetalFX: wantsAutoMetalFX, compareMode: compareMode,
                useHighFPSNeutralCubic: useHighFPSNeutralCubic, isPassthroughDraw: isPassthroughDraw,
                is4KGatedDirectDraw: is4KGatedDirectDraw, preset: preset,
                upscaleBudget: upscaleBudget, params: params, srcW: srcW, srcH: srcH
            )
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
}
