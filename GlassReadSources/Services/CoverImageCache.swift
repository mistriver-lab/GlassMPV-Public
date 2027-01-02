import CryptoKit
import Foundation
import ImageIO
import UIKit

public struct CoverCacheStats: Equatable, Sendable {
    public let imageCount: Int
    public let totalBytes: Int64

    public init(imageCount: Int = 0, totalBytes: Int64 = 0) {
        self.imageCount = imageCount
        self.totalBytes = totalBytes
    }

    public var formattedSize: String {
        ByteCountFormatter.string(fromByteCount: totalBytes, countStyle: .file)
    }
}

/// Fast main-actor L1 image cache backed by NSCache to eliminate AsyncImage flicker.
@MainActor
public final class CoverMemoryCache {
    public static let shared = CoverMemoryCache()

    private let cache: NSCache<NSString, UIImage> = {
        let c = NSCache<NSString, UIImage>()
        c.countLimit = 240
        c.totalCostLimit = 48 * 1024 * 1024
        return c
    }()

    public func image(forKey key: String) -> UIImage? {
        cache.object(forKey: key as NSString)
    }

    public func store(_ image: UIImage, forKey key: String) {
        let cost = Int(image.size.width * image.size.height * image.scale * image.scale * 4)
        cache.setObject(image, forKey: key as NSString, cost: max(1, cost))
    }

    public func removeAll() {
        cache.removeAllObjects()
    }
}

/// L2 persistent disk cover image cache with LRU eviction and Single-Flight download deduplication.
public actor CoverImageCache {
    public static let shared = CoverImageCache()

    private let diskDirectory: URL
    private let maxDiskBytes: Int64
    private let session: URLSession
    private var inFlightTasks: [String: Task<Data?, Never>] = [:]
    private var failedCooldowns: [String: Date] = [:]
    private var writesSinceLastQuotaCheck: Int = 0
    private let quotaCheckIntervalWrites: Int = 16
    private let failureCooldownSeconds: TimeInterval = 90

    public init(diskDirectory: URL? = nil, maxDiskBytes: Int64 = 100 * 1024 * 1024) {
        if let diskDirectory {
            self.diskDirectory = diskDirectory
        } else {
            let root = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            self.diskDirectory = root.appendingPathComponent("GlassReadCoverCache", isDirectory: true)
        }
        self.maxDiskBytes = max(10 * 1024 * 1024, maxDiskBytes)
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 12
        cfg.requestCachePolicy = .returnCacheDataElseLoad
        self.session = URLSession(configuration: cfg)
        try? FileManager.default.createDirectory(at: self.diskDirectory, withIntermediateDirectories: true)
    }

    public nonisolated static func cacheKey(for urlString: String) -> String {
        let digest = SHA256.hash(data: Data(urlString.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    private func fileURL(for key: String) -> URL {
        diskDirectory.appendingPathComponent(key + ".img")
    }

    public nonisolated static func downsampleImage(data: Data, maxPixelSize: CGFloat = 360) -> UIImage? {
        guard !data.isEmpty else { return nil }
        let clampedMax = max(80, min(1024, maxPixelSize))
        let sourceOptions: [CFString: Any] = [
            kCGImageSourceShouldCache: false
        ]
        if let source = CGImageSourceCreateWithData(data as CFData, sourceOptions as CFDictionary) {
            let thumbOptions: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: clampedMax
            ]
            if let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOptions as CFDictionary) {
                return UIImage(cgImage: cgImage)
            }
        }
        return UIImage(data: data)
    }

    public func loadImage(for urlString: String, maxPixelSize: CGFloat = 360) async -> UIImage? {
        guard let data = await loadImageData(for: urlString) else { return nil }
        return Self.downsampleImage(data: data, maxPixelSize: maxPixelSize)
    }

    public func loadImageData(for urlString: String) async -> Data? {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let url = URL(string: trimmed) else { return nil }
        let key = Self.cacheKey(for: trimmed)

        // L2 disk hit
        let diskURL = fileURL(for: key)
        if let diskData = try? Data(contentsOf: diskURL), !diskData.isEmpty {
            failedCooldowns.removeValue(forKey: key)
            touchFile(at: diskURL)
            return diskData
        }

        // Negative cooldown to avoid hammering broken cover URLs while scrolling.
        if let failedAt = failedCooldowns[key],
           Date().timeIntervalSince(failedAt) < failureCooldownSeconds {
            return nil
        }

        // Single-Flight deduplication
        if let existing = inFlightTasks[key] {
            return await existing.value
        }

        let task = Task<Data?, Never> { [session] in
            var req = URLRequest(url: url)
            req.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15", forHTTPHeaderField: "User-Agent")
            for attempt in 0..<2 {
                if Task.isCancelled { return nil }
                if let (data, resp) = try? await session.data(for: req),
                   let http = resp as? HTTPURLResponse,
                   (200..<300).contains(http.statusCode),
                   !data.isEmpty {
                    return data
                }
                if attempt == 0 {
                    try? await Task.sleep(for: .milliseconds(350))
                }
            }
            return nil
        }
        inFlightTasks[key] = task
        let fetched = await task.value
        inFlightTasks[key] = nil

        if let fetched, !fetched.isEmpty {
            failedCooldowns.removeValue(forKey: key)
            storeDiskData(fetched, forKey: key)
        } else {
            failedCooldowns[key] = Date()
        }
        return fetched
    }

    public func storeDiskData(_ data: Data, forKey key: String, forceQuotaCheck: Bool = false) {
        try? FileManager.default.createDirectory(at: diskDirectory, withIntermediateDirectories: true)
        let target = fileURL(for: key)
        try? data.write(to: target, options: .atomic)
        writesSinceLastQuotaCheck += 1
        if forceQuotaCheck || writesSinceLastQuotaCheck >= quotaCheckIntervalWrites {
            writesSinceLastQuotaCheck = 0
            enforceQuotaIfNeeded()
        }
    }

    public func stats() -> CoverCacheStats {
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(
            at: diskDirectory,
            includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else {
            return CoverCacheStats()
        }
        var count = 0
        var bytes: Int64 = 0
        for url in urls {
            guard let vals = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
                  vals.isRegularFile == true else { continue }
            count += 1
            bytes += Int64(vals.fileSize ?? 0)
        }
        return CoverCacheStats(imageCount: count, totalBytes: bytes)
    }

    public func clearAll() async {
        inFlightTasks.values.forEach { $0.cancel() }
        inFlightTasks.removeAll()
        failedCooldowns.removeAll()
        writesSinceLastQuotaCheck = 0
        try? FileManager.default.removeItem(at: diskDirectory)
        try? FileManager.default.createDirectory(at: diskDirectory, withIntermediateDirectories: true)
        await MainActor.run {
            CoverMemoryCache.shared.removeAll()
        }
    }

    private func touchFile(at url: URL) {
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
    }

    private func enforceQuotaIfNeeded() {
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(
            at: diskDirectory,
            includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else {
            return
        }
        var entries: [(url: URL, size: Int64, modified: Date)] = []
        var total: Int64 = 0
        for url in urls {
            guard let vals = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey]),
                  vals.isRegularFile == true else { continue }
            let size = Int64(vals.fileSize ?? 0)
            total += size
            entries.append((url, size, vals.contentModificationDate ?? .distantPast))
        }
        guard total > maxDiskBytes else { return }
        entries.sort { $0.modified < $1.modified }
        let target = Int64(Double(maxDiskBytes) * 0.80)
        for item in entries where total > target {
            try? fm.removeItem(at: item.url)
            total -= item.size
        }
    }
}
