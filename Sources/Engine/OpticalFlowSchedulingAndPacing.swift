import CoreMedia
import CoreVideo
import Foundation
import QuartzCore

/// 无音轨片源专用的单调合成时钟（支持播放/暂停/倍速/Seek 精确推进）
struct OpticalFlowSyntheticClock: Sendable {
    private(set) var baseMediaTime: Double = 0
    private(set) var anchorHostTime: CFTimeInterval = 0
    private(set) var rate: Double = 0
    private(set) var isRunning: Bool = false

    mutating func reset(to seconds: Double = 0, now: CFTimeInterval = CACurrentMediaTime()) {
        baseMediaTime = max(0, seconds)
        anchorHostTime = now
        rate = 0
        isRunning = false
    }

    mutating func start(rate: Double, now: CFTimeInterval = CACurrentMediaTime()) {
        let current = currentTime(now: now)
        baseMediaTime = current
        anchorHostTime = now
        self.rate = max(0, rate)
        isRunning = self.rate > 0
    }

    mutating func pause(now: CFTimeInterval = CACurrentMediaTime()) {
        baseMediaTime = currentTime(now: now)
        anchorHostTime = now
        isRunning = false
    }

    mutating func setRate(_ newRate: Double, now: CFTimeInterval = CACurrentMediaTime()) {
        let current = currentTime(now: now)
        baseMediaTime = current
        anchorHostTime = now
        rate = max(0, newRate)
        if rate <= 0 {
            isRunning = false
        }
    }

    mutating func seek(to seconds: Double, now: CFTimeInterval = CACurrentMediaTime()) {
        baseMediaTime = max(0, seconds)
        anchorHostTime = now
    }

    func currentTime(now: CFTimeInterval = CACurrentMediaTime()) -> Double {
        guard isRunning, rate > 0 else { return baseMediaTime }
        let elapsed = max(0, now - anchorHostTime)
        return baseMediaTime + elapsed * rate
    }
}

/// 用于将解码顺序的 B 帧输出重排为严格单调递增的显示顺序 (PTS)
struct OpticalFlowPTSReorderBuffer<Frame> {
    let maxDepth: Int
    private var entries: [(pts: Double, frame: Frame)] = []

    init(maxDepth: Int = 6) {
        self.maxDepth = max(1, maxDepth)
    }

    var count: Int { entries.count }

    mutating func insert(pts: Double, frame: Frame) {
        let insertionIndex = entries.firstIndex(where: { $0.pts > pts }) ?? entries.endIndex
        entries.insert((pts: pts, frame: frame), at: insertionIndex)
    }

    mutating func popNextIfReady() -> (pts: Double, frame: Frame)? {
        guard entries.count > maxDepth else { return nil }
        return entries.removeFirst()
    }

    mutating func drainAll() -> [(pts: Double, frame: Frame)] {
        let all = entries
        entries.removeAll(keepingCapacity: false)
        return all
    }
}

/// 跨平台送显帧步进调度器：开启光流时每 VSync 至多弹出 1 帧并保留 55ms 容错窗口，防止轻微抖动整批丢帧坍缩至 24fps
enum OpticalFlowFramePacer {
    static func recommendedGentleCatchupLagSeconds(
        isInterpolationEnabled: Bool,
        targetFPS: OpticalFlowTargetFPS
    ) -> Double? {
        guard isInterpolationEnabled else { return nil }
        switch targetFPS {
        case .fps120:
            return 0.045
        case .x2, .fps60:
            return 0.080
        }
    }

    static func dequeueNextFrame<Frame>(
        from queue: inout [(pts: Double, buffer: Frame)],
        now: Double,
        isInterpolationEnabled: Bool,
        maxLateGraceSeconds: Double = 0.055,
        earlySnapSeconds: Double = 0.006,
        gentleCatchupLagSeconds: Double? = nil
    ) -> (frame: Frame?, presentedPTS: Double?, droppedCount: Int) {
        guard !queue.isEmpty else {
            return (nil, nil, 0)
        }
        if !isInterpolationEnabled {
            var dropped = 0
            var frameToPresent: Frame?
            var presentedPTS: Double?
            while let head = queue.first, head.pts <= now + earlySnapSeconds {
                if frameToPresent != nil {
                    dropped += 1
                }
                frameToPresent = head.buffer
                presentedPTS = head.pts
                queue.removeFirst()
            }
            return (frameToPresent, presentedPTS, dropped)
        }

        var dropped = 0
        let extremeStaleCutoff = now - max(0.50, maxLateGraceSeconds * 3.5)
        while let head = queue.first, head.pts < extremeStaleCutoff {
            queue.removeFirst()
            dropped += 1
        }
        guard !queue.isEmpty else {
            return (nil, nil, dropped)
        }
        let staleCutoff = now - maxLateGraceSeconds
        while queue.count > 1, queue[0].pts < staleCutoff {
            queue.removeFirst()
            dropped += 1
        }
        if dropped == 0,
           let gentleLag = gentleCatchupLagSeconds,
           gentleLag > 0,
           queue.count >= 4,
           queue[0].pts < now - gentleLag,
           queue[1].pts <= now + earlySnapSeconds {
            queue.removeFirst()
            dropped += 1
        }

        if let head = queue.first, head.pts <= now + earlySnapSeconds {
            queue.removeFirst()
            return (head.buffer, head.pts, dropped)
        }
        return (nil, nil, dropped)
    }

    static func enqueueWithHeadPreservation<Frame>(
        _ incoming: [(pts: Double, buffer: Frame)],
        into queue: inout [(pts: Double, buffer: Frame)],
        softCap: Int,
        hardBurstCap: Int,
        pacerNow: Double?
    ) -> (overflowDropped: Int, maxEnqueuedPTS: Double?) {
        let safeSoftCap = max(4, softCap)
        let safeHardCap = max(safeSoftCap, hardBurstCap)
        var overflowDropped = 0
        var maxPTS: Double?
        for item in incoming {
            if queue.count >= safeSoftCap {
                let headIsStale: Bool
                if let now = pacerNow, now.isFinite, now >= 0, let head = queue.first {
                    headIsStale = head.pts <= now - 0.020
                } else {
                    headIsStale = false
                }
                if headIsStale {
                    queue.removeFirst()
                    overflowDropped += 1
                    queue.append(item)
                    if item.pts.isFinite {
                        maxPTS = max(maxPTS ?? item.pts, item.pts)
                    }
                } else if queue.count < safeHardCap {
                    queue.append(item)
                    if item.pts.isFinite {
                        maxPTS = max(maxPTS ?? item.pts, item.pts)
                    }
                } else {
                    // Preserve unpresented head frame to prevent head-eviction livelock; tail-drop incoming
                    overflowDropped += 1
                }
            } else {
                queue.append(item)
                if item.pts.isFinite {
                    maxPTS = max(maxPTS ?? item.pts, item.pts)
                }
            }
        }
        return (overflowDropped, maxPTS)
    }
}

/// 跨平台云端流送显单调时钟守卫：杜绝并发直通与队列插帧相互穿插回跳（防止「切换分辨率闪烁式卡顿」）
struct RemoteDisplayCadenceGuard: Sendable {
    private(set) var lastPresentedMediaPTS: Double = -1
    private(set) var hasPresentedQueueFrame: Bool = false

    mutating func reset() {
        lastPresentedMediaPTS = -1
        hasPresentedQueueFrame = false
    }

    mutating func shouldAcceptQueueFrame(mediaPTS: Double) -> Bool {
        guard mediaPTS.isFinite, mediaPTS > lastPresentedMediaPTS + 0.0005 else {
            return false
        }
        lastPresentedMediaPTS = mediaPTS
        hasPresentedQueueFrame = true
        return true
    }

    mutating func shouldAcceptDirectFallback(
        samplePTS: Double,
        hostTime: Double,
        queueIsEmpty: Bool,
        interpolatedCount: Int,
        lastPresentedHostTime: Double
    ) -> Bool {
        guard samplePTS.isFinite,
              queueIsEmpty,
              samplePTS > lastPresentedMediaPTS + 0.0005 else {
            return false
        }
        let allowInitialWarmup = (interpolatedCount == 0 && !hasPresentedQueueFrame)
        let allowStallRescue = (lastPresentedHostTime > 0 && (hostTime - lastPresentedHostTime) > 0.35)
        guard allowInitialWarmup || allowStallRescue else {
            return false
        }
        lastPresentedMediaPTS = samplePTS
        return true
    }
}

/// 远端流时钟与 Seek 连续性守卫：隔离异步 AVPlayer.seek 完成前的陈旧 pre-seek 时钟，并在任何向后/跨段跳变时立即重置光流管线
struct RemoteClockContinuityGuard: Sendable {
    enum TickDecision: Equatable, Sendable {
        case ignorePendingSeek
        case normal(activeClockPTS: Double, shouldSubmitSample: Bool)
        case resetPipelineAndContinue(activeClockPTS: Double, shouldSubmitSample: Bool)
    }

    private(set) var isSeekPending: Bool = false
    private(set) var seekTargetPTS: Double = -1
    private(set) var lastSamplePTS: Double = -1
    private(set) var lastClockPTS: Double = -1
    private(set) var postSeekKeyframeGraceUntilPTS: Double = -1

    mutating func reset() {
        isSeekPending = false
        seekTargetPTS = -1
        lastSamplePTS = -1
        lastClockPTS = -1
        postSeekKeyframeGraceUntilPTS = -1
    }

    mutating func beginSeek(targetPTS: Double) {
        isSeekPending = true
        seekTargetPTS = targetPTS.isFinite ? max(0, targetPTS) : 0
        lastSamplePTS = -1
        lastClockPTS = -1
        postSeekKeyframeGraceUntilPTS = -1
    }

    mutating func completeSeek() {
        isSeekPending = false
        lastSamplePTS = -1
        lastClockPTS = -1
        postSeekKeyframeGraceUntilPTS = -1
    }

    mutating func evaluateTick(
        mediaClock: Double,
        pulledSamplePTS: Double?,
        isActivelyPlaying: Bool
    ) -> TickDecision {
        let validClock = mediaClock.isFinite ? mediaClock : nil
        let validSample = (pulledSamplePTS?.isFinite == true) ? pulledSamplePTS : nil

        if isSeekPending {
            let clockNearTarget = validClock.map { abs($0 - seekTargetPTS) <= 2.5 } ?? false
            let sampleNearTarget = validSample.map { abs($0 - seekTargetPTS) <= 2.5 } ?? false
            if clockNearTarget || sampleNearTarget {
                isSeekPending = false
                if let c = validClock {
                    lastClockPTS = c
                }
                if sampleNearTarget, let s = validSample {
                    lastSamplePTS = s
                } else {
                    lastSamplePTS = -1
                }
                let resolvedClock = max(0, validClock ?? seekTargetPTS)
                postSeekKeyframeGraceUntilPTS = resolvedClock + 1.5
                return .resetPipelineAndContinue(
                    activeClockPTS: resolvedClock,
                    shouldSubmitSample: sampleNearTarget && validSample != nil
                )
            }
            return .ignorePendingSeek
        }

        let backwardClockJump = (lastClockPTS >= 0 && validClock.map { $0 < lastClockPTS - 0.50 } == true)
        let forwardClockJump = (lastClockPTS >= 0 && validClock.map { $0 > lastClockPTS + 4.0 } == true)
        let inPostSeekGrace = (postSeekKeyframeGraceUntilPTS >= 0) && !backwardClockJump && !forwardClockJump
        let sampleBackTolerance = inPostSeekGrace ? 2.0 : 0.50
        let backwardSampleJump = (lastSamplePTS >= 0 && validSample.map { $0 < lastSamplePTS - sampleBackTolerance } == true)
        let forwardSampleJump = (lastSamplePTS >= 0 && validSample.map { $0 > lastSamplePTS + 4.0 } == true)

        if backwardClockJump || forwardClockJump || backwardSampleJump || forwardSampleJump {
            lastClockPTS = validClock ?? -1
            lastSamplePTS = validSample ?? -1
            let resolvedClock = max(0, validClock ?? validSample ?? 0)
            postSeekKeyframeGraceUntilPTS = resolvedClock + 1.5
            return .resetPipelineAndContinue(
                activeClockPTS: resolvedClock,
                shouldSubmitSample: validSample != nil
            )
        }

        let activeClockPTS: Double
        if !isActivelyPlaying && validSample == nil && lastClockPTS >= 0 {
            activeClockPTS = lastClockPTS
        } else if let validClock {
            lastClockPTS = max(lastClockPTS, validClock)
            activeClockPTS = lastClockPTS
        } else {
            activeClockPTS = max(0, lastClockPTS)
        }

        if postSeekKeyframeGraceUntilPTS >= 0, activeClockPTS > postSeekKeyframeGraceUntilPTS {
            postSeekKeyframeGraceUntilPTS = -1
        }

        let shouldSubmit: Bool
        if let validSample {
            if validSample > lastSamplePTS + 0.002 {
                lastSamplePTS = validSample
                shouldSubmit = true
            } else if inPostSeekGrace, validSample < lastSamplePTS - 0.002 {
                lastSamplePTS = validSample
                shouldSubmit = true
            } else {
                shouldSubmit = false
            }
        } else {
            shouldSubmit = false
        }
        return .normal(activeClockPTS: max(0, activeClockPTS), shouldSubmitSample: shouldSubmit)
    }
}

struct OpticalFlowSendableFrame: @unchecked Sendable {
    let pts: CMTime
    let buffer: CVPixelBuffer
}

/// 有界异步解码管道：将硬件解码 (VDEC) 与 ANE 光流推理彻底并行流水线化
final class OpticalFlowDecodedFramePipe: @unchecked Sendable {
    enum ReceiveResult: @unchecked Sendable {
        case frame(OpticalFlowSendableFrame)
        case finished(Error?)
    }

    let capacity: Int
    private let lock = NSLock()
    private var queue: [OpticalFlowSendableFrame] = []
    private var isClosed: Bool = false
    private var terminalError: Error?
    private var waitingProducer: CheckedContinuation<Bool, Never>?
    private var waitingConsumer: CheckedContinuation<ReceiveResult, Never>?

    init(capacity: Int = 8) {
        self.capacity = max(1, capacity)
    }

    func send(_ frame: OpticalFlowSendableFrame) async -> Bool {
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                enum Action {
                    case resumeNow(Bool)
                    case resumeConsumer(CheckedContinuation<ReceiveResult, Never>, OpticalFlowSendableFrame)
                    case wait
                }
                let action: Action
                lock.lock()
                if isClosed || Task.isCancelled {
                    action = .resumeNow(false)
                } else if let consumer = waitingConsumer {
                    waitingConsumer = nil
                    action = .resumeConsumer(consumer, frame)
                } else {
                    queue.append(frame)
                    if queue.count <= capacity {
                        action = .resumeNow(true)
                    } else {
                        waitingProducer = continuation
                        action = .wait
                    }
                }
                lock.unlock()

                switch action {
                case .resumeNow(let ok):
                    continuation.resume(returning: ok)
                case .resumeConsumer(let consumer, let item):
                    consumer.resume(returning: .frame(item))
                    continuation.resume(returning: true)
                case .wait:
                    break
                }
            }
        } onCancel: {
            discardAllAndClose()
        }
    }

    func receive() async -> ReceiveResult {
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                enum Action {
                    case resumeFrame(OpticalFlowSendableFrame, CheckedContinuation<Bool, Never>?, Bool)
                    case resumeFinished(Error?)
                    case wait
                }
                let action: Action
                lock.lock()
                if Task.isCancelled {
                    action = .resumeFinished(nil)
                } else if !queue.isEmpty {
                    let next = queue.removeFirst()
                    var producerToResume: CheckedContinuation<Bool, Never>?
                    var producerResult = false
                    if let producer = waitingProducer {
                        if !isClosed && queue.count <= capacity {
                            waitingProducer = nil
                            producerToResume = producer
                            producerResult = true
                        } else if isClosed && queue.isEmpty {
                            waitingProducer = nil
                            producerToResume = producer
                            producerResult = false
                        }
                    }
                    action = .resumeFrame(next, producerToResume, producerResult)
                } else if isClosed {
                    action = .resumeFinished(terminalError)
                } else {
                    waitingConsumer = continuation
                    action = .wait
                }
                lock.unlock()

                switch action {
                case .resumeFrame(let item, let producer, let ok):
                    producer?.resume(returning: ok)
                    continuation.resume(returning: .frame(item))
                case .resumeFinished(let err):
                    continuation.resume(returning: .finished(err))
                case .wait:
                    break
                }
            }
        } onCancel: {
            discardAllAndClose()
        }
    }

    func finishProducer(error: Error? = nil) {
        lock.lock()
        isClosed = true
        if terminalError == nil {
            terminalError = error
        }
        let producer = waitingProducer
        waitingProducer = nil
        var consumer: CheckedContinuation<ReceiveResult, Never>?
        var errForConsumer: Error?
        if queue.isEmpty {
            consumer = waitingConsumer
            waitingConsumer = nil
            errForConsumer = terminalError
        }
        lock.unlock()

        producer?.resume(returning: false)
        consumer?.resume(returning: .finished(errForConsumer))
    }

    func discardAllAndClose() {
        lock.lock()
        isClosed = true
        queue.removeAll(keepingCapacity: false)
        let producer = waitingProducer
        waitingProducer = nil
        let consumer = waitingConsumer
        waitingConsumer = nil
        let err = terminalError
        lock.unlock()

        producer?.resume(returning: false)
        consumer?.resume(returning: .finished(err))
    }
}

/// 跨平台光流算力预算守卫：持续超预算或追帧跳过时执行「先降分辨率，再降目标帧率档位」
struct OpticalFlowBudgetGuard: Sendable {
    enum Action: Equatable, Sendable {
        case keep
        case downgradeResolution
        case downgradeTargetFPS
    }

    let windowSize: Int
    let overloadRatioThreshold: Double
    let consecutiveOverloadWindowsRequired: Int
    let maxConsecutiveCatchUpSkips: Int; let cooldownPairs: Int
    let severeOverloadRatioThreshold: Double; let consecutiveSevereOverloadPairsRequired: Int
    private var windowRatios: [Double] = []
    private var consecutiveOverloadWindows: Int = 0; private var consecutiveSkips: Int = 0
    private var consecutiveSevereOverloadPairs: Int = 0; private var cooldownRemaining: Int = 0

    init(
        windowSize: Int = 12, overloadRatioThreshold: Double = 0.88,
        consecutiveOverloadWindowsRequired: Int = 2, maxConsecutiveCatchUpSkips: Int = 4,
        cooldownPairs: Int = 24, severeOverloadRatioThreshold: Double = 2.2,
        consecutiveSevereOverloadPairsRequired: Int = 3
    ) {
        self.windowSize = max(1, windowSize); self.overloadRatioThreshold = overloadRatioThreshold
        self.consecutiveOverloadWindowsRequired = max(1, consecutiveOverloadWindowsRequired)
        self.maxConsecutiveCatchUpSkips = max(1, maxConsecutiveCatchUpSkips)
        self.cooldownPairs = max(0, cooldownPairs)
        self.severeOverloadRatioThreshold = max(1.5, severeOverloadRatioThreshold)
        self.consecutiveSevereOverloadPairsRequired = max(1, consecutiveSevereOverloadPairsRequired)
    }

    mutating func reset() {
        windowRatios.removeAll(keepingCapacity: true)
        consecutiveOverloadWindows = 0; consecutiveSkips = 0
        consecutiveSevereOverloadPairs = 0; cooldownRemaining = 0
    }

    mutating func recordPair(
        processMs: Double,
        sourceIntervalMs: Double,
        skippedForCatchUp: Bool,
        canDowngradeResolution: Bool,
        canDowngradeTargetFPS: Bool
    ) -> Action {
        if cooldownRemaining > 0 {
            cooldownRemaining -= 1
            return .keep
        }
        if skippedForCatchUp {
            consecutiveSkips += 1
            if consecutiveSkips >= maxConsecutiveCatchUpSkips {
                return triggerDowngrade(canDowngradeResolution: canDowngradeResolution, canDowngradeTargetFPS: canDowngradeTargetFPS)
            }
            return .keep
        }
        consecutiveSkips = 0
        let safeInterval = max(sourceIntervalMs, 4.0)
        let ratio = max(0, processMs) / safeInterval
        if ratio >= severeOverloadRatioThreshold {
            consecutiveSevereOverloadPairs += 1
            if consecutiveSevereOverloadPairs >= consecutiveSevereOverloadPairsRequired {
                return triggerDowngrade(canDowngradeResolution: canDowngradeResolution, canDowngradeTargetFPS: canDowngradeTargetFPS)
            }
        } else {
            consecutiveSevereOverloadPairs = 0
        }
        windowRatios.append(ratio)
        if windowRatios.count >= windowSize {
            let avgRatio = windowRatios.reduce(0, +) / Double(windowRatios.count)
            windowRatios.removeAll(keepingCapacity: true)
            if avgRatio > overloadRatioThreshold {
                consecutiveOverloadWindows += 1
                if consecutiveOverloadWindows >= consecutiveOverloadWindowsRequired {
                    return triggerDowngrade(canDowngradeResolution: canDowngradeResolution, canDowngradeTargetFPS: canDowngradeTargetFPS)
                }
            } else {
                consecutiveOverloadWindows = 0
            }
        }
        return .keep
    }

    private mutating func triggerDowngrade(canDowngradeResolution: Bool, canDowngradeTargetFPS: Bool) -> Action {
        windowRatios.removeAll(keepingCapacity: true)
        consecutiveOverloadWindows = 0; consecutiveSkips = 0
        consecutiveSevereOverloadPairs = 0; cooldownRemaining = cooldownPairs
        if canDowngradeResolution { return .downgradeResolution }
        if canDowngradeTargetFPS { return .downgradeTargetFPS }
        return .keep
    }
}
