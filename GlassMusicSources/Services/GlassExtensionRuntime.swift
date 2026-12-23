import Compression
import CryptoKit
import Foundation
@preconcurrency import JavaScriptCore

// MARK: - GlassMusic Native Extension Runtime (Zero External Dependencies)
//
// Pure native iOS Swift 6 extension sandbox built on Apple's JavaScriptCore,
// Compression, CryptoKit, CommonCrypto, and URLSession.
// Cleanly decouples:
//   - Track A: Account & Catalog Extensions (auth, home, search, library, lyrics)
//   - Track B: Standalone Audio Source Extensions (playback.audio, zero-login capable)
// Silently compatible with standard ZIP-based JS extension packages (plugin.json + index.js).

// MARK: - Pure Swift ZIP Archive Reader (Compression Framework)

enum GlassZipError: Error, LocalizedError, Sendable {
    case invalidArchive(String)
    case unsupportedCompression(UInt16)
    case decompressionFailed(String)
    case unsafeEntryPath(String)
    case entryTooLarge(String)

    var errorDescription: String? {
        switch self {
        case .invalidArchive(let msg): return "扩展包格式无效：\(msg)"
        case .unsupportedCompression(let method): return "不支持的压缩方式：\(method)"
        case .decompressionFailed(let name): return "解压文件失败：\(name)"
        case .unsafeEntryPath(let name): return "不安全的压缩包路径：\(name)"
        case .entryTooLarge(let name): return "扩展文件过大：\(name)"
        }
    }
}

enum GlassZipArchive {
    private static let eocdSignature: UInt32 = 0x06054b50
    private static let centralDirSignature: UInt32 = 0x02014b50
    private static let localHeaderSignature: UInt32 = 0x04034b50
    private static let maxUncompressedEntryBytes: Int = 20 * 1024 * 1024

    static func sha256Hex(of data: Data) -> String {
        let digest = SHA256.hash(data: data)
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    /// Extracts all non-directory entries from a standard ZIP archive into an in-memory dictionary.
    static func extractEntries(from data: Data) throws -> [String: Data] {
        guard data.count >= 22 else {
            throw GlassZipError.invalidArchive("文件过小")
        }

        let bytes = [UInt8](data)
        let eocdOffset = try findEOCDOffset(in: bytes)
        let entryCount = Int(readUInt16(bytes, at: eocdOffset + 10))
        let cdOffset = Int(readUInt32(bytes, at: eocdOffset + 16))
        guard cdOffset >= 0, cdOffset <= bytes.count else {
            throw GlassZipError.invalidArchive("中央目录偏移越界")
        }

        var cursor = cdOffset
        var entries: [String: Data] = [:]

        for _ in 0..<entryCount {
            guard cursor + 46 <= bytes.count else {
                throw GlassZipError.invalidArchive("中央目录项截断")
            }
            guard readUInt32(bytes, at: cursor) == centralDirSignature else {
                throw GlassZipError.invalidArchive("中央目录签名不匹配")
            }

            let compressionMethod = readUInt16(bytes, at: cursor + 10)
            let compressedSize = Int(readUInt32(bytes, at: cursor + 20))
            let uncompressedSize = Int(readUInt32(bytes, at: cursor + 24))
            let nameLen = Int(readUInt16(bytes, at: cursor + 28))
            let extraLen = Int(readUInt16(bytes, at: cursor + 30))
            let commentLen = Int(readUInt16(bytes, at: cursor + 32))
            let localHeaderOffset = Int(readUInt32(bytes, at: cursor + 42))

            let nameStart = cursor + 46
            let nameEnd = nameStart + nameLen
            guard nameEnd <= bytes.count else {
                throw GlassZipError.invalidArchive("文件名越界")
            }

            let rawName = String(bytes: bytes[nameStart..<nameEnd], encoding: .utf8) ?? ""
            cursor = nameEnd + extraLen + commentLen

            if rawName.isEmpty || rawName.hasSuffix("/") {
                continue
            }
            if rawName.hasPrefix("/") || rawName.contains("..") {
                throw GlassZipError.unsafeEntryPath(rawName)
            }
            guard uncompressedSize <= maxUncompressedEntryBytes else {
                throw GlassZipError.entryTooLarge(rawName)
            }

            guard localHeaderOffset + 30 <= bytes.count,
                  readUInt32(bytes, at: localHeaderOffset) == localHeaderSignature else {
                throw GlassZipError.invalidArchive("本地文件头无效：\(rawName)")
            }
            let localNameLen = Int(readUInt16(bytes, at: localHeaderOffset + 26))
            let localExtraLen = Int(readUInt16(bytes, at: localHeaderOffset + 28))
            let payloadStart = localHeaderOffset + 30 + localNameLen + localExtraLen
            let payloadEnd = payloadStart + compressedSize
            guard payloadStart >= 0, payloadEnd <= bytes.count else {
                throw GlassZipError.invalidArchive("压缩数据越界：\(rawName)")
            }

            let compressedSlice = Data(bytes[payloadStart..<payloadEnd])
            switch compressionMethod {
            case 0:
                entries[rawName] = compressedSlice
            case 8:
                entries[rawName] = try inflateRawDeflate(
                    compressedSlice,
                    expectedSize: uncompressedSize,
                    entryName: rawName
                )
            default:
                throw GlassZipError.unsupportedCompression(compressionMethod)
            }
        }

        return entries
    }

    private static func findEOCDOffset(in bytes: [UInt8]) throws -> Int {
        let minOffset = max(0, bytes.count - 65557)
        var i = bytes.count - 22
        while i >= minOffset {
            if readUInt32(bytes, at: i) == eocdSignature {
                return i
            }
            i -= 1
        }
        throw GlassZipError.invalidArchive("未找到 ZIP 结尾标记")
    }

    private static func inflateRawDeflate(_ compressed: Data, expectedSize: Int, entryName: String) throws -> Data {
        if expectedSize == 0 {
            return Data()
        }
        let capacity = max(expectedSize + 64, 1024)
        var dstBuffer = [UInt8](repeating: 0, count: capacity)
        let decodedSize = compressed.withUnsafeBytes { srcRaw -> Int in
            guard let srcPtr = srcRaw.bindMemory(to: UInt8.self).baseAddress else { return 0 }
            return dstBuffer.withUnsafeMutableBufferPointer { dstPtr -> Int in
                guard let dstBase = dstPtr.baseAddress else { return 0 }
                return compression_decode_buffer(
                    dstBase,
                    capacity,
                    srcPtr,
                    compressed.count,
                    nil,
                    COMPRESSION_ZLIB
                )
            }
        }
        guard decodedSize > 0 else {
            throw GlassZipError.decompressionFailed(entryName)
        }
        return Data(dstBuffer.prefix(decodedSize))
    }

    private static func readUInt16(_ bytes: [UInt8], at offset: Int) -> UInt16 {
        UInt16(bytes[offset]) | (UInt16(bytes[offset + 1]) << 8)
    }

    private static func readUInt32(_ bytes: [UInt8], at offset: Int) -> UInt32 {
        UInt32(bytes[offset])
            | (UInt32(bytes[offset + 1]) << 8)
            | (UInt32(bytes[offset + 2]) << 16)
            | (UInt32(bytes[offset + 3]) << 24)
    }
}

// MARK: - Extension Manifest & Dual-Track Classification

enum GlassLocalizedText: Codable, Hashable, Sendable {
    case plain(String)
    case localized([String: String])

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let text = try? container.decode(String.self) {
            self = .plain(text)
        } else if let dict = try? container.decode([String: String].self) {
            self = .localized(dict)
        } else {
            self = .plain("")
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .plain(let s): try container.encode(s)
        case .localized(let d): try container.encode(d)
        }
    }

    var resolvedChinese: String {
        switch self {
        case .plain(let s):
            return s
        case .localized(let d):
            return d["zh-Hans"] ?? d["zh"] ?? d["zh-Hant"] ?? d["en"] ?? d.values.first ?? ""
        }
    }
}

struct GlassExtensionSourceSpec: Codable, Hashable, Sendable, Identifiable {
    let id: String
    let name: GlassLocalizedText?
    let shortName: GlassLocalizedText?
    let requires: [String]?
    let address: String?

    var displayName: String {
        name?.resolvedChinese ?? shortName?.resolvedChinese ?? id
    }

    var capabilitySet: Set<String> {
        Set(requires ?? [])
    }
}

struct GlassExtensionManifest: Codable, Hashable, Sendable, Identifiable {
    let id: String
    let platform: String?
    let name: GlassLocalizedText
    let version: String
    let author: String?
    let description: GlassLocalizedText?
    let main: String?
    let permissions: [String]?
    let sources: [GlassExtensionSourceSpec]?

    var displayName: String {
        let text = name.resolvedChinese
        return text.isEmpty ? id : text
    }

    var displayDescription: String {
        description?.resolvedChinese ?? ""
    }

    var entryFile: String {
        let m = (main ?? "index.js").trimmingCharacters(in: .whitespacesAndNewlines)
        return m.isEmpty ? "index.js" : m
    }

    var allCapabilities: Set<String> {
        var out: Set<String> = []
        for src in sources ?? [] {
            out.formUnion(src.capabilitySet)
        }
        return out
    }

    /// Canonical platform identifier (`spotify` / `netease` / `qq_music` / `qishui` / `youtube` / `bilibili`)
    /// resolved from explicit `platform`, `sources[].id`, or `manifest.id` (for Track A platform plugins).
    var resolvedPlatformID: String? {
        if let explicit = Self.normalizePlatformToken(platform) {
            return explicit
        }
        guard providesCatalogData else { return nil }
        for src in sources ?? [] {
            if let mapped = Self.normalizePlatformToken(src.id) {
                return mapped
            }
        }
        return Self.normalizePlatformToken(id)
    }

    static func normalizePlatformToken(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !s.isEmpty else { return nil }
        if s == "spotify" || s.contains("spotify") { return "spotify" }
        if s == "netease" || s.contains("netease") || s.contains("163") || s.contains("ncm") { return "netease" }
        if s == "qq_music" || s == "qqmusic" || s == "qq-music" || s.contains("qqmusic") || s.contains("qq_music") { return "qq_music" }
        if s == "qishui" || s.contains("qishui") || s.contains("douyin") { return "qishui" }
        if s == "youtube" || s == "ytm" || s.contains("youtube") { return "youtube" }
        if s == "bilibili" || s == "bili" || s.contains("bilibili") { return "bilibili" }
        return nil
    }

    /// Track B: Can resolve playable audio streams independently of catalog login.
    var providesAudioSource: Bool {
        allCapabilities.contains("playback.audio@1") || allCapabilities.contains("audio@1")
    }

    /// Track A: Provides catalog metadata, search, account auth, home feed, or playlists.
    var providesCatalogData: Bool {
        if Self.normalizePlatformToken(platform) != nil {
            return true
        }
        let catalogCaps: Set<String> = [
            "auth@1", "search@1", "library@1", "catalog@1",
            "coda.home@1", "home@1", "lyrics@1", "recommendations@1", "explore@1"
        ]
        return !allCapabilities.isDisjoint(with: catalogCaps)
    }

    /// Pure audio resolver extension (like GlassMusic Aggregator or Yingxia).
    var isStandaloneAudioSource: Bool {
        providesAudioSource && !providesCatalogData
    }
}

// MARK: - Audio & Catalog Results from an Extension

struct GlassExtensionAudioResult: Sendable {
    let url: URL
    let headers: [String: String]
    let format: AudioStreamFormat
    let qualityLabel: String
    let channelLabel: String?
    let extensionID: String
    let sourceID: String
}

struct GlassExtensionLyricResult: Sendable {
    let lrc: String
    let translatedLrc: String?
    let extensionID: String
    let sourceID: String
}

struct GlassExtensionPlaylistSummary: Sendable, Identifiable {
    let id: String
    let name: String
    let coverURL: URL?
    let trackCount: Int
    let tracks: [Track]
    let extensionID: String
    let sourceID: String
}

// MARK: - Native JavaScriptCore Sandbox Instance

enum GlassExtensionRuntimeError: Error, LocalizedError, Sendable {
    case missingEntryScript(String)
    case activationFailed(String)
    case capabilityUnavailable(String)
    case invocationTimeout
    case invalidAudioResponse(String)

    var errorDescription: String? {
        switch self {
        case .missingEntryScript(let f): return "扩展缺少入口脚本：\(f)"
        case .activationFailed(let msg): return "扩展初始化失败：\(msg)"
        case .capabilityUnavailable(let cap): return "扩展未注册能力：\(cap)"
        case .invocationTimeout: return "扩展取流超时"
        case .invalidAudioResponse(let msg): return "扩展返回无效音频数据：\(msg)"
        }
    }
}

private final class GlassOnceContinuation<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<T, Error>?

    init(_ continuation: CheckedContinuation<T, Error>) {
        self.continuation = continuation
    }

    func resume(with result: Result<T, Error>) {
        lock.lock()
        let cont = continuation
        continuation = nil
        lock.unlock()
        cont?.resume(with: result)
    }
}

/// Thread-safe JS sandbox for a single installed extension.
/// All JavaScriptCore interactions run exclusively on a dedicated serial DispatchQueue,
/// guaranteeing zero concurrent access to JSContext and full Swift 6 Sendable compliance.
final class GlassExtensionInstance: @unchecked Sendable {
    let manifest: GlassExtensionManifest
    private let queue: DispatchQueue
    private let entries: [String: Data]
    private var context: JSContext?
    private var registeredSources: [String: JSValue] = [:]
    private var pendingFetchPromises: [UUID: (resolve: JSValue?, reject: JSValue?)] = [:]
    private var isActivated = false

    init(manifest: GlassExtensionManifest, entries: [String: Data]) {
        self.manifest = manifest
        self.entries = entries
        self.queue = DispatchQueue(label: "com.glassmusic.extension.\(manifest.id)", qos: .userInitiated)
    }

    func activateIfNeeded() async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            queue.async { [weak self] in
                guard let self else {
                    continuation.resume(throwing: GlassExtensionRuntimeError.activationFailed("运行时已释放"))
                    return
                }
                if self.isActivated, self.context != nil {
                    continuation.resume()
                    return
                }
                do {
                    try self.bootstrapOnQueue()
                    self.isActivated = true
                    continuation.resume()
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    /// Invokes `playback.audio@1.getAudioSource(item, quality)` on any registered audio source inside this extension.
    func resolveAudio(
        track: Track,
        quality: String = "lossless",
        aggregatorChannels: [String] = [],
        excludedChannels: [String] = [],
        timeoutSeconds: Double = 18.0
    ) async throws -> GlassExtensionAudioResult {
        try await activateIfNeeded()

        var itemPayload: [String: Any] = [
            "id": track.id,
            "title": track.title,
            "name": track.title,
            "artist": track.artist,
            "artists": track.artist
                .components(separatedBy: CharacterSet(charactersIn: "/,&、"))
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty },
            "album": track.album,
            "duration": Int((track.duration ?? 0) * 1000),
            "durationMs": Int((track.duration ?? 0) * 1000),
            "platform": Self.inferredPlatform(for: track),
            "youtubeVideoID": track.youtubeVideoID ?? ""
        ]
        if !aggregatorChannels.isEmpty {
            itemPayload["aggregatorChannels"] = aggregatorChannels
        }
        if !excludedChannels.isEmpty {
            itemPayload["excludedChannels"] = excludedChannels
        }
        let itemJSONData = (try? JSONSerialization.data(withJSONObject: itemPayload)) ?? Data("{}".utf8)
        let itemJSONString = String(data: itemJSONData, encoding: .utf8) ?? "{}"

        return try await withCheckedThrowingContinuation { continuation in
            let once = GlassOnceContinuation(continuation)

            queue.asyncAfter(deadline: .now() + timeoutSeconds) {
                once.resume(with: .failure(GlassExtensionRuntimeError.invocationTimeout))
            }

            queue.async { [weak self] in
                guard let self, let ctx = self.context else {
                    once.resume(with: .failure(GlassExtensionRuntimeError.activationFailed("上下文未就绪")))
                    return
                }

                // Find first registered source exposing playback.audio@1 (or audio@1)
                var matchedSourceID: String?
                var playbackCap: JSValue?
                for (sourceID, sourceObj) in self.registeredSources {
                    guard let caps = sourceObj.objectForKeyedSubscript("capabilities"), !caps.isUndefined else {
                        continue
                    }
                    if let cap = caps.objectForKeyedSubscript("playback.audio@1"), !cap.isUndefined && !cap.isNull {
                        matchedSourceID = sourceID
                        playbackCap = cap
                        break
                    }
                    if let cap = caps.objectForKeyedSubscript("audio@1"), !cap.isUndefined && !cap.isNull {
                        matchedSourceID = sourceID
                        playbackCap = cap
                        break
                    }
                }

                guard let sourceID = matchedSourceID, let cap = playbackCap else {
                    once.resume(with: .failure(GlassExtensionRuntimeError.capabilityUnavailable("playback.audio@1")))
                    return
                }

                guard let fn = cap.objectForKeyedSubscript("getAudioSource"), !fn.isUndefined else {
                    once.resume(with: .failure(GlassExtensionRuntimeError.capabilityUnavailable("getAudioSource")))
                    return
                }

                let jsItem = ctx.evaluateScript("JSON.parse(\(Self.jsStringLiteral(itemJSONString)))") as Any
                let jsQuality = JSValue(object: quality, in: ctx) as Any
                let ret = fn.call(withArguments: [jsItem, jsQuality])

                if let exc = ctx.exception {
                    ctx.exception = nil
                    once.resume(with: .failure(GlassExtensionRuntimeError.invalidAudioResponse(exc.toString() ?? "JS 异常")))
                    return
                }

                guard let ret, !ret.isUndefined, !ret.isNull else {
                    once.resume(with: .failure(GlassExtensionRuntimeError.invalidAudioResponse("返回空结果")))
                    return
                }

                let parseDict: (JSValue) -> Result<GlassExtensionAudioResult, Error> = { val in
                    guard let dict = val.toDictionary() else {
                        return .failure(GlassExtensionRuntimeError.invalidAudioResponse("返回非对象"))
                    }
                    guard let rawURL = dict["url"] as? String,
                          let parsedURL = URL(string: rawURL),
                          let scheme = parsedURL.scheme?.lowercased(),
                          scheme == "http" || scheme == "https" else {
                        return .failure(GlassExtensionRuntimeError.invalidAudioResponse("缺少有效 HTTP(S) 音频地址"))
                    }
                    var headers: [String: String] = [:]
                    if let rawHeaders = dict["headers"] as? [String: Any] {
                        for (k, v) in rawHeaders {
                            headers[k] = String(describing: v)
                        }
                    }
                    let formatRaw = (dict["format"] as? String ?? "").lowercased()
                    let streamFormat: AudioStreamFormat = {
                        if formatRaw.contains("m4a") || formatRaw.contains("aac") || formatRaw.contains("mp4") { return .aacMP4 }
                        if formatRaw.contains("m3u8") || formatRaw.contains("hls") { return .hls }
                        return .mp3
                    }()
                    let qualityLabel = (dict["quality"] as? String) ?? quality
                    let channelLabel = (dict["channel"] as? String) ?? (dict["upstream"] as? String)
                    return .success(GlassExtensionAudioResult(
                        url: parsedURL,
                        headers: headers,
                        format: streamFormat,
                        qualityLabel: qualityLabel,
                        channelLabel: channelLabel,
                        extensionID: self.manifest.id,
                        sourceID: sourceID
                    ))
                }

                // Check if return value is a Promise (thenable)
                if let thenFn = ret.objectForKeyedSubscript("then"), !thenFn.isUndefined && !thenFn.isNull {
                    let onFulfilled: @convention(block) (JSValue) -> Void = { resolvedVal in
                        once.resume(with: parseDict(resolvedVal))
                    }
                    let onRejected: @convention(block) (JSValue) -> Void = { errVal in
                        let msg = errVal.objectForKeyedSubscript("message")?.toString() ?? errVal.toString() ?? "未知错误"
                        once.resume(with: .failure(GlassExtensionRuntimeError.invalidAudioResponse(msg)))
                    }
                    let fulfilledJS = JSValue(object: onFulfilled, in: ctx) as Any
                    let rejectedJS = JSValue(object: onRejected, in: ctx) as Any
                    ret.invokeMethod("then", withArguments: [fulfilledJS, rejectedJS])
                } else {
                    once.resume(with: parseDict(ret))
                }
            }
        }
    }

    // MARK: - Track A Capabilities (search@1, lyrics@1, library@1)

    /// Invokes `search@1.search(query, page, limit)` (or `searchTracks`) on any registered catalog source.
    func searchTracks(
        query: String,
        page: Int = 1,
        limit: Int = 20,
        timeoutSeconds: Double = 15.0
    ) async throws -> [Track] {
        try await activateIfNeeded()
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        let extID = manifest.id

        return try await invokeCapabilityOnQueue(
            capabilityNames: ["search@1", "catalog@1"],
            methodNames: ["search", "searchTracks"],
            timeoutSeconds: timeoutSeconds,
            buildArguments: { ctx in
                [
                    JSValue(object: trimmed, in: ctx) as Any,
                    JSValue(int32: Int32(page), in: ctx) as Any,
                    JSValue(int32: Int32(limit), in: ctx) as Any
                ]
            },
            parse: { val, _ in
                let rawItems: [Any]
                if val.isArray, let arr = val.toArray() {
                    rawItems = arr
                } else if let dict = val.toDictionary() {
                    rawItems = (dict["items"] as? [Any])
                        ?? (dict["tracks"] as? [Any])
                        ?? (dict["list"] as? [Any])
                        ?? []
                } else {
                    rawItems = []
                }
                let tracks = rawItems.compactMap { item -> Track? in
                    guard let dict = item as? [AnyHashable: Any] else { return nil }
                    return Self.parseTrack(from: dict, extensionID: extID)
                }
                return .success(tracks)
            }
        )
    }

    /// Invokes `lyrics@1.getLyrics(item)` (or `fetchLyrics`) on any registered catalog source.
    func fetchLyrics(
        track: Track,
        timeoutSeconds: Double = 12.0
    ) async throws -> GlassExtensionLyricResult {
        try await activateIfNeeded()
        let itemJSONString = Self.makeTrackJSONPayload(track)
        let extID = manifest.id

        return try await invokeCapabilityOnQueue(
            capabilityNames: ["lyrics@1"],
            methodNames: ["getLyrics", "fetchLyrics"],
            timeoutSeconds: timeoutSeconds,
            buildArguments: { ctx in
                [ctx.evaluateScript("JSON.parse(\(Self.jsStringLiteral(itemJSONString)))") as Any]
            },
            parse: { val, sourceID in
                if val.isString, let raw = val.toString(), !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    return .success(GlassExtensionLyricResult(lrc: raw, translatedLrc: nil, extensionID: extID, sourceID: sourceID))
                }
                guard let dict = val.toDictionary() else {
                    return .failure(GlassExtensionRuntimeError.invalidAudioResponse("歌词返回格式无效"))
                }
                let lrc = ((dict["lrc"] as? String) ?? (dict["lyric"] as? String) ?? (dict["lyrics"] as? String) ?? "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                guard !lrc.isEmpty else {
                    return .failure(GlassExtensionRuntimeError.invalidAudioResponse("未返回有效歌词文本"))
                }
                let tlyric = ((dict["tlyric"] as? String) ?? (dict["translated"] as? String) ?? (dict["translatedLrc"] as? String))?
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                return .success(GlassExtensionLyricResult(
                    lrc: lrc,
                    translatedLrc: (tlyric?.isEmpty == false) ? tlyric : nil,
                    extensionID: extID,
                    sourceID: sourceID
                ))
            }
        )
    }

    /// Invokes `library@1.getPlaylists()` (or `getUserPlaylists`) on any registered catalog source.
    func fetchPlaylists(
        timeoutSeconds: Double = 18.0
    ) async throws -> [GlassExtensionPlaylistSummary] {
        try await activateIfNeeded()
        let extID = manifest.id

        return try await invokeCapabilityOnQueue(
            capabilityNames: ["library@1", "catalog@1"],
            methodNames: ["getPlaylists", "getUserPlaylists"],
            timeoutSeconds: timeoutSeconds,
            buildArguments: { _ in [] },
            parse: { val, sourceID in
                let rawItems: [Any]
                if val.isArray, let arr = val.toArray() {
                    rawItems = arr
                } else if let dict = val.toDictionary() {
                    rawItems = (dict["items"] as? [Any])
                        ?? (dict["playlists"] as? [Any])
                        ?? (dict["list"] as? [Any])
                        ?? []
                } else {
                    rawItems = []
                }
                let playlists: [GlassExtensionPlaylistSummary] = rawItems.enumerated().compactMap { idx, item in
                    guard let dict = item as? [AnyHashable: Any] else { return nil }
                    let rawID = (dict["id"] as? String) ?? (dict["id"].map { String(describing: $0) }) ?? "pl-\(idx)"
                    let name = ((dict["name"] as? String) ?? (dict["title"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !name.isEmpty else { return nil }
                    let coverStr = (dict["coverURL"] as? String) ?? (dict["cover"] as? String) ?? (dict["artworkURL"] as? String)
                    let coverURL = coverStr.flatMap { URL(string: $0) }
                    let rawTracks = (dict["tracks"] as? [Any]) ?? []
                    let tracks = rawTracks.compactMap { t -> Track? in
                        guard let td = t as? [AnyHashable: Any] else { return nil }
                        return Self.parseTrack(from: td, extensionID: extID)
                    }
                    let count = (dict["trackCount"] as? Int)
                        ?? (dict["trackCount"] as? Double).map(Int.init)
                        ?? tracks.count
                    return GlassExtensionPlaylistSummary(
                        id: "ext:\(extID):\(rawID)",
                        name: name,
                        coverURL: coverURL,
                        trackCount: count,
                        tracks: tracks,
                        extensionID: extID,
                        sourceID: sourceID
                    )
                }
                return .success(playlists)
            }
        )
    }

    private func invokeCapabilityOnQueue<T: Sendable>(
        capabilityNames: [String],
        methodNames: [String],
        timeoutSeconds: Double,
        buildArguments: @escaping @Sendable (JSContext) -> [Any],
        parse: @escaping @Sendable (JSValue, String) -> Result<T, Error>
    ) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            let once = GlassOnceContinuation(continuation)

            queue.asyncAfter(deadline: .now() + timeoutSeconds) {
                once.resume(with: .failure(GlassExtensionRuntimeError.invocationTimeout))
            }

            queue.async { [weak self] in
                guard let self, let ctx = self.context else {
                    once.resume(with: .failure(GlassExtensionRuntimeError.activationFailed("上下文未就绪")))
                    return
                }

                var matchedSourceID: String?
                var matchedCap: JSValue?
                outer: for (sourceID, sourceObj) in self.registeredSources {
                    guard let caps = sourceObj.objectForKeyedSubscript("capabilities"), !caps.isUndefined else {
                        continue
                    }
                    for capName in capabilityNames {
                        if let cap = caps.objectForKeyedSubscript(capName), !cap.isUndefined && !cap.isNull {
                            matchedSourceID = sourceID
                            matchedCap = cap
                            break outer
                        }
                    }
                }

                guard let sourceID = matchedSourceID, let cap = matchedCap else {
                    once.resume(with: .failure(GlassExtensionRuntimeError.capabilityUnavailable(capabilityNames.first ?? "unknown")))
                    return
                }

                var matchedFn: JSValue?
                for methodName in methodNames {
                    if let fn = cap.objectForKeyedSubscript(methodName), !fn.isUndefined && !fn.isNull {
                        matchedFn = fn
                        break
                    }
                }
                guard let fn = matchedFn else {
                    once.resume(with: .failure(GlassExtensionRuntimeError.capabilityUnavailable(methodNames.first ?? "method")))
                    return
                }

                let args = buildArguments(ctx)
                let ret = fn.call(withArguments: args)
                if let exc = ctx.exception {
                    ctx.exception = nil
                    once.resume(with: .failure(GlassExtensionRuntimeError.invalidAudioResponse(exc.toString() ?? "JS 异常")))
                    return
                }
                guard let ret, !ret.isUndefined, !ret.isNull else {
                    once.resume(with: .failure(GlassExtensionRuntimeError.invalidAudioResponse("返回空结果")))
                    return
                }

                if let thenFn = ret.objectForKeyedSubscript("then"), !thenFn.isUndefined && !thenFn.isNull {
                    let onFulfilled: @convention(block) (JSValue) -> Void = { resolvedVal in
                        once.resume(with: parse(resolvedVal, sourceID))
                    }
                    let onRejected: @convention(block) (JSValue) -> Void = { errVal in
                        let msg = errVal.objectForKeyedSubscript("message")?.toString() ?? errVal.toString() ?? "未知错误"
                        once.resume(with: .failure(GlassExtensionRuntimeError.invalidAudioResponse(msg)))
                    }
                    let fulfilledJS = JSValue(object: onFulfilled, in: ctx) as Any
                    let rejectedJS = JSValue(object: onRejected, in: ctx) as Any
                    ret.invokeMethod("then", withArguments: [fulfilledJS, rejectedJS])
                } else {
                    once.resume(with: parse(ret, sourceID))
                }
            }
        }
    }

    private static func makeTrackJSONPayload(_ track: Track) -> String {
        let itemPayload: [String: Any] = [
            "id": track.id,
            "title": track.title,
            "name": track.title,
            "artist": track.artist,
            "artists": track.artist
                .components(separatedBy: CharacterSet(charactersIn: "/,&、"))
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty },
            "album": track.album,
            "duration": Int((track.duration ?? 0) * 1000),
            "durationMs": Int((track.duration ?? 0) * 1000),
            "platform": inferredPlatform(for: track),
            "youtubeVideoID": track.youtubeVideoID ?? ""
        ]
        let itemJSONData = (try? JSONSerialization.data(withJSONObject: itemPayload)) ?? Data("{}".utf8)
        return String(data: itemJSONData, encoding: .utf8) ?? "{}"
    }

    private static func parseTrack(from dict: [AnyHashable: Any], extensionID: String) -> Track? {
        let title = ((dict["title"] as? String) ?? (dict["name"] as? String) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return nil }

        let artist: String = {
            if let s = dict["artist"] as? String, !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return s.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            if let arr = dict["artists"] as? [String], !arr.isEmpty {
                return arr.joined(separator: " / ")
            }
            if let arr = dict["artists"] as? [[AnyHashable: Any]] {
                let names = arr.compactMap { $0["name"] as? String }.filter { !$0.isEmpty }
                if !names.isEmpty { return names.joined(separator: " / ") }
            }
            return "未知艺人"
        }()

        let album: String = {
            if let s = dict["album"] as? String { return s }
            if let d = dict["album"] as? [AnyHashable: Any], let n = d["name"] as? String { return n }
            return ""
        }()

        let rawID = (dict["id"] as? String)
            ?? (dict["id"].map { String(describing: $0) })
            ?? "\(title)-\(artist)"
        let trackID = rawID.hasPrefix("ext:") ? rawID : "ext:\(extensionID):\(rawID)"

        let durationSec: TimeInterval? = {
            if let ms = dict["durationMs"] as? Double, ms > 0 { return ms / 1000.0 }
            if let ms = dict["durationMs"] as? Int, ms > 0 { return Double(ms) / 1000.0 }
            if let d = dict["duration"] as? Double, d > 0 { return d > 1000 ? d / 1000.0 : d }
            if let d = dict["duration"] as? Int, d > 0 { return d > 1000 ? Double(d) / 1000.0 : Double(d) }
            return nil
        }()

        let artworkStr = (dict["artworkURL"] as? String) ?? (dict["cover"] as? String) ?? (dict["pic"] as? String)
        let artworkURL = artworkStr.flatMap { URL(string: $0) }

        return Track(
            id: trackID,
            title: title,
            artist: artist,
            album: album,
            duration: durationSec,
            artworkURL: artworkURL
        )
    }

    // MARK: - Private Bootstrap on Serial Queue

    private func bootstrapOnQueue() throws {
        guard let scriptData = entries[manifest.entryFile],
              let scriptSource = String(data: scriptData, encoding: .utf8) else {
            throw GlassExtensionRuntimeError.missingEntryScript(manifest.entryFile)
        }

        guard let ctx = JSContext() else {
            throw GlassExtensionRuntimeError.activationFailed("无法创建 JSContext")
        }
        ctx.exceptionHandler = { _, exception in
            let msg = exception?.toString() ?? "unknown JS error"
            Task {
                await AppLogger.shared.log(.audio, "[Ext:\(self.manifest.id)] JS 异常: \(msg)")
            }
        }

        injectBaseGlobals(into: ctx)
        let hostBridge = buildHostBridge(in: ctx)

        // CommonJS wrapper + safe activate(hostBridge) invocation
        let wrapped = """
        (function(hostBridge) {
          var module = { exports: {} };
          var exports = module.exports;
          \(scriptSource)
          var exported = module.exports;
          if (typeof exported === 'function') {
            exported(hostBridge);
          } else if (exported && typeof exported.activate === 'function') {
            exported.activate(hostBridge);
          } else if (typeof exports.activate === 'function') {
            exports.activate(hostBridge);
          }
          return true;
        })
        """

        guard let factory = ctx.evaluateScript(wrapped), !factory.isUndefined else {
            let errMsg = ctx.exception?.toString() ?? "脚本解析失败"
            ctx.exception = nil
            throw GlassExtensionRuntimeError.activationFailed(errMsg)
        }

        _ = factory.call(withArguments: [hostBridge])
        if let exc = ctx.exception {
            let errMsg = exc.toString() ?? "activate 执行异常"
            ctx.exception = nil
            throw GlassExtensionRuntimeError.activationFailed(errMsg)
        }

        self.context = ctx
    }

    private func injectBaseGlobals(into ctx: JSContext) {
        let logBlock: @convention(block) (String) -> Void = { [extID = manifest.id] msg in
            Task { await AppLogger.shared.log(.audio, "[Ext:\(extID)] \(msg)") }
        }
        ctx.setObject(logBlock, forKeyedSubscript: "__glassNativeLog" as NSString)

        let setTimeoutBlock: @convention(block) (JSValue, Double) -> Int = { [weak self] cb, delayMs in
            guard let self else { return 0 }
            let ms = max(0, delayMs)
            self.queue.asyncAfter(deadline: .now() + (ms / 1000.0)) {
                _ = cb.call(withArguments: [])
            }
            return 1
        }
        ctx.setObject(setTimeoutBlock, forKeyedSubscript: "setTimeout" as NSString)
        let clearTimeoutBlock: @convention(block) (Int) -> Void = { _ in }
        ctx.setObject(clearTimeoutBlock, forKeyedSubscript: "clearTimeout" as NSString)

        let btoaBlock: @convention(block) (String) -> String = { raw in
            Data(raw.utf8).base64EncodedString()
        }
        let atobBlock: @convention(block) (String) -> String = { b64 in
            guard let d = Data(base64Encoded: b64) else { return "" }
            return String(data: d, encoding: .utf8) ?? ""
        }
        ctx.setObject(btoaBlock, forKeyedSubscript: "btoa" as NSString)
        ctx.setObject(atobBlock, forKeyedSubscript: "atob" as NSString)

        ctx.evaluateScript("""
        var console = {
          log: function() { __glassNativeLog(Array.prototype.slice.call(arguments).join(' ')); },
          warn: function() { __glassNativeLog('[WARN] ' + Array.prototype.slice.call(arguments).join(' ')); },
          error: function() { __glassNativeLog('[ERR] ' + Array.prototype.slice.call(arguments).join(' ')); }
        };
        if (typeof globalThis === 'undefined') { var globalThis = this; }
        """)
    }

    private func buildHostBridge(in ctx: JSContext) -> JSValue {
        let extID = manifest.id
        let extVersion = manifest.version

        // 1. sources.register
        let registerBlock: @convention(block) (JSValue) -> Void = { [weak self] spec in
            guard let self else { return }
            let sourceID = spec.objectForKeyedSubscript("id")?.toString() ?? self.manifest.id
            self.registeredSources[sourceID] = spec
        }
        ctx.setObject(registerBlock, forKeyedSubscript: "__glassRegisterSource" as NSString)

        // 2. net.fetch -> Promise
        let fetchBlock: @convention(block) (String, JSValue) -> JSValue = { [weak self] urlStr, optsVal in
            guard let self, let currentCtx = JSContext.current() else {
                return JSValue(undefinedIn: ctx)
            }
            let opts = optsVal.isUndefined || optsVal.isNull ? [:] : (optsVal.toDictionary() ?? [:])
            let method = (opts["method"] as? String)?.uppercased() ?? "GET"
            let timeoutMs = (opts["timeout"] as? Double) ?? 15000.0
            let rawHeaders = (opts["headers"] as? [String: Any]) ?? [:]
            let bodyStr = opts["body"] as? String

            return JSValue(newPromiseIn: currentCtx) { resolve, reject in
                guard let url = URL(string: urlStr) else {
                    reject?.call(withArguments: ["Invalid URL: \(urlStr)"])
                    return
                }
                var req = URLRequest(url: url, timeoutInterval: max(3.0, timeoutMs / 1000.0))
                req.httpMethod = method
                for (k, v) in rawHeaders {
                    req.setValue(String(describing: v), forHTTPHeaderField: k)
                }
                if let bodyStr {
                    req.httpBody = Data(bodyStr.utf8)
                }

                let promiseID = UUID()
                self.pendingFetchPromises[promiseID] = (resolve, reject)
                let request = req
                let originalURLStr = urlStr

                Task { [weak self] in
                    guard let self else { return }
                    do {
                        let (data, response) = try await URLSession.shared.data(for: request)
                        let http = response as? HTTPURLResponse
                        let status = http?.statusCode ?? 200
                        var mutableHeaders: [String: String] = [:]
                        if let all = http?.allHeaderFields {
                            for (k, v) in all {
                                mutableHeaders[String(describing: k).lowercased()] = String(describing: v)
                            }
                        }
                        let respHeaders = mutableHeaders
                        let textBody = String(data: data, encoding: .utf8)
                            ?? String(data: data, encoding: .isoLatin1)
                            ?? ""
                        let finalURL = http?.url?.absoluteString ?? originalURLStr
                        self.queue.async { [weak self] in
                            guard let self,
                                  let callbacks = self.pendingFetchPromises.removeValue(forKey: promiseID),
                                  let liveCtx = self.context else { return }
                            let payload: [String: Any] = [
                                "ok": (200...299).contains(status),
                                "status": status,
                                "statusText": HTTPURLResponse.localizedString(forStatusCode: status),
                                "url": finalURL,
                                "headers": respHeaders,
                                "bodyText": textBody
                            ]
                            if let wrapper = liveCtx.evaluateScript("""
                            (function(p) {
                              return {
                                ok: p.ok,
                                status: p.status,
                                statusText: p.statusText,
                                url: p.url,
                                headers: p.headers,
                                text: function() { return Promise.resolve(p.bodyText); },
                                json: function() { return Promise.resolve(JSON.parse(p.bodyText)); },
                                arrayBuffer: function() { return Promise.resolve(p.bodyText); }
                              };
                            })
                            """),
                               let jsResp = wrapper.call(withArguments: [payload]) {
                                _ = callbacks.resolve?.call(withArguments: [jsResp])
                            } else {
                                _ = callbacks.resolve?.call(withArguments: [payload])
                            }
                        }
                    } catch {
                        let errDesc = error.localizedDescription
                        self.queue.async { [weak self] in
                            guard let self,
                                  let callbacks = self.pendingFetchPromises.removeValue(forKey: promiseID) else { return }
                            _ = callbacks.reject?.call(withArguments: [errDesc])
                        }
                    }
                }
            }
        }
        ctx.setObject(fetchBlock, forKeyedSubscript: "__glassNetFetch" as NSString)

        // 3. storage (scoped UserDefaults) & secrets (scoped KeychainStore)
        let storagePrefix = "GlassMusic.ext.storage.\(extID)."
        let storageGet: @convention(block) (String, JSValue) -> Any = { key, fallback in
            if let val = UserDefaults.standard.string(forKey: storagePrefix + key) {
                return val
            }
            return fallback.isUndefined ? "" : (fallback.toObject() ?? "")
        }
        let storageSet: @convention(block) (String, JSValue) -> Void = { key, val in
            if val.isUndefined || val.isNull {
                UserDefaults.standard.removeObject(forKey: storagePrefix + key)
            } else {
                UserDefaults.standard.set(val.toString() ?? "", forKey: storagePrefix + key)
            }
        }
        let secretsPrefix = "GlassMusic.ext.secret.\(extID)."
        let secretsGet: @convention(block) (String) -> String = { key in
            KeychainStore.read(forKey: secretsPrefix + key) ?? ""
        }
        let secretsSet: @convention(block) (String, String) -> Void = { key, val in
            if val.isEmpty {
                KeychainStore.delete(forKey: secretsPrefix + key)
            } else {
                KeychainStore.save(val, forKey: secretsPrefix + key)
            }
        }
        ctx.setObject(storageGet, forKeyedSubscript: "__glassStorageGet" as NSString)
        ctx.setObject(storageSet, forKeyedSubscript: "__glassStorageSet" as NSString)
        ctx.setObject(secretsGet, forKeyedSubscript: "__glassSecretsGet" as NSString)
        ctx.setObject(secretsSet, forKeyedSubscript: "__glassSecretsSet" as NSString)

        // 4. crypto helpers (md5, sha256, uuid, randomHex)
        let md5Block: @convention(block) (String) -> String = { text in
            Self.md5Hex(Data(text.utf8))
        }
        let sha256Block: @convention(block) (String) -> String = { text in
            GlassZipArchive.sha256Hex(of: Data(text.utf8))
        }
        let uuidBlock: @convention(block) () -> String = {
            UUID().uuidString.lowercased()
        }
        let randomHexBlock: @convention(block) (Int) -> String = { count in
            let safeCount = max(1, min(count, 256))
            var bytes = [UInt8](repeating: 0, count: safeCount)
            _ = SecRandomCopyBytes(kSecRandomDefault, safeCount, &bytes)
            return bytes.map { String(format: "%02x", $0) }.joined()
        }
        ctx.setObject(md5Block, forKeyedSubscript: "__glassMd5" as NSString)
        ctx.setObject(sha256Block, forKeyedSubscript: "__glassSha256" as NSString)
        ctx.setObject(uuidBlock, forKeyedSubscript: "__glassUuid" as NSString)
        ctx.setObject(randomHexBlock, forKeyedSubscript: "__glassRandomHex" as NSString)

        let bridgeScript = """
        (function() {
          return {
            plugin: { id: \(Self.jsStringLiteral(extID)), version: \(Self.jsStringLiteral(extVersion)) },
            i18n: { language: function() { return 'zh-Hans'; } },
            device: {
              language: function() { return 'zh-Hans'; },
              platform: function() { return 'ios'; },
              deviceId: function() { return 'glassmusic-ios'; }
            },
            log: {
              info: function(m) { __glassNativeLog('[INFO] ' + String(m)); },
              warn: function(m) { __glassNativeLog('[WARN] ' + String(m)); },
              error: function(m) { __glassNativeLog('[ERR] ' + String(m)); }
            },
            sources: {
              register: function(spec) { __glassRegisterSource(spec); },
              error: function(code, message) {
                var e = new Error(String(message || code || 'source-error'));
                e.code = String(code || 'error');
                return e;
              }
            },
            net: {
              fetch: function(url, init) { return __glassNetFetch(String(url), init || {}); }
            },
            storage: {
              get: function(key, fallback) { return __glassStorageGet(String(key), fallback); },
              set: function(key, val) { __glassStorageSet(String(key), val); }
            },
            secrets: {
              get: function(key) { return __glassSecretsGet(String(key)); },
              set: function(key, val) { __glassSecretsSet(String(key), String(val || '')); }
            },
            crypto: {
              md5: function(s) { return __glassMd5(String(s || '')); },
              sha256: function(s) { return __glassSha256(String(s || '')); },
              uuid: function() { return __glassUuid(); },
              randomBytes: function(n) { return __glassRandomHex(Number(n || 16)); }
            },
            codec: {
              utf8: {
                encode: function(s) { return String(s || ''); },
                decode: function(s) { return String(s || ''); }
              },
              base64: {
                encode: function(s) { return btoa(String(s || '')); },
                decode: function(s) { return atob(String(s || '')); }
              },
              hex: {
                encode: function(s) {
                  var str = String(s || ''), out = '';
                  for (var i = 0; i < str.length; i++) {
                    out += ('0' + str.charCodeAt(i).toString(16)).slice(-2);
                  }
                  return out;
                },
                decode: function(h) {
                  var hex = String(h || ''), out = '';
                  for (var i = 0; i + 1 < hex.length; i += 2) {
                    out += String.fromCharCode(parseInt(hex.substr(i, 2), 16));
                  }
                  return out;
                }
              }
            }
          };
        })()
        """
        return ctx.evaluateScript(bridgeScript)
    }

    private static func jsStringLiteral(_ raw: String) -> String {
        if let data = try? JSONSerialization.data(withJSONObject: [raw]),
           let arr = String(data: data, encoding: .utf8),
           arr.count >= 2 {
            return String(arr.dropFirst().dropLast())
        }
        return "\"\""
    }

    private static func md5Hex(_ data: Data) -> String {
        let digest = Insecure.MD5.hash(data: data)
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    private static func inferredPlatform(for track: Track) -> String {
        let id = track.id.lowercased()
        if id.hasPrefix("ne:") || id.hasPrefix("netease:") { return "netease" }
        if id.hasPrefix("qq:") { return "qq" }
        if id.hasPrefix("kuwo:") { return "kuwo" }
        if id.hasPrefix("migu:") { return "migu" }
        if id.hasPrefix("kugou:") { return "kugou" }
        if id.hasPrefix("qishui:") { return "qishui" }
        if id.hasPrefix("spotify:") { return "spotify" }
        if id.hasPrefix("apple:") || id.hasPrefix("itunes:") { return "applemusic" }
        if id.hasPrefix("bili:") || id.hasPrefix("bilibili:") { return "bilibili" }
        if id.hasPrefix("yt:") || id.hasPrefix("piped:") { return "youtube" }
        return ""
    }
}
