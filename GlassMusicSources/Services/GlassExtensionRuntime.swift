import CommonCrypto
import Compression
import CryptoKit
import Foundation
@preconcurrency import JavaScriptCore
import Security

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
    private static let maxArchiveEntryCount: Int = 512
    private static let maxTotalUncompressedBytes: Int = 64 * 1024 * 1024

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
        guard entryCount <= maxArchiveEntryCount else {
            throw GlassZipError.invalidArchive("扩展包文件数超出上限（\(entryCount)）")
        }
        let cdOffset = Int(readUInt32(bytes, at: eocdOffset + 16))
        guard cdOffset >= 0, cdOffset <= bytes.count else {
            throw GlassZipError.invalidArchive("中央目录偏移越界")
        }

        var cursor = cdOffset
        var entries: [String: Data] = [:]
        var totalExtractedBytes = 0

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
            if rawName.hasPrefix("/") || rawName.contains("..") || rawName.contains("\\") || rawName.contains("\0") {
                throw GlassZipError.unsafeEntryPath(rawName)
            }
            guard uncompressedSize >= 0, uncompressedSize <= maxUncompressedEntryBytes else {
                throw GlassZipError.entryTooLarge(rawName)
            }
            totalExtractedBytes += uncompressedSize
            guard totalExtractedBytes <= maxTotalUncompressedBytes else {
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
    let hosts: [String]?
    let sources: [GlassExtensionSourceSpec]?

    func hasPermission(_ name: String) -> Bool {
        // Backward-compatible: if a manifest omits `permissions`, allow non-sensitive capabilities;
        // if `permissions` is explicitly declared, enforce it strictly.
        guard let permissions else { return true }
        return permissions.contains { $0.caseInsensitiveCompare(name) == .orderedSame }
    }

    func isHostAllowed(_ host: String) -> Bool {
        guard let hosts, !hosts.isEmpty else { return true }
        let target = host.lowercased()
        return hosts.contains { pattern in
            let p = pattern.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if p == "*" { return true }
            if p.hasPrefix("*.") {
                let suffix = String(p.dropFirst(1))
                return target.hasSuffix(suffix) || target == String(p.dropFirst(2))
            }
            return target == p || target.hasSuffix("." + p)
        }
    }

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
    private struct StoredCookie {
        var name: String
        var value: String
        var domain: String
        var path: String
        var expires: Double?
    }

    private var context: JSContext?
    private var registeredSources: [String: JSValue] = [:]
    private var pendingFetchPromises: [UUID: (resolve: JSValue?, reject: JSValue?)] = [:]
    private var extensionCookies: [StoredCookie] = []
    private var activeTimers: [Int: DispatchWorkItem] = [:]
    private var nextTimerID: Int = 1
    private let networkSession: URLSession
    private var isActivated = false

    init(manifest: GlassExtensionManifest, entries: [String: Data]) {
        self.manifest = manifest
        self.entries = entries
        self.queue = DispatchQueue(label: "com.glassmusic.extension.\(manifest.id)", qos: .userInitiated)
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCache = nil
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 30
        self.networkSession = URLSession(configuration: config)
    }

    deinit {
        for item in activeTimers.values {
            item.cancel()
        }
        activeTimers.removeAll()
        context?.exceptionHandler = nil
        networkSession.invalidateAndCancel()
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
        let extID = manifest.id
        ctx.exceptionHandler = { _, exception in
            let msg = exception?.toString() ?? "unknown JS error"
            Task {
                await AppLogger.shared.log(.audio, "[Ext:\(extID)] JS 异常: \(msg)")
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
            guard self.activeTimers.count < 64 else { return 0 }
            let ms = min(max(0, delayMs.isFinite ? delayMs : 0), 60_000)
            let timerID = self.nextTimerID
            self.nextTimerID &+= 1
            let work = DispatchWorkItem { [weak self] in
                guard let self else { return }
                self.activeTimers.removeValue(forKey: timerID)
                _ = cb.call(withArguments: [])
            }
            self.activeTimers[timerID] = work
            self.queue.asyncAfter(deadline: .now() + (ms / 1000.0), execute: work)
            return timerID
        }
        ctx.setObject(setTimeoutBlock, forKeyedSubscript: "setTimeout" as NSString)
        let clearTimeoutBlock: @convention(block) (Int) -> Void = { [weak self] timerID in
            guard let self else { return }
            if let work = self.activeTimers.removeValue(forKey: timerID) {
                work.cancel()
            }
        }
        ctx.setObject(clearTimeoutBlock, forKeyedSubscript: "clearTimeout" as NSString)

        let btoaBlock: @convention(block) (String) -> String = { raw in
            let data = raw.data(using: .isoLatin1) ?? Data(raw.utf8)
            return data.base64EncodedString()
        }
        let atobBlock: @convention(block) (String) -> String = { b64 in
            guard let d = Data(base64Encoded: b64) else { return "" }
            return String(data: d, encoding: .isoLatin1) ?? ""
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
            let useCookies = (opts["cookies"] as? Bool) ?? true

            return JSValue(newPromiseIn: currentCtx) { resolve, reject in
                guard self.manifest.hasPermission("net") else {
                    reject?.call(withArguments: ["Permission denied: net"])
                    return
                }
                guard let url = URL(string: urlStr),
                      let scheme = url.scheme?.lowercased(),
                      (scheme == "https" || scheme == "http"),
                      let host = url.host?.lowercased(), !host.isEmpty else {
                    reject?.call(withArguments: ["Invalid or disallowed URL: \(urlStr)"])
                    return
                }
                if Self.isBlockedPrivateHost(host) {
                    reject?.call(withArguments: ["Blocked private/loopback host: \(host)"])
                    return
                }
                guard self.manifest.isHostAllowed(host) else {
                    reject?.call(withArguments: ["Host not in manifest allowlist: \(host)"])
                    return
                }
                let clampedTimeout = min(max(3.0, timeoutMs / 1000.0), 30.0)
                var req = URLRequest(url: url, timeoutInterval: clampedTimeout)
                req.httpMethod = method
                req.httpShouldHandleCookies = false
                var hasExplicitCookie = false
                let blockedHeaders: Set<String> = ["host", "content-length", "connection", "transfer-encoding"]
                for (k, v) in rawHeaders {
                    let lower = k.lowercased()
                    if blockedHeaders.contains(lower) { continue }
                    if lower == "cookie" { hasExplicitCookie = true }
                    req.setValue(String(describing: v), forHTTPHeaderField: k)
                }
                if useCookies, !hasExplicitCookie, let cookieHeader = self.matchingCookieHeader(for: url) {
                    req.setValue(cookieHeader, forHTTPHeaderField: "Cookie")
                }
                if let bodyStr {
                    req.httpBody = Data(bodyStr.utf8)
                }

                let promiseID = UUID()
                self.pendingFetchPromises[promiseID] = (resolve, reject)
                let request = req
                let originalURLStr = urlStr
                let session = self.networkSession

                Task { [weak self] in
                    guard let self else { return }
                    do {
                        let (data, response) = try await session.data(for: request)
                        let http = response as? HTTPURLResponse
                        let status = http?.statusCode ?? 200
                        var mutableHeaders: [String: String] = [:]
                        var rawHeaderMap: [String: String] = [:]
                        if let all = http?.allHeaderFields {
                            for (k, v) in all {
                                let ks = String(describing: k)
                                let vs = String(describing: v)
                                mutableHeaders[ks.lowercased()] = vs
                                rawHeaderMap[ks] = vs
                            }
                        }
                        let respHeaders = mutableHeaders
                        let responseHeaderMap = rawHeaderMap
                        let textBody = String(data: data, encoding: .utf8)
                            ?? String(data: data, encoding: .isoLatin1)
                            ?? ""
                        let bodyBase64 = data.base64EncodedString()
                        let finalURL = http?.url?.absoluteString ?? originalURLStr
                        let responseURL = http?.url ?? url
                        self.queue.async { [weak self] in
                            guard let self,
                                  let callbacks = self.pendingFetchPromises.removeValue(forKey: promiseID),
                                  let liveCtx = self.context else { return }
                            if useCookies {
                                self.storeResponseCookies(from: responseHeaderMap, url: responseURL)
                            }
                            let payload: [String: Any] = [
                                "ok": (200...299).contains(status),
                                "status": status,
                                "statusText": HTTPURLResponse.localizedString(forStatusCode: status),
                                "url": finalURL,
                                "headers": respHeaders,
                                "bodyText": textBody,
                                "bodyBase64": bodyBase64
                            ]
                            if let wrapper = liveCtx.evaluateScript("""
                            (function(p) {
                              function decodeB64Bytes(b64) {
                                var bin = atob(b64 || '');
                                var arr = new Uint8Array(bin.length);
                                for (var i = 0; i < bin.length; i++) arr[i] = bin.charCodeAt(i);
                                return arr;
                              }
                              return {
                                ok: p.ok,
                                status: p.status,
                                statusText: p.statusText,
                                url: p.url,
                                headers: p.headers,
                                text: function() { return Promise.resolve(p.bodyText); },
                                json: function() { return Promise.resolve(JSON.parse(p.bodyText)); },
                                bytes: function() { return Promise.resolve(decodeB64Bytes(p.bodyBase64)); },
                                arrayBuffer: function() { return Promise.resolve(decodeB64Bytes(p.bodyBase64).buffer); }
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

        // 2b. net.cookies (per-extension isolated cookie jar on serial queue)
        let cookieGetBlock: @convention(block) (String, String) -> Any = { [weak self] name, domain in
            guard let self else { return NSNull() }
            let normDomain = domain.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let now = Date().timeIntervalSince1970
            if let hit = self.extensionCookies.first(where: { c in
                c.name == name
                    && (normDomain.isEmpty || Self.cookieDomainMatches(cookieDomain: c.domain, host: normDomain))
                    && (c.expires == nil || (c.expires ?? 0) > now)
            }) {
                var dict: [String: Any] = [
                    "name": hit.name,
                    "value": hit.value,
                    "domain": hit.domain,
                    "path": hit.path
                ]
                if let exp = hit.expires { dict["expires"] = exp }
                return dict
            }
            return NSNull()
        }
        let cookieSetBlock: @convention(block) (JSValue) -> Void = { [weak self] val in
            guard let self, let dict = val.toDictionary(),
                  let name = dict["name"] as? String, !name.isEmpty,
                  let value = dict["value"] as? String,
                  let domain = dict["domain"] as? String, !domain.isEmpty else { return }
            let path = (dict["path"] as? String) ?? "/"
            let expires = dict["expires"] as? Double
            self.upsertCookie(StoredCookie(name: name, value: value, domain: domain.lowercased(), path: path, expires: expires))
        }
        let cookieRemoveBlock: @convention(block) (String, String) -> Void = { [weak self] name, domain in
            guard let self else { return }
            let normName = name.trimmingCharacters(in: .whitespacesAndNewlines)
            let normDomain = domain.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            self.extensionCookies.removeAll { c in
                let nameMatch = normName.isEmpty || c.name == normName
                let domainMatch = normDomain.isEmpty || Self.cookieDomainMatches(cookieDomain: c.domain, host: normDomain)
                return nameMatch && domainMatch
            }
        }
        let cookieClearBlock: @convention(block) () -> Void = { [weak self] in
            self?.extensionCookies.removeAll()
        }
        ctx.setObject(cookieGetBlock, forKeyedSubscript: "__glassCookieGet" as NSString)
        ctx.setObject(cookieSetBlock, forKeyedSubscript: "__glassCookieSet" as NSString)
        ctx.setObject(cookieRemoveBlock, forKeyedSubscript: "__glassCookieRemove" as NSString)
        ctx.setObject(cookieClearBlock, forKeyedSubscript: "__glassCookieClear" as NSString)

        // 3. storage (scoped UserDefaults) & secrets (scoped KeychainStore)
        let scopedNamespace = GlassZipArchive.sha256Hex(of: Data(extID.utf8)).prefix(16)
        let storagePrefix = "GlassMusic.ext.storage.\(scopedNamespace)."
        let allowStorage = manifest.hasPermission("storage")
        let allowSecrets = manifest.hasPermission("secrets") || manifest.hasPermission("storage")
        let storageGet: @convention(block) (String, JSValue) -> Any = { key, fallback in
            guard allowStorage else { return fallback.isUndefined ? "" : (fallback.toObject() ?? "") }
            let safeKey = GlassZipArchive.sha256Hex(of: Data(key.utf8))
            if let val = UserDefaults.standard.string(forKey: storagePrefix + safeKey)
                ?? UserDefaults.standard.string(forKey: "GlassMusic.ext.storage.\(extID).\(key)") {
                return val
            }
            return fallback.isUndefined ? "" : (fallback.toObject() ?? "")
        }
        let storageSet: @convention(block) (String, JSValue) -> Void = { key, val in
            guard allowStorage else { return }
            let safeKey = GlassZipArchive.sha256Hex(of: Data(key.utf8))
            if val.isUndefined || val.isNull {
                UserDefaults.standard.removeObject(forKey: storagePrefix + safeKey)
                UserDefaults.standard.removeObject(forKey: "GlassMusic.ext.storage.\(extID).\(key)")
            } else {
                UserDefaults.standard.set(val.toString() ?? "", forKey: storagePrefix + safeKey)
            }
        }
        let secretsPrefix = "GlassMusic.ext.secret.\(scopedNamespace)."
        let secretsGet: @convention(block) (String) -> String = { key in
            guard allowSecrets else { return "" }
            let safeKey = GlassZipArchive.sha256Hex(of: Data(key.utf8))
            return KeychainStore.read(forKey: secretsPrefix + safeKey)
                ?? KeychainStore.read(forKey: "GlassMusic.ext.secret.\(extID).\(key)")
                ?? ""
        }
        let secretsSet: @convention(block) (String, String) -> Void = { key, val in
            guard allowSecrets else { return }
            let safeKey = GlassZipArchive.sha256Hex(of: Data(key.utf8))
            if val.isEmpty {
                KeychainStore.delete(forKey: secretsPrefix + safeKey)
                KeychainStore.delete(forKey: "GlassMusic.ext.secret.\(extID).\(key)")
            } else {
                KeychainStore.save(val, forKey: secretsPrefix + safeKey)
            }
        }
        ctx.setObject(storageGet, forKeyedSubscript: "__glassStorageGet" as NSString)
        ctx.setObject(storageSet, forKeyedSubscript: "__glassStorageSet" as NSString)
        ctx.setObject(secretsGet, forKeyedSubscript: "__glassSecretsGet" as NSString)
        ctx.setObject(secretsSet, forKeyedSubscript: "__glassSecretsSet" as NSString)

        // 4. crypto & codec native helpers (Coda PluginSDK compatible: hash, hmac, aes/des/3des, rsa, zlib/gzip)
        let hashBlock: @convention(block) (String, String) -> String = { alg, dataB64 in
            Self.nativeHash(algorithm: alg, dataB64: dataB64)
        }
        let hmacBlock: @convention(block) (String, String, String) -> String = { alg, keyB64, dataB64 in
            Self.nativeHmac(algorithm: alg, keyB64: keyB64, dataB64: dataB64)
        }
        let symCryptBlock: @convention(block) (String, Bool, String, String, String, String, String) -> String = {
            alg, encrypt, dataB64, keyB64, ivB64, mode, padding in
            Self.nativeSymmetricCrypt(
                algorithm: alg,
                encrypt: encrypt,
                dataB64: dataB64,
                keyB64: keyB64,
                ivB64: ivB64,
                mode: mode,
                padding: padding
            )
        }
        let rsaEncryptBlock: @convention(block) (String, String, String) -> String = { dataB64, pubKeyPem, padding in
            Self.nativeRsaEncrypt(dataB64: dataB64, publicKeyPem: pubKeyPem, padding: padding)
        }
        let zlibBlock: @convention(block) (String, Bool, String) -> String = { dataB64, compress, format in
            Self.nativeZlib(dataB64: dataB64, compress: compress, format: format)
        }
        let uuidBlock: @convention(block) () -> String = {
            UUID().uuidString.lowercased()
        }
        let randomB64Block: @convention(block) (Int) -> String = { count in
            let safeCount = max(1, min(count, 1024))
            var bytes = [UInt8](repeating: 0, count: safeCount)
            _ = SecRandomCopyBytes(kSecRandomDefault, safeCount, &bytes)
            return Data(bytes).base64EncodedString()
        }
        ctx.setObject(hashBlock, forKeyedSubscript: "__glassHashB64" as NSString)
        ctx.setObject(hmacBlock, forKeyedSubscript: "__glassHmacB64" as NSString)
        ctx.setObject(symCryptBlock, forKeyedSubscript: "__glassSymCryptB64" as NSString)
        ctx.setObject(rsaEncryptBlock, forKeyedSubscript: "__glassRsaEncryptB64" as NSString)
        ctx.setObject(zlibBlock, forKeyedSubscript: "__glassZlibB64" as NSString)
        ctx.setObject(uuidBlock, forKeyedSubscript: "__glassUuid" as NSString)
        ctx.setObject(randomB64Block, forKeyedSubscript: "__glassRandomB64" as NSString)

        let bridgeScript = """
        (function() {
          function bytesToB64(u8) {
            var bin = '';
            for (var i = 0; i < u8.length; i++) bin += String.fromCharCode(u8[i] & 0xff);
            return btoa(bin);
          }
          function b64ToBytes(b64) {
            var bin = atob(String(b64 || ''));
            var out = new Uint8Array(bin.length);
            for (var i = 0; i < bin.length; i++) out[i] = bin.charCodeAt(i);
            return out;
          }
          function utf8ToBytes(str) {
            var s = unescape(encodeURIComponent(String(str || '')));
            var out = new Uint8Array(s.length);
            for (var i = 0; i < s.length; i++) out[i] = s.charCodeAt(i);
            return out;
          }
          function bytesToUtf8(u8) {
            var s = '';
            for (var i = 0; i < u8.length; i++) s += String.fromCharCode(u8[i] & 0xff);
            try { return decodeURIComponent(escape(s)); } catch (_) { return s; }
          }
          function hexToBytes(hex) {
            var clean = String(hex || '').replace(/[^0-9a-fA-F]/g, '');
            var out = new Uint8Array(Math.floor(clean.length / 2));
            for (var i = 0; i < out.length; i++) out[i] = parseInt(clean.substr(i * 2, 2), 16);
            return out;
          }
          function bytesToHex(u8) {
            var out = '';
            for (var i = 0; i < u8.length; i++) out += ('0' + (u8[i] & 0xff).toString(16)).slice(-2);
            return out;
          }
          function toBytes(input) {
            if (input == null) return new Uint8Array(0);
            if (input instanceof Uint8Array) return input;
            if (input instanceof ArrayBuffer) return new Uint8Array(input);
            if (Array.isArray(input)) return new Uint8Array(input);
            if (typeof input === 'object') {
              if (typeof input.base64 === 'string') return b64ToBytes(input.base64);
              if (typeof input.hex === 'string') return hexToBytes(input.hex);
              if (input.buffer instanceof ArrayBuffer) return new Uint8Array(input.buffer, input.byteOffset || 0, input.byteLength || input.buffer.byteLength);
            }
            return utf8ToBytes(String(input));
          }
          function toB64(input) {
            if (input && typeof input === 'object' && typeof input.base64 === 'string') return input.base64;
            return bytesToB64(toBytes(input));
          }
          function formatOut(b64, encoding, defaultEnc) {
            var enc = encoding || defaultEnc || 'hex';
            if (enc === 'base64') return b64;
            var u8 = b64ToBytes(b64);
            if (enc === 'bytes') return u8;
            if (enc === 'utf8') return bytesToUtf8(u8);
            return bytesToHex(u8);
          }
          function runSym(alg, isEncrypt, data, key, options) {
            var opts = options || {};
            var mode = String(opts.mode || 'cbc').toLowerCase();
            var padding = String(opts.padding || 'pkcs7').toLowerCase();
            var ivB64 = opts.iv != null ? toB64(opts.iv) : '';
            var outB64 = __glassSymCryptB64(alg, Boolean(isEncrypt), toB64(data), toB64(key), ivB64, mode, padding);
            return formatOut(outB64, opts.output, isEncrypt ? 'base64' : 'bytes');
          }
          return {
            plugin: { id: \(Self.jsStringLiteral(extID)), version: \(Self.jsStringLiteral(extVersion)) },
            i18n: {
              language: function() { return 'zh-Hans'; },
              text: function(key) { return String(key || ''); }
            },
            device: {
              language: function() { return 'zh-Hans'; },
              platform: function() { return 'ios'; },
              osVersion: '26.0',
              appVersion: '1.0.0',
              deviceId: function() { return 'glassmusic-ios'; }
            },
            log: {
              debug: function() { __glassNativeLog('[DBG] ' + Array.prototype.slice.call(arguments).join(' ')); },
              info: function() { __glassNativeLog('[INFO] ' + Array.prototype.slice.call(arguments).join(' ')); },
              warn: function() { __glassNativeLog('[WARN] ' + Array.prototype.slice.call(arguments).join(' ')); },
              error: function() { __glassNativeLog('[ERR] ' + Array.prototype.slice.call(arguments).join(' ')); }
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
              fetch: function(url, init) { return __glassNetFetch(String(url), init || {}); },
              cookies: {
                get: function(name, domain) { return __glassCookieGet(String(name || ''), String(domain || '')); },
                set: function(cookie) { __glassCookieSet(cookie || {}); },
                remove: function(name, domain) { __glassCookieRemove(String(name || ''), String(domain || '')); },
                clear: function() { __glassCookieClear(); }
              }
            },
            storage: {
              get: function(key, fallback) { return __glassStorageGet(String(key), fallback); },
              set: function(key, val) { __glassStorageSet(String(key), val); },
              remove: function(key) { __glassStorageSet(String(key), null); },
              keys: function() { return []; }
            },
            secrets: {
              get: function(key) { return __glassSecretsGet(String(key)); },
              set: function(key, val) { __glassSecretsSet(String(key), String(val || '')); },
              remove: function(key) { __glassSecretsSet(String(key), ''); },
              legacy: function(key) { return __glassSecretsGet(String(key)); }
            },
            crypto: {
              md5: function(s, enc) { return formatOut(__glassHashB64('md5', toB64(s)), enc, 'hex'); },
              sha1: function(s, enc) { return formatOut(__glassHashB64('sha1', toB64(s)), enc, 'hex'); },
              sha256: function(s, enc) { return formatOut(__glassHashB64('sha256', toB64(s)), enc, 'hex'); },
              sha512: function(s, enc) { return formatOut(__glassHashB64('sha512', toB64(s)), enc, 'hex'); },
              hash: function(alg, s, enc) { return formatOut(__glassHashB64(String(alg || 'sha256').toLowerCase(), toB64(s)), enc, 'hex'); },
              hmac: function(alg, key, data, enc) { return formatOut(__glassHmacB64(String(alg || 'sha256').toLowerCase(), toB64(key), toB64(data)), enc, 'hex'); },
              aes: {
                encrypt: function(data, key, opts) { return runSym('aes', true, data, key, opts); },
                decrypt: function(data, key, opts) { return runSym('aes', false, data, key, opts); }
              },
              des: {
                encrypt: function(data, key, opts) { return runSym('des', true, data, key, opts); },
                decrypt: function(data, key, opts) { return runSym('des', false, data, key, opts); }
              },
              tripleDes: {
                encrypt: function(data, key, opts) { return runSym('3des', true, data, key, opts); },
                decrypt: function(data, key, opts) { return runSym('3des', false, data, key, opts); }
              },
              rsa: {
                encrypt: function(data, publicKey, opts) {
                  var o = opts || {};
                  var outB64 = __glassRsaEncryptB64(toB64(data), String(publicKey || ''), String(o.padding || 'pkcs1').toLowerCase());
                  return formatOut(outB64, o.output, 'bytes');
                }
              },
              uuid: function() { return __glassUuid(); },
              randomBytes: function(n) { return b64ToBytes(__glassRandomB64(Number(n || 16))); }
            },
            codec: {
              utf8: {
                encode: function(s) { return utf8ToBytes(s); },
                decode: function(b) { return bytesToUtf8(toBytes(b)); }
              },
              base64: {
                encode: function(b, opts) {
                  var out = bytesToB64(toBytes(b));
                  if (opts && opts.url) out = out.replace(/\\+/g, '-').replace(/\\//g, '_').replace(/=+$/, '');
                  return out;
                },
                decode: function(s) {
                  var str = String(s || '').replace(/-/g, '+').replace(/_/g, '/');
                  while (str.length % 4 !== 0) str += '=';
                  return b64ToBytes(str);
                }
              },
              hex: {
                encode: function(b) { return bytesToHex(toBytes(b)); },
                decode: function(h) { return hexToBytes(h); }
              },
              latin1: {
                encode: function(s) {
                  var str = String(s || ''), out = new Uint8Array(str.length);
                  for (var i = 0; i < str.length; i++) out[i] = str.charCodeAt(i) & 0xff;
                  return out;
                },
                decode: function(b) {
                  var u8 = toBytes(b), out = '';
                  for (var i = 0; i < u8.length; i++) out += String.fromCharCode(u8[i]);
                  return out;
                }
              },
              zlib: {
                inflate: function(b, format) { return b64ToBytes(__glassZlibB64(toB64(b), false, String(format || 'auto'))); },
                deflate: function(b, format) { return b64ToBytes(__glassZlibB64(toB64(b), true, String(format || 'zlib'))); }
              },
              gzip: {
                decompress: function(b) { return b64ToBytes(__glassZlibB64(toB64(b), false, 'gzip')); },
                compress: function(b) { return b64ToBytes(__glassZlibB64(toB64(b), true, 'gzip')); }
              },
              concat: function() {
                var arrays = [], total = 0;
                for (var i = 0; i < arguments.length; i++) {
                  var u = toBytes(arguments[i]);
                  arrays.push(u);
                  total += u.length;
                }
                var merged = new Uint8Array(total), offset = 0;
                for (var j = 0; j < arrays.length; j++) {
                  merged.set(arrays[j], offset);
                  offset += arrays[j].length;
                }
                return merged;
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

    // MARK: - SSRF Host Guard, Cookie Jar & Native Crypto/Codec Helpers (Coda PluginSDK Compatible)

    /// Blocks loopback, link-local, and RFC1918 private network hosts from JS extension `net.fetch`.
    static func isBlockedPrivateHost(_ rawHost: String) -> Bool {
        let host = rawHost.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            .trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        if host.isEmpty || host == "localhost" || host.hasSuffix(".localhost")
            || host == "::1" || host == "0.0.0.0" || host.hasPrefix("fe80:") || host.hasPrefix("fc") || host.hasPrefix("fd") {
            return true
        }
        let octets = host.split(separator: ".").compactMap { Int($0) }
        if octets.count == 4 && octets.allSatisfy({ (0...255).contains($0) }) {
            let a = octets[0], b = octets[1]
            if a == 127 || a == 10 || a == 0 { return true }
            if a == 169 && b == 254 { return true }
            if a == 192 && b == 168 { return true }
            if a == 172 && (16...31).contains(b) { return true }
        }
        return false
    }

    private static func cookieDomainMatches(cookieDomain: String, host: String) -> Bool {
        let cd = cookieDomain.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
        let h = host.lowercased()
        return h == cd || h.hasSuffix("." + cd)
    }

    private func upsertCookie(_ cookie: StoredCookie) {
        if let idx = extensionCookies.firstIndex(where: { $0.name == cookie.name && $0.domain == cookie.domain && $0.path == cookie.path }) {
            extensionCookies[idx] = cookie
        } else {
            extensionCookies.append(cookie)
        }
    }

    private func matchingCookieHeader(for url: URL) -> String? {
        guard let host = url.host?.lowercased() else { return nil }
        let path = url.path.isEmpty ? "/" : url.path
        let now = Date().timeIntervalSince1970
        let pairs = extensionCookies.compactMap { c -> String? in
            if let exp = c.expires, exp <= now { return nil }
            guard Self.cookieDomainMatches(cookieDomain: c.domain, host: host) else { return nil }
            guard path.hasPrefix(c.path) else { return nil }
            return "\(c.name)=\(c.value)"
        }
        return pairs.isEmpty ? nil : pairs.joined(separator: "; ")
    }

    private func storeResponseCookies(from headers: [String: String], url: URL) {
        let parsed = HTTPCookie.cookies(withResponseHeaderFields: headers, for: url)
        for cookie in parsed {
            upsertCookie(StoredCookie(
                name: cookie.name,
                value: cookie.value,
                domain: cookie.domain.lowercased(),
                path: cookie.path,
                expires: cookie.expiresDate?.timeIntervalSince1970
            ))
        }
    }

    private static func nativeHash(algorithm: String, dataB64: String) -> String {
        guard let data = Data(base64Encoded: dataB64) else { return "" }
        let out: Data
        switch algorithm.lowercased() {
        case "md5": out = Data(Insecure.MD5.hash(data: data))
        case "sha1": out = Data(Insecure.SHA1.hash(data: data))
        case "sha384": out = Data(SHA384.hash(data: data))
        case "sha512": out = Data(SHA512.hash(data: data))
        default: out = Data(SHA256.hash(data: data))
        }
        return out.base64EncodedString()
    }

    private static func nativeHmac(algorithm: String, keyB64: String, dataB64: String) -> String {
        guard let keyData = Data(base64Encoded: keyB64),
              let data = Data(base64Encoded: dataB64) else { return "" }
        let key = SymmetricKey(data: keyData)
        let out: Data
        switch algorithm.lowercased() {
        case "md5": out = Data(HMAC<Insecure.MD5>.authenticationCode(for: data, using: key))
        case "sha1": out = Data(HMAC<Insecure.SHA1>.authenticationCode(for: data, using: key))
        case "sha384": out = Data(HMAC<SHA384>.authenticationCode(for: data, using: key))
        case "sha512": out = Data(HMAC<SHA512>.authenticationCode(for: data, using: key))
        default: out = Data(HMAC<SHA256>.authenticationCode(for: data, using: key))
        }
        return out.base64EncodedString()
    }

    private static func nativeSymmetricCrypt(
        algorithm: String,
        encrypt: Bool,
        dataB64: String,
        keyB64: String,
        ivB64: String,
        mode: String,
        padding: String
    ) -> String {
        guard let input = Data(base64Encoded: dataB64),
              let key = Data(base64Encoded: keyB64) else { return "" }
        let iv = Data(base64Encoded: ivB64) ?? Data()

        if algorithm == "aes" && mode == "gcm" {
            let symKey = SymmetricKey(data: key)
            if encrypt {
                let nonce = iv.isEmpty ? AES.GCM.Nonce() : (try? AES.GCM.Nonce(data: iv))
                if let nonce, let sealed = try? AES.GCM.seal(input, using: symKey, nonce: nonce) {
                    return (sealed.ciphertext + sealed.tag).base64EncodedString()
                }
            } else if input.count >= 16, let nonce = try? AES.GCM.Nonce(data: iv) {
                let ct = input.prefix(input.count - 16)
                let tag = input.suffix(16)
                if let box = try? AES.GCM.SealedBox(nonce: nonce, ciphertext: ct, tag: tag),
                   let plain = try? AES.GCM.open(box, using: symKey) {
                    return plain.base64EncodedString()
                }
            }
            return ""
        }

        let ccAlg: CCAlgorithm
        let blockSize: Int
        switch algorithm {
        case "des":
            ccAlg = CCAlgorithm(kCCAlgorithmDES)
            blockSize = kCCBlockSizeDES
        case "3des":
            ccAlg = CCAlgorithm(kCCAlgorithm3DES)
            blockSize = kCCBlockSize3DES
        default:
            ccAlg = CCAlgorithm(kCCAlgorithmAES)
            blockSize = kCCBlockSizeAES128
        }
        let op = CCOperation(encrypt ? kCCEncrypt : kCCDecrypt)

        if mode == "ctr" {
            var cryptor: CCCryptorRef?
            let status = key.withUnsafeBytes { keyPtr in
                iv.withUnsafeBytes { ivPtr in
                    CCCryptorCreateWithMode(
                        op,
                        CCMode(kCCModeCTR),
                        ccAlg,
                        CCPadding(ccNoPadding),
                        iv.isEmpty ? nil : ivPtr.baseAddress,
                        keyPtr.baseAddress,
                        key.count,
                        nil,
                        0,
                        0,
                        CCModeOptions(kCCModeOptionCTR_BE),
                        &cryptor
                    )
                }
            }
            guard status == kCCSuccess, let cryptor else { return "" }
            defer { CCCryptorRelease(cryptor) }
            var out = [UInt8](repeating: 0, count: input.count + blockSize)
            var outLen: Int = 0
            let upd = input.withUnsafeBytes { inPtr in
                CCCryptorUpdate(cryptor, inPtr.baseAddress, input.count, &out, out.count, &outLen)
            }
            guard upd == kCCSuccess else { return "" }
            return Data(out.prefix(outLen)).base64EncodedString()
        }

        var options: CCOptions = 0
        if padding != "none" { options |= CCOptions(kCCOptionPKCS7Padding) }
        if mode == "ecb" { options |= CCOptions(kCCOptionECBMode) }

        var out = [UInt8](repeating: 0, count: input.count + blockSize)
        var outLen: Int = 0
        let status = key.withUnsafeBytes { keyPtr in
            iv.withUnsafeBytes { ivPtr in
                input.withUnsafeBytes { inPtr in
                    CCCrypt(
                        op,
                        ccAlg,
                        options,
                        keyPtr.baseAddress,
                        key.count,
                        (mode == "ecb" || iv.isEmpty) ? nil : ivPtr.baseAddress,
                        inPtr.baseAddress,
                        input.count,
                        &out,
                        out.count,
                        &outLen
                    )
                }
            }
        }
        guard status == kCCSuccess else { return "" }
        return Data(out.prefix(outLen)).base64EncodedString()
    }

    private static func nativeRsaEncrypt(dataB64: String, publicKeyPem: String, padding: String) -> String {
        guard let input = Data(base64Encoded: dataB64) else { return "" }
        let cleaned = publicKeyPem
            .components(separatedBy: .newlines)
            .filter { !$0.hasPrefix("-----") }
            .joined()
            .replacingOccurrences(of: " ", with: "")
        guard let der = Data(base64Encoded: cleaned) else { return "" }
        let attrs: [String: Any] = [
            kSecAttrKeyType as String: kSecAttrKeyTypeRSA,
            kSecAttrKeyClass as String: kSecAttrKeyClassPublic
        ]
        var cfErr: Unmanaged<CFError>?
        guard let secKey = SecKeyCreateWithData(der as CFData, attrs as CFDictionary, &cfErr) else {
            return ""
        }
        let secAlg: SecKeyAlgorithm
        switch padding {
        case "oaep": secAlg = .rsaEncryptionOAEPSHA1
        case "oaep-sha256": secAlg = .rsaEncryptionOAEPSHA256
        case "none": secAlg = .rsaEncryptionRaw
        default: secAlg = .rsaEncryptionPKCS1
        }
        guard SecKeyIsAlgorithmSupported(secKey, .encrypt, secAlg),
              let encrypted = SecKeyCreateEncryptedData(secKey, secAlg, input as CFData, &cfErr) as Data? else {
            return ""
        }
        return encrypted.base64EncodedString()
    }

    private static func nativeZlib(dataB64: String, compress: Bool, format: String) -> String {
        guard let input = Data(base64Encoded: dataB64), !input.isEmpty else { return "" }
        let fmt = format.lowercased()
        if compress {
            let cap = max(64, input.count + 64)
            var dst = [UInt8](repeating: 0, count: cap)
            let written = input.withUnsafeBytes { rawBuf -> Int in
                guard let base = rawBuf.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                return compression_encode_buffer(&dst, cap, base, input.count, nil, COMPRESSION_ZLIB)
            }
            guard written > 0 else { return "" }
            let rawDeflate = Data(dst.prefix(written))
            if fmt == "raw" {
                return rawDeflate.base64EncodedString()
            } else if fmt == "gzip" {
                var out = Data([0x1f, 0x8b, 0x08, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x03])
                out.append(rawDeflate)
                var crc = crc32(input).littleEndian
                var isize = UInt32(truncatingIfNeeded: input.count).littleEndian
                out.append(Data(bytes: &crc, count: 4))
                out.append(Data(bytes: &isize, count: 4))
                return out.base64EncodedString()
            } else {
                var out = Data([0x78, 0x9c])
                out.append(rawDeflate)
                var adler = adler32(input).bigEndian
                out.append(Data(bytes: &adler, count: 4))
                return out.base64EncodedString()
            }
        } else {
            var payload = input
            let bytes = [UInt8](input)
            if fmt == "gzip" || (fmt == "auto" && bytes.count >= 18 && bytes[0] == 0x1f && bytes[1] == 0x8b) {
                if let stripped = stripGzipHeaderAndTrailer(bytes) {
                    payload = stripped
                }
            } else if fmt == "zlib" || (fmt == "auto" && bytes.count >= 6 && bytes[0] == 0x78) {
                payload = Data(bytes[2..<(bytes.count - 4)])
            }
            var dstSize = max(payload.count * 4, 4096)
            for _ in 0..<6 {
                var dst = [UInt8](repeating: 0, count: dstSize)
                let decoded = payload.withUnsafeBytes { rawBuf -> Int in
                    guard let base = rawBuf.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                    return compression_decode_buffer(&dst, dstSize, base, payload.count, nil, COMPRESSION_ZLIB)
                }
                if decoded > 0 && decoded < dstSize {
                    return Data(dst.prefix(decoded)).base64EncodedString()
                }
                dstSize *= 4
                if dstSize > 16 * 1024 * 1024 { break }
            }
            return ""
        }
    }

    private static func stripGzipHeaderAndTrailer(_ bytes: [UInt8]) -> Data? {
        guard bytes.count > 18, bytes[0] == 0x1f, bytes[1] == 0x8b else { return nil }
        let flags = bytes[3]
        var idx = 10
        if (flags & 0x04) != 0 {
            guard idx + 2 <= bytes.count else { return nil }
            let xlen = Int(bytes[idx]) | (Int(bytes[idx + 1]) << 8)
            idx += 2 + xlen
        }
        if (flags & 0x08) != 0 {
            while idx < bytes.count && bytes[idx] != 0 { idx += 1 }
            idx += 1
        }
        if (flags & 0x10) != 0 {
            while idx < bytes.count && bytes[idx] != 0 { idx += 1 }
            idx += 1
        }
        if (flags & 0x02) != 0 { idx += 2 }
        guard idx < bytes.count - 8 else { return nil }
        return Data(bytes[idx..<(bytes.count - 8)])
    }

    private static func crc32(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xffffffff
        for byte in data {
            crc ^= UInt32(byte)
            for _ in 0..<8 {
                crc = (crc & 1) != 0 ? (crc >> 1) ^ 0xedb88320 : (crc >> 1)
            }
        }
        return ~crc
    }

    private static func adler32(_ data: Data) -> UInt32 {
        var a: UInt32 = 1
        var b: UInt32 = 0
        for byte in data {
            a = (a + UInt32(byte)) % 65521
            b = (b + a) % 65521
        }
        return (b << 16) | a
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
