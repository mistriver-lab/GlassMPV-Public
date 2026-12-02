import CoreVideo
import Foundation
import os
import XCTest
@testable import GlassMPV

final class FFmpegBackendIntegrationTests: XCTestCase {
    func testFFmpegKitModuleAvailableAndVersionsReported() {
        XCTAssertTrue(PlaybackBackendRouter.isFFmpegKitAvailable, "FFmpegKit 9.0.2 SPM 模块应已在构建中可用")
        let versions = FFmpegDemuxDecodeSession.runtimeLibraryVersions()
        XCTAssertTrue(versions.contains("avformat="), "runtimeLibraryVersions 应包含 avformat: \(versions)")
        XCTAssertTrue(versions.contains("avcodec="), "runtimeLibraryVersions 应包含 avcodec: \(versions)")
        XCTAssertTrue(versions.contains("avutil="), "runtimeLibraryVersions 应包含 avutil: \(versions)")
    }

    func testFFmpegSessionDemuxAndDecodeSampleVideo() async throws {
        let sampleURL = try await TestVideoGenerator.generateSampleMP4(
            durationSeconds: 1.5,
            width: 320,
            height: 180,
            fps: 24
        )
        defer { try? FileManager.default.removeItem(at: sampleURL) }

        let readyExp = expectation(description: "FFmpegDemuxDecodeSession onReady")
        let frameExp = expectation(description: "FFmpegDemuxDecodeSession decoded first frame")

        final class CaptureBox: @unchecked Sendable {
            let lock = OSAllocatedUnfairLock()
            var metadata: FFmpegMediaMetadata?
            var didFulfillReady = false
            var didFulfillFrame = false
            var decodedWidth = 0
            var decodedHeight = 0
            var errorMessage: String?
        }

        let box = CaptureBox()
        let session = FFmpegDemuxDecodeSession(
            url: sampleURL,
            headers: [:],
            startAt: 0,
            autoPlay: true,
            speed: 1.0
        )

        session.onReady = { meta in
            let shouldFulfill = box.lock.withLock { () -> Bool in
                box.metadata = meta
                guard !box.didFulfillReady else { return false }
                box.didFulfillReady = true
                return true
            }
            if shouldFulfill {
                readyExp.fulfill()
            }
        }

        session.onVideoFrame = { _, pbBox in
            let w = CVPixelBufferGetWidth(pbBox.buffer)
            let h = CVPixelBufferGetHeight(pbBox.buffer)
            let shouldFulfill = box.lock.withLock { () -> Bool in
                guard !box.didFulfillFrame else { return false }
                box.didFulfillFrame = true
                box.decodedWidth = w
                box.decodedHeight = h
                return true
            }
            if shouldFulfill {
                frameExp.fulfill()
            }
        }

        session.onError = { err in
            box.lock.withLock { box.errorMessage = err }
        }

        session.start()
        await fulfillment(of: [readyExp, frameExp], timeout: 10.0)
        session.stop()

        let snapshot = box.lock.withLock {
            (box.metadata, box.decodedWidth, box.decodedHeight, box.errorMessage)
        }
        XCTAssertNil(snapshot.3, "FFmpeg 测试流打开不应报错: \(snapshot.3 ?? "")")
        let meta = try XCTUnwrap(snapshot.0, "应返回 FFmpegMediaMetadata")
        XCTAssertEqual(meta.width, 320)
        XCTAssertEqual(meta.height, 180)
        XCTAssertGreaterThan(meta.fps, 1.0)
        XCTAssertEqual(snapshot.1, 320)
        XCTAssertEqual(snapshot.2, 180)
    }
}
