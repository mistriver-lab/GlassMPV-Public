import Foundation
import Network

protocol CancellableProxyRelay: AnyObject, Sendable {
    func cancelRelay()
}

protocol ProxySessionTaskHandler: AnyObject, Sendable {
    func handleRedirect(newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void)
    func handleResponse(_ response: URLResponse, completionHandler: @escaping (URLSession.ResponseDisposition) -> Void)
    func handleData(_ data: Data)
    func handleCompletion(error: Error?)
}

final class ProxyUpstreamSessionPool: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    static let shared = ProxyUpstreamSessionPool()

    private let lock = NSLock()
    private var handlers: [Int: any ProxySessionTaskHandler] = [:]
    private var session: URLSession!

    private override init() {
        super.init()
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.timeoutIntervalForRequest = 12
        config.timeoutIntervalForResource = 1800
        config.httpMaximumConnectionsPerHost = 12
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        self.session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
    }

    func startTask(with request: URLRequest, handler: any ProxySessionTaskHandler) -> URLSessionDataTask {
        let task = session.dataTask(with: request)
        lock.lock()
        handlers[task.taskIdentifier] = handler
        lock.unlock()
        task.resume()
        return task
    }

    func removeTask(withIdentifier taskId: Int) {
        lock.lock()
        handlers.removeValue(forKey: taskId)
        lock.unlock()
    }

    private func handler(for task: URLSessionTask) -> (any ProxySessionTaskHandler)? {
        lock.lock()
        let found = handlers[task.taskIdentifier]
        lock.unlock()
        return found
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        if let handler = handler(for: task) {
            handler.handleRedirect(newRequest: request, completionHandler: completionHandler)
        } else {
            completionHandler(request)
        }
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        if let handler = handler(for: dataTask) {
            handler.handleResponse(response, completionHandler: completionHandler)
        } else {
            completionHandler(.cancel)
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        if !data.isEmpty {
            LocalHTTPStreamProxy.shared.recordNetworkDownloadBytes(data.count)
        }
        handler(for: dataTask)?.handleData(data)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        let handler = handlers.removeValue(forKey: task.taskIdentifier)
        lock.unlock()
        handler?.handleCompletion(error: error)
    }
}

final class UpstreamStreamRelay: ProxySessionTaskHandler, CancellableProxyRelay, @unchecked Sendable {
    private static let maxManifestBytes: Int = 4 * 1024 * 1024

    private let connection: NWConnection
    private let upstreamURL: URL
    private let headers: [String: String]
    private let rangeHeader: String?
    private let requestMethod: String
    private let upstreamHost: String
    private let enableMP4HEV1Patch: Bool
    private let isSubResource: Bool
    private let fallbackQuery: String?
    private weak var chunkCache: ProxyRouteChunkCache?
    private let hlsManifestRewriter: (@Sendable (String, URL) -> String)?
    private let onResponse: @Sendable (HTTPURLResponse) -> Void
    private let onLog: @Sendable (Bool, String) -> Void
    private let onUnsupportedContainer: (@Sendable (String) -> Void)?
    private let lock = NSLock()
    private let startTimestamp = CFAbsoluteTimeGetCurrent()
    private var dataTask: URLSessionDataTask?
    private var didFinish = false
    private var didSendHeaders = false
    private var subResourceRetryAttempt = 0
    private var shouldPatchMP4Stream = false
    private var mp4Patcher = MP4HEV1StreamPatcher()
    private var startsAtZeroOffset = false
    private var responseContentType: String?
    private var magicProbeBuffer = Data()
    private var didFinishMagicProbe = false
    private var isBufferingManifest = false
    private var manifestData = Data()
    private var manifestBaseURL: URL?
    private var manifestStatusCode: Int = 200
    private var manifestHeaderPacket: Data?
    private var inFlightBytes: Int = 0
    private var isUpstreamSuspended = false
    private let highWaterBytes: Int = 4 * 1024 * 1024
    private let lowWaterBytes: Int = 1 * 1024 * 1024

    init(
        connection: NWConnection,
        upstreamURL: URL,
        headers: [String: String],
        rangeHeader: String?,
        requestMethod: String = "GET",
        upstreamHost: String = "upstream",
        enableMP4HEV1Patch: Bool = true,
        isSubResource: Bool = false,
        fallbackQuery: String? = nil,
        chunkCache: ProxyRouteChunkCache? = nil,
        hlsManifestRewriter: (@Sendable (String, URL) -> String)? = nil,
        onResponse: @escaping @Sendable (HTTPURLResponse) -> Void,
        onLog: @escaping @Sendable (Bool, String) -> Void,
        onUnsupportedContainer: (@Sendable (String) -> Void)? = nil
    ) {
        self.connection = connection
        self.upstreamURL = upstreamURL
        self.headers = headers
        self.rangeHeader = rangeHeader
        self.requestMethod = requestMethod
        self.upstreamHost = upstreamHost
        self.enableMP4HEV1Patch = enableMP4HEV1Patch
        self.isSubResource = isSubResource
        self.fallbackQuery = fallbackQuery
        self.chunkCache = chunkCache
        self.hlsManifestRewriter = hlsManifestRewriter
        self.onResponse = onResponse
        self.onLog = onLog
        self.onUnsupportedContainer = onUnsupportedContainer
    }

    func cancelRelay() {
        cancelAll()
        connection.cancel()
    }

    func start(with request: URLRequest) {
        connection.stateUpdateHandler = { [weak self] state in
            if case .cancelled = state {
                self?.cancelAll()
            } else if case .failed = state {
                self?.cancelAll()
            }
        }
        let task = ProxyUpstreamSessionPool.shared.startTask(with: request, handler: self)
        lock.lock()
        if didFinish {
            lock.unlock()
            ProxyUpstreamSessionPool.shared.removeTask(withIdentifier: task.taskIdentifier)
            task.cancel()
            return
        }
        self.dataTask = task
        lock.unlock()
    }

    private func cancelAll() {
        lock.lock()
        let task = dataTask
        let wasSuspended = isUpstreamSuspended
        isUpstreamSuspended = false
        didFinish = true
        dataTask = nil
        lock.unlock()
        if let task {
            ProxyUpstreamSessionPool.shared.removeTask(withIdentifier: task.taskIdentifier)
            if wasSuspended {
                task.resume()
            }
            task.cancel()
        }
    }

    func handleRedirect(
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        var next = request
        for (k, v) in headers {
            next.setValue(v, forHTTPHeaderField: k)
        }
        if let rangeHeader {
            next.setValue(rangeHeader, forHTTPHeaderField: "Range")
        }
        completionHandler(next)
    }

    private func retrySubResourceOnce(failedStatus: Int, responseURL: URL?) {
        let baseTarget = responseURL ?? upstreamURL
        let retryURL = LocalHTTPStreamProxy.buildHLSSegmentRetryURL(
            originalURL: baseTarget,
            fallbackQuery: fallbackQuery
        )
        let targetURL = retryURL ?? baseTarget
        let strippedCookie = (retryURL == nil)

        var req = URLRequest(url: targetURL, timeoutInterval: 12)
        req.httpMethod = requestMethod
        for (k, v) in headers {
            if strippedCookie && k.caseInsensitiveCompare("Cookie") == .orderedSame {
                continue
            }
            req.setValue(v, forHTTPHeaderField: k)
        }
        if let rangeHeader {
            req.setValue(rangeHeader, forHTTPHeaderField: "Range")
        }

        lock.lock()
        guard !didFinish else {
            lock.unlock()
            return
        }
        let prevTask = dataTask
        dataTask = nil
        subResourceRetryAttempt = 1
        didSendHeaders = false
        isBufferingManifest = false
        manifestData.removeAll(keepingCapacity: false)
        manifestHeaderPacket = nil
        lock.unlock()

        if let prevTask {
            ProxyUpstreamSessionPool.shared.removeTask(withIdentifier: prevTask.taskIdentifier)
            prevTask.cancel()
        }

        onLog(true, "[proxy][retry] HLS分片 HTTP \(failedStatus) 自动重试 (appendQuery=\(retryURL != nil), stripCookie=\(strippedCookie))")
        LocalHTTPStreamProxy.shared.recordProxyRetry()
        let nextTask = ProxyUpstreamSessionPool.shared.startTask(with: req, handler: self)
        lock.lock()
        if didFinish {
            lock.unlock()
            ProxyUpstreamSessionPool.shared.removeTask(withIdentifier: nextTask.taskIdentifier)
            nextTask.cancel()
            return
        }
        self.dataTask = nextTask
        lock.unlock()
    }

    func handleResponse(
        _ response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        guard let http = response as? HTTPURLResponse else {
            completionHandler(.cancel)
            connection.cancel()
            return
        }
        if isSubResource && (http.statusCode == 400 || http.statusCode == 403) {
            lock.lock()
            let canRetry = !didFinish && subResourceRetryAttempt == 0
            if canRetry {
                subResourceRetryAttempt = 1
            }
            lock.unlock()
            if canRetry {
                completionHandler(.cancel)
                retrySubResourceOnce(failedStatus: http.statusCode, responseURL: http.url)
                return
            }
        }
        onResponse(http)
        let contentType = http.value(forHTTPHeaderField: "Content-Type") ?? "application/octet-stream"
        let ctLower = contentType.lowercased()
        let isMP4OrBinary = !ctLower.contains("mpegurl") && !ctLower.contains("text/")
        let contentRange = http.value(forHTTPHeaderField: "Content-Range") ?? ""
        let startsAtZero = (http.statusCode == 200) || contentRange.lowercased().hasPrefix("bytes 0-")
        let contentLengthVal = http.value(forHTTPHeaderField: "Content-Length").flatMap { Int64($0) }
        let expectedLen = contentLengthVal ?? http.expectedContentLength
        let parsedTotal = LocalHTTPStreamProxy.parseContentRangeTotalLength(contentRange)
            ?? (http.statusCode == 200 ? contentLengthVal : nil)
        if isMP4OrBinary, (200...299).contains(http.statusCode), let cache = chunkCache {
            cache.setKnownContentType(contentType)
            if let parsedTotal, parsedTotal >= 4 * 1024 * 1024 {
                cache.setKnownTotalLength(parsedTotal)
            }
        }

        var headerLines = ["HTTP/1.1 \(http.statusCode) \(HTTPURLResponse.localizedString(forStatusCode: http.statusCode))"]
        headerLines.append("Content-Type: \(contentType)")
        if let len = http.value(forHTTPHeaderField: "Content-Length") {
            headerLines.append("Content-Length: \(len)")
        }
        if let range = http.value(forHTTPHeaderField: "Content-Range") {
            headerLines.append("Content-Range: \(range)")
        }
        headerLines.append("Accept-Ranges: bytes")
        headerLines.append("Connection: close")
        let headPacket = Data((headerLines.joined(separator: "\r\n") + "\r\n\r\n").utf8)

        let totalOrExpected = parsedTotal ?? expectedLen
        let shouldBufferManifest = hlsManifestRewriter != nil
            && requestMethod != "HEAD"
            && (200...299).contains(http.statusCode)
            && !ctLower.contains("video/")
            && !ctLower.contains("audio/")
            && totalOrExpected <= Int64(Self.maxManifestBytes)

        lock.lock()
        startsAtZeroOffset = startsAtZero
        responseContentType = contentType
        magicProbeBuffer.removeAll(keepingCapacity: true)
        didFinishMagicProbe = false
        shouldPatchMP4Stream = enableMP4HEV1Patch && (200...299).contains(http.statusCode) && isMP4OrBinary
        if shouldPatchMP4Stream {
            mp4Patcher = MP4HEV1StreamPatcher(startsAtFileOffsetZero: startsAtZero)
        }
        if shouldBufferManifest {
            isBufferingManifest = true
            manifestData.removeAll(keepingCapacity: true)
            manifestBaseURL = http.url
            manifestStatusCode = http.statusCode
            manifestHeaderPacket = headPacket
            didSendHeaders = false
            lock.unlock()
            completionHandler(.allow)
            return
        }
        didSendHeaders = true
        lock.unlock()

        let elapsedMs = Int(((CFAbsoluteTimeGetCurrent() - startTimestamp) * 1000).rounded())
        let isImportant = http.statusCode >= 400
        LocalHTTPStreamProxy.shared.recordProxyStatus(http.statusCode)
        let rangeDesc = rangeHeader ?? "full"
        let pathSuffix = isImportant ? " path=...\(String((http.url?.path ?? "").suffix(48)))" : ""
        onLog(isImportant, "[proxy] \(requestMethod) \(upstreamHost) -> HTTP \(http.statusCode) (\(elapsedMs)ms, range=\(rangeDesc))\(pathSuffix)")

        connection.send(content: headPacket, completion: .contentProcessed { _ in })
        completionHandler(.allow)
    }

    private static func isLikelyTextManifestPrefix(_ data: Data) -> Bool? {
        var idx = data.startIndex
        if data.count >= 3,
           data[idx] == 0xEF,
           data[idx + 1] == 0xBB,
           data[idx + 2] == 0xBF {
            idx += 3
        }
        while idx < data.endIndex {
            let byte = data[idx]
            if byte == 0x20 || byte == 0x09 || byte == 0x0D || byte == 0x0A {
                idx += 1
                continue
            }
            return byte == 0x23
        }
        return nil
    }

    func handleData(_ data: Data) {
        guard !data.isEmpty else { return }
        var fallbackHeader: Data?
        var payloadToStream = data
        var taskToSuspend: URLSessionDataTask?

        lock.lock()
        guard !didFinish else {
            lock.unlock()
            return
        }
        if isBufferingManifest {
            manifestData.append(data)
            let looksLikeManifest = Self.isLikelyTextManifestPrefix(manifestData)
            if manifestData.count <= Self.maxManifestBytes && looksLikeManifest != false {
                lock.unlock()
                return
            }
            // 上游返回非 #EXTM3U 二进制流（如误标 HLS 的 fmp4/mp4），立即无缝退化为二进制透传
            isBufferingManifest = false
            didSendHeaders = true
            shouldPatchMP4Stream = enableMP4HEV1Patch
            mp4Patcher = MP4HEV1StreamPatcher(startsAtFileOffsetZero: rangeHeader == nil || rangeHeader?.lowercased().hasPrefix("bytes=0-") == true)
            fallbackHeader = manifestHeaderPacket
            manifestHeaderPacket = nil
            payloadToStream = manifestData
            manifestData.removeAll(keepingCapacity: false)
        }

        if startsAtZeroOffset && !isSubResource && requestMethod != "HEAD" && !didFinishMagicProbe && onUnsupportedContainer != nil {
            let needed = max(0, 64 - magicProbeBuffer.count)
            if needed > 0 {
                magicProbeBuffer.append(payloadToStream.prefix(needed))
            }
            if magicProbeBuffer.count >= 8 {
                didFinishMagicProbe = true
                let detected = StreamContainerMagicProbe.detect(prefix: magicProbeBuffer, contentType: responseContentType)
                if !StreamContainerMagicProbe.isNativelyPlayableByAVPlayer(detected) {
                    let label = StreamContainerMagicProbe.displayName(for: detected)
                    let cb = onUnsupportedContainer
                    lock.unlock()
                    onLog(true, "[proxy][probe] 检测到非原生封装/数据链接 (\(label))，已极速中止并通知切流")
                    cancelAll()
                    cb?(label)
                    return
                }
            }
        }

        let outgoing: Data
        if shouldPatchMP4Stream {
            outgoing = mp4Patcher.processChunk(payloadToStream)
        } else {
            outgoing = payloadToStream
        }
        let sentCount = outgoing.count
        if sentCount > 0 {
            inFlightBytes += sentCount
            if inFlightBytes >= highWaterBytes && !isUpstreamSuspended {
                isUpstreamSuspended = true
                taskToSuspend = dataTask
            }
        }
        lock.unlock()
        taskToSuspend?.suspend()

        if let fallbackHeader {
            let elapsedMs = Int(((CFAbsoluteTimeGetCurrent() - startTimestamp) * 1000).rounded())
            onLog(false, "[proxy] 流式混流探测为二进制流 \(upstreamHost) -> 切换直传 (\(elapsedMs)ms)")
            connection.send(content: fallbackHeader, completion: .contentProcessed { _ in })
        }
        guard sentCount > 0 else { return }
        LocalHTTPStreamProxy.shared.recordProxyBytes(sentCount)
        connection.send(content: outgoing, completion: .contentProcessed { [weak self] sendError in
            guard let self else { return }
            if sendError != nil {
                self.cancelAll()
                return
            }
            var taskToResume: URLSessionDataTask?
            self.lock.lock()
            self.inFlightBytes = max(0, self.inFlightBytes - sentCount)
            if self.inFlightBytes <= self.lowWaterBytes && self.isUpstreamSuspended && !self.didFinish {
                self.isUpstreamSuspended = false
                taskToResume = self.dataTask
            }
            self.lock.unlock()
            taskToResume?.resume()
        })
    }

    func handleCompletion(error: Error?) {
        lock.lock()
        let alreadyFinished = didFinish
        let sentHeaders = didSendHeaders
        let wasBufferingManifest = isBufferingManifest
        let rawManifestData = manifestData
        let baseURL = manifestBaseURL
        let statusCode = manifestStatusCode
        let savedHeaderPacket = manifestHeaderPacket
        isBufferingManifest = false
        manifestData.removeAll(keepingCapacity: false)
        manifestHeaderPacket = nil
        didFinish = true
        self.dataTask = nil
        let trailing = (!wasBufferingManifest && shouldPatchMP4Stream) ? mp4Patcher.flush() : Data()
        lock.unlock()
        guard !alreadyFinished else { return }

        if wasBufferingManifest {
            let elapsedMs = Int(((CFAbsoluteTimeGetCurrent() - startTimestamp) * 1000).rounded())
            if let error {
                let nsErr = error as NSError
                if !(nsErr.domain == NSURLErrorDomain && nsErr.code == NSURLErrorCancelled) {
                    onLog(true, "[proxy][error] HLS \(upstreamHost) 失败: \(nsErr.domain)(\(nsErr.code)) \(error.localizedDescription) (\(elapsedMs)ms)")
                }
                let status = LocalHTTPStreamProxy.httpErrorStatus(for: error)
                let body = Data(error.localizedDescription.utf8)
                let head = "HTTP/1.1 \(status)\r\nContent-Type: text/plain; charset=utf-8\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n"
                var packet = Data(head.utf8)
                packet.append(body)
                connection.send(content: packet, completion: .contentProcessed { [weak self] _ in
                    self?.connection.cancel()
                })
                return
            }
            if let rewriter = hlsManifestRewriter,
               let rawText = String(data: rawManifestData, encoding: .utf8),
               let resolvedBase = baseURL,
               Self.isLikelyTextManifestPrefix(rawManifestData) == true {
                onLog(false, "[proxy] HLS \(upstreamHost) -> HTTP \(statusCode) (\(elapsedMs)ms)")
                let rewritten = rewriter(rawText, resolvedBase)
                let outData = Data(rewritten.utf8)
                let head = "HTTP/1.1 200 OK\r\nContent-Type: application/vnd.apple.mpegurl; charset=utf-8\r\nContent-Length: \(outData.count)\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n"
                var packet = Data(head.utf8)
                packet.append(outData)
                connection.send(content: packet, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { [weak self] _ in
                    self?.connection.cancel()
                })
                return
            }
            var rawPacket = savedHeaderPacket ?? Data("HTTP/1.1 200 OK\r\nConnection: close\r\n\r\n".utf8)
            rawPacket.append(rawManifestData)
            connection.send(content: rawPacket, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { [weak self] _ in
                self?.connection.cancel()
            })
            return
        }

        if let error, !sentHeaders {
            let elapsedMs = Int(((CFAbsoluteTimeGetCurrent() - startTimestamp) * 1000).rounded())
            let nsErr = error as NSError
            if !(nsErr.domain == NSURLErrorDomain && nsErr.code == NSURLErrorCancelled) {
                onLog(true, "[proxy][error] \(upstreamHost) 请求失败: \(nsErr.domain)(\(nsErr.code)) \(error.localizedDescription) (\(elapsedMs)ms)")
            }
            let status = LocalHTTPStreamProxy.httpErrorStatus(for: error)
            let body = Data(error.localizedDescription.utf8)
            let head = "HTTP/1.1 \(status)\r\nContent-Type: text/plain; charset=utf-8\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n"
            var packet = Data(head.utf8)
            packet.append(body)
            connection.send(content: packet, completion: .contentProcessed { [weak self] _ in
                self?.connection.cancel()
            })
            return
        }

        if let error {
            let elapsedMs = Int(((CFAbsoluteTimeGetCurrent() - startTimestamp) * 1000).rounded())
            let nsErr = error as NSError
            if !(nsErr.domain == NSURLErrorDomain && nsErr.code == NSURLErrorCancelled) {
                onLog(true, "[proxy][warn] \(upstreamHost) 传输中断: \(nsErr.domain)(\(nsErr.code)) \(error.localizedDescription) (\(elapsedMs)ms)")
            }
        }

        if !trailing.isEmpty {
            connection.send(content: trailing, completion: .contentProcessed { _ in })
        }
        connection.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { [weak self] _ in
            self?.connection.cancel()
        })
    }
}

final class ChunkStreamSubscriber: @unchecked Sendable {
    let id: UUID
    var cursorOffset: Int
    let maxEndOffset: Int
    var isFinished: Bool = false
    let deliveryQueue: DispatchQueue
    let onData: @Sendable (Data) -> Void
    let onComplete: @Sendable (Result<Void, Error>) -> Void

    init(
        id: UUID = UUID(),
        cursorOffset: Int,
        maxEndOffset: Int,
        deliveryQueue: DispatchQueue,
        onData: @escaping @Sendable (Data) -> Void,
        onComplete: @escaping @Sendable (Result<Void, Error>) -> Void
    ) {
        self.id = id
        self.cursorOffset = cursorOffset
        self.maxEndOffset = maxEndOffset
        self.deliveryQueue = deliveryQueue
        self.onData = onData
        self.onComplete = onComplete
    }
}

final class UpstreamChunkFetchTask: ProxySessionTaskHandler, @unchecked Sendable {
    private let headers: [String: String]
    private let rangeHeader: String
    private let expectRangeStart: Int64
    private let expectedSize: Int
    private let onCookieResponse: @Sendable (HTTPURLResponse) -> Void
    private let onComplete: @Sendable (Result<Data, Error>) -> Void
    private let lock = NSLock()
    private var dataTask: URLSessionDataTask?
    private var buffer = Data()
    private var subscribers: [ChunkStreamSubscriber] = []
    private var statusCode: Int = 0
    private var didComplete = false
    private var terminalError: Error?

    init(
        headers: [String: String],
        rangeHeader: String,
        expectRangeStart: Int64,
        expectedSize: Int,
        onCookieResponse: @escaping @Sendable (HTTPURLResponse) -> Void,
        onComplete: @escaping @Sendable (Result<Data, Error>) -> Void
    ) {
        self.headers = headers
        self.rangeHeader = rangeHeader
        self.expectRangeStart = expectRangeStart
        self.expectedSize = max(0, expectedSize)
        self.onCookieResponse = onCookieResponse
        self.onComplete = onComplete
        if expectedSize > 0 {
            self.buffer.reserveCapacity(expectedSize)
        }
    }

    func start(with request: URLRequest) {
        let task = ProxyUpstreamSessionPool.shared.startTask(with: request, handler: self)
        lock.lock()
        if didComplete {
            lock.unlock()
            ProxyUpstreamSessionPool.shared.removeTask(withIdentifier: task.taskIdentifier)
            task.cancel()
            return
        }
        self.dataTask = task
        lock.unlock()
    }

    func attachSubscriber(_ subscriber: ChunkStreamSubscriber) {
        lock.lock()
        defer { lock.unlock() }
        guard !subscriber.isFinished else { return }
        if didComplete {
            if let terminalError {
                subscriber.isFinished = true
                let doneCB = subscriber.onComplete
                subscriber.deliveryQueue.async {
                    doneCB(.failure(terminalError))
                }
                return
            }
            enqueueSliceIfNeededLocked(for: subscriber, upTo: buffer.count)
            if !subscriber.isFinished {
                subscriber.isFinished = true
                let doneCB = subscriber.onComplete
                subscriber.deliveryQueue.async {
                    doneCB(.success(()))
                }
            }
            return
        }
        enqueueSliceIfNeededLocked(for: subscriber, upTo: buffer.count)
        if !subscriber.isFinished {
            subscribers.append(subscriber)
        }
    }

    func detachSubscriber(id: UUID) {
        lock.lock()
        if let idx = subscribers.firstIndex(where: { $0.id == id }) {
            subscribers[idx].isFinished = true
            subscribers.remove(at: idx)
        }
        lock.unlock()
    }

    private func enqueueSliceIfNeededLocked(for subscriber: ChunkStreamSubscriber, upTo availableEnd: Int) {
        let targetEnd = min(availableEnd, subscriber.maxEndOffset)
        if targetEnd > subscriber.cursorOffset {
            let slice = buffer.subdata(in: subscriber.cursorOffset..<targetEnd)
            subscriber.cursorOffset = targetEnd
            let dataCB = subscriber.onData
            subscriber.deliveryQueue.async {
                dataCB(slice)
            }
        }
        if subscriber.cursorOffset >= subscriber.maxEndOffset && !subscriber.isFinished {
            subscriber.isFinished = true
            let doneCB = subscriber.onComplete
            subscriber.deliveryQueue.async {
                doneCB(.success(()))
            }
        }
    }

    func cancel() {
        lock.lock()
        guard !didComplete else {
            lock.unlock()
            return
        }
        didComplete = true
        let cancelErr = URLError(.cancelled)
        terminalError = cancelErr
        let task = dataTask
        dataTask = nil
        subscribers.removeAll()
        buffer.removeAll(keepingCapacity: false)
        lock.unlock()
        if let task {
            ProxyUpstreamSessionPool.shared.removeTask(withIdentifier: task.taskIdentifier)
            task.cancel()
        }
        onComplete(.failure(cancelErr))
    }

    func handleRedirect(
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        var next = request
        for (k, v) in headers {
            next.setValue(v, forHTTPHeaderField: k)
        }
        next.setValue(rangeHeader, forHTTPHeaderField: "Range")
        completionHandler(next)
    }

    func handleResponse(
        _ response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        guard let http = response as? HTTPURLResponse else {
            completionHandler(.cancel)
            finish(with: .failure(URLError(.badServerResponse)))
            return
        }
        onCookieResponse(http)
        LocalHTTPStreamProxy.shared.recordProxyStatus(http.statusCode)
        lock.lock()
        statusCode = http.statusCode
        lock.unlock()
        guard (200...299).contains(http.statusCode) else {
            completionHandler(.cancel)
            finish(with: .failure(NSError(domain: "GlassMPV.LocalProxy", code: http.statusCode, userInfo: [
                NSLocalizedDescriptionKey: "分块拉取 HTTP \(http.statusCode)"
            ])))
            return
        }
        if http.statusCode == 200 && (expectRangeStart > 0 || http.expectedContentLength <= 0 || http.expectedContentLength > Int64(ProxyRouteChunkCache.chunkSize) * 2) {
            completionHandler(.cancel)
            finish(with: .failure(NSError(domain: "GlassMPV.LocalProxy", code: -416, userInfo: [
                NSLocalizedDescriptionKey: "上游忽略 Range 返回完整 200"
            ])))
            return
        }
        completionHandler(.allow)
    }

    func handleData(_ data: Data) {
        guard !data.isEmpty else { return }
        lock.lock()
        guard !didComplete else {
            lock.unlock()
            return
        }
        buffer.append(data)
        let currentLen = buffer.count
        var i = 0
        while i < subscribers.count {
            let sub = subscribers[i]
            if sub.isFinished {
                subscribers.remove(at: i)
                continue
            }
            enqueueSliceIfNeededLocked(for: sub, upTo: currentLen)
            if sub.isFinished {
                subscribers.remove(at: i)
            } else {
                i += 1
            }
        }
        lock.unlock()
    }

    func handleCompletion(error: Error?) {
        if let error {
            finish(with: .failure(error))
            return
        }
        lock.lock()
        let out = buffer
        let code = statusCode
        lock.unlock()
        guard (200...299).contains(code) else {
            finish(with: .failure(URLError(.badServerResponse)))
            return
        }
        if expectedSize > 0 && out.count < expectedSize {
            finish(with: .failure(URLError(.networkConnectionLost)))
            return
        }
        finish(with: .success(out))
    }

    private func finish(with result: Result<Data, Error>) {
        lock.lock()
        guard !didComplete else {
            lock.unlock()
            return
        }
        didComplete = true
        dataTask = nil
        let activeSubs = subscribers
        subscribers.removeAll()
        switch result {
        case .success(let out):
            for sub in activeSubs where !sub.isFinished {
                enqueueSliceIfNeededLocked(for: sub, upTo: out.count)
                if !sub.isFinished {
                    sub.isFinished = true
                    let doneCB = sub.onComplete
                    sub.deliveryQueue.async {
                        doneCB(.success(()))
                    }
                }
            }
        case .failure(let err):
            terminalError = err
            buffer.removeAll(keepingCapacity: false)
        }
        lock.unlock()
        onComplete(result)
    }
}

final class ProxyRouteChunkCache: @unchecked Sendable {
    static let chunkSize: Int = 2 * 1024 * 1024
    static let maxCachedChunks: Int = 24
    static let prefetchAheadCount: Int = 14
    static let maxConcurrentPrefetchTasks: Int = 6

    private let upstreamURL: URL
    private let onCookieResponse: @Sendable (HTTPURLResponse) -> Void
    private let onLog: @Sendable (Bool, String) -> Void
    private let lock = NSLock()
    private var headers: [String: String]
    private var knownTotalLengthStorage: Int64?
    private var knownContentTypeStorage: String?
    private var chunks: [Int: Data] = [:]
    private var lruOrder: [Int] = []
    private var inFlightWaiters: [Int: [@Sendable (Result<Data, Error>) -> Void]] = [:]
    private var inFlightSubscribers: [Int: [ChunkStreamSubscriber]] = [:]
    private var prefetchOnlyIndices: Set<Int> = []
    private var activeTasks: [Int: UpstreamChunkFetchTask] = [:]
    private var lastPrefetchAnchorChunk: Int = -1
    private var isInvalidated = false

    init(
        upstreamURL: URL,
        headers: [String: String],
        onCookieResponse: @escaping @Sendable (HTTPURLResponse) -> Void,
        onLog: @escaping @Sendable (Bool, String) -> Void
    ) {
        self.upstreamURL = upstreamURL
        self.headers = headers
        self.onCookieResponse = onCookieResponse
        self.onLog = onLog
    }

    var knownTotalLength: Int64? {
        lock.lock()
        let total = knownTotalLengthStorage
        lock.unlock()
        return total
    }

    var knownContentType: String? {
        lock.lock()
        let ct = knownContentTypeStorage
        lock.unlock()
        return ct
    }

    func setKnownTotalLength(_ total: Int64) {
        guard total > 0 else { return }
        lock.lock()
        knownTotalLengthStorage = total
        lock.unlock()
    }

    func setKnownContentType(_ contentType: String) {
        guard !contentType.isEmpty else { return }
        lock.lock()
        knownContentTypeStorage = contentType
        lock.unlock()
    }

    func updateHeaders(_ newHeaders: [String: String]) {
        lock.lock()
        headers = newHeaders
        lock.unlock()
    }

    func hasCachedChunk(_ index: Int) -> Bool {
        lock.lock()
        let hit = (chunks[index] != nil)
        lock.unlock()
        return hit
    }

    func invalidate() {
        lock.lock()
        isInvalidated = true
        let tasksToCancel = Array(activeTasks.values)
        activeTasks.removeAll()
        let pendingGroups = Array(inFlightWaiters.values)
        inFlightWaiters.removeAll()
        let pendingSubGroups = Array(inFlightSubscribers.values)
        inFlightSubscribers.removeAll()
        prefetchOnlyIndices.removeAll()
        chunks.removeAll()
        lruOrder.removeAll()
        lock.unlock()

        for task in tasksToCancel {
            task.cancel()
        }
        let err = URLError(.cancelled)
        for group in pendingGroups {
            for waiter in group {
                waiter(.failure(err))
            }
        }
        for group in pendingSubGroups {
            for sub in group where !sub.isFinished {
                sub.isFinished = true
                let doneCB = sub.onComplete
                sub.deliveryQueue.async {
                    doneCB(.failure(err))
                }
            }
        }
    }

    func pruneOutOfWindowTasks(around centerChunk: Int) {
        let minKeep = centerChunk - 1
        let maxKeep = centerChunk + Self.prefetchAheadCount + 1
        let minCachedKeep = centerChunk - 4
        lock.lock()
        var staleTasks: [UpstreamChunkFetchTask] = []
        for idx in prefetchOnlyIndices where idx < minKeep || idx > maxKeep {
            let hasWaiters = !(inFlightWaiters[idx]?.isEmpty ?? true)
            let hasSubs = !(inFlightSubscribers[idx]?.isEmpty ?? true)
            if !hasWaiters && !hasSubs {
                prefetchOnlyIndices.remove(idx)
                if let task = activeTasks.removeValue(forKey: idx) {
                    staleTasks.append(task)
                }
            }
        }
        if chunks.count > 12 {
            let staleChunks = lruOrder.filter { $0 > 0 && $0 < minCachedKeep }
            for victim in staleChunks {
                chunks.removeValue(forKey: victim)
            }
            if !staleChunks.isEmpty {
                let staleSet = Set(staleChunks)
                lruOrder.removeAll { staleSet.contains($0) }
            }
        }
        lock.unlock()
        for task in staleTasks {
            task.cancel()
        }
    }

    func prefetchAhead(startingAfter chunkIndex: Int) {
        lock.lock()
        guard !isInvalidated, let totalLen = knownTotalLengthStorage else {
            lock.unlock()
            return
        }
        lastPrefetchAnchorChunk = chunkIndex
        let activePrefetchCount = prefetchOnlyIndices.reduce(into: 0) { count, idx in
            if activeTasks[idx] != nil {
                count += 1
            }
        }
        let availableSlots = max(0, Self.maxConcurrentPrefetchTasks - activePrefetchCount)
        guard availableSlots > 0 else {
            lock.unlock()
            return
        }
        var toFetch: [(index: Int, total: Int64)] = []
        toFetch.reserveCapacity(availableSlots)
        for offset in 1...Self.prefetchAheadCount {
            let idx = chunkIndex + offset
            guard idx >= 0, Int64(idx) * Int64(Self.chunkSize) < totalLen else { break }
            let alreadyDownloading = (activeTasks[idx] != nil || inFlightWaiters[idx] != nil || !(inFlightSubscribers[idx]?.isEmpty ?? true))
            if chunks[idx] == nil && !alreadyDownloading {
                prefetchOnlyIndices.insert(idx)
                toFetch.append((idx, totalLen))
                if toFetch.count >= availableSlots {
                    break
                }
            }
        }
        lock.unlock()

        for item in toFetch {
            launchFetchTask(chunkIndex: item.index, totalLength: item.total, attempt: 0)
        }
    }

    func streamChunk(
        index chunkIndex: Int,
        offsetInChunk: Int,
        maxBytes: Int,
        subscriberID: UUID = UUID(),
        deliveryQueue: DispatchQueue,
        onData: @escaping @Sendable (Data) -> Void,
        onComplete: @escaping @Sendable (Result<Void, Error>) -> Void
    ) -> UUID {
        let sub = ChunkStreamSubscriber(
            id: subscriberID,
            cursorOffset: offsetInChunk,
            maxEndOffset: offsetInChunk + maxBytes,
            deliveryQueue: deliveryQueue,
            onData: onData,
            onComplete: onComplete
        )

        lock.lock()
        if isInvalidated {
            lock.unlock()
            sub.isFinished = true
            deliveryQueue.async {
                onComplete(.failure(URLError(.cancelled)))
            }
            return sub.id
        }
        if let cached = chunks[chunkIndex] {
            if chunkIndex != 0 {
                lruOrder.removeAll { $0 == chunkIndex }
                lruOrder.append(chunkIndex)
            }
            lock.unlock()
            LocalHTTPStreamProxy.shared.recordProxyCacheHit(true)
            let clampedStart = max(0, min(cached.count, offsetInChunk))
            let clampedEnd = max(clampedStart, min(cached.count, offsetInChunk + maxBytes))
            let slice = (clampedEnd > clampedStart) ? cached.subdata(in: clampedStart..<clampedEnd) : Data()
            sub.isFinished = true
            deliveryQueue.async {
                if !slice.isEmpty {
                    onData(slice)
                }
                onComplete(.success(()))
            }
            return sub.id
        }
        guard let totalLen = knownTotalLengthStorage else {
            lock.unlock()
            sub.isFinished = true
            deliveryQueue.async {
                onComplete(.failure(URLError(.resourceUnavailable)))
            }
            return sub.id
        }
        let chunkStart = Int64(chunkIndex) * Int64(Self.chunkSize)
        guard chunkIndex >= 0, chunkStart < totalLen else {
            lock.unlock()
            sub.isFinished = true
            deliveryQueue.async {
                onComplete(.failure(URLError(.dataLengthExceedsMaximum)))
            }
            return sub.id
        }
        LocalHTTPStreamProxy.shared.recordProxyCacheHit(false)

        prefetchOnlyIndices.remove(chunkIndex)
        inFlightSubscribers[chunkIndex, default: []].append(sub)
        if let existingTask = activeTasks[chunkIndex] {
            lock.unlock()
            existingTask.attachSubscriber(sub)
            return sub.id
        }
        lock.unlock()

        _ = launchFetchTask(chunkIndex: chunkIndex, totalLength: totalLen, attempt: 0, initialSubscribers: [sub])
        return sub.id
    }

    func cancelSubscriber(chunkIndex: Int, id: UUID) {
        lock.lock()
        if var list = inFlightSubscribers[chunkIndex] {
            if let idx = list.firstIndex(where: { $0.id == id }) {
                list[idx].isFinished = true
                list.remove(at: idx)
            }
            if list.isEmpty {
                inFlightSubscribers.removeValue(forKey: chunkIndex)
            } else {
                inFlightSubscribers[chunkIndex] = list
            }
        }
        let task = activeTasks[chunkIndex]
        lock.unlock()
        task?.detachSubscriber(id: id)
    }

    func fetchChunk(
        index chunkIndex: Int,
        completion: @escaping @Sendable (Result<Data, Error>) -> Void
    ) {
        lock.lock()
        if isInvalidated {
            lock.unlock()
            completion(.failure(URLError(.cancelled)))
            return
        }
        if let cached = chunks[chunkIndex] {
            if chunkIndex != 0 {
                lruOrder.removeAll { $0 == chunkIndex }
                lruOrder.append(chunkIndex)
            }
            lock.unlock()
            LocalHTTPStreamProxy.shared.recordProxyCacheHit(true)
            completion(.success(cached))
            return
        }
        prefetchOnlyIndices.remove(chunkIndex)
        if var waiters = inFlightWaiters[chunkIndex] {
            waiters.append(completion)
            inFlightWaiters[chunkIndex] = waiters
            lock.unlock()
            return
        }
        guard let totalLen = knownTotalLengthStorage else {
            lock.unlock()
            completion(.failure(URLError(.resourceUnavailable)))
            return
        }
        let chunkStart = Int64(chunkIndex) * Int64(Self.chunkSize)
        guard chunkIndex >= 0, chunkStart < totalLen else {
            lock.unlock()
            completion(.failure(URLError(.dataLengthExceedsMaximum)))
            return
        }
        inFlightWaiters[chunkIndex] = [completion]
        let hasActiveTask = (activeTasks[chunkIndex] != nil)
        lock.unlock()

        if !hasActiveTask {
            _ = launchFetchTask(chunkIndex: chunkIndex, totalLength: totalLen, attempt: 0)
        }
    }

    @discardableResult
    private func launchFetchTask(
        chunkIndex: Int,
        totalLength: Int64,
        attempt: Int,
        initialSubscribers: [ChunkStreamSubscriber] = []
    ) -> UpstreamChunkFetchTask? {
        let chunkStart = Int64(chunkIndex) * Int64(Self.chunkSize)
        let chunkEnd = min(totalLength - 1, chunkStart + Int64(Self.chunkSize) - 1)
        let expectedBytes = Int(chunkEnd - chunkStart + 1)
        let rangeHeader = "bytes=\(chunkStart)-\(chunkEnd)"

        lock.lock()
        guard !isInvalidated else {
            let waiters = inFlightWaiters.removeValue(forKey: chunkIndex) ?? []
            let subs = inFlightSubscribers.removeValue(forKey: chunkIndex) ?? []
            prefetchOnlyIndices.remove(chunkIndex)
            activeTasks.removeValue(forKey: chunkIndex)
            lock.unlock()
            for waiter in waiters {
                waiter(.failure(URLError(.cancelled)))
            }
            for sub in subs where !sub.isFinished {
                sub.isFinished = true
                let doneCB = sub.onComplete
                sub.deliveryQueue.async {
                    doneCB(.failure(URLError(.cancelled)))
                }
            }
            return nil
        }
        let currentHeaders = headers
        lock.unlock()

        var req = URLRequest(url: upstreamURL, timeoutInterval: 8)
        req.httpMethod = "GET"
        for (k, v) in currentHeaders {
            req.setValue(v, forHTTPHeaderField: k)
        }
        req.setValue(rangeHeader, forHTTPHeaderField: "Range")

        let fetchTask = UpstreamChunkFetchTask(
            headers: currentHeaders,
            rangeHeader: rangeHeader,
            expectRangeStart: chunkStart,
            expectedSize: expectedBytes,
            onCookieResponse: onCookieResponse
        ) { [weak self] result in
            self?.handleFetchFinished(chunkIndex: chunkIndex, totalLength: totalLength, attempt: attempt, result: result)
        }
        for sub in initialSubscribers where !sub.isFinished {
            fetchTask.attachSubscriber(sub)
        }
        lock.lock()
        guard !isInvalidated else {
            let waiters = inFlightWaiters.removeValue(forKey: chunkIndex) ?? []
            let subs = inFlightSubscribers.removeValue(forKey: chunkIndex) ?? []
            prefetchOnlyIndices.remove(chunkIndex)
            activeTasks.removeValue(forKey: chunkIndex)
            lock.unlock()
            for waiter in waiters {
                waiter(.failure(URLError(.cancelled)))
            }
            for sub in subs where !sub.isFinished {
                sub.isFinished = true
                let doneCB = sub.onComplete
                sub.deliveryQueue.async {
                    doneCB(.failure(URLError(.cancelled)))
                }
            }
            return nil
        }
        activeTasks[chunkIndex] = fetchTask
        lock.unlock()
        fetchTask.start(with: req)
        return fetchTask
    }

    private func handleFetchFinished(
        chunkIndex: Int,
        totalLength: Int64,
        attempt: Int,
        result: Result<Data, Error>
    ) {
        switch result {
        case .success(let data):
            lock.lock()
            let invalidated = isInvalidated
            prefetchOnlyIndices.remove(chunkIndex)
            let waiters = inFlightWaiters.removeValue(forKey: chunkIndex) ?? []
            inFlightSubscribers.removeValue(forKey: chunkIndex)
            activeTasks.removeValue(forKey: chunkIndex)
            if !invalidated {
                chunks[chunkIndex] = data
                if chunkIndex != 0 {
                    lruOrder.removeAll { $0 == chunkIndex }
                    lruOrder.append(chunkIndex)
                }
                while chunks.count > Self.maxCachedChunks, let victim = lruOrder.first {
                    lruOrder.removeFirst()
                    chunks.removeValue(forKey: victim)
                }
            }
            let anchor = (!invalidated && lastPrefetchAnchorChunk >= 0) ? lastPrefetchAnchorChunk : nil
            lock.unlock()
            let finalResult: Result<Data, Error> = invalidated ? .failure(URLError(.cancelled)) : .success(data)
            for waiter in waiters {
                waiter(finalResult)
            }
            if let anchor {
                prefetchAhead(startingAfter: anchor)
            }

        case .failure(let error):
            let nsErr = error as NSError
            let isCancelled = (nsErr.domain == NSURLErrorDomain && nsErr.code == NSURLErrorCancelled)
            lock.lock()
            let hasActiveSubs = !(inFlightSubscribers[chunkIndex]?.filter { !$0.isFinished }.isEmpty ?? true)
            let hasActiveWaiters = (inFlightWaiters[chunkIndex] != nil)
            let canRetry = !isInvalidated && !isCancelled && attempt < 2 && (hasActiveSubs || hasActiveWaiters)
            if !canRetry {
                prefetchOnlyIndices.remove(chunkIndex)
                let waiters = inFlightWaiters.removeValue(forKey: chunkIndex) ?? []
                let subs = inFlightSubscribers.removeValue(forKey: chunkIndex) ?? []
                activeTasks.removeValue(forKey: chunkIndex)
                lock.unlock()
                if !isCancelled && (hasActiveSubs || hasActiveWaiters) {
                    onLog(true, "[proxy][error] 并发分块 #\(chunkIndex) 失败: \(error.localizedDescription)")
                }
                for waiter in waiters {
                    waiter(.failure(error))
                }
                for sub in subs where !sub.isFinished {
                    sub.isFinished = true
                    let doneCB = sub.onComplete
                    sub.deliveryQueue.async {
                        doneCB(.failure(error))
                    }
                }
                return
            }
            let survivingSubs = (inFlightSubscribers[chunkIndex] ?? []).filter { !$0.isFinished }
            inFlightSubscribers[chunkIndex] = survivingSubs.isEmpty ? nil : survivingSubs
            lock.unlock()
            onLog(true, "[proxy][retry] 并发分块 #\(chunkIndex) 自动重试 (第\(attempt + 1)次): \(error.localizedDescription)")
            _ = launchFetchTask(chunkIndex: chunkIndex, totalLength: totalLength, attempt: attempt + 1, initialSubscribers: survivingSubs)
        }
    }
}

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

    // 仅允许在 serial `sendQueue` 访问以下传输状态
    private var mp4Patcher: MP4HEV1StreamPatcher
    private var magicProbeBuffer = Data()
    private var didFinishMagicProbe = false
    private var bytesDeliveredInRelay: Int64 = 0
    private var didPrefetchChunkIndex: Int = -1
    private var currentChunkBytesReceived: Int = 0
    private var inFlightSendBytes: Int = 0
    private var pendingResumeCursor: Int64?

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
        self.mp4Patcher = MP4HEV1StreamPatcher(startsAtFileOffsetZero: rangeStart == 0)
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
        chunkCache.pruneOutOfWindowTasks(around: chunkIdx)
        if bytesDeliveredInRelay >= 65_536 || chunkCache.hasCachedChunk(chunkIdx) {
            didPrefetchChunkIndex = chunkIdx
            chunkCache.prefetchAhead(startingAfter: chunkIdx)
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
                if self.didPrefetchChunkIndex != chunkIdx && self.bytesDeliveredInRelay >= 65_536 {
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
