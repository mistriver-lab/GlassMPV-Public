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
        case apple = "Apple Music"
        case spotify = "Spotify"
        case netease = "网易云"
        case qqMusic = "QQ音乐"
        case youtube = "YouTube"
        var id: String { rawValue }
    }

    @State private var madeForYou: [SpotifyPlaylist] = []
    @State private var liked: [Track] = []
    @State private var platformTracks: [Track] = []
    @State private var platformSecondaryTracks: [Track] = []
    @State private var isLoading = false
    @State private var networkWarning: String?
    @State private var expandedPlaylist: SpotifyPlaylist?
    @State private var expandedTracks: [Track] = []
    @State private var isLoadingPlaylist = false
    @State private var openedLocalPlaylist: LocalPlaylist?
    @State private var addSheetTrack: Track?
    @State private var showCustomizeSheet = false

    private var activeSource: HomeRecommendationSource {
        homeLayout.recommendationSource
    }

    private var effectiveSections: [HomeSectionID] {
        activeSource.nativeSectionOrder.filter { !homeLayout.hiddenSections.contains($0) }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 26) {
                    platformSwitcherBar

                    if let warning = networkWarning, platformTracks.isEmpty {
                        HStack(spacing: 10) {
                            Image(systemName: "wifi.exclamationmark")
                                .foregroundStyle(Color.appleMusicPink)
                            Text(warning)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button("重试") {
                                Task { await load(forceRefresh: true) }
                            }
                            .font(.caption.bold())
                            .foregroundStyle(Color.appleMusicPink)
                        }
                        .padding(12)
                        .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .padding(.horizontal)
                    }

                    if effectiveSections.isEmpty {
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
                            .tint(activeSource.accentColor)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 60)
                    } else {
                        ForEach(effectiveSections) { section in
                            sectionView(for: section)
                        }
                    }
                }
                .padding(.top, 6)
                .padding(.bottom, 110)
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
                hydrateFromCache(for: activeSource)
                await load(forceRefresh: false)
            }
            .onChange(of: homeLayout.recommendationSource) { _, newSource in
                hydrateFromCache(for: newSource)
                Task { await load(forceRefresh: true) }
            }
            .refreshable { await load(forceRefresh: true) }
            .sheet(isPresented: $showCustomizeSheet) {
                HomeCustomizationSheet()
            }
            .sheet(item: $expandedPlaylist) { playlist in
                PlaylistSheet(playlist: playlist, tracks: expandedTracks, isLoading: isLoadingPlaylist)
            }
            .sheet(item: $openedLocalPlaylist) { playlist in
                NavigationStack {
                    AppleMusicPlaylistDetailView(
                        playlistID: playlist.id,
                        title: playlist.name,
                        subtitle: playlist.platform.rawValue,
                        artworkURL: playlist.effectiveArtworkURL,
                        initialTracks: playlist.tracks
                    )
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("关闭") { openedLocalPlaylist = nil }
                        }
                    }
                }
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
        }
    }

    // MARK: - Unified Single-Platform Switcher (Switches Entire Home Feed Purely)

    private var platformSwitcherBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(HomeRecommendationSource.allCases) { source in
                    let isSelected = homeLayout.recommendationSource == source
                    Button {
                        guard homeLayout.recommendationSource != source else { return }
                        withAnimation(.spring(response: 0.3, dampingFraction: 0.84)) {
                            homeLayout.recommendationSource = source
                        }
                    } label: {
                        Text(source.shortLabel)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(isSelected ? Color.white : Color.primary)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 7)
                            .background(
                                isSelected ? source.accentColor : Color.white.opacity(0.10),
                                in: Capsule()
                            )
                    }
                    .buttonStyle(ScalePressButtonStyle())
                }
            }
            .padding(.horizontal)
        }
    }

    // MARK: - Platform Quick Access 2x3 Grid (Purely follows active platform switcher)

    private var quickGridTracks: [Track] {
        var seen = Set<String>()
        var result: [Track] = []
        let primaryPool = platformTracks.isEmpty ? (library.recentTracks + library.likedTracks) : platformTracks
        for t in primaryPool {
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

    // MARK: - 1:1 Apple Music Editorial "为你精选" Hero Cards (Pure Selected Platform)

    private var uniqueHeroTracks: [Track] {
        var seen = Set<String>()
        var result: [Track] = []
        let pool = platformTracks.isEmpty ? (library.recentTracks + library.likedTracks) : platformTracks
        for t in pool {
            if seen.insert(t.id).inserted {
                result.append(t)
                if result.count >= 8 { break }
            }
        }
        return result
    }

    private func heroKicker(for index: Int) -> String {
        switch index {
        case 0: return "\(activeSource.shortLabel) · 今日精选"
        case 1: return "\(activeSource.shortLabel) · 为你推荐"
        case 2: return "\(activeSource.shortLabel) · 人气热播"
        default: return "\(activeSource.shortLabel) · 编辑精选"
        }
    }

    @ViewBuilder
    private var topPicksHeroSection: some View {
        let heroTracks = uniqueHeroTracks
        if !heroTracks.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("为你精选")
                        .font(.title2.bold())
                    Spacer()
                    if isLoading {
                        ProgressView().controlSize(.small)
                    }
                }
                .padding(.horizontal)

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 16) {
                        ForEach(Array(heroTracks.enumerated()), id: \.element.id) { idx, track in
                            VStack(alignment: .leading, spacing: 8) {
                                Text(heroKicker(for: idx))
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)

                                Button {
                                    Task { await player.play(track: track, in: heroTracks) }
                                } label: {
                                    ZStack(alignment: .bottomLeading) {
                                        CachedArtworkImage(url: track.artworkURL)
                                            .frame(width: 268, height: 332)
                                            .clipped()

                                        LinearGradient(
                                            stops: [
                                                .init(color: .clear, location: 0.42),
                                                .init(color: .black.opacity(0.32), location: 0.68),
                                                .init(color: .black.opacity(0.84), location: 1.0),
                                            ],
                                            startPoint: .top,
                                            endPoint: .bottom
                                        )

                                        HStack(alignment: .bottom, spacing: 10) {
                                            VStack(alignment: .leading, spacing: 4) {
                                                Text(track.displayTitle)
                                                    .font(.title3.bold())
                                                    .foregroundStyle(Color.white)
                                                    .lineLimit(2)
                                                    .multilineTextAlignment(.leading)
                                                Text(track.displayArtist)
                                                    .font(.subheadline.weight(.medium))
                                                    .foregroundStyle(Color.white.opacity(0.82))
                                                    .lineLimit(1)
                                            }
                                            Spacer(minLength: 4)
                                            Image(systemName: "play.fill")
                                                .font(.system(size: 14, weight: .bold))
                                                .foregroundStyle(Color.white)
                                                .frame(width: 34, height: 34)
                                                .background(.ultraThinMaterial, in: Circle())
                                        }
                                        .padding(16)
                                    }
                                    .frame(width: 268, height: 332)
                                    .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                                            .strokeBorder(Color.white.opacity(0.12), lineWidth: 0.8)
                                    )
                                    .shadow(color: Color.black.opacity(0.35), radius: 14, x: 0, y: 8)
                                }
                                .buttonStyle(ScalePressButtonStyle())
                                .contextMenu { TrackMenuButtons(track: track) { addSheetTrack = track } }
                            }
                            .frame(width: 268)
                        }
                    }
                    .padding(.horizontal)
                }
            }
        }
    }

    private var dailyMixPlaylists: [LocalPlaylist] {
        let base = platformTracks
        guard !base.isEmpty else { return [] }
        let label = activeSource.shortLabel
        let firstHalf = Array(base.prefix(12))
        let secondHalf = Array(base.dropFirst(12).prefix(12))
        var mixes = [LocalPlaylist(id: "mix:\(activeSource.rawValue):1", name: "\(label) · 每日混音 1", tracks: firstHalf)]
        if !secondHalf.isEmpty {
            mixes.append(LocalPlaylist(id: "mix:\(activeSource.rawValue):2", name: "\(label) · 每日混音 2", tracks: secondHalf))
        }
        if !platformSecondaryTracks.isEmpty {
            mixes.append(LocalPlaylist(id: "mix:\(activeSource.rawValue):3", name: "\(label) · 新歌速递", tracks: Array(platformSecondaryTracks.prefix(15))))
        }
        return mixes
    }

    private var similarArtistGroups: [(artist: String, artwork: URL?, tracks: [Track])] {
        var order: [String] = []
        var map: [String: [Track]] = [:]
        for track in platformTracks where !track.artist.isEmpty && track.artist != "SoundHelix" {
            let primary = ArtistNormalizer.primaryArtist(from: track.artist)
            guard !primary.isEmpty else { continue }
            if map[primary] == nil { order.append(primary) }
            map[primary, default: []].append(track)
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
                    if activeSource == .spotify {
                        ForEach(madeForYou, id: \.id) { playlist in
                            Button { Task { await openPlaylist(playlist) } } label: {
                                VStack(alignment: .leading, spacing: 8) {
                                    ArtworkView(url: playlist.artworkURL, size: 156, cornerRadius: 14)
                                    Text(playlist.name).font(.subheadline.bold()).lineLimit(1).frame(width: 156, alignment: .leading)
                                    Text("Spotify 专属推荐").font(.caption).foregroundStyle(Color.appleMusicPink)
                                }
                            }
                            .buttonStyle(ScalePressButtonStyle())
                        }
                    }
                    ForEach(dailyMixPlaylists) { mix in
                        NavigationLink {
                            AppleMusicPlaylistDetailView(
                                playlistID: nil,
                                title: mix.name,
                                subtitle: "为你定制",
                                artworkURL: mix.effectiveArtworkURL,
                                initialTracks: mix.tracks
                            )
                        } label: {
                            VStack(alignment: .leading, spacing: 8) {
                                ArtworkView(url: mix.tracks.first?.artworkURL, size: 156, cornerRadius: 14)
                                Text(mix.name).font(.subheadline.bold()).foregroundStyle(.primary).lineLimit(1).frame(width: 156, alignment: .leading)
                                Text("\(mix.tracks.count) 首精选").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        .buttonStyle(ScalePressButtonStyle())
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
                                NavigationLink {
                                    ArtistDetailView(artistName: ArtistNormalizer.primaryArtist(from: group.artist))
                                } label: {
                                    VStack(spacing: 8) {
                                        ArtworkView(url: group.artwork, size: 88, cornerRadius: 44)
                                            .clipShape(Circle())
                                        Text(group.artist)
                                            .font(.caption.bold())
                                            .foregroundStyle(.primary)
                                            .lineLimit(1)
                                            .frame(width: 88)
                                    }
                                }
                                .buttonStyle(ScalePressButtonStyle())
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
            if !platformTracks.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("猜你喜欢")
                                .font(.title3.bold())
                            Text("\(activeSource.shortLabel) 推荐流 · 均衡打散 · 自动优选播放音源")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("播放全部") {
                            if let first = platformTracks.first {
                                Task { await player.play(track: first, in: platformTracks) }
                            }
                        }
                        .font(.subheadline)
                        .foregroundStyle(Color.appleMusicPink)
                    }
                    .padding(.horizontal)
                    ForEach(platformTracks.prefix(6)) { track in
                        Button {
                            Task { await player.play(track: track, in: platformTracks) }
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

    private var topChartsSection: some View {
        let displayTracks = platformSecondaryTracks.isEmpty ? platformTracks : platformSecondaryTracks
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("\(activeSource.shortLabel) 热门榜单")
                    .font(.title3.bold())
                Spacer()
                if !displayTracks.isEmpty {
                    Button("播放全部") {
                        if let first = displayTracks.first {
                            Task { await player.play(track: first, in: displayTracks) }
                        }
                    }
                    .font(.subheadline)
                    .foregroundStyle(Color.appleMusicPink)
                }
            }
            .padding(.horizontal)

            if isLoading && displayTracks.isEmpty {
                HStack(spacing: 10) {
                    ProgressView()
                    Text("正在拉取 \(activeSource.shortLabel) 热门榜单…")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal)
                .padding(.vertical, 16)
            } else if displayTracks.isEmpty {
                Text("暂未拉取到 \(activeSource.shortLabel) 榜单，下拉刷新重试。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal)
                    .padding(.vertical, 10)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 14) {
                        ForEach(Array(displayTracks.prefix(14).enumerated()), id: \.element.id) { idx, track in
                            Button {
                                Task { await player.play(track: track, in: displayTracks) }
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
                Text("在播放器点爱心，或长按一首歌选「喜欢」，喜欢的歌会出现在这里，也会同步进「资料库」。")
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

    private func cacheKey(for source: HomeRecommendationSource) -> String {
        "GlassMusic.homePlatformCache.v1.\(source.rawValue)"
    }

    private func hydrateFromCache(for source: HomeRecommendationSource) {
        if let data = UserDefaults.standard.data(forKey: cacheKey(for: source)),
           let cached = try? JSONDecoder().decode([Track].self, from: data),
           !cached.isEmpty {
            platformTracks = cached
            platformSecondaryTracks = Array(cached.dropFirst(min(6, cached.count)))
        } else {
            platformTracks = []
            platformSecondaryTracks = []
        }
    }

    private func saveCache(_ tracks: [Track], for source: HomeRecommendationSource) {
        guard !tracks.isEmpty else { return }
        if let data = try? JSONEncoder().encode(Array(tracks.prefix(30))) {
            UserDefaults.standard.set(data, forKey: cacheKey(for: source))
        }
    }

    private func load(forceRefresh: Bool) async {
        let targetSource = activeSource
        if isLoading && !forceRefresh { return }
        isLoading = true
        networkWarning = nil
        defer { isLoading = false }

        var primary: [Track] = []
        var secondary: [Track] = []

        switch targetSource {
        case .spotify:
            var spotifyRecTracks: [Track] = []
            if !spotify.isLoggedIn {
                _ = await spotify.refreshFromWebCookieIfAvailable()
            }
            if spotify.isLoggedIn {
                async let mfy = spotify.fetchMadeForYou()
                async let lk = spotify.fetchLikedTracks()
                madeForYou = await mfy
                liked = await lk
                if let first = madeForYou.first {
                    spotifyRecTracks = await spotify.fetchPlaylistTracks(first.id)
                }
            }
            async let recTask = PublicMetadataService.buildRecommendations(
                recent: library.recentTracks,
                liked: spotify.isLoggedIn ? liked : library.likedTracks,
                spotifyRecommendations: spotifyRecTracks
            )
            async let usTask = PublicMetadataService.fetchTopCharts(country: "us", limit: 20)
            let (rec, usCharts) = await (recTask, usTask)
            primary = ShuffleEngine.spreadTracks(rec)
            secondary = usCharts

        case .apple:
            let region = plugins.appleMusicCountry
            async let chartsTask = PublicMetadataService.fetchTopCharts(country: region, limit: 24)
            async let recTask = PublicMetadataService.buildRecommendations(
                recent: library.recentTracks,
                liked: library.likedTracks,
                spotifyRecommendations: []
            )
            let (charts, rec) = await (chartsTask, recTask)
            primary = charts
            secondary = rec

        case .netease:
            async let hotTask = NetEaseSyncPlugin.fetchHotChartTracks(limit: 24)
            async let newTask = NetEaseSyncPlugin.fetchPlaylistTracks(playlistID: "3779629")
            let (hot, newPl) = await (hotTask, newTask)
            primary = hot
            secondary = Array((newPl?.tracks ?? []).prefix(20))

        case .qqMusic:
            let hot = await QQMusicSyncPlugin.fetchHotChartTracks(limit: 24)
            primary = hot
            secondary = Array(hot.reversed().prefix(16))

        case .youtube:
            let yt = await YouTubeSyncPlugin.fetchTrendingMusicTracks(limit: 20)
            primary = yt
            secondary = Array(yt.dropFirst(min(4, yt.count)))
        }

        guard activeSource == targetSource else { return }

        if primary.isEmpty && !secondary.isEmpty {
            primary = secondary
        }

        if !primary.isEmpty {
            let spreadPrimary = targetSource == .spotify ? ShuffleEngine.spreadTracks(primary) : primary
            withAnimation(.easeInOut(duration: 0.22)) {
                platformTracks = spreadPrimary
                platformSecondaryTracks = secondary.isEmpty ? spreadPrimary : secondary
            }
            saveCache(spreadPrimary, for: targetSource)
            networkWarning = nil
        } else if platformTracks.isEmpty {
            networkWarning = "\(targetSource.shortLabel) 当前网络请求受限，请检查网络或代理后重试"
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
                    Text("决定整个首页的推荐内容与歌单风格（仅影响首页推荐目录，实际播放仍自动优选 B站等最佳音源）。")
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
