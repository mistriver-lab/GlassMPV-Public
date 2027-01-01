import AppIntents
import Foundation

// MARK: - Siri & Shortcuts AppIntents Integration (All-Certificate Compatible, Zero Siri Entitlement Required)
//
// Uses Apple's native AppIntents + AppShortcutsProvider framework so both App Store builds and
// personal/sideloaded certificates immediately work with:
//   - "Hey Siri, 用 GlassMusic 播放下一首 / 暂停 / 播放我喜欢的音乐 / 收藏这首歌 / 点歌"
//   - iOS Shortcuts app, Action Button, Lock Screen widgets, and Spotlight actions.

@MainActor
final class GlassMusicIntentBridge {
    static let shared = GlassMusicIntentBridge()

    private(set) weak var player: AudioPlayerManager?
    private(set) weak var library: LibraryStore?

    private init() {}

    func register(player: AudioPlayerManager, library: LibraryStore) {
        self.player = player
        self.library = library
    }

    func requirePlayer() -> AudioPlayerManager? {
        player
    }

    func requireLibrary() -> LibraryStore? {
        library
    }
}

enum GlassMusicIntentError: Error, CustomLocalizedStringResourceConvertible {
    case appNotReady
    case emptyQueue
    case emptyLikedSongs
    case noSearchMatches(String)

    var localizedStringResource: LocalizedStringResource {
        switch self {
        case .appNotReady:
            return "请先打开 GlassMusic 后再重试。"
        case .emptyQueue:
            return "当前没有正在播放的歌曲。"
        case .emptyLikedSongs:
            return "「我喜欢的音乐」列表为空，请先收藏歌曲或同步账号。"
        case .noSearchMatches(let query):
            return "未在曲库中找到与“\(query)”匹配的歌曲。"
        }
    }
}

struct PlayPauseGlassMusicIntent: AppIntent {
    static let title: LocalizedStringResource = "播放或暂停 GlassMusic"
    static let description = IntentDescription("切换 GlassMusic 当前歌曲的播放或暂停状态。")
    static let openAppWhenRun: Bool = false

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        guard let player = GlassMusicIntentBridge.shared.requirePlayer() else {
            throw GlassMusicIntentError.appNotReady
        }
        if let current = player.currentTrack {
            let wasPlaying = player.isPlaying
            player.playPause()
            return .result(dialog: wasPlaying ? "已暂停《\(current.displayTitle)》。" : "已继续播放《\(current.displayTitle)》。")
        }
        if let library = GlassMusicIntentBridge.shared.requireLibrary(),
           let first = library.likedTracks.first ?? library.recentTracks.first {
            let list = library.likedTracks.isEmpty ? library.recentTracks : library.likedTracks
            await player.play(track: first, in: list)
            return .result(dialog: "正在为你播放《\(first.displayTitle)》。")
        }
        throw GlassMusicIntentError.emptyQueue
    }
}

struct NextTrackGlassMusicIntent: AppIntent {
    static let title: LocalizedStringResource = "下一首"
    static let description = IntentDescription("在 GlassMusic 中切换到下一首歌曲。")
    static let openAppWhenRun: Bool = false

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        guard let player = GlassMusicIntentBridge.shared.requirePlayer(),
              player.currentTrack != nil else {
            throw GlassMusicIntentError.emptyQueue
        }
        player.next()
        if let nextTitle = player.currentTrack?.displayTitle {
            return .result(dialog: "已切换到下一首《\(nextTitle)》。")
        }
        return .result(dialog: "已切换到下一首。")
    }
}

struct PreviousTrackGlassMusicIntent: AppIntent {
    static let title: LocalizedStringResource = "上一首"
    static let description = IntentDescription("在 GlassMusic 中切换到上一首歌曲。")
    static let openAppWhenRun: Bool = false

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        guard let player = GlassMusicIntentBridge.shared.requirePlayer(),
              player.currentTrack != nil else {
            throw GlassMusicIntentError.emptyQueue
        }
        player.previous()
        if let prevTitle = player.currentTrack?.displayTitle {
            return .result(dialog: "已切换到上一首《\(prevTitle)》。")
        }
        return .result(dialog: "已切换到上一首。")
    }
}

struct PlayLikedSongsIntent: AppIntent {
    static let title: LocalizedStringResource = "播放我喜欢的音乐"
    static let description = IntentDescription("在 GlassMusic 中播放已收藏的红心歌单。")
    static let openAppWhenRun: Bool = true

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        guard let player = GlassMusicIntentBridge.shared.requirePlayer(),
              let library = GlassMusicIntentBridge.shared.requireLibrary() else {
            throw GlassMusicIntentError.appNotReady
        }
        let liked = library.likedTracks
        guard !liked.isEmpty else {
            throw GlassMusicIntentError.emptyLikedSongs
        }
        let startTrack = player.shuffleEnabled ? (liked.randomElement() ?? liked[0]) : liked[0]
        await player.play(track: startTrack, in: liked)
        return .result(dialog: "正在播放我喜欢的音乐：《\(startTrack.displayTitle)》。")
    }
}

struct LikeCurrentTrackIntent: AppIntent {
    static let title: LocalizedStringResource = "收藏当前歌曲"
    static let description = IntentDescription("将 GlassMusic 当前播放的歌曲添加到「我喜欢的音乐」。")
    static let openAppWhenRun: Bool = false

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        guard let player = GlassMusicIntentBridge.shared.requirePlayer(),
              let library = GlassMusicIntentBridge.shared.requireLibrary(),
              let track = player.currentTrack else {
            throw GlassMusicIntentError.emptyQueue
        }
        if library.isLiked(track) {
            return .result(dialog: "《\(track.displayTitle)》已经在我喜欢的音乐中了。")
        }
        library.toggleLike(track)
        return .result(dialog: "已将《\(track.displayTitle)》添加到我喜欢的音乐。")
    }
}

struct SearchAndPlayGlassMusicIntent: AppIntent {
    static let title: LocalizedStringResource = "搜索并播放歌曲"
    static let description = IntentDescription("在 GlassMusic 中按歌名或歌手搜索并立即播放。")
    static let openAppWhenRun: Bool = true

    @Parameter(
        title: "歌曲或歌手",
        requestValueDialog: IntentDialog("想在 GlassMusic 里听哪首歌或哪位歌手？")
    )
    var query: String

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        guard let player = GlassMusicIntentBridge.shared.requirePlayer() else {
            throw GlassMusicIntentError.appNotReady
        }
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw GlassMusicIntentError.noSearchMatches(query)
        }
        let searchResult = await AggregatedSearchService.searchAll(query: trimmed)
        let tracks = searchResult.tracks
        guard let first = tracks.first else {
            throw GlassMusicIntentError.noSearchMatches(trimmed)
        }
        await player.play(track: first, in: tracks)
        return .result(dialog: "正在为你播放 \(first.displayArtist) 的《\(first.displayTitle)》。")
    }
}

struct GlassMusicAppShortcuts: AppShortcutsProvider {
    static var shortcutTileColor: ShortcutTileColor { .pink }

    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: PlayPauseGlassMusicIntent(),
            phrases: [
                "用\(.applicationName)播放音乐",
                "用\(.applicationName)继续播放",
                "暂停\(.applicationName)"
            ],
            shortTitle: "播放/暂停",
            systemImageName: "playpause.fill"
        )
        AppShortcut(
            intent: NextTrackGlassMusicIntent(),
            phrases: [
                "用\(.applicationName)播放下一首",
                "\(.applicationName)下一首"
            ],
            shortTitle: "下一首",
            systemImageName: "forward.fill"
        )
        AppShortcut(
            intent: PreviousTrackGlassMusicIntent(),
            phrases: [
                "用\(.applicationName)播放上一首",
                "\(.applicationName)上一首"
            ],
            shortTitle: "上一首",
            systemImageName: "backward.fill"
        )
        AppShortcut(
            intent: PlayLikedSongsIntent(),
            phrases: [
                "用\(.applicationName)播放我喜欢的音乐",
                "用\(.applicationName)听红心歌单"
            ],
            shortTitle: "播放喜欢的音乐",
            systemImageName: "heart.fill"
        )
        AppShortcut(
            intent: LikeCurrentTrackIntent(),
            phrases: [
                "在\(.applicationName)收藏这首歌",
                "喜欢\(.applicationName)当前歌曲"
            ],
            shortTitle: "收藏当前歌曲",
            systemImageName: "heart.circle.fill"
        )
        AppShortcut(
            intent: SearchAndPlayGlassMusicIntent(),
            phrases: [
                "用\(.applicationName)点歌",
                "用\(.applicationName)搜歌播放"
            ],
            shortTitle: "搜索播放",
            systemImageName: "magnifyingglass"
        )
    }
}
