import CryptoKit
import Foundation
import SwiftUI
import UIKit

// MARK: - High-Resolution Artwork URL Upgrader & Disk/Memory Cache

enum ArtworkURLUpgrader {
    /// Upgrades known CDN thumbnail URLs (Apple mzstatic, YouTube, NetEase) to high-res square/HD artwork.
    static func upgrade(_ url: URL?) -> URL? {
        guard let url else { return nil }
        let raw = url.absoluteString
        guard !raw.isEmpty else { return nil }

        // 1. Apple Music / iTunes mzstatic CDN -> 1200x1200bb.jpg (crisp on 3x Retina displays)
        if raw.contains("mzstatic.com") {
            let pattern = #"/\d+x\d+[^/]*\.(jpg|jpeg|png|webp)(\?.*)?$"#
            if let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) {
                let range = NSRange(raw.startIndex..., in: raw)
                if regex.firstMatch(in: raw, range: range) != nil {
                    let upgraded = regex.stringByReplacingMatches(
                        in: raw,
                        range: range,
                        withTemplate: "/1200x1200bb.jpg"
                    )
                    if let out = URL(string: upgraded) { return out }
                }
            }
            let fallback = raw
                .replacingOccurrences(of: "100x100bb", with: "1200x1200bb")
                .replacingOccurrences(of: "200x200bb", with: "1200x1200bb")
                .replacingOccurrences(of: "600x600bb", with: "1200x1200bb")
                .replacingOccurrences(of: "100x100", with: "1200x1200")
            return URL(string: fallback) ?? url
        }

        // 2. NetEase Cloud Music CDN -> 1000x1000
        if raw.contains("music.126.net") {
            let base = raw.components(separatedBy: "?").first ?? raw
            return URL(string: "\(base)?param=1000y1000") ?? url
        }

        // 3. YouTube / ytimg thumbnails -> hq720 / sddefault (avoid 120x90 or 320x180)
        if raw.contains("ytimg.com") || raw.contains("ggpht.com") {
            let upgraded = raw
                .replacingOccurrences(of: "/default.jpg", with: "/hqdefault.jpg")
                .replacingOccurrences(of: "/mqdefault.jpg", with: "/hqdefault.jpg")
            return URL(string: upgraded) ?? url
        }

        return url
    }

    /// Returns true if the URL is missing or comes from a low-res / non-square video thumbnail
    /// that benefits from async iTunes 1200x1200 square album artwork backfill.
    static func needsSquareArtworkBackfill(_ url: URL?) -> Bool {
        guard let raw = url?.absoluteString.lowercased(), !raw.isEmpty else { return true }
        return raw.contains("ytimg.com")
            || raw.contains("piped")
            || raw.contains("hdslb.com")
            || raw.contains("bilibili")
            || raw.contains("mqdefault")
            || raw.contains("hqdefault")
    }
}

actor ArtworkImageCache {
    static let shared = ArtworkImageCache()

    private let memory = NSCache<NSURL, UIImage>()
    private var inFlight: [URL: Task<UIImage?, Never>] = [:]
    private var backfillCache: [String: URL] = [:]
    private var inFlightBackfill: [String: Task<URL?, Never>] = [:]
    private var failedBackfillAt: [String: Date] = [:]

    private let diskDirectory: URL? = {
        guard let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else {
            return nil
        }
        let dir = caches.appendingPathComponent("GlassMusicArtwork", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    init() {
        memory.countLimit = 180
        memory.totalCostLimit = 90 * 1024 * 1024
    }

    /// 后台预取封面到内存/磁盘缓存，避免列表滚动时占位图长时间停留。
    nonisolated func prefetch(_ urls: [URL]) {
        for u in urls.prefix(30) {
            Task.detached(priority: .utility) { _ = await ArtworkImageCache.shared.image(for: u) }
        }
    }

    func image(for rawURL: URL) async -> UIImage? {
        let url = ArtworkURLUpgrader.upgrade(rawURL) ?? rawURL
        let key = url as NSURL

        if let cached = memory.object(forKey: key) {
            return cached
        }

        if let diskImage = loadFromDisk(for: url) {
            memory.setObject(diskImage, forKey: key, cost: imageCost(diskImage))
            return diskImage
        }

        if let existing = inFlight[url] {
            return await existing.value
        }

        let task = Task<UIImage?, Never> {
            var req = AudioService.request(url: url, timeout: 12)
            req.cachePolicy = .returnCacheDataElseLoad
            do {
                let (data, response) = try await URLSession.shared.data(for: req)
                if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                    return nil
                }
                guard let img = UIImage(data: data) else { return nil }
                saveToDisk(data: data, for: url)
                return img
            } catch {
                return nil
            }
        }
        inFlight[url] = task
        let result = await task.value
        inFlight[url] = nil

        if let result {
            memory.setObject(result, forKey: key, cost: imageCost(result))
        }
        return result
    }

    /// Looks up a crisp 1200x1200 square album cover via Apple Music / iTunes Search (primary official artwork source)
    /// for tracks whose artwork is missing or only a blurry 16:9 YouTube/Bilibili thumbnail.
    func backfillArtworkURL(title: String, artist: String) async -> URL? {
        let cleanTitle = ArtistNormalizer.cleanTitleForSearch(title)
        guard !cleanTitle.isEmpty else { return nil }
        let primaryArtist = ArtistNormalizer.primaryArtist(from: artist)
        let key = "\(cleanTitle.lowercased())|\(primaryArtist.lowercased())"
        if let hit = backfillCache[key] {
            return hit
        }
        if let failedAt = failedBackfillAt[key], Date().timeIntervalSince(failedAt) < 300 {
            return nil
        }
        if let existing = inFlightBackfill[key] {
            return await existing.value
        }
        let query = primaryArtist.isEmpty || primaryArtist == "SoundHelix" || primaryArtist == "未知艺人"
            ? cleanTitle
            : "\(cleanTitle) \(primaryArtist)"
        let task = Task<URL?, Never> {
            let results = await PublicMetadataService.searchTracks(query: query, limit: 8)
            let normTitle = ArtistNormalizer.toSimplifiedChinese(cleanTitle).lowercased()
                .filter { $0.isLetter || $0.isNumber }
            let normArtist = ArtistNormalizer.toSimplifiedChinese(primaryArtist).lowercased()
                .filter { $0.isLetter || $0.isNumber }
            let hasValidArtist = !normArtist.isEmpty && primaryArtist != "SoundHelix" && primaryArtist != "未知艺人"

            let matchingArtist: (Track) -> Bool = { cand in
                guard hasValidArtist else { return true }
                let candArtist = ArtistNormalizer.toSimplifiedChinese(cand.artist).lowercased()
                    .filter { $0.isLetter || $0.isNumber }
                guard !candArtist.isEmpty else { return false }
                return candArtist.contains(normArtist) || normArtist.contains(candArtist)
            }
            let matchingTitle: (Track) -> Bool = { cand in
                let candTitle = ArtistNormalizer.toSimplifiedChinese(ArtistNormalizer.cleanTitleForSearch(cand.title)).lowercased()
                    .filter { $0.isLetter || $0.isNumber }
                guard !candTitle.isEmpty, !normTitle.isEmpty else { return false }
                return candTitle == normTitle || candTitle.contains(normTitle) || normTitle.contains(candTitle)
            }

            // Strictly require artist match when artist is known — prevents same-title songs by different artists
            // (e.g. 刘佳《爱的就是你》 vs 王力宏《爱的就是你》) from polluting each other's album artwork.
            let best = results.first {
                matchingTitle($0) && matchingArtist($0) && !AudioService.isLikelyNonOriginal(candidateTitle: $0.title, expectedTitle: cleanTitle)
            } ?? results.first {
                matchingTitle($0) && matchingArtist($0)
            } ?? (hasValidArtist ? nil : results.first)

            if let art = best?.artworkURL {
                return ArtworkURLUpgrader.upgrade(art) ?? art
            }
            return nil
        }
        inFlightBackfill[key] = task
        let result = await task.value
        inFlightBackfill[key] = nil
        if let result {
            if backfillCache.count >= 512 {
                backfillCache.removeAll(keepingCapacity: true)
            }
            backfillCache[key] = result
            failedBackfillAt[key] = nil
        } else {
            if failedBackfillAt.count >= 512 {
                failedBackfillAt.removeAll(keepingCapacity: true)
            }
            failedBackfillAt[key] = Date()
        }
        return result
    }

    private func diskFileURL(for url: URL) -> URL? {
        guard let dir = diskDirectory else { return nil }
        let digest = SHA256.hash(data: Data(url.absoluteString.utf8))
        let name = digest.map { String(format: "%02x", $0) }.joined()
        return dir.appendingPathComponent("\(name).img")
    }

    private func loadFromDisk(for url: URL) -> UIImage? {
        guard let file = diskFileURL(for: url),
              let data = try? Data(contentsOf: file) else { return nil }
        return UIImage(data: data)
    }

    private func saveToDisk(data: Data, for url: URL) {
        guard let file = diskFileURL(for: url) else { return }
        try? data.write(to: file, options: .atomic)
    }

    private func imageCost(_ image: UIImage) -> Int {
        Int(image.size.width * image.size.height * image.scale * image.scale * 4)
    }
}

// MARK: - High-Res Cached Artwork View (replaces flickering AsyncImage)

struct CachedArtworkImage: View {
    let url: URL?
    var fallbackIcon: String = "music.note"
    @State private var loadedImage: UIImage?
    @State private var loadedURL: URL?

    var body: some View {
        Group {
            if let loadedImage {
                Image(uiImage: loadedImage)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFill()
                    .transition(.opacity.animation(.easeOut(duration: 0.22)))
            } else {
                ZStack {
                    LinearGradient(
                        colors: [
                            Color(red: 0.22, green: 0.14, blue: 0.30),
                            Color(red: 0.10, green: 0.08, blue: 0.16),
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                    Image(systemName: fallbackIcon)
                        .font(.system(size: 22, weight: .medium))
                        .foregroundStyle(Color.white.opacity(0.45))
                }
            }
        }
        .task(id: url) {
            guard let url else {
                loadedImage = nil
                loadedURL = nil
                return
            }
            if loadedURL != url { loadedImage = nil }
            if loadedURL == url, loadedImage != nil { return }
            let img = await ArtworkImageCache.shared.image(for: url)
            if !Task.isCancelled {
                loadedImage = img
                loadedURL = url
            }
        }
    }
}
