import XCTest
@testable import GlassMusic

final class BenchmarkEnhancementsTests: XCTestCase {

    // MARK: - PlaybackStallDetector

    func testStallDetectorIgnoresGracePeriodAndTriggersAtThreshold() {
        var now: TimeInterval = 100
        let detector = PlaybackStallDetector(
            configuration: PlaybackStallConfiguration(
                windowDuration: 30,
                triggerCount: 3,
                gracePeriod: 2.5,
                stableResetDuration: 15,
                singleStallTimeout: 10
            ),
            clock: { now }
        )

        detector.resetForNewTrack(gracePeriod: 4.0)
        now += 1.0
        XCTAssertEqual(detector.recordStallEvent(), .ignoredInGracePeriod)

        // Past grace period: 1st stall
        now += 5.0
        XCTAssertEqual(detector.recordStallEvent(), .recorded(count: 1, threshold: 3))

        // Rapid duplicate within 0.8s should not double-count
        now += 0.3
        XCTAssertEqual(detector.recordStallEvent(), .recorded(count: 1, threshold: 3))

        // Seek resets grace period so immediate seek buffering is ignored
        detector.noteSeek(gracePeriod: 2.5)
        now += 1.0
        XCTAssertEqual(detector.recordStallEvent(), .ignoredInGracePeriod)

        // 2nd and 3rd real stalls inside 30s window trigger fallback
        now += 3.0
        XCTAssertEqual(detector.recordStallEvent(), .recorded(count: 2, threshold: 3))
        now += 2.0
        if case .shouldFallback = detector.recordStallEvent() {
            // expected
        } else {
            XCTFail("Expected fallback trigger on 3rd stall within sliding window")
        }
    }

    func testStallDetectorClearsCountAfterStablePlayback() {
        var now: TimeInterval = 50
        let detector = PlaybackStallDetector(clock: { now })
        detector.resetForNewTrack(gracePeriod: 0)

        XCTAssertEqual(detector.recordStallEvent(), .recorded(count: 1, threshold: 3))
        now += 2.0
        XCTAssertEqual(detector.recordStallEvent(), .recorded(count: 2, threshold: 3))

        // Stable playing for >= 15s clears stall history
        now += 1.0
        XCTAssertEqual(detector.notePlayingTick(), 0)
        now += 16.0
        XCTAssertEqual(detector.notePlayingTick(), 2)

        now += 1.0
        XCTAssertEqual(detector.recordStallEvent(), .recorded(count: 1, threshold: 3))
    }

    // MARK: - StorageLimitPlanner & LRU Eviction

    func testStorageLimitPlannerProtectsOfflineDownloads() {
        let usage = StorageUsageSnapshot(
            artworkBytes: 200_000_000,
            urlCacheBytes: 80_000_000,
            logBytes: 10_000_000,
            downloadBytes: 500_000_000
        )
        let eval = StorageLimitPlanner.evaluate(usage: usage, limitBytes: 200_000_000)

        XCTAssertEqual(eval.protectedBytes, 500_000_000)
        XCTAssertGreaterThan(eval.bytesToReclaim, 0)
        XCTAssertFalse(eval.steps.contains { $0.category == .offlineDownloads })
        XCTAssertEqual(eval.steps.first?.category, .urlCache)
    }

    func testEvictDirectoryLRURemovesOldestFilesFirst() throws {
        let fm = FileManager.default
        let tempDir = fm.temporaryDirectory.appendingPathComponent("GlassMusicLRUTest-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempDir) }

        let oldFile = tempDir.appendingPathComponent("old.bin")
        let newFile = tempDir.appendingPathComponent("new.bin")
        let payload = Data(repeating: 0xAA, count: 4096)
        try payload.write(to: oldFile)
        try payload.write(to: newFile)
        try fm.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -3600)], ofItemAtPath: oldFile.path)
        try fm.setAttributes([.modificationDate: Date()], ofItemAtPath: newFile.path)

        let reclaimed = StorageBudgetManager.evictDirectoryLRU(tempDir, targetBytes: 2048)
        XCTAssertEqual(reclaimed, 4096)
        XCTAssertFalse(fm.fileExists(atPath: oldFile.path))
        XCTAssertTrue(fm.fileExists(atPath: newFile.path))
    }

    // MARK: - RecordingMatcher

    func testRecordingMatcherRejectsUncreditedInstrumentalAndMatchesMultiArtist() {
        let instResult = RecordingMatcher.score(
            targetTitle: "晴天",
            targetArtist: "周杰伦",
            targetDuration: 269,
            candidateTitle: "晴天 (伴奏版)",
            candidateArtist: "周杰伦",
            candidateDuration: 269,
            policy: .strictAudio
        )
        XCTAssertTrue(instResult.isRejected)

        let duetResult = RecordingMatcher.score(
            targetTitle: "千里之外",
            targetArtist: "周杰伦 / 费玉清",
            targetDuration: 256,
            candidateTitle: "千里之外",
            candidateArtist: "费玉清, 周杰伦",
            candidateDuration: 257,
            policy: .lyrics
        )
        XCTAssertFalse(duetResult.isRejected)
        XCTAssertEqual(duetResult.artistOverlap, 1.0, accuracy: 0.01)
        XCTAssertGreaterThan(duetResult.score, 0.9)
    }
}
