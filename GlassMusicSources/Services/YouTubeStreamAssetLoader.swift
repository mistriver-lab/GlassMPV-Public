import AVFoundation
import Foundation
import UniformTypeIdentifiers

// MARK: - Shared Asset Loader Cancellation Protocol

protocol AudioStreamAssetLoader: AnyObject, Sendable {
    func cancelAll()
    var hasActiveTransfer: Bool { get }
}

extension AudioStreamAssetLoader {
    var hasActiveTransfer: Bool { false }
}

// MARK: - Native AVAssetResourceLoaderDelegate for YouTube GoogleVideo Streams
//
// Why this eliminates `-1005` (NSURLErrorNetworkConnectionLost) & 5s buffer timeouts on iOS:
//  * Direct `AVURLAsset` uses CoreMedia `FigHTTP`, which aggressively upgrades `googlevideo.com`
//    to HTTP/3 (QUIC) via `Alt-Svc` and reuses stale keep-alive sockets across proxy tunnels —
//    causing immediate `-1005` TCP/QUIC resets on ~70% of tracks behind JP/overseas proxies.
//  * Routing non-HLS YouTube streams through `URLSession` with `assumesHTTP3Capable = false`
//    and an ephemeral configuration forces clean TCP/TLS transport, and transparently retries
//    transient `-1005` / `-1001` drops at the exact byte offset (`requestedOffset + receivedBytes`)
//    on a fresh `URLSession` without ever failing the `AVPlayerItem`.

private final class YouTubeWeakSessionProxy: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    weak var owner: YouTubeStreamAssetLoader?

    init(owner: YouTubeStreamAssetLoader) {
        self.owner = owner
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        guard let owner else {
            completionHandler(.cancel)
            return
        }
        owner.urlSession(session, dataTask: dataTask, didReceive: response, completionHandler: completionHandler)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        owner?.urlSession(session, dataTask: dataTask, didReceive: data)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        owner?.urlSession(session, task: task, didCompleteWithError: error)
    }
}

final class YouTubeStreamAssetLoader: NSObject, AVAssetResourceLoaderDelegate, URLSessionDataDelegate, AudioStreamAssetLoader, @unchecked Sendable {
    static let customScheme = "gm-yt-media"
    static let maxTransientRetriesPerRequest = 2

    private struct ActiveRequest {
        let loadingRequest: AVAssetResourceLoadingRequest
        let rangeStart: Int64
        let rangeEnd: Int64? // nil means open-ended `bytes=start-`
        var receivedBytes: Int64 = 0
        var retryCount: Int = 0
        var task: URLSessionDataTask?
    }

    let queue = DispatchQueue(label: "com.glassmusic.yt-stream-loader")
    private let originURL: URL
    private let headers: [String: String]
    private var session: URLSession!
    private var retiredSessions: [URLSession] = []
    private var activeByTaskID: [Int: ObjectIdentifier] = [:]
    private var activeByRequestID: [ObjectIdentifier: ActiveRequest] = [:]
    private var cachedTotalLength: Int64?
    private var isCancelled = false
    private let transferLock = NSLock()
    private var totalReceivedBytes: Int64 = 0
    private var didLogFirstChunk = false
    private var lastHTTPStatusCode: Int?

    var hasActiveTransfer: Bool {
        transferLock.lock()
        defer { transferLock.unlock() }
        return totalReceivedBytes > 0
    }

    var transferSummary: String {
        transferLock.lock()
        defer { transferLock.unlock() }
        let status = lastHTTPStatusCode.map { "HTTP \($0)" } ?? "no-resp"
        return "\(status), rx=\(totalReceivedBytes)B"
    }

    static func shouldProxy(_ resolved: ResolvedAudio) -> Bool {
        resolved.source == .youtube && resolved.format != .hls
    }

    static func resolvedContentTypeIdentifier(for url: URL, responseMIMEType: String?) -> String {
        let mime = (responseMIMEType ?? "").lowercased()
        let lowerURL = url.absoluteString.lowercased()
        if mime.contains("audio/mp4")
            || lowerURL.contains("mime=audio%2fmp4")
            || lowerURL.contains("mime=audio/mp4")
            || lowerURL.contains("itag=140")
            || lowerURL.contains("itag=141") {
            return UTType.mpeg4Audio.identifier
        }
        return UTType.mpeg4Movie.identifier
    }

    static func sanitizedHeaders(from raw: [String: String]) -> [String: String] {
        var out: [String: String] = [:]
        for (k, v) in raw {
            let lower = k.lowercased()
            // Ordinary <video src> requests do not send Origin; some googlevideo edges reset on unexpected Origin.
            if lower == "origin" || lower == "host" || lower == "range" { continue }
            out[k] = v
        }
        if out.keys.first(where: { $0.lowercased() == "referer" }) == nil {
            out["Referer"] = "https://m.youtube.com/"
        }
        return out
    }

    static func isRetryableTransportError(_ error: Error) -> Bool {
        let ns = error as NSError
        if ns.domain == NSURLErrorDomain {
            switch ns.code {
            case NSURLErrorNetworkConnectionLost, NSURLErrorTimedOut, NSURLErrorCannotConnectToHost:
                return true
            default:
                return false
            }
        }
        if let underlying = ns.userInfo[NSUnderlyingErrorKey] as? Error {
            return isRetryableTransportError(underlying)
        }
        return false
    }

    static func makeAsset(for url: URL, headers: [String: String]) -> (asset: AVURLAsset, loader: YouTubeStreamAssetLoader)? {
        guard var comps = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        comps.scheme = customScheme
        guard let proxyURL = comps.url else { return nil }
        let loader = YouTubeStreamAssetLoader(originURL: url, headers: sanitizedHeaders(from: headers))
        let asset = AVURLAsset(url: proxyURL)
        asset.resourceLoader.setDelegate(loader, queue: loader.queue)
        return (asset, loader)
    }

    init(originURL: URL, headers: [String: String]) {
        self.originURL = originURL
        self.headers = headers
        super.init()
        self.session = makeFreshSession()
    }

    deinit {
        session?.invalidateAndCancel()
        for old in retiredSessions {
            old.invalidateAndCancel()
        }
    }

    private func makeFreshSession() -> URLSession {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 12
        cfg.timeoutIntervalForResource = 60
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        cfg.urlCache = nil
        cfg.httpShouldUsePipelining = false
        cfg.httpMaximumConnectionsPerHost = 2
        let delegateQueue = OperationQueue()
        delegateQueue.underlyingQueue = queue
        delegateQueue.maxConcurrentOperationCount = 1
        return URLSession(configuration: cfg, delegate: YouTubeWeakSessionProxy(owner: self), delegateQueue: delegateQueue)
    }

    private func rotateSession() {
        if let old = session {
            old.finishTasksAndInvalidate()
            retiredSessions.append(old)
            if retiredSessions.count > 4 {
                retiredSessions.removeFirst().invalidateAndCancel()
            }
        }
        session = makeFreshSession()
    }

    func cancelAll() {
        queue.async { [weak self] in
            guard let self else { return }
            self.isCancelled = true
            let pending = Array(self.activeByRequestID.values)
            for req in pending {
                req.task?.cancel()
            }
            self.activeByRequestID.removeAll()
            self.activeByTaskID.removeAll()
            for entry in pending where !entry.loadingRequest.isFinished && !entry.loadingRequest.isCancelled {
                entry.loadingRequest.finishLoading(with: NSError(
                    domain: NSURLErrorDomain,
                    code: NSURLErrorCancelled,
                    userInfo: nil
                ))
            }
            self.session?.invalidateAndCancel()
            for old in self.retiredSessions {
                old.invalidateAndCancel()
            }
            self.retiredSessions.removeAll()
        }
    }

    // MARK: - AVAssetResourceLoaderDelegate

    func resourceLoader(
        _ resourceLoader: AVAssetResourceLoader,
        shouldWaitForLoadingOfRequestedResource loadingRequest: AVAssetResourceLoadingRequest
    ) -> Bool {
        guard !isCancelled else { return false }

        let start: Int64
        let end: Int64?
        if let dataRequest = loadingRequest.dataRequest {
            start = max(0, dataRequest.requestedOffset)
            if dataRequest.requestsAllDataToEndOfResource {
                end = nil
            } else {
                let len = max(1, Int64(dataRequest.requestedLength))
                end = start + len - 1
            }
        } else {
            start = 0
            end = 1
        }

        let reqKey = ObjectIdentifier(loadingRequest)
        let state = ActiveRequest(
            loadingRequest: loadingRequest,
            rangeStart: start,
            rangeEnd: end
        )
        activeByRequestID[reqKey] = state
        startTask(for: reqKey)
        return true
    }

    func resourceLoader(
        _ resourceLoader: AVAssetResourceLoader,
        didCancel loadingRequest: AVAssetResourceLoadingRequest
    ) {
        let reqKey = ObjectIdentifier(loadingRequest)
        if let state = activeByRequestID.removeValue(forKey: reqKey) {
            if let tid = state.task?.taskIdentifier {
                activeByTaskID.removeValue(forKey: tid)
            }
            state.task?.cancel()
        }
    }

    private func startTask(for reqKey: ObjectIdentifier) {
        guard !isCancelled, var state = activeByRequestID[reqKey] else { return }
        guard !state.loadingRequest.isFinished, !state.loadingRequest.isCancelled else {
            activeByRequestID.removeValue(forKey: reqKey)
            return
        }

        let currentStart = state.rangeStart + state.receivedBytes
        if let end = state.rangeEnd, currentStart > end {
            activeByRequestID.removeValue(forKey: reqKey)
            state.loadingRequest.finishLoading()
            return
        }

        var req = URLRequest(url: originURL)
        req.timeoutInterval = 12
        req.cachePolicy = .reloadIgnoringLocalCacheData
        // Disable HTTP/3 (QUIC) to avoid proxy UDP drops causing immediate NSURLError -1005.
        req.assumesHTTP3Capable = false
        for (k, v) in headers {
            req.setValue(v, forHTTPHeaderField: k)
        }
        if let end = state.rangeEnd {
            req.setValue("bytes=\(currentStart)-\(end)", forHTTPHeaderField: "Range")
        } else {
            req.setValue("bytes=\(currentStart)-", forHTTPHeaderField: "Range")
        }

        let task = session.dataTask(with: req)
        state.task = task
        activeByRequestID[reqKey] = state
        activeByTaskID[task.taskIdentifier] = reqKey
        task.resume()
    }

    // MARK: - URLSessionDataDelegate (executes on `queue`)

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        guard let reqKey = activeByTaskID[dataTask.taskIdentifier],
              let state = activeByRequestID[reqKey] else {
            completionHandler(.cancel)
            return
        }

        if let http = response as? HTTPURLResponse {
            transferLock.lock()
            lastHTTPStatusCode = http.statusCode
            transferLock.unlock()
            guard (200..<300).contains(http.statusCode) else {
                activeByTaskID.removeValue(forKey: dataTask.taskIdentifier)
                activeByRequestID.removeValue(forKey: reqKey)
                let host = originURL.host?.split(separator: ".").first.map(String.init) ?? "googlevideo"
                let offset = state.rangeStart + state.receivedBytes
                Task {
                    await AppLogger.shared.log(.audio, "YouTube loader HTTP \(http.statusCode) host=\(host) off=\(offset)")
                }
                state.loadingRequest.finishLoading(with: NSError(
                    domain: "YouTubeStreamAssetLoader",
                    code: http.statusCode,
                    userInfo: [
                        NSLocalizedDescriptionKey: "YouTube 音频流返回 HTTP \(http.statusCode) (\(host), off=\(offset))"
                    ]
                ))
                completionHandler(.cancel)
                return
            }

            let requestedStart = state.rangeStart + state.receivedBytes
            if requestedStart > 0 && http.statusCode == 200 {
                activeByTaskID.removeValue(forKey: dataTask.taskIdentifier)
                activeByRequestID.removeValue(forKey: reqKey)
                Task {
                    await AppLogger.shared.log(.audio, "YouTube loader non-206 range response (HTTP 200) off=\(requestedStart)")
                }
                state.loadingRequest.finishLoading(with: NSError(
                    domain: "YouTubeStreamAssetLoader",
                    code: 416,
                    userInfo: [NSLocalizedDescriptionKey: "YouTube 音频流不支持 Range 跳转（HTTP 200）"]
                ))
                completionHandler(.cancel)
                return
            }

            let totalLength = Self.parseTotalLength(from: http) ?? cachedTotalLength ?? max(response.expectedContentLength, 0)
            if totalLength > 0 {
                cachedTotalLength = totalLength
            }

            if let info = state.loadingRequest.contentInformationRequest {
                info.contentType = Self.resolvedContentTypeIdentifier(for: originURL, responseMIMEType: http.mimeType)
                info.isByteRangeAccessSupported = true
                if totalLength > 0 {
                    info.contentLength = totalLength
                }
            }
        }

        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard let reqKey = activeByTaskID[dataTask.taskIdentifier],
              var state = activeByRequestID[reqKey] else { return }
        guard !state.loadingRequest.isCancelled, !state.loadingRequest.isFinished else { return }
        state.receivedBytes += Int64(data.count)
        activeByRequestID[reqKey] = state
        transferLock.lock()
        totalReceivedBytes += Int64(data.count)
        let shouldLogFirst = !didLogFirstChunk && totalReceivedBytes > 0
        if shouldLogFirst { didLogFirstChunk = true }
        let totalNow = totalReceivedBytes
        let statusNow = lastHTTPStatusCode ?? 0
        transferLock.unlock()
        if shouldLogFirst {
            let host = originURL.host?.split(separator: ".").first.map(String.init) ?? "googlevideo"
            Task {
                await AppLogger.shared.log(.audio, "YouTube loader first chunk HTTP \(statusNow) host=\(host) bytes=\(totalNow)")
            }
        }
        state.loadingRequest.dataRequest?.respond(with: data)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let reqKey = activeByTaskID.removeValue(forKey: task.taskIdentifier),
              var state = activeByRequestID[reqKey] else { return }

        guard let error else {
            activeByRequestID.removeValue(forKey: reqKey)
            if !state.loadingRequest.isFinished && !state.loadingRequest.isCancelled {
                state.loadingRequest.finishLoading()
            }
            return
        }

        let nsErr = error as NSError
        if nsErr.domain == NSURLErrorDomain && nsErr.code == NSURLErrorCancelled {
            activeByRequestID.removeValue(forKey: reqKey)
            if !state.loadingRequest.isFinished && !state.loadingRequest.isCancelled {
                state.loadingRequest.finishLoading(with: error)
            }
            return
        }

        // Transparent chunk-level reconnect on transient transport drops (-1005 / -1001) using a fresh TCP session.
        if !isCancelled,
           !state.loadingRequest.isCancelled,
           !state.loadingRequest.isFinished,
           state.retryCount < Self.maxTransientRetriesPerRequest,
           Self.isRetryableTransportError(error) {
            state.retryCount += 1
            let retryNum = state.retryCount
            let errCode = nsErr.code
            let offset = state.rangeStart + state.receivedBytes
            Task {
                await AppLogger.shared.log(.audio, "YouTube loader retry \(retryNum)/\(Self.maxTransientRetriesPerRequest) err=\(errCode) off=\(offset)")
            }
            state.task = nil
            activeByRequestID[reqKey] = state
            rotateSession()
            let delay: TimeInterval = state.retryCount == 1 ? 0.12 : 0.25
            queue.asyncAfter(deadline: .now() + delay) { [weak self] in
                self?.startTask(for: reqKey)
            }
            return
        }

        let finalCode = nsErr.code
        let finalDesc = error.localizedDescription
        let finalOffset = state.rangeStart + state.receivedBytes
        Task {
            await AppLogger.shared.log(.audio, "YouTube loader failed err=\(finalCode) off=\(finalOffset): \(finalDesc)")
        }
        activeByRequestID.removeValue(forKey: reqKey)
        if !state.loadingRequest.isFinished && !state.loadingRequest.isCancelled {
            state.loadingRequest.finishLoading(with: error)
        }
    }

    private static func parseTotalLength(from http: HTTPURLResponse) -> Int64? {
        if let contentRange = http.value(forHTTPHeaderField: "Content-Range"),
           let slash = contentRange.lastIndex(of: "/") {
            let totalStr = String(contentRange[contentRange.index(after: slash)...]).trimmingCharacters(in: .whitespaces)
            if let total = Int64(totalStr), total > 0 {
                return total
            }
        }
        if http.statusCode == 200,
           let lenStr = http.value(forHTTPHeaderField: "Content-Length"),
           let len = Int64(lenStr), len > 0 {
            return len
        }
        return nil
    }
}
