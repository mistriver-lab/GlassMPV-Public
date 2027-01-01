import Foundation
import SwiftUI

// MARK: - GlassMusic Dual-Track Extension Repository & Lifecycle Manager
//
// Strictly separates:
//   1. Catalog / Account Extensions (login, playlists, home feeds, search metadata)
//   2. Audio Source Extensions (zero-login playback stream resolution)
// Supports subscribing to standard JSON extension indexes and hot-installing
// ZIP-packaged JS extensions with SHA-256 verification.

struct GlassExtensionRepoEntry: Codable, Hashable, Sendable, Identifiable {
    let id: String
    let name: String
    let version: String
    let description: String?
    let author: String?
    let url: String
    let sha256: String?
    let channel: String?
    let category: String?
    let tag: String?
    let recommended: Bool?
    let deprecated: Bool?

    var isAudioCategory: Bool {
        if let category = category?.lowercased() {
            return category == "audio"
        }
        let lowerID = id.lowercased()
        if lowerID.contains("audio") || lowerID.contains("aggregator") {
            return true
        }
        if let tag, tag.contains("音源") {
            return true
        }
        return false
    }

    var isPlatformCategory: Bool {
        if let category = category?.lowercased() {
            return category == "platform"
        }
        if id.lowercased().contains("platform") {
            return true
        }
        if let tag, tag.contains("平台") {
            return true
        }
        return false
    }

    var isRecommended: Bool { recommended == true }
    var isDeprecated: Bool { deprecated == true || channel?.lowercased() == "experimental" }
}

struct GlassExtensionRepoIndexPayload: Codable, Sendable {
    let name: String?
    let plugins: [GlassExtensionRepoEntry]
}

struct GlassExtensionRepo: Codable, Hashable, Sendable, Identifiable {
    var id: String { url }
    let url: String
    var name: String
    var lastUpdated: Date
    var entries: [GlassExtensionRepoEntry]
}

struct GlassInstalledExtension: Codable, Hashable, Sendable, Identifiable {
    var id: String { manifest.id }
    let manifest: GlassExtensionManifest
    let archiveFilename: String
    let sha256: String
    let sourceRepoURL: String?
    let installedAt: Date
    /// Track A: Independent toggle for account/catalog capabilities.
    var isCatalogEnabled: Bool
    /// Track B: Independent toggle for audio playback resolution.
    var isAudioEnabled: Bool
    /// Ordering weight for audio resolution (lower runs first).
    var audioPriority: Int
}

enum GlassExtensionManagerError: Error, LocalizedError, Sendable {
    case invalidURL(String)
    case httpFailure(Int)
    case checksumMismatch(expected: String, actual: String)
    case missingManifest
    case invalidManifest(String)

    var errorDescription: String? {
        switch self {
        case .invalidURL(let raw): return "无效的订阅源地址：\(raw)"
        case .httpFailure(let code): return "下载失败（HTTP \(code)）"
        case .checksumMismatch(let expected, let actual):
            return "SHA-256 校验失败（预期 \(expected.prefix(8))，实际 \(actual.prefix(8))）"
        case .missingManifest: return "扩展包内缺少 plugin.json 清单"
        case .invalidManifest(let msg): return "扩展清单解析失败：\(msg)"
        }
    }
}

/// Built-in internal channels inside `glassmusic-aggregator` that users can reorder or toggle.
enum AggregatorChannel: String, Codable, CaseIterable, Identifiable, Sendable {
    case bilibili
    case youtube

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .bilibili: return "Bilibili（B 站）"
        case .youtube: return "YouTube（油管）"
        }
    }

    var subtitle: String {
        switch self {
        case .bilibili: return "优先直连 MP4 / 标准 AAC，适合国内网络与华语曲库"
        case .youtube: return "InnerTube 纯音频 AAC / HLS，适合海外网络与欧美日韩曲库"
        }
    }
}

struct AggregatorChannelItem: Codable, Hashable, Identifiable, Sendable {
    let channel: AggregatorChannel
    var isEnabled: Bool

    var id: String { channel.rawValue }
}

/// Granular audio execution slot preserving exact user ordering even when
/// multiple third-party JS audio extensions are interleaved with native Swift engines.
enum AudioExecutionSlot: Hashable, Sendable {
    case native(AudioService.ResolvedSource)
    case jsExtension(id: String)

    var resolvedSource: AudioService.ResolvedSource {
        switch self {
        case .native(let source): return source
        case .jsExtension: return .audioExtension
        }
    }
}

/// Non-MainActor actor that holds active JS extension instances for zero-hop audio resolution.
actor GlassExtensionAudioRegistry {
    static let shared = GlassExtensionAudioRegistry()

    private struct OrderedEntry {
        let id: String
        let priority: Int
        let instance: GlassExtensionInstance
    }

    private var activeAudioEntries: [OrderedEntry] = []
    private var aggregatorChannelOrder: [String] = AggregatorChannel.allCases.map(\.rawValue)

    func updateAudioInstances(_ items: [(id: String, priority: Int, instance: GlassExtensionInstance)]) {
        activeAudioEntries = items
            .map { OrderedEntry(id: $0.id, priority: $0.priority, instance: $0.instance) }
            .sorted { $0.priority < $1.priority }
    }

    func updateAggregatorChannelOrder(_ channels: [String]) {
        aggregatorChannelOrder = channels
    }

    /// Native Swift audio engines unlocked on demand when their corresponding
    /// standalone audio extension is installed and enabled by the user.
    static let nativeEngineMap: [String: AudioService.ResolvedSource] = [
        "glassmusic-audio-bilibili": .bilibili,
        "glassmusic-audio-kuwo": .kuwo,
        "glassmusic-audio-youtube": .youtube,
        "glassmusic-audio-netease": .netease,
        "glassmusic-audio-meting": .meting,
        "glassmusic-audio-piped": .piped
    ]

    func hasActiveAudioExtensions() -> Bool {
        !activeAudioEntries.isEmpty
    }

    func hasActiveJSAudioExtensions() -> Bool {
        activeAudioEntries.contains { Self.nativeEngineMap[$0.id] == nil }
    }

    func enabledNativeAudioSources() -> [AudioService.ResolvedSource] {
        var seen: Set<AudioService.ResolvedSource> = []
        var ordered: [AudioService.ResolvedSource] = []
        for entry in activeAudioEntries {
            if let native = Self.nativeEngineMap[entry.id], seen.insert(native).inserted {
                ordered.append(native)
            }
        }
        return ordered
    }

    /// Combined playback source order preserving the user's extension priority:
    /// native-backed extensions map to their Swift engine, while JS/Coda extensions
    /// map to `.audioExtension`.
    func orderedAudioSources() -> [AudioService.ResolvedSource] {
        var seen: Set<AudioService.ResolvedSource> = []
        var ordered: [AudioService.ResolvedSource] = []
        for entry in activeAudioEntries {
            let mapped = Self.nativeEngineMap[entry.id] ?? .audioExtension
            if seen.insert(mapped).inserted {
                ordered.append(mapped)
            }
        }
        return ordered
    }

    /// Exact per-extension execution slots preserving user ordering across both
    /// native Swift engines and multiple third-party JS/Coda audio extensions.
    func orderedExecutionSlots() -> [AudioExecutionSlot] {
        var seen: Set<AudioExecutionSlot> = []
        var ordered: [AudioExecutionSlot] = []
        for entry in activeAudioEntries {
            let slot: AudioExecutionSlot = Self.nativeEngineMap[entry.id].map { .native($0) } ?? .jsExtension(id: entry.id)
            if seen.insert(slot).inserted {
                ordered.append(slot)
            }
        }
        return ordered
    }

    /// Resolves playable audio via a single specific JS/Coda audio extension ID.
    func resolveAudio(
        extensionID: String,
        track: Track,
        quality: String = "lossless",
        excludedChannels: Set<String> = []
    ) async -> ResolvedAudio? {
        guard let entry = activeAudioEntries.first(where: { $0.id == extensionID && Self.nativeEngineMap[$0.id] == nil }) else {
            return nil
        }
        return await resolveEntry(
            entry,
            track: track,
            quality: quality,
            orderedChannels: aggregatorChannelOrder,
            excludedChannels: excludedChannels
        )
    }

    /// Resolves playable audio sequentially across enabled JS/Coda audio extensions in priority order,
    /// validating each returned stream through GlassMusic's 4-layer `probePlayable` verifier.
    func resolveAudio(
        track: Track,
        quality: String = "lossless",
        excludedChannels: Set<String> = []
    ) async -> ResolvedAudio? {
        let snapshot = activeAudioEntries.filter { Self.nativeEngineMap[$0.id] == nil }
        let orderedChannels = aggregatorChannelOrder
        guard !snapshot.isEmpty else { return nil }

        for entry in snapshot {
            if let resolved = await resolveEntry(
                entry,
                track: track,
                quality: quality,
                orderedChannels: orderedChannels,
                excludedChannels: excludedChannels
            ) {
                return resolved
            }
        }
        return nil
    }

    private func resolveEntry(
        _ entry: OrderedEntry,
        track: Track,
        quality: String,
        orderedChannels: [String],
        excludedChannels: Set<String>
    ) async -> ResolvedAudio? {
        do {
            let result = try await entry.instance.resolveAudio(
                track: track,
                quality: quality,
                aggregatorChannels: orderedChannels,
                excludedChannels: Array(excludedChannels)
            )
            let detail = result.channelLabel.map { "扩展:\(entry.id)/\($0)" } ?? "扩展:\(entry.id)"
            let candidate = ResolvedAudio(
                url: result.url,
                source: .audioExtension,
                format: result.format,
                providerDetail: detail,
                headers: result.headers
            )
            let verdict = await AudioService.probePlayable(candidate, expectedDuration: track.duration)
            if verdict.isValid {
                await AudioDiagnosticsStore.shared.recordSuccess(provider: detail)
                await AppLogger.shared.log(.audio, "扩展音源命中：\(detail) [\(result.qualityLabel)]")
                return candidate
            }
            await AudioDiagnosticsStore.shared.recordFailure(provider: detail, reason: "探活未通过：\(verdict.reason)")
        } catch {
            await AudioDiagnosticsStore.shared.recordFailure(
                provider: "扩展:\(entry.id)",
                reason: error.localizedDescription
            )
        }
        return nil
    }
}

/// Non-MainActor actor that holds active Track A (Account & Catalog) JS extension instances,
/// strictly decoupled from `GlassExtensionAudioRegistry`.
actor GlassExtensionCatalogRegistry {
    static let shared = GlassExtensionCatalogRegistry()

    private struct CatalogEntry {
        let id: String
        let instance: GlassExtensionInstance
    }

    private var activeCatalogEntries: [CatalogEntry] = []

    func updateCatalogInstances(_ items: [(id: String, instance: GlassExtensionInstance)]) {
        activeCatalogEntries = items.map { CatalogEntry(id: $0.id, instance: $0.instance) }
    }

    func activeCatalogIDs() -> [String] {
        activeCatalogEntries.map(\.id)
    }

    func hasActiveCatalogExtensions() -> Bool {
        !activeCatalogEntries.isEmpty
    }

    func searchTracks(query: String, limit: Int = 20) async -> [Track] {
        let snapshot = activeCatalogEntries
        guard !snapshot.isEmpty else { return [] }
        var combined: [Track] = []
        var seen: Set<String> = []
        for entry in snapshot {
            guard let tracks = try? await entry.instance.searchTracks(query: query, limit: limit) else {
                continue
            }
            for t in tracks where seen.insert(t.id).inserted {
                combined.append(t)
            }
        }
        return combined
    }

    func fetchLyrics(track: Track) async -> GlassExtensionLyricResult? {
        let snapshot = activeCatalogEntries
        for entry in snapshot {
            if let result = try? await entry.instance.fetchLyrics(track: track), !result.lrc.isEmpty {
                return result
            }
        }
        return nil
    }

    func fetchPlaylists() async -> [GlassExtensionPlaylistSummary] {
        let snapshot = activeCatalogEntries
        var out: [GlassExtensionPlaylistSummary] = []
        for entry in snapshot {
            if let lists = try? await entry.instance.fetchPlaylists() {
                out.append(contentsOf: lists)
            }
        }
        return out
    }
}

@MainActor
final class GlassExtensionManager: ObservableObject {
    static let shared = GlassExtensionManager()
    nonisolated static let officialRepositoryURL = "https://raw.githubusercontent.com/mistriver-lab/GlassMPV-Public/main/Extensions/dist/index.json"
    nonisolated static let officialAggregatorExtensionID = "glassmusic-aggregator"
    nonisolated static let recommendedAudioExtensionIDs = [
        "glassmusic-audio-bilibili",
        "glassmusic-audio-kuwo"
    ]

    @Published private(set) var repositories: [GlassExtensionRepo] = []
    @Published private(set) var installed: [GlassInstalledExtension] = []
    @Published private(set) var aggregatorChannels: [AggregatorChannelItem] = AggregatorChannel.allCases.map {
        AggregatorChannelItem(channel: $0, isEnabled: true)
    }
    @Published var isWorking: Bool = false
    @Published var statusMessage: String?

    private let reposKey = "GlassMusic.extensions.repos.v1"
    private let installedKey = "GlassMusic.extensions.installed.v1"
    private let aggregatorChannelsKey = "GlassMusic.extensions.aggregatorChannels.v1"
    private var loadedInstances: [String: GlassExtensionInstance] = [:]

    private init() {
        loadState()
        rebuildActiveInstances()
    }

    /// Separate view: Track A (Catalog & Account extensions)
    var catalogExtensions: [GlassInstalledExtension] {
        installed.filter { $0.manifest.providesCatalogData }
    }

    /// Separate view: Track B (Audio Source extensions, sorted by user priority)
    var audioSourceExtensions: [GlassInstalledExtension] {
        installed
            .filter { $0.manifest.providesAudioSource }
            .sorted { $0.audioPriority < $1.audioPriority }
    }

    var enabledAudioExtensionCount: Int {
        audioSourceExtensions.filter(\.isAudioEnabled).count
    }

    var hasEnabledAudioExtension: Bool {
        enabledAudioExtensionCount > 0
    }

    /// Canonical platform IDs currently unlocked by installed & enabled Track A platform extensions.
    var enabledPlatformIDs: Set<String> {
        Set(
            catalogExtensions
                .filter(\.isCatalogEnabled)
                .compactMap { $0.manifest.resolvedPlatformID }
        )
    }

    /// Pure-shell Home channels: ONLY platforms whose corresponding extension is installed & enabled.
    var enabledHomePlatforms: [HomeRecommendationSource] {
        let active = enabledPlatformIDs
        return HomeRecommendationSource.allCases.filter { active.contains($0.rawValue) }
    }

    /// Pure-shell Account Login entries: ONLY platforms whose corresponding extension is installed & enabled.
    var enabledLoginPlatforms: [LoginPlatform] {
        let active = enabledPlatformIDs
        return LoginPlatform.allCases.filter { active.contains($0.rawValue) }
    }

    func isHomePlatformEnabled(_ source: HomeRecommendationSource) -> Bool {
        enabledPlatformIDs.contains(source.rawValue)
    }

    func isLoginPlatformEnabled(_ platform: LoginPlatform) -> Bool {
        enabledPlatformIDs.contains(platform.rawValue)
    }

    var isOfficialAggregatorInstalled: Bool {
        installed.contains { $0.id == Self.officialAggregatorExtensionID }
    }

    var hasRecommendedAudioInstalled: Bool {
        Self.recommendedAudioExtensionIDs.allSatisfy { recID in
            installed.contains { $0.id == recID }
        }
    }

    /// True when the legacy JS aggregator is enabled alongside native Bilibili or YouTube
    /// audio engines, causing redundant dual-layer resolution for the same platforms.
    var hasOverlappingAggregatorAndNativeAudio: Bool {
        let enabledIDs = Set(audioSourceExtensions.filter(\.isAudioEnabled).map(\.id))
        guard enabledIDs.contains(Self.officialAggregatorExtensionID) else { return false }
        return enabledIDs.contains("glassmusic-audio-bilibili")
            || enabledIDs.contains("glassmusic-audio-kuwo")
            || enabledIDs.contains("glassmusic-audio-youtube")
    }

    /// Resolves relative package URLs (e.g. `./glassmusic-aggregator.glassplugin`) against the repository index URL.
    nonisolated static func resolvePackageURL(entryURL: String, relativeTo repoURL: String?) -> URL? {
        let trimmed = entryURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if let abs = URL(string: trimmed),
           let scheme = abs.scheme?.lowercased(),
           scheme == "http" || scheme == "https" {
            return abs
        }
        if let repoURL,
           let base = URL(string: repoURL),
           let resolved = URL(string: trimmed, relativeTo: base)?.absoluteURL,
           let scheme = resolved.scheme?.lowercased(),
           scheme == "http" || scheme == "https" {
            return resolved
        }
        return nil
    }

    // MARK: - Repository Subscriptions

    @discardableResult
    func syncOfficialRepository() async throws -> GlassExtensionRepo {
        try await addOrRefreshRepository(urlString: Self.officialRepositoryURL)
    }

    /// One-tap sync & install for recommended native audio engines (Bilibili + YouTube).
    @discardableResult
    func installRecommendedAudioSources() async throws -> [GlassInstalledExtension] {
        let repo = try await syncOfficialRepository()
        var results: [GlassInstalledExtension] = []
        for targetID in Self.recommendedAudioExtensionIDs {
            if let entry = repo.entries.first(where: { $0.id == targetID }) {
                let record = try await install(entry: entry, from: repo.url)
                results.append(record)
            }
        }
        if results.isEmpty {
            let fallback = try await installOfficialAggregator()
            results.append(fallback)
        } else {
            statusMessage = "已安装推荐主力音源（\(results.map { $0.manifest.displayName }.joined(separator: " + "))）"
        }
        return results
    }

    /// One-tap sync & install/update for GlassMusic's built-in zero-login aggregator audio extension.
    @discardableResult
    func installOfficialAggregator() async throws -> GlassInstalledExtension {
        let repo = try await syncOfficialRepository()
        guard let entry = repo.entries.first(where: { $0.id == Self.officialAggregatorExtensionID }) else {
            throw GlassExtensionManagerError.missingManifest
        }
        return try await install(entry: entry, from: repo.url)
    }

    func addOrRefreshRepository(urlString: String) async throws -> GlassExtensionRepo {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            throw GlassExtensionManagerError.invalidURL(trimmed)
        }

        isWorking = true
        defer { isWorking = false }

        let (data, response) = try await URLSession.shared.data(for: AudioService.request(url: url, timeout: 15))
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw GlassExtensionManagerError.httpFailure(http.statusCode)
        }

        let payload = try JSONDecoder().decode(GlassExtensionRepoIndexPayload.self, from: data)
        let repoName = (payload.name?.isEmpty == false ? payload.name! : (url.host ?? "自定义扩展源"))
        let repo = GlassExtensionRepo(
            url: trimmed,
            name: repoName,
            lastUpdated: Date(),
            entries: payload.plugins
        )

        if let idx = repositories.firstIndex(where: { $0.url == trimmed }) {
            repositories[idx] = repo
        } else {
            repositories.append(repo)
        }
        persistState()
        statusMessage = "已同步扩展源「\(repo.name)」（\(repo.entries.count) 个扩展）"
        return repo
    }

    func removeRepository(url: String) {
        repositories.removeAll { $0.url == url }
        persistState()
    }

    // MARK: - Install / Uninstall

    func install(entry: GlassExtensionRepoEntry, from repoURL: String?) async throws -> GlassInstalledExtension {
        guard let url = Self.resolvePackageURL(entryURL: entry.url, relativeTo: repoURL) else {
            throw GlassExtensionManagerError.invalidURL(entry.url)
        }
        isWorking = true
        defer { isWorking = false }

        let (data, response) = try await URLSession.shared.data(for: AudioService.request(url: url, timeout: 25))
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw GlassExtensionManagerError.httpFailure(http.statusCode)
        }

        let record = try installFromArchiveData(data, expectedSHA256: entry.sha256, repoURL: repoURL)
        statusMessage = "已安装「\(record.manifest.displayName)」v\(record.manifest.version)"
        return record
    }

    /// Validates, unpacks, verifies checksum, persists, and registers an extension archive.
    @discardableResult
    func installFromArchiveData(
        _ data: Data,
        expectedSHA256: String? = nil,
        repoURL: String? = nil
    ) throws -> GlassInstalledExtension {
        let actualSHA = GlassZipArchive.sha256Hex(of: data)
        if let expected = expectedSHA256?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
           !expected.isEmpty,
           expected != actualSHA {
            throw GlassExtensionManagerError.checksumMismatch(expected: expected, actual: actualSHA)
        }

        let entries = try GlassZipArchive.extractEntries(from: data)
        guard let manifestData = entries["plugin.json"] else {
            throw GlassExtensionManagerError.missingManifest
        }

        let manifest: GlassExtensionManifest
        do {
            manifest = try JSONDecoder().decode(GlassExtensionManifest.self, from: manifestData)
        } catch {
            throw GlassExtensionManagerError.invalidManifest(error.localizedDescription)
        }

        guard entries[manifest.entryFile] != nil else {
            throw GlassExtensionRuntimeError.missingEntryScript(manifest.entryFile)
        }

        let filename = "\(Self.sanitizedFilename(manifest.id)).glassplugin"
        let destURL = try storageDirectory().appendingPathComponent(filename)
        try data.write(to: destURL, options: .atomic)

        let existing = installed.first { $0.id == manifest.id }
        let nextPriority = existing?.audioPriority ?? ((installed.map(\.audioPriority).max() ?? -1) + 1)

        // Default policy: standalone audio extensions enable audio immediately;
        // catalog extensions enable catalog immediately (and audio if supported, user can toggle independently).
        let record = GlassInstalledExtension(
            manifest: manifest,
            archiveFilename: filename,
            sha256: actualSHA,
            sourceRepoURL: repoURL ?? existing?.sourceRepoURL,
            installedAt: Date(),
            isCatalogEnabled: existing?.isCatalogEnabled ?? manifest.providesCatalogData,
            isAudioEnabled: existing?.isAudioEnabled ?? manifest.providesAudioSource,
            audioPriority: nextPriority
        )

        if let idx = installed.firstIndex(where: { $0.id == manifest.id }) {
            installed[idx] = record
        } else {
            installed.append(record)
        }

        loadedInstances[manifest.id] = GlassExtensionInstance(manifest: manifest, entries: entries)
        persistState()
        syncAudioRegistry()
        syncCatalogRegistry()
        return record
    }

    func uninstall(id: String) {
        if let existing = installed.first(where: { $0.id == id }),
           let dir = try? storageDirectory() {
            try? FileManager.default.removeItem(at: dir.appendingPathComponent(existing.archiveFilename))
        }
        installed.removeAll { $0.id == id }
        loadedInstances.removeValue(forKey: id)
        persistState()
        syncAudioRegistry()
        syncCatalogRegistry()
        statusMessage = "已卸载扩展"
    }

    // MARK: - Independent Dual-Track Toggles & Priority

    func setCatalogEnabled(_ enabled: Bool, for id: String) {
        guard let idx = installed.firstIndex(where: { $0.id == id }) else { return }
        installed[idx].isCatalogEnabled = enabled
        persistState()
        syncCatalogRegistry()
    }

    func setAudioEnabled(_ enabled: Bool, for id: String) {
        guard let idx = installed.firstIndex(where: { $0.id == id }) else { return }
        installed[idx].isAudioEnabled = enabled
        persistState()
        syncAudioRegistry()
    }

    func moveAudioExtensionToTop(id: String) {
        var ordered = audioSourceExtensions
        guard let idx = ordered.firstIndex(where: { $0.id == id }), idx > 0 else { return }
        let moved = ordered.remove(at: idx)
        ordered.insert(moved, at: 0)
        applyAudioExtensionOrder(ordered)
    }

    func moveAudioExtension(id: String, offset: Int) {
        var ordered = audioSourceExtensions
        guard let idx = ordered.firstIndex(where: { $0.id == id }) else { return }
        let target = idx + offset
        guard target >= 0, target < ordered.count, target != idx else { return }
        let moved = ordered.remove(at: idx)
        ordered.insert(moved, at: target)
        applyAudioExtensionOrder(ordered)
    }

    func moveAudioExtensions(from source: IndexSet, to destination: Int) {
        var ordered = audioSourceExtensions
        ordered.move(fromOffsets: source, toOffset: destination)
        applyAudioExtensionOrder(ordered)
    }

    private func applyAudioExtensionOrder(_ ordered: [GlassInstalledExtension]) {
        for (rank, item) in ordered.enumerated() {
            if let i = installed.firstIndex(where: { $0.id == item.id }) {
                installed[i].audioPriority = rank
            }
        }
        persistState()
        syncAudioRegistry()
    }

    // MARK: - Persistence & Runtime Sync

    private func storageDirectory() throws -> URL {
        let base = try FileManager.default.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        let dir = base.appendingPathComponent("GlassMusic/Extensions", isDirectory: true)
        if !FileManager.default.fileExists(atPath: dir.path) {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dir
    }

    private func loadState() {
        if let rawRepos = UserDefaults.standard.data(forKey: reposKey),
           let decoded = try? JSONDecoder().decode([GlassExtensionRepo].self, from: rawRepos) {
            repositories = decoded
        }
        if let rawInstalled = UserDefaults.standard.data(forKey: installedKey),
           let decoded = try? JSONDecoder().decode([GlassInstalledExtension].self, from: rawInstalled) {
            installed = decoded
        }
        if let rawChannels = UserDefaults.standard.data(forKey: aggregatorChannelsKey),
           let decoded = try? JSONDecoder().decode([AggregatorChannelItem].self, from: rawChannels),
           !decoded.isEmpty {
            var merged = decoded
            for ch in AggregatorChannel.allCases where !merged.contains(where: { $0.channel == ch }) {
                merged.append(AggregatorChannelItem(channel: ch, isEnabled: true))
            }
            aggregatorChannels = merged
        }
    }

    func moveAggregatorChannel(id: String, offset: Int) {
        guard let idx = aggregatorChannels.firstIndex(where: { $0.id == id }) else { return }
        let target = idx + offset
        guard target >= 0 && target < aggregatorChannels.count else { return }
        let item = aggregatorChannels.remove(at: idx)
        aggregatorChannels.insert(item, at: target)
        persistState()
        syncAudioRegistry()
    }

    func moveAggregatorChannels(from source: IndexSet, to destination: Int) {
        var list = aggregatorChannels
        let moving = source.sorted().map { list[$0] }
        for idx in source.sorted(by: >) {
            list.remove(at: idx)
        }
        let adjustedDest = destination - source.filter { $0 < destination }.count
        list.insert(contentsOf: moving, at: max(0, min(adjustedDest, list.count)))
        aggregatorChannels = list
        persistState()
        syncAudioRegistry()
    }

    func setAggregatorChannelEnabled(_ enabled: Bool, for id: String) {
        guard let idx = aggregatorChannels.firstIndex(where: { $0.id == id }) else { return }
        // Keep at least one channel enabled so the aggregator never becomes an empty no-op.
        if !enabled && aggregatorChannels.filter(\.isEnabled).count <= 1 {
            return
        }
        aggregatorChannels[idx].isEnabled = enabled
        persistState()
        syncAudioRegistry()
    }

    private func persistState() {
        if let data = try? JSONEncoder().encode(repositories) {
            UserDefaults.standard.set(data, forKey: reposKey)
        }
        if let data = try? JSONEncoder().encode(installed) {
            UserDefaults.standard.set(data, forKey: installedKey)
        }
        if let data = try? JSONEncoder().encode(aggregatorChannels) {
            UserDefaults.standard.set(data, forKey: aggregatorChannelsKey)
        }
    }

    private func rebuildActiveInstances() {
        guard let dir = try? storageDirectory() else { return }
        for ext in installed {
            let fileURL = dir.appendingPathComponent(ext.archiveFilename)
            guard let archiveData = try? Data(contentsOf: fileURL),
                  let entries = try? GlassZipArchive.extractEntries(from: archiveData) else {
                continue
            }
            loadedInstances[ext.id] = GlassExtensionInstance(manifest: ext.manifest, entries: entries)
        }
        syncAudioRegistry()
        syncCatalogRegistry()
    }

    private var audioSyncChain: Task<Void, Never>?
    private var catalogSyncChain: Task<Void, Never>?

    private func syncAudioRegistry() {
        let active: [(id: String, priority: Int, instance: GlassExtensionInstance)] = audioSourceExtensions
            .filter(\.isAudioEnabled)
            .compactMap { ext in
                guard let instance = loadedInstances[ext.id] else { return nil }
                return (id: ext.id, priority: ext.audioPriority, instance: instance)
            }
        let activeChannels = aggregatorChannels.filter(\.isEnabled).map(\.id)
        let prev = audioSyncChain
        audioSyncChain = Task {
            _ = await prev?.value
            await GlassExtensionAudioRegistry.shared.updateAggregatorChannelOrder(activeChannels)
            await GlassExtensionAudioRegistry.shared.updateAudioInstances(active)
        }
    }

    /// Awaits synchronization of both Track A and Track B runtime registries (useful for deterministic verification).
    func flushRegistrySync() async {
        _ = await audioSyncChain?.value
        _ = await catalogSyncChain?.value
        let activeAudio: [(id: String, priority: Int, instance: GlassExtensionInstance)] = audioSourceExtensions
            .filter(\.isAudioEnabled)
            .compactMap { ext in
                guard let instance = loadedInstances[ext.id] else { return nil }
                return (id: ext.id, priority: ext.audioPriority, instance: instance)
            }
        let activeChannels = aggregatorChannels.filter(\.isEnabled).map(\.id)
        let activeCatalog: [(id: String, instance: GlassExtensionInstance)] = catalogExtensions
            .filter(\.isCatalogEnabled)
            .compactMap { ext in
                guard let instance = loadedInstances[ext.id] else { return nil }
                return (id: ext.id, instance: instance)
            }
        await GlassExtensionAudioRegistry.shared.updateAggregatorChannelOrder(activeChannels)
        await GlassExtensionAudioRegistry.shared.updateAudioInstances(activeAudio)
        await GlassExtensionCatalogRegistry.shared.updateCatalogInstances(activeCatalog)
    }

    private func syncCatalogRegistry() {
        let active: [(id: String, instance: GlassExtensionInstance)] = catalogExtensions
            .filter(\.isCatalogEnabled)
            .compactMap { ext in
                guard let instance = loadedInstances[ext.id] else { return nil }
                return (id: ext.id, instance: instance)
            }
        let prev = catalogSyncChain
        catalogSyncChain = Task {
            _ = await prev?.value
            await GlassExtensionCatalogRegistry.shared.updateCatalogInstances(active)
        }
    }

    private static func sanitizedFilename(_ raw: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        let cleaned = String(raw.unicodeScalars.map { allowed.contains($0) ? Character($0) : "_" })
        let shortHash = GlassZipArchive.sha256Hex(of: Data(raw.utf8)).prefix(8)
        return "\(cleaned)_\(shortHash)"
    }
}
