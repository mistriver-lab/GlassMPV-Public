import AVFoundation
import Foundation

// MARK: - Downloads / offline cache (Spotube: freely downloadable tracks)
//
// Files live in Documents/Downloads/<safe track id>.<ext>. The player
// checks for a local file BEFORE resolving Piped / YouTube / NetEase, so
// a downloaded track plays offline with no network at all.

struct DownloadedTrack: Identifiable, Codable {
    var id: String
    var track: Track
    var fileName: String
    var sizeBytes: Int64
    var downloadedAt: Date
}

@MainActor
final class DownloadManager: ObservableObject {
    @Published private(set) var downloads: [DownloadedTrack] = []
    @Published private(set) var downloadingIDs: Set<String> = []
    @Published private(set) var downloadProgress: [String: Double] = [:]
    @Published private(set) var downloadError: String?
    @Published private(set) var downloadNotice: String?

    private struct SavedData: Codable {
        var downloads: [DownloadedTrack] = []
    }

    private static let fileExtensions = ["mp3", "m4a", "aac", "flac", "wav"]

    private var fileURL: URL? {
        guard let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else { return nil }
        return dir.appendingPathComponent("glassmusic-downloads.json")
    }

    static func downloadsDirectory() -> URL? {
        guard let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else { return nil }
        return dir.appendingPathComponent("Downloads", isDirectory: true)
    }

    nonisolated static func safeBaseName(for track: Track) -> String {
        let sanitized = track.id
            .replacingOccurrences(of: ":", with: "_")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "\\", with: "_")
            .replacingOccurrences(of: "?", with: "_")
            .replacingOccurrences(of: "..", with: "_")
            .replacingOccurrences(of: "\0", with: "")
        return sanitized.isEmpty ? "track" : sanitized
    }

    /// Local file for a track, if one was downloaded (any known extension).
    static func localFileURL(for track: Track) -> URL? {
        guard let dir = downloadsDirectory() else { return nil }
        let base = safeBaseName(for: track)
        for ext in fileExtensions {
            let url = dir.appendingPathComponent("\(base).\(ext)")
            if FileManager.default.fileExists(atPath: url.path) {
                return url
            }
        }
        return nil
    }

    static func isDownloaded(_ track: Track) -> Bool {
        localFileURL(for: track) != nil
    }

    init() {
        load()
        // Drop stale entries whose file was deleted outside the app.
        let before = downloads.count
        downloads = downloads.filter { entry in
            guard let dir = Self.downloadsDirectory() else { return false }
            return FileManager.default.fileExists(atPath: dir.appendingPathComponent(entry.fileName).path)
        }
        if downloads.count != before {
            save()
        }
    }

    private func load() {
        guard let url = fileURL,
              let data = try? Data(contentsOf: url),
              let saved = try? JSONDecoder().decode(SavedData.self, from: data) else { return }
        downloads = saved.downloads
    }

    private func save() {
        guard let url = fileURL else { return }
        if let data = try? JSONEncoder().encode(SavedData(downloads: downloads)) {
            try? data.write(to: url, options: .atomic)
        }
    }

    func isDownloaded(_ track: Track) -> Bool {
        downloads.contains { $0.id == track.id } || Self.isDownloaded(track)
    }

    func sizeString(for track: Track) -> String? {
        guard let entry = downloads.first(where: { $0.id == track.id }) else { return nil }
        return ByteCountFormatter.string(fromByteCount: entry.sizeBytes, countStyle: .file)
    }

    func download(_ track: Track, resolvedURL: URL?, headers: [String: String] = [:]) async {
        downloadError = nil
        downloadNotice = nil
        if isDownloaded(track) {
            downloadNotice = "已经下载过了，可离线播放。"
            return
        }
        guard !downloadingIDs.contains(track.id) else {
            downloadNotice = "正在下载中，请稍候。"
            return
        }
        downloadingIDs.insert(track.id)
        downloadProgress[track.id] = 0.02
        defer {
            downloadingIDs.remove(track.id)
            downloadProgress.removeValue(forKey: track.id)
        }

        var url = resolvedURL ?? track.directAudioURL
        var effectiveHeaders = headers
        var resolvedFormat: AudioStreamFormat? = nil
        if url == nil {
            if let resolved = await AudioService.resolve(track) {
                url = resolved.url
                effectiveHeaders = resolved.headers
                resolvedFormat = resolved.format
            }
        }
        guard let sourceURL = url else {
            downloadError = "这首歌暂不支持下载。"
            return
        }
        let lowerExt = sourceURL.pathExtension.lowercased()
        if resolvedFormat == .hls || lowerExt == "m3u8" || lowerExt == "mpd" || lowerExt == "m4s" {
            downloadError = "当前音源为流媒体分片（HLS/DASH），暂不支持离线下载。"
            return
        }
        guard let dir = Self.downloadsDirectory() else {
            downloadError = "无法创建下载文件夹。"
            return
        }
        do {
            var req = AudioService.request(url: sourceURL, timeout: 90)
            for (k, v) in effectiveHeaders { req.setValue(v, forHTTPHeaderField: k) }
            let downloadRequest = req
            downloadProgress[track.id] = 0.15

            let ext = Self.fileExtensions.contains(lowerExt) ? lowerExt : "m4a"
            let fileName = "\(Self.safeBaseName(for: track)).\(ext)"
            let dest = dir.appendingPathComponent(fileName)

            // Stream directly to a temporary file off the MainActor to prevent UI stalls and RAM spikes.
            let finalSize: Int64 = try await Task.detached(priority: .userInitiated) {
                let (tempURL, response) = try await URLSession.shared.download(for: downloadRequest)
                defer { try? FileManager.default.removeItem(at: tempURL) }

                if let http = response as? HTTPURLResponse {
                    guard (200..<300).contains(http.statusCode) else {
                        throw NSError(
                            domain: "DownloadManager",
                            code: http.statusCode,
                            userInfo: [NSLocalizedDescriptionKey: "HTTP \(http.statusCode)"]
                        )
                    }
                    let mime = (http.mimeType ?? "").lowercased()
                    if mime.contains("text/html") || mime.contains("application/json") || mime.contains("text/plain") {
                        throw NSError(
                            domain: "DownloadManager",
                            code: -2,
                            userInfo: [NSLocalizedDescriptionKey: "Invalid audio MIME: \(mime)"]
                        )
                    }
                }

                let attrs = try FileManager.default.attributesOfItem(atPath: tempURL.path)
                let size = (attrs[.size] as? NSNumber)?.int64Value ?? 0
                guard size >= 4096 else {
                    throw NSError(
                        domain: "DownloadManager",
                        code: -3,
                        userInfo: [NSLocalizedDescriptionKey: "Downloaded file too small (\(size) bytes)"]
                    )
                }

                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                if FileManager.default.fileExists(atPath: dest.path) {
                    try FileManager.default.removeItem(at: dest)
                }
                try FileManager.default.moveItem(at: tempURL, to: dest)
                return size
            }.value

            downloadProgress[track.id] = 1.0
            let entry = DownloadedTrack(
                id: track.id,
                track: track,
                fileName: fileName,
                sizeBytes: finalSize,
                downloadedAt: Date()
            )
            downloads.removeAll { $0.id == track.id }
            downloads.insert(entry, at: 0)
            save()
            downloadNotice = "已下载，可离线播放。"
        } catch {
            downloadError = "下载失败（\(error.localizedDescription)），请检查网络或代理后重试。"
        }
    }

    func importLocalFile(from url: URL) async -> Track? {
        downloadError = nil
        downloadNotice = nil
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        guard let dir = Self.downloadsDirectory() else {
            downloadError = "无法访问本地音乐目录。"
            return nil
        }
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let ext = url.pathExtension.lowercased()
            let safeExt = Self.fileExtensions.contains(ext) ? ext : "mp3"
            let title = url.deletingPathExtension().lastPathComponent
            let trackID = "local:\(UUID().uuidString)"
            let base = trackID.replacingOccurrences(of: ":", with: "_")
            let fileName = "\(base).\(safeExt)"
            let dest = dir.appendingPathComponent(fileName)
            if FileManager.default.fileExists(atPath: dest.path) {
                try FileManager.default.removeItem(at: dest)
            }
            try FileManager.default.copyItem(at: url, to: dest)
            let attrs = try? FileManager.default.attributesOfItem(atPath: dest.path)
            let sizeBytes = (attrs?[.size] as? Int64) ?? 0
            let asset = AVURLAsset(url: dest)
            let seconds = try? await asset.load(.duration).seconds
            let duration = (seconds?.isFinite == true && (seconds ?? 0) > 0) ? seconds : nil
            let metadata = (try? await asset.load(.commonMetadata)) ?? []
            var metaTitle: String?
            var metaArtist: String?
            var metaAlbum: String?
            for item in metadata {
                guard let key = item.commonKey else { continue }
                if let str = try? await item.load(.stringValue), !str.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    switch key {
                    case .commonKeyTitle: metaTitle = str
                    case .commonKeyArtist: metaArtist = str
                    case .commonKeyAlbumName: metaAlbum = str
                    default: break
                    }
                }
            }
            let finalTitle = metaTitle ?? (title.isEmpty ? "本地音频" : title)
            let finalArtist = metaArtist ?? "本地导入"
            let finalAlbum = metaAlbum ?? "本地文件"
            let track = Track(id: trackID, title: finalTitle, artist: finalArtist, album: finalAlbum, duration: duration, directAudioURL: dest)
            let entry = DownloadedTrack(id: track.id, track: track, fileName: fileName, sizeBytes: sizeBytes, downloadedAt: Date())
            downloads.insert(entry, at: 0)
            save()
            downloadNotice = "已导入本地音频：\(track.displayTitle)"
            await AppLogger.shared.log(.player, "Imported local file '\(fileName)' (\(sizeBytes) bytes)")
            return track
        } catch {
            downloadError = "导入失败：\(error.localizedDescription)"
            await AppLogger.shared.log(.player, "Import failed: \(error.localizedDescription)")
            return nil
        }
    }

    func deleteDownload(_ track: Track) {
        if let dir = Self.downloadsDirectory(),
           let entry = downloads.first(where: { $0.id == track.id }) {
            try? FileManager.default.removeItem(at: dir.appendingPathComponent(entry.fileName))
        }
        if let local = Self.localFileURL(for: track) {
            try? FileManager.default.removeItem(at: local)
        }
        downloads.removeAll { $0.id == track.id }
        save()
    }
}
