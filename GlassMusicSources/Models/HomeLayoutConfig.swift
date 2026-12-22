import Foundation
import SwiftUI

// MARK: - Home Screen Customization & Recommendation Source Config

enum HomeSectionID: String, CaseIterable, Identifiable, Codable, Sendable {
    case quickGrid = "quick_grid"
    case topPicks = "top_picks"
    case multiPlatformCharts = "multi_platform_charts"
    case dailyMix = "daily_mix"
    case similarArtists = "similar_artists"
    case guessYouLike = "guess_you_like"
    case recent = "recent"
    case liked = "liked"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .quickGrid: return "快捷访问（2×3 网格）"
        case .topPicks: return "为你精选大卡片"
        case .multiPlatformCharts: return "多平台热门发现"
        case .dailyMix: return "每日混音 · 为你推荐"
        case .similarArtists: return "相似艺人"
        case .guessYouLike: return "猜你喜欢"
        case .recent: return "最近播放"
        case .liked: return "喜欢的歌曲"
        }
    }

    var subtitle: String {
        switch self {
        case .quickGrid: return "Spotify 风格顶部快速续播入口"
        case .topPicks: return "Apple Music 风格沉浸式封面推荐卡"
        case .multiPlatformCharts: return "可自选平台的实时热歌榜单"
        case .dailyMix: return "每日混音与 Spotify 专属推荐歌单"
        case .similarArtists: return "根据听歌口味聚合的艺人圆形入口"
        case .guessYouLike: return "按所选推荐源生成的个性单曲流"
        case .recent: return "最近听过的曲目横向记录"
        case .liked: return "红心收藏歌曲列表"
        }
    }

    var iconName: String {
        switch self {
        case .quickGrid: return "square.grid.2x2.fill"
        case .topPicks: return "star.square.on.square.fill"
        case .multiPlatformCharts: return "chart.line.uptrend.xyaxis"
        case .dailyMix: return "sparkles.rectangle.stack.fill"
        case .similarArtists: return "person.2.circle.fill"
        case .guessYouLike: return "wand.and.stars"
        case .recent: return "clock.arrow.circlepath"
        case .liked: return "heart.fill"
        }
    }

    static let defaultOrder: [HomeSectionID] = [
        .quickGrid,
        .topPicks,
        .multiPlatformCharts,
        .dailyMix,
        .similarArtists,
        .guessYouLike,
        .recent,
        .liked,
    ]

    static let defaultHidden: Set<HomeSectionID> = []
}

enum HomeRecommendationSource: String, CaseIterable, Identifiable, Codable, Sendable {
    case spotify = "spotify"
    case netease = "netease"
    case qqMusic = "qq_music"
    case qishui = "qishui"
    case youtube = "youtube"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .spotify: return "Spotify 推荐风格"
        case .netease: return "网易云热门口味"
        case .qqMusic: return "QQ音乐流行精选"
        case .qishui: return "汽水音乐热歌"
        case .youtube: return "YouTube 潮流音乐"
        }
    }

    var shortLabel: String {
        switch self {
        case .spotify: return "Spotify"
        case .netease: return "网易云"
        case .qqMusic: return "QQ音乐"
        case .qishui: return "汽水音乐"
        case .youtube: return "YouTube"
        }
    }

    var subtitle: String {
        switch self {
        case .spotify: return "优先 Spotify 每日推荐与均衡分散混音算法，不扎堆同歌手"
        case .netease: return "融合网易云热歌榜与华语/日韩偏好推荐"
        case .qqMusic: return "融合 QQ 音乐热歌榜与流行单曲推荐"
        case .qishui: return "融合汽水音乐 / 抖音热歌榜与流行精选"
        case .youtube: return "融合 YouTube 热门音乐潮流单曲"
        }
    }

    var accentColor: Color {
        Color.white
    }

    /// Subtle Coda-style platform identity accent used for switcher indicator dots & badges.
    var brandAccentColor: Color {
        switch self {
        case .spotify: return Color(red: 0.11, green: 0.73, blue: 0.33)   // Spotify Green
        case .netease: return Color(red: 0.90, green: 0.18, blue: 0.22)   // NetEase Red
        case .qqMusic: return Color(red: 0.19, green: 0.76, blue: 0.49)   // QQ Music Emerald
        case .qishui: return Color(red: 0.18, green: 0.84, blue: 0.78)    // Qishui Cyan
        case .youtube: return Color(red: 1.00, green: 0.23, blue: 0.23)   // YouTube Red
        }
    }

    var platformSymbolName: String {
        switch self {
        case .spotify: return "dot.radiowaves.left.and.right"
        case .netease: return "cloud.fill"
        case .qqMusic: return "music.quarternote.3"
        case .qishui: return "bubbles.and.sparkles.fill"
        case .youtube: return "play.rectangle.fill"
        }
    }

    /// Spotube-style platform-native homepage section order & visual identity.
    var nativeSectionOrder: [HomeSectionID] {
        switch self {
        case .spotify:
            return [.quickGrid, .dailyMix, .recent, .similarArtists, .guessYouLike, .liked]
        case .netease:
            return [.topPicks, .multiPlatformCharts, .similarArtists, .guessYouLike, .recent, .liked]
        case .qqMusic:
            return [.multiPlatformCharts, .topPicks, .similarArtists, .guessYouLike, .recent, .liked]
        case .qishui:
            return [.topPicks, .multiPlatformCharts, .guessYouLike, .similarArtists, .recent, .liked]
        case .youtube:
            return [.quickGrid, .multiPlatformCharts, .guessYouLike, .similarArtists, .recent, .liked]
        }
    }
}

enum ArtistProfileSource: String, CaseIterable, Identifiable, Codable, Sendable {
    case appleMusicUS = "apple_us"
    case spotify = "spotify"
    case aggregated = "aggregated"

    var id: String { rawValue }

    var shortLabel: String {
        switch self {
        case .appleMusicUS: return "Apple Music 美区"
        case .spotify: return "Spotify"
        case .aggregated: return "多平台聚合"
        }
    }
}

@MainActor
final class HomeLayoutStore: ObservableObject {
    @Published var sectionOrder: [HomeSectionID] {
        didSet { persist() }
    }
    @Published var hiddenSections: Set<HomeSectionID> {
        didSet { persist() }
    }
    @Published var recommendationSource: HomeRecommendationSource {
        didSet { persist() }
    }
    @Published var enabledChartChannels: [String] {
        didSet { persist() }
    }
    @Published var artistProfileSource: ArtistProfileSource {
        didSet { persist() }
    }

    private let defaults: UserDefaults
    private let storageKey = "GlassMusic.homeLayoutConfig.v1"

    private struct Snapshot: Codable {
        var sectionOrder: [HomeSectionID]
        var hiddenSections: [HomeSectionID]
        var recommendationSource: HomeRecommendationSource
        var enabledChartChannels: [String]
        var artistProfileSource: ArtistProfileSource?
    }

    static let allChannelRawValues: [String] = ["Apple Music", "Spotify", "网易云", "QQ音乐", "汽水音乐", "YouTube"]

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: storageKey),
           let decoded = try? JSONDecoder().decode(Snapshot.self, from: data) {
            // Ensure any newly added section IDs are appended so upgrades never drop sections.
            var normalizedOrder = decoded.sectionOrder.filter { HomeSectionID.allCases.contains($0) }
            for id in HomeSectionID.defaultOrder where !normalizedOrder.contains(id) {
                normalizedOrder.append(id)
            }
            self.sectionOrder = normalizedOrder
            self.hiddenSections = Set(decoded.hiddenSections)
            self.recommendationSource = decoded.recommendationSource
            let migratedChannels = decoded.enabledChartChannels.map { $0 == "综合精选" ? "Apple Music" : $0 }
            let validChannels = migratedChannels.filter { Self.allChannelRawValues.contains($0) }
            self.enabledChartChannels = validChannels.isEmpty ? Self.allChannelRawValues : validChannels
            self.artistProfileSource = decoded.artistProfileSource ?? .appleMusicUS
        } else {
            self.sectionOrder = HomeSectionID.defaultOrder
            self.hiddenSections = HomeSectionID.defaultHidden
            self.recommendationSource = .spotify
            self.enabledChartChannels = Self.allChannelRawValues
            self.artistProfileSource = .appleMusicUS
        }
    }

    var visibleSections: [HomeSectionID] {
        sectionOrder.filter { !hiddenSections.contains($0) }
    }

    func isVisible(_ section: HomeSectionID) -> Bool {
        !hiddenSections.contains(section)
    }

    func setVisible(_ visible: Bool, for section: HomeSectionID) {
        if visible {
            hiddenSections.remove(section)
        } else {
            hiddenSections.insert(section)
        }
    }

    func isChannelEnabled(_ rawValue: String) -> Bool {
        enabledChartChannels.contains(rawValue)
    }

    func toggleChannel(_ rawValue: String) {
        if let idx = enabledChartChannels.firstIndex(of: rawValue) {
            // Keep at least one chart channel enabled so the section is never blank.
            guard enabledChartChannels.count > 1 else { return }
            enabledChartChannels.remove(at: idx)
        } else {
            enabledChartChannels.append(rawValue)
        }
    }

    func moveSections(from source: IndexSet, to destination: Int) {
        sectionOrder.move(fromOffsets: source, toOffset: destination)
    }

    func resetToDefault() {
        sectionOrder = HomeSectionID.defaultOrder
        hiddenSections = HomeSectionID.defaultHidden
        recommendationSource = .spotify
        enabledChartChannels = Self.allChannelRawValues
        artistProfileSource = .appleMusicUS
    }

    private func persist() {
        let snapshot = Snapshot(
            sectionOrder: sectionOrder,
            hiddenSections: Array(hiddenSections),
            recommendationSource: recommendationSource,
            enabledChartChannels: enabledChartChannels,
            artistProfileSource: artistProfileSource
        )
        if let data = try? JSONEncoder().encode(snapshot) {
            defaults.set(data, forKey: storageKey)
        }
    }
}
