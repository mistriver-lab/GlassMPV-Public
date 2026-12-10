import AVFoundation
import CoreMedia
import CoreVideo
import Foundation
import Metal
import Network
import QuartzCore
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import XCTest
@testable import GlassMPV

final class OpticalFlowAlgorithmTests: XCTestCase {
    @MainActor
    func testVideoEnhancementPlannerAndMetalEnhancer() throws {
        let offParams = VideoEnhancementPlanner.parameters(for: .off, strength: .standard)
        XCTAssertEqual(offParams.casStrength, 0)
        XCTAssertFalse(offParams.wantsSpatialUpscale)

        let subtleOld = VideoEnhancementPlanner.parameters(for: .old4KRestore, strength: .subtle)
        let stdOld = VideoEnhancementPlanner.parameters(for: .old4KRestore, strength: .standard)
        let strongOld = VideoEnhancementPlanner.parameters(for: .old4KRestore, strength: .strong)
        XCTAssertLessThan(subtleOld.casStrength, stdOld.casStrength)
        XCTAssertLessThan(stdOld.casStrength, strongOld.casStrength)
        XCTAssertGreaterThan(stdOld.deblurStrength, 0)
        XCTAssertLessThan(subtleOld.deblurStrength, stdOld.deblurStrength)
        XCTAssertFalse(stdOld.wantsSpatialUpscale)

        let budget24 = VideoEnhancementPlanner.effectiveUpscaleBudget(outputFPS: 24.0, thermalState: .nominal)
        XCTAssertTrue(budget24.allowSpatialUpscale)
        XCTAssertEqual(budget24.maxLongSide, 3840)

        let budget60 = VideoEnhancementPlanner.effectiveUpscaleBudget(outputFPS: 60.0, thermalState: .nominal)
        XCTAssertTrue(budget60.allowSpatialUpscale)
        XCTAssertEqual(budget60.maxLongSide, 3840)
        XCTAssertEqual(budget60.maxShortSide, 2160)

        let budget60Fair = VideoEnhancementPlanner.effectiveUpscaleBudget(outputFPS: 60.0, thermalState: .fair)
        XCTAssertTrue(budget60Fair.allowSpatialUpscale)
        XCTAssertEqual(budget60Fair.maxLongSide, 3840)
        XCTAssertEqual(budget60Fair.maxShortSide, 2160)

        let budget120 = VideoEnhancementPlanner.effectiveUpscaleBudget(outputFPS: 120.0, thermalState: .nominal)
        XCTAssertTrue(budget120.allowSpatialUpscale)
        XCTAssertEqual(budget120.maxLongSide, 2560)
        XCTAssertEqual(budget120.maxShortSide, 1440)

        let budget120Fair = VideoEnhancementPlanner.effectiveUpscaleBudget(outputFPS: 120.0, thermalState: .fair)
        XCTAssertTrue(budget120Fair.allowSpatialUpscale)

        let budgetSerious = VideoEnhancementPlanner.effectiveUpscaleBudget(outputFPS: 24.0, thermalState: .serious)
        XCTAssertTrue(budgetSerious.allowSpatialUpscale)

        let superParams = VideoEnhancementPlanner.parameters(for: .lowResSuperRes, strength: .standard)
        XCTAssertTrue(superParams.wantsSpatialUpscale)
        XCTAssertGreaterThan(superParams.casStrength, 0)

        let up720 = try XCTUnwrap(VideoEnhancementPlanner.recommendedUpscaleDimensions(inputWidth: 986, inputHeight: 720))
        XCTAssertEqual(up720.width, 1972)
        XCTAssertEqual(up720.height, 1440)

        let up360 = try XCTUnwrap(VideoEnhancementPlanner.recommendedUpscaleDimensions(inputWidth: 640, inputHeight: 360))
        XCTAssertEqual(up360.width, 1280)
        XCTAssertEqual(up360.height, 720)

        let up1080 = try XCTUnwrap(VideoEnhancementPlanner.recommendedUpscaleDimensions(inputWidth: 1920, inputHeight: 1080))
        XCTAssertEqual(up1080.width, 3840)
        XCTAssertEqual(up1080.height, 2160)

        XCTAssertNil(VideoEnhancementPlanner.recommendedUpscaleDimensions(inputWidth: 3840, inputHeight: 2160))

        let upPortrait = try XCTUnwrap(VideoEnhancementPlanner.recommendedUpscaleDimensions(inputWidth: 720, inputHeight: 1280))
        XCTAssertEqual(upPortrait.width, 1440)
        XCTAssertEqual(upPortrait.height, 2560)

        let cappedPhone = VideoEnhancementPlanner.drawableCappedUpscaleBudget(upscaleBudget: budget60, drawableWidth: 2796, drawableHeight: 1290)
        XCTAssertEqual(cappedPhone.maxLongSide, 2796)
        XCTAssertEqual(cappedPhone.maxShortSide, 1440)
        let up1080Phone = try XCTUnwrap(VideoEnhancementPlanner.recommendedUpscaleDimensions(inputWidth: 1920, inputHeight: 1080, maxLongSide: cappedPhone.maxLongSide, maxShortSide: cappedPhone.maxShortSide))
        XCTAssertEqual(up1080Phone.width, 2560)
        XCTAssertEqual(up1080Phone.height, 1440)
        let capped4K = VideoEnhancementPlanner.drawableCappedUpscaleBudget(upscaleBudget: budget60, drawableWidth: 3840, drawableHeight: 2160)
        XCTAssertEqual(capped4K.maxLongSide, 3840)
        XCTAssertEqual(capped4K.maxShortSide, 2160)
        XCTAssertEqual(VideoEnhancementPlanner.drawableCappedUpscaleBudget(upscaleBudget: budget60, drawableWidth: 256, drawableHeight: 144).maxLongSide, 3840)

        XCTAssertEqual(MetalVideoEnhancer.recommendedMaxInFlightDrawables(outputFPS: 120, isSpatialUpscale: false, isHUDTransitioning: true), 1)
        XCTAssertEqual(MetalVideoEnhancer.recommendedMaxInFlightDrawables(outputFPS: 48, isSpatialUpscale: true, isHUDTransitioning: true), 1)
        XCTAssertEqual(MetalVideoEnhancer.recommendedMaxInFlightDrawables(outputFPS: 48, isSpatialUpscale: true, isHUDTransitioning: false), 3)
        XCTAssertEqual(MetalVideoEnhancer.recommendedMaxInFlightDrawables(outputFPS: 120, isSpatialUpscale: true, isHUDTransitioning: false), 3)
        XCTAssertEqual(MetalVideoEnhancer.recommendedMaxInFlightDrawables(outputFPS: 48, isSpatialUpscale: false, isHUDTransitioning: false), 3)

        let coordinator = PlayerCoordinator()
        defer { coordinator.closeToHome() }
        coordinator.setVideoEnhancementPreset(.old4KRestore)
        XCTAssertEqual(coordinator.opticalFlowController.videoEnhancementPreset, .old4KRestore)
        coordinator.setVideoEnhancementStrength(.strong)
        XCTAssertEqual(coordinator.opticalFlowController.videoEnhancementStrength, .strong)
        coordinator.setComparingOriginalQuality(true)
        XCTAssertTrue(coordinator.opticalFlowController.isComparingOriginalQuality)
        XCTAssertEqual(coordinator.qualityCompareMode, .original)
        coordinator.setQualityCompareMode(.split)
        XCTAssertEqual(coordinator.opticalFlowController.qualityCompareMode, .split)
        XCTAssertFalse(coordinator.opticalFlowController.isComparingOriginalQuality)
        XCTAssertTrue(coordinator.uiAuditLogs.contains(where: { $0.contains("setVideoEnhancementPreset") }))

        let enhancer = MetalVideoEnhancer()
        var yuvOpt: CVPixelBuffer?
        let yuvStatus = CVPixelBufferCreate(
            kCFAllocatorDefault,
            128,
            72,
            kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            [
                kCVPixelBufferIOSurfacePropertiesKey as String: [:],
                kCVPixelBufferMetalCompatibilityKey as String: true
            ] as CFDictionary,
            &yuvOpt
        )
        XCTAssertEqual(yuvStatus, kCVReturnSuccess)
        let yuvBuffer = try XCTUnwrap(yuvOpt)

        CVPixelBufferLockBaseAddress(yuvBuffer, [])
        if let baseY = CVPixelBufferGetBaseAddressOfPlane(yuvBuffer, 0) {
            let bytesPerRow = CVPixelBufferGetBytesPerRowOfPlane(yuvBuffer, 0)
            let ptr = baseY.assumingMemoryBound(to: UInt8.self)
            for row in 0..<72 {
                for col in 0..<128 {
                    ptr[row * bytesPerRow + col] = col < 64 ? 48 : 200
                }
            }
        }
        CVPixelBufferUnlockBaseAddress(yuvBuffer, [])

        let bypassedCompare = enhancer.process(
            yuvBuffer,
            preset: .old4KRestore,
            strength: .standard,
            isHDRContent: false,
            isDolbyVision: false,
            bypassForComparison: true
        )
        XCTAssertTrue(bypassedCompare === yuvBuffer)

        let bypassedDV = enhancer.process(
            yuvBuffer,
            preset: .lowResSuperRes,
            strength: .standard,
            isHDRContent: true,
            isDolbyVision: true,
            bypassForComparison: false
        )
        XCTAssertTrue(bypassedDV === yuvBuffer)

        let restoredYUV = enhancer.process(
            yuvBuffer,
            preset: .old4KRestore,
            strength: .standard,
            isHDRContent: false,
            isDolbyVision: false
        )
        XCTAssertEqual(CVPixelBufferGetWidth(restoredYUV), 128)
        XCTAssertEqual(CVPixelBufferGetHeight(restoredYUV), 72)

        let upscaledYUV = enhancer.process(
            yuvBuffer,
            preset: .lowResSuperRes,
            strength: .standard,
            isHDRContent: false,
            isDolbyVision: false
        )
        if MTLCreateSystemDefaultDevice() != nil {
            XCTAssertEqual(CVPixelBufferGetWidth(upscaledYUV), 256)
            XCTAssertEqual(CVPixelBufferGetHeight(upscaledYUV), 144)
        }

        var bgraOpt: CVPixelBuffer?
        let bgraStatus = CVPixelBufferCreate(
            kCFAllocatorDefault,
            128,
            72,
            kCVPixelFormatType_32BGRA,
            [
                kCVPixelBufferIOSurfacePropertiesKey as String: [:],
                kCVPixelBufferMetalCompatibilityKey as String: true
            ] as CFDictionary,
            &bgraOpt
        )
        XCTAssertEqual(bgraStatus, kCVReturnSuccess)
        let bgraBuffer = try XCTUnwrap(bgraOpt)
        let animeBGRA = enhancer.process(
            bgraBuffer,
            preset: .animeLineArt,
            strength: .strong,
            isHDRContent: false,
            isDolbyVision: false
        )
        XCTAssertEqual(CVPixelBufferGetWidth(animeBGRA), 256)
        XCTAssertEqual(CVPixelBufferGetHeight(animeBGRA), 144)

        let splitYUV = enhancer.process(
            yuvBuffer,
            preset: .old4KRestore,
            strength: .standard,
            isHDRContent: false,
            isDolbyVision: false,
            compareMode: .split
        )
        XCTAssertEqual(CVPixelBufferGetWidth(splitYUV), 128)
        XCTAssertEqual(CVPixelBufferGetHeight(splitYUV), 72)

        let highFPSUpscaled = enhancer.process(
            yuvBuffer,
            preset: .lowResSuperRes,
            strength: .standard,
            isHDRContent: false,
            isDolbyVision: false,
            outputFPS: 120.0,
            thermalState: .nominal
        )
        XCTAssertEqual(CVPixelBufferGetWidth(highFPSUpscaled), 256)
        XCTAssertEqual(CVPixelBufferGetHeight(highFPSUpscaled), 144)

        let seriousThermalKept = enhancer.process(
            yuvBuffer,
            preset: .lowResSuperRes,
            strength: .standard,
            isHDRContent: false,
            isDolbyVision: false,
            outputFPS: 120.0,
            thermalState: .serious
        )
        XCTAssertEqual(CVPixelBufferGetWidth(seriousThermalKept), 256)
        XCTAssertEqual(CVPixelBufferGetHeight(seriousThermalKept), 144)
    }
    @MainActor
    func testMetalDirectRendererAspectMathAndZeroWaitMetrics() throws {
        let fitScale = MetalVideoEnhancer.aspectVertexScale(
            videoWidth: 4,
            videoHeight: 3,
            drawableWidth: 16,
            drawableHeight: 9,
            aspectFill: false
        )
        XCTAssertEqual(fitScale.y, 1.0, accuracy: 0.001)
        XCTAssertEqual(fitScale.x, 0.75, accuracy: 0.001)

        let fillScale = MetalVideoEnhancer.aspectVertexScale(
            videoWidth: 4,
            videoHeight: 3,
            drawableWidth: 16,
            drawableHeight: 9,
            aspectFill: true
        )
        XCTAssertEqual(fillScale.x, 1.0, accuracy: 0.001)
        XCTAssertGreaterThan(fillScale.y, 1.3)

        let enhancer = MetalVideoEnhancer()
        XCTAssertNil(enhancer.shaderInitError)
        let metalLayer = CAMetalLayer()
        metalLayer.device = MTLCreateSystemDefaultDevice()
        metalLayer.pixelFormat = .bgra8Unorm
        metalLayer.drawableSize = CGSize(width: 256, height: 144)

        var yuvOpt: CVPixelBuffer?
        let st = CVPixelBufferCreate(
            kCFAllocatorDefault,
            128,
            72,
            kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            [
                kCVPixelBufferIOSurfacePropertiesKey as String: [:],
                kCVPixelBufferMetalCompatibilityKey as String: true
            ] as CFDictionary,
            &yuvOpt
        )
        XCTAssertEqual(st, kCVReturnSuccess)
        let yuv = try XCTUnwrap(yuvOpt)

        let didRender = enhancer.renderToLayer(
            yuv,
            on: metalLayer,
            preset: .old4KRestore,
            strength: .standard,
            aspectFill: false,
            compareMode: .split,
            outputFPS: 48.0,
            thermalState: .nominal
        )
        if MTLCreateSystemDefaultDevice() != nil {
            XCTAssertTrue(didRender)
            XCTAssertTrue(enhancer.activePipelineLabel.contains("直绘"))
        }
    }
    @MainActor
    func testMetalDrawableSizingAndTelemetryThrottling() throws {
        XCTAssertEqual(SampleBufferDisplayContainerView.recommendedMetalMaxLongSide(outputFPS: 120.0, allowSpatialUpscale: false), 1920.0)
        XCTAssertEqual(SampleBufferDisplayContainerView.recommendedMetalMaxLongSide(outputFPS: 96.0, allowSpatialUpscale: false), 1920.0)
        XCTAssertEqual(SampleBufferDisplayContainerView.recommendedMetalMaxLongSide(outputFPS: 60.0, allowSpatialUpscale: false), 2560.0)
        XCTAssertEqual(SampleBufferDisplayContainerView.recommendedMetalMaxLongSide(outputFPS: 48.0, allowSpatialUpscale: true), 3840.0)
        XCTAssertEqual(SampleBufferDisplayContainerView.recommendedMetalMaxLongSide(outputFPS: 120.0, allowSpatialUpscale: true), 2560.0)

        let container = SampleBufferDisplayContainerView(frame: CGRect(x: 0, y: 0, width: 932, height: 430))
        container.updateMetalMaxLongSide(1600.0)
        container.layoutIfNeeded()
        XCTAssertLessThanOrEqual(container.metalLayer.drawableSize.width, 1601.0)
        container.applyVideoTransform(.identity)

        let enhancer = MetalVideoEnhancer()
        XCTAssertNil(enhancer.shaderInitError)
        let metalLayer = CAMetalLayer()
        metalLayer.device = MTLCreateSystemDefaultDevice()
        metalLayer.pixelFormat = .bgra8Unorm
        metalLayer.drawableSize = CGSize(width: 256, height: 144)

        var yuvOpt: CVPixelBuffer?
        let st = CVPixelBufferCreate(
            kCFAllocatorDefault,
            128,
            72,
            kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            [
                kCVPixelBufferIOSurfacePropertiesKey as String: [:],
                kCVPixelBufferMetalCompatibilityKey as String: true
            ] as CFDictionary,
            &yuvOpt
        )
        XCTAssertEqual(st, kCVReturnSuccess)
        let yuv = try XCTUnwrap(yuvOpt)

        let status = enhancer.renderToLayerStatus(
            yuv,
            on: metalLayer,
            preset: .lowResSuperRes,
            strength: .standard,
            aspectFill: false,
            compareMode: .off,
            outputFPS: 120.0,
            thermalState: .nominal
        )
        if MTLCreateSystemDefaultDevice() != nil {
            XCTAssertEqual(status, .rendered)
        } else {
            XCTAssertEqual(status, .unavailable)
        }

        let controller = OpticalFlowPlayerController()
        controller.flushPublishedTelemetryIfNeeded(force: true)
        XCTAssertEqual(controller.presentedFrameCount, 0)
    }
    @MainActor
    func testMetalDirectPassthroughModeForHighFPSOriginalQuality() throws {
        let enhancer = MetalVideoEnhancer()
        XCTAssertNil(enhancer.shaderInitError)
        let metalLayer = CAMetalLayer()
        metalLayer.device = MTLCreateSystemDefaultDevice()
        metalLayer.pixelFormat = .bgra8Unorm
        metalLayer.drawableSize = CGSize(width: 256, height: 144)

        var yuvOpt: CVPixelBuffer?
        let st = CVPixelBufferCreate(
            kCFAllocatorDefault,
            128,
            72,
            kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            [
                kCVPixelBufferIOSurfacePropertiesKey as String: [:],
                kCVPixelBufferMetalCompatibilityKey as String: true
            ] as CFDictionary,
            &yuvOpt
        )
        XCTAssertEqual(st, kCVReturnSuccess)
        let yuv = try XCTUnwrap(yuvOpt)

        let blockedStatus = enhancer.renderToLayerStatus(
            yuv,
            on: metalLayer,
            preset: .off,
            strength: .standard,
            aspectFill: false,
            compareMode: .off,
            outputFPS: 120.0,
            thermalState: .nominal,
            allowPassthrough: false
        )
        XCTAssertEqual(blockedStatus, .unavailable)

        let passthroughStatus = enhancer.renderToLayerStatus(
            yuv,
            on: metalLayer,
            preset: .off,
            strength: .standard,
            aspectFill: false,
            compareMode: .off,
            outputFPS: 120.0,
            thermalState: .nominal,
            allowPassthrough: true
        )
        if MTLCreateSystemDefaultDevice() != nil {
            XCTAssertEqual(passthroughStatus, .rendered)
            XCTAssertTrue(enhancer.activePipelineLabel.contains("原画高刷直绘"))
        } else {
            XCTAssertEqual(passthroughStatus, .unavailable)
        }
    }
    @MainActor
    func testAutoMetalFXUpscaleOpticalFlowDecision() {
        XCTAssertTrue(
            MetalVideoEnhancer.shouldAutoMetalFXUpscaleOpticalFlow(
                preset: .off,
                allowPassthrough: true,
                isDownsampledOpticalFlow: true,
                thermalState: .nominal,
                outputFPS: 60.0,
                inputWidth: 1280,
                inputHeight: 720
            )
        )
        XCTAssertTrue(
            MetalVideoEnhancer.shouldAutoMetalFXUpscaleOpticalFlow(
                preset: .off,
                allowPassthrough: true,
                isDownsampledOpticalFlow: true,
                thermalState: .fair,
                outputFPS: 60.0,
                inputWidth: 1280,
                inputHeight: 720
            )
        )
        XCTAssertTrue(
            MetalVideoEnhancer.shouldAutoMetalFXUpscaleOpticalFlow(
                preset: .off,
                allowPassthrough: true,
                isDownsampledOpticalFlow: true,
                thermalState: .nominal,
                outputFPS: 120.0,
                inputWidth: 1280,
                inputHeight: 720
            )
        )
        XCTAssertTrue(
            MetalVideoEnhancer.shouldAutoMetalFXUpscaleOpticalFlow(
                preset: .off,
                allowPassthrough: true,
                isDownsampledOpticalFlow: true,
                thermalState: .fair,
                outputFPS: 120.0,
                inputWidth: 1280,
                inputHeight: 720
            ),
            "已取消温控限档，温热 (.fair) 120fps 仍保持自动 MetalFX 超分"
        )
        XCTAssertFalse(
            MetalVideoEnhancer.shouldAutoMetalFXUpscaleOpticalFlow(
                preset: .off,
                allowPassthrough: true,
                isDownsampledOpticalFlow: true,
                thermalState: .nominal,
                outputFPS: 48.0,
                inputWidth: 1920,
                inputHeight: 1080
            ),
            "1080p 输出不再盲目叠加 MetalFX，原画直走单 Pass 直绘降低发热"
        )
        XCTAssertTrue(
            MetalVideoEnhancer.shouldAutoMetalFXUpscaleOpticalFlow(
                preset: .off,
                allowPassthrough: true,
                isDownsampledOpticalFlow: true,
                thermalState: .serious
            )
        )
        XCTAssertFalse(
            MetalVideoEnhancer.shouldAutoMetalFXUpscaleOpticalFlow(
                preset: .off,
                allowPassthrough: true,
                isDownsampledOpticalFlow: false,
                thermalState: .nominal
            )
        )
        XCTAssertFalse(
            MetalVideoEnhancer.shouldAutoMetalFXUpscaleOpticalFlow(
                preset: .old4KRestore,
                allowPassthrough: true,
                isDownsampledOpticalFlow: true,
                thermalState: .nominal
            )
        )
        let restoreParams = MetalVideoEnhancer.opticalFlowDownsampleRestoreParameters()
        XCTAssertGreaterThan(restoreParams.casStrength, 0)
        XCTAssertEqual(restoreParams.lineDarken, 0, accuracy: 0.0001)

        let lite120 = MetalVideoEnhancer.opticalFlowDownsampleRestoreParameters(
            inputWidth: 1280,
            outputFPS: 120.0,
            thermalState: .nominal
        )
        XCTAssertGreaterThan(lite120.deblurStrength, 0)
        XCTAssertGreaterThan(lite120.casStrength, 0)

        let liteFair60 = MetalVideoEnhancer.opticalFlowDownsampleRestoreParameters(
            inputWidth: 1280,
            outputFPS: 60.0,
            thermalState: .fair
        )
        XCTAssertGreaterThan(liteFair60.deblurStrength, 0)
    }
    @MainActor
    func testHybrid4KFlowWarpPlannerAndMetalRender() throws {
        XCTAssertTrue(
            RemoteOpticalFlowBudgetPlanner.shouldUseHybridFlowWarp(
                sourceWidth: 3840,
                sourceHeight: 2160,
                targetFPS: .fps120,
                isHDR: false,
                isDolbyVision: false,
                is8BitSDRPixelFormat: true
            ),
            "4K 120fps SDR 默认开启原生光流变形 v2 以保留真 4K 分辨率并突破 ANE 40ms 墙"
        )
        XCTAssertFalse(
            RemoteOpticalFlowBudgetPlanner.shouldUseHybridFlowWarp(
                sourceWidth: 3840,
                sourceHeight: 2160,
                targetFPS: .fps120,
                isHDR: false,
                isDolbyVision: false,
                is8BitSDRPixelFormat: true,
                allowExperimentalFlowWarp: false
            )
        )
        XCTAssertTrue(
            RemoteOpticalFlowBudgetPlanner.shouldUseHybridFlowWarp(
                sourceWidth: 3840,
                sourceHeight: 2160,
                targetFPS: .fps60,
                isHDR: false,
                isDolbyVision: false,
                is8BitSDRPixelFormat: true
            )
        )
        XCTAssertTrue(
            RemoteOpticalFlowBudgetPlanner.shouldUseHybridFlowWarp(
                sourceWidth: 3840,
                sourceHeight: 2160,
                targetFPS: .fps60,
                isHDR: false,
                isDolbyVision: false,
                is8BitSDRPixelFormat: true
            )
        )
        XCTAssertTrue(
            RemoteOpticalFlowBudgetPlanner.shouldUseHybridFlowWarp(
                sourceWidth: 3840,
                sourceHeight: 2160,
                targetFPS: .x2,
                isHDR: false,
                isDolbyVision: false,
                is8BitSDRPixelFormat: true
            ),
            "4K 2× 在 GPU 锐度模式下走零降采样原生 GPU 光流"
        )
        for tier in OpticalFlowTargetFPS.allCases {
            XCTAssertFalse(
                RemoteOpticalFlowBudgetPlanner.shouldUseHybridFlowWarp(
                    sourceWidth: 3840,
                    sourceHeight: 2160,
                    targetFPS: tier,
                    isHDR: false,
                    isDolbyVision: false,
                    is8BitSDRPixelFormat: true,
                    enginePreference: .aneNeural
                ),
                "选择 ANE 神经光流（零撕裂优先）时，4K \(tier.shortBadge) 应路由至苹果 ANE 神经插帧"
            )
        }
        XCTAssertFalse(
            RemoteOpticalFlowBudgetPlanner.shouldUseHybridFlowWarp(
                sourceWidth: 1920,
                sourceHeight: 1080,
                targetFPS: .x2,
                isHDR: false,
                isDolbyVision: false,
                is8BitSDRPixelFormat: true
            ),
            "1080p 及以下 2× 保持原生分辨率 ANE 硬件光流，不降画质"
        )
        XCTAssertEqual(OpticalFlowResolutionPlanner.lowLatencyExponent(forInterpolatedFrames: 3), 2)
        XCTAssertFalse(
            RemoteOpticalFlowBudgetPlanner.shouldUseHybridFlowWarp(
                sourceWidth: 3840,
                sourceHeight: 2160,
                targetFPS: .fps120,
                isHDR: true,
                isDolbyVision: false,
                is8BitSDRPixelFormat: true
            )
        )
        XCTAssertFalse(
            RemoteOpticalFlowBudgetPlanner.shouldUseHybridFlowWarp(
                sourceWidth: 3840,
                sourceHeight: 2160,
                targetFPS: .fps120,
                isHDR: false,
                isDolbyVision: false,
                is8BitSDRPixelFormat: false
            )
        )
        XCTAssertFalse(
            RemoteOpticalFlowBudgetPlanner.shouldUseHybridFlowWarp(
                sourceWidth: 960,
                sourceHeight: 540,
                targetFPS: .fps120,
                isHDR: false,
                isDolbyVision: false,
                is8BitSDRPixelFormat: true
            )
        )

        let flowCaps120 = RemoteOpticalFlowBudgetPlanner.flowResolutionCaps(forMaxInterpolatedFrames: 5)
        XCTAssertEqual(flowCaps120.first?.0, 960)
        XCTAssertEqual(flowCaps120.first?.1, 540)
        let flowPlan120 = RemoteOpticalFlowBudgetPlanner.buildHybridFlowCandidates(
            sourceWidth: 3840,
            sourceHeight: 2160,
            maxInterpolatedFrames: 5
        )
        XCTAssertEqual(flowPlan120.count, 2)
        XCTAssertEqual(flowPlan120[0].width, 960)
        XCTAssertEqual(flowPlan120[0].height, 540)
        XCTAssertEqual(flowPlan120[1].width, 640)
        XCTAssertEqual(flowPlan120[1].height, 360)

        XCTAssertEqual(
            FlowVectorCalibrator.selectOptimalFlowSourceFormat(from: [kCVPixelFormatType_64RGBAHalf, kCVPixelFormatType_32BGRA]),
            kCVPixelFormatType_32BGRA
        )
        XCTAssertEqual(
            FlowVectorCalibrator.selectOptimalFlowSourceFormat(from: [kCVPixelFormatType_64RGBAHalf, kCVPixelFormatType_32BGRA, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange]),
            kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        )
        XCTAssertEqual(FlowVectorCalibrator.decodeFloat16(FlowVectorCalibrator.encodeFloat16(3.5)), 3.5, accuracy: 0.01)
        XCTAssertEqual(FlowVectorCalibrator.decodeFloat16(FlowVectorCalibrator.encodeFloat16(-2.25)), -2.25, accuracy: 0.01)
        XCTAssertEqual(FlowVectorCalibrator.decodeFloat16(FlowVectorCalibrator.encodeFloat16(0.0)), 0.0, accuracy: 0.0001)

        XCTAssertEqual(
            MetalVideoEnhancer.flowMetalPixelFormat(for: kCVPixelFormatType_TwoComponent16Half),
            .rg16Float
        )
        XCTAssertEqual(
            MetalVideoEnhancer.flowMetalPixelFormat(for: kCVPixelFormatType_TwoComponent32Float),
            .rg32Float
        )
        XCTAssertNil(
            MetalVideoEnhancer.flowMetalPixelFormat(for: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange)
        )

        let enhancer = MetalVideoEnhancer()
        XCTAssertNil(enhancer.shaderInitError)
        let metalLayer = CAMetalLayer()
        metalLayer.device = MTLCreateSystemDefaultDevice()
        metalLayer.pixelFormat = .bgra8Unorm
        metalLayer.drawableSize = CGSize(width: 256, height: 144)

        let ioAttrs: [String: Any] = [
            kCVPixelBufferIOSurfacePropertiesKey as String: [:],
            kCVPixelBufferMetalCompatibilityKey as String: true
        ]
        var prevOpt: CVPixelBuffer?
        var currOpt: CVPixelBuffer?
        var fwdOpt: CVPixelBuffer?
        var bwdOpt: CVPixelBuffer?

        XCTAssertEqual(
            CVPixelBufferCreate(
                kCFAllocatorDefault,
                128,
                72,
                kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                ioAttrs as CFDictionary,
                &prevOpt
            ),
            kCVReturnSuccess
        )
        XCTAssertEqual(
            CVPixelBufferCreate(
                kCFAllocatorDefault,
                128,
                72,
                kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                ioAttrs as CFDictionary,
                &currOpt
            ),
            kCVReturnSuccess
        )
        XCTAssertEqual(
            CVPixelBufferCreate(
                kCFAllocatorDefault,
                64,
                36,
                kCVPixelFormatType_TwoComponent16Half,
                ioAttrs as CFDictionary,
                &fwdOpt
            ),
            kCVReturnSuccess
        )
        XCTAssertEqual(
            CVPixelBufferCreate(
                kCFAllocatorDefault,
                64,
                36,
                kCVPixelFormatType_TwoComponent16Half,
                ioAttrs as CFDictionary,
                &bwdOpt
            ),
            kCVReturnSuccess
        )

        let prevBuf = try XCTUnwrap(prevOpt)
        let currBuf = try XCTUnwrap(currOpt)
        let fwdBuf = try XCTUnwrap(fwdOpt)
        let bwdBuf = try XCTUnwrap(bwdOpt)

        func fillPattern(_ buf: CVPixelBuffer, shiftX: Float, shiftY: Float) {
            CVPixelBufferLockBaseAddress(buf, [])
            defer { CVPixelBufferUnlockBaseAddress(buf, []) }
            let w = CVPixelBufferGetWidth(buf)
            let h = CVPixelBufferGetHeight(buf)
            let bpr = CVPixelBufferGetBytesPerRowOfPlane(buf, 0)
            guard let ptr = CVPixelBufferGetBaseAddressOfPlane(buf, 0)?.assumingMemoryBound(to: UInt8.self) else { return }
            for y in 0..<h {
                for x in 0..<w {
                    let sx = Float(x) - shiftX
                    let sy = Float(y) - shiftY
                    let v = 128.0 + 70.0 * sin(sx * 0.25) * cos(sy * 0.30)
                    ptr[y * bpr + x] = UInt8(max(16, min(235, Int(v.rounded()))))
                }
            }
        }
        func fillFlow(_ buf: CVPixelBuffer, dx: Float, dy: Float) {
            CVPixelBufferLockBaseAddress(buf, [])
            defer { CVPixelBufferUnlockBaseAddress(buf, []) }
            let w = CVPixelBufferGetWidth(buf)
            let h = CVPixelBufferGetHeight(buf)
            let bpr = CVPixelBufferGetBytesPerRow(buf)
            guard let ptr = CVPixelBufferGetBaseAddress(buf) else { return }
            let hx = FlowVectorCalibrator.encodeFloat16(dx)
            let hy = FlowVectorCalibrator.encodeFloat16(dy)
            for y in 0..<h {
                let row = ptr.advanced(by: y * bpr).assumingMemoryBound(to: UInt16.self)
                for x in 0..<w {
                    row[x * 2] = hx
                    row[x * 2 + 1] = hy
                }
            }
        }

        fillPattern(prevBuf, shiftX: 0, shiftY: 0)
        fillPattern(currBuf, shiftX: 4, shiftY: 2)

        fillFlow(fwdBuf, dx: 2.0, dy: 1.0)
        let calNormal = try XCTUnwrap(FlowVectorCalibrator.calibrate(prevBuffer: prevBuf, currBuffer: currBuf, forwardFlow: fwdBuf))
        XCTAssertTrue(calNormal.isLocked)
        XCTAssertEqual(calNormal.signX, 1.0)
        XCTAssertEqual(calNormal.signY, 1.0)
        XCTAssertFalse(calNormal.isNormalizedUV)
        XCTAssertLessThan(calNormal.calibratedSAD, calNormal.baselineSAD * 0.5)

        fillFlow(fwdBuf, dx: 2.0, dy: -1.0)
        let calYFlip = try XCTUnwrap(FlowVectorCalibrator.calibrate(prevBuffer: prevBuf, currBuffer: currBuf, forwardFlow: fwdBuf))
        XCTAssertEqual(calYFlip.signX, 1.0)
        XCTAssertEqual(calYFlip.signY, -1.0)

        fillFlow(fwdBuf, dx: -2.0, dy: -1.0)
        let calInv = try XCTUnwrap(FlowVectorCalibrator.calibrate(prevBuffer: prevBuf, currBuffer: currBuf, forwardFlow: fwdBuf))
        XCTAssertEqual(calInv.signX, -1.0)
        XCTAssertEqual(calInv.signY, -1.0)

        fillFlow(fwdBuf, dx: 2.0, dy: 1.0)
        fillFlow(bwdBuf, dx: -2.0, dy: -1.0)

        let status = enhancer.renderFlowWarpedToLayerStatus(
            prevBuffer: prevBuf,
            currBuffer: currBuf,
            forwardFlow: fwdBuf,
            backwardFlow: bwdBuf,
            phase: 0.4,
            flowSignX: calNormal.signX,
            flowSignY: calNormal.signY,
            isNormalizedUV: calNormal.isNormalizedUV,
            on: metalLayer,
            preset: .off,
            strength: .standard,
            aspectFill: false,
            compareMode: .off,
            outputFPS: 120.0,
            thermalState: .nominal
        )
        if MTLCreateSystemDefaultDevice() != nil {
            XCTAssertEqual(status, .rendered)
            XCTAssertTrue(enhancer.activePipelineLabel.contains("光流变形"))
        } else {
            XCTAssertEqual(status, .unavailable)
        }
    }
    func testMetalPyramidOpticalFlowRealMotionAccuracyAndSharpness() async throws {
        guard MTLCreateSystemDefaultDevice() != nil else {
            return
        }
        let width = 640
        let height = 360
        let ioAttrs: [String: Any] = [
            kCVPixelBufferIOSurfacePropertiesKey as String: [:],
            kCVPixelBufferMetalCompatibilityKey as String: true
        ]

        func makeFullRangeBuffer() throws -> CVPixelBuffer {
            var pb: CVPixelBuffer?
            let st = CVPixelBufferCreate(
                kCFAllocatorDefault,
                width,
                height,
                kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
                ioAttrs as CFDictionary,
                &pb
            )
            XCTAssertEqual(st, kCVReturnSuccess)
            return try XCTUnwrap(pb)
        }

        func fillSyntheticScene(_ buf: CVPixelBuffer, blockCenterX: Float, blockCenterY: Float, invertScene: Bool = false) {
            CVPixelBufferLockBaseAddress(buf, [])
            defer { CVPixelBufferUnlockBaseAddress(buf, []) }
            let yBPR = CVPixelBufferGetBytesPerRowOfPlane(buf, 0)
            let uvBPR = CVPixelBufferGetBytesPerRowOfPlane(buf, 1)
            let uvW = CVPixelBufferGetWidthOfPlane(buf, 1)
            let uvH = CVPixelBufferGetHeightOfPlane(buf, 1)
            if let yPtr = CVPixelBufferGetBaseAddressOfPlane(buf, 0)?.assumingMemoryBound(to: UInt8.self) {
                for y in 0..<height {
                    for x in 0..<width {
                        if invertScene {
                            let val = 128.0 + 95.0 * cos(Float(x) * 0.11 - Float(y) * 0.09) * sin(Float(x + y) * 0.05)
                            yPtr[y * yBPR + x] = UInt8(max(0, min(255, Int(val.rounded()))))
                        } else {
                            let dx = Float(x) - blockCenterX
                            let dy = Float(y) - blockCenterY
                            let val: Float
                            if abs(dx) <= 72.0 && abs(dy) <= 52.0 {
                                let nx = dx / 72.0
                                let ny = dy / 52.0
                                let radial = sqrt(nx * nx + ny * ny)
                                val = 148.0 + 68.0 * (nx * 0.65 - ny * 0.45) + 42.0 * cos(radial * 4.5) * exp(-radial * 0.8)
                            } else {
                                val = 36.0 + 12.0 * sin(Float(x) * 0.05) * cos(Float(y) * 0.05)
                            }
                            yPtr[y * yBPR + x] = UInt8(max(0, min(255, Int(val.rounded()))))
                        }
                    }
                }
            }
            if let uvPtr = CVPixelBufferGetBaseAddressOfPlane(buf, 1)?.assumingMemoryBound(to: UInt8.self) {
                for y in 0..<uvH {
                    for x in 0..<uvW {
                        uvPtr[y * uvBPR + x * 2] = 128
                        uvPtr[y * uvBPR + x * 2 + 1] = 128
                    }
                }
            }
        }

        let prevBuf = try makeFullRangeBuffer()
        let currBuf = try makeFullRangeBuffer()
        let gtMidBuf = try makeFullRangeBuffer()
        let cutBuf = try makeFullRangeBuffer()

        fillSyntheticScene(prevBuf, blockCenterX: 280, blockCenterY: 180)
        fillSyntheticScene(currBuf, blockCenterX: 304, blockCenterY: 168)
        fillSyntheticScene(gtMidBuf, blockCenterX: 292, blockCenterY: 174)
        fillSyntheticScene(cutBuf, blockCenterX: 280, blockCenterY: 180, invertScene: true)

        let flowEngine = MetalPyramidOpticalFlowEngine()
        XCTAssertNil(flowEngine.shaderInitError)

        let flowRaw = await flowEngine.estimateFlow(prevBuffer: prevBuf, currBuffer: currBuf)
        let flowResult = try XCTUnwrap(flowRaw)
        XCTAssertFalse(flowResult.isSceneCut, "连续运动帧不应误触发切镜保护")

        func readFlowVector(texture: MTLTexture, normU: Double, normV: Double) -> (dxPx: Float, dyPx: Float) {
            let w = texture.width
            let h = texture.height
            let bpr = w * 4
            var raw = [UInt16](repeating: 0, count: w * h * 2)
            raw.withUnsafeMutableBytes { buf in
                if let base = buf.baseAddress {
                    texture.getBytes(base, bytesPerRow: bpr, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)
                }
            }
            let tx = max(0, min(w - 1, Int((normU * Double(w)).rounded())))
            let ty = max(0, min(h - 1, Int((normV * Double(h)).rounded())))
            let idx = (ty * w + tx) * 2
            let fu = FlowVectorCalibrator.decodeFloat16(raw[idx])
            let fv = FlowVectorCalibrator.decodeFloat16(raw[idx + 1])
            return (fu * Float(width), fv * Float(height))
        }

        let fwdCenter = readFlowVector(texture: flowResult.forwardFlow.texture, normU: 280.0 / Double(width), normV: 180.0 / Double(height))
        XCTAssertEqual(fwdCenter.dxPx, 24.0, accuracy: 3.0, "前向光流 X 位移应精确追踪 +24px 物体运动")
        XCTAssertEqual(fwdCenter.dyPx, -12.0, accuracy: 3.0, "前向光流 Y 位移应精确追踪 -12px 物体运动")

        let bwdCenter = readFlowVector(texture: flowResult.backwardFlow.texture, normU: 304.0 / Double(width), normV: 168.0 / Double(height))
        XCTAssertEqual(bwdCenter.dxPx, -24.0, accuracy: 3.0, "后向光流 X 位移应精确追踪 -24px")
        XCTAssertEqual(bwdCenter.dyPx, 12.0, accuracy: 3.0, "后向光流 Y 位移应精确追踪 +12px")

        let bgVec = readFlowVector(texture: flowResult.forwardFlow.texture, normU: 60.0 / Double(width), normV: 60.0 / Double(height))
        XCTAssertLessThan(hypot(bgVec.dxPx, bgVec.dyPx), 1.5, "静止纹理背景光流应锁定接近 0，避免拖影模糊")

        let cutRaw = await flowEngine.estimateFlow(prevBuffer: prevBuf, currBuffer: cutBuf)
        let cutResult = try XCTUnwrap(cutRaw)
        XCTAssertTrue(cutResult.isSceneCut, "大幅切镜帧对必须触发 scene-cut 保护")

        let prevBox = RemoteSendablePixelBuffer(buffer: prevBuf)
        let currBox = RemoteSendablePixelBuffer(buffer: currBuf)
        let fwdBox = flowResult.forwardFlow
        let bwdBox = flowResult.backwardFlow
        let warpedBGRA: [UInt8] = try await MainActor.run {
            let enhancer = MetalVideoEnhancer()
            XCTAssertNil(enhancer.shaderInitError)
            return try XCTUnwrap(
                enhancer.renderFlowWarpedOffscreenForTesting(
                    prevBuffer: prevBox.buffer,
                    currBuffer: currBox.buffer,
                    forwardFlowTexture: fwdBox.texture,
                    backwardFlowTexture: bwdBox.texture,
                    phase: 0.5,
                    isSceneCut: false
                )
            )
        }

        CVPixelBufferLockBaseAddress(prevBuf, .readOnly)
        CVPixelBufferLockBaseAddress(currBuf, .readOnly)
        CVPixelBufferLockBaseAddress(gtMidBuf, .readOnly)
        defer {
            CVPixelBufferUnlockBaseAddress(gtMidBuf, .readOnly)
            CVPixelBufferUnlockBaseAddress(currBuf, .readOnly)
            CVPixelBufferUnlockBaseAddress(prevBuf, .readOnly)
        }
        let pPtr = try XCTUnwrap(CVPixelBufferGetBaseAddressOfPlane(prevBuf, 0)?.assumingMemoryBound(to: UInt8.self))
        let cPtr = try XCTUnwrap(CVPixelBufferGetBaseAddressOfPlane(currBuf, 0)?.assumingMemoryBound(to: UInt8.self))
        let gPtr = try XCTUnwrap(CVPixelBufferGetBaseAddressOfPlane(gtMidBuf, 0)?.assumingMemoryBound(to: UInt8.self))
        let pBPR = CVPixelBufferGetBytesPerRowOfPlane(prevBuf, 0)
        let cBPR = CVPixelBufferGetBytesPerRowOfPlane(currBuf, 0)
        let gBPR = CVPixelBufferGetBytesPerRowOfPlane(gtMidBuf, 0)

        var warpedBlockErr: Double = 0
        var prevBlockErr: Double = 0
        var blendBlockErr: Double = 0
        var blockSamples = 0
        for y in 140..<210 {
            for x in 242..<342 {
                let offset = (y * width + x) * 4
                let wY = Double(warpedBGRA[offset + 1])
                let gY = Double(gPtr[y * gBPR + x])
                let pY = Double(pPtr[y * pBPR + x])
                let cY = Double(cPtr[y * cBPR + x])
                warpedBlockErr += abs(wY - gY)
                prevBlockErr += abs(pY - gY)
                blendBlockErr += abs(0.5 * (pY + cY) - gY)
                blockSamples += 1
            }
        }
        let warpedMAE = warpedBlockErr / Double(blockSamples)
        let uninterpolatedMAE = prevBlockErr / Double(blockSamples)
        let naiveBlendMAE = blendBlockErr / Double(blockSamples)

        XCTAssertLessThan(warpedMAE, uninterpolatedMAE * 0.25, "t=0.5 运动区域必须真正跟随光流位移而非停留在原帧")
        XCTAssertLessThan(warpedMAE, naiveBlendMAE * 0.35, "t=0.5 运动区域必须清晰保真而非前后帧半透明重影")

        var bgErr: Double = 0
        var bgSamples = 0
        for y in 20..<100 {
            for x in 20..<120 {
                let offset = (y * width + x) * 4
                let wY = Double(warpedBGRA[offset + 1])
                let gY = Double(gPtr[y * gBPR + x])
                bgErr += abs(wY - gY)
                bgSamples += 1
            }
        }
        let bgMAE = bgErr / Double(bgSamples)
        XCTAssertLessThan(bgMAE, 4.0, "静止背景必须零降质直出")
    }
    func testRemoteSourceNormalizationAndVariantSwitchMetalFlow() async throws {
        XCTAssertTrue(RemoteOpticalFlowBudgetPlanner.shouldForceNormalizeSourceBuffer(hasNormPool: true))
        XCTAssertFalse(RemoteOpticalFlowBudgetPlanner.shouldForceNormalizeSourceBuffer(hasNormPool: false))

        let plan1440 = RemoteOpticalFlowBudgetPlanner.buildRemoteCandidatePlan(
            sourceWidth: 1440,
            sourceHeight: 810,
            maxInterpolatedFrames: 1
        )
        XCTAssertGreaterThanOrEqual(plan1440.count, 2, "1440x810 必须保留 1280x720 16-aligned 安全降级档")
        XCTAssertEqual(plan1440[0].width, 1440)
        XCTAssertEqual(plan1440[1].width, 1280)
        XCTAssertEqual(plan1440[1].height, 720)

        guard MTLCreateSystemDefaultDevice() != nil else {
            return
        }

        final class BatchRecorder: @unchecked Sendable {
            private let lock = NSLock()
            private var emittedMetalBatches = 0
            private var totalInterpolated = 0
            private var lastPTS: Double = -1
            private var monotonicOK = true

            func record(_ frames: [RemoteOpticalFlowOutputFrame], delta: Int) {
                lock.lock()
                let hasMetalWarp = frames.contains {
                    if case .metalFlowWarped = $0.payload { return true }
                    return false
                }
                if hasMetalWarp {
                    emittedMetalBatches += 1
                }
                totalInterpolated += delta
                for frame in frames {
                    if frame.pts <= lastPTS {
                        monotonicOK = false
                    }
                    lastPTS = frame.pts
                }
                lock.unlock()
            }

            func snapshot() -> (batches: Int, interpolated: Int, monotonic: Bool) {
                lock.lock()
                let out = (emittedMetalBatches, totalInterpolated, monotonicOK)
                lock.unlock()
                return out
            }
        }

        let recorder = BatchRecorder()
        let worker = RemoteStreamOpticalFlowWorker(
            targetFPS: .fps60,
            sourceFPS: 25.0,
            enginePreference: .gpu4KNative
        ) { frames, delta, _, _ in
            recorder.record(frames, delta: delta)
        }

        func makeBuffer(width: Int, height: Int, shift: Float) throws -> CVPixelBuffer {
            var pb: CVPixelBuffer?
            let ioAttrs: [String: Any] = [
                kCVPixelBufferIOSurfacePropertiesKey as String: [:],
                kCVPixelBufferMetalCompatibilityKey as String: true
            ]
            XCTAssertEqual(
                CVPixelBufferCreate(kCFAllocatorDefault, width, height, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, ioAttrs as CFDictionary, &pb),
                kCVReturnSuccess
            )
            let buf = try XCTUnwrap(pb)
            CVPixelBufferLockBaseAddress(buf, [])
            if let base = CVPixelBufferGetBaseAddressOfPlane(buf, 0)?.assumingMemoryBound(to: UInt8.self) {
                let bpr = CVPixelBufferGetBytesPerRowOfPlane(buf, 0)
                for y in stride(from: 0, to: height, by: 2) {
                    for x in stride(from: 0, to: width, by: 2) {
                        let v = UInt8(max(16, min(235, Int(128 + 60 * sin((Float(x) - shift) * 0.08) * cos(Float(y) * 0.08)))))
                        base[y * bpr + x] = v
                    }
                }
            }
            CVPixelBufferUnlockBaseAddress(buf, [])
            return buf
        }

        for i in 0..<4 {
            let buf = try makeBuffer(width: 1440, height: 810, shift: Float(i * 4))
            worker.submitFrame(pts: Double(i) * 0.04, box: RemoteSendablePixelBuffer(buffer: buf))
        }
        let preDeadline = Date().addingTimeInterval(3.0)
        while recorder.snapshot().batches < 2 && Date() < preDeadline {
            try await Task.sleep(for: .milliseconds(25))
        }

        worker.reconfigure(targetFPS: .fps120, sourceFPS: 25.0)
        for i in 0..<4 {
            let pts = 1.0 + Double(i) * 0.04
            let buf = try makeBuffer(width: 1920, height: 1080, shift: Float(i * 6))
            worker.submitFrame(pts: pts, box: RemoteSendablePixelBuffer(buffer: buf))
        }
        let postDeadline = Date().addingTimeInterval(4.0)
        while (recorder.snapshot().batches < 4 || recorder.snapshot().interpolated <= 10) && Date() < postDeadline {
            try await Task.sleep(for: .milliseconds(25))
        }

        let snap = recorder.snapshot()
        XCTAssertGreaterThanOrEqual(snap.batches, 4, "60/120fps 跨分辨率切换后必须稳定输出 Metal GPU 原生光流变形帧")
        XCTAssertGreaterThan(snap.interpolated, 10)
        XCTAssertTrue(monotonicSnapshotIfNeeded(snap.monotonic), "跨分辨率重配后的输出帧时间戳必须严格递增")
    }

    private func monotonicSnapshotIfNeeded(_ v: Bool) -> Bool { v }
    func testMetalPyramidAntiGhostingAndSharpMovingEdge() async throws {
        guard MTLCreateSystemDefaultDevice() != nil else {
            return
        }
        let width = 640
        let height = 360
        let ioAttrs: [String: Any] = [
            kCVPixelBufferIOSurfacePropertiesKey as String: [:],
            kCVPixelBufferMetalCompatibilityKey as String: true
        ]

        func makeFullRangeBuffer() throws -> CVPixelBuffer {
            var pb: CVPixelBuffer?
            let st = CVPixelBufferCreate(
                kCFAllocatorDefault,
                width,
                height,
                kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
                ioAttrs as CFDictionary,
                &pb
            )
            XCTAssertEqual(st, kCVReturnSuccess)
            return try XCTUnwrap(pb)
        }

        func fillSilhouette(_ buf: CVPixelBuffer, centerX: Float, centerY: Float) {
            CVPixelBufferLockBaseAddress(buf, [])
            defer { CVPixelBufferUnlockBaseAddress(buf, []) }
            let yBPR = CVPixelBufferGetBytesPerRowOfPlane(buf, 0)
            let uvBPR = CVPixelBufferGetBytesPerRowOfPlane(buf, 1)
            let uvW = CVPixelBufferGetWidthOfPlane(buf, 1)
            let uvH = CVPixelBufferGetHeightOfPlane(buf, 1)
            if let yPtr = CVPixelBufferGetBaseAddressOfPlane(buf, 0)?.assumingMemoryBound(to: UInt8.self) {
                for y in 0..<height {
                    for x in 0..<width {
                        let dx = Float(x) - centerX
                        let dy = Float(y) - centerY
                        let val: Float
                        if abs(dx) <= 80.0 && abs(dy) <= 60.0 {
                            let nx = dx / 80.0
                            let ny = dy / 60.0
                            val = 180.0 + 35.0 * (nx * 0.65 - ny * 0.35)
                        } else {
                            val = 30.0 + 8.0 * sin(Float(x) * 0.05) * cos(Float(y) * 0.05)
                        }
                        yPtr[y * yBPR + x] = UInt8(max(0, min(255, Int(val.rounded()))))
                    }
                }
            }
            if let uvPtr = CVPixelBufferGetBaseAddressOfPlane(buf, 1)?.assumingMemoryBound(to: UInt8.self) {
                for y in 0..<uvH {
                    for x in 0..<uvW {
                        uvPtr[y * uvBPR + x * 2] = 128
                        uvPtr[y * uvBPR + x * 2 + 1] = 128
                    }
                }
            }
        }

        let prevBuf = try makeFullRangeBuffer()
        let currBuf = try makeFullRangeBuffer()
        fillSilhouette(prevBuf, centerX: 260, centerY: 180)
        fillSilhouette(currBuf, centerX: 280, centerY: 180)

        let flowEngine = MetalPyramidOpticalFlowEngine()
        XCTAssertNil(flowEngine.shaderInitError)
        let flowRaw = await flowEngine.estimateFlow(prevBuffer: prevBuf, currBuffer: currBuf)
        let flowResult = try XCTUnwrap(flowRaw)

        let prevBox = RemoteSendablePixelBuffer(buffer: prevBuf)
        let currBox = RemoteSendablePixelBuffer(buffer: currBuf)
        let fwdBox = flowResult.forwardFlow
        let bwdBox = flowResult.backwardFlow
        let warpedBGRA: [UInt8] = try await MainActor.run {
            let enhancer = MetalVideoEnhancer()
            XCTAssertNil(enhancer.shaderInitError)
            return try XCTUnwrap(
                enhancer.renderFlowWarpedOffscreenForTesting(
                    prevBuffer: prevBox.buffer,
                    currBuffer: currBox.buffer,
                    forwardFlowTexture: fwdBox.texture,
                    backwardFlowTexture: bwdBox.texture,
                    phase: 0.5,
                    isSceneCut: false
                )
            )
        }

        // 检查右前沿与左后沿遮挡带 (x in 332..<368, y in 140..<220) 的虚影比例与边缘锐度
        var ghostPixels = 0
        var totalBandPixels = 0
        var maxEdgeStep = 0
        for y in 140..<220 {
            for x in 332..<368 {
                let lum = Int(warpedBGRA[(y * width + x) * 4 + 1])
                if lum >= 75 && lum <= 155 {
                    ghostPixels += 1
                }
                totalBandPixels += 1
            }
            for x in 342..<358 {
                let lumA = Int(warpedBGRA[(y * width + x) * 4 + 1])
                let lumB = Int(warpedBGRA[(y * width + x + 2) * 4 + 1])
                maxEdgeStep = max(maxEdgeStep, abs(lumA - lumB))
            }
        }
        let ghostRatio = Double(ghostPixels) / Double(max(1, totalBandPixels))
        XCTAssertLessThan(ghostRatio, 0.10, "遮挡过渡带不应出现大面积 50/50 人物虚影")
        XCTAssertGreaterThanOrEqual(maxEdgeStep, 90, "运动物体边缘在 t=0.5 必须保持陡峭清晰而非拖尾模糊")
    }
    func testMetalPyramidFastPanNoFalseSceneCutAndWarpSharpness() async throws {
        XCTAssertFalse(MetalPyramidOpticalFlowEngine.evaluateSceneCut(rawSAD: 0.28, warpedSAD: 0.08))
        XCTAssertFalse(MetalPyramidOpticalFlowEngine.evaluateSceneCut(rawSAD: 0.25, warpedSAD: 0.18))
        XCTAssertTrue(MetalPyramidOpticalFlowEngine.evaluateSceneCut(rawSAD: 0.45, warpedSAD: 0.41))

        guard MTLCreateSystemDefaultDevice() != nil else {
            return
        }
        let width = 640
        let height = 360
        let ioAttrs: [String: Any] = [
            kCVPixelBufferIOSurfacePropertiesKey as String: [:],
            kCVPixelBufferMetalCompatibilityKey as String: true
        ]

        func makeFullRangeBuffer() throws -> CVPixelBuffer {
            var pb: CVPixelBuffer?
            let st = CVPixelBufferCreate(
                kCFAllocatorDefault,
                width,
                height,
                kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
                ioAttrs as CFDictionary,
                &pb
            )
            XCTAssertEqual(st, kCVReturnSuccess)
            return try XCTUnwrap(pb)
        }

        func fillPanScene(_ buf: CVPixelBuffer, shiftX: Float) {
            CVPixelBufferLockBaseAddress(buf, [])
            defer { CVPixelBufferUnlockBaseAddress(buf, []) }
            let yBPR = CVPixelBufferGetBytesPerRowOfPlane(buf, 0)
            let uvBPR = CVPixelBufferGetBytesPerRowOfPlane(buf, 1)
            let uvW = CVPixelBufferGetWidthOfPlane(buf, 1)
            let uvH = CVPixelBufferGetHeightOfPlane(buf, 1)
            if let yPtr = CVPixelBufferGetBaseAddressOfPlane(buf, 0)?.assumingMemoryBound(to: UInt8.self) {
                for y in 0..<height {
                    for x in 0..<width {
                        let wx = Float(x) - shiftX
                        let nx = wx / Float(width)
                        let ny = Float(y) / Float(height)
                        let chirp = 105.0 + 42.0 * sin(nx * 6.5 + nx * nx * 16.0) * cos(ny * 5.5 + ny * ny * 11.0)
                        let dx1 = wx - 250.0
                        let dy1 = Float(y) - 180.0
                        let spot = 75.0 * exp(-(dx1 * dx1 + dy1 * dy1) / 1400.0)
                        let val = chirp + spot
                        yPtr[y * yBPR + x] = UInt8(max(0, min(255, Int(val.rounded()))))
                    }
                }
            }
            if let uvPtr = CVPixelBufferGetBaseAddressOfPlane(buf, 1)?.assumingMemoryBound(to: UInt8.self) {
                for y in 0..<uvH {
                    for x in 0..<uvW {
                        uvPtr[y * uvBPR + x * 2] = 128
                        uvPtr[y * uvBPR + x * 2 + 1] = 128
                    }
                }
            }
        }

        let prevBuf = try makeFullRangeBuffer()
        let currBuf = try makeFullRangeBuffer()
        let gtMidBuf = try makeFullRangeBuffer()
        fillPanScene(prevBuf, shiftX: 0)
        fillPanScene(currBuf, shiftX: 44)
        fillPanScene(gtMidBuf, shiftX: 22)

        let flowEngine = MetalPyramidOpticalFlowEngine()
        XCTAssertNil(flowEngine.shaderInitError)
        let flowRaw = await flowEngine.estimateFlow(prevBuffer: prevBuf, currBuffer: currBuf)
        let flowResult = try XCTUnwrap(flowRaw)
        XCTAssertFalse(flowResult.isSceneCut, "快速水平横移镜头 (+44px/+264px@4K) 不应误判切镜")

        let prevBox = RemoteSendablePixelBuffer(buffer: prevBuf)
        let currBox = RemoteSendablePixelBuffer(buffer: currBuf)
        let fwdBox = flowResult.forwardFlow
        let bwdBox = flowResult.backwardFlow
        let warpedBGRA: [UInt8] = try await MainActor.run {
            let enhancer = MetalVideoEnhancer()
            XCTAssertNil(enhancer.shaderInitError)
            return try XCTUnwrap(
                enhancer.renderFlowWarpedOffscreenForTesting(
                    prevBuffer: prevBox.buffer,
                    currBuffer: currBox.buffer,
                    forwardFlowTexture: fwdBox.texture,
                    backwardFlowTexture: bwdBox.texture,
                    phase: 0.5,
                    isSceneCut: false
                )
            )
        }

        CVPixelBufferLockBaseAddress(prevBuf, .readOnly)
        CVPixelBufferLockBaseAddress(currBuf, .readOnly)
        CVPixelBufferLockBaseAddress(gtMidBuf, .readOnly)
        defer {
            CVPixelBufferUnlockBaseAddress(gtMidBuf, .readOnly)
            CVPixelBufferUnlockBaseAddress(currBuf, .readOnly)
            CVPixelBufferUnlockBaseAddress(prevBuf, .readOnly)
        }
        let pPtr = try XCTUnwrap(CVPixelBufferGetBaseAddressOfPlane(prevBuf, 0)?.assumingMemoryBound(to: UInt8.self))
        let cPtr = try XCTUnwrap(CVPixelBufferGetBaseAddressOfPlane(currBuf, 0)?.assumingMemoryBound(to: UInt8.self))
        let gPtr = try XCTUnwrap(CVPixelBufferGetBaseAddressOfPlane(gtMidBuf, 0)?.assumingMemoryBound(to: UInt8.self))
        let pBPR = CVPixelBufferGetBytesPerRowOfPlane(prevBuf, 0)
        let cBPR = CVPixelBufferGetBytesPerRowOfPlane(currBuf, 0)
        let gBPR = CVPixelBufferGetBytesPerRowOfPlane(gtMidBuf, 0)

        var warpErrSum = 0.0
        var blendErrSum = 0.0
        var sampleCount = 0
        for y in stride(from: 64, to: height - 64, by: 2) {
            for x in stride(from: 96, to: width - 96, by: 2) {
                let warpLuma = Double(warpedBGRA[(y * width + x) * 4 + 1])
                let gtLuma = Double(gPtr[y * gBPR + x])
                let blendLuma = 0.5 * (Double(pPtr[y * pBPR + x]) + Double(cPtr[y * cBPR + x]))
                warpErrSum += abs(warpLuma - gtLuma)
                blendErrSum += abs(blendLuma - gtLuma)
                sampleCount += 1
            }
        }
        let warpMAE = warpErrSum / Double(max(1, sampleCount))
        let blendMAE = blendErrSum / Double(max(1, sampleCount))
        XCTAssertLessThan(warpMAE, blendMAE * 0.65, "快速横移运动 Warp 必须显著优于未对齐混叠")
        XCTAssertLessThan(warpMAE, 6.0, "快速横移运动下 L0 radius=4 + 快速通路仍需保持像素级精度")
    }
    func testMetalPyramidMidpointSplattingZeroGhostAcross120FPSPhases() async throws {
        guard MTLCreateSystemDefaultDevice() != nil else {
            return
        }
        let width = 640
        let height = 360
        let ioAttrs: [String: Any] = [
            kCVPixelBufferIOSurfacePropertiesKey as String: [:],
            kCVPixelBufferMetalCompatibilityKey as String: true
        ]

        func makeFullRangeBuffer() throws -> CVPixelBuffer {
            var pb: CVPixelBuffer?
            let st = CVPixelBufferCreate(
                kCFAllocatorDefault,
                width,
                height,
                kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
                ioAttrs as CFDictionary,
                &pb
            )
            XCTAssertEqual(st, kCVReturnSuccess)
            return try XCTUnwrap(pb)
        }

        func fillSilhouette(_ buf: CVPixelBuffer, centerX: Float, centerY: Float) {
            CVPixelBufferLockBaseAddress(buf, [])
            defer { CVPixelBufferUnlockBaseAddress(buf, []) }
            let yBPR = CVPixelBufferGetBytesPerRowOfPlane(buf, 0)
            let uvBPR = CVPixelBufferGetBytesPerRowOfPlane(buf, 1)
            let uvW = CVPixelBufferGetWidthOfPlane(buf, 1)
            let uvH = CVPixelBufferGetHeightOfPlane(buf, 1)
            if let yPtr = CVPixelBufferGetBaseAddressOfPlane(buf, 0)?.assumingMemoryBound(to: UInt8.self) {
                for y in 0..<height {
                    for x in 0..<width {
                        let dx = Float(x) - centerX
                        let dy = Float(y) - centerY
                        let val: Float
                        if abs(dx) <= 80.0 && abs(dy) <= 60.0 {
                            let nx = dx / 80.0
                            let ny = dy / 60.0
                            val = 185.0 + 30.0 * (nx * 0.65 - ny * 0.35)
                        } else {
                            val = 30.0 + 8.0 * sin(Float(x) * 0.05) * cos(Float(y) * 0.05)
                        }
                        yPtr[y * yBPR + x] = UInt8(max(0, min(255, Int(val.rounded()))))
                    }
                }
            }
            if let uvPtr = CVPixelBufferGetBaseAddressOfPlane(buf, 1)?.assumingMemoryBound(to: UInt8.self) {
                for y in 0..<uvH {
                    for x in 0..<uvW {
                        uvPtr[y * uvBPR + x * 2] = 128
                        uvPtr[y * uvBPR + x * 2 + 1] = 128
                    }
                }
            }
        }

        let prevBuf = try makeFullRangeBuffer()
        let currBuf = try makeFullRangeBuffer()
        fillSilhouette(prevBuf, centerX: 248, centerY: 180)
        fillSilhouette(currBuf, centerX: 288, centerY: 180)

        let flowEngine = MetalPyramidOpticalFlowEngine()
        XCTAssertNil(flowEngine.shaderInitError)
        let flowRaw = await flowEngine.estimateFlow(prevBuffer: prevBuf, currBuffer: currBuf)
        let flowResult = try XCTUnwrap(flowRaw)

        let prevBox = RemoteSendablePixelBuffer(buffer: prevBuf)
        let currBox = RemoteSendablePixelBuffer(buffer: currBuf)
        let fwdBox = flowResult.forwardFlow
        let bwdBox = flowResult.backwardFlow

        for phase in [Float(0.2), Float(0.4), Float(0.6), Float(0.8)] {
            let warpedBGRA: [UInt8] = try await MainActor.run {
                let enhancer = MetalVideoEnhancer()
                XCTAssertNil(enhancer.shaderInitError)
                return try XCTUnwrap(
                    enhancer.renderFlowWarpedOffscreenForTesting(
                        prevBuffer: prevBox.buffer,
                        currBuffer: currBox.buffer,
                        forwardFlowTexture: fwdBox.texture,
                        backwardFlowTexture: bwdBox.texture,
                        phase: phase,
                        isSceneCut: false
                    )
                )
            }

            let leftEdge = Int((168.0 + 40.0 * Double(phase)).rounded())
            let rightEdge = Int((328.0 + 40.0 * Double(phase)).rounded())
            let centerX = Int((248.0 + 40.0 * Double(phase)).rounded())

            // 1. 运动物体中心保持清晰高亮
            var centerSum = 0.0
            var centerCnt = 0
            for y in 150..<210 {
                for x in (centerX - 10)..<(centerX + 10) {
                    centerSum += Double(warpedBGRA[(y * width + x) * 4 + 1])
                    centerCnt += 1
                }
            }
            XCTAssertGreaterThan(centerSum / Double(max(1, centerCnt)), 155.0, "phase=\(phase) 运动前景中心需精确随动")

            // 2. 右侧前遮挡静态背景（curr 已被人物吞没，prev 仍清晰）：即便在 phase=0.6/0.8 也必须取 prev 清晰背景
            if rightEdge + 5 < 366 {
                var leadSum = 0.0
                var leadCnt = 0
                for y in 140..<220 {
                    for x in (rightEdge + 4)..<366 {
                        leadSum += Double(warpedBGRA[(y * width + x) * 4 + 1])
                        leadCnt += 1
                    }
                }
                XCTAssertLessThan(leadSum / Double(max(1, leadCnt)), 55.0, "phase=\(phase) 右前沿遮挡区不得出现前景反叠重影")
            }

            // 3. 左侧后露出静态背景（prev 曾被人物遮挡，curr 已露出背景）：即便在 phase=0.2/0.4 也必须取 curr 清晰背景
            if 170 < leftEdge - 4 {
                var trailSum = 0.0
                var trailCnt = 0
                for y in 140..<220 {
                    for x in 170..<(leftEdge - 4) {
                        trailSum += Double(warpedBGRA[(y * width + x) * 4 + 1])
                        trailCnt += 1
                    }
                }
                XCTAssertLessThan(trailSum / Double(max(1, trailCnt)), 55.0, "phase=\(phase) 左后沿露出区不得出现残留半透明虚影")
            }

            // 4. 边界锐度检查
            var maxEdgeStep = 0
            for y in 140..<220 {
                for x in (rightEdge - 10)..<(rightEdge + 10) {
                    let lumA = Int(warpedBGRA[(y * width + x) * 4 + 1])
                    let lumB = Int(warpedBGRA[(y * width + x + 2) * 4 + 1])
                    maxEdgeStep = max(maxEdgeStep, abs(lumA - lumB))
                }
            }
            XCTAssertGreaterThanOrEqual(maxEdgeStep, 90, "phase=\(phase) 运动轮廓边界必须保持陡峭清晰")
        }
    }
    @MainActor
    func testHDR10EightBitMetalPathAndLoadPreservesFallbackCallbacks() {
        // 1. 8-bit 420v/420f 与 10-bit x420/xf20 HDR10 均允许走 Metal EDR/光流变形；仅杜比视界保持直通边界
        XCTAssertTrue(
            OpticalFlowPlayerController.canUseMetalDirectPath(
                isDolbyVision: false,
                isHDRContent: true,
                pixelFormat: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
            )
        )
        XCTAssertTrue(
            OpticalFlowPlayerController.canUseMetalDirectPath(
                isDolbyVision: false,
                isHDRContent: true,
                pixelFormat: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
            )
        )
        XCTAssertTrue(
            OpticalFlowPlayerController.canUseMetalDirectPath(
                isDolbyVision: false,
                isHDRContent: true,
                pixelFormat: kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
            )
        )
        XCTAssertFalse(
            OpticalFlowPlayerController.canUseMetalDirectPath(
                isDolbyVision: true,
                isHDRContent: true,
                pixelFormat: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
            )
        )
        XCTAssertTrue(
            OpticalFlowPlayerController.canUseMetalDirectPath(
                isDolbyVision: false,
                isHDRContent: false,
                pixelFormat: kCVPixelFormatType_32BGRA
            )
        )

        // 2. load() 切换流前只应清理播放器实例，绝不能抹除上层挂载的自动降级回调；stop() 退出才全清
        let controller = OpticalFlowPlayerController()
        var streamFailedFired = false
        var trackUnplayableFired = false
        controller.onRemoteStreamFailed = { _ in
            streamFailedFired = true
            return true
        }
        controller.onRemoteVideoTrackUnplayable = { _ in trackUnplayableFired = true }

        controller.load(
            url: URL(string: "https://example.com/test_4k.mp4")!,
            spatial2x: false,
            targetFPS: .fps60,
            autoPlay: false,
            enableInterpolation: true
        )
        XCTAssertNotNil(controller.onRemoteStreamFailed, "load() 切换清晰度时必须保留 onRemoteStreamFailed 自动降级回调")
        XCTAssertNotNil(controller.onRemoteVideoTrackUnplayable, "load() 切换清晰度时必须保留 onRemoteVideoTrackUnplayable 回调")
        let handledFailure = controller.onRemoteStreamFailed?("probe")
        XCTAssertEqual(handledFailure, true)
        controller.onRemoteVideoTrackUnplayable?("probe")
        XCTAssertTrue(streamFailedFired)
        XCTAssertTrue(trackUnplayableFired)

        controller.stop()
        XCTAssertNil(controller.onRemoteStreamFailed, "stop() 销毁播放会话时才应释放回调")
        XCTAssertNil(controller.onRemoteVideoTrackUnplayable, "stop() 销毁播放会话时才应释放回调")
    }
    func testHDR10PQZeroBlackNoNaNAndFlowAnomalyTelemetry() async throws {
        // 1. 验证 RuntimeTelemetrySample diag 尾标按需附加且全零时保持兼容格式
        let cleanSample = RuntimeTelemetrySample(
            playbackState: "播放中",
            mediaTime: 10.0,
            width: 3840,
            height: 2160,
            sourceFPS: 24.0,
            outputFPS: 120.0,
            droppedFrames: 0,
            aneInterpolated: 100,
            aneSkipped: 0,
            aneFailed: 0,
            anePresented: 120,
            aneAvgMs: 5.0,
            verdictLabel: "ANE光流生效",
            thermalLevel: .nominal
        )
        XCTAssertFalse(cleanSample.formatLogLine().contains("diag("))

        let anomalySample = RuntimeTelemetrySample(
            playbackState: "播放中",
            mediaTime: 25.0,
            width: 3840,
            height: 2160,
            sourceFPS: 24.0,
            outputFPS: 90.0,
            droppedFrames: 2,
            aneInterpolated: 200,
            aneSkipped: 0,
            aneFailed: 0,
            anePresented: 240,
            aneAvgMs: 5.2,
            sceneCuts: 2,
            flowAnomalies: 1,
            bufferStalls: 3,
            verdictLabel: "ANE光流生效",
            thermalLevel: .nominal
        )
        XCTAssertTrue(anomalySample.formatLogLine().contains("diag(cut=2,anom=1,stall=3)"))

        guard MTLCreateSystemDefaultDevice() != nil else {
            return
        }

        // 2. 验证 420v PQ HDR10 纯黑背景（Y=16 -> 0.0 -> pow(0) Fast-Math）+ 运动前景零 NaN 花屏
        let width = 480
        let height = 270
        let ioAttrs: [String: Any] = [
            kCVPixelBufferIOSurfacePropertiesKey as String: [:],
            kCVPixelBufferMetalCompatibilityKey as String: true
        ]
        func makePQBuffer(centerX: Float) throws -> CVPixelBuffer {
            var pb: CVPixelBuffer?
            let st = CVPixelBufferCreate(
                kCFAllocatorDefault,
                width,
                height,
                kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                ioAttrs as CFDictionary,
                &pb
            )
            XCTAssertEqual(st, kCVReturnSuccess)
            let buf = try XCTUnwrap(pb)
            CVBufferSetAttachment(buf, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_2020, .shouldPropagate)
            CVBufferSetAttachment(buf, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ, .shouldPropagate)
            CVBufferSetAttachment(buf, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_2020, .shouldPropagate)

            CVPixelBufferLockBaseAddress(buf, [])
            defer { CVPixelBufferUnlockBaseAddress(buf, []) }
            let yBPR = CVPixelBufferGetBytesPerRowOfPlane(buf, 0)
            let uvBPR = CVPixelBufferGetBytesPerRowOfPlane(buf, 1)
            let uvW = CVPixelBufferGetWidthOfPlane(buf, 1)
            let uvH = CVPixelBufferGetHeightOfPlane(buf, 1)
            if let yPtr = CVPixelBufferGetBaseAddressOfPlane(buf, 0)?.assumingMemoryBound(to: UInt8.self) {
                for y in 0..<height {
                    for x in 0..<width {
                        let inBox = abs(Float(x) - centerX) <= 50.0 && abs(Float(y) - 135.0) <= 45.0
                        yPtr[y * yBPR + x] = inBox ? 165 : 16
                    }
                }
            }
            if let uvPtr = CVPixelBufferGetBaseAddressOfPlane(buf, 1)?.assumingMemoryBound(to: UInt8.self) {
                for y in 0..<uvH {
                    for x in 0..<uvW {
                        uvPtr[y * uvBPR + x * 2] = 128
                        uvPtr[y * uvBPR + x * 2 + 1] = 128
                    }
                }
            }
            return buf
        }

        let prevPQ = try makePQBuffer(centerX: 190)
        let currPQ = try makePQBuffer(centerX: 222)
        XCTAssertTrue(MetalVideoEnhancer.isPQTransferBuffer(prevPQ))

        let flowEngine = MetalPyramidOpticalFlowEngine()
        XCTAssertNil(flowEngine.shaderInitError)
        let flowRaw = await flowEngine.estimateFlow(prevBuffer: prevPQ, currBuffer: currPQ)
        let flowResult = try XCTUnwrap(flowRaw)
        XCTAssertEqual(flowResult.nonFiniteFlowCount, 0, "Metal 光流输出不得包含 NaN/Inf")
        XCTAssertTrue(flowResult.outlierFlowRatio.isFinite)

        let prevBox = RemoteSendablePixelBuffer(buffer: prevPQ)
        let currBox = RemoteSendablePixelBuffer(buffer: currPQ)
        let fwdBox = flowResult.forwardFlow
        let bwdBox = flowResult.backwardFlow

        let warpedBGRA: [UInt8] = try await MainActor.run {
            let enhancer = MetalVideoEnhancer()
            XCTAssertNil(enhancer.shaderInitError)
            return try XCTUnwrap(
                enhancer.renderFlowWarpedOffscreenForTesting(
                    prevBuffer: prevBox.buffer,
                    currBuffer: currBox.buffer,
                    forwardFlowTexture: fwdBox.texture,
                    backwardFlowTexture: bwdBox.texture,
                    phase: 0.4,
                    isSceneCut: false
                )
            )
        }

        // 纯黑背景区 (Y=16 -> PQ 0.0) 在 SDR 709 映射下必须保持干净纯黑，绝不能因 pow(0) 溢出变荧光/花屏
        var maxBlackChannel: UInt8 = 0
        for y in 15..<55 {
            for x in 15..<75 {
                let idx = (y * width + x) * 4
                maxBlackChannel = max(maxBlackChannel, warpedBGRA[idx], warpedBGRA[idx + 1], warpedBGRA[idx + 2])
            }
        }
        XCTAssertLessThanOrEqual(maxBlackChannel, 16, "HDR10 PQ 纯黑区域不得产生 NaN 溢出色块")
    }
    func testPrecompiledMetallibAndTrueEDRHDR10TenBitPipeline() async throws {
        // 1. 预编译 default.metallib 与双引擎初始化必须全部就绪
        let dev = try XCTUnwrap(MTLCreateSystemDefaultDevice())
        XCTAssertTrue(MetalShaderLibrary.isPrecompiledLibraryAvailable(device: dev), "App Bundle 必须包含预编译 default.metallib")

        // 2. 构建 10-bit P010 (x420) BT.2020 + ST 2084 PQ 测试帧（左半纯黑、右半 HDR 高亮）
        let width = 128
        let height = 64
        func makeTenBitPQBuffer() throws -> CVPixelBuffer {
            var pb: CVPixelBuffer?
            let ioAttrs: [String: Any] = [
                kCVPixelBufferIOSurfacePropertiesKey as String: [:],
                kCVPixelBufferMetalCompatibilityKey as String: true
            ]
            let st = CVPixelBufferCreate(
                kCFAllocatorDefault,
                width,
                height,
                kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange,
                ioAttrs as CFDictionary,
                &pb
            )
            XCTAssertEqual(st, kCVReturnSuccess)
            let buf = try XCTUnwrap(pb)
            CVBufferSetAttachment(buf, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_2020, .shouldPropagate)
            CVBufferSetAttachment(buf, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ, .shouldPropagate)
            CVBufferSetAttachment(buf, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_2020, .shouldPropagate)

            CVPixelBufferLockBaseAddress(buf, [])
            defer { CVPixelBufferUnlockBaseAddress(buf, []) }
            let yBPR = CVPixelBufferGetBytesPerRowOfPlane(buf, 0)
            let uvBPR = CVPixelBufferGetBytesPerRowOfPlane(buf, 1)
            let uvW = CVPixelBufferGetWidthOfPlane(buf, 1)
            let uvH = CVPixelBufferGetHeightOfPlane(buf, 1)
            if let yBase = CVPixelBufferGetBaseAddressOfPlane(buf, 0) {
                for y in 0..<height {
                    let row = yBase.advanced(by: y * yBPR).assumingMemoryBound(to: UInt16.self)
                    for x in 0..<width {
                        let yCode: UInt16 = (x >= width / 2) ? (880 << 6) : (64 << 6)
                        row[x] = yCode
                    }
                }
            }
            if let uvBase = CVPixelBufferGetBaseAddressOfPlane(buf, 1) {
                let neutral = UInt16(512 << 6)
                for y in 0..<uvH {
                    let row = uvBase.advanced(by: y * uvBPR).assumingMemoryBound(to: UInt16.self)
                    for x in 0..<uvW {
                        row[x * 2] = neutral
                        row[x * 2 + 1] = neutral
                    }
                }
            }
            return buf
        }

        let prev10 = try makeTenBitPQBuffer()
        let curr10 = try makeTenBitPQBuffer()

        let flowEngine = MetalPyramidOpticalFlowEngine()
        XCTAssertNil(flowEngine.shaderInitError, "MetalPyramidOpticalFlowEngine 必须成功加载预编译着色器")
        let flowRaw = await flowEngine.estimateFlow(prevBuffer: prev10, currBuffer: curr10)
        let flowRes = try XCTUnwrap(flowRaw)
        XCTAssertEqual(flowRes.nonFiniteFlowCount, 0)

        let prevBox = RemoteSendablePixelBuffer(buffer: prev10)
        let currBox = RemoteSendablePixelBuffer(buffer: curr10)
        let fwdBox = flowRes.forwardFlow
        let bwdBox = flowRes.backwardFlow

        let edrFloats: [Float] = try await MainActor.run {
            let enhancer = MetalVideoEnhancer()
            XCTAssertNil(enhancer.shaderInitError, "MetalVideoEnhancer 必须成功加载预编译着色器与 EDR 管线")
            return try XCTUnwrap(
                enhancer.renderFlowWarpedEDROffscreenForTesting(
                    prevBuffer: prevBox.buffer,
                    currBuffer: currBox.buffer,
                    forwardFlowTexture: fwdBox.texture,
                    backwardFlowTexture: bwdBox.texture,
                    phase: 0.5,
                    edrHeadroom: 4.0,
                    isSceneCut: false
                )
            )
        }

        XCTAssertEqual(edrFloats.count, width * height * 4)
        var nonFinite = 0
        for v in edrFloats where !v.isFinite {
            nonFinite += 1
        }
        XCTAssertEqual(nonFinite, 0, "FP16 EDR 输出不得含 NaN 或 Inf")

        var darkSum: Float = 0
        var darkCount = 0
        var brightSum: Float = 0
        var brightCount = 0
        for y in 16..<48 {
            for x in 12..<44 {
                let idx = (y * width + x) * 4
                darkSum += (edrFloats[idx] + edrFloats[idx + 1] + edrFloats[idx + 2]) / 3.0
                darkCount += 1
            }
            for x in 84..<116 {
                let idx = (y * width + x) * 4
                brightSum += (edrFloats[idx] + edrFloats[idx + 1] + edrFloats[idx + 2]) / 3.0
                brightCount += 1
            }
        }
        let darkMean = darkSum / Float(max(1, darkCount))
        let brightMean = brightSum / Float(max(1, brightCount))
        XCTAssertLessThanOrEqual(darkMean, 0.02, "10-bit PQ 黑电平 EDR 输出应接近 0 线性亮度")
        XCTAssertGreaterThan(brightMean, 1.5, "10-bit PQ HDR 高亮区在 EDR 下必须突破 SDR 1.0 峰值")
        XCTAssertLessThanOrEqual(brightMean, 4.05, "EDR 软膝压缩后不得超过 headroom 上限")

        // 3. 验证 CAMetalLayer 动态 EDR 切换与 PlaybackBackendControlling 协议遵循
        await MainActor.run {
            let container = SampleBufferDisplayContainerView(frame: CGRect(x: 0, y: 0, width: 320, height: 180))
            let enabledHeadroom = container.configureMetalEDR(isHDRContent: true, isEDREnabled: true, overrideHeadroom: 4.0)
            XCTAssertEqual(enabledHeadroom, 4.0, accuracy: 0.01)
            XCTAssertEqual(container.metalLayer.pixelFormat, .rgba16Float)
            XCTAssertTrue(container.metalLayer.wantsExtendedDynamicRangeContent)

            let disabledHeadroom = container.configureMetalEDR(isHDRContent: true, isEDREnabled: false, overrideHeadroom: 4.0)
            XCTAssertEqual(disabledHeadroom, 1.0, accuracy: 0.01)
            XCTAssertEqual(container.metalLayer.pixelFormat, .bgra8Unorm)
            XCTAssertFalse(container.metalLayer.wantsExtendedDynamicRangeContent)

            let backend: any PlaybackBackendControlling = OpticalFlowPlayerController()
            XCTAssertTrue(backend.isPaused)
        }
    }

    func testMetalPyramidFlashStrobeBypassAndNoGarble() async throws {
        guard MTLCreateSystemDefaultDevice() != nil else {
            return
        }
        let width = 480
        let height = 270
        let ioAttrs: [String: Any] = [
            kCVPixelBufferIOSurfacePropertiesKey as String: [:],
            kCVPixelBufferMetalCompatibilityKey as String: true
        ]

        func makeSceneBuffer(baseLuma: Float, spotBoost: Float) throws -> CVPixelBuffer {
            var pb: CVPixelBuffer?
            let st = CVPixelBufferCreate(
                kCFAllocatorDefault,
                width,
                height,
                kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
                ioAttrs as CFDictionary,
                &pb
            )
            XCTAssertEqual(st, kCVReturnSuccess)
            let buf = try XCTUnwrap(pb)
            CVPixelBufferLockBaseAddress(buf, [])
            defer { CVPixelBufferUnlockBaseAddress(buf, []) }
            let yBPR = CVPixelBufferGetBytesPerRowOfPlane(buf, 0)
            let uvBPR = CVPixelBufferGetBytesPerRowOfPlane(buf, 1)
            let uvW = CVPixelBufferGetWidthOfPlane(buf, 1)
            let uvH = CVPixelBufferGetHeightOfPlane(buf, 1)
            if let yPtr = CVPixelBufferGetBaseAddressOfPlane(buf, 0)?.assumingMemoryBound(to: UInt8.self) {
                for y in 0..<height {
                    for x in 0..<width {
                        let dx = Float(x) - 240.0
                        let dy = Float(y) - 135.0
                        let person = (abs(dx) <= 40.0 && abs(dy) <= 55.0) ? Float(70.0) : Float(0.0)
                        let val = baseLuma + person + spotBoost
                        yPtr[y * yBPR + x] = UInt8(max(0, min(255, Int(val.rounded()))))
                    }
                }
            }
            if let uvPtr = CVPixelBufferGetBaseAddressOfPlane(buf, 1)?.assumingMemoryBound(to: UInt8.self) {
                for y in 0..<uvH {
                    for x in 0..<uvW {
                        uvPtr[y * uvBPR + x * 2] = 128
                        uvPtr[y * uvBPR + x * 2 + 1] = 128
                    }
                }
            }
            return buf
        }

        let prevBuf = try makeSceneBuffer(baseLuma: 35, spotBoost: 0)
        let flashBuf = try makeSceneBuffer(baseLuma: 155, spotBoost: 55)
        let flowEngine = MetalPyramidOpticalFlowEngine()
        XCTAssertNil(flowEngine.shaderInitError)
        let flowRaw = await flowEngine.estimateFlow(prevBuffer: prevBuf, currBuffer: flashBuf)
        let flowResult = try XCTUnwrap(flowRaw)
        XCTAssertEqual(flowResult.fallbackReason, .flashStrobe, "全屏闪光灯跳变必须触发 .flashStrobe 熔断")
        XCTAssertTrue(flowResult.isSceneCut, "闪光灯熔断必须激活 isSceneCut=true 直出最近清晰帧")
        XCTAssertGreaterThanOrEqual(flowResult.meanLumaDelta, 0.065)
    }

    func testMetalPyramidMovingPersonPQDarkNoiseCleanWarp() async throws {
        guard MTLCreateSystemDefaultDevice() != nil else {
            return
        }
        let width = 480
        let height = 270
        let ioAttrs: [String: Any] = [
            kCVPixelBufferIOSurfacePropertiesKey as String: [:],
            kCVPixelBufferMetalCompatibilityKey as String: true
        ]

        func makeNoisyPQPerson(centerX: Float, seedBias: Int) throws -> CVPixelBuffer {
            var pb: CVPixelBuffer?
            let st = CVPixelBufferCreate(
                kCFAllocatorDefault,
                width,
                height,
                kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                ioAttrs as CFDictionary,
                &pb
            )
            XCTAssertEqual(st, kCVReturnSuccess)
            let buf = try XCTUnwrap(pb)
            CVBufferSetAttachment(buf, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_2020, .shouldPropagate)
            CVBufferSetAttachment(buf, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ, .shouldPropagate)
            CVBufferSetAttachment(buf, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_2020, .shouldPropagate)

            CVPixelBufferLockBaseAddress(buf, [])
            defer { CVPixelBufferUnlockBaseAddress(buf, []) }
            let yBPR = CVPixelBufferGetBytesPerRowOfPlane(buf, 0)
            let uvBPR = CVPixelBufferGetBytesPerRowOfPlane(buf, 1)
            let uvW = CVPixelBufferGetWidthOfPlane(buf, 1)
            let uvH = CVPixelBufferGetHeightOfPlane(buf, 1)
            if let yPtr = CVPixelBufferGetBaseAddressOfPlane(buf, 0)?.assumingMemoryBound(to: UInt8.self) {
                for y in 0..<height {
                    for x in 0..<width {
                        let dx = Float(x) - centerX
                        let dy = Float(y) - 135.0
                        let hash = ((x * 73856093) ^ (y * 19349663) ^ (seedBias * 83492791)) & 0x3
                        let noise = Float(hash) - 1.5
                        let base: Float
                        if abs(dx) <= 45.0 && abs(dy) <= 65.0 {
                            base = 175.0 + 20.0 * (dx / 45.0)
                        } else {
                            base = 24.0 + noise * 2.0
                        }
                        yPtr[y * yBPR + x] = UInt8(max(16, min(235, Int(base.rounded()))))
                    }
                }
            }
            if let uvPtr = CVPixelBufferGetBaseAddressOfPlane(buf, 1)?.assumingMemoryBound(to: UInt8.self) {
                for y in 0..<uvH {
                    for x in 0..<uvW {
                        uvPtr[y * uvBPR + x * 2] = 128
                        uvPtr[y * uvBPR + x * 2 + 1] = 128
                    }
                }
            }
            return buf
        }

        let prevBuf = try makeNoisyPQPerson(centerX: 200, seedBias: 1)
        let currBuf = try makeNoisyPQPerson(centerX: 224, seedBias: 2)
        let flowEngine = MetalPyramidOpticalFlowEngine()
        XCTAssertNil(flowEngine.shaderInitError)
        let flowRaw = await flowEngine.estimateFlow(prevBuffer: prevBuf, currBuffer: currBuf)
        let flowResult = try XCTUnwrap(flowRaw)
        XCTAssertEqual(flowResult.nonFiniteFlowCount, 0)
        XCTAssertLessThan(flowResult.outlierFlowRatio, 0.15, "低照度 PQ 噪声背景不得触发大量离群向量")
        XCTAssertEqual(flowResult.fallbackReason, .none)

        let prevBox = RemoteSendablePixelBuffer(buffer: prevBuf)
        let currBox = RemoteSendablePixelBuffer(buffer: currBuf)
        let fwdBox = flowResult.forwardFlow
        let bwdBox = flowResult.backwardFlow
        let warpedBGRA: [UInt8] = try await MainActor.run {
            let enhancer = MetalVideoEnhancer()
            XCTAssertNil(enhancer.shaderInitError)
            return try XCTUnwrap(
                enhancer.renderFlowWarpedOffscreenForTesting(
                    prevBuffer: prevBox.buffer,
                    currBuffer: currBox.buffer,
                    forwardFlowTexture: fwdBox.texture,
                    backwardFlowTexture: bwdBox.texture,
                    phase: 0.5,
                    isSceneCut: flowResult.isSceneCut
                )
            )
        }
        var darkMax: UInt8 = 0
        for y in 15..<45 {
            for x in 15..<55 {
                let idx = (y * width + x) * 4
                darkMax = max(darkMax, warpedBGRA[idx], warpedBGRA[idx + 1], warpedBGRA[idx + 2])
            }
        }
        XCTAssertLessThanOrEqual(darkMax, 28, "PQ 暗噪背景插值输出不得出现荧光花屏块")
    }

    func testMetalPyramidSplatRejectsBrokenHighSpeedVectors() async throws {
        guard let dev = MTLCreateSystemDefaultDevice() else {
            return
        }
        let width = 320
        let height = 180
        let flowW = 128
        let flowH = 72
        let ioAttrs: [String: Any] = [
            kCVPixelBufferIOSurfacePropertiesKey as String: [:],
            kCVPixelBufferMetalCompatibilityKey as String: true
        ]

        func makeSplitFrame() throws -> CVPixelBuffer {
            var pb: CVPixelBuffer?
            let st = CVPixelBufferCreate(
                kCFAllocatorDefault,
                width,
                height,
                kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
                ioAttrs as CFDictionary,
                &pb
            )
            XCTAssertEqual(st, kCVReturnSuccess)
            let buf = try XCTUnwrap(pb)
            CVPixelBufferLockBaseAddress(buf, [])
            defer { CVPixelBufferUnlockBaseAddress(buf, []) }
            let yBPR = CVPixelBufferGetBytesPerRowOfPlane(buf, 0)
            let uvBPR = CVPixelBufferGetBytesPerRowOfPlane(buf, 1)
            let uvW = CVPixelBufferGetWidthOfPlane(buf, 1)
            let uvH = CVPixelBufferGetHeightOfPlane(buf, 1)
            if let yPtr = CVPixelBufferGetBaseAddressOfPlane(buf, 0)?.assumingMemoryBound(to: UInt8.self) {
                for y in 0..<height {
                    for x in 0..<width {
                        yPtr[y * yBPR + x] = (x < 90 && y < 70) ? 235 : 24
                    }
                }
            }
            if let uvPtr = CVPixelBufferGetBaseAddressOfPlane(buf, 1)?.assumingMemoryBound(to: UInt8.self) {
                for y in 0..<uvH {
                    for x in 0..<uvW {
                        uvPtr[y * uvBPR + x * 2] = 128
                        uvPtr[y * uvBPR + x * 2 + 1] = 128
                    }
                }
            }
            return buf
        }

        let prevBuf = try makeSplitFrame()
        let currBuf = try makeSplitFrame()

        let texDesc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rg16Float, width: flowW, height: flowH, mipmapped: false)
        texDesc.usage = [.shaderRead]
        texDesc.storageMode = .shared
        let fwdTex = try XCTUnwrap(dev.makeTexture(descriptor: texDesc))
        let bwdTex = try XCTUnwrap(dev.makeTexture(descriptor: texDesc))

        var fwdData = [UInt16](repeating: 0, count: flowW * flowH * 2)
        var bwdData = [UInt16](repeating: 0, count: flowW * flowH * 2)
        let badVec = FlowVectorCalibrator.encodeFloat16(0.14)
        for y in 4..<18 {
            for x in 4..<24 {
                let idx = (y * flowW + x) * 2
                fwdData[idx] = badVec
                fwdData[idx + 1] = badVec
                bwdData[idx] = badVec
                bwdData[idx + 1] = badVec
            }
        }
        fwdData.withUnsafeBytes { ptr in
            if let base = ptr.baseAddress {
                fwdTex.replace(region: MTLRegionMake2D(0, 0, flowW, flowH), mipmapLevel: 0, withBytes: base, bytesPerRow: flowW * 4)
            }
        }
        bwdData.withUnsafeBytes { ptr in
            if let base = ptr.baseAddress {
                bwdTex.replace(region: MTLRegionMake2D(0, 0, flowW, flowH), mipmapLevel: 0, withBytes: base, bytesPerRow: flowW * 4)
            }
        }

        let prevBox = RemoteSendablePixelBuffer(buffer: prevBuf)
        let currBox = RemoteSendablePixelBuffer(buffer: currBuf)
        let fwdBox = SendableMetalTexture(texture: fwdTex)
        let bwdBox = SendableMetalTexture(texture: bwdTex)
        let warpedBGRA: [UInt8] = try await MainActor.run {
            let enhancer = MetalVideoEnhancer()
            XCTAssertNil(enhancer.shaderInitError)
            return try XCTUnwrap(
                enhancer.renderFlowWarpedOffscreenForTesting(
                    prevBuffer: prevBox.buffer,
                    currBuffer: currBox.buffer,
                    forwardFlowTexture: fwdBox.texture,
                    backwardFlowTexture: bwdBox.texture,
                    phase: 0.5,
                    isSceneCut: false
                )
            )
        }
        var darkRegionMax: UInt8 = 0
        for y in 80..<110 {
            for x in 105..<140 {
                let idx = (y * width + x) * 4
                darkRegionMax = max(darkRegionMax, warpedBGRA[idx + 1])
            }
        }
        XCTAssertLessThan(darkRegionMax, 55, "高速错配离群光流向量不得覆盖静态背景产生花屏亮块")
    }

    func testMetalPyramidLocalFlashZeroWarpNoTearing() async throws {
        guard MTLCreateSystemDefaultDevice() != nil else {
            return
        }
        let width = 320
        let height = 180
        let ioAttrs: [String: Any] = [
            kCVPixelBufferIOSurfacePropertiesKey as String: [:],
            kCVPixelBufferMetalCompatibilityKey as String: true
        ]

        func makeBuffer(flashLuma: Float) throws -> CVPixelBuffer {
            var pb: CVPixelBuffer?
            let st = CVPixelBufferCreate(
                kCFAllocatorDefault,
                width,
                height,
                kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
                ioAttrs as CFDictionary,
                &pb
            )
            XCTAssertEqual(st, kCVReturnSuccess)
            let buf = try XCTUnwrap(pb)
            CVPixelBufferLockBaseAddress(buf, [])
            defer { CVPixelBufferUnlockBaseAddress(buf, []) }
            let yBPR = CVPixelBufferGetBytesPerRowOfPlane(buf, 0)
            let uvBPR = CVPixelBufferGetBytesPerRowOfPlane(buf, 1)
            let uvW = CVPixelBufferGetWidthOfPlane(buf, 1)
            let uvH = CVPixelBufferGetHeightOfPlane(buf, 1)
            if let yPtr = CVPixelBufferGetBaseAddressOfPlane(buf, 0)?.assumingMemoryBound(to: UInt8.self) {
                for y in 0..<height {
                    for x in 0..<width {
                        let inSpot = (x >= 136 && x < 184 && y >= 66 && y < 114) // 48x48 = 2304 / 57600 = 4.0%
                        let val: Float = inSpot ? flashLuma : (28.0 + 4.0 * sin(Float(x) * 0.09) * cos(Float(y) * 0.09))
                        yPtr[y * yBPR + x] = UInt8(max(0, min(255, Int(val.rounded()))))
                    }
                }
            }
            if let uvPtr = CVPixelBufferGetBaseAddressOfPlane(buf, 1)?.assumingMemoryBound(to: UInt8.self) {
                for y in 0..<uvH {
                    for x in 0..<uvW {
                        uvPtr[y * uvBPR + x * 2] = 128
                        uvPtr[y * uvBPR + x * 2 + 1] = 128
                    }
                }
            }
            return buf
        }

        let prevBuf = try makeBuffer(flashLuma: 30)
        let currBuf = try makeBuffer(flashLuma: 245)
        let flowEngine = MetalPyramidOpticalFlowEngine()
        XCTAssertNil(flowEngine.shaderInitError)
        let flowRaw = await flowEngine.estimateFlow(prevBuffer: prevBuf, currBuffer: currBuf)
        let flowResult = try XCTUnwrap(flowRaw)
        XCTAssertEqual(flowResult.nonFiniteFlowCount, 0)

        let prevBox = RemoteSendablePixelBuffer(buffer: prevBuf)
        let currBox = RemoteSendablePixelBuffer(buffer: currBuf)
        let fwdBox = flowResult.forwardFlow
        let bwdBox = flowResult.backwardFlow
        let warpedBGRA: [UInt8] = try await MainActor.run {
            let enhancer = MetalVideoEnhancer()
            XCTAssertNil(enhancer.shaderInitError)
            return try XCTUnwrap(
                enhancer.renderFlowWarpedOffscreenForTesting(
                    prevBuffer: prevBox.buffer,
                    currBuffer: currBox.buffer,
                    forwardFlowTexture: fwdBox.texture,
                    backwardFlowTexture: bwdBox.texture,
                    phase: 0.5,
                    isSceneCut: flowResult.isSceneCut
                )
            )
        }

        var surroundMax: UInt8 = 0
        for y in 30..<54 {
            for x in 115..<205 {
                surroundMax = max(surroundMax, warpedBGRA[(y * width + x) * 4 + 1])
            }
        }
        XCTAssertLessThanOrEqual(surroundMax, 45, "4% 局部闪光灯区域不得污染周边暗背景产生撕裂花屏块")
    }

    func testFlowDiagnosticQuadSnapshotRendersValidPNG() async throws {
        guard MTLCreateSystemDefaultDevice() != nil else {
            return
        }
        let width = 320
        let height = 180
        let ioAttrs: [String: Any] = [
            kCVPixelBufferIOSurfacePropertiesKey as String: [:],
            kCVPixelBufferMetalCompatibilityKey as String: true
        ]

        func makeBoxBuffer(centerX: Float) throws -> CVPixelBuffer {
            var pb: CVPixelBuffer?
            let st = CVPixelBufferCreate(
                kCFAllocatorDefault,
                width,
                height,
                kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
                ioAttrs as CFDictionary,
                &pb
            )
            XCTAssertEqual(st, kCVReturnSuccess)
            let buf = try XCTUnwrap(pb)
            CVPixelBufferLockBaseAddress(buf, [])
            defer { CVPixelBufferUnlockBaseAddress(buf, []) }
            let yBPR = CVPixelBufferGetBytesPerRowOfPlane(buf, 0)
            let uvBPR = CVPixelBufferGetBytesPerRowOfPlane(buf, 1)
            let uvW = CVPixelBufferGetWidthOfPlane(buf, 1)
            let uvH = CVPixelBufferGetHeightOfPlane(buf, 1)
            if let yPtr = CVPixelBufferGetBaseAddressOfPlane(buf, 0)?.assumingMemoryBound(to: UInt8.self) {
                for y in 0..<height {
                    for x in 0..<width {
                        let inBox = abs(Float(x) - centerX) <= 30 && abs(Float(y) - 90) <= 30
                        yPtr[y * yBPR + x] = inBox ? 210 : 30
                    }
                }
            }
            if let uvPtr = CVPixelBufferGetBaseAddressOfPlane(buf, 1)?.assumingMemoryBound(to: UInt8.self) {
                for y in 0..<uvH {
                    for x in 0..<uvW {
                        uvPtr[y * uvBPR + x * 2] = 128
                        uvPtr[y * uvBPR + x * 2 + 1] = 128
                    }
                }
            }
            return buf
        }

        let prevBuf = try makeBoxBuffer(centerX: 130)
        let currBuf = try makeBoxBuffer(centerX: 150)
        let flowEngine = MetalPyramidOpticalFlowEngine()
        let flowRaw = await flowEngine.estimateFlow(prevBuffer: prevBuf, currBuffer: currBuf)
        let flowResult = try XCTUnwrap(flowRaw)

        let flowContext = CapturedInterpolationFrameContext(
            prevBuffer: prevBuf,
            currBuffer: currBuf,
            interpolatedBuffer: nil,
            forwardFlow: flowResult.forwardFlow,
            backwardFlow: flowResult.backwardFlow,
            phase: 0.5,
            isSceneCut: flowResult.isSceneCut,
            backendLabel: "原生4K GPU光流",
            ptsSeconds: 12.34,
            statsSummary: "cuts=0 anom=0"
        )
        let flowPNG: Data = try await MainActor.run {
            let enhancer = MetalVideoEnhancer()
            return try XCTUnwrap(FlowDiagnosticSnapshotBuilder.buildQuadPNG(context: flowContext, enhancer: enhancer))
        }
        XCTAssertGreaterThan(flowPNG.count, 4096)
        XCTAssertEqual(Array(flowPNG.prefix(4)), [0x89, 0x50, 0x4E, 0x47])
        let flowImg = try XCTUnwrap(UIImage(data: flowPNG))
        XCTAssertEqual(Int(flowImg.size.width * flowImg.scale), 1280)
        XCTAssertEqual(Int(flowImg.size.height * flowImg.scale), 720)

        let aneMidBuf = try makeBoxBuffer(centerX: 140)
        let aneContext = CapturedInterpolationFrameContext(
            prevBuffer: prevBuf,
            currBuffer: currBuf,
            interpolatedBuffer: aneMidBuf,
            forwardFlow: nil,
            backwardFlow: nil,
            phase: 0.5,
            isSceneCut: false,
            backendLabel: "ANE神经·LowLatency",
            ptsSeconds: 12.50,
            statsSummary: "320x180"
        )
        let anePNG: Data = try await MainActor.run {
            let enhancer = MetalVideoEnhancer()
            return try XCTUnwrap(FlowDiagnosticSnapshotBuilder.buildQuadPNG(context: aneContext, enhancer: enhancer))
        }
        XCTAssertEqual(Array(anePNG.prefix(4)), [0x89, 0x50, 0x4E, 0x47])
    }

    func testFP16HDRMetalFXAndLinearCASPreservesEDRHeadroom() async throws {
        // 1. 验证贴合手机物理分辨率且避免与高刷 ANE 抢带宽的超分目标尺寸规划
        let fx48Nominal = try XCTUnwrap(
            MetalVideoEnhancer.recommendedAutoMetalFXDimensions(
                inputWidth: 1280,
                inputHeight: 720,
                drawableWidth: 2560,
                drawableHeight: 1440,
                outputFPS: 48.0,
                thermalState: .nominal
            )
        )
        XCTAssertEqual(fx48Nominal.width, 2560)
        XCTAssertEqual(fx48Nominal.height, 1440)

        let fx48Fair = try XCTUnwrap(
            MetalVideoEnhancer.recommendedAutoMetalFXDimensions(
                inputWidth: 1280,
                inputHeight: 720,
                drawableWidth: 2560,
                drawableHeight: 1440,
                outputFPS: 48.0,
                thermalState: .fair
            )
        )
        XCTAssertEqual(fx48Fair.width, 2560)
        XCTAssertEqual(fx48Fair.height, 1440)

        let fx120Nominal = try XCTUnwrap(
            MetalVideoEnhancer.recommendedAutoMetalFXDimensions(
                inputWidth: 1280,
                inputHeight: 720,
                drawableWidth: 2560,
                drawableHeight: 1440,
                outputFPS: 120.0,
                thermalState: .nominal
            )
        )
        XCTAssertEqual(fx120Nominal.width, 2560)
        XCTAssertEqual(fx120Nominal.height, 1440)

        let fx60Fair = try XCTUnwrap(
            MetalVideoEnhancer.recommendedAutoMetalFXDimensions(
                inputWidth: 1280,
                inputHeight: 720,
                drawableWidth: 2560,
                drawableHeight: 1440,
                outputFPS: 60.0,
                thermalState: .fair
            )
        )
        XCTAssertEqual(fx60Fair.width, 2560)
        XCTAssertEqual(fx60Fair.height, 1440)

        let fx120Fair = try XCTUnwrap(
            MetalVideoEnhancer.recommendedAutoMetalFXDimensions(
                inputWidth: 1280,
                inputHeight: 720,
                drawableWidth: 2560,
                drawableHeight: 1440,
                outputFPS: 120.0,
                thermalState: .fair
            )
        )
        XCTAssertEqual(fx120Fair.width, 2560)
        XCTAssertEqual(fx120Fair.height, 1440)

        let fx120Serious = try XCTUnwrap(
            MetalVideoEnhancer.recommendedAutoMetalFXDimensions(
                inputWidth: 1280,
                inputHeight: 720,
                drawableWidth: 2560,
                drawableHeight: 1440,
                outputFPS: 120.0,
                thermalState: .serious
            )
        )
        XCTAssertEqual(fx120Serious.width, 2560)
        XCTAssertEqual(fx120Serious.height, 1440)

        guard MTLCreateSystemDefaultDevice() != nil else {
            return
        }

        // 2. 构造 10-bit PQ BT.2020 帧 (96x54 -> 192x108)，实测 yuvToLinearEDRClean + bicubicUpscaleHDR + 线性 HDR CAS
        let inW = 96
        let inH = 54
        let outW = 192
        let outH = 108
        var pb: CVPixelBuffer?
        let attrs: [String: Any] = [
            kCVPixelBufferIOSurfacePropertiesKey as String: [:],
            kCVPixelBufferMetalCompatibilityKey as String: true
        ]
        XCTAssertEqual(
            CVPixelBufferCreate(kCFAllocatorDefault, inW, inH, kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange, attrs as CFDictionary, &pb),
            kCVReturnSuccess
        )
        let srcBuf = try XCTUnwrap(pb)
        CVBufferSetAttachment(srcBuf, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_2020, .shouldPropagate)
        CVBufferSetAttachment(srcBuf, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ, .shouldPropagate)
        CVBufferSetAttachment(srcBuf, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_2020, .shouldPropagate)

        CVPixelBufferLockBaseAddress(srcBuf, [])
        if let yBase = CVPixelBufferGetBaseAddressOfPlane(srcBuf, 0) {
            let yBPR = CVPixelBufferGetBytesPerRowOfPlane(srcBuf, 0)
            for y in 0..<inH {
                let row = yBase.advanced(by: y * yBPR).assumingMemoryBound(to: UInt16.self)
                for x in 0..<inW {
                    let stripe = ((x + y) % 2 == 0) ? 890 : 850
                    row[x] = (x >= inW / 2) ? UInt16(stripe << 6) : UInt16(64 << 6)
                }
            }
        }
        if let uvBase = CVPixelBufferGetBaseAddressOfPlane(srcBuf, 1) {
            let uvBPR = CVPixelBufferGetBytesPerRowOfPlane(srcBuf, 1)
            let uvW = CVPixelBufferGetWidthOfPlane(srcBuf, 1)
            let uvH = CVPixelBufferGetHeightOfPlane(srcBuf, 1)
            let neutral = UInt16(512 << 6)
            for y in 0..<uvH {
                let row = uvBase.advanced(by: y * uvBPR).assumingMemoryBound(to: UInt16.self)
                for x in 0..<uvW {
                    row[x * 2] = neutral
                    row[x * 2 + 1] = neutral
                }
            }
        }
        CVPixelBufferUnlockBaseAddress(srcBuf, [])

        let srcBox = RemoteSendablePixelBuffer(buffer: srcBuf)
        let floats: [Float] = try await MainActor.run {
            let enhancer = MetalVideoEnhancer()
            XCTAssertNil(enhancer.shaderInitError)
            return try XCTUnwrap(
                enhancer.renderHDRUpscaleOffscreenForTesting(
                    sourceBuffer: srcBox.buffer,
                    outWidth: outW,
                    outHeight: outH,
                    edrHeadroom: 4.0
                )
            )
        }
        XCTAssertEqual(floats.count, outW * outH * 4)
        for v in floats {
            XCTAssertTrue(v.isFinite, "FP16 HDR 超分管线输出不得包含 NaN/Inf")
        }

        var darkSum: Float = 0
        var darkCount = 0
        var brightSum: Float = 0
        var brightCount = 0
        for y in 12..<(outH - 12) {
            for x in 12..<(outW / 2 - 12) {
                let idx = (y * outW + x) * 4
                darkSum += (floats[idx] + floats[idx + 1] + floats[idx + 2]) / 3.0
                darkCount += 1
            }
            for x in (outW / 2 + 12)..<(outW - 12) {
                let idx = (y * outW + x) * 4
                brightSum += (floats[idx] + floats[idx + 1] + floats[idx + 2]) / 3.0
                brightCount += 1
            }
        }
        let darkMean = darkSum / Float(max(1, darkCount))
        let brightMean = brightSum / Float(max(1, brightCount))
        XCTAssertLessThanOrEqual(darkMean, 0.03)
        XCTAssertGreaterThan(brightMean, 1.5, "FP16 HDR 超分 + 线性 CAS 必须完整保留 >1.5x EDR 峰值亮度")
        XCTAssertLessThanOrEqual(brightMean, 4.05)
    }

    func testDetailInjectionPolicyAndPerceptualHDRSharpnessBoost() async throws {
        let params720 = MetalVideoEnhancer.opticalFlowDownsampleRestoreParameters(inputWidth: 1280)
        let params810 = MetalVideoEnhancer.opticalFlowDownsampleRestoreParameters(inputWidth: 1440)
        let params1080 = MetalVideoEnhancer.opticalFlowDownsampleRestoreParameters(inputWidth: 1920)
        XCTAssertGreaterThan(params720.casStrength, params810.casStrength)
        XCTAssertGreaterThan(params810.casStrength, params1080.casStrength)
        XCTAssertGreaterThan(params720.deblurStrength, params810.deblurStrength)
        XCTAssertGreaterThan(params810.deblurStrength, params1080.deblurStrength)
        XCTAssertEqual(params720.clarityStrength, 0.0, accuracy: 0.0001)
        XCTAssertEqual(params810.clarityStrength, 0.0, accuracy: 0.0001)
        XCTAssertEqual(params1080.clarityStrength, 0.0, accuracy: 0.0001)

        XCTAssertEqual(
            SampleBufferDisplayContainerView.resolveTargetEDRHeadroom(
                current: 1.20,
                potential: 8.0,
                isHDRContent: true,
                isEDREnabled: true
            ),
            4.0,
            accuracy: 0.01
        )
        XCTAssertEqual(
            SampleBufferDisplayContainerView.resolveTargetEDRHeadroom(
                current: 1.20,
                potential: 8.0,
                isHDRContent: true,
                isEDREnabled: false
            ),
            1.0,
            accuracy: 0.01
        )

        let fx60_810 = try XCTUnwrap(
            MetalVideoEnhancer.recommendedAutoMetalFXDimensions(
                inputWidth: 1440,
                inputHeight: 810,
                drawableWidth: 2560,
                drawableHeight: 1440,
                outputFPS: 60.0,
                thermalState: .nominal
            )
        )
        XCTAssertEqual(fx60_810.width, 2560)
        XCTAssertEqual(fx60_810.height, 1440)

        XCTAssertTrue(RemoteOpticalFlowBudgetPlanner.shouldAttachRawDetailReference(sourceWidth: 3840, sourceHeight: 2160, candidateWidth: 1440, candidateHeight: 810))
        XCTAssertFalse(RemoteOpticalFlowBudgetPlanner.shouldAttachRawDetailReference(sourceWidth: 1920, sourceHeight: 1080, candidateWidth: 1280, candidateHeight: 720))

        func makePQBuffer(width: Int, height: Int, fill: (Int, Int) -> UInt16) throws -> CVPixelBuffer {
            var pb: CVPixelBuffer?
            let st = CVPixelBufferCreate(
                kCFAllocatorDefault,
                width,
                height,
                kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange,
                [
                    kCVPixelBufferIOSurfacePropertiesKey as String: [:],
                    kCVPixelBufferMetalCompatibilityKey as String: true
                ] as CFDictionary,
                &pb
            )
            XCTAssertEqual(st, kCVReturnSuccess)
            let buf = try XCTUnwrap(pb)
            CVBufferSetAttachment(buf, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_2020, .shouldPropagate)
            CVBufferSetAttachment(buf, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ, .shouldPropagate)
            CVBufferSetAttachment(buf, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_2020, .shouldPropagate)
            CVPixelBufferLockBaseAddress(buf, [])
            defer { CVPixelBufferUnlockBaseAddress(buf, []) }
            if let yBase = CVPixelBufferGetBaseAddressOfPlane(buf, 0) {
                let yBPR = CVPixelBufferGetBytesPerRowOfPlane(buf, 0)
                for y in 0..<height {
                    let row = yBase.advanced(by: y * yBPR).assumingMemoryBound(to: UInt16.self)
                    for x in 0..<width { row[x] = fill(x, y) }
                }
            }
            if let uvBase = CVPixelBufferGetBaseAddressOfPlane(buf, 1) {
                let uvBPR = CVPixelBufferGetBytesPerRowOfPlane(buf, 1)
                let uvW = CVPixelBufferGetWidthOfPlane(buf, 1)
                let uvH = CVPixelBufferGetHeightOfPlane(buf, 1)
                let neutral = UInt16(512 << 6)
                for y in 0..<uvH {
                    let row = uvBase.advanced(by: y * uvBPR).assumingMemoryBound(to: UInt16.self)
                    for x in 0..<uvW {
                        row[x * 2] = neutral
                        row[x * 2 + 1] = neutral
                    }
                }
            }
            return buf
        }

        let inW = 160
        let inH = 90
        let outW = 320
        let outH = 180
        let srcBuf = try makePQBuffer(width: inW, height: inH) { x, _ in
            if x < inW / 4 {
                return UInt16(64 << 6)
            }
            if x < (inW * 3) / 4 {
                return ((x % 2) == 0) ? UInt16(640 << 6) : UInt16(480 << 6)
            }
            return UInt16(880 << 6)
        }
        let srcBox = RemoteSendablePixelBuffer(buffer: srcBuf)

        let outcome: (base: [Float]?, rcas: [Float]?) = await MainActor.run {
            let enhancer = MetalVideoEnhancer()
            let base = enhancer.renderHDRUpscaleOffscreenForTesting(
                sourceBuffer: srcBox.buffer,
                outWidth: outW,
                outHeight: outH,
                edrHeadroom: 4.0,
                enableRestore: false
            )
            let rcas = enhancer.renderHDRUpscaleOffscreenForTesting(
                sourceBuffer: srcBox.buffer,
                outWidth: outW,
                outHeight: outH,
                edrHeadroom: 4.0,
                enableRestore: true
            )
            return (base, rcas)
        }
        if MTLCreateSystemDefaultDevice() != nil {
            let base = try XCTUnwrap(outcome.base)
            let rcas = try XCTUnwrap(outcome.rcas)
            XCTAssertEqual(base.count, outW * outH * 4)
            XCTAssertEqual(rcas.count, outW * outH * 4)
            func luma(_ arr: [Float], _ x: Int, _ y: Int) -> Float {
                let i = (y * outW + x) * 4
                return 0.2627 * arr[i] + 0.6780 * arr[i + 1] + 0.0593 * arr[i + 2]
            }

            var darkSum: Float = 0
            var darkCount = 0
            var brightSum: Float = 0
            var brightCount = 0
            for y in 12..<(outH - 12) {
                for x in 8..<(outW / 4 - 8) {
                    let i = (y * outW + x) * 4
                    darkSum += (rcas[i] + rcas[i + 1] + rcas[i + 2]) / 3.0
                    darkCount += 1
                }
                for x in ((outW * 3) / 4 + 8)..<(outW - 8) {
                    let i = (y * outW + x) * 4
                    brightSum += (rcas[i] + rcas[i + 1] + rcas[i + 2]) / 3.0
                    brightCount += 1
                }
            }
            XCTAssertLessThanOrEqual(darkSum / Float(max(1, darkCount)), 0.03)
            XCTAssertGreaterThan(brightSum / Float(max(1, brightCount)), 1.5)

            var baseGrad: Float = 0
            var rcasGrad: Float = 0
            var count = 0
            for y in 12..<(outH - 12) {
                for x in (outW / 4 + 12)..<((outW * 3) / 4 - 12) {
                    baseGrad += abs(luma(base, x + 1, y) - luma(base, x, y))
                    rcasGrad += abs(luma(rcas, x + 1, y) - luma(rcas, x, y))
                    count += 1
                }
            }
            XCTAssertGreaterThan(rcasGrad / Float(max(1, count)), (baseGrad / Float(max(1, count))) * 1.12)
        }
    }

    func testSystemHDR10EDRMetadataAndPrimariesSeparation() async throws {
        await MainActor.run {
            let container = SampleBufferDisplayContainerView(frame: CGRect(x: 0, y: 0, width: 320, height: 180))
            _ = container.configureMetalEDR(
                isHDRContent: true,
                isEDREnabled: true,
                transferMode: 1,
                overrideHeadroom: 4.0
            )
            XCTAssertTrue(container.isMetalEDRActive)
            XCTAssertTrue(container.hasSystemEDRMetadata)
            XCTAssertNotNil(container.metalLayer.edrMetadata)

            _ = container.configureMetalEDR(
                isHDRContent: true,
                isEDREnabled: true,
                transferMode: 2,
                overrideHeadroom: 4.0
            )
            XCTAssertTrue(container.isMetalEDRActive)
            XCTAssertTrue(container.hasSystemEDRMetadata)
            XCTAssertNotNil(container.metalLayer.edrMetadata)

            _ = container.configureMetalEDR(
                isHDRContent: false,
                isEDREnabled: true,
                transferMode: 0,
                overrideHeadroom: 1.0
            )
            XCTAssertFalse(container.isMetalEDRActive)
            XCTAssertFalse(container.hasSystemEDRMetadata)
            XCTAssertNil(container.metalLayer.edrMetadata)
        }

        // 验证 Matrix=709 + Primaries=2020 的云盘转码流不会被误判为 BT.709 原色
        var mixedPB: CVPixelBuffer?
        XCTAssertEqual(
            CVPixelBufferCreate(
                kCFAllocatorDefault,
                64,
                64,
                kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                [
                    kCVPixelBufferIOSurfacePropertiesKey as String: [:],
                    kCVPixelBufferMetalCompatibilityKey as String: true
                ] as CFDictionary,
                &mixedPB
            ),
            kCVReturnSuccess
        )
        let mixedBuf = try XCTUnwrap(mixedPB)
        CVBufferSetAttachment(mixedBuf, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_2020, .shouldPropagate)
        CVBufferSetAttachment(mixedBuf, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ, .shouldPropagate)
        CVBufferSetAttachment(mixedBuf, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2, .shouldPropagate)
        XCTAssertEqual(MetalVideoEnhancer.colorPrimariesCode(on: mixedBuf), 2)
        XCTAssertEqual(MetalVideoEnhancer.colorMatrixCode(on: mixedBuf), 0)
        XCTAssertEqual(MetalVideoEnhancer.transferModeCode(on: mixedBuf), 1)

        // 验证无 bpc 扩展的 avc1 PQ 流不会被误标为 10-bit
        var avcDesc: CMVideoFormatDescription?
        let avcExts: [String: Any] = [
            kCMFormatDescriptionExtension_ColorPrimaries as String: kCVImageBufferColorPrimaries_ITU_R_2020 as String,
            kCMFormatDescriptionExtension_TransferFunction as String: kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ as String,
            kCMFormatDescriptionExtension_YCbCrMatrix as String: kCVImageBufferYCbCrMatrix_ITU_R_709_2 as String
        ]
        XCTAssertEqual(
            CMVideoFormatDescriptionCreate(
                allocator: kCFAllocatorDefault,
                codecType: kCMVideoCodecType_H264,
                width: 3840,
                height: 2160,
                extensions: avcExts as CFDictionary,
                formatDescriptionOut: &avcDesc
            ),
            noErr
        )
        let avcMetrics = OpticalFlowPlayerController.extractTrackMetrics(
            from: avcDesc,
            naturalSize: CGSize(width: 3840, height: 2160)
        )
        XCTAssertTrue(avcMetrics.isHDR)
        XCTAssertEqual(avcMetrics.bitDepth, "--")

        guard MTLCreateSystemDefaultDevice() != nil else { return }

        // 验证系统级 CAEDRMetadata 线性刻度 (outputEDR == 2): 100 nits -> ~1.0, 1000 nits -> ~10.0（不被 4.0 soft-knee 截断）
        let inW = 128
        let inH = 64
        let outW = 256
        let outH = 128
        var pqPB: CVPixelBuffer?
        XCTAssertEqual(
            CVPixelBufferCreate(
                kCFAllocatorDefault,
                inW,
                inH,
                kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange,
                [
                    kCVPixelBufferIOSurfacePropertiesKey as String: [:],
                    kCVPixelBufferMetalCompatibilityKey as String: true
                ] as CFDictionary,
                &pqPB
            ),
            kCVReturnSuccess
        )
        let pqBuf = try XCTUnwrap(pqPB)
        CVBufferSetAttachment(pqBuf, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_2020, .shouldPropagate)
        CVBufferSetAttachment(pqBuf, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ, .shouldPropagate)
        CVBufferSetAttachment(pqBuf, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_2020, .shouldPropagate)
        CVPixelBufferLockBaseAddress(pqBuf, [])
        if let yBase = CVPixelBufferGetBaseAddressOfPlane(pqBuf, 0) {
            let yBPR = CVPixelBufferGetBytesPerRowOfPlane(pqBuf, 0)
            for y in 0..<inH {
                let row = yBase.advanced(by: y * yBPR).assumingMemoryBound(to: UInt16.self)
                for x in 0..<inW {
                    if x < inW / 3 {
                        row[x] = UInt16(64 << 6)      // ~0 nits
                    } else if x < (inW * 2) / 3 {
                        row[x] = UInt16(509 << 6)     // ~100 nits
                    } else {
                        row[x] = UInt16(723 << 6)     // ~1000 nits
                    }
                }
            }
        }
        if let uvBase = CVPixelBufferGetBaseAddressOfPlane(pqBuf, 1) {
            let uvBPR = CVPixelBufferGetBytesPerRowOfPlane(pqBuf, 1)
            let uvW = CVPixelBufferGetWidthOfPlane(pqBuf, 1)
            let uvH = CVPixelBufferGetHeightOfPlane(pqBuf, 1)
            let neutral = UInt16(512 << 6)
            for y in 0..<uvH {
                let row = uvBase.advanced(by: y * uvBPR).assumingMemoryBound(to: UInt16.self)
                for x in 0..<uvW {
                    row[x * 2] = neutral
                    row[x * 2 + 1] = neutral
                }
            }
        }
        CVPixelBufferUnlockBaseAddress(pqBuf, [])

        let pqBox = RemoteSendablePixelBuffer(buffer: pqBuf)
        let floats: [Float] = try await MainActor.run {
            let enhancer = MetalVideoEnhancer()
            return try XCTUnwrap(
                enhancer.renderHDRUpscaleOffscreenForTesting(
                    sourceBuffer: pqBox.buffer,
                    outWidth: outW,
                    outHeight: outH,
                    edrHeadroom: 4.0,
                    enableRestore: true,
                    useSystemToneMapEDR: true
                )
            )
        }
        func sampleBand(_ xRange: Range<Int>) -> Float {
            var sum: Float = 0
            var cnt = 0
            for y in 16..<(outH - 16) {
                for x in xRange {
                    let i = (y * outW + x) * 4
                    sum += (floats[i] + floats[i + 1] + floats[i + 2]) / 3.0
                    cnt += 1
                }
            }
            return sum / Float(max(1, cnt))
        }
        let blackMean = sampleBand(12..<(outW / 3 - 12))
        let refWhiteMean = sampleBand((outW / 3 + 12)..<((outW * 2) / 3 - 12))
        let peakMean = sampleBand(((outW * 2) / 3 + 12)..<(outW - 12))
        XCTAssertLessThanOrEqual(blackMean, 0.02)
        XCTAssertEqual(refWhiteMean, 1.0, accuracy: 0.15)
        XCTAssertGreaterThan(peakMean, 8.0, "CAEDRMetadata 模式下 1000 nits 线性值应保持在 ~10.0 而非被 4.0 soft-knee 截断")

        let cachedSummary = SessionDiagnosticSummary(
            capturedAt: Date(),
            engineName: "ANE 光流核",
            playbackState: "播放中",
            resolution: "3840×2160",
            fpsSummary: "23.98 → 120.0 fps",
            decoderSummary: "avc1 / ANE神经",
            is4KGated: true,
            telemetrySummary: [],
            mediaFilename: "test.mkv",
            shaderHealthSummary: "metallib=OK",
            opticalStatusSummary: "真机支持 ANE 光流 | 补帧=5106"
        )
        XCTAssertEqual(cachedSummary.opticalStatusSummary, "真机支持 ANE 光流 | 补帧=5106")
    }

    func test3DAnimationSciFiSuperResAndAudioEQPresets() {
        let anim3D = VideoEnhancementPlanner.parameters(for: .animation3D, strength: .standard)
        XCTAssertEqual(anim3D.lineDarken, 0, accuracy: 1e-6); XCTAssertTrue(anim3D.wantsSpatialUpscale)
        let sciFi = VideoEnhancementPlanner.parameters(for: .sciFiCinema, strength: .standard)
        XCTAssertEqual(sciFi.lineDarken, 0, accuracy: 1e-6); XCTAssertGreaterThan(sciFi.noiseDeadzone, 0.02)
        let eq = AVAudioUnitEQ(numberOfBands: 4)
        FFmpegDemuxDecodeSession.applyEQBands(eq, preset: .standard); XCTAssertTrue(eq.bypass)
        FFmpegDemuxDecodeSession.applyEQBands(eq, preset: .clearVoice); XCTAssertFalse(eq.bypass); XCTAssertGreaterThan(eq.bands[1].gain, 0)
        FFmpegDemuxDecodeSession.applyEQBands(eq, preset: .superBass); XCTAssertGreaterThan(eq.bands[0].gain, 5.0)
    }
}
