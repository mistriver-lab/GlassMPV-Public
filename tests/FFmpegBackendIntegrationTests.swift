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

        session.onVideoFrame = { _, pbBox, _ in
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

    func testPacketRingHeadroomAndBufferedProgressCalculator() throws {
        var ring = BoundedPacketRingBuffer<Int>(maxCount: 4, maxBytes: 1024)
        XCTAssertTrue(ring.hasHeadroom(reserveCount: 2, reserveBytes: 512))
        XCTAssertTrue(ring.push(1, bytes: 400))
        XCTAssertTrue(ring.push(2, bytes: 400))
        XCTAssertFalse(ring.hasHeadroom(reserveCount: 2, reserveBytes: 300), "剩余字节不足 300 时不应判定还有 headroom")
        XCTAssertTrue(ring.hasHeadroom(reserveCount: 2, reserveBytes: 200))
        XCTAssertTrue(ring.push(3, bytes: 100))
        XCTAssertFalse(ring.hasHeadroom(reserveCount: 2, reserveBytes: 50), "count=3 + reserve=2 > maxCount=4 应返回 false")

        // 有音轨时取 min(video, audio)，且不低于当前播放时钟、不超过总时长
        XCTAssertEqual(
            FFmpegBufferedProgressCalculator.resolvedBufferedEndSeconds(
                clockSeconds: 120.0,
                videoEndPTS: 145.5,
                audioEndPTS: 142.0,
                hasActiveAudio: true,
                didReachEOF: false,
                duration: 600.0
            ),
            142.0,
            accuracy: 0.001
        )
        // 无音轨取视频末端 PTS
        XCTAssertEqual(
            FFmpegBufferedProgressCalculator.resolvedBufferedEndSeconds(
                clockSeconds: 120.0,
                videoEndPTS: 145.5,
                audioEndPTS: nil,
                hasActiveAudio: false,
                didReachEOF: false,
                duration: 600.0
            ),
            145.5,
            accuracy: 0.001
        )
        // EOF 时直接对齐总时长
        XCTAssertEqual(
            FFmpegBufferedProgressCalculator.resolvedBufferedEndSeconds(
                clockSeconds: 590.0,
                videoEndPTS: 595.0,
                audioEndPTS: 594.0,
                hasActiveAudio: true,
                didReachEOF: true,
                duration: 600.0
            ),
            600.0,
            accuracy: 0.001
        )
        // 滞后或未有包时不低于 clockSeconds
        XCTAssertEqual(
            FFmpegBufferedProgressCalculator.resolvedBufferedEndSeconds(
                clockSeconds: 80.0,
                videoEndPTS: nil,
                audioEndPTS: nil,
                hasActiveAudio: true,
                didReachEOF: false,
                duration: 600.0
            ),
            80.0,
            accuracy: 0.001
        )
    }

    func testFFmpegANEBackpressureAndHeadPreservationGuard() {
        // 1. Passthrough 模式仅受 passthroughCap 约束
        XCTAssertTrue(
            RemoteOpticalFlowBudgetPlanner.shouldAcceptFFmpegDecodedVideoFrame(
                isInterpolationActive: false,
                workerPendingInputs: 4,
                queuedFrames: 7,
                queueCap: 13,
                batchSize: 2,
                passthroughCap: 8
            )
        )
        XCTAssertFalse(
            RemoteOpticalFlowBudgetPlanner.shouldAcceptFFmpegDecodedVideoFrame(
                isInterpolationActive: false,
                workerPendingInputs: 0,
                queuedFrames: 8,
                queueCap: 13,
                batchSize: 2,
                passthroughCap: 8
            )
        )

        // 2. ANE 插帧模式下 workerPendingInputs >= 2 立即拦截，防止 drop(in)
        XCTAssertFalse(
            RemoteOpticalFlowBudgetPlanner.shouldAcceptFFmpegDecodedVideoFrame(
                isInterpolationActive: true,
                workerPendingInputs: 2,
                queuedFrames: 0,
                queueCap: 13,
                batchSize: 2,
                passthroughCap: 8
            )
        )
        // 2×(batch=2, cap=13 -> highWater=8) 与 120fps(batch=5, cap=28 -> highWater=17) 水位门控
        XCTAssertTrue(
            RemoteOpticalFlowBudgetPlanner.shouldAcceptFFmpegDecodedVideoFrame(
                isInterpolationActive: true,
                workerPendingInputs: 1,
                queuedFrames: 7,
                queueCap: 13,
                batchSize: 2,
                passthroughCap: 8
            )
        )
        XCTAssertFalse(
            RemoteOpticalFlowBudgetPlanner.shouldAcceptFFmpegDecodedVideoFrame(
                isInterpolationActive: true,
                workerPendingInputs: 0,
                queuedFrames: 8,
                queueCap: 13,
                batchSize: 2,
                passthroughCap: 8
            )
        )
        XCTAssertTrue(
            RemoteOpticalFlowBudgetPlanner.shouldAcceptFFmpegDecodedVideoFrame(
                isInterpolationActive: true,
                workerPendingInputs: 0,
                queuedFrames: 16,
                queueCap: 28,
                batchSize: 5,
                passthroughCap: 8
            )
        )
        XCTAssertFalse(
            RemoteOpticalFlowBudgetPlanner.shouldAcceptFFmpegDecodedVideoFrame(
                isInterpolationActive: true,
                workerPendingInputs: 0,
                queuedFrames: 17,
                queueCap: 28,
                batchSize: 5,
                passthroughCap: 8
            )
        )

        // 3. enqueueWithHeadPreservation：未过期队头绝不被挤掉，突发先入 hardBurstCap，触顶则尾丢新帧
        var queue: [(pts: Double, buffer: Int)] = [
            (pts: 10.02, buffer: 1),
            (pts: 10.04, buffer: 2),
            (pts: 10.06, buffer: 3),
            (pts: 10.08, buffer: 4)
        ]
        let r1 = OpticalFlowFramePacer.enqueueWithHeadPreservation(
            [(pts: 10.10, buffer: 5), (pts: 10.12, buffer: 6), (pts: 10.14, buffer: 7)],
            into: &queue,
            softCap: 4,
            hardBurstCap: 6,
            pacerNow: 10.00
        )
        XCTAssertEqual(queue.first?.pts, 10.02, "未过期队头必须保留，防止队头驱逐活锁")
        XCTAssertEqual(queue.count, 6)
        XCTAssertEqual(r1.overflowDropped, 1, "触达 hardBurstCap 后应丢弃末尾超额帧而非覆盖队头")
        XCTAssertEqual(r1.maxEnqueuedPTS ?? -1, 10.12, accuracy: 1e-6)

        // 4. 当队头明显落后 pacerNow - 0.020 时，允许淘汰陈旧队头并压入新帧
        let r2 = OpticalFlowFramePacer.enqueueWithHeadPreservation(
            [(pts: 10.20, buffer: 8)],
            into: &queue,
            softCap: 4,
            hardBurstCap: 6,
            pacerNow: 10.05
        )
        XCTAssertEqual(r2.overflowDropped, 1)
        XCTAssertEqual(queue.first?.pts ?? -1, 10.04, accuracy: 1e-6)
        XCTAssertEqual(queue.last?.pts ?? -1, 10.20, accuracy: 1e-6)
    }

    func testPacketQueueBudgetAndRebufferHysteresisGate() {
        let highMemBudget = FFmpegPacketQueueBudget.recommended(physicalMemoryBytes: 7_500_000_000)
        XCTAssertEqual(highMemBudget.videoMaxBytes, 48 * 1024 * 1024)
        XCTAssertEqual(highMemBudget.audioMaxBytes, 12 * 1024 * 1024)
        XCTAssertEqual(highMemBudget.videoMaxCount, 1_800)
        XCTAssertEqual(highMemBudget.audioMaxCount, 6_000)

        let lowMemBudget = FFmpegPacketQueueBudget.recommended(physicalMemoryBytes: 4_000_000_000)
        XCTAssertEqual(lowMemBudget.videoMaxBytes, 32 * 1024 * 1024)
        XCTAssertEqual(lowMemBudget.audioMaxBytes, 8 * 1024 * 1024)
        XCTAssertEqual(lowMemBudget.audioMaxCount, 3_600)

        XCTAssertEqual(FFmpegPacketQueueBudget.pauseCacheMemoryCeilingMB(physicalMemoryBytes: 7_500_000_000), 1150.0)
        XCTAssertEqual(FFmpegPacketQueueBudget.pauseCacheMemoryCeilingMB(physicalMemoryBytes: 4_000_000_000), 680.0)
        XCTAssertFalse(
            FFmpegPacketQueueBudget.shouldPauseBackgroundCaching(
                currentMemoryMB: 460.0,
                ceilingMB: 520.0,
                queuedVideoPackets: 100,
                memoryWarningActive: false
            )
        )
        XCTAssertTrue(
            FFmpegPacketQueueBudget.shouldPauseBackgroundCaching(
                currentMemoryMB: 530.0,
                ceilingMB: 520.0,
                queuedVideoPackets: 100,
                memoryWarningActive: false
            )
        )
        XCTAssertTrue(
            FFmpegPacketQueueBudget.shouldPauseBackgroundCaching(
                currentMemoryMB: 300.0,
                ceilingMB: 520.0,
                queuedVideoPackets: 0,
                memoryWarningActive: true
            )
        )

        // 1. 音频或视频任一未达到恢复阈值时保持缓冲等待
        XCTAssertFalse(
            FFmpegRebufferGate.shouldResumeFromStarvation(
                queuedAudioSamples: 12_000,
                queuedVideoPackets: 30,
                hasActiveAudio: true,
                isVideoEOF: false,
                isAudioEOF: false
            )
        )
        XCTAssertFalse(
            FFmpegRebufferGate.shouldResumeFromStarvation(
                queuedAudioSamples: 24_000,
                queuedVideoPackets: 10,
                hasActiveAudio: true,
                isVideoEOF: false,
                isAudioEOF: false
            )
        )
        // 2. 双轨达标立即恢复
        XCTAssertTrue(
            FFmpegRebufferGate.shouldResumeFromStarvation(
                queuedAudioSamples: 24_000,
                queuedVideoPackets: 18,
                hasActiveAudio: true,
                isVideoEOF: false,
                isAudioEOF: false
            )
        )
        // 3. 无音轨片源仅校验视频包阈值
        XCTAssertTrue(
            FFmpegRebufferGate.shouldResumeFromStarvation(
                queuedAudioSamples: 0,
                queuedVideoPackets: 18,
                hasActiveAudio: false,
                isVideoEOF: false,
                isAudioEOF: false
            )
        )
        // 4. EOF 放行，防止片尾永远卡在缓冲态
        XCTAssertTrue(
            FFmpegRebufferGate.shouldResumeFromStarvation(
                queuedAudioSamples: 0,
                queuedVideoPackets: 0,
                hasActiveAudio: true,
                isVideoEOF: true,
                isAudioEOF: true
            )
        )
        // 5. 连续卡顿自适应抬升恢复门槛，防止 0.5s 锯齿震荡
        XCTAssertEqual(FFmpegRebufferGate.initialPrebufferAudioSamples, 19_200)
        XCTAssertEqual(FFmpegBackpressurePolicy.audioHighWaterSamples, 57_600)
        XCTAssertFalse(
            FFmpegRebufferGate.shouldResumeFromStarvation(
                queuedAudioSamples: 24_000,
                queuedVideoPackets: 18,
                hasActiveAudio: true,
                isVideoEOF: false,
                isAudioEOF: false,
                stallCount: 2
            )
        )
        XCTAssertTrue(
            FFmpegRebufferGate.shouldResumeFromStarvation(
                queuedAudioSamples: 38_400,
                queuedVideoPackets: 24,
                hasActiveAudio: true,
                isVideoEOF: false,
                isAudioEOF: false,
                stallCount: 2
            )
        )
        XCTAssertFalse(
            FFmpegRebufferGate.shouldResumeFromStarvation(
                queuedAudioSamples: 38_400,
                queuedVideoPackets: 24,
                hasActiveAudio: true,
                isVideoEOF: false,
                isAudioEOF: false,
                stallCount: 3
            )
        )
        XCTAssertTrue(FFmpegRebufferGate.shouldResumeFromStarvation(
            queuedAudioSamples: 57_600, queuedVideoPackets: 36, hasActiveAudio: true,
            isVideoEOF: false, isAudioEOF: false, stallCount: 3
        ))
        XCTAssertFalse(FFmpegRebufferGate.shouldResumeFromStarvation(
            queuedAudioSamples: 57_600, queuedVideoPackets: 36, hasActiveAudio: true,
            isVideoEOF: false, isAudioEOF: false, stallCount: 5
        ))
        XCTAssertTrue(FFmpegRebufferGate.shouldResumeFromStarvation(
            queuedAudioSamples: 72_000, queuedVideoPackets: 45, hasActiveAudio: true,
            isVideoEOF: false, isAudioEOF: false, stallCount: 5
        ))
        XCTAssertFalse(FFmpegBackpressurePolicy.shouldThrottleAudioDecode(
            queuedAudioSamples: 120_000, lastVideoPTS: 10.0, clockPTS: 9.0, targetMinimumSamples: 144_000
        ))
    }

    func testCrashBlackboxRecorderDetectsSignalAndJetsamAndArchives() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("CrashBlackboxTest-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = CrashBlackboxStore(directoryURL: tempDir)

        // 1. 正常退出后再次启动不应产生闪退告警
        store.updateActiveSessionMarker("version=0.1.0-beta.44 | state=playing", syncFlush: true)
        store.appendBreadcrumb(category: "ui", message: "openCloudStream", syncFlush: true)
        store.clearActiveSessionMarker(syncFlush: true)
        XCTAssertNil(store.inspectAndArchivePreviousCrashIfNeeded(appVersion: "v0.1.0-beta.44"))

        // 2. 遗留 active-session.marker 且无 crash-signal.txt -> 判定为 Jetsam / 非正常强杀并归档
        store.appendBreadcrumb(category: "engine", message: "ffmpeg started 3840x1632", syncFlush: true)
        store.updateActiveSessionMarker("version=v0.1.0-beta.44 | state=playing | mem=720.5MB", syncFlush: true)
        let jetsamArchive = try XCTUnwrap(
            store.inspectAndArchivePreviousCrashIfNeeded(appVersion: "v0.1.0-beta.44")
        )
        XCTAssertFalse(jetsamArchive.isSignalOrExceptionCrash)
        XCTAssertTrue(jetsamArchive.fullText.contains("Jetsam"))
        XCTAssertTrue(jetsamArchive.fullText.contains("ffmpeg started 3840x1632"))
        XCTAssertTrue(jetsamArchive.fullText.contains("mem=720.5MB"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: jetsamArchive.fileURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.activeMarkerURL.path))

        // 3. 写入 crash-signal.txt -> 判定为异常/信号闪退，归档包含栈并清理 crash-signal.txt
        let fakeSignal = "CrashType: POSIX Signal\nSignal: SIGABRT (6)\nNativeBacktrace:\n0 GlassMPV 0x00001234"
        try fakeSignal.write(to: store.crashSignalURL, atomically: true, encoding: .utf8)
        store.appendBreadcrumb(category: "telemetry", message: "t=1410.0s mem=480.0MB", syncFlush: true)
        let signalArchive = try XCTUnwrap(
            store.inspectAndArchivePreviousCrashIfNeeded(appVersion: "v0.1.0-beta.44")
        )
        XCTAssertTrue(signalArchive.isSignalOrExceptionCrash)
        XCTAssertTrue(signalArchive.fullText.contains("SIGABRT (6)"))
        XCTAssertTrue(signalArchive.fullText.contains("t=1410.0s mem=480.0MB"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.crashSignalURL.path))

        // 4. 归档轮转最多保留 10 份，并支持清空历史归档
        for idx in 0..<12 {
            store.updateActiveSessionMarker("crash-\(idx)", syncFlush: true)
            _ = store.inspectAndArchivePreviousCrashIfNeeded(appVersion: "v0.1.0-beta.44")
        }
        XCTAssertLessThanOrEqual(store.listArchivedCrashReports().count, 10)
        store.clearArchivedCrashReports()
        XCTAssertTrue(store.listArchivedCrashReports().isEmpty)
    }

    func testDemuxBufferProgressTrackerThrottlingAndSeekReset() {
        var tracker = FFmpegDemuxBufferProgressTracker(nowHostTime: 100.0)
        tracker.videoEndPTS = 10.2
        tracker.audioEndPTS = 10.1

        // 大跨度跳变 (>= 1.0s) 立即放行
        let first = tracker.nextBufferedEndToEmit(
            nowHostTime: 100.05,
            clockSeconds: 0,
            hasActiveAudio: true,
            didReachEOF: false,
            duration: 600.0,
            force: false
        )
        XCTAssertEqual(first ?? -1, 10.1, accuracy: 0.001)

        // 0.1s 内小增量 (0.3s) 应被节流
        tracker.videoEndPTS = 10.5
        tracker.audioEndPTS = 10.4
        XCTAssertNil(
            tracker.nextBufferedEndToEmit(
                nowHostTime: 100.15,
                clockSeconds: 0,
                hasActiveAudio: true,
                didReachEOF: false,
                duration: 600.0,
                force: false
            )
        )

        // 超过 0.25s 后增量 >= 0.15s 放行
        let second = tracker.nextBufferedEndToEmit(
            nowHostTime: 100.35,
            clockSeconds: 0,
            hasActiveAudio: true,
            didReachEOF: false,
            duration: 600.0,
            force: false
        )
        XCTAssertEqual(second ?? -1, 10.4, accuracy: 0.001)

        // Seek 重置后按目标点重新基准化，EOF 强制对齐总时长
        tracker.resetForSeek(to: 250.0, nowHostTime: 101.0)
        XCTAssertNil(tracker.videoEndPTS)
        XCTAssertNil(tracker.audioEndPTS)
        let eofEnd = tracker.nextBufferedEndToEmit(
            nowHostTime: 101.01,
            clockSeconds: 250.0,
            hasActiveAudio: true,
            didReachEOF: true,
            duration: 600.0,
            force: true
        )
        XCTAssertEqual(eofEnd ?? -1, 600.0, accuracy: 0.001)
    }

    func testFFmpegPauseResumeClearsAudioStarvationAndPrebufferGate() {
        let clock = FFmpegClockStateBox()
        clock.reset(pts: 10.0, isPaused: false, rate: 1.0, duration: 120.0)
        clock.setAudioStarved(true, atPTS: 10.2)
        Thread.sleep(forTimeInterval: 0.025)
        XCTAssertEqual(clock.currentClockSeconds(), 10.2, accuracy: 0.001)
        clock.setAudioStarved(false)
        clock.setPaused(false)
        Thread.sleep(forTimeInterval: 0.025)
        XCTAssertGreaterThan(clock.currentClockSeconds(), 10.215)

        let session = FFmpegDemuxDecodeSession(url: URL(fileURLWithPath: "/tmp/nonexistent.mkv"), autoPlay: false)
        session.anchorClockIfNeeded(at: 42.0)
        session.controlLock.withLock { $0.isRebuffering = true }
        session.clockState.setAudioStarved(true, atPTS: 42.0)
        session.setPaused(true)
        session.setPaused(false)
        Thread.sleep(forTimeInterval: 0.030)
        XCTAssertGreaterThan(session.clockState.currentClockSeconds(), 42.015)
    }

    func testVideoDecodingSuspendFlagAndTemporarySpeedBoostGuard() {
        let session = FFmpegDemuxDecodeSession(url: URL(fileURLWithPath: "/tmp/nonexistent.mkv"), autoPlay: true)
        XCTAssertFalse(session.setVideoDecodingSuspended(true))
        XCTAssertTrue(session.controlLock.withLock { $0.videoDecodingSuspended })
        XCTAssertTrue(session.setVideoDecodingSuspended(false))
        XCTAssertTrue(session.controlLock.withLock { !$0.videoDecodingSuspended && $0.needsVideoCodecReopen })

        let worker = RemoteStreamOpticalFlowWorker(targetFPS: .x2, sourceFPS: 24.0) { _, _, _, _ in }
        XCTAssertFalse(worker.readIsTemporarySpeedBoost())
        worker.setTemporarySpeedBoost(true)
        XCTAssertTrue(worker.readIsTemporarySpeedBoost())
        XCTAssertGreaterThanOrEqual(worker.warmupPairsRemaining, 6)
        worker.setTemporarySpeedBoost(false)
        XCTAssertFalse(worker.readIsTemporarySpeedBoost())
    }
}
