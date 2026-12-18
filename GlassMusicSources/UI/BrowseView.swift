import SwiftUI

// MARK: - Browse (Apple Music「浏览」)
//
// 热门歌单入口 + 分类网格。分类点开后直接用免费音源搜这个风格，
// 不登录也能用；登录后歌单卡片里也会出现 Spotify 的为你推荐。

struct BrowseView: View {
    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var spotify: SpotifyService

    @State private var openedPlaylist: LocalPlaylist?
    @State private var openedGenre: IdentifiableText?
    @State private var madeForYou: [SpotifyPlaylist] = []
    @State private var chartRegion = "cn"
    @State private var chartTracks: [Track] = []
    @State private var isLoadingCharts = false

    private let genres: [(name: String, color: Color)] = [
        ("流行", Color(red: 0.98, green: 0.18, blue: 0.28)),
        ("摇滚", Color(red: 0.35, green: 0.34, blue: 0.84)),
        ("民谣", Color(red: 0.20, green: 0.60, blue: 0.35)),
        ("电子", Color(red: 0.55, green: 0.30, blue: 0.85)),
        ("古典", Color(red: 0.75, green: 0.55, blue: 0.20)),
        ("爵士", Color(red: 0.15, green: 0.55, blue: 0.75)),
        ("说唱", Color(red: 0.85, green: 0.35, blue: 0.15)),
        ("轻音乐", Color(red: 0.25, green: 0.70, blue: 0.65)),
    ]

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 26) {
                    chartsSection
                    featuredSection
                    genresSection
                    artistsSection
                }
                .padding(.vertical)
            }
            .navigationTitle("浏览")
            .task {
                async let charts = loadCharts()
                if spotify.isLoggedIn {
                    madeForYou = await spotify.fetchMadeForYou()
                }
                _ = await charts
            }
            .onChange(of: chartRegion) { _, _ in
                Task { await loadCharts() }
            }
            .sheet(item: $openedPlaylist) { playlist in
                LocalPlaylistSheet(playlist: playlist)
            }
            .sheet(item:$openedGenre) { item in
                GenreSearchSheet(genre: item.value)
            }
        }
    }

    private func loadCharts() async {
        isLoadingCharts = true
        defer { isLoadingCharts = false }
        chartTracks = await PublicMetadataService.fetchTopCharts(country: chartRegion, limit: 20)
    }

    private var chartsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("实时热门榜单")
                    .font(.title3.bold())
                Spacer()
                Picker("地区", selection: $chartRegion) {
                    Text("华语").tag("cn")
                    Text("欧美").tag("us")
                }
                .pickerStyle(.segmented)
                .frame(width: 132)
            }
            .padding(.horizontal)
            if isLoadingCharts && chartTracks.isEmpty {
                ProgressView("正在加载热门榜单…")
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 20)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 14) {
                        ForEach(Array(chartTracks.prefix(15).enumerated()), id: \.element.id) { idx, track in
                            Button {
                                Task { await player.play(track: track, in: chartTracks) }
                            } label: {
                                VStack(alignment: .leading, spacing: 6) {
                                    ZStack(alignment: .topLeading) {
                                        ArtworkView(url: track.artworkURL, size: 148, cornerRadius: 14)
                                        Text("#\(idx + 1)")
                                            .font(.caption2.bold())
                                            .padding(.horizontal, 7).padding(.vertical, 3)
                                            .background(Color.appleMusicPink, in: Capsule())
                                            .foregroundStyle(Color.white)
                                            .padding(8)
                                    }
                                    Text(track.displayTitle).font(.subheadline.bold()).lineLimit(1).frame(width: 148, alignment: .leading)
                                    Text(track.displayArtist).font(.caption).foregroundStyle(.secondary).lineLimit(1).frame(width: 148, alignment: .leading)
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

    private var featuredSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("热门歌单")
                .font(.headline)
                .padding(.horizontal)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 12) {
                    ForEach(DemoLibrary.featuredPlaylists) { playlist in
                        Button {
                            openedPlaylist = playlist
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
                    ForEach(madeForYou) { playlist in
                        Button {
                            Task {
                                let tracks = await spotify.fetchPlaylistTracks(playlist.id)
                                openedPlaylist = LocalPlaylist(name: playlist.name, tracks: tracks)
                            }
                        } label: {
                            VStack(alignment: .leading, spacing: 8) {
                                ArtworkView(url: playlist.artworkURL, size: 140)
                                Text(playlist.name)
                                    .font(.subheadline.bold())
                                    .lineLimit(1)
                                    .frame(width: 140, alignment: .leading)
                                if let count = playlist.trackCount {
                                    Text("\(count) 首歌曲")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal)
            }
        }
    }

    private var genresSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("浏览分类")
                .font(.headline)
                .padding(.horizontal)
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 12) {
                ForEach(genres, id: \.name) { genre in
                    Button {
                        openedGenre = IdentifiableText(value: genre.name)
                    } label: {
                        HStack {
                            Text(genre.name)
                                .font(.headline)
                                .foregroundStyle(Color.white)
                            Spacer()
                            Image(systemName: "chevron.right")
                                .foregroundStyle(Color.white.opacity(0.7))
                        }
                        .padding()
                        .frame(height: 64)
                        .background(genre.color, in: RoundedRectangle(cornerRadius: 12))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal)
        }
    }

    private var featuredArtists: [(name: String, artwork: URL?)] {
        var seen = Set<String>()
        var items: [(String, URL?)] = []
        for track in chartTracks where !track.artist.isEmpty {
            if seen.insert(track.artist).inserted {
                items.append((track.artist, track.artworkURL))
            }
        }
        if items.isEmpty {
            return [("周杰伦", nil), ("林俊杰", nil), ("邓紫棋", nil), ("Taylor Swift", nil), ("The Weeknd", nil)]
        }
        return Array(items.prefix(10))
    }

    private var artistsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("推荐艺人")
                .font(.title3.bold())
                .padding(.horizontal)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 16) {
                    ForEach(featuredArtists, id: \.name) { artist in
                        Button {
                            openedGenre = IdentifiableText(value: artist.name)
                        } label: {
                            VStack(spacing: 8) {
                                ArtworkView(url: artist.artwork, size: 88, cornerRadius: 44)
                                Text(artist.name)
                                    .font(.caption.bold())
                                    .lineLimit(1)
                                    .frame(width: 88)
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

// MARK: - Local playlist sheet (浏览里点开歌单)

struct LocalPlaylistSheet: View {
    let playlist: LocalPlaylist
    @EnvironmentObject private var player: AudioPlayerManager
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Button {
                    Task {
                        if let first = playlist.tracks.first {
                            await player.play(track: first, in: playlist.tracks)
                        }
                        dismiss()
                    }
                } label: {
                    Label("全部播放", systemImage: "play.fill")
                }
                ForEach(playlist.tracks) { track in
                    Button {
                        Task {
                            await player.play(track: track, in: playlist.tracks)
                            dismiss()
                        }
                    } label: {
                        TrackRow(track: track)
                    }
                }
            }
            .listStyle(.plain)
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

// MARK: - Genre search sheet (分类点开：用免费音源搜这个风格)

private struct GenreSearchSheet: View {
    let genre: String
    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var library: LibraryStore
    @State private var results: [Track] = []
    @State private var isLoading = true
    @State private var addSheetTrack: Track?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Group {
                if isLoading {
                    ProgressView("正在搜索…")
                } else if results.isEmpty {
                    Text("没有找到「\(genre)」相关结果，换个分类试试。")
                        .foregroundStyle(.secondary)
                        .padding()
                } else {
                    List(results) { track in
                        Button {
                            Task {
                                await player.play(track: track, in: results)
                                dismiss()
                            }
                        } label: {
                            TrackRow(track: track)
                        }
                        .contextMenu {
                            TrackMenuButtons(track: track) {
                                addSheetTrack = track
                            }
                        }
                    }
                    .listStyle(.plain)
                }
            }
            .navigationTitle(genre)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
            .task {
                let meta = await PublicMetadataService.searchTracks(query: genre, limit: 25)
                results = meta.isEmpty ? await AudioService.searchTracks(genre) : meta
                isLoading = false
            }
            .sheet(item: $addSheetTrack) { track in
                AddToPlaylistSheet(track: track)
            }
        }
    }
}

private extension Array where Element == String {
    func unique() -> [String] {
        var seen = Set<String>()
        return filter { seen.insert($0).inserted }
    }
}
