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

final class GlassMPVTests: XCTestCase {
    func testSampleMP4Generation() async throws {
        let url = try await TestVideoGenerator.generateSampleMP4(
            durationSeconds: 3.0,
            width: 640,
            height: 360,
            fps: 30
        )
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path), "应生成本地 MP4 文件")

        let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
        let fileSize = (attrs[.size] as? NSNumber)?.intValue ?? 0
        XCTAssertGreaterThan(fileSize, 10_000, "生成的测试视频文件过小: \(fileSize)")

        let asset = AVURLAsset(url: url)
        let duration = try await asset.load(.duration)
        XCTAssertGreaterThanOrEqual(duration.seconds, 2.5)

        let tracks = try await asset.loadTracks(withMediaType: .video)
        XCTAssertEqual(tracks.count, 1)
        let naturalSize = try await tracks[0].load(.naturalSize)
        XCTAssertEqual(Int(naturalSize.width), 640)
        XCTAssertEqual(Int(naturalSize.height), 360)
    }
    func testLocalMediaImporterSanitizationAndCopy() async throws {
        let sanitized = LocalMediaImporter.sanitizeFilenameComponent("测试 视频#1:2?3/4")
        XCTAssertFalse(sanitized.isEmpty)
        XCTAssertFalse(sanitized.contains("/"))
        XCTAssertFalse(sanitized.contains(":"))
        XCTAssertFalse(sanitized.contains("#"))
        XCTAssertFalse(sanitized.contains("?"))

        let sampleURL = try await TestVideoGenerator.generateSampleMP4(
            durationSeconds: 1.0,
            width: 320,
            height: 180,
            fps: 30
        )
        let cachesDir = try XCTUnwrap(
            FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
        )
        try FileManager.default.createDirectory(at: cachesDir, withIntermediateDirectories: true)
        let sourceURL = cachesDir.appendingPathComponent("测试 视频#1[120Hz].mp4")
        if FileManager.default.fileExists(atPath: sourceURL.path) {
            try FileManager.default.removeItem(at: sourceURL)
        }
        try FileManager.default.copyItem(at: sampleURL, to: sourceURL)
        defer {
            try? FileManager.default.removeItem(at: sourceURL)
        }

        let importedURL = try await LocalMediaImporter.preparePlayableLocalURL(
            from: sourceURL,
            isSecurityScoped: false
        )
        defer {
            try? FileManager.default.removeItem(at: importedURL)
        }

        let importsRoot = LocalMediaImporter.importsDirectory.standardizedFileURL.path
        XCTAssertTrue(
            importedURL.standardizedFileURL.path.hasPrefix(importsRoot),
            "导入文件应落在沙盒导入目录: \(importedURL.path)"
        )
        XCTAssertTrue(FileManager.default.isReadableFile(atPath: importedURL.path))
        let attrs = try FileManager.default.attributesOfItem(atPath: importedURL.path)
        let size = (attrs[.size] as? NSNumber)?.intValue ?? 0
        XCTAssertGreaterThan(size, 10_000)
    }
    @MainActor
    func testOpticalFlowSampleBufferDisplayImmediately() throws {
        var pixelBufferOpt: CVPixelBuffer?
        let status = CVPixelBufferCreate(
            kCFAllocatorDefault,
            64,
            64,
            kCVPixelFormatType_32BGRA,
            [kCVPixelBufferIOSurfacePropertiesKey as String: [:]] as CFDictionary,
            &pixelBufferOpt
        )
        XCTAssertEqual(status, kCVReturnSuccess)
        let pixelBuffer = try XCTUnwrap(pixelBufferOpt)

        let controller = OpticalFlowPlayerController()
        let sampleBuffer = try XCTUnwrap(controller.makeSampleBuffer(from: pixelBuffer, ptsSeconds: 0.5))
        let attachments = try XCTUnwrap(
            CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false)
        )
        XCTAssertGreaterThan(CFArrayGetCount(attachments), 0)

        let dict = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFDictionary.self)
        let key = Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque()
        let valPtr = try XCTUnwrap(CFDictionaryGetValue(dict, key))
        XCTAssertTrue(CFBooleanGetValue(unsafeBitCast(valPtr, to: CFBoolean.self)))
    }
    @MainActor
    func testOpticalFlowAttachConfiguresTimebaseAndSampleBuffer() throws {
        let container = SampleBufferDisplayContainerView(frame: CGRect(x: 0, y: 0, width: 320, height: 180))
        XCTAssertNil(container.displayLayer.controlTimebase)

        let controller = OpticalFlowPlayerController()
        controller.attach(to: container.displayLayer)
        let timebase = try XCTUnwrap(container.displayLayer.controlTimebase, "attach 后应绑定 controlTimebase 以防止高起点 seek 黑屏")
        XCTAssertGreaterThan(CMTimebaseGetRate(timebase), 0)

        var pixelBufferOpt: CVPixelBuffer?
        let status = CVPixelBufferCreate(
            kCFAllocatorDefault,
            64,
            64,
            kCVPixelFormatType_32BGRA,
            [kCVPixelBufferIOSurfacePropertiesKey as String: [:]] as CFDictionary,
            &pixelBufferOpt
        )
        XCTAssertEqual(status, kCVReturnSuccess)
        let pixelBuffer = try XCTUnwrap(pixelBufferOpt)

        let sampleBuffer = try XCTUnwrap(controller.makeSampleBuffer(from: pixelBuffer, ptsSeconds: 120.0))
        XCTAssertTrue(CMSampleBufferGetPresentationTimeStamp(sampleBuffer).isValid)
        let attachments = try XCTUnwrap(
            CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false)
        )
        let dict = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFDictionary.self)
        let key = Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque()
        let valPtr = try XCTUnwrap(CFDictionaryGetValue(dict, key))
        XCTAssertTrue(CFBooleanGetValue(unsafeBitCast(valPtr, to: CFBoolean.self)))
    }
    func testPlaybackHUDMetricsFormattingAndParsing() {
        XCTAssertEqual(PlaybackHUDMetrics.formatCodecName("hvc1"), "HEVC")
        XCTAssertEqual(PlaybackHUDMetrics.formatCodecName("avc1"), "H.264")
        XCTAssertEqual(PlaybackHUDMetrics.formatCodecName("av01"), "AV1")
        XCTAssertEqual(PlaybackHUDMetrics.formatCodecName(""), "--")

        XCTAssertEqual(PlaybackHUDMetrics.parseBitDepth(fromPixelFormat: "nv12"), "8-bit")
        XCTAssertEqual(PlaybackHUDMetrics.parseBitDepth(fromPixelFormat: "yuv420p"), "8-bit")
        XCTAssertEqual(PlaybackHUDMetrics.parseBitDepth(fromPixelFormat: "p010le"), "10-bit")
        XCTAssertEqual(PlaybackHUDMetrics.parseBitDepth(fromPixelFormat: "x420"), "10-bit")
        XCTAssertEqual(PlaybackHUDMetrics.parseBitDepth(fromPixelFormat: "yuv420p12le"), "12-bit")
        XCTAssertEqual(PlaybackHUDMetrics.parseBitDepth(fromPixelFormat: "p016"), "16-bit")
        XCTAssertEqual(PlaybackHUDMetrics.parseBitDepth(fromPixelFormat: ""), "--")

        XCTAssertEqual(PlaybackHUDMetrics.formatHDRTag(isHDRContent: true, transferName: "pq", isHDRActive: false), "HDR10")
        XCTAssertEqual(PlaybackHUDMetrics.formatHDRTag(isHDRContent: true, transferName: "pq", isHDRActive: true), "HDR10✓")
        XCTAssertEqual(PlaybackHUDMetrics.formatHDRTag(isHDRContent: true, transferName: "hlg", isHDRActive: false), "HLG")
        XCTAssertEqual(PlaybackHUDMetrics.formatHDRTag(isHDRContent: false, transferName: "bt.709", isHDRActive: false), "SDR")
        XCTAssertEqual(PlaybackHUDMetrics.formatHDRTag(isHDRContent: true, transferName: nil, isHDRActive: false, isDolbyVision: true), "杜比视界")
        XCTAssertEqual(PlaybackHUDMetrics.formatHDRTag(isHDRContent: true, transferName: nil, isHDRActive: true, isDolbyVision: true), "杜比视界✓")
        XCTAssertEqual(PlaybackHUDMetrics.formatCodecName("dvh1"), "HEVC (DV)")
        XCTAssertEqual(PlaybackHUDMetrics.formatCodecName("dav1"), "AV1 (DV)")

        XCTAssertEqual(PlaybackHUDMetrics.formatDecoderBadge(hardwareDecoder: "videotoolbox"), "硬解 VT")
        XCTAssertEqual(PlaybackHUDMetrics.formatDecoderBadge(hardwareDecoder: "software"), "软解")

        XCTAssertEqual(ThermalLevel(state: .nominal).rawValue, "正常")
        XCTAssertEqual(ThermalLevel(state: .fair).rawValue, "温热")
        XCTAssertEqual(ThermalLevel(state: .serious).rawValue, "过热")
        XCTAssertEqual(ThermalLevel(state: .critical).rawValue, "严重过热")

        let metrics = PlaybackHUDMetrics(
            engineBadge: "ANE",
            interpolationBadge: "光流96fps",
            codec: "hevc",
            width: 1920,
            height: 1080,
            sourceFPS: 23.976,
            outputFPS: 96.0,
            bitDepth: "10-bit",
            hdrTag: "HDR10",
            isHDRActive: false,
            decoderBadge: "VT+LowLatency 986×720 [×4]",
            droppedFrames: 0,
            thermalLevel: .nominal
        )
        XCTAssertEqual(metrics.videoStreamSummary, "HEVC · 1920×1080 · 10-bit HDR10")
        XCTAssertEqual(metrics.fpsSummary, "23.98 → 96.0 fps")
        XCTAssertEqual(metrics.pipelineSummary, "VT+LowLatency 986×720 [×4] · 光流96fps")
    }
    @MainActor
    func testNativeDocumentPickerConfigurationAndPhotoPermission() throws {
        let picker = NativeDocumentPickerPresenter.makePicker()
        XCTAssertFalse(picker.allowsMultipleSelection)
        XCTAssertEqual(picker.modalPresentationStyle, .formSheet)
        XCTAssertTrue(NativeDocumentPickerPresenter.supportedContentTypes.contains(.movie))
        XCTAssertTrue(NativeDocumentPickerPresenter.supportedContentTypes.contains(.item))

        let photoUsage = Bundle.main.object(forInfoDictionaryKey: "NSPhotoLibraryUsageDescription") as? String
        XCTAssertNotNil(photoUsage)
        XCTAssertFalse((photoUsage ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }
    func testSuperResolutionPolicy4KGating() {
        XCTAssertTrue(SuperResolutionPolicy.isAlready4K(width: 3840, height: 2160))
        XCTAssertTrue(SuperResolutionPolicy.isAlready4K(width: 2160, height: 3840))
        XCTAssertTrue(SuperResolutionPolicy.isAlready4K(width: 4096, height: 2160))
        XCTAssertTrue(SuperResolutionPolicy.isAlready4K(width: 2960, height: 2160))
        XCTAssertFalse(SuperResolutionPolicy.isAlready4K(width: 1920, height: 1080))
        XCTAssertFalse(SuperResolutionPolicy.isAlready4K(width: 2560, height: 1440))
        XCTAssertFalse(SuperResolutionPolicy.isAlready4K(width: 0, height: 0))

        XCTAssertNotNil(SuperResolutionPolicy.disabledReason(width: 3840, height: 2160))
        XCTAssertNil(SuperResolutionPolicy.disabledReason(width: 1920, height: 1080))
    }
    func testDiagnosticLogExporterBuildAndWrite() throws {
        let report = DiagnosticLogExporter.buildReport(
            version: "v0.1.0-beta.1",
            engineName: "ANE 光流核",
            playbackState: "播放中",
            resolution: "1920×1080",
            fpsSummary: "24.0 → 96.0 fps",
            decoderSummary: "HEVC / VT+LowLatency",
            is4KGated: false,
            telemetrySummary: ["ANE Clock: 合成单调时钟"],
            selfCheck: "self-check-ok",
            opticalLogs: ["[ane] idle"]
        )
        XCTAssertTrue(report.contains("GlassMPV v0.1.0-beta.1"))
        XCTAssertTrue(report.contains("4K Super-Res Gated: NO"))
        XCTAssertTrue(report.contains("--- Interpolation Telemetry ---"))
        XCTAssertTrue(report.contains("ANE Clock: 合成单调时钟"))
        XCTAssertTrue(report.contains("--- Self Check ---"))
        XCTAssertTrue(report.contains("self-check-ok"))
        XCTAssertFalse(report.contains("--- MPV Logs"))
        XCTAssertTrue(report.contains("--- Optical Flow Logs (1) ---"))
        XCTAssertTrue(report.contains("[ane] idle"))

        let fileURL = try DiagnosticLogExporter.writeLogFile(content: report)
        defer {
            try? FileManager.default.removeItem(at: fileURL)
        }
        XCTAssertEqual(fileURL.pathExtension.lowercased(), "txt")
        XCTAssertTrue(FileManager.default.fileExists(atPath: fileURL.path))
        let readBack = try String(contentsOf: fileURL, encoding: .utf8)
        XCTAssertEqual(readBack, report)
    }
    @MainActor
    func testOrientationControllerStateTransitions() {
        let controller = OrientationController.shared
        defer {
            controller.returnToHomeOrientation()
        }

        controller.enterVideoLandscape()
        XCTAssertEqual(controller.supportedMask, .landscape)
        XCTAssertTrue(controller.isLandscapeLocked)

        controller.toggleVideoOrientation()
        XCTAssertEqual(controller.supportedMask, .portrait)
        XCTAssertFalse(controller.isLandscapeLocked)

        controller.toggleVideoOrientation()
        XCTAssertEqual(controller.supportedMask, .landscape)
        XCTAssertTrue(controller.isLandscapeLocked)

        controller.returnToHomeOrientation()
        XCTAssertEqual(controller.supportedMask, .allButUpsideDown)
        XCTAssertFalse(controller.isLandscapeLocked)
    }
    @MainActor
    func testOpticalFlowPendingFirstFrameDeliveredOnAttach() throws {
        var pixelBufferOpt: CVPixelBuffer?
        let status = CVPixelBufferCreate(
            kCFAllocatorDefault,
            64,
            64,
            kCVPixelFormatType_32BGRA,
            [kCVPixelBufferIOSurfacePropertiesKey as String: [:]] as CFDictionary,
            &pixelBufferOpt
        )
        XCTAssertEqual(status, kCVReturnSuccess)
        let pixelBuffer = try XCTUnwrap(pixelBufferOpt)

        let controller = OpticalFlowPlayerController()
        controller.isLoadingPipeline = true
        controller.cachePendingFirstFrame(pixelBuffer, ptsSeconds: 0.25)

        let container = SampleBufferDisplayContainerView(frame: CGRect(x: 0, y: 0, width: 320, height: 180))
        controller.attach(to: container)

        XCTAssertNotNil(container.displayLayer.controlTimebase)
        XCTAssertEqual(controller.presentedFrameCount, 1)
        XCTAssertFalse(controller.isLoadingPipeline)
    }
    @MainActor
    func testSampleBufferDisplayContainerRotationLayout() {
        let container = SampleBufferDisplayContainerView(frame: CGRect(x: 0, y: 0, width: 400, height: 200))
        XCTAssertTrue(container.displayLayer.superlayer === container.layer)
        XCTAssertEqual(container.displayLayer.bounds.size.width, 400, accuracy: 0.5)
        XCTAssertEqual(container.displayLayer.bounds.size.height, 200, accuracy: 0.5)

        let quarterTurn = CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 1080, ty: 0)
        XCTAssertTrue(SampleBufferDisplayContainerView.isQuarterTurnTransform(quarterTurn))
        container.applyVideoTransform(quarterTurn)

        XCTAssertEqual(container.displayLayer.bounds.size.width, 200, accuracy: 0.5)
        XCTAssertEqual(container.displayLayer.bounds.size.height, 400, accuracy: 0.5)
        XCTAssertEqual(container.displayLayer.position.x, 200, accuracy: 0.5)
        XCTAssertEqual(container.displayLayer.position.y, 100, accuracy: 0.5)
        let applied = container.displayLayer.affineTransform()
        XCTAssertEqual(applied.tx, 0, accuracy: 1e-4)
        XCTAssertEqual(applied.ty, 0, accuracy: 1e-4)
        XCTAssertEqual(applied.b, 1, accuracy: 1e-4)

        XCTAssertTrue(OpticalFlowPlayerController.isValidInterpolationDelta(1.0 / 24.0))
        XCTAssertFalse(OpticalFlowPlayerController.isValidInterpolationDelta(0.001))
        XCTAssertFalse(OpticalFlowPlayerController.isValidInterpolationDelta(1.5))
    }
    func testInterpolationVerdictANE() {
        let offVerdict = InterpolationVerdict.evaluateANE(
            isEnabled: false,
            interpolatedCount: 0,
            failedCount: 0,
            presentedCount: 24,
            actualOutputFPS: 24.0,
            sourceFPS: 24.0,
            errorMessage: nil
        )
        XCTAssertEqual(offVerdict, .off)
        XCTAssertFalse(offVerdict.isEffective)
        XCTAssertEqual(offVerdict.shortLabel, "未开启")

        let aneActive = InterpolationVerdict.evaluateANE(
            interpolatedCount: 12,
            failedCount: 0,
            presentedCount: 24,
            actualOutputFPS: 48.0,
            sourceFPS: 24.0,
            errorMessage: nil
        )
        XCTAssertTrue(aneActive.isEffective)
        XCTAssertEqual(aneActive.shortLabel, "ANE光流生效")

        let aneFailedErr = InterpolationVerdict.evaluateANE(
            interpolatedCount: 0,
            failedCount: 0,
            presentedCount: 0,
            actualOutputFPS: 0,
            sourceFPS: 24.0,
            errorMessage: "reader failed"
        )
        XCTAssertFalse(aneFailedErr.isEffective)
        XCTAssertEqual(aneFailedErr.shortLabel, "ANE光流失败")

        let aneFailedCount = InterpolationVerdict.evaluateANE(
            interpolatedCount: 0,
            failedCount: 3,
            presentedCount: 10,
            actualOutputFPS: 24.0,
            sourceFPS: 24.0,
            errorMessage: nil
        )
        XCTAssertFalse(aneFailedCount.isEffective)
        XCTAssertEqual(aneFailedCount.shortLabel, "ANE光流失败")

        let anePending = InterpolationVerdict.evaluateANE(
            interpolatedCount: 0,
            failedCount: 0,
            presentedCount: 5,
            actualOutputFPS: 24.0,
            sourceFPS: 24.0,
            errorMessage: nil
        )
        XCTAssertFalse(anePending.isEffective)
        XCTAssertEqual(anePending.shortLabel, "ANE预热中")
    }
    func testRuntimeTelemetrySampleFormattingAndReportInclusion() {
        let passSample = RuntimeTelemetrySample(
            playbackState: "播放中",
            mediaTime: 12.5,
            width: 1920,
            height: 1080,
            sourceFPS: 24.0,
            outputFPS: 24.0,
            droppedFrames: 0,
            aneInterpolated: 0,
            aneSkipped: 0,
            aneFailed: 0,
            anePresented: 300,
            aneAvgMs: 0,
            aneTargetFPS: "原帧率",
            aneBackend: "原帧率直通",
            verdictLabel: "未开启",
            thermalLevel: .nominal
        )
        let aneSample = RuntimeTelemetrySample(
            playbackState: "播放中",
            mediaTime: 14.0,
            width: 1920,
            height: 1080,
            sourceFPS: 24.0,
            outputFPS: 95.8,
            droppedFrames: 0,
            aneInterpolated: 72,
            aneSkipped: 0,
            aneFailed: 0,
            anePresented: 96,
            aneAvgMs: 12.4,
            aneTargetFPS: "96fps",
            aneBackend: "LowLatency 986×720 [×4]",
            verdictLabel: "ANE光流生效",
            thermalLevel: .fair
        )

        let passLine = passSample.formatLogLine(timeString: "14:32:42.000")
        XCTAssertTrue(passLine.contains("[14:32:42.000] [PASS]"))
        XCTAssertTrue(passLine.contains("backend=原帧率直通"))
        XCTAssertTrue(passLine.contains("verdict=未开启"))

        let aneLine = aneSample.formatLogLine(timeString: "14:32:44.000")
        XCTAssertTrue(aneLine.contains("[14:32:44.000] [ANE]"))
        XCTAssertTrue(aneLine.contains("ane(interp=72,skip=0,fail=0,pres=96,avg=12.4ms)"))
        XCTAssertTrue(aneLine.contains("verdict=ANE光流生效"))

        let report = DiagnosticLogExporter.buildReport(
            version: "v0.1.0-beta.1",
            engineName: "ANE 光流核",
            playbackState: "播放中",
            resolution: "1920×1080",
            fpsSummary: "24.0 → 96.0 fps",
            decoderSummary: "HEVC / VT+LowLatency",
            is4KGated: false,
            telemetrySummary: ["Interpolation Verdict: ANE光流生效"],
            runtimeTimeline: [passLine, aneLine],
            selfCheck: "ok",
            opticalLogs: []
        )
        XCTAssertTrue(report.contains("--- Runtime Telemetry Timeline (2) ---"))
        XCTAssertTrue(report.contains(passLine))
        XCTAssertTrue(report.contains(aneLine))
    }
    @MainActor
    func testCoordinatorIdempotencyAndPassthroughMode() async throws {
        let coordinator = PlayerCoordinator()
        defer { coordinator.closeToHome() }

        XCTAssertEqual(coordinator.interpolationMode, .vtOpticalFlow)
        XCTAssertEqual(coordinator.opticalFlowTargetFPS, .x2)

        // 幂等防护：重复设置相同的 2× 不应触发冗余审计日志
        coordinator.setOpticalFlowTargetFPS(.x2)
        XCTAssertEqual(coordinator.uiAuditLogs.count, 0)

        // 若自动降档至 60fps，即使 requested 仍为 120fps，再次点选 120fps 应放行重试
        coordinator.setOpticalFlowTargetFPS(.fps120)
        XCTAssertEqual(coordinator.uiAuditLogs.count, 1)
        coordinator.opticalFlowController.effectiveTargetFPS = .fps60
        coordinator.setOpticalFlowTargetFPS(.fps120)
        XCTAssertEqual(coordinator.uiAuditLogs.count, 2)

        // 切换至原帧率直通并验证跨平台直通播放可在模拟器完成
        let displayContainer = SampleBufferDisplayContainerView(frame: CGRect(x: 0, y: 0, width: 320, height: 180))
        coordinator.opticalFlowController.attach(to: displayContainer)
        defer { _ = displayContainer }

        coordinator.setInterpolation(.off)
        XCTAssertEqual(coordinator.interpolationMode, .off)
        XCTAssertEqual(coordinator.hudMetrics.engineBadge, "PASS")

        let sampleURL = try await TestVideoGenerator.generateSampleMP4(
            durationSeconds: 1.5,
            width: 320,
            height: 180,
            fps: 24
        )
        func waitForPassthroughFrames(timeoutSeconds: TimeInterval) async throws {
            let deadline = Date().addingTimeInterval(timeoutSeconds)
            while Date() < deadline {
                if coordinator.opticalFlowController.errorMessage != nil {
                    break
                }
                if coordinator.opticalFlowController.presentedFrameCount > 0 {
                    break
                }
                try await Task.sleep(nanoseconds: 50_000_000)
            }
        }

        coordinator.open(url: sampleURL, isSecurityScoped: false)
        try await waitForPassthroughFrames(timeoutSeconds: 15.0)
        if coordinator.opticalFlowController.presentedFrameCount == 0 {
            coordinator.opticalFlowController.clearError()
            coordinator.open(url: sampleURL, isSecurityScoped: false)
            try await waitForPassthroughFrames(timeoutSeconds: 15.0)
        }
        XCTAssertNil(coordinator.opticalFlowController.errorMessage)
        XCTAssertGreaterThan(coordinator.opticalFlowController.presentedFrameCount, 0)
        XCTAssertEqual(coordinator.opticalFlowController.activeBackendLabel, "原帧率直通")
        XCTAssertFalse(coordinator.opticalFlowController.isInterpolationEnabled)
    }
    @MainActor
    func testDiagnosticLogUpgradeSessionSummaryAndMemorySampler() {
        let memMB = DeviceDiagnosticsSampler.currentMemoryFootprintMB()
        XCTAssertGreaterThan(memMB, 0)
        let deviceLine = DeviceDiagnosticsSampler.deviceSummaryLine(maxScreenFPS: 120)
        XCTAssertTrue(deviceLine.contains("ScreenMax=120Hz"))
        XCTAssertTrue(deviceLine.contains("AppMem="))

        let sample = RuntimeTelemetrySample(
            playbackState: "播放中",
            mediaTime: 8.5,
            width: 1480,
            height: 1080,
            sourceFPS: 24.0,
            outputFPS: 96.0,
            droppedFrames: 0,
            aneInterpolated: 60,
            aneSkipped: 0,
            aneFailed: 0,
            anePresented: 90,
            aneAvgMs: 12.4,
            aneTargetFPS: "96fps",
            aneBackend: "LowLatency 986×720 [×4]",
            aneQueueDepth: 14,
            avDeltaMs: 18.2,
            memoryFootprintMB: memMB,
            verdictLabel: "ANE光流生效",
            thermalLevel: .nominal
        )
        let line = sample.formatLogLine()
        let timeRegex = try? NSRegularExpression(pattern: #"^\[\d{2}:\d{2}:\d{2}\.\d{3}\]"#)
        let fullRange = NSRange(location: 0, length: line.utf16.count)
        XCTAssertNotNil(timeRegex?.firstMatch(in: line, range: fullRange), "日志时间戳应精确至毫秒 HH:mm:ss.SSS: \(line)")
        XCTAssertTrue(line.contains("backend=LowLatency 986×720 [×4]"))
        XCTAssertTrue(line.contains("q=14"))
        XCTAssertTrue(line.contains("avDelta=+18.2ms"))
        XCTAssertTrue(line.contains("mem="))

        let report = DiagnosticLogExporter.buildReport(
            version: "v0.1.0-beta.1",
            deviceInfo: deviceLine,
            engineName: "ANE 光流核",
            playbackState: "播放中",
            resolution: "2960×2160",
            fpsSummary: "24.0 → 96.0 fps",
            decoderSummary: "HEVC / VT+LowLatency",
            is4KGated: true,
            telemetrySummary: ["Snapshot Source: last-session"],
            runtimeTimeline: [line],
            uiAuditLogs: ["[09:20:01.123] [ui-switch] setOpticalFlowTargetFPS 2× -> 120fps"],
            selfCheck: "ok",
            opticalLogs: []
        )
        XCTAssertTrue(report.contains("Device: \(deviceLine)"))
        XCTAssertTrue(report.contains("--- UI Switch Audit (1) ---"))

        let coordinator = PlayerCoordinator()
        coordinator.currentURL = URL(fileURLWithPath: "/tmp/sample.mp4")
        coordinator.opticalFlowController.videoWidth = 1920
        coordinator.opticalFlowController.videoHeight = 1080
        coordinator.opticalFlowController.videoCodec = "hevc"
        coordinator.captureRuntimeTelemetrySample()
        coordinator.closeToHome()
        XCTAssertNil(coordinator.currentURL)
        XCTAssertEqual(coordinator.lastSessionSummary?.resolution, "1920×1080")
        XCTAssertEqual(coordinator.lastSessionSummary?.mediaFilename, "sample.mp4")
    }
    @MainActor
    func testIdentifiableSelectionTagsDolbyVisionAndDisplaySwitches() throws {
        // 确保 Identifiable id 为自身而非 String，防止 SwiftUI 选择器 Tag 失配
        for tier in OpticalFlowTargetFPS.allCases {
            XCTAssertEqual(tier.id, tier)
        }
        for mode in InterpolationMode.allCases {
            XCTAssertEqual(mode.id, mode)
        }

        let coordinator = PlayerCoordinator()
        defer { coordinator.closeToHome() }

        coordinator.selectFrameRateOption(.fps60)
        XCTAssertEqual(coordinator.interpolationMode, .vtOpticalFlow)
        XCTAssertEqual(coordinator.opticalFlowTargetFPS, .fps60)
        XCTAssertEqual(coordinator.opticalFlowController.requestedTargetFPS, .fps60)

        coordinator.selectFrameRateOption(.fps120)
        XCTAssertEqual(coordinator.opticalFlowTargetFPS, .fps120)
        XCTAssertEqual(coordinator.opticalFlowController.requestedTargetFPS, .fps120)

        coordinator.selectFrameRateOption(nil)
        XCTAssertEqual(coordinator.interpolationMode, .off)

        coordinator.selectFrameRateOption(.x2)
        XCTAssertEqual(coordinator.interpolationMode, .vtOpticalFlow)
        XCTAssertEqual(coordinator.opticalFlowTargetFPS, .x2)

        coordinator.setEDREnabled(false)
        XCTAssertFalse(coordinator.isEDREnabled)
        XCTAssertFalse(coordinator.opticalFlowController.isEDREnabled)
        coordinator.setEDREnabled(true)
        XCTAssertTrue(coordinator.opticalFlowController.isEDREnabled)

        coordinator.setAspectFill(true)
        XCTAssertTrue(coordinator.opticalFlowController.isAspectFill)

        coordinator.setLooping(false)
        XCTAssertFalse(coordinator.opticalFlowController.isLoopingEnabled)

        // Dolby Vision 描述归一化保留 dvcC 与 passthrough 优先级
        var dvDescOpt: CMVideoFormatDescription?
        let dvAtoms: [String: Any] = [
            "hvcC": Data([1, 2, 3, 4]),
            "dvcC": Data([1, 0, 0, 5])
        ]
        let dvExt: [String: Any] = [
            kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms as String: dvAtoms,
            kCMFormatDescriptionExtension_TransferFunction as String: kCMFormatDescriptionTransferFunction_SMPTE_ST_2084_PQ as String
        ]
        let dvStatus = CMVideoFormatDescriptionCreate(
            allocator: kCFAllocatorDefault,
            codecType: HEVCFormatNormalizer.fourCCCode("dvhe"),
            width: 3840,
            height: 2160,
            extensions: dvExt as CFDictionary,
            formatDescriptionOut: &dvDescOpt
        )
        XCTAssertEqual(dvStatus, noErr)
        let dvDesc = try XCTUnwrap(dvDescOpt)
        let dvCandidates = HEVCFormatNormalizer.makeNormalizedFormatDescriptionCandidates(from: dvDesc)
        XCTAssertEqual(dvCandidates.first?.strategy, "dvhe-to-dvh1")
        XCTAssertTrue(dvCandidates.contains(where: { $0.strategy == "passthrough" }))
        let cleanAtoms = (CMFormatDescriptionGetExtensions(dvCandidates[0].description) as? [String: Any])?[
            kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms as String
        ] as? [String: Any]
        XCTAssertNotNil(cleanAtoms?["dvcC"])
    }
    func testPlayerGestureMathZonesScrubAndLevels() {
        XCTAssertEqual(PlayerGestureMath.zone(forX: 50, inWidth: 400), .left)
        XCTAssertEqual(PlayerGestureMath.zone(forX: 200, inWidth: 400), .center)
        XCTAssertEqual(PlayerGestureMath.zone(forX: 350, inWidth: 400), .right)

        let forwardDelta = PlayerGestureMath.seekDeltaSeconds(translationX: 200, viewWidth: 400, duration: 1200)
        let backwardDelta = PlayerGestureMath.seekDeltaSeconds(translationX: -200, viewWidth: 400, duration: 1200)
        XCTAssertGreaterThan(forwardDelta, 40.0)
        XCTAssertEqual(forwardDelta, -backwardDelta, accuracy: 0.01)

        let upLevel = PlayerGestureMath.adjustedLevel(start: 0.5, translationY: -100, viewHeight: 400)
        XCTAssertGreaterThan(upLevel, 0.5)
        let clampedMax = PlayerGestureMath.adjustedLevel(start: 0.9, translationY: -300, viewHeight: 400)
        XCTAssertEqual(clampedMax, 1.0, accuracy: 0.001)
        let clampedMin = PlayerGestureMath.adjustedLevel(start: 0.1, translationY: 300, viewHeight: 400)
        XCTAssertEqual(clampedMin, 0.0, accuracy: 0.001)
    }
    func testPlayerGestureMathPinchZoom() {
        XCTAssertEqual(PlayerGestureMath.pinchTargetAspectFill(scale: 1.25, currentFill: false), true)
        XCTAssertNil(PlayerGestureMath.pinchTargetAspectFill(scale: 1.25, currentFill: true))
        XCTAssertEqual(PlayerGestureMath.pinchTargetAspectFill(scale: 0.78, currentFill: true), false)
        XCTAssertNil(PlayerGestureMath.pinchTargetAspectFill(scale: 0.78, currentFill: false))
        XCTAssertNil(PlayerGestureMath.pinchTargetAspectFill(scale: 1.02, currentFill: false))
    }
    @MainActor
    func testEndToEndSimulatorRemoteVariantSwitchPlayback() async throws {
        let sampleURL = try await TestVideoGenerator.generateSampleMP4(
            durationSeconds: 1.5,
            width: 320,
            height: 180,
            fps: 24
        )
        let mp4Data = try Data(contentsOf: sampleURL)

        final class MockMP4RangeServer: @unchecked Sendable {
            private let lock = NSLock()
            private let readySem = DispatchSemaphore(value: 0)
            private var port: UInt16 = 0
            let bodyData: Data

            init(bodyData: Data) {
                self.bodyData = bodyData
            }

            func markReady(port: UInt16) {
                lock.lock()
                self.port = port
                lock.unlock()
                readySem.signal()
            }

            func waitForPort() -> UInt16 {
                _ = readySem.wait(timeout: .now() + 2.0)
                lock.lock()
                let p = port
                lock.unlock()
                return p
            }
        }

        let mockServer = MockMP4RangeServer(bodyData: mp4Data)
        let stubQueue = DispatchQueue(label: "com.glassmpv.test.e2e_variant_switch")
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: .any)
        let listener = try NWListener(using: params)
        listener.stateUpdateHandler = { state in
            if case .ready = state {
                mockServer.markReady(port: listener.port?.rawValue ?? 0)
            }
        }
        listener.newConnectionHandler = { conn in
            conn.start(queue: stubQueue)
            conn.receive(minimumIncompleteLength: 1, maximumLength: 16384) { data, _, _, _ in
                let reqStr = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
                let parsed = LocalHTTPStreamProxy.parseHTTPRequestHead(reqStr)
                let totalLen = Int64(mockServer.bodyData.count)
                let range = parsed?.rangeHeader.flatMap {
                    LocalHTTPStreamProxy.parseByteRangeHeader($0, totalLength: totalLen)
                } ?? (start: Int64(0), end: totalLen - 1)
                let slice = mockServer.bodyData.subdata(in: Int(range.start)..<Int(range.end + 1))
                let head = "HTTP/1.1 206 Partial Content\r\nContent-Type: video/mp4\r\nContent-Length: \(slice.count)\r\nContent-Range: bytes \(range.start)-\(range.end)/\(totalLen)\r\nAccept-Ranges: bytes\r\nConnection: close\r\n\r\n"
                var pkt = Data(head.utf8)
                pkt.append(slice)
                conn.send(content: pkt, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in })
            }
        }
        listener.start(queue: stubQueue)
        defer {
            listener.cancel()
            LocalHTTPStreamProxy.shared.resetRoutes()
        }

        let port = mockServer.waitForPort()
        XCTAssertGreaterThan(port, 0)

        let controller = OpticalFlowPlayerController()
        let displayContainer = SampleBufferDisplayContainerView(frame: CGRect(x: 0, y: 0, width: 320, height: 180))
        controller.attach(to: displayContainer)
        defer {
            controller.stop()
            _ = displayContainer
        }

        func waitFrames(timeout: TimeInterval) async throws {
            let deadline = Date().addingTimeInterval(timeout)
            while Date() < deadline {
                if controller.errorMessage != nil || controller.presentedFrameCount > 0 {
                    break
                }
                try await Task.sleep(nanoseconds: 50_000_000)
            }
        }

        let variantAURL = try XCTUnwrap(URL(string: "http://127.0.0.1:\(port)/original_4k.mp4"))
        controller.load(
            url: variantAURL,
            spatial2x: false,
            targetFPS: .fps60,
            startAt: 0,
            autoPlay: true,
            enableInterpolation: false,
            httpHeaders: ["Referer": "https://pan.quark.cn/"],
            displayTitle: "SwitchTest",
            streamLabel: "原画直链",
            isHLS: false
        )
        try await waitFrames(timeout: 15.0)
        if controller.presentedFrameCount == 0 {
            controller.clearError()
            controller.load(
                url: variantAURL,
                spatial2x: false,
                targetFPS: .fps60,
                startAt: 0,
                autoPlay: true,
                enableInterpolation: false,
                httpHeaders: ["Referer": "https://pan.quark.cn/"],
                displayTitle: "SwitchTest",
                streamLabel: "原画直链",
                isHLS: false
            )
            try await waitFrames(timeout: 15.0)
        }
        XCTAssertNil(controller.errorMessage)
        XCTAssertGreaterThan(controller.presentedFrameCount, 0)

        let variantBURL = try XCTUnwrap(URL(string: "http://127.0.0.1:\(port)/transcode_1080p"))
        controller.load(
            url: variantBURL,
            spatial2x: false,
            targetFPS: .fps60,
            startAt: 0.2,
            autoPlay: true,
            enableInterpolation: false,
            httpHeaders: ["Referer": "https://pan.quark.cn/"],
            displayTitle: "SwitchTest",
            streamLabel: "夸克 1080P+",
            isHLS: true
        )
        try await waitFrames(timeout: 15.0)
        XCTAssertNil(controller.errorMessage)
        XCTAssertGreaterThan(controller.presentedFrameCount, 0)
    }
    @MainActor
    func testPlayerOverlayNonOverlapAndTimelineRetention() throws {
        XCTAssertFalse(
            PlayerOverlayLayoutPolicy.shouldShowCenterTransportControls(
                showFPSPicker: false,
                showQualityPicker: false,
                isLoadingPipeline: true,
                presentedFrameCount: 0,
                hasError: false
            )
        )
        XCTAssertFalse(
            PlayerOverlayLayoutPolicy.shouldShowCenterTransportControls(
                showFPSPicker: false,
                showQualityPicker: false,
                isLoadingPipeline: false,
                presentedFrameCount: 10,
                hasError: true
            )
        )
        XCTAssertTrue(
            PlayerOverlayLayoutPolicy.shouldShowCenterTransportControls(
                showFPSPicker: false,
                showQualityPicker: false,
                isLoadingPipeline: false,
                presentedFrameCount: 10,
                hasError: false
            )
        )

        XCTAssertEqual(
            PlayerOverlayLayoutPolicy.activeCenterLoadingMessage(
                isImportingFile: true,
                isResolvingHistoryResume: true,
                hasActiveURL: true,
                hasError: false,
                isLoadingPipeline: true,
                presentedFrameCount: 0,
                pipelineStatusText: "加载中"
            ),
            "正在解析续播直链..."
        )
        XCTAssertNil(
            PlayerOverlayLayoutPolicy.activeCenterLoadingMessage(
                isImportingFile: false,
                isResolvingHistoryResume: false,
                hasActiveURL: true,
                hasError: false,
                isLoadingPipeline: false,
                presentedFrameCount: 12,
                pipelineStatusText: ""
            )
        )

        XCTAssertGreaterThan(
            PlayerOverlayLayoutPolicy.topBannerPaddingTop(showHUD: true, showStatsHUD: true),
            PlayerOverlayLayoutPolicy.topBannerPaddingTop(showHUD: true, showStatsHUD: false)
        )
        XCTAssertEqual(PlayerOverlayLayoutPolicy.bottomRightCardBottomPadding(showHUD: false, hasBottomDrawer: false), 26)
        XCTAssertEqual(PlayerOverlayLayoutPolicy.bottomRightCardBottomPadding(showHUD: true, hasBottomDrawer: false), 134)
        XCTAssertEqual(PlayerOverlayLayoutPolicy.bottomRightCardBottomPadding(showHUD: true, hasBottomDrawer: true), 218)
        XCTAssertEqual(PlayerGestureMath.skipFeedbackSymbolName(seconds: 15, isRight: true), "goforward.15")
        XCTAssertEqual(PlayerGestureMath.skipFeedbackSymbolName(seconds: -30, isRight: false), "gobackward.30")
        XCTAssertEqual(PlayerGestureMath.skipFeedbackSymbolName(seconds: 20, isRight: true), "goforward")
        XCTAssertEqual(PlayerOverlayLayoutPolicy.compactStreamVariantLabel(from: "原画直链"), "原画")
        XCTAssertEqual(PlayerOverlayLayoutPolicy.compactStreamVariantLabel(from: "夸克 · 夸克 1080P+"), "1080P+")
    }
    func testOptimizedVideoInfoHUDFormattingAndStallDecay() {
        XCTAssertEqual(
            PlaybackHUDMetrics.resolveEngineBadge(isInterpolationEnabled: true, backendLabel: "原生4K GPU光流 (矢量256×144)"),
            "GPU"
        )
        XCTAssertEqual(
            PlaybackHUDMetrics.resolveEngineBadge(isInterpolationEnabled: true, backendLabel: "LowLatency 1080p→MetalFX 1440p"),
            "ANE"
        )
        XCTAssertEqual(
            PlaybackHUDMetrics.resolveEngineBadge(isInterpolationEnabled: false, backendLabel: "--"),
            "PASS"
        )

        XCTAssertEqual(
            PlaybackHUDMetrics.resolveResolutionModeBadge(isInterpolationEnabled: true, backendLabel: "原生4K GPU光流 (矢量256×144)"),
            "原画直采"
        )
        XCTAssertEqual(
            PlaybackHUDMetrics.resolveResolutionModeBadge(isInterpolationEnabled: true, backendLabel: "LowLatency 1080p+MetalFX 1440p"),
            "降采样→MetalFX"
        )
        XCTAssertEqual(
            PlaybackHUDMetrics.resolveResolutionModeBadge(isInterpolationEnabled: false, backendLabel: "--"),
            "原画直通"
        )

        let liveMetrics = PlaybackHUDMetrics(
            engineBadge: "GPU",
            interpolationBadge: "光流120fps",
            codec: "hevc",
            width: 3840,
            height: 2160,
            sourceFPS: 25.0,
            outputFPS: 120.0,
            bitDepth: "8-bit",
            hdrTag: "SDR",
            isHDRActive: false,
            decoderBadge: "原生4K GPU光流 (矢量256×144)",
            droppedFrames: 0,
            thermalLevel: .nominal,
            resolutionModeBadge: "原画直采",
            flowAvgMs: 4.2,
            renderAvgMs: 1.9,
            queueDepth: 8,
            memoryMB: 412.0,
            isStalled: false
        )
        XCTAssertEqual(liveMetrics.performanceSummary, "光流 4.2ms · 渲染 1.9ms · 队列 8 · 412MB")
        XCTAssertEqual(liveMetrics.fpsSummary, "25.0 → 120.0 fps")

        var stalledMetrics = liveMetrics
        stalledMetrics.isStalled = true
        XCTAssertEqual(stalledMetrics.fpsSummary, "25.0 → 缓冲中")

        XCTAssertFalse(
            OpticalFlowPlayerController.shouldDecayStaleOutputFPS(
                isRemoteStream: true,
                isPaused: false,
                lastPresentedHostTime: 100.0,
                now: 100.5
            )
        )
        XCTAssertTrue(
            OpticalFlowPlayerController.shouldDecayStaleOutputFPS(
                isRemoteStream: true,
                isPaused: false,
                lastPresentedHostTime: 100.0,
                now: 101.5
            )
        )
        XCTAssertFalse(
            OpticalFlowPlayerController.shouldDecayStaleOutputFPS(
                isRemoteStream: true,
                isPaused: true,
                lastPresentedHostTime: 100.0,
                now: 105.0
            )
        )
    }

    func testRealDeviceDiagnosticSuiteAllSixChecksPass() async {
        let report = await RealDeviceDiagnosticSuite.runAllChecks()
        XCTAssertEqual(report.items.count, 9)
        if MTLCreateSystemDefaultDevice() != nil {
            XCTAssertTrue(report.allPassed, "9项真机硬件/着色器自测应全部 PASS:\n\(report.formattedText)")
        }
        XCTAssertTrue(report.formattedText.contains("9 项闭环自测"))
        XCTAssertTrue(report.items.contains { $0.id == "ane-neural-sr-bench" })
        XCTAssertTrue(report.items.contains { $0.id == "hdr-rcas-60fps-fullres" })
    }

    @MainActor
    func testDiagnosticSelfCheckPreservesLastSessionAndFullAnomalyTelemetry() {
        let coordinator = PlayerCoordinator()
        coordinator.lastSessionSummary = SessionDiagnosticSummary(
            capturedAt: Date(),
            engineName: "ANE 光流核",
            playbackState: "播放中",
            resolution: "3840×2160",
            fpsSummary: "24.0 → 48.0 fps",
            decoderSummary: "avc1 / 原生4K GPU光流",
            is4KGated: true,
            telemetrySummary: ["ANE Counters: interpolated=741 | presented=1378"],
            mediaFilename: "Iron.Man.mkv"
        )
        coordinator.runRealDeviceSelfCheck()
        XCTAssertTrue(coordinator.selfCheckReport.contains("[上次会话缓存] Iron.Man.mkv"))
        XCTAssertTrue(coordinator.selfCheckReport.contains("4. 着色器与渲染管线:"))
        XCTAssertTrue(coordinator.selfCheckReport.contains("5. 本地代理遥测:"))

        let report = DiagnosticLogExporter.buildReport(
            version: "v0.1.0-beta.21",
            engineName: "ANE 光流核",
            playbackState: "已暂停",
            resolution: "3840×2160",
            fpsSummary: "24.0 → 48.0 fps",
            decoderSummary: "avc1",
            is4KGated: true,
            selfCheck: coordinator.selfCheckReport,
            hardwareSelfTest: "6/6 PASS",
            proxyTelemetry: "port=12345 | cache(hit=3,miss=1)",
            opticalLogs: []
        )
        XCTAssertTrue(report.contains("--- Hardware Self-Test Suite ---"))
        XCTAssertTrue(report.contains("--- Proxy & Pipeline Diagnostics ---"))
        XCTAssertTrue(report.contains("6/6 PASS"))
        XCTAssertFalse(coordinator.selfCheckReport.contains("ANE预热中"))
        XCTAssertTrue(coordinator.selfCheckReport.contains("已停播(上次会话: 3840×2160"))
    }

    @MainActor
    func testPlayerBufferingSpeedBannerAndCinemaUIHelpers() {
        XCTAssertEqual(
            PlayerOverlayLayoutPolicy.loadingMessageWithSpeed(
                baseMessage: "正在准备原画直链...",
                networkBytesPerSecond: 6.4 * 1024 * 1024
            ),
            "正在准备原画直链... · 6.4 MB/s"
        )
        XCTAssertEqual(
            PlayerOverlayLayoutPolicy.loadingMessageWithSpeed(
                baseMessage: "正在准备原画直链 · 2.1 MB/s",
                networkBytesPerSecond: 6.4 * 1024 * 1024
            ),
            "正在准备原画直链 · 2.1 MB/s"
        )
        XCTAssertNil(
            PlayerOverlayLayoutPolicy.activeBufferingBannerText(
                isRemoteBuffering: false,
                isLoadingPipeline: false,
                hasError: false,
                networkBytesPerSecond: 4.0 * 1024 * 1024
            )
        )
        XCTAssertNil(
            PlayerOverlayLayoutPolicy.activeBufferingBannerText(
                isRemoteBuffering: true,
                isLoadingPipeline: true,
                hasError: false,
                networkBytesPerSecond: 4.0 * 1024 * 1024
            )
        )
        XCTAssertEqual(
            PlayerOverlayLayoutPolicy.activeBufferingBannerText(
                isRemoteBuffering: true,
                isLoadingPipeline: false,
                hasError: false,
                networkBytesPerSecond: 4.8 * 1024 * 1024
            ),
            "正在缓冲 · 4.8 MB/s"
        )
        XCTAssertEqual(
            PlayerOverlayLayoutPolicy.activeBufferingBannerText(
                isRemoteBuffering: true,
                isLoadingPipeline: false,
                hasError: false,
                networkBytesPerSecond: 120
            ),
            "正在缓冲..."
        )

        var hud = PlaybackHUDMetrics(
            engineBadge: "ANE",
            interpolationBadge: "光流96",
            codec: "hevc",
            width: 3840,
            height: 2160,
            sourceFPS: 24.0,
            outputFPS: 95.8,
            bitDepth: "10-bit",
            hdrTag: "HDR10✓",
            isHDRActive: true,
            decoderBadge: "ANE",
            droppedFrames: 0,
            thermalLevel: .nominal,
            resolutionModeBadge: "降采样→MetalFX",
            flowAvgMs: 5.5,
            renderAvgMs: 3.8,
            queueDepth: 16,
            memoryMB: 210,
            isStalled: false,
            networkBytesPerSecond: 5.2 * 1024 * 1024
        )
        XCTAssertTrue(hud.performanceSummary.contains("↓ 5.2 MB/s"))
        hud.networkBytesPerSecond = 0
        XCTAssertFalse(hud.performanceSummary.contains("↓"))
    }

    @MainActor
    func testUnplayableVariantOrderingAndBadgeFormatting() {
        XCTAssertEqual(PlayerCoordinator.shortUnplayableVariantBadge(from: "原画直链实测为 MKV/WebM 容器，iOS 原生解码不支持"), "MKV 不支持")
        XCTAssertEqual(PlayerCoordinator.shortUnplayableVariantBadge(from: "AVI/RIFF 非原生封装"), "AVI 不支持")
        XCTAssertEqual(PlayerCoordinator.shortUnplayableVariantBadge(from: "HTML/JSON 错误响应"), "链接失效")

        let coordinator = PlayerCoordinator()
        let vOrig = StreamVariantOption(id: "quark-original", label: "原画直链", url: URL(string: "https://a.test/orig.mkv")!, headers: [:], isHLS: false)
        let v4k = StreamVariantOption(id: "quark-4k", label: "夸克 4K", url: URL(string: "https://a.test/4k.mp4")!, headers: [:], isHLS: false)
        let v2k = StreamVariantOption(id: "quark-2k", label: "夸克 2K", url: URL(string: "https://a.test/2k.mp4")!, headers: [:], isHLS: false)
        let v1080 = StreamVariantOption(id: "quark-super", label: "夸克 1080P+", url: URL(string: "https://a.test/1080p.mp4")!, headers: [:], isHLS: false)
        let v720 = StreamVariantOption(id: "quark-normal", label: "夸克 720P", url: URL(string: "https://a.test/720p.mp4")!, headers: [:], isHLS: false)

        coordinator.currentStreamVariants = [vOrig, v4k, v2k, v1080, v720]
        coordinator.unplayableVariantReasons = ["quark-original": "MKV 不支持"]

        let ordered = coordinator.orderedStreamVariantsForPicker
        XCTAssertEqual(ordered.map(\.id), ["quark-4k", "quark-2k", "quark-super", "quark-normal", "quark-original"])

        coordinator.activeMediaRequest = PlaybackMediaRequest(
            url: v4k.url,
            headers: [:],
            displayTitle: "Test",
            sourceLabel: "夸克 4K",
            isHLS: false,
            alternatives: coordinator.currentStreamVariants,
            accountID: nil,
            cloudItem: nil,
            subtitleCandidates: [],
            playlist: [],
            playlistIndex: nil,
            directorySubtitles: [],
            folderKey: nil,
            cloudParentFolderKey: nil
        )
        coordinator.currentURL = v4k.url
        XCTAssertTrue(coordinator.isCurrentStreamVariant(v4k))
        XCTAssertFalse(coordinator.isCurrentStreamVariant(vOrig))

        // 自动回退切中 quark-original 时不得清除已尝试标识；切换到 4K 后由用户主动点选原画才会清理
        coordinator.switchStreamVariant(vOrig, isAutoFallback: true)
        XCTAssertEqual(coordinator.unplayableVariantReasons["quark-original"], "MKV 不支持")
        coordinator.switchStreamVariant(v4k, isAutoFallback: false)
        XCTAssertEqual(coordinator.unplayableVariantReasons["quark-original"], "MKV 不支持")
        coordinator.switchStreamVariant(vOrig, isAutoFallback: false)
        XCTAssertNil(coordinator.unplayableVariantReasons["quark-original"])
        coordinator.opticalFlowController.stop()
    }

    func testPlayerDrawerToggleTransitions() {
        XCTAssertEqual(PlayerDrawer.toggled(current: nil, target: .frameRate), .frameRate)
        XCTAssertNil(PlayerDrawer.toggled(current: .frameRate, target: .frameRate))
        XCTAssertEqual(PlayerDrawer.toggled(current: .frameRate, target: .quality), .quality)
        XCTAssertTrue(PlayerGestureMath.isInVerticalEdgeDeadZone(y: 12, height: 800, topInset: 47, bottomInset: 34))
        XCTAssertTrue(PlayerGestureMath.isInVerticalEdgeDeadZone(y: 780, height: 800, topInset: 47, bottomInset: 34))
        XCTAssertFalse(PlayerGestureMath.isInVerticalEdgeDeadZone(y: 400, height: 800, topInset: 47, bottomInset: 34))
        XCTAssertGreaterThanOrEqual(PlayerOverlayLayoutPolicy.topBannerPaddingTop(showHUD: true, showStatsHUD: true), 160)
        XCTAssertGreaterThanOrEqual(PlayerOverlayLayoutPolicy.topBannerPaddingTop(showHUD: false, showStatsHUD: true), 120)
    }
}
