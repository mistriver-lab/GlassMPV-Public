import Foundation

// MARK: - Shuffle Algorithm Engine (Spotify Balanced / Smart / Fisher-Yates)

enum ShuffleAlgorithm: String, CaseIterable, Identifiable, Codable, Sendable {
    case spotifyBalanced = "spotify_balanced"
    case spotifySmart = "spotify_smart"
    case fisherYates = "fisher_yates"

    static let storageKey = "GlassMusic.shuffleAlgorithm"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .spotifyBalanced: return "Spotify 均衡随机"
        case .spotifySmart: return "Spotify 智能加权"
        case .fisherYates: return "标准随机"
        }
    }

    var shortLabel: String {
        switch self {
        case .spotifyBalanced: return "Spotify 均衡"
        case .spotifySmart: return "Spotify 智能"
        case .fisherYates: return "标准随机"
        }
    }

    var subtitle: String {
        switch self {
        case .spotifyBalanced:
            return "按歌手与专辑均匀分散排布，彻底避免同一歌手连播扎堆"
        case .spotifySmart:
            return "均衡分散 + 偏好红心歌曲，自动冷却刚刚听过的曲目"
        case .fisherYates:
            return "经典无放回等概率洗牌，一轮内绝不重复"
        }
    }

    var iconName: String {
        switch self {
        case .spotifyBalanced: return "sparkles"
        case .spotifySmart: return "wand.and.stars"
        case .fisherYates: return "shuffle"
        }
    }
}

enum ShuffleEngine {
    /// Generates a permutation of indices `0..<tracks.count` with `currentIndex` anchored at position 0.
    static func generateOrder(
        tracks: [Track],
        currentIndex: Int,
        algorithm: ShuffleAlgorithm,
        likedIDs: Set<String> = [],
        recentIDs: [String] = []
    ) -> [Int] {
        var rng = SystemRandomNumberGenerator()
        return generateOrder(
            tracks: tracks,
            currentIndex: currentIndex,
            algorithm: algorithm,
            likedIDs: likedIDs,
            recentIDs: recentIDs,
            using: &rng
        )
    }

    static func generateOrder<G: RandomNumberGenerator>(
        tracks: [Track],
        currentIndex: Int,
        algorithm: ShuffleAlgorithm,
        likedIDs: Set<String> = [],
        recentIDs: [String] = [],
        using rng: inout G
    ) -> [Int] {
        guard !tracks.isEmpty else { return [] }
        let safeCurrent = min(max(currentIndex, 0), tracks.count - 1)
        let remaining = tracks.indices.filter { $0 != safeCurrent }
        guard !remaining.isEmpty else { return [safeCurrent] }

        let orderedRemaining: [Int]
        switch algorithm {
        case .fisherYates:
            orderedRemaining = remaining.shuffled(using: &rng)
        case .spotifyBalanced:
            orderedRemaining = spotifyBalancedOrder(
                indices: remaining,
                tracks: tracks,
                likedIDs: [],
                recentCooldown: [:],
                using: &rng
            )
        case .spotifySmart:
            var cooldown: [String: Double] = [:]
            for (rank, id) in recentIDs.prefix(12).enumerated() {
                // Most recently played track receives the strongest cooldown penalty.
                cooldown[id] = max(0.08, 0.42 - Double(rank) * 0.03)
            }
            orderedRemaining = spotifyBalancedOrder(
                indices: remaining,
                tracks: tracks,
                likedIDs: likedIDs,
                recentCooldown: cooldown,
                using: &rng
            )
        }

        return [safeCurrent] + orderedRemaining
    }

    /// Reorders a flat list of tracks using Spotify's balanced artist-spread algorithm
    /// (useful for home recommendation feeds so the same artist never clusters).
    static func spreadTracks(_ tracks: [Track]) -> [Track] {
        guard tracks.count > 2 else { return tracks }
        var rng = SystemRandomNumberGenerator()
        let order = spotifyBalancedOrder(
            indices: Array(tracks.indices),
            tracks: tracks,
            likedIDs: [],
            recentCooldown: [:],
            using: &rng
        )
        return order.map { tracks[$0] }
    }

    /// Spotify's classic 2014 "How to shuffle songs?" balanced spread algorithm:
    /// 1. Group indices by normalized primary artist (falling back to album / track id).
    /// 2. Shuffle within each artist group.
    /// 3. Place each item at `(slot + groupOffset + jitter) / groupSize` across `[0, 1)`.
    /// 4. Optionally nudge liked tracks slightly earlier and recently played tracks later.
    /// 5. Sort globally by computed position.
    private static func spotifyBalancedOrder<G: RandomNumberGenerator>(
        indices: [Int],
        tracks: [Track],
        likedIDs: Set<String>,
        recentCooldown: [String: Double],
        using rng: inout G
    ) -> [Int] {
        var groups: [String: [Int]] = [:]
        for idx in indices {
            let key = normalizedArtistKey(for: tracks[idx])
            groups[key, default: []].append(idx)
        }

        var positioned: [(index: Int, position: Double)] = []
        positioned.reserveCapacity(indices.count)

        for (_, rawGroup) in groups {
            let shuffledGroup = rawGroup.shuffled(using: &rng)
            let count = Double(shuffledGroup.count)
            // Random phase offset per artist so two artists with the same count don't lockstep.
            let phaseOffset = Double.random(in: 0..<1, using: &rng)

            for (slot, trackIdx) in shuffledGroup.enumerated() {
                let jitter = Double.random(in: -0.18...0.18, using: &rng)
                var pos = (Double(slot) + phaseOffset + jitter) / count
                // Wrap into [0, 1) cleanly before applying preference weights.
                pos = pos.truncatingRemainder(dividingBy: 1.0)
                if pos < 0 { pos += 1.0 }

                let trackID = tracks[trackIdx].id
                if likedIDs.contains(trackID) {
                    pos -= 0.12
                }
                if let penalty = recentCooldown[trackID] {
                    pos += penalty
                }
                positioned.append((trackIdx, pos))
            }
        }

        positioned.sort { $0.position < $1.position }
        return positioned.map(\.index)
    }

    private static func normalizedArtistKey(for track: Track) -> String {
        let raw = track.artist
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        if raw.isEmpty || raw == "未知艺人" {
            return "track:\(track.id)"
        }
        // Take the primary artist before common collaboration separators.
        let separators = [" / ", "/", "、", ",", " feat.", " ft."]
        var primary = raw
        for sep in separators {
            if let range = primary.range(of: sep) {
                primary = String(primary[..<range.lowerBound]).trimmingCharacters(in: .whitespaces)
            }
        }
        return primary.isEmpty ? raw : primary
    }
}
