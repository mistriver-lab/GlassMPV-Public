import Foundation

struct FFmpegAudioPCMChunk: Sendable {
    let left: [Float]
    let right: [Float]
    let startPTS: Double
    let sampleRate: Double

    var frameCount: Int { left.count }

    var endPTS: Double {
        startPTS + Double(frameCount) / max(1.0, sampleRate)
    }
}

/// 将 Dolby TrueHD 等高频微帧（40 采样 / 0.833ms）聚合为 40ms（1920 采样 @ 48kHz）音频块，消除每帧跨线程与 AVAudioPlayerNode 调度风暴
struct FFmpegAudioPCMCoalescer: Sendable {
    static let defaultTargetFrames: Int = 1_920

    let targetFrames: Int
    let sampleRate: Double

    private var leftBuffer: [Float] = []
    private var rightBuffer: [Float] = []
    private var chunkStartPTS: Double = 0
    private var hasStartPTS: Bool = false

    init(targetFrames: Int = Self.defaultTargetFrames, sampleRate: Double = 48_000.0) {
        self.targetFrames = max(256, targetFrames)
        self.sampleRate = max(8_000.0, sampleRate)
    }

    mutating func append(
        left: UnsafePointer<Float>,
        right: UnsafePointer<Float>,
        count: Int,
        pts: Double
    ) -> [FFmpegAudioPCMChunk] {
        guard count > 0 else { return [] }
        if !hasStartPTS {
            chunkStartPTS = pts.isFinite ? max(0, pts) : 0
            hasStartPTS = true
        }
        leftBuffer.append(contentsOf: UnsafeBufferPointer(start: left, count: count))
        rightBuffer.append(contentsOf: UnsafeBufferPointer(start: right, count: count))
        return drainCompletedChunks()
    }

    mutating func append(left: [Float], right: [Float], pts: Double) -> [FFmpegAudioPCMChunk] {
        let count = min(left.count, right.count)
        guard count > 0 else { return [] }
        if !hasStartPTS {
            chunkStartPTS = pts.isFinite ? max(0, pts) : 0
            hasStartPTS = true
        }
        leftBuffer.append(contentsOf: left.prefix(count))
        rightBuffer.append(contentsOf: right.prefix(count))
        return drainCompletedChunks()
    }

    mutating func flush() -> FFmpegAudioPCMChunk? {
        let count = min(leftBuffer.count, rightBuffer.count)
        guard count > 0 else {
            reset()
            return nil
        }
        let chunk = FFmpegAudioPCMChunk(
            left: Array(leftBuffer.prefix(count)),
            right: Array(rightBuffer.prefix(count)),
            startPTS: hasStartPTS ? chunkStartPTS : 0,
            sampleRate: sampleRate
        )
        reset()
        return chunk
    }

    mutating func reset() {
        leftBuffer.removeAll(keepingCapacity: true)
        rightBuffer.removeAll(keepingCapacity: true)
        chunkStartPTS = 0
        hasStartPTS = false
    }

    private mutating func drainCompletedChunks() -> [FFmpegAudioPCMChunk] {
        var emitted: [FFmpegAudioPCMChunk] = []
        let chunkDuration = Double(targetFrames) / sampleRate
        while min(leftBuffer.count, rightBuffer.count) >= targetFrames {
            let chunk = FFmpegAudioPCMChunk(
                left: Array(leftBuffer.prefix(targetFrames)),
                right: Array(rightBuffer.prefix(targetFrames)),
                startPTS: chunkStartPTS,
                sampleRate: sampleRate
            )
            emitted.append(chunk)
            leftBuffer.removeFirst(targetFrames)
            rightBuffer.removeFirst(targetFrames)
            chunkStartPTS += chunkDuration
        }
        if leftBuffer.isEmpty {
            hasStartPTS = false
        }
        return emitted
    }
}

enum FFmpegBackpressurePolicy: Sendable {
    static let audioLowWaterSamples: Int = 14_400   // 300ms @ 48kHz
    static let audioHighWaterSamples: Int = 38_400  // 800ms @ 48kHz
    static let audioHardCapSamples: Int = 72_000    // 1.5s @ 48kHz

    static func shouldThrottleVideoDecode(
        videoPTS: Double,
        clockPTS: Double,
        hasActiveAudio: Bool,
        queuedAudioSamples: Int
    ) -> Bool {
        guard videoPTS.isFinite, clockPTS.isFinite else { return false }
        guard videoPTS - clockPTS > 0.35 else { return false }
        return !hasActiveAudio || queuedAudioSamples >= audioLowWaterSamples
    }

    static func shouldThrottleAudioDecode(
        queuedAudioSamples: Int,
        lastVideoPTS: Double,
        clockPTS: Double
    ) -> Bool {
        if queuedAudioSamples >= audioHardCapSamples {
            return true
        }
        guard queuedAudioSamples >= audioHighWaterSamples else { return false }
        return lastVideoPTS <= 0 || (lastVideoPTS - clockPTS > 0.20)
    }
}
