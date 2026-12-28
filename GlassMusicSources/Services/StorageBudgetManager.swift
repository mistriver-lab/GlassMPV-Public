import Foundation
import SwiftUI

// MARK: - Storage Limit Budget & LRU Eviction (Coda-aligned)

enum StorageLimitCategory: String, CaseIterable, Identifiable, Hashable, Codable, Sendable {
    case artworkCache
    case urlCache
    case logs
    case offlineDownloads

    var id: String { rawValue }

    var title: String {
        switch self {
        case .artworkCache: return "封面缓存"
        case .urlCache: return "网络缓存"
        case .logs: return "诊断日志"
        case .offlineDownloads: return "离线下载"
        }
    }

    /// Only caches are auto-evictable; user-initiated offline downloads are always protected.
    var isAutoEvictable: Bool {
        switch self {
        case .artworkCache, .urlCache, .logs: return true
        case .offlineDownloads: return false
        }
    }
}

struct StorageUsageSnapshot: Equatable, Sendable {
    var artworkBytes: Int64 = 0
    var urlCacheBytes: Int64 = 0
    var logBytes: Int64 = 0
    var downloadBytes: Int64 = 0

    func bytes(for category: StorageLimitCategory) -> Int64 {
        switch category {
        case .artworkCache: return artworkBytes
        case .urlCache: return urlCacheBytes
        case .logs: return logBytes
        case .offlineDownloads: return downloadBytes
        }
    }

    var evictableBytes: Int64 { artworkBytes + urlCacheBytes + logBytes }
    var totalBytes: Int64 { evictableBytes + downloadBytes }
}

struct StorageLimitEvictionStep: Equatable, Sendable {
    let category: StorageLimitCategory
    let availableBytes: Int64
    let targetReclaimBytes: Int64
}

struct StorageLimitEvaluation: Equatable, Sendable {
    let totalBytes: Int64
    let evictableBytes: Int64
    let protectedBytes: Int64
    let limitBytes: Int64
    let bytesToReclaim: Int64
    let steps: [StorageLimitEvictionStep]
    let exceedsLimitEvenAfterEviction: Bool
}

enum StorageLimitPlanner {
    /// Plans ordered LRU eviction steps for auto-evictable caches while protecting offline downloads.
    /// Eviction order: `urlCache` -> `artworkCache` -> `logs`.
    static func evaluate(usage: StorageUsageSnapshot, limitBytes: Int64) -> StorageLimitEvaluation {
        let safeLimit = max(0, limitBytes)
        let evictable = max(0, usage.evictableBytes)
        let protected = max(0, usage.downloadBytes)
        let total = evictable + protected

        guard safeLimit > 0, evictable > safeLimit else {
            return StorageLimitEvaluation(
                totalBytes: total,
                evictableBytes: evictable,
                protectedBytes: protected,
                limitBytes: safeLimit,
                bytesToReclaim: 0,
                steps: [],
                exceedsLimitEvenAfterEviction: false
            )
        }

        // Reclaim down to 85% of budget to avoid thrashing on every single artwork write.
        let targetBytes = Int64(Double(safeLimit) * 0.85)
        let needed = max(0, evictable - targetBytes)
        var remaining = needed
        var steps: [StorageLimitEvictionStep] = []

        for category in [StorageLimitCategory.urlCache, .artworkCache, .logs] {
            guard remaining > 0 else { break }
            let avail = max(0, usage.bytes(for: category))
            guard avail > 0 else { continue }
            let reclaim = min(avail, remaining)
            steps.append(StorageLimitEvictionStep(category: category, availableBytes: avail, targetReclaimBytes: reclaim))
            remaining -= reclaim
        }

        return StorageLimitEvaluation(
            totalBytes: total,
            evictableBytes: evictable,
            protectedBytes: protected,
            limitBytes: safeLimit,
            bytesToReclaim: needed,
            steps: steps,
            exceedsLimitEvenAfterEviction: remaining > 0
        )
    }

    static func formatBytes(_ bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useKB, .useMB, .useGB]
        formatter.countStyle = .file
        return formatter.string(fromByteCount: max(0, bytes))
    }
}

@MainActor
final class StorageBudgetManager: ObservableObject {
    static let shared = StorageBudgetManager()

    /// Cache budget in MB (`0` means unlimited). Default: 256 MB.
    @AppStorage("GlassMusic.cacheBudgetMB") var cacheBudgetMB: Int = 256
    @Published private(set) var snapshot = StorageUsageSnapshot()
    @Published private(set) var isBusy = false

    static let budgetOptionsMB: [Int] = [128, 256, 512, 1024, 0]

    private init() {}

    var limitBytes: Int64 {
        cacheBudgetMB <= 0 ? 0 : Int64(cacheBudgetMB) * 1_048_576
    }

    func refreshUsage() async -> StorageUsageSnapshot {
        let measured = await Task.detached(priority: .utility) {
            Self.measureDiskUsageSync()
        }.value
        snapshot = measured
        return measured
    }

    @discardableResult
    func enforceBudgetIfNeeded() async -> Int64 {
        let current = await refreshUsage()
        let plan = StorageLimitPlanner.evaluate(usage: current, limitBytes: limitBytes)
        guard plan.bytesToReclaim > 0, !plan.steps.isEmpty else { return 0 }

        isBusy = true
        defer { isBusy = false }

        let reclaimed = await Task.detached(priority: .utility) {
            Self.executeEvictionStepsSync(plan.steps)
        }.value
        _ = await refreshUsage()
        if reclaimed > 0 {
            await AppLogger.shared.log(
                .player,
                "缓存预算自动清理完成：释放 \(StorageLimitPlanner.formatBytes(reclaimed))（预算 \(cacheBudgetMB) MB）"
            )
        }
        return reclaimed
    }

    @discardableResult
    func clearEvictableCaches() async -> Int64 {
        isBusy = true
        defer { isBusy = false }

        let before = await refreshUsage()
        let steps: [StorageLimitEvictionStep] = [
            StorageLimitEvictionStep(category: .urlCache, availableBytes: before.urlCacheBytes, targetReclaimBytes: before.urlCacheBytes),
            StorageLimitEvictionStep(category: .artworkCache, availableBytes: before.artworkBytes, targetReclaimBytes: before.artworkBytes),
            StorageLimitEvictionStep(category: .logs, availableBytes: before.logBytes, targetReclaimBytes: before.logBytes),
        ].filter { $0.availableBytes > 0 }

        let reclaimed = await Task.detached(priority: .utility) {
            Self.executeEvictionStepsSync(steps)
        }.value
        _ = await refreshUsage()
        return reclaimed
    }

    // MARK: - Detached Disk Helpers

    nonisolated private static func artworkDirectory() -> URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("GlassMusicArtwork", isDirectory: true)
    }

    nonisolated private static func lockScreenPostersDirectory() -> URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("LockScreenPosters", isDirectory: true)
    }

    nonisolated private static func logFileURL() -> URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("GlassMusic-diag.log")
    }

    nonisolated private static func downloadsDirectory() -> URL? {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first?
            .appendingPathComponent("Downloads", isDirectory: true)
    }

    nonisolated private static func directorySize(_ dir: URL?) -> Int64 {
        guard let dir, FileManager.default.fileExists(atPath: dir.path) else { return 0 }
        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey]
        guard let enumerator = FileManager.default.enumerator(
            at: dir,
            includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles]
        ) else { return 0 }
        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            guard let vals = try? fileURL.resourceValues(forKeys: Set(keys)),
                  vals.isRegularFile == true,
                  let size = vals.fileSize else { continue }
            total += Int64(size)
        }
        return total
    }

    nonisolated private static func measureDiskUsageSync() -> StorageUsageSnapshot {
        let artwork = directorySize(artworkDirectory()) + directorySize(lockScreenPostersDirectory())
        let urlCache = Int64(URLCache.shared.currentDiskUsage)
        let logSize: Int64 = {
            guard let url = logFileURL(),
                  let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
                  let size = attrs[.size] as? NSNumber else { return 0 }
            return size.int64Value
        }()
        let downloads = directorySize(downloadsDirectory())
        return StorageUsageSnapshot(
            artworkBytes: artwork,
            urlCacheBytes: urlCache,
            logBytes: logSize,
            downloadBytes: downloads
        )
    }

    nonisolated private static func executeEvictionStepsSync(_ steps: [StorageLimitEvictionStep]) -> Int64 {
        var totalReclaimed: Int64 = 0
        for step in steps where step.targetReclaimBytes > 0 {
            switch step.category {
            case .urlCache:
                let before = Int64(URLCache.shared.currentDiskUsage)
                URLCache.shared.removeAllCachedResponses()
                totalReclaimed += max(0, before - Int64(URLCache.shared.currentDiskUsage))
            case .artworkCache:
                let reclaimedPosters = evictDirectoryLRU(lockScreenPostersDirectory(), targetBytes: step.targetReclaimBytes)
                let remaining = max(0, step.targetReclaimBytes - reclaimedPosters)
                totalReclaimed += reclaimedPosters + evictDirectoryLRU(artworkDirectory(), targetBytes: remaining)
            case .logs:
                if let url = logFileURL(),
                   let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
                   let size = attrs[.size] as? NSNumber {
                    try? FileManager.default.removeItem(at: url)
                    totalReclaimed += size.int64Value
                }
            case .offlineDownloads:
                break
            }
        }
        return totalReclaimed
    }

    /// Deletes least-recently-modified files in `dir` until at least `targetBytes` have been reclaimed.
    nonisolated static func evictDirectoryLRU(_ dir: URL?, targetBytes: Int64) -> Int64 {
        guard let dir, targetBytes > 0, FileManager.default.fileExists(atPath: dir.path) else { return 0 }
        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey, .contentAccessDateKey]
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles]
        ) else { return 0 }

        struct Entry {
            let url: URL
            let size: Int64
            let lastUsed: Date
        }

        var entries: [Entry] = []
        for url in urls {
            guard let vals = try? url.resourceValues(forKeys: Set(keys)),
                  vals.isRegularFile == true,
                  let size = vals.fileSize else { continue }
            let date = vals.contentAccessDate ?? vals.contentModificationDate ?? .distantPast
            entries.append(Entry(url: url, size: Int64(size), lastUsed: date))
        }

        entries.sort { $0.lastUsed < $1.lastUsed }
        var reclaimed: Int64 = 0
        for item in entries {
            guard reclaimed < targetBytes else { break }
            if (try? FileManager.default.removeItem(at: item.url)) != nil {
                reclaimed += item.size
            }
        }
        return reclaimed
    }
}
