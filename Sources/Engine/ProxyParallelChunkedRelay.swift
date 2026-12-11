import Foundation
import Network

final class ParallelChunkedStreamRelay: CancellableProxyRelay, @unchecked Sendable {
    private let connection: NWConnection
    private let chunkCache: ProxyRouteChunkCache
    private let rangeStart: Int64
    private let rangeEnd: Int64
    private let totalLength: Int64
    private let hadRangeHeader: Bool
    private let upstreamHost: String
    private let enableMP4HEV1Patch: Bool
    private let onLog: @Sendable (Bool, String) -> Void
    private let onUnsupportedContainer: (@Sendable (String) -> Void)?
    private let sendQueue = DispatchQueue(label: "com.glassmpv.localproxy.relay.send", qos: .userInitiated)
    private let lock = NSLock()
    private var isCancelled = false
    private var selfRetain: ParallelChunkedStreamRelay?
    private var activeSubscription: (chunkIndex: Int, id: UUID)?
    private var lastActiveCursor: Int64

    // 仅允许在 serial `sendQueue` 访问以下传输状态
    private var mp4Patcher: MP4HEV1StreamPatcher
    private var magicProbeBuffer = Data()
    private var didFinishMagicProbe = false
    private var bytesDeliveredInRelay: Int64 = 0
    private var didPrefetchChunkIndex: Int = -1
    private var currentChunkBytesReceived: Int = 0
    private var inFlightSendBytes: Int = 0
    private var pendingResumeCursor: Int64?

    private var isPrimaryStreamRange: Bool {
        (rangeEnd - rangeStart + 1) >= Int64(8 * 1024 * 1024)
    }

    init(
        connection: NWConnection,
        chunkCache: ProxyRouteChunkCache,
        rangeStart: Int64,
        rangeEnd: Int64,
        totalLength: Int64,
        hadRangeHeader: Bool,
        upstreamHost: String,
        enableMP4HEV1Patch: Bool,
        onLog: @escaping @Sendable (Bool, String) -> Void,
        onUnsupportedContainer: (@Sendable (String) -> Void)? = nil
    ) {
        self.connection = connection
        self.chunkCache = chunkCache
        self.rangeStart = rangeStart
        self.rangeEnd = rangeEnd
        self.totalLength = totalLength
        self.hadRangeHeader = hadRangeHeader
        self.upstreamHost = upstreamHost
        self.enableMP4HEV1Patch = enableMP4HEV1Patch
        self.onLog = onLog
        self.onUnsupportedContainer = onUnsupportedContainer
        self.lastActiveCursor = rangeStart
        self.mp4Patcher = MP4HEV1StreamPatcher(startsAtFileOffsetZero: rangeStart == 0)
    }

    var relayDiagnosticTag: String? {
        lock.lock()
        let cur = lastActiveCursor
        lock.unlock()
        let sMB = rangeStart / 1_048_576
        let cMB = cur / 1_048_576
        let eMB = rangeEnd / 1_048_576
        return "\(sMB)M->\(cMB)M/\(eMB)M"
    }

    func start() {
        lock.lock()
        selfRetain = self
        lock.unlock()

        connection.stateUpdateHandler = { [weak self] state in
            if case .cancelled = state {
                self?.markCancelledAndRelease()
            } else if case .failed = state {
                self?.markCancelledAndRelease()
            }
        }
        monitorClientDisconnect()

        let contentLength = rangeEnd - rangeStart + 1
        let statusLine = hadRangeHeader ? "HTTP/1.1 206 Partial Content" : "HTTP/1.1 200 OK"
        let contentType = chunkCache.knownContentType ?? "video/mp4"
        var headerLines = [
            statusLine,
            "Content-Type: \(contentType)",
            "Content-Length: \(contentLength)"
        ]
        if hadRangeHeader {
            headerLines.append("Content-Range: bytes \(rangeStart)-\(rangeEnd)/\(totalLength)")
        }
        headerLines.append("Accept-Ranges: bytes")
        headerLines.append("Connection: close")
        let headPacket = Data((headerLines.joined(separator: "\r\n") + "\r\n\r\n").utf8)

        let statusCode = hadRangeHeader ? 206 : 200
        onLog(false, "[proxy] GET \(upstreamHost) -> 并发分块直传 HTTP \(statusCode) (range=\(rangeStart)-\(rangeEnd)/\(totalLength))")

        connection.send(content: headPacket, completion: .contentProcessed { [weak self] sendError in
            guard let self else { return }
            if sendError != nil {
                self.markCancelledAndRelease()
                self.connection.cancel()
                return
            }
            self.sendQueue.async {
                self.sendNextChunk(at: self.rangeStart)
            }
        })
    }

    private func monitorClientDisconnect() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 1) { [weak self] _, _, isComplete, error in
            guard let self, !self.readCancelled() else { return }
            if isComplete || error != nil {
                self.cancelRelay()
                return
            }
            self.monitorClientDisconnect()
        }
    }

    private func markCancelledAndRelease() {
        lock.lock()
        isCancelled = true
        selfRetain = nil
        let subToCancel = activeSubscription
        activeSubscription = nil
        lock.unlock()
        if let subToCancel {
            chunkCache.cancelSubscriber(chunkIndex: subToCancel.chunkIndex, id: subToCancel.id)
        }
        chunkCache.unregisterRelayAnchor(id: ObjectIdentifier(self))
    }

    func cancelRelay() {
        markCancelledAndRelease()
        connection.cancel()
    }

    private func readCancelled() -> Bool {
        lock.lock()
        let cancelled = isCancelled
        lock.unlock()
        return cancelled
    }

    private func clearActiveSubscription(chunkIndex: Int, id: UUID) {
        lock.lock()
        if let active = activeSubscription, active.chunkIndex == chunkIndex, active.id == id {
            activeSubscription = nil
        }
        lock.unlock()
    }

    private func sendNextChunk(at cursor: Int64) {
        guard !readCancelled() else { return }

        if cursor > rangeEnd {
            let trailing = enableMP4HEV1Patch ? mp4Patcher.flush() : Data()
            if !trailing.isEmpty {
                connection.send(content: trailing, completion: .contentProcessed { [weak self] sendError in
                    guard let self else { return }
                    if sendError != nil {
                        self.markCancelledAndRelease()
                        self.connection.cancel()
                        return
                    }
                    self.finishConnection()
                })
            } else {
                finishConnection()
            }
            return
        }

        let chunkSize64 = Int64(ProxyRouteChunkCache.chunkSize)
        let chunkIdx = Int(cursor / chunkSize64)
        let chunkStart = Int64(chunkIdx) * chunkSize64
        let sliceStart = Int(cursor - chunkStart)
        let wantedBytes = Int(min(rangeEnd - cursor + 1, chunkSize64 - Int64(sliceStart)))
        guard sliceStart >= 0, wantedBytes > 0 else {
            finishConnection()
            return
        }

        currentChunkBytesReceived = 0
        lock.lock()
        lastActiveCursor = cursor
        lock.unlock()
        if isPrimaryStreamRange {
            chunkCache.registerRelayAnchor(id: ObjectIdentifier(self), chunkIndex: chunkIdx)
            chunkCache.pruneOutOfWindowTasks(around: chunkIdx)
            if bytesDeliveredInRelay >= 65_536 || chunkCache.hasCachedChunk(chunkIdx) {
                didPrefetchChunkIndex = chunkIdx
                chunkCache.prefetchAhead(startingAfter: chunkIdx)
            }
        }

        let issuedSubID = UUID()
        _ = chunkCache.streamChunk(
            index: chunkIdx,
            offsetInChunk: sliceStart,
            maxBytes: wantedBytes,
            subscriberID: issuedSubID,
            deliveryQueue: sendQueue,
            onData: { [weak self] slice in
                guard let self, !self.readCancelled(), !slice.isEmpty else { return }
                if self.rangeStart == 0 && !self.didFinishMagicProbe && self.onUnsupportedContainer != nil {
                    let needed = max(0, 64 - self.magicProbeBuffer.count)
                    if needed > 0 {
                        self.magicProbeBuffer.append(slice.prefix(needed))
                    }
                    if self.magicProbeBuffer.count >= 8 {
                        self.didFinishMagicProbe = true
                        let detected = StreamContainerMagicProbe.detect(
                            prefix: self.magicProbeBuffer,
                            contentType: self.chunkCache.knownContentType
                        )
                        if !StreamContainerMagicProbe.isNativelyPlayableByAVPlayer(detected) {
                            let label = StreamContainerMagicProbe.displayName(for: detected)
                            self.onLog(true, "[proxy][probe] 并发分块检测到非原生封装/数据链接 (\(label))，已极速中止并通知切流")
                            self.cancelRelay()
                            self.onUnsupportedContainer?(label)
                            return
                        }
                    }
                }
                self.currentChunkBytesReceived += slice.count
                self.bytesDeliveredInRelay += Int64(slice.count)
                if self.isPrimaryStreamRange, self.didPrefetchChunkIndex != chunkIdx, self.bytesDeliveredInRelay >= 65_536 {
                    self.didPrefetchChunkIndex = chunkIdx
                    self.chunkCache.prefetchAhead(startingAfter: chunkIdx)
                }

                let outgoing = self.enableMP4HEV1Patch ? self.mp4Patcher.processChunk(slice) : slice
                guard !outgoing.isEmpty else { return }
                let outCount = outgoing.count
                LocalHTTPStreamProxy.shared.recordProxyBytes(outCount)
                self.inFlightSendBytes += outCount
                self.connection.send(content: outgoing, completion: .contentProcessed { [weak self] sendError in
                    guard let self else { return }
                    self.sendQueue.async {
                        guard !self.readCancelled() else { return }
                        if sendError != nil {
                            self.cancelRelay()
                            return
                        }
                        self.inFlightSendBytes = max(0, self.inFlightSendBytes - outCount)
                        if let resumeCursor = self.pendingResumeCursor, self.inFlightSendBytes <= 1 * 1024 * 1024 {
                            self.pendingResumeCursor = nil
                            self.sendNextChunk(at: resumeCursor)
                        }
                    }
                })
            },
            onComplete: { [weak self] result in
                guard let self, !self.readCancelled() else { return }
                self.clearActiveSubscription(chunkIndex: chunkIdx, id: issuedSubID)
                switch result {
                case .failure(let error):
                    let nsErr = error as NSError
                    if !(nsErr.domain == NSURLErrorDomain && nsErr.code == NSURLErrorCancelled) {
                        self.onLog(true, "[proxy][error] 并发分块直传终止 (#\(chunkIdx)): \(error.localizedDescription)")
                    }
                    self.cancelRelay()

                case .success:
                    let received = self.currentChunkBytesReceived
                    guard received >= wantedBytes else {
                        self.onLog(true, "[proxy][warn] 并发分块直传提前结束 (#\(chunkIdx)): received=\(received)/\(wantedBytes)")
                        self.cancelRelay()
                        return
                    }
                    let nextCursor = cursor + Int64(received)
                    if self.inFlightSendBytes > 2 * 1024 * 1024 {
                        self.pendingResumeCursor = nextCursor
                    } else {
                        self.sendNextChunk(at: nextCursor)
                    }
                }
            }
        )

        lock.lock()
        let cancelledNow = isCancelled
        if !cancelledNow {
            activeSubscription = (chunkIndex: chunkIdx, id: issuedSubID)
        }
        lock.unlock()
        if cancelledNow {
            chunkCache.cancelSubscriber(chunkIndex: chunkIdx, id: issuedSubID)
        }
    }

    private func finishConnection() {
        connection.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { [weak self] _ in
            guard let self else { return }
            self.markCancelledAndRelease()
            self.connection.cancel()
        })
    }
}
