import Foundation

/// 跨平台可测的有界数据包环形缓冲（拒绝覆盖/丢包，达到包数或字节上限时由上游解封装阻塞等待）
struct BoundedPacketRingBuffer<Element> {
    let maxCount: Int
    let maxBytes: Int

    private var storage: [(item: Element, bytes: Int)] = []
    private var head: Int = 0
    private(set) var totalBytes: Int = 0

    init(maxCount: Int, maxBytes: Int) {
        self.maxCount = max(1, maxCount)
        self.maxBytes = max(1024, maxBytes)
    }

    var count: Int {
        storage.count - head
    }

    var isEmpty: Bool {
        head >= storage.count
    }

    var isFull: Bool {
        count >= maxCount || totalBytes >= maxBytes
    }

    func canAccept(bytes: Int) -> Bool {
        let clampedBytes = max(0, bytes)
        if count >= maxCount {
            return false
        }
        if !isEmpty && (totalBytes + clampedBytes > maxBytes) {
            return false
        }
        return true
    }

    func hasHeadroom(reserveCount: Int = 2, reserveBytes: Int) -> Bool {
        let safeReserveCount = max(1, reserveCount)
        let safeReserveBytes = max(0, reserveBytes)
        if count + safeReserveCount > maxCount {
            return false
        }
        if !isEmpty && (totalBytes + safeReserveBytes > maxBytes) {
            return false
        }
        return true
    }

    @discardableResult
    mutating func push(_ item: Element, bytes: Int) -> Bool {
        let clampedBytes = max(0, bytes)
        guard canAccept(bytes: clampedBytes) else { return false }
        storage.append((item: item, bytes: clampedBytes))
        totalBytes += clampedBytes
        return true
    }

    mutating func pop() -> (item: Element, bytes: Int)? {
        guard head < storage.count else { return nil }
        let entry = storage[head]
        head += 1
        totalBytes = max(0, totalBytes - entry.bytes)
        if head >= 64 && head * 2 >= storage.count {
            storage.removeFirst(head)
            head = 0
        }
        return entry
    }

    mutating func drainAll() -> [Element] {
        guard head < storage.count else {
            storage.removeAll(keepingCapacity: true)
            head = 0
            totalBytes = 0
            return []
        }
        let items = storage[head...].map(\.item)
        storage.removeAll(keepingCapacity: true)
        head = 0
        totalBytes = 0
        return items
    }
}

enum FFmpegBufferedProgressCalculator {
    static func resolvedBufferedEndSeconds(
        clockSeconds: Double,
        videoEndPTS: Double?,
        audioEndPTS: Double?,
        hasActiveAudio: Bool,
        didReachEOF: Bool,
        duration: Double
    ) -> Double {
        let safeClock = (clockSeconds.isFinite && clockSeconds > 0) ? clockSeconds : 0
        let safeDuration = (duration.isFinite && duration > 0) ? duration : 0
        if didReachEOF && safeDuration > 0 {
            return safeDuration
        }
        let validVideo = videoEndPTS.flatMap { ($0.isFinite && $0 >= 0) ? $0 : nil }
        let validAudio = audioEndPTS.flatMap { ($0.isFinite && $0 >= 0) ? $0 : nil }
        let rawEnd: Double
        if hasActiveAudio {
            if let v = validVideo, let a = validAudio {
                rawEnd = min(v, a)
            } else {
                rawEnd = validVideo ?? validAudio ?? safeClock
            }
        } else {
            rawEnd = validVideo ?? safeClock
        }
        let clampedFloor = max(safeClock, rawEnd)
        return safeDuration > 0 ? min(safeDuration, clampedFloor) : clampedFloor
    }
}

struct FFmpegDemuxBufferProgressTracker: Sendable {
    var videoEndPTS: Double?
    var audioEndPTS: Double?
    var lastEmitHostTime: Double
    var lastEmittedBufferedSeconds: Double = -1

    init(nowHostTime: Double) {
        self.lastEmitHostTime = nowHostTime
    }

    mutating func resetForSeek(to targetSeconds: Double, nowHostTime: Double) {
        videoEndPTS = nil
        audioEndPTS = nil
        lastEmitHostTime = nowHostTime
        lastEmittedBufferedSeconds = targetSeconds
    }

    mutating func nextBufferedEndToEmit(
        nowHostTime: Double,
        clockSeconds: Double,
        hasActiveAudio: Bool,
        didReachEOF: Bool,
        duration: Double,
        force: Bool
    ) -> Double? {
        let buffered = FFmpegBufferedProgressCalculator.resolvedBufferedEndSeconds(
            clockSeconds: clockSeconds,
            videoEndPTS: videoEndPTS,
            audioEndPTS: audioEndPTS,
            hasActiveAudio: hasActiveAudio,
            didReachEOF: didReachEOF,
            duration: duration
        )
        let timeElapsed = nowHostTime - lastEmitHostTime >= 0.25
        let deltaChanged = abs(buffered - lastEmittedBufferedSeconds) >= 0.15
        let largeJump = abs(buffered - lastEmittedBufferedSeconds) >= 1.0
        if force || (timeElapsed && deltaChanged) || largeJump {
            lastEmitHostTime = nowHostTime
            lastEmittedBufferedSeconds = buffered
            return buffered
        }
        return nil
    }
}

struct FFmpegPacketQueueBudget: Equatable, Sendable {
    let videoMaxCount: Int
    let videoMaxBytes: Int
    let audioMaxCount: Int
    let audioMaxBytes: Int

    static func recommended(physicalMemoryBytes: UInt64 = ProcessInfo.processInfo.physicalMemory) -> FFmpegPacketQueueBudget {
        if physicalMemoryBytes >= 5_500_000_000 {
            return FFmpegPacketQueueBudget(
                videoMaxCount: 1_800,
                videoMaxBytes: 48 * 1024 * 1024,
                audioMaxCount: 6_000,
                audioMaxBytes: 12 * 1024 * 1024
            )
        }
        return FFmpegPacketQueueBudget(
            videoMaxCount: 1_000,
            videoMaxBytes: 32 * 1024 * 1024,
            audioMaxCount: 3_600,
            audioMaxBytes: 8 * 1024 * 1024
        )
    }

    static func pauseCacheMemoryCeilingMB(physicalMemoryBytes: UInt64 = ProcessInfo.processInfo.physicalMemory) -> Double {
        // 4K Remux + ANE 光流常态占用约 800~950MB；暂停态仅缓存压缩包（上限 48+12MB），抬高安全水位防误拦
        physicalMemoryBytes >= 5_500_000_000 ? 1150.0 : 680.0
    }

    static func shouldPauseBackgroundCaching(
        currentMemoryMB: Double,
        ceilingMB: Double,
        queuedVideoPackets: Int,
        memoryWarningActive: Bool
    ) -> Bool {
        if memoryWarningActive {
            return true
        }
        guard currentMemoryMB.isFinite && currentMemoryMB > 0 else {
            return false
        }
        return currentMemoryMB >= ceilingMB && queuedVideoPackets >= 24
    }
}

enum FFmpegRebufferGate {
    static let initialPrebufferAudioSamples: Int = 19_200
    static let resumeAudioSamplesThreshold: Int = 24_000
    static let resumeVideoPacketsThreshold: Int = 18

    static func resumeAudioThreshold(forStallCount stallCount: Int) -> Int {
        if stallCount >= 5 { return 72_000 }   // 1.5s @ 48kHz（封顶，抑制 4K 恢复长冻结）
        if stallCount >= 3 { return 57_600 }   // 1.2s @ 48kHz（对齐 audioHighWaterSamples）
        if stallCount == 2 { return 38_400 }   // 0.8s @ 48kHz
        return resumeAudioSamplesThreshold     // 0.5s @ 48kHz
    }

    static func resumeVideoThreshold(forStallCount stallCount: Int) -> Int {
        if stallCount >= 5 { return 45 }       // ~1.88s @ 24fps
        if stallCount >= 3 { return 36 }       // ~1.5s @ 24fps
        if stallCount == 2 { return 24 }       // ~1.0s @ 24fps
        return resumeVideoPacketsThreshold     // ~0.75s @ 24fps
    }

    static func shouldResumeFromStarvation(
        queuedAudioSamples: Int,
        queuedVideoPackets: Int,
        hasActiveAudio: Bool,
        isVideoEOF: Bool,
        isAudioEOF: Bool,
        stallCount: Int = 0,
        isVideoQueueSaturated: Bool = false
    ) -> Bool {
        if isVideoEOF && (!hasActiveAudio || isAudioEOF) {
            return true
        }
        let minVideo = resumeVideoThreshold(forStallCount: stallCount)
        let minAudio = resumeAudioThreshold(forStallCount: stallCount)
        let videoReady = isVideoEOF || isVideoQueueSaturated || queuedVideoPackets >= minVideo
        let audioReady = !hasActiveAudio || isAudioEOF || queuedAudioSamples >= minAudio
        return videoReady && audioReady
    }
}

#if canImport(FFmpegKit)
import Libavcodec
import Libavutil

/// 线程安全压缩 AVPacket 有界队列（NSCondition 阻塞背压 + serial 代数防 Seek 串帧）
final class FFmpegPacketQueue: @unchecked Sendable {
    private let condition = NSCondition()
    private var ring: BoundedPacketRingBuffer<UnsafeMutablePointer<AVPacket>>
    private var serial: UInt64 = 1
    private var isEOF: Bool = false
    private var isClosed: Bool = false

    init(maxCount: Int, maxBytes: Int) {
        self.ring = BoundedPacketRingBuffer(maxCount: maxCount, maxBytes: maxBytes)
    }

    deinit {
        close()
    }

    func currentSerial() -> UInt64 {
        condition.lock()
        let s = serial
        condition.unlock()
        return s
    }

    func snapshotStats() -> (count: Int, bytes: Int) {
        condition.lock()
        let stats = (ring.count, ring.totalBytes)
        condition.unlock()
        return stats
    }

    func hasHeadroom(reserveCount: Int = 2, reserveBytes: Int) -> Bool {
        condition.lock()
        let ok = ring.hasHeadroom(reserveCount: reserveCount, reserveBytes: reserveBytes)
        condition.unlock()
        return ok
    }

    func isEOFReached() -> Bool {
        condition.lock()
        let eof = isEOF
        condition.unlock()
        return eof
    }

    func enqueueClone(of srcPacket: UnsafeMutablePointer<AVPacket>, shouldAbort: () -> Bool) -> Bool {
        let pktBytes = max(64, Int(srcPacket.pointee.size))
        condition.lock()
        defer { condition.unlock() }
        while !ring.canAccept(bytes: pktBytes) && !isClosed && !shouldAbort() {
            condition.wait(until: Date().addingTimeInterval(0.020))
        }
        guard !isClosed && !shouldAbort() else { return false }
        guard let cloned = av_packet_clone(srcPacket) else { return false }
        guard ring.push(cloned, bytes: pktBytes) else {
            var tmp: UnsafeMutablePointer<AVPacket>? = cloned
            av_packet_free(&tmp)
            return false
        }
        condition.signal()
        return true
    }

    func dequeueBlocking(shouldAbort: () -> Bool) -> (packet: UnsafeMutablePointer<AVPacket>, serial: UInt64)? {
        condition.lock()
        defer { condition.unlock() }
        while ring.isEmpty && !isEOF && !isClosed && !shouldAbort() {
            condition.wait(until: Date().addingTimeInterval(0.020))
        }
        guard !isClosed && !shouldAbort() else { return nil }
        guard let entry = ring.pop() else {
            return nil
        }
        condition.signal()
        return (packet: entry.item, serial: serial)
    }

    @discardableResult
    func flush() -> UInt64 {
        condition.lock()
        let dropped = ring.drainAll()
        isEOF = false
        serial &+= 1
        let nextSerial = serial
        condition.broadcast()
        condition.unlock()
        for pkt in dropped {
            var tmp: UnsafeMutablePointer<AVPacket>? = pkt
            av_packet_free(&tmp)
        }
        return nextSerial
    }

    func markEOF() {
        condition.lock()
        isEOF = true
        condition.broadcast()
        condition.unlock()
    }

    func close() {
        condition.lock()
        isClosed = true
        isEOF = true
        let dropped = ring.drainAll()
        serial &+= 1
        condition.broadcast()
        condition.unlock()
        for pkt in dropped {
            var tmp: UnsafeMutablePointer<AVPacket>? = pkt
            av_packet_free(&tmp)
        }
    }
}

/// 为未激活的内封字幕流缓存近期滑窗压缩包，用户切换音轨/字幕时无需退回 Seek 即可秒出当前台词与图形帧
final class FFmpegSubtitlePacketCache: @unchecked Sendable {
    private struct Entry {
        let packet: UnsafeMutablePointer<AVPacket>
        let endSeconds: Double?
        let byteCount: Int
    }

    private let lock = NSLock()
    private var perStream: [Int32: [Entry]] = [:]
    private let maxPacketsPerStream = 160
    private let maxBytesPerStream = 3 * 1024 * 1024

    deinit {
        flush()
    }

    func enqueue(cloneOf source: UnsafeMutablePointer<AVPacket>, streamIndex: Int32, endSeconds: Double?, clockSeconds: Double) {
        guard let cloned = av_packet_clone(source) else { return }
        let bytes = max(256, Int(source.pointee.size))
        var evicted: [UnsafeMutablePointer<AVPacket>] = []
        lock.lock()
        var list = perStream[streamIndex] ?? []
        list.append(Entry(packet: cloned, endSeconds: endSeconds, byteCount: bytes))
        let staleCutoff = clockSeconds - 18.0
        while list.count > 1, let firstEnd = list.first?.endSeconds, firstEnd < staleCutoff {
            evicted.append(list.removeFirst().packet)
        }
        var totalBytes = list.reduce(0) { $0 + $1.byteCount }
        while list.count > maxPacketsPerStream || (list.count > 1 && totalBytes > maxBytesPerStream) {
            let removed = list.removeFirst()
            totalBytes -= removed.byteCount
            evicted.append(removed.packet)
        }
        perStream[streamIndex] = list
        lock.unlock()
        for pkt in evicted {
            var tmp: UnsafeMutablePointer<AVPacket>? = pkt
            av_packet_free(&tmp)
        }
    }

    func snapshotPackets(for streamIndex: Int32) -> [UnsafeMutablePointer<AVPacket>] {
        lock.lock()
        let entries = perStream[streamIndex] ?? []
        var clones: [UnsafeMutablePointer<AVPacket>] = []
        clones.reserveCapacity(entries.count)
        for entry in entries {
            if let cloned = av_packet_clone(entry.packet) {
                clones.append(cloned)
            }
        }
        lock.unlock()
        return clones
    }

    func popPackets(for streamIndex: Int32) -> [UnsafeMutablePointer<AVPacket>] {
        snapshotPackets(for: streamIndex)
    }

    func flush() {
        lock.lock()
        let all = perStream.values.flatMap { $0.map(\.packet) }
        perStream.removeAll()
        lock.unlock()
        for pkt in all {
            var tmp: UnsafeMutablePointer<AVPacket>? = pkt
            av_packet_free(&tmp)
        }
    }
}
#endif
