import Darwin
import Foundation
import Network

enum NetworkSpeedFormatter: Sendable {
    static func format(bytesPerSecond: Double) -> String {
        guard bytesPerSecond.isFinite, bytesPerSecond > 0 else {
            return "0 KB/s"
        }
        if bytesPerSecond < 1024.0 {
            return "\(Int(bytesPerSecond.rounded())) B/s"
        }
        let kbPerSec = bytesPerSecond / 1024.0
        if kbPerSec < 1024.0 {
            return String(format: "%.0f KB/s", kbPerSec)
        }
        return String(format: "%.1f MB/s", kbPerSec / 1024.0)
    }

    static func compactBadgeText(bytesPerSecond: Double) -> String? {
        guard bytesPerSecond.isFinite, bytesPerSecond >= 1024.0 else {
            return nil
        }
        return "↓ \(format(bytesPerSecond: bytesPerSecond))"
    }
}

enum DetectedStreamContainer: String, Equatable, Sendable {
    case mp4OrMov
    case hlsManifest
    case mpegTS
    case mkvOrWebM
    case htmlOrJSON
    case aviOrRiff
    case flv
    case unknown
}

/// 文件头魔数探测器：50ms 内识别 MKV / HTML报错页 / 数据流等 AVFoundation 无法原生解码的链接
enum StreamContainerMagicProbe: Sendable {
    static func detect(prefix: Data, contentType: String? = nil) -> DetectedStreamContainer {
        let ct = contentType?.lowercased() ?? ""
        if prefix.count >= 4 {
            let b0 = prefix[prefix.startIndex]
            let b1 = prefix[prefix.index(prefix.startIndex, offsetBy: 1)]
            let b2 = prefix[prefix.index(prefix.startIndex, offsetBy: 2)]
            let b3 = prefix[prefix.index(prefix.startIndex, offsetBy: 3)]

            if b0 == 0x1A && b1 == 0x45 && b2 == 0xDF && b3 == 0xA3 {
                return .mkvOrWebM
            }
            if b0 == 0x52 && b1 == 0x49 && b2 == 0x46 && b3 == 0x46 { // RIFF (AVI/WAV)
                return .aviOrRiff
            }
            if b0 == 0x46 && b1 == 0x4C && b2 == 0x56 { // FLV
                return .flv
            }
        }
        if prefix.count >= 8 {
            let boxTypeBytes = prefix[prefix.index(prefix.startIndex, offsetBy: 4)..<prefix.index(prefix.startIndex, offsetBy: 8)]
            if let boxType = String(data: boxTypeBytes, encoding: .ascii),
               ["ftyp", "moov", "mdat", "wide", "free", "styp"].contains(boxType) {
                return .mp4OrMov
            }
        }

        // 跳过 UTF-8 BOM 与前导空白以识别文本型清单或网页报错响应
        var trimmedIdx = prefix.startIndex
        if prefix.count >= 3,
           prefix[trimmedIdx] == 0xEF,
           prefix[prefix.index(after: trimmedIdx)] == 0xBB,
           prefix[prefix.index(trimmedIdx, offsetBy: 2)] == 0xBF {
            trimmedIdx = prefix.index(trimmedIdx, offsetBy: 3)
        }
        while trimmedIdx < prefix.endIndex {
            let ch = prefix[trimmedIdx]
            if ch == 0x20 || ch == 0x09 || ch == 0x0D || ch == 0x0A {
                trimmedIdx = prefix.index(after: trimmedIdx)
            } else {
                break
            }
        }
        if trimmedIdx < prefix.endIndex {
            let tail = prefix[trimmedIdx...]
            if tail.starts(with: "#EXTM3U".utf8) {
                return .hlsManifest
            }
            let firstChar = prefix[trimmedIdx]
            if firstChar == 0x3C || firstChar == 0x7B { // '<' or '{'
                if let sample = String(data: tail.prefix(32), encoding: .utf8)?.lowercased(),
                   sample.hasPrefix("<html")
                    || sample.hasPrefix("<!doctype")
                    || sample.hasPrefix("<?xml")
                    || sample.hasPrefix("<error")
                    || sample.hasPrefix("{") {
                    return .htmlOrJSON
                }
            }
        }
        if ct.contains("text/html") || ct.contains("application/json") {
            return .htmlOrJSON
        }
        if let first = prefix.first, first == 0x47 {
            if prefix.count >= 189 {
                let sync2 = prefix[prefix.index(prefix.startIndex, offsetBy: 188)]
                if sync2 == 0x47 {
                    return .mpegTS
                }
            } else if ct.contains("mp2t") {
                return .mpegTS
            }
        }
        return .unknown
    }

    static func isNativelyPlayableByAVPlayer(_ container: DetectedStreamContainer) -> Bool {
        switch container {
        case .mkvOrWebM, .htmlOrJSON, .aviOrRiff, .flv:
            return false
        case .mp4OrMov, .hlsManifest, .mpegTS, .unknown:
            return true
        }
    }

    static func displayName(for container: DetectedStreamContainer) -> String {
        switch container {
        case .mp4OrMov: return "MP4/MOV 视频"
        case .hlsManifest: return "HLS 清单"
        case .mpegTS: return "MPEG-TS 流"
        case .mkvOrWebM: return "MKV/WebM 容器"
        case .htmlOrJSON: return "HTML/JSON 数据页"
        case .aviOrRiff: return "AVI/RIFF 容器"
        case .flv: return "FLV 容器"
        case .unknown: return "未知封装"
        }
    }

    static func shouldSkipOriginalStreamFallback(fileName: String) -> Bool {
        let lower = fileName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let blockedExtensions = [".mkv", ".webm", ".avi", ".flv", ".wmv", ".rmvb"]
        return blockedExtensions.contains { lower.hasSuffix($0) }
    }
}

/// 纯原生基于 Network.framework (NWListener) 的本地 HTTP Range / HLS 反向代理。
/// 解决 iOS `AVURLAsset` 在 302 重定向与 `.m3u8` 分片请求期间丢失 `Cookie / Referer / User-Agent` 导致的 403 问题，
/// 并自动捕获响应头 `Set-Cookie`（如夸克 `__puus` 滚动续期）回写上层存储。
final class LocalHTTPStreamProxy: @unchecked Sendable {
    static let shared = LocalHTTPStreamProxy()

    struct ProxyRoute: @unchecked Sendable {
        let upstreamURL: URL
        var headers: [String: String]
        let isHLS: Bool
        var fallbackQuery: String? = nil
        var isSubResource: Bool = false
        let enableMP4HEV1Patch: Bool
        let onCookieUpdate: (@Sendable (String) -> Void)?
        let onLog: (@Sendable (String) -> Void)?
        let onUnsupportedContainer: (@Sendable (String) -> Void)?
    }

    static var maxCachedChunksPolicy: Int {
        ProxyRouteChunkCache.maxCachedChunks
    }

    private final class WeakStreamRelayBox: @unchecked Sendable {
        weak var relay: (any CancellableProxyRelay)?
        init(_ relay: any CancellableProxyRelay) {
            self.relay = relay
        }
    }

    private let lock = NSLock()
    private let networkQueue = DispatchQueue(label: "com.glassmpv.localproxy", qos: .userInitiated)
    private var listener: NWListener?
    private var listeningPort: UInt16 = 0
    private var routes: [String: ProxyRoute] = [:]
    private var routeNormalLogCounts: [String: Int] = [:]
    private var chunkCaches: [String: ProxyRouteChunkCache] = [:]
    private var chunkCacheOrder: [String] = []
    private var activeRelays: [ObjectIdentifier: WeakStreamRelayBox] = [:]
    private var totalBytesRelayed: Int64 = 0
    private var chunkCacheHits: Int = 0
    private var chunkCacheMisses: Int = 0
    private var upstreamRetries: Int = 0
    private var lastUpstreamHTTPStatus: Int = 0
    private var speedWindowBuckets: [(bucketIndex: Int64, bytes: Int64)] = Array(repeating: (0, 0), count: 20)

    private init() {}

    func recordProxyBytes(_ count: Int) {
        guard count > 0 else { return }
        lock.lock()
        totalBytesRelayed += Int64(count)
        lock.unlock()
    }

    func recordNetworkDownloadBytes(_ count: Int, at timestamp: CFAbsoluteTime = CFAbsoluteTimeGetCurrent()) {
        guard count > 0 else { return }
        let bucketIndex = Int64(floor(timestamp * 10.0))
        let slot = Int((bucketIndex % 20 + 20) % 20)
        lock.lock()
        if speedWindowBuckets[slot].bucketIndex == bucketIndex {
            speedWindowBuckets[slot].bytes += Int64(count)
        } else {
            speedWindowBuckets[slot] = (bucketIndex, Int64(count))
        }
        lock.unlock()
    }

    func currentDownloadBytesPerSecond(now: CFAbsoluteTime = CFAbsoluteTimeGetCurrent()) -> Double {
        let currentBucket = Int64(floor(now * 10.0))
        let minBucket = currentBucket - 19
        lock.lock()
        var totalBytes: Int64 = 0
        var earliestBucket: Int64?
        for entry in speedWindowBuckets where entry.bucketIndex >= minBucket && entry.bucketIndex <= currentBucket && entry.bytes > 0 {
            totalBytes += entry.bytes
            if let earliest = earliestBucket {
                earliestBucket = min(earliest, entry.bucketIndex)
            } else {
                earliestBucket = entry.bucketIndex
            }
        }
        lock.unlock()
        guard totalBytes > 0, let earliestBucket else { return 0 }
        let coveredBuckets = max(5, min(20, Int(currentBucket - earliestBucket + 1)))
        let windowSeconds = Double(coveredBuckets) * 0.1
        return Double(totalBytes) / windowSeconds
    }

    func resetDownloadSpeedWindow() {
        lock.lock()
        speedWindowBuckets = Array(repeating: (0, 0), count: 20)
        lock.unlock()
    }

    func recordProxyStatus(_ statusCode: Int) {
        lock.lock()
        lastUpstreamHTTPStatus = statusCode
        lock.unlock()
    }

    func recordProxyRetry() {
        lock.lock()
        upstreamRetries += 1
        lock.unlock()
    }

    func recordProxyCacheHit(_ hit: Bool) {
        lock.lock()
        if hit {
            chunkCacheHits += 1
        } else {
            chunkCacheMisses += 1
        }
        lock.unlock()
    }

    func proxyDiagnosticSummary() -> String {
        let rateBps = currentDownloadBytesPerSecond()
        lock.lock()
        let port = listeningPort
        let routeCount = routes.count
        let relayCount = activeRelays.values.filter { $0.relay != nil }.count
        let bytesMB = Double(totalBytesRelayed) / (1024.0 * 1024.0)
        let hits = chunkCacheHits
        let misses = chunkCacheMisses
        let retries = upstreamRetries
        let status = lastUpstreamHTTPStatus
        lock.unlock()
        let statusText = status > 0 ? "HTTP \(status)" : "--"
        let rateText = NetworkSpeedFormatter.format(bytesPerSecond: rateBps)
        return String(
            format: "port=%u | routes=%d | activeRelays=%d | relayed=%.1fMB | rate=%@ | cache(hit=%d,miss=%d) | retries=%d | lastStatus=%@",
            port, routeCount, relayCount, bytesMB, rateText, hits, misses, retries, statusText
        )
    }

    static func isLoopbackPortAccepting(_ port: UInt16) -> Bool {
        guard port > 0 else { return false }
        let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { _ = Darwin.close(fd) }

        var noSigPipe: Int32 = 1
        _ = Darwin.setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))

        var tv = timeval(tv_sec: 0, tv_usec: 150_000)
        _ = Darwin.setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        addr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))

        let res = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.connect(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        return res == 0
    }

    func restartListener() {
        lock.lock()
        let oldListener = listener
        listener = nil
        listeningPort = 0
        lock.unlock()
        oldListener?.cancel()
    }

    func refreshListenerIfNeeded() {
        lock.lock()
        let existingListener = listener
        let existingPort = listeningPort
        lock.unlock()
        guard existingListener != nil || existingPort > 0 else { return }
        if let existingListener,
           existingPort > 0,
           existingListener.state == .ready,
           Self.isLoopbackPortAccepting(existingPort) {
            return
        }
        restartListener()
        _ = try? ensureStarted()
    }

    func ensureStarted() throws -> UInt16 {
        lock.lock()
        let existingListener = listener
        let existingPort = listeningPort
        lock.unlock()
        if let existingListener,
           existingPort > 0,
           existingListener.state == .ready,
           Self.isLoopbackPortAccepting(existingPort) {
            return existingPort
        }
        if existingListener != nil || existingPort > 0 {
            restartListener()
        }

        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        params.requiredLocalEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: .any)

        let newListener = try NWListener(using: params)
        let readySemaphore = DispatchSemaphore(value: 0)

        final class ListenerStartResult: @unchecked Sendable {
            var error: Error?
            var didSignal = false
        }
        let startResult = ListenerStartResult()

        newListener.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready:
                let port = newListener.port?.rawValue ?? 0
                self.lock.lock()
                if self.listener === newListener {
                    self.listeningPort = port
                }
                let shouldSignal = !startResult.didSignal
                startResult.didSignal = true
                self.lock.unlock()
                if shouldSignal {
                    readySemaphore.signal()
                }
            case .waiting:
                self.lock.lock()
                let isCurrent = (self.listener === newListener)
                let hadPort = (self.listeningPort > 0)
                if isCurrent && hadPort {
                    self.listener = nil
                    self.listeningPort = 0
                }
                self.lock.unlock()
                if isCurrent && hadPort {
                    newListener.cancel()
                }
            case .failed(let err):
                self.lock.lock()
                if self.listener === newListener {
                    self.listener = nil
                    self.listeningPort = 0
                }
                let shouldSignal = !startResult.didSignal
                startResult.error = err
                startResult.didSignal = true
                self.lock.unlock()
                if shouldSignal {
                    readySemaphore.signal()
                }
            case .cancelled:
                self.lock.lock()
                if self.listener === newListener {
                    self.listener = nil
                    self.listeningPort = 0
                }
                self.lock.unlock()
            default:
                break
            }
        }

        newListener.newConnectionHandler = { [weak self] connection in
            self?.handleConnection(connection)
        }

        lock.lock()
        self.listener = newListener
        lock.unlock()
        newListener.start(queue: networkQueue)

        _ = readySemaphore.wait(timeout: .now() + 2.5)
        lock.lock()
        let port = listeningPort
        let err = startResult.error
        lock.unlock()
        if let err {
            throw err
        }
        guard port > 0 else {
            throw NSError(domain: "GlassMPV.LocalProxy", code: -1, userInfo: [
                NSLocalizedDescriptionKey: "本地流媒体代理端口启动超时"
            ])
        }
        return port
    }

    func registerStream(
        url: URL,
        headers: [String: String],
        isHLS: Bool = false,
        enableMP4HEV1Patch: Bool = true,
        onCookieUpdate: (@Sendable (String) -> Void)? = nil,
        onLog: (@Sendable (String) -> Void)? = nil,
        onUnsupportedContainer: (@Sendable (String) -> Void)? = nil
    ) -> URL {
        do {
            let port = try ensureStarted()
            let token = UUID().uuidString.replacingOccurrences(of: "-", with: "")
            let urlLower = url.absoluteString.lowercased()
            let rawExt = url.pathExtension
            let urlLooksLikeM3U8 = (rawExt.lowercased() == "m3u8" || urlLower.contains(".m3u8"))
            let resolvedIsHLS = isHLS || urlLooksLikeM3U8
            let safeExt: String
            if urlLooksLikeM3U8 {
                safeExt = "m3u8"
            } else if isHLS && rawExt.isEmpty {
                // 扩展名缺失但标记 HLS 的入口不强行拼接 .m3u8 后缀，避免上游实为 fmp4/mp4 时触发 AVPlayer -1002
                safeExt = "stream"
            } else if rawExt.isEmpty || rawExt.lowercased() == "m3u8" {
                safeExt = "mp4"
            } else {
                safeExt = rawExt
            }
            var evictedCaches: [ProxyRouteChunkCache] = []
            lock.lock()
            if routes.count > 16 {
                routes = routes.filter { $0.value.upstreamURL == url }
                routeNormalLogCounts.removeAll()
            }
            let route = ProxyRoute(
                upstreamURL: url,
                headers: headers,
                isHLS: resolvedIsHLS,
                enableMP4HEV1Patch: enableMP4HEV1Patch,
                onCookieUpdate: onCookieUpdate,
                onLog: onLog,
                onUnsupportedContainer: onUnsupportedContainer
            )
            routes[token] = route
            if !resolvedIsHLS {
                let cacheKey = url.absoluteString
                if let existing = chunkCaches[cacheKey] {
                    existing.updateHeaders(headers)
                    chunkCacheOrder.removeAll { $0 == cacheKey }
                    chunkCacheOrder.append(cacheKey)
                } else {
                    chunkCaches[cacheKey] = ProxyRouteChunkCache(
                        upstreamURL: url,
                        headers: headers,
                        onCookieResponse: { [weak self] http in
                            self?.captureRefreshedCookies(from: http, route: route, token: token)
                        },
                        onLog: { [weak self] important, msg in
                            self?.emitRouteLog(token: token, route: route, important: important, message: msg)
                        }
                    )
                    chunkCacheOrder.append(cacheKey)
                    while chunkCacheOrder.count > 1 {
                        let oldestKey = chunkCacheOrder.removeFirst()
                        if let removed = chunkCaches.removeValue(forKey: oldestKey) {
                            evictedCaches.append(removed)
                        }
                    }
                }
            }
            lock.unlock()
            for cache in evictedCaches {
                cache.invalidate()
            }
            return URL(string: "http://127.0.0.1:\(port)/stream/\(token)/media.\(safeExt)") ?? url
        } catch {
            return url
        }
    }

    func registerSubResource(
        url: URL,
        inheritingFrom route: ProxyRoute,
        fallbackQuery: String? = nil,
        port: UInt16
    ) -> URL {
        let token = UUID().uuidString.replacingOccurrences(of: "-", with: "")
        let ext = url.pathExtension.isEmpty ? "ts" : url.pathExtension
        lock.lock()
        if routes.count > 1024 {
            let keepKeys = Set(routes.keys.prefix(256))
            routes = routes.filter { keepKeys.contains($0.key) }
            routeNormalLogCounts = routeNormalLogCounts.filter { keepKeys.contains($0.key) }
        }
        routes[token] = ProxyRoute(
            upstreamURL: url,
            headers: route.headers,
            isHLS: ext.lowercased() == "m3u8",
            fallbackQuery: fallbackQuery,
            isSubResource: true,
            enableMP4HEV1Patch: route.enableMP4HEV1Patch,
            onCookieUpdate: route.onCookieUpdate,
            onLog: route.onLog,
            onUnsupportedContainer: nil
        )
        lock.unlock()
        return URL(string: "http://127.0.0.1:\(port)/sub/\(token)/seg.\(ext)") ?? url
    }

    func cancelActiveChunkCaches() {
        lock.lock()
        let caches = Array(chunkCaches.values)
        chunkCaches.removeAll()
        chunkCacheOrder.removeAll()
        let relays = activeRelays.values.compactMap(\.relay)
        activeRelays.removeAll()
        lock.unlock()
        for cache in caches {
            cache.invalidate()
        }
        for relay in relays {
            relay.cancelRelay()
        }
    }

    func resetRoutes() {
        lock.lock()
        routes.removeAll()
        routeNormalLogCounts.removeAll()
        let caches = Array(chunkCaches.values)
        chunkCaches.removeAll()
        chunkCacheOrder.removeAll()
        let relays = activeRelays.values.compactMap(\.relay)
        activeRelays.removeAll()
        lock.unlock()
        for cache in caches {
            cache.invalidate()
        }
        for relay in relays {
            relay.cancelRelay()
        }
    }

    func stop() {
        lock.lock()
        let active = listener
        listener = nil
        listeningPort = 0
        routes.removeAll()
        routeNormalLogCounts.removeAll()
        let caches = Array(chunkCaches.values)
        chunkCaches.removeAll()
        chunkCacheOrder.removeAll()
        let relays = activeRelays.values.compactMap(\.relay)
        activeRelays.removeAll()
        lock.unlock()
        for cache in caches {
            cache.invalidate()
        }
        for relay in relays {
            relay.cancelRelay()
        }
        active?.cancel()
    }

    private func trackRelay(_ relay: any CancellableProxyRelay) {
        let key = ObjectIdentifier(relay)
        lock.lock()
        activeRelays = activeRelays.filter { $0.value.relay != nil }
        activeRelays[key] = WeakStreamRelayBox(relay)
        lock.unlock()
    }

    private func chunkCache(for route: ProxyRoute) -> ProxyRouteChunkCache? {
        guard !route.isHLS else { return nil }
        lock.lock()
        let found = chunkCaches[route.upstreamURL.absoluteString]
        lock.unlock()
        return found
    }

    private func route(forPath path: String) -> (token: String, route: ProxyRoute)? {
        let parts = path.split(separator: "/").map(String.init)
        guard parts.count >= 2, (parts[0] == "stream" || parts[0] == "sub") else {
            return nil
        }
        let token = parts[1]
        lock.lock()
        let found = routes[token]
        lock.unlock()
        return found.map { (token, $0) }
    }

    private func updateCookie(_ newCookie: String, forToken token: String) {
        lock.lock()
        if var existing = routes[token] {
            existing.headers["Cookie"] = newCookie
            routes[token] = existing
        }
        lock.unlock()
    }

    private func handleConnection(_ connection: NWConnection) {
        connection.start(queue: networkQueue)
        receiveHTTPHeader(on: connection, accumulated: Data())
    }

    private func receiveHTTPHeader(on connection: NWConnection, accumulated: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 32768) { [weak self] data, _, isComplete, error in
            guard let self else {
                connection.cancel()
                return
            }
            if error != nil {
                connection.cancel()
                return
            }
            var buffer = accumulated
            if let data {
                buffer.append(data)
            }
            if let range = buffer.range(of: Data("\r\n\r\n".utf8)) {
                let headerData = buffer.subdata(in: 0..<range.lowerBound)
                let headText = String(data: headerData, encoding: .utf8) ?? ""
                self.dispatchHTTPRequest(headText: headText, connection: connection)
                return
            }
            if isComplete || buffer.count >= 65536 {
                connection.cancel()
                return
            }
            self.receiveHTTPHeader(on: connection, accumulated: buffer)
        }
    }

    private func dispatchHTTPRequest(headText: String, connection: NWConnection) {
        guard let parsed = Self.parseHTTPRequestHead(headText),
              let (token, matchedRoute) = route(forPath: parsed.path) else {
            sendSimpleResponse(connection: connection, status: "404 Not Found", body: Data("Not Found".utf8))
            return
        }

        lock.lock()
        let activePort = listeningPort
        lock.unlock()

        var upstreamReq = URLRequest(url: matchedRoute.upstreamURL, timeoutInterval: 12)
        upstreamReq.httpMethod = parsed.method == "HEAD" ? "HEAD" : "GET"
        for (k, v) in matchedRoute.headers {
            upstreamReq.setValue(v, forHTTPHeaderField: k)
        }
        if let rangeHeader = parsed.rangeHeader {
            upstreamReq.setValue(rangeHeader, forHTTPHeaderField: "Range")
        }

        let upstreamHost = matchedRoute.upstreamURL.host ?? "upstream"
        let isManifest = matchedRoute.isHLS
            || matchedRoute.upstreamURL.pathExtension.lowercased() == "m3u8"
            || matchedRoute.upstreamURL.absoluteString.lowercased().contains(".m3u8")

        let isLoopback = (upstreamHost == "127.0.0.1" || upstreamHost == "localhost" || upstreamHost == "::1")
        if !isLoopback,
           parsed.method == "GET",
           !isManifest,
           let routeChunkCache = chunkCache(for: matchedRoute),
           routeChunkCache.knownTotalLength == nil,
           (parsed.rangeHeader == nil || parsed.rangeHeader?.lowercased().hasPrefix("bytes=0-") == true) {
            var probeReq = URLRequest(url: matchedRoute.upstreamURL, timeoutInterval: 4.0)
            probeReq.httpMethod = "GET"
            for (k, v) in matchedRoute.headers { probeReq.setValue(v, forHTTPHeaderField: k) }
            probeReq.setValue("bytes=0-1", forHTTPHeaderField: "Range")
            URLSession.shared.dataTask(with: probeReq) { [weak self] _, response, _ in
                guard let self else { return }
                if let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
                   let cr = http.value(forHTTPHeaderField: "Content-Range"), let slash = cr.lastIndex(of: "/"),
                   let total = Int64(cr[cr.index(after: slash)...].trimmingCharacters(in: .whitespaces)), total > 0 {
                    routeChunkCache.setKnownTotalLength(total)
                    if let ct = http.value(forHTTPHeaderField: "Content-Type"), !ct.isEmpty { routeChunkCache.setKnownContentType(ct) }
                    self.captureRefreshedCookies(from: http, route: matchedRoute, token: token)
                }
                self.networkQueue.async {
                    self.dispatchHTTPRequestAfterProbe(
                        parsed: parsed, token: token, matchedRoute: matchedRoute, upstreamReq: upstreamReq,
                        upstreamHost: upstreamHost, isManifest: isManifest, activePort: activePort, connection: connection
                    )
                }
            }.resume()
            return
        }
        dispatchHTTPRequestAfterProbe(
            parsed: parsed, token: token, matchedRoute: matchedRoute, upstreamReq: upstreamReq,
            upstreamHost: upstreamHost, isManifest: isManifest, activePort: activePort, connection: connection
        )
    }

    private func dispatchHTTPRequestAfterProbe(
        parsed: (method: String, path: String, rangeHeader: String?), token: String, matchedRoute: ProxyRoute,
        upstreamReq: URLRequest, upstreamHost: String, isManifest: Bool, activePort: UInt16, connection: NWConnection
    ) {
        if parsed.method == "GET",
           !isManifest,
           let routeChunkCache = chunkCache(for: matchedRoute),
           let totalLen = routeChunkCache.knownTotalLength,
           totalLen >= 4 * 1024 * 1024,
           let byteRange = parsed.rangeHeader.flatMap({ Self.parseByteRangeHeader($0, totalLength: totalLen) })
               ?? (parsed.rangeHeader == nil ? (start: Int64(0), end: totalLen - 1) : nil),
           (byteRange.end - byteRange.start + 1) > Int64(1 * 1024 * 1024) {
            let parallelRelay = ParallelChunkedStreamRelay(
                connection: connection, chunkCache: routeChunkCache, rangeStart: byteRange.start, rangeEnd: byteRange.end,
                totalLength: totalLen, hadRangeHeader: parsed.rangeHeader != nil, upstreamHost: upstreamHost,
                enableMP4HEV1Patch: matchedRoute.enableMP4HEV1Patch,
                onLog: { [weak self] important, msg in self?.emitRouteLog(token: token, route: matchedRoute, important: important, message: msg) },
                onUnsupportedContainer: byteRange.start == 0 ? matchedRoute.onUnsupportedContainer : nil
            )
            trackRelay(parallelRelay)
            parallelRelay.start()
            return
        }

        let manifestRewriter: (@Sendable (String, URL) -> String)?
        if isManifest && parsed.method != "HEAD" {
            manifestRewriter = { [weak self] (rawManifest: String, resolvedBaseURL: URL) -> String in
                guard let self else { return rawManifest }
                let parentQuery = resolvedBaseURL.query
                return Self.rewriteHLSManifest(rawManifest, baseURL: resolvedBaseURL) { childURL in
                    self.registerSubResource(
                        url: childURL,
                        inheritingFrom: matchedRoute,
                        fallbackQuery: parentQuery,
                        port: activePort
                    )
                }
            }
        } else {
            manifestRewriter = nil
        }
        let matchedCache = isManifest ? nil : chunkCache(for: matchedRoute)
        let streamRelay = UpstreamStreamRelay(
            connection: connection, upstreamURL: matchedRoute.upstreamURL, headers: matchedRoute.headers,
            rangeHeader: parsed.rangeHeader, requestMethod: parsed.method, upstreamHost: upstreamHost,
            enableMP4HEV1Patch: parsed.method != "HEAD" && matchedRoute.enableMP4HEV1Patch,
            isSubResource: matchedRoute.isSubResource, fallbackQuery: matchedRoute.fallbackQuery,
            chunkCache: matchedCache, hlsManifestRewriter: manifestRewriter,
            onResponse: { [weak self] http in self?.captureRefreshedCookies(from: http, route: matchedRoute, token: token) },
            onLog: { [weak self] important, msg in self?.emitRouteLog(token: token, route: matchedRoute, important: important, message: msg) },
            onUnsupportedContainer: matchedRoute.isSubResource ? nil : matchedRoute.onUnsupportedContainer
        )
        trackRelay(streamRelay)
        streamRelay.start(with: upstreamReq)
    }

    private func captureRefreshedCookies(from http: HTTPURLResponse, route: ProxyRoute, token: String) {
        guard let url = http.url ?? URL(string: "https://pan.quark.cn/"),
              let existingCookie = route.headers["Cookie"],
              !existingCookie.isEmpty else {
            return
        }
        let headerFields = http.allHeaderFields.reduce(into: [String: String]()) { acc, pair in
            if let k = pair.key as? String, let v = pair.value as? String {
                acc[k] = v
            }
        }
        let parsedCookies = HTTPCookie.cookies(withResponseHeaderFields: headerFields, for: url)
        guard !parsedCookies.isEmpty else { return }
        let setCookiePairs = parsedCookies.map { "\($0.name)=\($0.value)" }
        let merged = Self.mergeSetCookieHeaders(setCookiePairs, into: existingCookie)
        if merged != existingCookie {
            updateCookie(merged, forToken: token)
            route.onCookieUpdate?(merged)
        }
    }

    private func emitRouteLog(token: String, route: ProxyRoute, important: Bool, message: String) {
        guard let onLog = route.onLog else { return }
        if !important {
            lock.lock()
            let count = routeNormalLogCounts[token, default: 0]
            if count >= 5 {
                lock.unlock()
                return
            }
            routeNormalLogCounts[token] = count + 1
            lock.unlock()
        }
        onLog(message)
    }

    private func sendSimpleResponse(connection: NWConnection, status: String, body: Data) {
        let header = "HTTP/1.1 \(status)\r\nContent-Type: text/plain; charset=utf-8\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n"
        var packet = Data(header.utf8)
        packet.append(body)
        connection.send(content: packet, completion: .contentProcessed { _ in
            connection.cancel()
        })
    }

    static func httpErrorStatus(for error: Error) -> String {
        let nsErr = error as NSError
        if nsErr.domain == NSURLErrorDomain && nsErr.code == NSURLErrorTimedOut {
            return "504 Gateway Timeout"
        }
        return "502 Bad Gateway"
    }

    // MARK: - Pure Testable Helpers

    static func parseContentRangeTotalLength(_ contentRange: String?) -> Int64? {
        guard let contentRange else { return nil }
        guard let slashIdx = contentRange.lastIndex(of: "/") else { return nil }
        let suffix = contentRange[contentRange.index(after: slashIdx)...]
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard suffix != "*", let total = Int64(suffix), total > 0 else { return nil }
        return total
    }

    static func parseByteRangeHeader(_ rangeHeader: String?, totalLength: Int64) -> (start: Int64, end: Int64)? {
        guard totalLength > 0, let raw = rangeHeader?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        guard raw.lowercased().hasPrefix("bytes=") else { return nil }
        let spec = String(raw.dropFirst(6)).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !spec.isEmpty, !spec.contains(",") else { return nil }
        let parts = spec.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 2 else { return nil }
        let left = parts[0].trimmingCharacters(in: .whitespaces)
        let right = parts[1].trimmingCharacters(in: .whitespaces)
        if left.isEmpty, !right.isEmpty {
            guard let suffixLen = Int64(right), suffixLen > 0 else { return nil }
            let start = max(0, totalLength - suffixLen)
            return (start: start, end: totalLength - 1)
        }
        guard !left.isEmpty, let start = Int64(left), start >= 0, start < totalLength else {
            return nil
        }
        if right.isEmpty {
            return (start: start, end: totalLength - 1)
        }
        guard let rawEnd = Int64(right), rawEnd >= start else {
            return nil
        }
        return (start: start, end: min(rawEnd, totalLength - 1))
    }

    static func parseHTTPRequestHead(_ raw: String) -> (method: String, path: String, rangeHeader: String?)? {
        let lines = raw.components(separatedBy: "\r\n")
        guard let requestLine = lines.first, !requestLine.isEmpty else { return nil }
        let tokens = requestLine.split(separator: " ", omittingEmptySubsequences: true)
        guard tokens.count >= 2 else { return nil }
        let method = String(tokens[0]).uppercased()
        let rawTarget = String(tokens[1])
        let pathOnly = rawTarget.split(separator: "?", maxSplits: 1).first.map(String.init) ?? rawTarget
        var rangeHeader: String?
        for line in lines.dropFirst() {
            if let colon = line.firstIndex(of: ":") {
                let name = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
                if name == "range" {
                    rangeHeader = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                    break
                }
            }
        }
        return (method: method, path: pathOnly, rangeHeader: rangeHeader)
    }

    static func mergeSetCookieHeaders(_ setCookies: [String], into existingCookie: String) -> String {
        var order: [String] = []
        var map: [String: String] = [:]

        func insertPair(_ rawPair: String) {
            let firstSegment = rawPair.split(separator: ";", maxSplits: 1).first.map(String.init) ?? rawPair
            guard let eq = firstSegment.firstIndex(of: "=") else { return }
            let key = firstSegment[..<eq].trimmingCharacters(in: .whitespacesAndNewlines)
            let value = firstSegment[firstSegment.index(after: eq)...].trimmingCharacters(in: .whitespacesAndNewlines)
            guard !key.isEmpty else { return }
            if map[key] == nil {
                order.append(key)
            }
            map[key] = value
        }

        for part in existingCookie.split(separator: ";") {
            insertPair(String(part))
        }
        for setCookie in setCookies {
            insertPair(setCookie)
        }
        return order.compactMap { k in map[k].map { "\(k)=\($0)" } }.joined(separator: "; ")
    }

    static func buildHLSSegmentRetryURL(originalURL: URL, fallbackQuery: String?) -> URL? {
        guard originalURL.query?.isEmpty != false,
              let rawQuery = fallbackQuery?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawQuery.isEmpty else {
            return nil
        }
        var comps = URLComponents(url: originalURL, resolvingAgainstBaseURL: false)
        comps?.percentEncodedQuery = rawQuery
        return comps?.url
    }

    static func rewriteHLSManifest(
        _ manifest: String,
        baseURL: URL,
        rewriteURL: (URL) -> URL
    ) -> String {
        let lines = manifest.components(separatedBy: .newlines)
        let rewritten = lines.map { line -> String in
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return line }
            if trimmed.hasPrefix("#") {
                return rewriteURIAttributes(inTagLine: line, baseURL: baseURL, rewriteURL: rewriteURL)
            }
            guard let resolved = URL(string: trimmed, relativeTo: baseURL)?.absoluteURL else {
                return line
            }
            return rewriteURL(resolved).absoluteString
        }
        return rewritten.joined(separator: "\n")
    }

    private static func rewriteURIAttributes(
        inTagLine line: String,
        baseURL: URL,
        rewriteURL: (URL) -> URL
    ) -> String {
        guard let searchStart = line.range(of: "URI=\"") else {
            return line
        }
        let afterOpen = searchStart.upperBound
        guard let closeQuote = line[afterOpen...].firstIndex(of: "\"") else {
            return line
        }
        let rawURI = String(line[afterOpen..<closeQuote])
        guard let resolved = URL(string: rawURI, relativeTo: baseURL)?.absoluteURL else {
            return line
        }
        let replaced = rewriteURL(resolved).absoluteString
        var updated = line
        updated.replaceSubrange(afterOpen..<closeQuote, with: replaced)
        return updated
    }

    /// 将 ISO BMFF MP4 `stsd` 容器内的 `hev1` SampleEntry 类型字节无损原地改写为 Apple `AVPlayer` 支持的 `hvc1`。
    /// 严格校验 Box 长度、保留字段、`data_reference_index`、合理分辨率、`depth=0x0018`、`pre_defined=0xFFFF` 与子 Box `hvcC`，
    /// 避免误伤 `mdat` 媒体负载中的偶然字节序列。
    static func patchHEV1ToHVC1(in data: inout Data) -> Int {
        let start = data.startIndex
        let end = data.endIndex
        guard end - start >= 90 else { return 0 }
        var patched = 0
        var i = start + 4
        while i + 86 <= end {
            if data[i] == 0x68 && data[i + 1] == 0x65 && data[i + 2] == 0x76 && data[i + 3] == 0x31 {
                let boxSize = (UInt32(data[i - 4]) << 24)
                    | (UInt32(data[i - 3]) << 16)
                    | (UInt32(data[i - 2]) << 8)
                    | UInt32(data[i - 1])
                if boxSize >= 94 && boxSize <= 65536 {
                    let reservedZero = data[i + 4] == 0 && data[i + 5] == 0 && data[i + 6] == 0
                        && data[i + 7] == 0 && data[i + 8] == 0 && data[i + 9] == 0
                    let dataRefIdx = (UInt16(data[i + 10]) << 8) | UInt16(data[i + 11])
                    let width = (UInt16(data[i + 28]) << 8) | UInt16(data[i + 29])
                    let height = (UInt16(data[i + 30]) << 8) | UInt16(data[i + 31])
                    let depth = (UInt16(data[i + 78]) << 8) | UInt16(data[i + 79])
                    let preDefined = (UInt16(data[i + 80]) << 8) | UInt16(data[i + 81])
                    if reservedZero,
                       (1...255).contains(dataRefIdx),
                       (16...16384).contains(width),
                       (16...16384).contains(height),
                       depth == 0x0018,
                       preDefined == 0xFFFF {
                        let boxEnd = min(end, min(i + 240, i - 4 + Int(boxSize)))
                        var hasHVCC = false
                        if i + 82 + 4 <= boxEnd {
                            var j = i + 82
                            while j + 4 <= boxEnd {
                                if data[j] == 0x68 && data[j + 1] == 0x76 && data[j + 2] == 0x63 && data[j + 3] == 0x43 {
                                    hasHVCC = true
                                    break
                                }
                                j += 1
                            }
                        }
                        if hasHVCC {
                            data[i + 1] = 0x76
                            data[i + 2] = 0x63
                            patched += 1
                            i += 86
                            continue
                        }
                    }
                }
            }
            i += 1
        }
        return patched
    }
}
