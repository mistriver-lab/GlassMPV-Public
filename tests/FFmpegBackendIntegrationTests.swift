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

    func testFFmpegAudioPCMCoalescerAndBackpressurePolicy() throws {
        var coalescer = FFmpegAudioPCMCoalescer()
        let left40 = [Float](repeating: 0.25, count: 40)
        let right40 = [Float](repeating: -0.25, count: 40)
        let basePTS = 10.0

        for idx in 0..<47 {
            let pts = basePTS + Double(idx) * (40.0 / 48_000.0)
            let out = coalescer.append(left: left40, right: right40, pts: pts)
            XCTAssertTrue(out.isEmpty, "第 \(idx) 帧 TrueHD 40 采样尚不足 1920，应继续聚合")
        }
        let pts47 = basePTS + 47.0 * (40.0 / 48_000.0)
        let emitted = coalescer.append(left: left40, right: right40, pts: pts47)
        XCTAssertEqual(emitted.count, 1)
        let chunk = try XCTUnwrap(emitted.first)
        XCTAssertEqual(chunk.frameCount, 1_920)
        XCTAssertEqual(chunk.startPTS, basePTS, accuracy: 0.0001)
        XCTAssertEqual(chunk.endPTS, basePTS + 0.040, accuracy: 0.0001)

        _ = coalescer.append(left: left40, right: right40, pts: 12.0)
        let flushed = try XCTUnwrap(coalescer.flush())
        XCTAssertEqual(flushed.frameCount, 40)
        XCTAssertEqual(flushed.startPTS, 12.0, accuracy: 0.0001)

        coalescer.reset()
        XCTAssertNil(coalescer.flush())

        // 背压策略：音频库存低于 300ms 时绝不因视频超前而睡眠饿死音频
        XCTAssertFalse(
            FFmpegBackpressurePolicy.shouldThrottleVideoDecode(
                videoPTS: 11.0,
                clockPTS: 10.0,
                hasActiveAudio: true,
                queuedAudioSamples: 4_800
            )
        )
        XCTAssertTrue(
            FFmpegBackpressurePolicy.shouldThrottleVideoDecode(
                videoPTS: 11.0,
                clockPTS: 10.0,
                hasActiveAudio: true,
                queuedAudioSamples: 20_000
            )
        )
        // 视频未超前 200ms 时，即使音频超过 800ms 也不堵塞视频读包；仅超 1.5s 硬上限才拦截
        XCTAssertFalse(
            FFmpegBackpressurePolicy.shouldThrottleAudioDecode(
                queuedAudioSamples: 40_000,
                lastVideoPTS: 10.05,
                clockPTS: 10.0
            )
        )
        XCTAssertTrue(
            FFmpegBackpressurePolicy.shouldThrottleAudioDecode(
                queuedAudioSamples: 72_000,
                lastVideoPTS: 10.05,
                clockPTS: 10.0
            )
        )
    }

    func testBoundedPacketRingBufferAndClockAudioStarvationGuard() throws {
        var ring = BoundedPacketRingBuffer<Int>(maxCount: 3, maxBytes: 1024)
        XCTAssertTrue(ring.isEmpty)
        XCTAssertTrue(ring.push(10, bytes: 400))
        XCTAssertTrue(ring.push(20, bytes: 400))
        XCTAssertEqual(ring.count, 2)
        XCTAssertEqual(ring.totalBytes, 800)

        // 超过 maxBytes (1024) 时拒绝入队且不覆盖前排数据
        XCTAssertFalse(ring.push(30, bytes: 300))
        XCTAssertTrue(ring.push(30, bytes: 200))
        XCTAssertTrue(ring.isFull)
        XCTAssertFalse(ring.push(40, bytes: 10))

        XCTAssertEqual(ring.pop()?.item, 10)
        XCTAssertEqual(ring.pop()?.item, 20)
        XCTAssertEqual(ring.totalBytes, 200)
        XCTAssertEqual(ring.drainAll(), [30])
        XCTAssertTrue(ring.isEmpty)
        XCTAssertEqual(ring.totalBytes, 0)

        let clock = FFmpegClockStateBox()
        clock.reset(pts: 50.0, isPaused: false, rate: 1.0, duration: 200.0)
        clock.setAudioStarved(true, atPTS: 50.12)
        let starved1 = clock.currentClockSeconds()
        Thread.sleep(forTimeInterval: 0.030)
        let starved2 = clock.currentClockSeconds()
        XCTAssertEqual(starved1, 50.12, accuracy: 0.001)
        XCTAssertEqual(starved2, 50.12, accuracy: 0.001, "音频断流饥饿期间时钟必须冻结，绝不能超前狂飙丢帧")

        clock.setAudioStarved(false)
        Thread.sleep(forTimeInterval: 0.030)
        XCTAssertGreaterThan(clock.currentClockSeconds(), 50.135)
    }
}
