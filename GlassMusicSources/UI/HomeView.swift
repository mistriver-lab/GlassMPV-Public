import SwiftUI

// MARK: - Shared track row

struct TrackRow: View {
    let track: Track

    var body: some View {
        HStack(spacing: 12) {
            ArtworkView(url: track.artworkURL, size: 48)
            VStack(alignment: .leading, spacing: 2) {
                Text(track.displayTitle)
                    .lineLimit(1)
                Text(track.displayArtist)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer()
            if let duration = track.duration, duration > 0 {
                Text(duration.mmss)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
        }
    }
}

struct ArtworkView: View {
    let url: URL?
    let size: CGFloat
    var cornerRadius: CGFloat?

    init(url: URL?, size: CGFloat, cornerRadius: CGFloat? = nil) {
        self.url = url
        self.size = size
        self.cornerRadius = cornerRadius
    }

    var body: some View {
        CachedArtworkImage(url: url)
            .frame(width: size, height: size)
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius ?? size * 0.18, style: .continuous))
    }
}

extension TimeInterval {
    var mmss: String {
        guard isFinite, self >= 0 else { return "–:––" }
        let total = Int(self)
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

// MARK: - Home

struct HomeView: View {
    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var spotify: SpotifyService
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var plugins: PluginManager
    @EnvironmentObject private var homeLayout: HomeLayoutStore
    @Environment(\.openURL) private var openURL

    enum DiscoveryChannel: String, CaseIterable, Identifiable {
        case apple = "综合精选"
        case spotify = "Spotify"
        case netease = "网易云"
        case qqMusic = "QQ音乐"
        case youtube = "YouTube"
        var id: String { rawValue }
    }

    @State private var madeForYou: [SpotifyPlaylist] = []
    @State private var liked: [Track] = []
    @State private var recommendedTracks: [Track] = []
    @State private var topCharts: [Track] = []
    @State private var selectedChannel: DiscoveryChannel = .spotify
    @State private var channelTracks: [DiscoveryChannel: [Track]] = [:]
    @State private var isLoadingChannel = false
    @State private var isLoading = false
    @State private var expandedPlaylist: SpotifyPlaylist?
    @State private var expandedTracks: [Track] = []
    @State private var isLoadingPlaylist = false
    @State private var openedLocalPlaylist: LocalPlaylist?
    @State private var addSheetTrack: Track?
    @State private var showCustomizeSheet = false

    private var visibleChannels: [DiscoveryChannel] {
        let enabled = DiscoveryChannel.allCases.filter { homeLayout.isChannelEnabled($0.rawValue) }
        return enabled.isEmpty ? DiscoveryChannel.allCases : enabled
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 26) {
                    if homeLayout.visibleSections.isEmpty {
                        VStack(spacing: 14) {
                            Image(systemName: "slider.horizontal.3")
                                .font(.system(size: 38))
                                .foregroundStyle(.secondary)
                            Text("当前隐藏了所有首页模块")
                                .font(.headline)
                            Button("自定义首页展示") {
                                showCustomizeSheet = true
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(Color.appleMusicPink)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 60)
                    } else {
                        ForEach(homeLayout.visibleSections) { section in
                            sectionView(for: section)
                        }
                    }
                }
                .padding(.top, 6)
                .padding(.bottom, 32)
            }
            .navigationTitle("首页")
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button {
                        showCustomizeSheet = true
                    } label: {
                        Image(systemName: "slider.horizontal.3")
                            .font(.body.weight(.semibold))
                            .foregroundStyle(Color.appleMusicPink)
                    }
                    .accessibilityLabel("自定义首页")

                    NavigationLink {
                        PluginsCenterView()
                    } label: {
                        Image(systemName: "person.crop.circle.fill")
                            .font(.title2)
                            .foregroundStyle(Color.appleMusicPink)
                    }
                }
            }
            .task {
                syncSelectedChannelWithSource()
                await load()
            }
            .onChange(of: homeLayout.recommendationSource) { _, _ in
                syncSelectedChannelWithSource()
                Task { await load() }
            }
            .onChange(of: homeLayout.enabledChartChannels) { _, _ in
                if !visibleChannels.contains(selectedChannel), let first = visibleChannels.first {
                    selectedChannel = first
                    Task { await loadChannelIfNeeded(first) }
                }
            }
            .refreshable { await load() }
            .sheet(isPresented: $showCustomizeSheet) {
                HomeCustomizationSheet()
            }
            .sheet(item: $expandedPlaylist) { playlist in
                PlaylistSheet(playlist: playlist, tracks: expandedTracks, isLoading: isLoadingPlaylist)
            }
            .sheet(item: $openedLocalPlaylist) { playlist in
                LocalPlaylistSheet(playlist: playlist)
            }
            .sheet(item: $addSheetTrack) { track in
                AddToPlaylistSheet(track: track)
            }
        }
    }

    @ViewBuilder
    private func sectionView(for section: HomeSectionID) -> some View {
        switch section {
        case .quickGrid:
            spotifyQuickGridSection
        case .topPicks:
            topPicksHeroSection
        case .multiPlatformCharts:
            topChartsSection
        case .dailyMix:
            madeForYouSection
        case .similarArtists:
            similarArtistsSection
        case .guessYouLike:
            guessYouLikeSection
        case .recent:
            recentSection
        case .liked:
            likedSection
        case .demo:
            demoSection
        }
    }

    private func syncSelectedChannelWithSource() {
        let preferred: DiscoveryChannel
        switch homeLayout.recommendationSource {
        case .spotify: preferred = .spotify
        case .apple: preferred = .apple
        case .netease: preferred = .netease
        case .qqMusic: preferred = .qqMusic
        case .youtube: preferred = .youtube
        }
        if visibleChannels.contains(preferred) {
            selectedChannel = preferred
        } else if let first = visibleChannels.first {
            selectedChannel = first
        }
    }

    private var greeting: String {
        let hour = Calendar.current.component(.hour, from: Date())
        if hour < 12 {
            return "早上好"
        } else if hour < 18 {
            return "下午好"
        } else {
            return "晚上好"
        }
    }

    // MARK: - Spotify-style 2x3 Quick Access Grid

    private var quickGridTracks: [Track] {
        var seen = Set<String>()
        var result: [Track] = []
        for t in library.recentTracks + library.likedTracks + topCharts + recommendedTracks {
            if seen.insert(t.id).inserted {
                result.append(t)
                if result.count >= 6 { break }
            }
        }
        return result
    }

    @ViewBuilder
    private var spotifyQuickGridSection: some View {
        let items = quickGridTracks
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text(greeting)
                    .font(.title3.bold())
                    .padding(.horizontal)
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                    ForEach(items) { track in
                        Button {
                            Task { await player.play(track: track, in: items) }
                        } label: {
                            HStack(spacing: 10) {
                                ArtworkView(url: track.artworkURL, size: 52, cornerRadius: 8)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(track.displayTitle)
                                        .font(.caption.bold())
                                        .foregroundStyle(Color.primary)
                                        .lineLimit(1)
                                    Text(track.displayArtist)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                                Spacer(minLength: 4)
                            }
                            .padding(.trailing, 8)
                            .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .contextMenu { TrackMenuButtons(track: track) { addSheetTrack = track } }
                    }
                }
                .padding(.horizontal)
            }
        }
    }

    // MARK: - Apple Music "为你精选" Editorial Top Picks Hero Cards

    private var uniqueHeroTracks: [Track] {
        var seen = Set<String>()
        var result: [Track] = []
        for t in topCharts + recommendedTracks + library.recentTracks {
            if seen.insert(t.id).inserted {
                result.append(t)
                if result.count >= 8 { break }
            }
        }
        return result
    }

    @ViewBuilder
    private var topPicksHeroSection: some View {
        let heroTracks = uniqueHeroTracks
        if !heroTracks.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                Text("为你精选")
                    .font(.title2.bold())
                    .padding(.horizontal)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 14) {
                        ForEach(Array(heroTracks.enumerated()), id: \.element.id) { idx, track in
                            VStack(alignment: .leading, spacing: 6) {
                                Text(idx == 0 ? "今日热播精选" : (idx == 1 ? "为你打造" : "热门单曲"))
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                Button {
                                    Task { await player.play(track: track, in: heroTracks) }
                                } label: {
                                    ZStack(alignment: .bottomLeading) {
                                        CachedArtworkImage(url: track.artworkURL)
                                            .frame(width: 240, height: 300)
                                            .clipped()

                                        VStack(alignment: .leading, spacing: 3) {
                                            Text(track.displayTitle)
                                                .font(.headline.bold())
                                                .foregroundStyle(Color.white)
                                                .lineLimit(1)
                                            Text(track.displayArtist)
                                                .font(.subheadline)
                                                .foregroundStyle(Color.white.opacity(0.8))
                                                .lineLimit(1)
                                        }
                                        .padding(14)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .background(.ultraThinMaterial)
                                    }
                                    .frame(width: 240, height: 300)
                                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                                            .strokeBorder(Color.white.opacity(0.14), lineWidth: 0.6)
                                    )
                                    .shadow(color: Color.black.opacity(0.4), radius: 14, x: 0, y: 8)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    .padding(.horizontal)
                }
            }
        }
    }

    private var dailyMixPlaylists: [LocalPlaylist] {
        guard !recommendedTracks.isEmpty else { return DemoLibrary.featuredPlaylists }
        let firstHalf = Array(recommendedTracks.prefix(12))
        let secondHalf = Array(recommendedTracks.dropFirst(12).prefix(12))
        var mixes = [LocalPlaylist(id: "mix:daily1", name: "每日混音 1 · 个性推荐", tracks: firstHalf)]
        if !secondHalf.isEmpty {
            mixes.append(LocalPlaylist(id: "mix:daily2", name: "每日混音 2 · 相似曲风", tracks: secondHalf))
        }
        if !topCharts.isEmpty {
            mixes.append(LocalPlaylist(id: "mix:charts", name: "今日热歌速递", tracks: Array(topCharts.prefix(15))))
        }
        return mixes
    }

    private var similarArtistGroups: [(artist: String, artwork: URL?, tracks: [Track])] {
        var order: [String] = []
        var map: [String: [Track]] = [:]
        for track in recommendedTracks where !track.artist.isEmpty && track.artist != "SoundHelix" {
            if map[track.artist] == nil { order.append(track.artist) }
            map[track.artist, default: []].append(track)
        }
        return order.prefix(8).compactMap { artist in
            guard let list = map[artist], !list.isEmpty else { return nil }
            return (artist, list.first?.artworkURL, list)
        }
    }

    private var madeForYouSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("每日混音 · 为你推荐")
                    .font(.title3.bold())
                Spacer()
                if isLoading { ProgressView().controlSize(.small) }
            }
            .padding(.horizontal)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 14) {
                    ForEach(madeForYou, id: \.id) { playlist in
                        Button { Task { await openPlaylist(playlist) } } label: {
                            VStack(alignment: .leading, spacing: 8) {
                                ArtworkView(url: playlist.artworkURL, size: 156, cornerRadius: 14)
                                Text(playlist.name).font(.subheadline.bold()).lineLimit(1).frame(width: 156, alignment: .leading)
                                Text("Spotify 专属推荐").font(.caption).foregroundStyle(Color.appleMusicPink)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                    ForEach(dailyMixPlaylists) { mix in
                        Button { openedLocalPlaylist = mix } label: {
                            VStack(alignment: .leading, spacing: 8) {
                                ArtworkView(url: mix.tracks.first?.artworkURL, size: 156, cornerRadius: 14)
                                Text(mix.name).font(.subheadline.bold()).lineLimit(1).frame(width: 156, alignment: .leading)
                                Text("\(mix.tracks.count) 首精选").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal)
            }
        }
    }

    private var similarArtistsSection: some View {
        Group {
            if !similarArtistGroups.isEmpty {
                VStack(alignment: .leading, spacing: 12) {
                    Text("相似艺人")
                        .font(.title3.bold())
                        .padding(.horizontal)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 16) {
                            ForEach(similarArtistGroups, id: \.artist) { group in
                                Button {
                                    openedLocalPlaylist = LocalPlaylist(name: group.artist, tracks: group.tracks)
                                } label: {
                                    VStack(spacing: 8) {
                                        ArtworkView(url: group.artwork, size: 88, cornerRadius: 44)
                                        Text(group.artist).font(.caption.bold()).lineLimit(1).frame(width: 88)
                                    }
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.horizontal)
                    }
                }
            }
        }
    }

    private var guessYouLikeSection: some View {
        Group {
            if !recommendedTracks.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("猜你喜欢")
                                .font(.title3.bold())
                            Text("推荐源：\(homeLayout.recommendationSource.shortLabel) · 均衡打散")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("播放全部") {
                            if let first = recommendedTracks.first {
                                Task { await player.play(track: first, in: recommendedTracks) }
                            }
                        }
                        .font(.subheadline)
                        .foregroundStyle(Color.appleMusicPink)
                    }
                    .padding(.horizontal)
                    ForEach(recommendedTracks.prefix(6)) { track in
                        Button {
                            Task { await player.play(track: track, in: recommendedTracks) }
                        } label: {
                            TrackRow(track: track)
                        }
                        .buttonStyle(.plain)
                        .contextMenu { TrackMenuButtons(track: track) { addSheetTrack = track } }
                        .padding(.horizontal)
                    }
                }
            }
        }
    }

    private var activeChannelTracks: [Track] {
        switch selectedChannel {
        case .apple: return topCharts
        case .spotify:
            let merged = liked + recommendedTracks
            return merged.isEmpty ? topCharts : merged
        default:
            return channelTracks[selectedChannel] ?? []
        }
    }

    private var topChartsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("多平台热门发现")
                    .font(.title3.bold())
                Spacer()
                if !activeChannelTracks.isEmpty {
                    Button("播放全部") {
                        if let first = activeChannelTracks.first {
                            Task { await player.play(track: first, in: activeChannelTracks) }
                        }
                    }
                    .font(.subheadline)
                    .foregroundStyle(Color.appleMusicPink)
                }
            }
            .padding(.horizontal)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(visibleChannels) { channel in
                        let selected = selectedChannel == channel
                        Button {
                            withAnimation(.spring(response: 0.28, dampingFraction: 0.84)) {
                                selectedChannel = channel
                            }
                            Task { await loadChannelIfNeeded(channel) }
                        } label: {
                            Text(channel.rawValue)
                                .font(.caption.weight(.semibold))
                                .padding(.horizontal, 13)
                                .padding(.vertical, 7)
                                .background(
                                    selected ? Color.appleMusicPink : Color.white.opacity(0.10),
                                    in: Capsule()
                                )
                                .foregroundStyle(Color.white)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal)
            }

            if isLoadingChannel && activeChannelTracks.isEmpty {
                HStack(spacing: 10) {
                    ProgressView()
                    Text("正在拉取 \(selectedChannel.rawValue) 热门榜单…")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal)
                .padding(.vertical, 16)
            } else if activeChannelTracks.isEmpty {
                Text("暂未拉取到 \(selectedChannel.rawValue) 榜单（请检查网络或代理设置后下拉刷新）。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal)
                    .padding(.vertical, 10)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 14) {
                        ForEach(Array(activeChannelTracks.prefix(14).enumerated()), id: \.element.id) { idx, track in
                            Button {
                                Task { await player.play(track: track, in: activeChannelTracks) }
                            } label: {
                                VStack(alignment: .leading, spacing: 6) {
                                    ZStack(alignment: .topLeading) {
                                        ArtworkView(url: track.artworkURL, size: 136, cornerRadius: 12)
                                        Text("#\(idx + 1)")
                                            .font(.caption2.bold())
                                            .padding(.horizontal, 7).padding(.vertical, 3)
                                            .background(.ultraThinMaterial, in: Capsule())
                                            .foregroundStyle(Color.white)
                                            .padding(6)
                                    }
                                    Text(track.displayTitle).font(.subheadline.bold()).lineLimit(1).frame(width: 136, alignment: .leading)
                                    Text(track.displayArtist).font(.caption).foregroundStyle(.secondary).lineLimit(1).frame(width: 136, alignment: .leading)
                                }
                            }
                            .buttonStyle(.plain)
                            .contextMenu { TrackMenuButtons(track: track) { addSheetTrack = track } }
                        }
                    }
                    .padding(.horizontal)
                }
            }
        }
    }

    private func loadChannelIfNeeded(_ channel: DiscoveryChannel) async {
        guard channel != .apple, channel != .spotify else { return }
        if let cached = channelTracks[channel], !cached.isEmpty { return }
        isLoadingChannel = true
        defer { isLoadingChannel = false }
        let fetched: [Track]
        switch channel {
        case .netease:
            fetched = await NetEaseSyncPlugin.fetchHotChartTracks(limit: 20)
        case .qqMusic:
            fetched = await QQMusicSyncPlugin.fetchHotChartTracks(limit: 20)
        case .youtube:
            fetched = await YouTubeSyncPlugin.fetchTrendingMusicTracks(limit: 14)
        default:
            fetched = []
        }
        if !fetched.isEmpty {
            channelTracks[channel] = fetched
        }
    }

    private var recentSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("最近播放")
                    .font(.headline)
                Spacer()
                if !library.recentTracks.isEmpty {
                    Button("清空") { library.clearRecent() }
                        .font(.subheadline)
                        .foregroundStyle(Color.appleMusicPink)
                }
            }
            .padding(.horizontal)
            if library.recentTracks.isEmpty {
                Text("播过的歌会出现在这里。")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 12) {
                        ForEach(library.recentTracks.prefix(10)) { track in
                            Button {
                                Task { await player.play(track: track, in: library.recentTracks) }
                            } label: {
                                VStack(alignment: .leading, spacing: 8) {
                                    ArtworkView(url: track.artworkURL, size: 140)
                                    Text(track.displayTitle)
                                        .font(.subheadline.bold())
                                        .lineLimit(1)
                                        .frame(width: 140, alignment: .leading)
                                    Text(track.displayArtist)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                        .frame(width: 140, alignment: .leading)
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal)
                }
            }
        }
    }

    private var hotPlaylistsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("热门歌单")
                .font(.headline)
                .padding(.horizontal)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 12) {
                    ForEach(DemoLibrary.featuredPlaylists) { playlist in
                        Button {
                            openedLocalPlaylist = playlist
                        } label: {
                            VStack(alignment: .leading, spacing: 8) {
                                ZStack {
                                    LinearGradient(
                                        colors: [.blue, .purple],
                                        startPoint: .topLeading,
                                        endPoint: .bottomTrailing
                                    )
                                    Image(systemName: "music.note")
                                        .font(.largeTitle)
                                        .foregroundStyle(Color.white)
                                }
                                .frame(width: 140, height: 140)
                                .clipShape(RoundedRectangle(cornerRadius: 12))
                                Text(playlist.name)
                                    .font(.subheadline.bold())
                                    .lineLimit(1)
                                    .frame(width: 140, alignment: .leading)
                                Text("\(playlist.tracks.count) 首歌曲")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal)
            }
        }
    }

    private var likedSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("喜欢的歌曲")
                .font(.headline)
                .padding(.horizontal)
            if spotify.isLoggedIn {
                if liked.isEmpty {
                    Text("还没有喜欢的歌曲，或加载失败。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal)
                } else {
                    ForEach(liked.prefix(10)) { track in
                        Button {
                            Task { await player.play(track: track, in: liked) }
                        } label: {
                            TrackRow(track: track)
                        }
                        .buttonStyle(.plain)
                        .padding(.horizontal)
                    }
                }
            } else if library.likedTracks.isEmpty {
                Text("在播放器点爱心，或长按一首歌选「喜欢」，喜欢的歌会出现在这里，也会同步进「我的音乐」。")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal)
            } else {
                ForEach(library.likedTracks.prefix(10)) { track in
                    Button {
                        Task { await player.play(track: track, in: library.likedTracks) }
                    } label: {
                        TrackRow(track: track)
                    }
                    .buttonStyle(.plain)
                    .padding(.horizontal)
                }
            }
        }
    }

    private var demoSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("演示歌曲（无需登录）")
                .font(.headline)
                .padding(.horizontal)
            ForEach(DemoLibrary.tracks) { track in
                Button {
                    Task { await player.play(track: track, in: DemoLibrary.tracks) }
                } label: {
                    TrackRow(track: track)
                }
                .buttonStyle(.plain)
                .padding(.horizontal)
            }
        }
    }

    private func load() async {
        guard !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        var spotifyRecTracks: [Track] = []
        if spotify.isLoggedIn {
            async let mfy = spotify.fetchMadeForYou()
            async let lk = spotify.fetchLikedTracks()
            madeForYou = await mfy
            liked = await lk
            if let first = madeForYou.first {
                spotifyRecTracks = await spotify.fetchPlaylistTracks(first.id)
            }
        }
        let region = plugins.appleMusicCountry
        async let chartsTask = PublicMetadataService.fetchTopCharts(country: region, limit: 20)
        async let baseRecTask = PublicMetadataService.buildRecommendations(
            recent: library.recentTracks,
            liked: spotify.isLoggedIn ? liked : library.likedTracks,
            spotifyRecommendations: spotifyRecTracks
        )

        let sourceTracks: [Track]
        switch homeLayout.recommendationSource {
        case .netease:
            let fetched = await NetEaseSyncPlugin.fetchHotChartTracks(limit: 20)
            if !fetched.isEmpty { channelTracks[.netease] = fetched }
            sourceTracks = fetched
        case .qqMusic:
            let fetched = await QQMusicSyncPlugin.fetchHotChartTracks(limit: 20)
            if !fetched.isEmpty { channelTracks[.qqMusic] = fetched }
            sourceTracks = fetched
        case .youtube:
            let fetched = await YouTubeSyncPlugin.fetchTrendingMusicTracks(limit: 14)
            if !fetched.isEmpty { channelTracks[.youtube] = fetched }
            sourceTracks = fetched
        case .spotify, .apple:
            sourceTracks = []
        }

        topCharts = await chartsTask
        let baseRec = await baseRecTask
        var merged: [Track] = []
        var seen = Set<String>()
        let priorityFeed: [Track] = homeLayout.recommendationSource == .spotify
            ? (spotifyRecTracks + baseRec + topCharts)
            : (sourceTracks + baseRec + topCharts)
        for item in priorityFeed {
            let key = "\(item.title.lowercased())|\(item.artist.lowercased())"
            if seen.insert(key).inserted {
                merged.append(item)
            }
        }
        recommendedTracks = ShuffleEngine.spreadTracks(Array(merged.prefix(28)))
        if selectedChannel != .apple && selectedChannel != .spotify {
            await loadChannelIfNeeded(selectedChannel)
        }
    }

    private func openPlaylist(_ playlist: SpotifyPlaylist) async {
        expandedPlaylist = playlist
        isLoadingPlaylist = true
        expandedTracks = await spotify.fetchPlaylistTracks(playlist.id)
        isLoadingPlaylist = false
    }
}

private struct PlaylistSheet: View {
    let playlist: SpotifyPlaylist
    let tracks: [Track]
    let isLoading: Bool
    @EnvironmentObject private var player: AudioPlayerManager
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Group {
                if isLoading {
                    ProgressView("正在加载歌曲…")
                } else if tracks.isEmpty {
                    Text("这个播放列表里没有歌曲，或加载失败。")
                        .foregroundStyle(.secondary)
                } else {
                    List(tracks) { track in
                        Button {
                            Task {
                                await player.play(track: track, in: tracks)
                                dismiss()
                            }
                        } label: {
                            TrackRow(track: track)
                        }
                    }
                    .listStyle(.plain)
                }
            }
            .navigationTitle(playlist.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
        }
    }
}

extension SpotifyPlaylist: Identifiable {}

// MARK: - Home Customization Sheet (Section Visibility, Order, Recommendation Source & Shuffle)

private struct HomeCustomizationSheet: View {
    @EnvironmentObject private var homeLayout: HomeLayoutStore
    @EnvironmentObject private var player: AudioPlayerManager
    @Environment(\.dismiss) private var dismiss
    @State private var editMode: EditMode = .active

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(HomeRecommendationSource.allCases) { source in
                        Button {
                            homeLayout.recommendationSource = source
                        } label: {
                            HStack(spacing: 12) {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(source.title)
                                        .font(.subheadline.bold())
                                        .foregroundStyle(Color.primary)
                                    Text(source.subtitle)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                if homeLayout.recommendationSource == source {
                                    Image(systemName: "checkmark.circle.fill")
                                        .foregroundStyle(Color.appleMusicPink)
                                }
                            }
                        }
                    }
                } header: {
                    Text("首页推荐主源与风格")
                } footer: {
                    Text("决定「为你精选」「每日混音」「猜你喜欢」优先拉取哪一平台的推荐与混音策略。")
                }

                Section("歌单随机播放算法") {
                    Picker("随机算法", selection: $player.shuffleAlgorithm) {
                        ForEach(ShuffleAlgorithm.allCases) { algo in
                            Text(algo.title).tag(algo)
                        }
                    }
                    Text(player.shuffleAlgorithm.subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Section {
                    ForEach(homeLayout.sectionOrder) { section in
                        HStack(spacing: 12) {
                            Image(systemName: section.iconName)
                                .font(.body)
                                .foregroundStyle(homeLayout.isVisible(section) ? Color.appleMusicPink : .secondary)
                                .frame(width: 24)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(section.title)
                                    .font(.subheadline.weight(.semibold))
                                Text(section.subtitle)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer()
                            Toggle("", isOn: Binding(
                                get: { homeLayout.isVisible(section) },
                                set: { homeLayout.setVisible($0, for: section) }
                            ))
                            .labelsHidden()
                            .tint(Color.appleMusicPink)
                        }
                    }
                    .onMove { offsets, destination in
                        homeLayout.moveSections(from: offsets, to: destination)
                    }
                } header: {
                    Text("首页展示模块（开关 & 右侧拖动排序）")
                }

                Section("「多平台热门发现」可见平台") {
                    ForEach(HomeLayoutStore.allChannelRawValues, id: \.self) { channel in
                        let enabled = homeLayout.isChannelEnabled(channel)
                        Toggle(channel, isOn: Binding(
                            get: { enabled },
                            set: { _ in homeLayout.toggleChannel(channel) }
                        ))
                        .tint(Color.appleMusicPink)
                    }
                }

                Section {
                    Button("恢复默认首页布局", role: .destructive) {
                        homeLayout.resetToDefault()
                    }
                }
            }
            .environment(\.editMode, $editMode)
            .navigationTitle("自定义首页")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                        .foregroundStyle(Color.appleMusicPink)
                }
            }
        }
    }
}
