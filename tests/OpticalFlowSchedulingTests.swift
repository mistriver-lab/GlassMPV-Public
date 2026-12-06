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

final class OpticalFlowSchedulingTests: XCTestCase {
    func testOpticalFlowSyntheticClockTransitions() {
        var clock = OpticalFlowSyntheticClock()
        clock.reset(to: 1.5, now: 100.0)
        XCTAssertFalse(clock.isRunning)
        XCTAssertEqual(clock.currentTime(now: 105.0), 1.5, accuracy: 1e-6)

        clock.start(rate: 1.0, now: 105.0)
        XCTAssertTrue(clock.isRunning)
        XCTAssertEqual(clock.currentTime(now: 107.0), 3.5, accuracy: 1e-6)

        clock.setRate(2.0, now: 107.0)
        XCTAssertTrue(clock.isRunning)
        XCTAssertEqual(clock.currentTime(now: 108.5), 6.5, accuracy: 1e-6)

        clock.pause(now: 108.5)
        XCTAssertFalse(clock.isRunning)
        XCTAssertEqual(clock.currentTime(now: 120.0), 6.5, accuracy: 1e-6)

        clock.seek(to: 2.0, now: 120.0)
        XCTAssertFalse(clock.isRunning)
        XCTAssertEqual(clock.currentTime(now: 125.0), 2.0, accuracy: 1e-6)

        clock.start(rate: 1.5, now: 125.0)
        XCTAssertEqual(clock.currentTime(now: 127.0), 5.0, accuracy: 1e-6)
    }
    func testOpticalFlowReaderSettingsTiersAndDetailedError() {
        let tiers = OpticalFlowPlayerController.buildReaderSettingsTiers(
            preferredFormat: kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange,
            prefer10Bit: true
        )
        XCTAssertEqual(tiers.count, 5)

        let forbiddenKeys = [
            kCVPixelBufferPlaneAlignmentKey as String,
            kCVPixelBufferBytesPerRowAlignmentKey as String,
            kCVPixelBufferExtendedPixelsBottomKey as String,
            kCVPixelBufferExtendedPixelsRightKey as String
        ]
        for (index, tier) in tiers.enumerated() {
            for forbidden in forbiddenKeys {
                XCTAssertNil(tier.settings[forbidden], "档位 \(tier.label) 不应包含非法 Reader 键 \(forbidden)")
            }
            XCTAssertNotNil(tier.settings[kCVPixelBufferPixelFormatTypeKey as String])
            if index < 3 {
                XCTAssertNotNil(tier.settings[kCVPixelBufferIOSurfacePropertiesKey as String])
            } else {
                XCTAssertTrue(tier.label.hasPrefix("minimal-"))
                XCTAssertNil(tier.settings[kCVPixelBufferIOSurfacePropertiesKey as String])
            }
        }

        let underlying = NSError(domain: NSOSStatusErrorDomain, code: -12909, userInfo: [
            NSLocalizedDescriptionKey: "VTDecompression failed"
        ])
        let outer = NSError(domain: "AVFoundationErrorDomain", code: -11800, userInfo: [
            NSLocalizedDescriptionKey: "Operation Stopped",
            NSLocalizedFailureReasonErrorKey: "Unsupported pixel attributes",
            NSUnderlyingErrorKey: underlying
        ])
        let formatted = OpticalFlowPlayerController.formatDetailedError(outer)
        XCTAssertTrue(formatted.contains("AVFoundationErrorDomain(-11800)"))
        XCTAssertTrue(formatted.contains("Operation Stopped"))
        XCTAssertTrue(formatted.contains("Unsupported pixel attributes"))
        XCTAssertTrue(formatted.contains("-12909"))
    }
    func testOpticalFlowPTSReorderBufferAndHEVCFormatNormalizer() throws {
        var reorderBuffer = OpticalFlowPTSReorderBuffer<Double>(maxDepth: 3)
        let inputs: [Double] = [0.0, 0.16, 0.08, 0.04, 0.12, 0.24, 0.20]
        var reordered: [Double] = []
        for pts in inputs {
            reorderBuffer.insert(pts: pts, frame: pts)
            while let ready = reorderBuffer.popNextIfReady() {
                reordered.append(ready.pts)
            }
        }
        reordered.append(contentsOf: reorderBuffer.drainAll().map(\.pts))
        XCTAssertEqual(reorderBuffer.count, 0)
        XCTAssertEqual(reordered, [0.0, 0.04, 0.08, 0.12, 0.16, 0.20, 0.24])

        for tag in ["hev1", "hvc1", "avc3"] {
            let code = HEVCFormatNormalizer.fourCCCode(tag)
            XCTAssertEqual(HEVCFormatNormalizer.fourCCString(code), tag)
        }

        let vps = Data([0x40, 0x01, 0x0C, 0x01])
        let sps = Data([0x42, 0x01, 0x01, 0x01, 0x60])
        let pps = Data([0x44, 0x01, 0xC1, 0x73])
        let idrSlice = Data([0x26, 0x01, 0xAF, 0x00])

        var hvcc = Data(repeating: 0, count: 23)
        hvcc[0] = 1
        hvcc[21] = 0x03
        hvcc[22] = 3
        for (nalType, payload) in [(UInt8(32), vps), (UInt8(33), sps), (UInt8(34), pps)] {
            hvcc.append(0x80 | nalType)
            hvcc.append(0x00)
            hvcc.append(0x01)
            hvcc.append(UInt8((payload.count >> 8) & 0xFF))
            hvcc.append(UInt8(payload.count & 0xFF))
            hvcc.append(payload)
        }

        let parsedHVCC = try XCTUnwrap(HEVCFormatNormalizer.parseHEVCParameterSets(fromHVCC: hvcc))
        XCTAssertEqual(parsedHVCC.nalLengthSize, 4)
        XCTAssertEqual(parsedHVCC.parameterSets.count, 3)
        XCTAssertEqual(parsedHVCC.parameterSets, [vps, sps, pps])

        var lengthPrefixed = Data()
        for nalu in [vps, sps, pps, idrSlice, vps] {
            var bigLen = UInt32(nalu.count).bigEndian
            withUnsafeBytes(of: &bigLen) { lengthPrefixed.append(contentsOf: $0) }
            lengthPrefixed.append(nalu)
        }
        let extracted = HEVCFormatNormalizer.extractHEVCParameterSets(fromLengthPrefixed: lengthPrefixed, nalLengthSize: 4)
        XCTAssertEqual(extracted, [vps, sps, pps])
    }
    func testOpticalFlowResolutionPlannerAndCandidateFallback() throws {
        XCTAssertEqual(OpticalFlowResolutionPlanner.alignEven(63), 64)
        XCTAssertEqual(OpticalFlowResolutionPlanner.alignEven(1481), 1480)

        let fitted2960 = OpticalFlowResolutionPlanner.fitProportionally(
            width: 2960,
            height: 2160,
            maxLongSide: 1920,
            maxShortSide: 1080
        )
        XCTAssertEqual(fitted2960.width, 1480)
        XCTAssertEqual(fitted2960.height, 1080)

        let fitted4K = OpticalFlowResolutionPlanner.fitProportionally(
            width: 3840,
            height: 2160,
            maxLongSide: 1920,
            maxShortSide: 1080
        )
        XCTAssertEqual(fitted4K.width, 1920)
        XCTAssertEqual(fitted4K.height, 1080)

        let fittedPortrait = OpticalFlowResolutionPlanner.fitProportionally(
            width: 2160,
            height: 3840,
            maxLongSide: 1920,
            maxShortSide: 1080
        )
        XCTAssertEqual(fittedPortrait.width, 1080)
        XCTAssertEqual(fittedPortrait.height, 1920)

        let bounds = OpticalFlowResolutionPlanner.DimensionBounds(
            minWidth: 512,
            minHeight: 512,
            maxWidth: 1920,
            maxHeight: 1080
        )
        let clampedLarge = try XCTUnwrap(OpticalFlowResolutionPlanner.clampToBounds(width: 2960, height: 2160, bounds: bounds))
        XCTAssertEqual(clampedLarge.width, 1480)
        XCTAssertEqual(clampedLarge.height, 1080)
        XCTAssertNil(OpticalFlowResolutionPlanner.clampToBounds(width: 480, height: 360, bounds: bounds))

        // 2x 模式：LowLatency 全分辨率档位严格排在 FRC 之前
        let plan4K = OpticalFlowResolutionPlanner.buildCandidatePlan(
            sourceWidth: 2960,
            sourceHeight: 2160,
            requestedSpatial2x: true,
            lowLatencySupported: true,
            frcSupported: true
        )
        XCTAssertFalse(plan4K.contains(where: { $0.spatial2x }), "4K 片源应禁止 spatial2x")
        XCTAssertEqual(Array(plan4K.prefix(3)), [
            OpticalFlowCandidate(backend: .lowLatency, width: 1480, height: 1080, spatial2x: false),
            OpticalFlowCandidate(backend: .lowLatency, width: 986, height: 720, spatial2x: false),
            OpticalFlowCandidate(backend: .lowLatency, width: 740, height: 540, spatial2x: false)
        ])
        XCTAssertEqual(plan4K.dropFirst(3).first, OpticalFlowCandidate(backend: .frameRateConversion, width: 1480, height: 1080, spatial2x: false))
        XCTAssertEqual(Set(plan4K).count, plan4K.count)

        // 120fps (maxInterpolatedFrames=4)：跳过 1080p，直接 720p -> 540p -> 480p 且全为 LowLatency 在前
        let plan120 = OpticalFlowResolutionPlanner.buildCandidatePlan(
            sourceWidth: 2960,
            sourceHeight: 2160,
            requestedSpatial2x: false,
            lowLatencySupported: true,
            frcSupported: true,
            maxInterpolatedFrames: 4
        )
        XCTAssertEqual(Array(plan120.prefix(3)), [
            OpticalFlowCandidate(backend: .lowLatency, width: 986, height: 720, spatial2x: false, maxInterpolatedFrames: 4),
            OpticalFlowCandidate(backend: .lowLatency, width: 740, height: 540, spatial2x: false, maxInterpolatedFrames: 4),
            OpticalFlowCandidate(backend: .lowLatency, width: 656, height: 480, spatial2x: false, maxInterpolatedFrames: 4)
        ])

        // 96fps (maxInterpolatedFrames=3)：跳过 1080p，直接从 720p -> 540p 起跑
        let plan96 = OpticalFlowResolutionPlanner.buildCandidatePlan(
            sourceWidth: 2960,
            sourceHeight: 2160,
            requestedSpatial2x: false,
            lowLatencySupported: true,
            frcSupported: true,
            maxInterpolatedFrames: 3
        )
        XCTAssertEqual(Array(plan96.prefix(2)), [
            OpticalFlowCandidate(backend: .lowLatency, width: 986, height: 720, spatial2x: false, maxInterpolatedFrames: 3),
            OpticalFlowCandidate(backend: .lowLatency, width: 740, height: 540, spatial2x: false, maxInterpolatedFrames: 3)
        ])

        let plan1080Spatial = OpticalFlowResolutionPlanner.buildCandidatePlan(
            sourceWidth: 1920,
            sourceHeight: 1080,
            requestedSpatial2x: true,
            lowLatencySupported: true,
            frcSupported: true
        )
        XCTAssertEqual(plan1080Spatial.first, OpticalFlowCandidate(backend: .lowLatency, width: 1920, height: 1080, spatial2x: true))
        XCTAssertTrue(plan1080Spatial.contains(OpticalFlowCandidate(backend: .lowLatency, width: 1920, height: 1080, spatial2x: false)))

        let planFRCOnly = OpticalFlowResolutionPlanner.buildCandidatePlan(
            sourceWidth: 1920,
            sourceHeight: 1080,
            requestedSpatial2x: true,
            lowLatencySupported: false,
            frcSupported: true
        )
        XCTAssertTrue(planFRCOnly.allSatisfy { $0.backend == .frameRateConversion && !$0.spatial2x })
        XCTAssertEqual(planFRCOnly.count, 3)

        let planBounded = OpticalFlowResolutionPlanner.buildCandidatePlan(
            sourceWidth: 1920,
            sourceHeight: 1080,
            requestedSpatial2x: false,
            lowLatencySupported: true,
            frcSupported: true,
            lowLatencyBounds: OpticalFlowResolutionPlanner.DimensionBounds(minWidth: 0, minHeight: 0, maxWidth: 1280, maxHeight: 720),
            frcBounds: OpticalFlowResolutionPlanner.DimensionBounds(minWidth: 0, minHeight: 0, maxWidth: 1920, maxHeight: 1080)
        )
        XCTAssertFalse(planBounded.contains(OpticalFlowCandidate(backend: .lowLatency, width: 1920, height: 1080, spatial2x: false)))
        XCTAssertTrue(planBounded.contains(OpticalFlowCandidate(backend: .lowLatency, width: 1280, height: 720, spatial2x: false)))
        XCTAssertTrue(planBounded.contains(OpticalFlowCandidate(backend: .frameRateConversion, width: 1920, height: 1080, spatial2x: false)))

        let planEmpty = OpticalFlowResolutionPlanner.buildCandidatePlan(
            sourceWidth: 1920,
            sourceHeight: 1080,
            requestedSpatial2x: true,
            lowLatencySupported: false,
            frcSupported: false
        )
        XCTAssertTrue(planEmpty.isEmpty)
    }
    func testOpticalFlowPhaseSchedulerAndMultiTierTargets() throws {
        XCTAssertTrue(OpticalFlowTargetFPS.x2.allowsSpatial2x)
        XCTAssertFalse(OpticalFlowTargetFPS.fps60.allowsSpatial2x)
        XCTAssertFalse(OpticalFlowTargetFPS.fps120.allowsSpatial2x)
        XCTAssertEqual(OpticalFlowTargetFPS.allCases, [.x2, .fps60, .fps120])

        XCTAssertEqual(OpticalFlowTargetFPS.fps120.nextLowerTier, .fps60)
        XCTAssertEqual(OpticalFlowTargetFPS.fps60.nextLowerTier, .x2)
        XCTAssertNil(OpticalFlowTargetFPS.x2.nextLowerTier)

        let planMaxInterp2 = OpticalFlowResolutionPlanner.buildCandidatePlan(
            sourceWidth: 2960,
            sourceHeight: 2160,
            requestedSpatial2x: false,
            lowLatencySupported: true,
            frcSupported: true,
            maxInterpolatedFrames: 2
        )
        XCTAssertEqual(planMaxInterp2.first, OpticalFlowCandidate(backend: .lowLatency, width: 986, height: 720, spatial2x: false, maxInterpolatedFrames: 2))

        let presets24 = OpticalFlowTargetFPS.smartPresets(forSourceFPS: 23.976)
        XCTAssertEqual(presets24.map(\.target), [nil, .x2, .fps60, .fps120])
        XCTAssertEqual(presets24.map(\.primaryTitle), ["原画", "48 fps", "60 fps", "120 fps"])

        let presets30 = OpticalFlowTargetFPS.smartPresets(forSourceFPS: 30.0)
        XCTAssertEqual(presets30.map(\.target), [nil, .x2, .fps120])

        let presets60 = OpticalFlowTargetFPS.smartPresets(forSourceFPS: 60.0)
        XCTAssertEqual(presets60.map(\.target), [nil, .fps120])

        XCTAssertEqual(OpticalFlowTargetFPS.x2.effectiveTargetFPS(sourceFPS: 23.976), 47.952, accuracy: 0.01)
        XCTAssertEqual(OpticalFlowTargetFPS.fps60.effectiveTargetFPS(sourceFPS: 24.0), 60.0, accuracy: 0.01)
        XCTAssertEqual(OpticalFlowTargetFPS.fps60.effectiveTargetFPS(sourceFPS: 60.0), 60.0, accuracy: 0.01)

        XCTAssertEqual(OpticalFlowTargetFPS.x2.maxInterpolatedFramesPerPair(sourceFPS: 24.0), 1)
        XCTAssertEqual(OpticalFlowTargetFPS.fps60.maxInterpolatedFramesPerPair(sourceFPS: 24.0), 3)
        XCTAssertEqual(OpticalFlowTargetFPS.fps120.maxInterpolatedFramesPerPair(sourceFPS: 24.0), 4)
        XCTAssertEqual(OpticalFlowTargetFPS.fps60.maxInterpolatedFramesPerPair(sourceFPS: 60.0), 0)

        let limits48 = OpticalFlowResolutionPlanner.recommendedQueueLimits(targetFPS: 48.0)
        let limits120 = OpticalFlowResolutionPlanner.recommendedQueueLimits(targetFPS: 120.0)
        XCTAssertEqual(limits48.maxQueued, 24)
        XCTAssertEqual(limits48.prebuffer, 7)
        XCTAssertEqual(limits120.maxQueued, 60)
        XCTAssertEqual(limits120.prebuffer, 18)

        let frcPlan = OpticalFlowResolutionPlanner.buildCandidatePlan(
            sourceWidth: 1920,
            sourceHeight: 1080,
            requestedSpatial2x: true,
            lowLatencySupported: true,
            frcSupported: true,
            preferFRC: true,
            maxInterpolatedFrames: 4
        )
        XCTAssertEqual(frcPlan.first?.backend, .frameRateConversion)
        XCTAssertEqual(frcPlan.first?.maxInterpolatedFrames, 4)
        XCTAssertFalse(frcPlan.contains(where: { $0.spatial2x }))
        XCTAssertTrue(frcPlan.first?.displayLabel.contains("[×5]") == true)

        var sched120 = OpticalFlowPhaseScheduler(targetTier: .fps120, sourceFPS: 24.0)
        let step120 = sched120.planStep(previousPTS: 0.0, currentPTS: 1.0 / 24.0, maxAllowedSlots: 4)
        XCTAssertEqual(step120.interpolatedSlots.count, 4)
        XCTAssertEqual(Double(step120.interpolatedSlots[0].phase), 0.2, accuracy: 0.005)
        XCTAssertEqual(Double(step120.interpolatedSlots[3].phase), 0.8, accuracy: 0.005)

        var sched60 = OpticalFlowPhaseScheduler(targetTier: .fps60, sourceFPS: 24.0)
        var generatedPTS: [Double] = [0.0]
        for idx in 1...24 {
            let prev = Double(idx - 1) / 24.0
            let curr = Double(idx) / 24.0
            let step = sched60.planStep(previousPTS: prev, currentPTS: curr, maxAllowedSlots: 3)
            var lastPhase: Float = 0
            for slot in step.interpolatedSlots {
                XCTAssertGreaterThan(slot.phase, 0)
                XCTAssertLessThan(slot.phase, 1)
                XCTAssertGreaterThan(slot.phase, lastPhase)
                lastPhase = slot.phase
                generatedPTS.append(slot.pts)
            }
            if step.shouldEmitOriginalFrame {
                generatedPTS.append(curr)
            }
        }
        XCTAssertTrue((58...62).contains(generatedPTS.count), "24p->60fps 1秒总输出帧应约60帧，实际=\(generatedPTS.count)")
        for i in 1..<generatedPTS.count {
            XCTAssertGreaterThan(generatedPTS[i], generatedPTS[i - 1], "重采样 PTS 必须严格单调递增")
        }

        var guardState = OpticalFlowBudgetGuard(
            windowSize: 2,
            overloadRatioThreshold: 0.85,
            consecutiveOverloadWindowsRequired: 2,
            maxConsecutiveCatchUpSkips: 2,
            cooldownPairs: 2
        )
        XCTAssertEqual(guardState.recordPair(processMs: 38, sourceIntervalMs: 41.6, skippedForCatchUp: false, canDowngradeResolution: true, canDowngradeTargetFPS: true), .keep)
        XCTAssertEqual(guardState.recordPair(processMs: 38, sourceIntervalMs: 41.6, skippedForCatchUp: false, canDowngradeResolution: true, canDowngradeTargetFPS: true), .keep)
        XCTAssertEqual(guardState.recordPair(processMs: 39, sourceIntervalMs: 41.6, skippedForCatchUp: false, canDowngradeResolution: true, canDowngradeTargetFPS: true), .keep)
        XCTAssertEqual(guardState.recordPair(processMs: 39, sourceIntervalMs: 41.6, skippedForCatchUp: false, canDowngradeResolution: true, canDowngradeTargetFPS: true), .downgradeResolution)
        XCTAssertEqual(guardState.recordPair(processMs: 50, sourceIntervalMs: 41.6, skippedForCatchUp: true, canDowngradeResolution: false, canDowngradeTargetFPS: true), .keep)
        XCTAssertEqual(guardState.recordPair(processMs: 50, sourceIntervalMs: 41.6, skippedForCatchUp: true, canDowngradeResolution: false, canDowngradeTargetFPS: true), .keep)
        XCTAssertEqual(guardState.recordPair(processMs: 0, sourceIntervalMs: 41.6, skippedForCatchUp: true, canDowngradeResolution: false, canDowngradeTargetFPS: true), .keep)
        XCTAssertEqual(guardState.recordPair(processMs: 0, sourceIntervalMs: 41.6, skippedForCatchUp: true, canDowngradeResolution: false, canDowngradeTargetFPS: true), .downgradeTargetFPS)

        let verdict = InterpolationVerdict.evaluateANE(
            interpolatedCount: 120,
            failedCount: 0,
            presentedCount: 180,
            actualOutputFPS: 118.5,
            sourceFPS: 24.0,
            errorMessage: nil,
            targetLabel: "120fps→96fps"
        )
        XCTAssertTrue(verdict.detailText.contains("目标 120fps→96fps"))

        let sample = RuntimeTelemetrySample(
            playbackState: "播放中",
            mediaTime: 3.5,
            width: 1480,
            height: 1080,
            sourceFPS: 24.0,
            outputFPS: 95.8,
            droppedFrames: 0,
            aneInterpolated: 150,
            aneSkipped: 1,
            aneFailed: 0,
            anePresented: 200,
            aneAvgMs: 14.2,
            aneTargetFPS: "96fps",
            verdictLabel: "ANE光流生效",
            thermalLevel: .nominal
        )
        XCTAssertTrue(sample.formatLogLine().contains("target=96fps"))
    }
    func testOpticalFlowExponentPixelFormatAndThermalPolicy() {
        XCTAssertEqual(OpticalFlowResolutionPlanner.lowLatencyExponent(forInterpolatedFrames: 1), 1)
        XCTAssertEqual(OpticalFlowResolutionPlanner.lowLatencyExponent(forInterpolatedFrames: 2), 2)
        XCTAssertEqual(OpticalFlowResolutionPlanner.lowLatencyExponent(forInterpolatedFrames: 3), 2)
        XCTAssertEqual(OpticalFlowResolutionPlanner.lowLatencyExponent(forInterpolatedFrames: 4), 3)
        XCTAssertEqual(OpticalFlowResolutionPlanner.lowLatencyExponent(forInterpolatedFrames: 7), 3)

        let mixed10Supported: [OSType] = [
            kCVPixelFormatType_64RGBAHalf,
            kCVPixelFormatType_128RGBAFloat,
            kCVPixelFormatType_32BGRA,
            kCVPixelFormatType_420YpCbCr10BiPlanarFullRange,
            kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        ]
        let chosen10 = OpticalFlowResolutionPlanner.selectOptimalPixelFormat(from: mixed10Supported, prefer10Bit: true)
        XCTAssertEqual(chosen10, kCVPixelFormatType_420YpCbCr10BiPlanarFullRange)
        let chosen8 = OpticalFlowResolutionPlanner.selectOptimalPixelFormat(from: mixed10Supported, prefer10Bit: false)
        XCTAssertEqual(chosen8, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange)

        let heavyOnly: [OSType] = [kCVPixelFormatType_128RGBAFloat, kCVPixelFormatType_64RGBAHalf]
        XCTAssertEqual(
            OpticalFlowResolutionPlanner.selectOptimalPixelFormat(from: heavyOnly, prefer10Bit: false),
            kCVPixelFormatType_64RGBAHalf
        )

        let decodeFormats = OpticalFlowResolutionPlanner.nativeDecodePixelFormats(
            prefer10Bit: false,
            preferredPixelFormat: kCVPixelFormatType_64RGBAHalf
        )
        XCTAssertFalse(decodeFormats.contains(kCVPixelFormatType_64RGBAHalf))
        XCTAssertFalse(decodeFormats.contains(kCVPixelFormatType_128RGBAFloat))
        XCTAssertEqual(decodeFormats.first, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange)

        let heavyLimits = OpticalFlowResolutionPlanner.recommendedQueueLimits(targetFPS: 120.0, isHeavyPixelFormat: true)
        XCTAssertLessThanOrEqual(heavyLimits.maxQueued, 30)
        XCTAssertLessThanOrEqual(heavyLimits.prebuffer, 10)

        let rangeInterp48 = OpticalFlowResolutionPlanner.recommendedDisplayFrameRateRange(
            targetFPS: 47.952,
            isInterpolationEnabled: true,
            maxScreenFPS: 120
        )
        XCTAssertEqual(rangeInterp48.minimum, 48)
        XCTAssertEqual(rangeInterp48.maximum, 48)
        XCTAssertEqual(rangeInterp48.preferred, 48)

        let rangeInterp60Lock = OpticalFlowResolutionPlanner.recommendedDisplayFrameRateRange(
            targetFPS: 60.0,
            isInterpolationEnabled: true,
            maxScreenFPS: 120
        )
        XCTAssertEqual(rangeInterp60Lock.minimum, 60)
        XCTAssertEqual(rangeInterp60Lock.maximum, 60)
        XCTAssertEqual(rangeInterp60Lock.preferred, 60)

        let rangeInterp96Lock = OpticalFlowResolutionPlanner.recommendedDisplayFrameRateRange(
            targetFPS: 96.0,
            isInterpolationEnabled: true,
            maxScreenFPS: 120
        )
        XCTAssertEqual(rangeInterp96Lock.minimum, 120)
        XCTAssertEqual(rangeInterp96Lock.maximum, 120)
        XCTAssertEqual(rangeInterp96Lock.preferred, 120)

        let rangeInterp120 = OpticalFlowResolutionPlanner.recommendedDisplayFrameRateRange(
            targetFPS: 120.0,
            isInterpolationEnabled: true,
            maxScreenFPS: 120
        )
        XCTAssertEqual(rangeInterp120.minimum, 120)
        XCTAssertEqual(rangeInterp120.maximum, 120)
        XCTAssertEqual(rangeInterp120.preferred, 120)

        let rangeInterpLowPower = OpticalFlowResolutionPlanner.recommendedDisplayFrameRateRange(
            targetFPS: 120.0,
            isInterpolationEnabled: true,
            maxScreenFPS: 120,
            isLowPowerMode: true
        )
        XCTAssertEqual(rangeInterpLowPower.minimum, 60)
        XCTAssertEqual(rangeInterpLowPower.maximum, 60)
        XCTAssertEqual(rangeInterpLowPower.preferred, 60)

        let rangeInterp60 = OpticalFlowResolutionPlanner.recommendedDisplayFrameRateRange(
            targetFPS: 48.0,
            isInterpolationEnabled: true,
            maxScreenFPS: 60
        )
        XCTAssertEqual(rangeInterp60.maximum, 60)
        XCTAssertEqual(rangeInterp60.preferred, 60)

        let rangePassthrough = OpticalFlowResolutionPlanner.recommendedDisplayFrameRateRange(
            targetFPS: 48.0,
            isInterpolationEnabled: false,
            maxScreenFPS: 120
        )
        XCTAssertEqual(rangePassthrough.maximum, 60)
        XCTAssertEqual(rangePassthrough.preferred, 60)

        XCTAssertNil(
            OpticalFlowResolutionPlanner.effectivePowerThermalCap(active: .fps120, thermalState: .nominal, isLowPowerMode: true)
        )
        XCTAssertNil(
            OpticalFlowResolutionPlanner.effectivePowerThermalCap(active: .fps60, thermalState: .nominal, isLowPowerMode: true)
        )
        XCTAssertNil(
            OpticalFlowResolutionPlanner.effectivePowerThermalCap(active: .fps60, thermalState: .critical, isLowPowerMode: false)
        )

        XCTAssertNil(OpticalFlowResolutionPlanner.thermalMaxTargetTier(for: .nominal))
        XCTAssertNil(OpticalFlowResolutionPlanner.thermalMaxTargetTier(for: .fair))
        XCTAssertEqual(OpticalFlowResolutionPlanner.thermalMaxTargetTier(for: .serious), .x2)
        XCTAssertEqual(OpticalFlowResolutionPlanner.thermalMaxTargetTier(for: .critical), .x2)
        XCTAssertEqual(OpticalFlowResolutionPlanner.exceedsThermalCap(active: .fps120, thermalState: .serious), .x2)
        XCTAssertEqual(OpticalFlowResolutionPlanner.exceedsThermalCap(active: .fps60, thermalState: .serious), .x2)
        XCTAssertNil(OpticalFlowResolutionPlanner.exceedsThermalCap(active: .x2, thermalState: .serious))
        XCTAssertEqual(OpticalFlowResolutionPlanner.exceedsThermalCap(active: .fps60, thermalState: .critical), .x2)
    }
    @MainActor
    func testProMotionPulseLayerFramePacerAndDecodeScalePlanner() async throws {
        // 1. OpticalFlowFramePacer：轻微迟到批次在 55ms 容错内逐帧送显而不被同帧丢弃，仅超 55ms 且有新帧时丢弃过期帧
        var pacerQueue: [(pts: Double, buffer: String)] = [
            (0.975, "f1"),
            (0.992, "f2"),
            (1.000, "f3")
        ]
        let tick1 = OpticalFlowFramePacer.dequeueNextFrame(from: &pacerQueue, now: 1.010, isInterpolationEnabled: true)
        XCTAssertEqual(tick1.frame, "f1")
        XCTAssertEqual(tick1.droppedCount, 0)
        XCTAssertEqual(pacerQueue.count, 2)

        let tick2 = OpticalFlowFramePacer.dequeueNextFrame(from: &pacerQueue, now: 1.018, isInterpolationEnabled: true)
        XCTAssertEqual(tick2.frame, "f2")
        XCTAssertEqual(tick2.droppedCount, 0)
        XCTAssertEqual(pacerQueue.count, 1)

        let tick3 = OpticalFlowFramePacer.dequeueNextFrame(from: &pacerQueue, now: 1.026, isInterpolationEnabled: true)
        XCTAssertEqual(tick3.frame, "f3")
        XCTAssertEqual(tick3.droppedCount, 0)
        XCTAssertTrue(pacerQueue.isEmpty)

        var staleQueue: [(pts: Double, buffer: String)] = [
            (0.940, "stale"),
            (0.980, "recent"),
            (1.010, "next")
        ]
        let staleStep = OpticalFlowFramePacer.dequeueNextFrame(from: &staleQueue, now: 1.010, isInterpolationEnabled: true)
        XCTAssertEqual(staleStep.frame, "recent")
        XCTAssertEqual(staleStep.droppedCount, 1)
        XCTAssertEqual(staleQueue.count, 1)

        // 2. SampleBufferDisplayContainerView：微扰层位于安全视口内，且连续两次提交产生不同透明度与亚像素偏移
        let container = SampleBufferDisplayContainerView(frame: CGRect(x: 0, y: 0, width: 852, height: 393))
        container.layoutIfNeeded()
        XCTAssertGreaterThanOrEqual(container.proMotionPulseLayer.frame.origin.x, 64.0)
        XCTAssertGreaterThanOrEqual(container.proMotionPulseLayer.frame.origin.y, 12.0)

        container.pulseProMotionCommit()
        let opacityA = container.proMotionPulseLayer.opacity
        let xA = container.proMotionPulseLayer.frame.origin.x
        XCTAssertGreaterThan(opacityA, 0)

        container.pulseProMotionCommit()
        let opacityB = container.proMotionPulseLayer.opacity
        let xB = container.proMotionPulseLayer.frame.origin.x
        XCTAssertGreaterThan(opacityB, 0)
        XCTAssertNotEqual(opacityA, opacityB)
        XCTAssertNotEqual(xA, xB)

        // 3. 4K 光流硬件缩放解码尺寸规划
        let scaled4K = try XCTUnwrap(
            OpticalFlowResolutionPlanner.recommendedDecodeDimensions(
                sourceWidth: 2960,
                sourceHeight: 2160,
                forOpticalFlow: true
            )
        )
        XCTAssertEqual(scaled4K.width, 1480)
        XCTAssertEqual(scaled4K.height, 1080)
        XCTAssertNil(
            OpticalFlowResolutionPlanner.recommendedDecodeDimensions(
                sourceWidth: 1920,
                sourceHeight: 1080,
                forOpticalFlow: true
            )
        )
        XCTAssertNil(
            OpticalFlowResolutionPlanner.recommendedDecodeDimensions(
                sourceWidth: 2960,
                sourceHeight: 2160,
                forOpticalFlow: false
            )
        )

        // 4. OpticalFlowDecodedFramePipe 有界 FIFO 顺序与背压排空
        let pipe = OpticalFlowDecodedFramePipe(capacity: 2)
        var pbOpt: CVPixelBuffer?
        let pbStatus = CVPixelBufferCreate(
            kCFAllocatorDefault,
            16,
            16,
            kCVPixelFormatType_32BGRA,
            [kCVPixelBufferIOSurfacePropertiesKey as String: [:]] as CFDictionary,
            &pbOpt
        )
        XCTAssertEqual(pbStatus, kCVReturnSuccess)
        let pb = try XCTUnwrap(pbOpt)

        let producer = Task {
            for idx in 0..<5 {
                let pts = CMTime(value: CMTimeValue(idx), timescale: 24)
                let ok = await pipe.send(OpticalFlowSendableFrame(pts: pts, buffer: pb))
                XCTAssertTrue(ok)
            }
            pipe.finishProducer(error: nil)
        }

        var receivedValues: [CMTimeValue] = []
        while case .frame(let item) = await pipe.receive() {
            receivedValues.append(item.pts.value)
        }
        await producer.value
        XCTAssertEqual(receivedValues, [0, 1, 2, 3, 4])
    }
    func testRemoteOpticalFlowBudgetPlannerAndAdaptiveLag() {
        let plan2x = RemoteOpticalFlowBudgetPlanner.buildRemoteCandidatePlan(
            sourceWidth: 3840,
            sourceHeight: 2160,
            targetFPS: .x2,
            maxInterpolatedFrames: 1
        )
        XCTAssertEqual(plan2x.map(\.height), [1080, 864, 720, 540])

        let plan60From24 = RemoteOpticalFlowBudgetPlanner.buildRemoteCandidatePlan(
            sourceWidth: 3840,
            sourceHeight: 2160,
            targetFPS: .fps60,
            maxInterpolatedFrames: 3
        )
        XCTAssertEqual(plan60From24.map(\.height), [720])

        let plan60LabHighRes = RemoteOpticalFlowBudgetPlanner.buildRemoteCandidatePlan(
            sourceWidth: 3840,
            sourceHeight: 2160,
            targetFPS: .fps60,
            maxInterpolatedFrames: 3,
            useArchivedLowResHighFPS: false
        )
        XCTAssertEqual(plan60LabHighRes.map(\.height), [1080, 810, 720, 540])

        XCTAssertTrue(
            RemoteOpticalFlowBudgetPlanner.shouldEnableANEVTSuperResolution(
                targetFPS: .fps60,
                sourceWidth: 3840,
                sourceHeight: 2160,
                candidateWidth: 1280,
                candidateHeight: 720,
                vtsrDisabledForSession: false,
                thermalState: .nominal
            )
        )
        XCTAssertTrue(
            RemoteOpticalFlowBudgetPlanner.shouldEnableANEVTSuperResolution(
                targetFPS: .fps60,
                sourceWidth: 3840,
                sourceHeight: 2160,
                candidateWidth: 1280,
                candidateHeight: 720,
                vtsrDisabledForSession: false,
                thermalState: .fair
            ),
            "已取消温控禁用 VTSR，60fps 下即使温热也应持续开启 VTSR 超分"
        )
        XCTAssertTrue(
            RemoteOpticalFlowBudgetPlanner.shouldEnableANEVTSuperResolution(
                targetFPS: .fps60,
                sourceWidth: 3840,
                sourceHeight: 2160,
                candidateWidth: 1280,
                candidateHeight: 720,
                vtsrDisabledForSession: false,
                thermalState: .serious
            )
        )
        XCTAssertFalse(
            RemoteOpticalFlowBudgetPlanner.shouldEnableANEVTSuperResolution(
                targetFPS: .fps120,
                sourceWidth: 3840,
                sourceHeight: 2160,
                candidateWidth: 1280,
                candidateHeight: 720,
                vtsrDisabledForSession: false
            )
        )
        XCTAssertTrue(RemoteOpticalFlowBudgetPlanner.shouldEnableANEVTSuperResolution(
            targetFPS: .x2, sourceWidth: 3840, sourceHeight: 2160,
            candidateWidth: 1280, candidateHeight: 720, vtsrDisabledForSession: false
        ))
        XCTAssertFalse(
            RemoteOpticalFlowBudgetPlanner.shouldEnableANEVTSuperResolution(
                targetFPS: .x2,
                sourceWidth: 3840,
                sourceHeight: 2160,
                candidateWidth: 1920,
                candidateHeight: 1080,
                vtsrDisabledForSession: false
            )
        )
        XCTAssertFalse(
            RemoteOpticalFlowBudgetPlanner.shouldEnableANEVTSuperResolution(
                targetFPS: .fps60,
                sourceWidth: 3840,
                sourceHeight: 2160,
                candidateWidth: 1280,
                candidateHeight: 720,
                vtsrDisabledForSession: true
            )
        )

        let plan60From30 = RemoteOpticalFlowBudgetPlanner.buildRemoteCandidatePlan(
            sourceWidth: 3840,
            sourceHeight: 2160,
            targetFPS: .fps60,
            maxInterpolatedFrames: 2
        )
        XCTAssertEqual(plan60From30.map(\.height), [810, 720])

        let plan120 = RemoteOpticalFlowBudgetPlanner.buildRemoteCandidatePlan(
            sourceWidth: 3840,
            sourceHeight: 2160,
            targetFPS: .fps120,
            maxInterpolatedFrames: 4
        )
        XCTAssertEqual(plan120.map(\.height), [720, 540, 480])
        XCTAssertEqual(plan120.last?.height, 480)
        let plan120Coop = RemoteOpticalFlowBudgetPlanner.buildRemoteCandidatePlan(
            sourceWidth: 3840,
            sourceHeight: 2160,
            targetFPS: .fps120,
            maxInterpolatedFrames: 4,
            preferQualityEnhancementCoop: true
        )
        XCTAssertEqual(plan120Coop.map(\.height), [540, 480])

        XCTAssertFalse(
            RemoteOpticalFlowBudgetPlanner.isCatchUpOverload(
                skippedInputs: 2,
                processMs: 28.8,
                sourceIntervalMs: 40.0
            )
        )
        XCTAssertTrue(
            RemoteOpticalFlowBudgetPlanner.isCatchUpOverload(
                skippedInputs: 1,
                processMs: 36.5,
                sourceIntervalMs: 40.0
            )
        )
        XCTAssertFalse(
            RemoteOpticalFlowBudgetPlanner.isCatchUpOverload(
                skippedInputs: 0,
                processMs: 45.0,
                sourceIntervalMs: 40.0
            )
        )

        XCTAssertTrue(
            RemoteOpticalFlowBudgetPlanner.shouldEmitPreparedOriginalFrame(
                sourceWidth: 3840,
                sourceHeight: 2160,
                candidateWidth: 1280,
                candidateHeight: 720
            )
        )
        XCTAssertFalse(
            RemoteOpticalFlowBudgetPlanner.shouldEmitPreparedOriginalFrame(
                sourceWidth: 1280,
                sourceHeight: 720,
                candidateWidth: 1280,
                candidateHeight: 720
            )
        )

        let lagLow = RemoteOpticalFlowBudgetPlanner.recommendedPacerLagSeconds(
            sourceFPS: 24.0,
            averageInterpolationMs: 17.0,
            targetFPS: .x2
        )
        let lagHigh = RemoteOpticalFlowBudgetPlanner.recommendedPacerLagSeconds(
            sourceFPS: 24.0,
            averageInterpolationMs: 58.0,
            targetFPS: .fps120
        )
        XCTAssertGreaterThan(lagHigh, lagLow)
        XCTAssertGreaterThanOrEqual(lagHigh, 0.13)
        XCTAssertLessThanOrEqual(lagHigh, 0.195)
    }
    func testRemoteDisplayCadenceGuardAndHighFPSQueueCapNoDrops() {
        var guardState = RemoteDisplayCadenceGuard()
        var presentedPTS: [Double] = []

        // 复现 b44 1440x810 故障：实时解码领先帧(725.00+)与延迟回退队列帧(724.92+)交错竞争
        XCTAssertTrue(guardState.shouldAcceptDirectFallback(samplePTS: 725.00, hostTime: 10.00, queueIsEmpty: true, interpolatedCount: 0, lastPresentedHostTime: 0))
        presentedPTS.append(725.00)

        XCTAssertFalse(guardState.shouldAcceptQueueFrame(mediaPTS: 724.92), "绝不允许回退呈递比当前更早的队列帧")
        XCTAssertFalse(guardState.shouldAcceptQueueFrame(mediaPTS: 724.96), "绝不允许回退呈递比当前更早的队列帧")
        XCTAssertFalse(guardState.shouldAcceptQueueFrame(mediaPTS: 725.00), "绝不允许重复呈递相同时间戳")

        XCTAssertTrue(guardState.shouldAcceptDirectFallback(samplePTS: 725.04, hostTime: 10.04, queueIsEmpty: true, interpolatedCount: 0, lastPresentedHostTime: 10.00))
        presentedPTS.append(725.04)

        XCTAssertTrue(guardState.shouldAcceptQueueFrame(mediaPTS: 725.08))
        presentedPTS.append(725.08)

        // 一旦队列帧生效，即使短暂队列抽空，也不允许在 0.35s 窗口内抢插直通帧造成时间跳变闪烁
        XCTAssertFalse(guardState.shouldAcceptDirectFallback(samplePTS: 725.20, hostTime: 10.12, queueIsEmpty: true, interpolatedCount: 0, lastPresentedHostTime: 10.08))
        XCTAssertTrue(guardState.shouldAcceptDirectFallback(samplePTS: 725.44, hostTime: 10.45, queueIsEmpty: true, interpolatedCount: 0, lastPresentedHostTime: 10.08), "超过 0.35s 真断流才允许救援")
        presentedPTS.append(725.44)

        for idx in 1..<presentedPTS.count {
            XCTAssertGreaterThan(presentedPTS[idx], presentedPTS[idx - 1], "呈递 PTS 必须严格单调递增，消除闪烁跳帧")
        }

        XCTAssertEqual(RemoteOpticalFlowBudgetPlanner.recommendedFlowQueueCap(targetFPS: 60.0, maxQueued: 30), 24)
        XCTAssertEqual(RemoteOpticalFlowBudgetPlanner.recommendedFlowQueueCap(targetFPS: 100.0, maxQueued: 50), 30)
        XCTAssertEqual(RemoteOpticalFlowBudgetPlanner.recommendedFlowQueueCap(targetFPS: 120.0, maxQueued: 60), 36)

        // 模拟 25fps -> 120fps 连续 2 秒推流，验证新上限 36 帧零队列头驱逐丢帧
        let cap = RemoteOpticalFlowBudgetPlanner.recommendedFlowQueueCap(targetFPS: 120.0, maxQueued: 60)
        var simQueue: [(pts: Double, buffer: Int)] = []
        var headEvictions = 0
        var clockPTS: Double = 0.0
        var pacerLag = RemoteOpticalFlowBudgetPlanner.recommendedMetalFlowPacerLagSeconds(sourceFPS: 25.0, averageFlowMs: 3.5)
        XCTAssertGreaterThanOrEqual(pacerLag, 0.075)
        XCTAssertLessThanOrEqual(pacerLag, 0.115)
        pacerLag = 0.085

        var nextPairIdx = 1
        for tick in 0..<240 {
            clockPTS = Double(tick) / 120.0
            let sourceInterval = 0.040
            if Double(nextPairIdx) * sourceInterval <= clockPTS + 0.0001 {
                let prevPTS = Double(nextPairIdx - 1) * sourceInterval
                for k in 1...4 {
                    if simQueue.count >= cap {
                        simQueue.removeFirst()
                        headEvictions += 1
                    }
                    simQueue.append((pts: prevPTS + Double(k) * 0.008, buffer: k))
                }
                if simQueue.count >= cap {
                    simQueue.removeFirst()
                    headEvictions += 1
                }
                simQueue.append((pts: Double(nextPairIdx) * sourceInterval, buffer: 5))
                nextPairIdx += 1
            }
            let pacerNow = max(0.0, clockPTS - pacerLag)
            _ = OpticalFlowFramePacer.dequeueNextFrame(from: &simQueue, now: pacerNow, isInterpolationEnabled: true, maxLateGraceSeconds: 0.120)
        }
        XCTAssertEqual(headEvictions, 0, "120fps 动态队列上限必须彻底消除未呈递帧静默驱逐丢帧")
    }
    func testNonInterpolatedDisplayRatePreventsLTPOFrameDrop() {
        for srcFPS in [23.976, 24.0, 25.0, 29.97, 30.0, 50.0, 60.0] {
            let range = OpticalFlowResolutionPlanner.recommendedDisplayFrameRateRange(
                targetFPS: srcFPS,
                isInterpolationEnabled: false,
                maxScreenFPS: 120,
                isLowPowerMode: false
            )
            XCTAssertEqual(range.minimum, 60, "关闭补帧轮询 \(srcFPS)fps 时最低刷新率必须锁定 60Hz，防止 ProMotion LTPO 跌至 13-16fps")
            XCTAssertEqual(range.maximum, 60)
            XCTAssertEqual(range.preferred, 60)
        }
    }
    func testRemoteBackwardSeekResetsClockAndPreserves120FPS() {
        var guardState = RemoteClockContinuityGuard()

        // 1. 复现 2940.3s 正常播放状态
        XCTAssertEqual(
            guardState.evaluateTick(mediaClock: 2940.25, pulledSamplePTS: 2940.24, isActivelyPlaying: true),
            .normal(activeClockPTS: 2940.25, shouldSubmitSample: true)
        )
        XCTAssertEqual(
            guardState.evaluateTick(mediaClock: 2940.30, pulledSamplePTS: 2940.28, isActivelyPlaying: true),
            .normal(activeClockPTS: 2940.30, shouldSubmitSample: true)
        )

        // 2. 向后拖动进度条至 1601.6s；异步 seek 落地前若 VSync 读到陈旧 2940.3s 时钟必须被拦截
        guardState.beginSeek(targetPTS: 1601.6)
        XCTAssertTrue(guardState.isSeekPending)
        XCTAssertEqual(
            guardState.evaluateTick(mediaClock: 2940.35, pulledSamplePTS: 2940.32, isActivelyPlaying: false),
            .ignorePendingSeek
        )
        XCTAssertTrue(guardState.isSeekPending, "过期 pre-seek 时钟不得提前解除 pending seek 锁")

        // 3. seek 完成并到达 1601.6s，时钟不得再锁死在 2940.3s
        let landed = guardState.evaluateTick(mediaClock: 1601.60, pulledSamplePTS: 1601.64, isActivelyPlaying: true)
        XCTAssertEqual(landed, .resetPipelineAndContinue(activeClockPTS: 1601.60, shouldSubmitSample: true))
        XCTAssertFalse(guardState.isSeekPending)
        XCTAssertEqual(
            guardState.evaluateTick(mediaClock: 1601.68, pulledSamplePTS: 1601.68, isActivelyPlaying: true),
            .normal(activeClockPTS: 1601.68, shouldSubmitSample: true)
        )

        // 4. 验证未经过 beginSeek 的直接时钟向后跳变也能触发管线自愈重置
        let unannouncedJump = guardState.evaluateTick(mediaClock: 1200.0, pulledSamplePTS: 1200.04, isActivelyPlaying: true)
        XCTAssertEqual(unannouncedJump, .resetPipelineAndContinue(activeClockPTS: 1200.0, shouldSubmitSample: true))

        // 5. 验证新批次 120fps 插帧帧对在正确重置后的 pacerNow=1601.602 下零丢帧按序出队
        var queue: [(pts: Double, buffer: Int)] = [
            (1601.600, 1),
            (1601.608, 2),
            (1601.616, 3),
            (1601.624, 4),
            (1601.632, 5)
        ]
        let paceResult = OpticalFlowFramePacer.dequeueNextFrame(
            from: &queue,
            now: 1601.602,
            isInterpolationEnabled: true,
            maxLateGraceSeconds: 0.120
        )
        XCTAssertEqual(paceResult.droppedCount, 0)
        XCTAssertEqual(paceResult.frame, 1)
    }

    func testPlaybackBackendRouterAndCapabilities() async {
        let mkvURL = URL(string: "https://example.com/movie.mkv")!
        let mp4URL = URL(string: "https://example.com/movie.mp4")!
        XCTAssertEqual(PlaybackBackendRouter.recommendedBackend(for: mkvURL), .ffmpegKSPlayer)
        XCTAssertEqual(PlaybackBackendRouter.recommendedBackend(for: mp4URL), .nativeAVFoundation)
        XCTAssertEqual(
            PlaybackBackendRouter.activeBackend(preferred: .ffmpegKSPlayer),
            PlaybackBackendRouter.isFFmpegKitAvailable ? .ffmpegKSPlayer : .nativeAVFoundation
        )
        XCTAssertTrue(PlaybackBackendCapabilities.nativeAVFoundation.supportsHardwareOpticalFlow)
        XCTAssertTrue(PlaybackBackendCapabilities.nativeAVFoundation.supportsTrueEDR)

        await MainActor.run {
            let controller = OpticalFlowPlayerController()
            XCTAssertEqual(controller.backendKind, .nativeAVFoundation)
            XCTAssertEqual(controller.capabilities, .nativeAVFoundation)
            XCTAssertEqual(controller.droppedFrameCount, 0)
        }
    }

    func testRemoteANEQueueCapAndHotDisableBounds() {
        XCTAssertEqual(RemoteOpticalFlowBudgetPlanner.recommendedRemoteANEQueueCap(targetFPS: 48.0, maxQueued: 24), 12)
        XCTAssertEqual(RemoteOpticalFlowBudgetPlanner.recommendedRemoteANEQueueCap(targetFPS: 60.0, maxQueued: 30), 12)
        XCTAssertEqual(RemoteOpticalFlowBudgetPlanner.recommendedRemoteANEQueueCap(targetFPS: 96.0, maxQueued: 48), 15)
        XCTAssertEqual(RemoteOpticalFlowBudgetPlanner.recommendedRemoteANEQueueCap(targetFPS: 120.0, maxQueued: 60), 18)
        XCTAssertEqual(RemoteOpticalFlowBudgetPlanner.recommendedRemoteANEQueueCap(targetFPS: 120.0, maxQueued: 14), 14)
    }

    func testHighFPSQueueCapLookaheadAndVTSRFirstDowngrade() {
        XCTAssertEqual(
            RemoteOpticalFlowBudgetPlanner.recommendedRemoteANEQueueCap(
                targetFPS: 120.0,
                maxQueued: 60,
                pacerLagSeconds: 0.117
            ),
            27
        )
        XCTAssertEqual(
            RemoteOpticalFlowBudgetPlanner.recommendedRemoteANEQueueCap(
                targetFPS: 48.0,
                maxQueued: 24,
                pacerLagSeconds: 0.127
            ),
            12
        )
        XCTAssertEqual(
            RemoteOpticalFlowBudgetPlanner.recommendedRemoteANEQueueCap(
                targetFPS: 60.0,
                maxQueued: 30,
                pacerLagSeconds: 0.131
            ),
            15
        )
        XCTAssertEqual(
            RemoteOpticalFlowBudgetPlanner.recommendedRemoteANEQueueCap(
                targetFPS: 120.0,
                maxQueued: 60,
                pacerLagSeconds: 0.30
            ),
            40
        )
        XCTAssertEqual(
            RemoteOpticalFlowBudgetPlanner.recommendedRemoteANEQueueCap(
                targetFPS: 120.0,
                maxQueued: 14,
                pacerLagSeconds: 0.117
            ),
            14
        )

        XCTAssertEqual(
            RemoteOpticalFlowBudgetPlanner.recommendedDecodeLookaheadSeconds(pacerLagSeconds: 0.127),
            0.097,
            accuracy: 1e-9
        )
        XCTAssertEqual(
            RemoteOpticalFlowBudgetPlanner.recommendedDecodeLookaheadSeconds(pacerLagSeconds: 0.02),
            0.0,
            accuracy: 1e-9
        )
        XCTAssertEqual(
            RemoteOpticalFlowBudgetPlanner.recommendedDecodeLookaheadSeconds(pacerLagSeconds: 0.30),
            0.18,
            accuracy: 1e-9
        )

        XCTAssertEqual(
            RemoteOpticalFlowBudgetPlanner.effectivePacerLagSeconds(
                pacerLagSeconds: 0.127,
                decodeLeadSeconds: 0.0
            ),
            0.127,
            accuracy: 1e-9
        )
        XCTAssertEqual(
            RemoteOpticalFlowBudgetPlanner.effectivePacerLagSeconds(
                pacerLagSeconds: 0.127,
                decodeLeadSeconds: 0.097
            ),
            0.127 - 0.0873,
            accuracy: 1e-9
        )
        XCTAssertEqual(
            RemoteOpticalFlowBudgetPlanner.effectivePacerLagSeconds(
                pacerLagSeconds: 0.127,
                decodeLeadSeconds: 0.50
            ),
            0.035,
            accuracy: 1e-9
        )

        XCTAssertTrue(
            RemoteOpticalFlowBudgetPlanner.canDowngradeResolution(
                usedVTSR: true,
                candidateIndex: 0,
                candidateCount: 1
            )
        )
        XCTAssertFalse(
            RemoteOpticalFlowBudgetPlanner.canDowngradeResolution(
                usedVTSR: false,
                candidateIndex: 0,
                candidateCount: 1
            )
        )
        XCTAssertTrue(
            RemoteOpticalFlowBudgetPlanner.canDowngradeResolution(
                usedVTSR: false,
                candidateIndex: 0,
                candidateCount: 2
            )
        )

        XCTAssertFalse(
            RemoteOpticalFlowBudgetPlanner.isVTSRPairOverBudget(
                elapsedMs: 38.1,
                sourceIntervalMs: 41.7
            )
        )
        XCTAssertTrue(
            RemoteOpticalFlowBudgetPlanner.isVTSRPairOverBudget(
                elapsedMs: 42.0,
                sourceIntervalMs: 41.7
            )
        )
        XCTAssertEqual(RemoteOpticalFlowBudgetPlanner.vtsrOverloadStreakLimit, 6)
    }

    func testLookaheadMonotonicPullBackpressureAndCrossSeekStaleDrop() {
        // 1. 验证 4 参数 queueCap 覆盖 lag + decodeLead，配合 shouldThrottleLookaheadPull 实现零 qfull 驱逐
        let cap120 = RemoteOpticalFlowBudgetPlanner.recommendedRemoteANEQueueCap(
            targetFPS: 120.0,
            maxQueued: 60,
            pacerLagSeconds: 0.120,
            decodeLeadSeconds: 0.088
        )
        XCTAssertGreaterThanOrEqual(cap120, 29)
        XCTAssertTrue(
            RemoteOpticalFlowBudgetPlanner.shouldThrottleLookaheadPull(
                queuedFrames: cap120 - 5,
                queueCap: cap120,
                batchSize: 5
            )
        )
        XCTAssertFalse(
            RemoteOpticalFlowBudgetPlanner.shouldThrottleLookaheadPull(
                queuedFrames: 12,
                queueCap: cap120,
                batchSize: 5
            )
        )

        var simQueue: [(pts: Double, buffer: Int)] = []
        var nextSourceIdx = 0
        let sourceInterval = 1.0 / 24.0
        let pacerLag = 0.120
        let decodeLead = 0.088
        let effLag = RemoteOpticalFlowBudgetPlanner.effectivePacerLagSeconds(
            pacerLagSeconds: pacerLag,
            decodeLeadSeconds: decodeLead
        )
        var headEvictions = 0
        for tick in 0..<600 {
            let clockPTS = Double(tick) / 120.0
            let throttled = RemoteOpticalFlowBudgetPlanner.shouldThrottleLookaheadPull(
                queuedFrames: simQueue.count,
                queueCap: cap120,
                batchSize: 5
            )
            let targetSourcePTS = clockPTS + decodeLead
            while !throttled, Double(nextSourceIdx) * sourceInterval <= targetSourcePTS + 0.0001 {
                let basePTS = Double(nextSourceIdx) * sourceInterval
                for sub in 0..<5 {
                    if simQueue.count >= cap120 {
                        simQueue.removeFirst()
                        headEvictions += 1
                    }
                    simQueue.append((pts: basePTS + Double(sub) * (sourceInterval / 5.0), buffer: sub))
                }
                nextSourceIdx += 1
            }
            let pacerNow = max(0.0, clockPTS - effLag)
            _ = OpticalFlowFramePacer.dequeueNextFrame(
                from: &simQueue,
                now: pacerNow,
                isInterpolationEnabled: true,
                maxLateGraceSeconds: 0.160
            )
        }
        XCTAssertEqual(headEvictions, 0, "前瞻拉帧背压 + 动态 queueCap 必须彻底消除 120fps qfull 驱逐")

        // 2. 验证跨 Seek 单元素陈旧帧（3344.9s vs 5397.6s）必须被立即丢弃而不送显算出 -2052691ms
        var crossSeekQueue: [(pts: Double, buffer: Int)] = [(3344.9, 99)]
        let crossSeekResult = OpticalFlowFramePacer.dequeueNextFrame(
            from: &crossSeekQueue,
            now: 5397.6,
            isInterpolationEnabled: true,
            maxLateGraceSeconds: 0.160
        )
        XCTAssertNil(crossSeekResult.frame)
        XCTAssertEqual(crossSeekResult.droppedCount, 1)
        XCTAssertTrue(crossSeekQueue.isEmpty)

        // 3. 验证 Seek 后时钟已到达 5397.6s 但解出残帧仍为 3342.8s 时，不污染 lastSamplePTS 且后续正常提交新帧无二次重置
        var guardState = RemoteClockContinuityGuard()
        guardState.beginSeek(targetPTS: 5397.6)
        let staleSampleOnArrival = guardState.evaluateTick(
            mediaClock: 5397.62,
            pulledSamplePTS: 3342.8,
            isActivelyPlaying: true
        )
        XCTAssertEqual(
            staleSampleOnArrival,
            .resetPipelineAndContinue(activeClockPTS: 5397.62, shouldSubmitSample: false)
        )
        let freshSampleTick = guardState.evaluateTick(
            mediaClock: 5397.66,
            pulledSamplePTS: 5397.65,
            isActivelyPlaying: true
        )
        XCTAssertEqual(
            freshSampleTick,
            .normal(activeClockPTS: 5397.66, shouldSubmitSample: true)
        )
    }

    func testGentleCatchupDripsSingleFrameAndPrevents200msSnowball() {
        // 1. 稳定微抖动 (lag <= 30ms) 必须 0 丢帧
        var jitterQueue: [(pts: Double, buffer: Int)] = (0..<8).map { idx in
            (pts: 10.0 + Double(idx) / 120.0, buffer: idx)
        }
        let jitterPop = OpticalFlowFramePacer.dequeueNextFrame(
            from: &jitterQueue,
            now: 10.025,
            isInterpolationEnabled: true,
            maxLateGraceSeconds: 0.115,
            gentleCatchupLagSeconds: 0.045
        )
        XCTAssertEqual(jitterPop.droppedCount, 0)
        XCTAssertEqual(jitterPop.frame, 0)

        // 2. 注入 12 tick (+100ms) VSync 堆积后，单帧温和泄压每拍最多丢 1 帧，且 60 tick 内将 avDelta 拉回安全区不滚雪球
        var simQueue: [(pts: Double, buffer: Int)] = []
        var nextPTS = 0.0
        let interval120 = 1.0 / 120.0
        // 预填充 22 帧 (~183ms) 模拟短暂 stall 后积压
        for i in 0..<22 {
            simQueue.append((pts: nextPTS, buffer: i))
            nextPTS += interval120
        }

        var maxDropsInOneTick = 0
        var lastLagMs = 0.0
        var seq = 22
        for tick in 0..<80 {
            let pacerNow = 0.100 + Double(tick) * interval120
            simQueue.append((pts: nextPTS, buffer: seq))
            seq += 1
            nextPTS += interval120

            let res = OpticalFlowFramePacer.dequeueNextFrame(
                from: &simQueue,
                now: pacerNow,
                isInterpolationEnabled: true,
                maxLateGraceSeconds: 0.115,
                gentleCatchupLagSeconds: 0.045
            )
            maxDropsInOneTick = max(maxDropsInOneTick, res.droppedCount)
            if let presentedPTS = res.presentedPTS {
                lastLagMs = (presentedPTS - pacerNow) * 1000.0
            }
        }
        XCTAssertLessThanOrEqual(maxDropsInOneTick, 1, "温和泄压应每拍最多跳过 1 帧而非攒到 -200ms 雪崩爆丢十余帧")
        XCTAssertGreaterThanOrEqual(lastLagMs, -55.0, "60–80 tick 内应平滑消化积压滞后")
        XCTAssertLessThanOrEqual(lastLagMs, 10.0)
    }

    func testVTSRBudgetGuardToleranceAndInitialResumeSeekGuard() {
        // 1. 60fps + VTSR 在 40.5ms (<41.7ms) 连续跑满时不误触发降级；真实超预算 43.5ms 连续两窗才退回
        let vtsrSourceInterval = RemoteOpticalFlowBudgetPlanner.effectiveBudgetGuardSourceIntervalMs(
            sourceIntervalMs: 41.7,
            usedVTSR: true
        )
        XCTAssertGreaterThan(vtsrSourceInterval, 43.0)

        var healthyGuard = OpticalFlowBudgetGuard(
            windowSize: 12,
            overloadRatioThreshold: 0.97,
            consecutiveOverloadWindowsRequired: 2,
            maxConsecutiveCatchUpSkips: 5,
            cooldownPairs: 30
        )
        for _ in 0..<24 {
            let action = healthyGuard.recordPair(
                processMs: 40.5,
                sourceIntervalMs: vtsrSourceInterval,
                skippedForCatchUp: false,
                canDowngradeResolution: true,
                canDowngradeTargetFPS: true
            )
            XCTAssertEqual(action, .keep, "39.3–40.5ms 跑满 60fps 时绝不应误杀 VTSR")
        }

        var overloadGuard = OpticalFlowBudgetGuard(
            windowSize: 12,
            overloadRatioThreshold: 0.97,
            consecutiveOverloadWindowsRequired: 2,
            maxConsecutiveCatchUpSkips: 5,
            cooldownPairs: 30
        )
        var downgraded = false
        for _ in 0..<24 {
            let action = overloadGuard.recordPair(
                processMs: 44.0,
                sourceIntervalMs: vtsrSourceInterval,
                skippedForCatchUp: false,
                canDowngradeResolution: true,
                canDowngradeTargetFPS: true
            )
            if action == .downgradeResolution {
                downgraded = true
            }
        }
        XCTAssertTrue(downgraded)

        // 2. 验证历史续播启动前置 beginSeek 阻止 t=0.0 帧误呈现并在 completeSeek 后恢复
        var clockGuard = RemoteClockContinuityGuard()
        clockGuard.beginSeek(targetPTS: 5421.27)
        XCTAssertEqual(
            clockGuard.evaluateTick(mediaClock: 0.0, pulledSamplePTS: 0.0, isActivelyPlaying: true),
            .ignorePendingSeek
        )
        clockGuard.completeSeek()
        XCTAssertEqual(
            clockGuard.evaluateTick(mediaClock: 5421.30, pulledSamplePTS: 5421.30, isActivelyPlaying: true),
            .normal(activeClockPTS: 5421.30, shouldSubmitSample: true)
        )
    }

    func testSevereOverloadFastDowngradeInBudgetGuard() {
        var guardState = OpticalFlowBudgetGuard()
        for _ in 0..<2 {
            XCTAssertEqual(guardState.recordPair(processMs: 125.0, sourceIntervalMs: 41.7, skippedForCatchUp: false, canDowngradeResolution: true, canDowngradeTargetFPS: false), .keep)
        }
        // Normal pair resets severe overload streak
        XCTAssertEqual(guardState.recordPair(processMs: 18.0, sourceIntervalMs: 41.7, skippedForCatchUp: false, canDowngradeResolution: true, canDowngradeTargetFPS: false), .keep)
        // Three consecutive >=2.2x pairs trigger immediate downgrade without waiting 24 pairs
        for _ in 0..<2 {
            XCTAssertEqual(guardState.recordPair(processMs: 590.0, sourceIntervalMs: 41.7, skippedForCatchUp: false, canDowngradeResolution: true, canDowngradeTargetFPS: false), .keep)
        }
        XCTAssertEqual(guardState.recordPair(processMs: 590.0, sourceIntervalMs: 41.7, skippedForCatchUp: false, canDowngradeResolution: true, canDowngradeTargetFPS: false), .downgradeResolution)
    }
}
