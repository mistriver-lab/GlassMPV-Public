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
        Group {
            if let url {
                AsyncImage(url: url) { phase in
                    switch phase {
                    case .success(let image):
                        image.resizable().scaledToFill()
                    default:
                        fallback
                    }
                }
            } else {
                fallback
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius ?? size * 0.18))
    }

    private var fallback: some View {
        ZStack {
            LinearGradient(
                colors: [.blue, .purple],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            Image(systemName: "music.note")
                .foregroundStyle(.white)
        }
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
    @Environment(\.openURL) private var openURL

    @State private var madeForYou: [SpotifyPlaylist] = []
    @State private var liked: [Track] = []
    @State private var recommendedTracks: [Track] = []
    @State private var topCharts: [Track] = []
    @State private var isLoading = false
    @State private var expandedPlaylist: SpotifyPlaylist?
    @State private var expandedTracks: [Track] = []
    @State private var isLoadingPlaylist = false
    @State private var openedLocalPlaylist: LocalPlaylist?
    @State private var addSheetTrack: Track?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 26) {
                    header
                    recentSection
                    madeForYouSection
                    similarArtistsSection
                    guessYouLikeSection
                    topChartsSection
                    likedSection
                    if !spotify.isLoggedIn {
                        loginCard
                    }
                    demoSection
                }
                .padding(.vertical)
            }
            .navigationTitle("首页")
            .task { await load() }
            .refreshable { await load() }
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

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(greeting)
                .font(.title2.bold())
            if let name = spotify.userProfile?.displayName, !name.isEmpty {
                Text(name)
                    .foregroundStyle(.secondary)
            } else if spotify.isLoggedIn {
                Text("已登录 Spotify")
                    .foregroundStyle(.secondary)
            } else {
                Text("演示模式，无需登录")
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal)
    }

    private var loginCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Spotify 推荐，免费听歌")
                .font(.headline)
            Text("连接 Spotify 后可以看到每日推荐、每日混音和你喜欢的歌曲，音频来自免费音源（Piped / YouTube / NetEase），不需要 Premium。")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            if SpotifyConfig.isConfigured {
                Button("连接 Spotify") {
                    if let url = spotify.authorizationURL() {
                        openURL(url)
                    }
                }
                .buttonStyle(.borderedProminent)
            } else {
                VStack(alignment: .leading, spacing: 4) {
                    Text("现在还登不上 Spotify，需要先填 Client ID，三步：")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Text("1. 打开 Spotify for Developers，创建一个 App")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Text("2. 把回调地址填成 glassmusic://spotify-callback")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Text("3. 把 Client ID 填进 SpotifyService.swift 的 SpotifyConfig.clientID，重新编译安装")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Text("不填也能用：下面 9 首演示歌曲、搜索、下载、歌单都不需要登录。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding()
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16))
        .padding(.horizontal)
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
                        Text("猜你喜欢")
                            .font(.title3.bold())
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

    private var topChartsSection: some View {
        Group {
            if !topCharts.isEmpty {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text("Apple 热门榜单")
                            .font(.title3.bold())
                        Spacer()
                        Button("播放榜单") {
                            if let first = topCharts.first {
                                Task { await player.play(track: first, in: topCharts) }
                            }
                        }
                        .font(.subheadline)
                        .foregroundStyle(Color.appleMusicPink)
                    }
                    .padding(.horizontal)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 14) {
                            ForEach(Array(topCharts.prefix(12).enumerated()), id: \.element.id) { idx, track in
                                Button {
                                    Task { await player.play(track: track, in: topCharts) }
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
        async let chartsTask = PublicMetadataService.fetchTopCharts(country: "cn", limit: 20)
        async let recTask = PublicMetadataService.buildRecommendations(
            recent: library.recentTracks,
            liked: spotify.isLoggedIn ? liked : library.likedTracks,
            spotifyRecommendations: spotifyRecTracks
        )
        topCharts = await chartsTask
        recommendedTracks = await recTask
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
