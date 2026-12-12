import Foundation

enum CloudOfflineDownloader: Sendable {
    static func formatProgressText(title: String, written: Int64, expected: Int64) -> String {
        let writtenStr = ByteCountFormatter.string(fromByteCount: max(0, written), countStyle: .file)
        if expected > 0 {
            let pct = Int(min(100, max(0, (Double(written) / Double(expected)) * 100.0)))
            let totalStr = ByteCountFormatter.string(fromByteCount: expected, countStyle: .file)
            return "正在离线缓存《\(title)》 \(pct)% (\(writtenStr) / \(totalStr))"
        }
        return "正在离线缓存《\(title)》 已下载 \(writtenStr)"
    }

    static func downloadToSandbox(
        stream: ResolvedPlaybackStream,
        suggestedFilename: String,
        session: URLSession? = nil,
        onProgress: (@Sendable (Int64, Int64) -> Void)? = nil
    ) async throws -> URL {
        if stream.isHLS || stream.url.pathExtension.lowercased() == "m3u8" {
            throw MediaSourceClientError.serverError("HLS 分片流暂不支持单文件离线缓存，请切换到「原画直链」后缓存。")
        }
        var req = URLRequest(url: stream.url, timeoutInterval: 60)
        for (k, v) in stream.headers {
            req.setValue(v, forHTTPHeaderField: k)
        }

        let destURL = try buildDestinationURL(suggestedFilename: suggestedFilename)

        if let customSession = session {
            let (tempURL, resp) = try await customSession.download(for: req)
            try validateOfflineHTTPResponse(resp)
            if FileManager.default.fileExists(atPath: destURL.path) {
                try FileManager.default.removeItem(at: destURL)
            }
            try FileManager.default.moveItem(at: tempURL, to: destURL)
            return destURL
        }

        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 60
        config.timeoutIntervalForResource = 6 * 3600
        let delegate = OfflineDownloadDelegate(destURL: destURL, onProgress: onProgress)
        let dlSession = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        defer { dlSession.finishTasksAndInvalidate() }

        let task = dlSession.downloadTask(with: req)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                delegate.setContinuation(continuation)
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
    }

    private static func buildDestinationURL(suggestedFilename: String) throws -> URL {
        try FileManager.default.createDirectory(
            at: LocalMediaImporter.importsDirectory,
            withIntermediateDirectories: true
        )
        let ext = (suggestedFilename as NSString).pathExtension
        let safeExt = ext.isEmpty ? "mp4" : ext
        let baseName = ((suggestedFilename as NSString).deletingPathExtension)
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: ":", with: "_")
        let safeName = baseName.isEmpty ? "cloud_video" : baseName
        return LocalMediaImporter.importsDirectory.appendingPathComponent("\(safeName)_\(Int(Date().timeIntervalSince1970)).\(safeExt)")
    }
}

private func validateOfflineHTTPResponse(_ response: URLResponse?) throws {
    guard let http = response as? HTTPURLResponse else { return }
    guard (200...299).contains(http.statusCode) else {
        if http.statusCode == 401 || http.statusCode == 403 {
            throw MediaSourceClientError.invalidCredentials("离线缓存 鉴权失败（HTTP \(http.statusCode)），请检查账号或 Cookie。")
        }
        throw MediaSourceClientError.serverError("离线缓存 请求失败（HTTP \(http.statusCode)）")
    }
}

private final class OfflineDownloadDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let destURL: URL
    private let onProgress: (@Sendable (Int64, Int64) -> Void)?
    private let lock = NSLock()
    private var continuation: CheckedContinuation<URL, Error>?
    private var lastReportedAt: Date = .distantPast
    private var didMoveFile = false

    init(destURL: URL, onProgress: (@Sendable (Int64, Int64) -> Void)?) {
        self.destURL = destURL
        self.onProgress = onProgress
    }

    func setContinuation(_ continuation: CheckedContinuation<URL, Error>) {
        lock.lock()
        self.continuation = continuation
        lock.unlock()
    }

    private func finish(with result: Result<URL, Error>) {
        lock.lock()
        let cont = continuation
        continuation = nil
        lock.unlock()
        cont?.resume(with: result)
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        let now = Date()
        lock.lock()
        let shouldReport = now.timeIntervalSince(lastReportedAt) >= 0.25
        if shouldReport { lastReportedAt = now }
        lock.unlock()
        if shouldReport {
            onProgress?(totalBytesWritten, totalBytesExpectedToWrite)
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        do {
            try validateOfflineHTTPResponse(downloadTask.response)
            if FileManager.default.fileExists(atPath: destURL.path) {
                try FileManager.default.removeItem(at: destURL)
            }
            try FileManager.default.moveItem(at: location, to: destURL)
            lock.lock(); didMoveFile = true; lock.unlock()
            finish(with: .success(destURL))
        } catch {
            finish(with: .failure(error))
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error {
            finish(with: .failure(error))
            return
        }
        lock.lock(); let moved = didMoveFile; lock.unlock()
        if !moved {
            finish(with: .failure(MediaSourceClientError.serverError("离线缓存未生成本地文件")))
        }
    }
}
