import AVFoundation
import Foundation
import UniformTypeIdentifiers

// MARK: - Native AVAssetResourceLoaderDelegate for Bilibili DASH (.m4s) Audio Streams
//
// Why this is required on iOS:
//  * Bilibili DASH audio streams (`fnval=16`) are standard fMP4 AAC containers (`audio/mp4`, `mp4a.40.2`),
//    but their CDN URLs end in `.m4s` and often return `application/octet-stream`.
//  * iOS `AVPlayer` rejects `.m4s` URLs directly with AVErrorInvalidSourceMedia / Cannot Open.
//  * By routing `bili-dash:` URLs through a custom scheme (`gm-bili-m4a://`) with this
//    `AVAssetResourceLoaderDelegate`, we explicitly declare `UTType.mpeg4Audio.identifier`
//    (`public.mpeg-4-audio`), support HTTP Range streaming/seeking, and attach Bilibili's
//    required `Referer` and `User-Agent` headers.

private final class BilibiliWeakSessionProxy: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    weak var owner: BilibiliDashAssetLoader?

    init(owner: BilibiliDashAssetLoader) {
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

final class BilibiliDashAssetLoader: NSObject, AVAssetResourceLoaderDelegate, URLSessionDataDelegate, AudioStreamAssetLoader, @unchecked Sendable {
    static let customScheme = "gm-bili-m4a"

    let queue = DispatchQueue(label: "com.glassmusic.bili-dash-loader")
    private let originURL: URL
    private let headers: [String: String]
    private var session: URLSession!
    private var requestsByTaskID: [Int: AVAssetResourceLoadingRequest] = [:]
    private var tasksByRequestID: [ObjectIdentifier: URLSessionDataTask] = [:]
    private var cachedTotalLength: Int64?
    private var isCancelled = false

    static func makeAsset(for url: URL, headers: [String: String]) -> (asset: AVURLAsset, loader: BilibiliDashAssetLoader)? {
        guard var comps = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        comps.scheme = customScheme
        guard let proxyURL = comps.url else { return nil }
        let loader = BilibiliDashAssetLoader(originURL: url, headers: headers)
        let asset = AVURLAsset(url: proxyURL)
        asset.resourceLoader.setDelegate(loader, queue: loader.queue)
        return (asset, loader)
    }

    init(originURL: URL, headers: [String: String]) {
        self.originURL = originURL
        self.headers = headers
        super.init()
        let delegateQueue = OperationQueue()
        delegateQueue.underlyingQueue = queue
        delegateQueue.maxConcurrentOperationCount = 1
        self.session = URLSession(configuration: .default, delegate: BilibiliWeakSessionProxy(owner: self), delegateQueue: delegateQueue)
    }

    deinit {
        session?.invalidateAndCancel()
    }

    func cancelAll() {
        queue.async { [weak self] in
            guard let self else { return }
            self.isCancelled = true
            let pendingRequests = Array(self.requestsByTaskID.values)
            for (_, task) in self.tasksByRequestID {
                task.cancel()
            }
            self.tasksByRequestID.removeAll()
            self.requestsByTaskID.removeAll()
            for req in pendingRequests where !req.isFinished && !req.isCancelled {
                req.finishLoading(with: NSError(
                    domain: NSURLErrorDomain,
                    code: NSURLErrorCancelled,
                    userInfo: nil
                ))
            }
            self.session.invalidateAndCancel()
        }
    }

    // MARK: - AVAssetResourceLoaderDelegate

    func resourceLoader(
        _ resourceLoader: AVAssetResourceLoader,
        shouldWaitForLoadingOfRequestedResource loadingRequest: AVAssetResourceLoadingRequest
    ) -> Bool {
        guard !isCancelled else { return false }
        var req = URLRequest(url: originURL)
        req.timeoutInterval = 15
        req.cachePolicy = .reloadIgnoringLocalCacheData
        for (k, v) in headers {
            req.setValue(v, forHTTPHeaderField: k)
        }
        if req.value(forHTTPHeaderField: "Referer") == nil {
            req.setValue("https://www.bilibili.com/", forHTTPHeaderField: "Referer")
        }

        if let dataRequest = loadingRequest.dataRequest {
            let start = max(0, dataRequest.requestedOffset)
            if dataRequest.requestsAllDataToEndOfResource {
                req.setValue("bytes=\(start)-", forHTTPHeaderField: "Range")
            } else {
                let len = max(1, Int64(dataRequest.requestedLength))
                let end = start + len - 1
                req.setValue("bytes=\(start)-\(end)", forHTTPHeaderField: "Range")
            }
        } else {
            req.setValue("bytes=0-1", forHTTPHeaderField: "Range")
        }

        let task = session.dataTask(with: req)
        let reqKey = ObjectIdentifier(loadingRequest)
        requestsByTaskID[task.taskIdentifier] = loadingRequest
        tasksByRequestID[reqKey] = task
        task.resume()
        return true
    }

    func resourceLoader(
        _ resourceLoader: AVAssetResourceLoader,
        didCancel loadingRequest: AVAssetResourceLoadingRequest
    ) {
        let reqKey = ObjectIdentifier(loadingRequest)
        if let task = tasksByRequestID.removeValue(forKey: reqKey) {
            requestsByTaskID.removeValue(forKey: task.taskIdentifier)
            task.cancel()
        }
    }

    // MARK: - URLSessionDataDelegate (all callbacks execute on `queue`)

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        guard let loadingRequest = requestsByTaskID[dataTask.taskIdentifier] else {
            completionHandler(.cancel)
            return
        }

        if let http = response as? HTTPURLResponse {
            guard (200..<300).contains(http.statusCode) else {
                requestsByTaskID.removeValue(forKey: dataTask.taskIdentifier)
                tasksByRequestID.removeValue(forKey: ObjectIdentifier(loadingRequest))
                loadingRequest.finishLoading(with: NSError(
                    domain: "BilibiliDashAssetLoader",
                    code: http.statusCode,
                    userInfo: [NSLocalizedDescriptionKey: "B站音频流返回 HTTP \(http.statusCode)"]
                ))
                completionHandler(.cancel)
                return
            }

            let requestedStart = max(0, loadingRequest.dataRequest?.requestedOffset ?? 0)
            if requestedStart > 0 && http.statusCode == 200 {
                requestsByTaskID.removeValue(forKey: dataTask.taskIdentifier)
                tasksByRequestID.removeValue(forKey: ObjectIdentifier(loadingRequest))
                loadingRequest.finishLoading(with: NSError(
                    domain: "BilibiliDashAssetLoader",
                    code: 416,
                    userInfo: [NSLocalizedDescriptionKey: "B站音频流不支持 Range 跳转（返回 HTTP 200）"]
                ))
                completionHandler(.cancel)
                return
            }

            let totalLength = Self.parseTotalLength(from: http) ?? cachedTotalLength ?? max(response.expectedContentLength, 0)
            if totalLength > 0 {
                cachedTotalLength = totalLength
            }

            if let info = loadingRequest.contentInformationRequest {
                info.contentType = UTType.mpeg4Audio.identifier
                info.isByteRangeAccessSupported = true
                if totalLength > 0 {
                    info.contentLength = totalLength
                }
            }
        }

        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard let loadingRequest = requestsByTaskID[dataTask.taskIdentifier] else { return }
        loadingRequest.dataRequest?.respond(with: data)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let loadingRequest = requestsByTaskID.removeValue(forKey: task.taskIdentifier) else { return }
        tasksByRequestID.removeValue(forKey: ObjectIdentifier(loadingRequest))

        if let error {
            let nsErr = error as NSError
            if nsErr.domain == NSURLErrorDomain && nsErr.code == NSURLErrorCancelled {
                if !loadingRequest.isFinished && !loadingRequest.isCancelled {
                    loadingRequest.finishLoading(with: error)
                }
                return
            }
            loadingRequest.finishLoading(with: error)
        } else {
            loadingRequest.finishLoading()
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
