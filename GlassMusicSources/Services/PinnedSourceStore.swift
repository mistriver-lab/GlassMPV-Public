import Foundation

// MARK: - Spotube-Style Pinned Audio Source Memory & Audio Source Priority

/// Remembers a user's manually chosen audio source for a given track so future plays hit the exact
/// verified original version immediately instead of re-guessing.
struct PinnedAudioSource: Codable, Equatable, Sendable {
    var sourceRaw: String
    var bvid: String?
    var neteaseSongID: Int?
    var videoID: String?
    var title: String
    var artist: String
    var pinnedAt: Date
}

enum PinnedSourceStore {
    private static let storageKey = "GlassMusic.pinnedAudioSources.v1"

    static func trackKey(for track: Track) -> String {
        let title = ArtistNormalizer.toSimplifiedChinese(ArtistNormalizer.cleanTitleForSearch(track.title)).lowercased()
        let artist = ArtistNormalizer.toSimplifiedChinese(ArtistNormalizer.primaryArtist(from: track.artist)).lowercased()
        return "\(title)||\(artist)"
    }

    static func allPinned() -> [String: PinnedAudioSource] {
        guard let data = UserDefaults.standard.data(forKey: storageKey),
              let decoded = try? JSONDecoder().decode([String: PinnedAudioSource].self, from: data)
        else { return [:] }
        return decoded
    }

    static func pinned(for track: Track) -> PinnedAudioSource? {
        allPinned()[trackKey(for: track)]
    }

    static func pin(candidate: AudioService.AudioCandidate, for track: Track) {
        var map = allPinned()
        map[trackKey(for: track)] = PinnedAudioSource(
            sourceRaw: candidate.source.rawValue,
            bvid: candidate.bvid,
            neteaseSongID: candidate.neteaseSongID,
            videoID: candidate.videoID,
            title: candidate.title,
            artist: candidate.artist,
            pinnedAt: Date()
        )
        if let data = try? JSONEncoder().encode(map) {
            UserDefaults.standard.set(data, forKey: storageKey)
        }
    }

    static func unpin(for track: Track) {
        var map = allPinned()
        map.removeValue(forKey: trackKey(for: track))
        if let data = try? JSONEncoder().encode(map) {
            UserDefaults.standard.set(data, forKey: storageKey)
        }
    }

    static func clearAll() {
        UserDefaults.standard.removeObject(forKey: storageKey)
    }
}

/// Configurable audio source resolution priority (Spotube-style decoupled Audio Source order).
enum AudioSourcePriorityStore {
    private static let storageKey = "GlassMusic.audioSourcePriority.v3"
    private static let disabledKey = "GlassMusic.audioSourceDisabled.v2"
    private static let ytVideoFallbackKey = "GlassMusic.youtubeAllowVideoFallback.v1"

    /// Whether YouTube resolution may fall back from Phase 1 ([YTM-Songs] official Art Tracks)
    /// to Phase 2 ([YT-Video] regular YouTube videos/MVs). Defaults to `true` (fallback enabled).
    static var allowYouTubeVideoFallback: Bool {
        get {
            if UserDefaults.standard.object(forKey: ytVideoFallbackKey) == nil {
                return true
            }
            return UserDefaults.standard.bool(forKey: ytVideoFallbackKey)
        }
        set {
            UserDefaults.standard.set(newValue, forKey: ytVideoFallbackKey)
        }
    }

    /// Streamlined 3-core audio engines: YouTube Music (global official tracks), Bilibili (Chinese originals), NetEase (official full tracks).
    static let defaultOrder: [AudioService.ResolvedSource] = [
        .youtube,
        .bilibili,
        .netease,
    ]

    /// All configurable sources in user-defined order (for Settings UI).
    /// Keeps custom resolver and meting fallback accessible when configured or explicitly saved.
    static func allOrdered() -> [AudioService.ResolvedSource] {
        let available: [AudioService.ResolvedSource] = {
            var base = defaultOrder
            if CustomResolverConfig.isConfigured && !base.contains(.custom) {
                base.insert(.custom, at: 0)
            }
            return base
        }()
        guard let raw = UserDefaults.standard.stringArray(forKey: storageKey) else {
            return available
        }
        var mapped = raw.compactMap { AudioService.ResolvedSource(rawValue: $0) }
            .filter { available.contains($0) || $0 == .meting || $0 == .audioExtension }
        for item in available where !mapped.contains(item) {
            mapped.append(item)
        }
        return mapped
    }

    static func disabledSources() -> Set<AudioService.ResolvedSource> {
        let raw = UserDefaults.standard.stringArray(forKey: disabledKey) ?? []
        return Set(raw.compactMap { AudioService.ResolvedSource(rawValue: $0) })
    }

    static func isEnabled(_ source: AudioService.ResolvedSource) -> Bool {
        !disabledSources().contains(source)
    }

    static func setEnabled(_ enabled: Bool, for source: AudioService.ResolvedSource) {
        var set = disabledSources()
        if enabled {
            set.remove(source)
        } else {
            // Keep at least one built-in source enabled.
            let enabledCount = allOrdered().filter { !set.contains($0) }.count
            guard enabledCount > 1 else { return }
            set.insert(source)
        }
        UserDefaults.standard.set(Array(set).map(\.rawValue), forKey: disabledKey)
    }

    /// Active (enabled) sources in priority order used by AudioService.resolve.
    static func currentOrder() -> [AudioService.ResolvedSource] {
        let disabled = disabledSources()
        let active = allOrdered().filter { !disabled.contains($0) }
        return active.isEmpty ? defaultOrder : active
    }

    static func saveOrder(_ order: [AudioService.ResolvedSource]) {
        UserDefaults.standard.set(order.map(\.rawValue), forKey: storageKey)
    }
}
