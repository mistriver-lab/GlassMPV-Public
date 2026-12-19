import SwiftUI

// MARK: - Shared Apple Music Interaction Styles & iOS 26 Liquid Glass Helpers

struct ScalePressButtonStyle: ButtonStyle {
    var scale: CGFloat = 0.96

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? scale : 1.0)
            .opacity(configuration.isPressed ? 0.90 : 1.0)
            .animation(.spring(response: 0.24, dampingFraction: 0.74), value: configuration.isPressed)
    }
}

struct LiquidGlassCapsuleModifier: ViewModifier {
    var isSelected: Bool = false

    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            if isSelected {
                content
                    .background(Color.appleMusicPink, in: Capsule())
                    .glassEffect(.regular.interactive(), in: .capsule)
            } else {
                content
                    .glassEffect(.regular.interactive(), in: .capsule)
            }
        } else {
            if isSelected {
                content.background(Color.appleMusicPink, in: Capsule())
            } else {
                content.background(.ultraThinMaterial, in: Capsule())
            }
        }
    }
}

extension View {
    func liquidGlassCapsule(selected: Bool = false) -> some View {
        modifier(LiquidGlassCapsuleModifier(isSelected: selected))
    }
}

// MARK: - 1:1 Apple Music Album Detail View (NavigationLink Push)

struct AppleMusicAlbumDetailView: View {
    let album: PublicAlbum

    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var spotify: SpotifyService
    @State private var tracks: [Track] = []
    @State private var isLoading = true
    @State private var addSheetTrack: Track?

    var body: some View {
        ScrollView {
            VStack(spacing: 20) {
                VStack(spacing: 14) {
                    ArtworkView(url: album.artworkURL, size: 230, cornerRadius: 16)
                        .shadow(color: .black.opacity(0.28), radius: 20, y: 10)
                        .padding(.top, 12)

                    VStack(spacing: 6) {
                        Text(album.name)
                            .font(.title2.bold())
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 24)

                        NavigationLink {
                            ArtistDetailView(artistName: ArtistNormalizer.primaryArtist(from: album.artist))
                        } label: {
                            HStack(spacing: 4) {
                                Text(ArtistNormalizer.normalize(album.artist))
                                    .font(.headline)
                                    .foregroundStyle(Color.appleMusicPink)
                                Image(systemName: "chevron.right")
                                    .font(.caption.bold())
                                    .foregroundStyle(Color.appleMusicPink.opacity(0.7))
                            }
                        }
                        .buttonStyle(.plain)

                        Text("\(tracks.isEmpty ? album.trackCount : tracks.count) 首歌曲")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    HStack(spacing: 12) {
                        Button {
                            guard let first = tracks.first else { return }
                            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                            Task { await player.play(track: first, in: tracks) }
                        } label: {
                            Label("播放", systemImage: "play.fill")
                                .font(.headline)
                                .foregroundStyle(.white)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 13)
                                .background(Color.appleMusicPink, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        }
                        .buttonStyle(ScalePressButtonStyle())
                        .disabled(tracks.isEmpty)

                        Button {
                            guard !tracks.isEmpty else { return }
                            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                            player.setShuffle(true)
                            let spread = ShuffleEngine.spreadTracks(tracks)
                            if let first = spread.first {
                                Task { await player.play(track: first, in: spread) }
                            }
                        } label: {
                            Label("随机播放", systemImage: "shuffle")
                                .font(.headline)
                                .foregroundStyle(Color.appleMusicPink)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 13)
                                .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        }
                        .buttonStyle(ScalePressButtonStyle())
                        .disabled(tracks.isEmpty)
                    }
                    .padding(.horizontal, 20)
                }

                if isLoading {
                    ProgressView("正在加载专辑曲目…")
                        .padding(.vertical, 40)
                } else if tracks.isEmpty {
                    ContentUnavailableView("暂无曲目", systemImage: "opticaldisc")
                        .padding(.vertical, 32)
                } else {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(tracks.enumerated()), id: \.element.id) { index, track in
                            HStack(spacing: 12) {
                                Button {
                                    Task { await player.play(track: track, in: tracks) }
                                } label: {
                                    HStack(spacing: 12) {
                                        Text("\(index + 1)")
                                            .font(.subheadline.monospacedDigit())
                                            .foregroundStyle(.secondary)
                                            .frame(width: 24, alignment: .trailing)
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(track.displayTitle)
                                                .font(.body)
                                                .foregroundStyle(player.currentTrack?.id == track.id ? Color.appleMusicPink : .primary)
                                                .lineLimit(1)
                                            if track.displayArtist != ArtistNormalizer.normalize(album.artist) {
                                                Text(track.displayArtist)
                                                    .font(.caption)
                                                    .foregroundStyle(.secondary)
                                                    .lineLimit(1)
                                            }
                                        }
                                        Spacer()
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)

                                Menu {
                                    TrackMenuButtons(track: track) {
                                        addSheetTrack = track
                                    }
                                } label: {
                                    Image(systemName: "ellipsis")
                                        .font(.subheadline)
                                        .foregroundStyle(.secondary)
                                        .frame(width: 32, height: 32)
                                }
                            }
                            .padding(.horizontal, 20)
                            .padding(.vertical, 10)
                            .contextMenu {
                                TrackMenuButtons(track: track) {
                                    addSheetTrack = track
                                }
                            }
                            Divider().padding(.leading, 56)
                        }
                    }
                }
            }
            .padding(.bottom, 110)
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button {
                        if !tracks.isEmpty {
                            library.importPlaylist(name: album.name, tracks: tracks)
                        }
                    } label: {
                        Label("收藏为歌单", systemImage: "plus.rectangle.on.folder")
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 15, weight: .semibold))
                        .frame(width: 32, height: 32)
                        .background(.ultraThinMaterial, in: Circle())
                }
            }
        }
        .sheet(item: $addSheetTrack) { track in
            AddToPlaylistSheet(track: track)
        }
        .task {
            isLoading = true
            if let spID = album.spotifyAlbumID {
                tracks = await spotify.fetchAlbumTracks(spID)
            } else {
                tracks = await PublicMetadataService.fetchAlbumTracks(collectionID: album.id)
            }
            isLoading = false
        }
    }
}

// MARK: - 1:1 Apple Music Playlist Detail View (Supports Pull-to-Refresh Remote Sync)

struct AppleMusicPlaylistDetailView: View {
    let playlistID: String?
    let title: String
    let subtitle: String
    let artworkURL: URL?
    let initialTracks: [Track]
    var remotePlaylistToFetch: AggregatedPlaylist? = nil

    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var spotify: SpotifyService
    @StateObject private var accounts = AccountSyncManager.shared

    @State private var tracks: [Track] = []
    @State private var isLoading = false
    @State private var addSheetTrack: Track?
    @State private var savedBanner: String?

    private var liveLocalPlaylist: LocalPlaylist? {
        guard let playlistID else { return nil }
        return library.playlists.first(where: { $0.id == playlistID })
    }

    private var displayedTracks: [Track] {
        if let local = liveLocalPlaylist { return local.tracks }
        return tracks.isEmpty ? initialTracks : tracks
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 20) {
                VStack(spacing: 14) {
                    ArtworkView(
                        url: artworkURL ?? displayedTracks.first?.artworkURL,
                        size: 224,
                        cornerRadius: 16
                    )
                    .shadow(color: .black.opacity(0.26), radius: 20, y: 10)
                    .padding(.top, 12)

                    VStack(spacing: 5) {
                        Text(liveLocalPlaylist?.name ?? title)
                            .font(.title2.bold())
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 24)
                        Text(subtitle.isEmpty ? "\(displayedTracks.count) 首歌曲" : "\(subtitle) · \(displayedTracks.count) 首歌曲")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }

                    if let savedBanner {
                        Text(savedBanner)
                            .font(.caption.bold())
                            .foregroundStyle(Color.appleMusicPink)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 5)
                            .background(Color.appleMusicPink.opacity(0.14), in: Capsule())
                    }

                    HStack(spacing: 12) {
                        Button {
                            guard let first = displayedTracks.first else { return }
                            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                            Task { await player.play(track: first, in: displayedTracks) }
                        } label: {
                            Label("播放", systemImage: "play.fill")
                                .font(.headline)
                                .foregroundStyle(.white)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 13)
                                .background(Color.appleMusicPink, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        }
                        .buttonStyle(ScalePressButtonStyle())
                        .disabled(displayedTracks.isEmpty)

                        Button {
                            guard !displayedTracks.isEmpty else { return }
                            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                            player.setShuffle(true)
                            let spread = ShuffleEngine.spreadTracks(displayedTracks)
                            if let first = spread.first {
                                Task { await player.play(track: first, in: spread) }
                            }
                        } label: {
                            Label("随机播放", systemImage: "shuffle")
                                .font(.headline)
                                .foregroundStyle(Color.appleMusicPink)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 13)
                                .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        }
                        .buttonStyle(ScalePressButtonStyle())
                        .disabled(displayedTracks.isEmpty)
                    }
                    .padding(.horizontal, 20)
                }

                if isLoading && displayedTracks.isEmpty {
                    ProgressView("正在加载歌单…")
                        .padding(.vertical, 40)
                } else if displayedTracks.isEmpty {
                    ContentUnavailableView("歌单里还没有歌曲", systemImage: "music.note.list")
                        .padding(.vertical, 32)
                } else {
                    LazyVStack(spacing: 0) {
                        ForEach(displayedTracks) { track in
                            HStack(spacing: 12) {
                                Button {
                                    Task { await player.play(track: track, in: displayedTracks) }
                                } label: {
                                    HStack(spacing: 12) {
                                        ArtworkView(url: track.artworkURL, size: 48, cornerRadius: 8)
                                        VStack(alignment: .leading, spacing: 3) {
                                            Text(track.displayTitle)
                                                .font(.body.weight(.medium))
                                                .foregroundStyle(player.currentTrack?.id == track.id ? Color.appleMusicPink : .primary)
                                                .lineLimit(1)
                                            NavigationLink {
                                                ArtistDetailView(artistName: ArtistNormalizer.primaryArtist(from: track.displayArtist))
                                            } label: {
                                                Text(track.displayArtist)
                                                    .font(.caption)
                                                    .foregroundStyle(.secondary)
                                                    .lineLimit(1)
                                            }
                                            .buttonStyle(.plain)
                                        }
                                        Spacer()
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)

                                Menu {
                                    TrackMenuButtons(track: track) {
                                        addSheetTrack = track
                                    }
                                    if let local = liveLocalPlaylist {
                                        Divider()
                                        Button(role: .destructive) {
                                            library.removeFromPlaylist(track, playlist: local)
                                        } label: {
                                            Label("从歌单移除", systemImage: "minus.circle")
                                        }
                                    }
                                } label: {
                                    Image(systemName: "ellipsis")
                                        .font(.subheadline)
                                        .foregroundStyle(.secondary)
                                        .frame(width: 32, height: 32)
                                }
                            }
                            .padding(.horizontal, 20)
                            .padding(.vertical, 7)
                            .contextMenu {
                                TrackMenuButtons(track: track) {
                                    addSheetTrack = track
                                }
                            }
                            Divider().padding(.leading, 80)
                        }
                    }
                }
            }
            .padding(.bottom, 110)
        }
        .refreshable {
            if let local = liveLocalPlaylist, local.remoteSourceRaw != nil {
                let count = await accounts.refreshPlaylist(local, in: library)
                savedBanner = "已同步最新曲目（\(count) 首）"
            } else if let remote = remotePlaylistToFetch {
                tracks = await AggregatedSearchService.fetchNetEasePlaylistTracks(playlistID: remote.remoteID)
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                if liveLocalPlaylist == nil && !displayedTracks.isEmpty {
                    Button {
                        let id = remotePlaylistToFetch.map { "plugin:\($0.sourcePlatform):\($0.remoteID)" } ?? UUID().uuidString
                        library.upsertSyncedPlaylist(id: id, name: title, tracks: displayedTracks)
                        savedBanner = "已保存到资料库歌单"
                    } label: {
                        Image(systemName: "plus")
                            .font(.system(size: 15, weight: .semibold))
                            .frame(width: 32, height: 32)
                            .background(.ultraThinMaterial, in: Circle())
                    }
                }
            }
        }
        .sheet(item: $addSheetTrack) { track in
            AddToPlaylistSheet(track: track)
        }
        .task {
            if let remote = remotePlaylistToFetch, tracks.isEmpty {
                isLoading = true
                tracks = await AggregatedSearchService.fetchNetEasePlaylistTracks(playlistID: remote.remoteID)
                isLoading = false
            }
        }
    }
}

// MARK: - 1:1 Apple Music Genre / Category Secondary Page (Replaces plain GenreSearchSheet)

struct MusicCategoryItem: Identifiable, Hashable {
    var id: String { title }
    let title: String
    let subtitle: String
    let searchQuery: String
    let colors: [Color]
    let icon: String
}

enum MusicCatalogCategories {
    static let all: [MusicCategoryItem] = [
        MusicCategoryItem(title: "华语流行", subtitle: "经典与当下华语热单", searchQuery: "华语流行 热歌", colors: [Color(red: 0.92, green: 0.16, blue: 0.34), Color(red: 0.56, green: 0.08, blue: 0.24)], icon: "music.mic"),
        MusicCategoryItem(title: "欧美热门", subtitle: "全球榜单与流行精选", searchQuery: "Pop Hits Billboard", colors: [Color(red: 0.96, green: 0.58, blue: 0.08), Color(red: 0.78, green: 0.24, blue: 0.08)], icon: "flame.fill"),
        MusicCategoryItem(title: "嘻哈 / 说唱", subtitle: "节奏与律动能量场", searchQuery: "说唱 Hip-Hop Rap", colors: [Color(red: 0.26, green: 0.48, blue: 0.96), Color(red: 0.14, green: 0.24, blue: 0.68)], icon: "headphones"),
        MusicCategoryItem(title: "日韩潮流", subtitle: "J-Pop / K-Pop 人气必听", searchQuery: "J-Pop K-Pop 热门", colors: [Color(red: 0.72, green: 0.22, blue: 0.88), Color(red: 0.38, green: 0.10, blue: 0.62)], icon: "sparkles"),
        MusicCategoryItem(title: "独立 / 民谣", subtitle: "温柔叙事与深夜耳机", searchQuery: "独立民谣 吉他", colors: [Color(red: 0.12, green: 0.66, blue: 0.52), Color(red: 0.06, green: 0.38, blue: 0.36)], icon: "guitars.fill"),
        MusicCategoryItem(title: "电子 / 舞曲", subtitle: "派对节拍与合成器浪潮", searchQuery: "Electronic EDM Dance", colors: [Color(red: 0.10, green: 0.56, blue: 0.90), Color(red: 0.08, green: 0.26, blue: 0.54)], icon: "waveform.path.ecg"),
        MusicCategoryItem(title: "经典怀旧", subtitle: "千禧年金曲与时代记忆", searchQuery: "华语经典老歌 2000", colors: [Color(red: 0.78, green: 0.42, blue: 0.14), Color(red: 0.44, green: 0.18, blue: 0.08)], icon: "clock.arrow.circlepath"),
        MusicCategoryItem(title: "专注 / 轻音乐", subtitle: "工作学习与深度放松", searchQuery: "Lo-Fi Study Piano 轻音乐", colors: [Color(red: 0.34, green: 0.36, blue: 0.76), Color(red: 0.18, green: 0.18, blue: 0.42)], icon: "moon.stars.fill"),
    ]
}

struct AppleMusicGenreDetailView: View {
    let category: MusicCategoryItem

    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var spotify: SpotifyService
    @State private var result = AggregatedSearchResult()
    @State private var isLoading = true
    @State private var addSheetTrack: Track?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                // Hero Gradient Banner (matching Apple Music Category / Radio header)
                ZStack(alignment: .bottomLeading) {
                    LinearGradient(colors: category.colors, startPoint: .topLeading, endPoint: .bottomTrailing)
                        .frame(height: 210)
                    Image(systemName: category.icon)
                        .font(.system(size: 110, weight: .bold))
                        .foregroundStyle(.white.opacity(0.14))
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
                        .padding(.trailing, 20)

                    VStack(alignment: .leading, spacing: 6) {
                        Text("精选频道")
                            .font(.caption.bold())
                            .foregroundStyle(.white.opacity(0.8))
                        Text(category.title)
                            .font(.system(size: 34, weight: .bold))
                            .foregroundStyle(.white)
                        Text(category.subtitle)
                            .font(.subheadline)
                            .foregroundStyle(.white.opacity(0.86))
                    }
                    .padding(20)
                }
                .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                .padding(.horizontal, 16)
                .padding(.top, 8)

                if isLoading {
                    ProgressView("正在探索「\(category.title)」…")
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 48)
                } else {
                    if !result.playlists.isEmpty {
                        VStack(alignment: .leading, spacing: 12) {
                            Text("精选歌单")
                                .font(.title3.bold())
                                .padding(.horizontal, 20)
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(alignment: .top, spacing: 14) {
                                    ForEach(result.playlists.prefix(10)) { pl in
                                        NavigationLink {
                                            AppleMusicPlaylistDetailView(
                                                playlistID: nil,
                                                title: pl.name,
                                                subtitle: pl.creator,
                                                artworkURL: pl.artworkURL,
                                                initialTracks: [],
                                                remotePlaylistToFetch: pl
                                            )
                                        } label: {
                                            VStack(alignment: .leading, spacing: 6) {
                                                ArtworkView(url: pl.artworkURL, size: 156, cornerRadius: 12)
                                                    .shadow(color: .black.opacity(0.16), radius: 8, y: 4)
                                                Text(pl.name)
                                                    .font(.subheadline.weight(.semibold))
                                                    .foregroundStyle(.primary)
                                                    .lineLimit(2)
                                                Text(pl.creator)
                                                    .font(.caption)
                                                    .foregroundStyle(.secondary)
                                                    .lineLimit(1)
                                            }
                                            .frame(width: 156)
                                        }
                                        .buttonStyle(ScalePressButtonStyle())
                                    }
                                }
                                .padding(.horizontal, 20)
                            }
                        }
                    }

                    if !result.albums.isEmpty {
                        VStack(alignment: .leading, spacing: 12) {
                            Text("代表专辑")
                                .font(.title3.bold())
                                .padding(.horizontal, 20)
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(alignment: .top, spacing: 14) {
                                    ForEach(result.albums.prefix(10)) { album in
                                        NavigationLink {
                                            AppleMusicAlbumDetailView(album: album)
                                        } label: {
                                            VStack(alignment: .leading, spacing: 6) {
                                                ArtworkView(url: album.artworkURL, size: 144, cornerRadius: 12)
                                                Text(album.name)
                                                    .font(.subheadline.weight(.medium))
                                                    .foregroundStyle(.primary)
                                                    .lineLimit(1)
                                                Text(ArtistNormalizer.normalize(album.artist))
                                                    .font(.caption)
                                                    .foregroundStyle(.secondary)
                                                    .lineLimit(1)
                                            }
                                            .frame(width: 144)
                                        }
                                        .buttonStyle(ScalePressButtonStyle())
                                    }
                                }
                                .padding(.horizontal, 20)
                            }
                        }
                    }

                    if !result.tracks.isEmpty {
                        VStack(alignment: .leading, spacing: 10) {
                            HStack {
                                Text("热门单曲")
                                    .font(.title3.bold())
                                Spacer()
                                Button {
                                    if let first = result.tracks.first {
                                        Task { await player.play(track: first, in: result.tracks) }
                                    }
                                } label: {
                                    Label("全部播放", systemImage: "play.fill")
                                        .font(.caption.bold())
                                        .foregroundStyle(Color.appleMusicPink)
                                }
                            }
                            .padding(.horizontal, 20)

                            LazyVStack(spacing: 0) {
                                ForEach(result.tracks.prefix(25)) { track in
                                    HStack(spacing: 12) {
                                        Button {
                                            Task { await player.play(track: track, in: result.tracks) }
                                        } label: {
                                            HStack(spacing: 12) {
                                                ArtworkView(url: track.artworkURL, size: 48, cornerRadius: 8)
                                                VStack(alignment: .leading, spacing: 2) {
                                                    Text(track.displayTitle)
                                                        .font(.body.weight(.medium))
                                                        .foregroundStyle(player.currentTrack?.id == track.id ? Color.appleMusicPink : .primary)
                                                        .lineLimit(1)
                                                    NavigationLink {
                                                        ArtistDetailView(artistName: ArtistNormalizer.primaryArtist(from: track.displayArtist))
                                                    } label: {
                                                        Text(track.displayArtist)
                                                            .font(.caption)
                                                            .foregroundStyle(.secondary)
                                                            .lineLimit(1)
                                                    }
                                                    .buttonStyle(.plain)
                                                }
                                                Spacer()
                                            }
                                            .contentShape(Rectangle())
                                        }
                                        .buttonStyle(.plain)

                                        Menu {
                                            TrackMenuButtons(track: track) {
                                                addSheetTrack = track
                                            }
                                        } label: {
                                            Image(systemName: "ellipsis")
                                                .font(.subheadline)
                                                .foregroundStyle(.secondary)
                                                .frame(width: 32, height: 32)
                                        }
                                    }
                                    .padding(.horizontal, 20)
                                    .padding(.vertical, 7)
                                    Divider().padding(.leading, 80)
                                }
                            }
                        }
                    }
                }
            }
            .padding(.bottom, 110)
        }
        .navigationTitle(category.title)
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $addSheetTrack) { track in
            AddToPlaylistSheet(track: track)
        }
        .task {
            isLoading = true
            result = await AggregatedSearchService.searchAll(query: category.searchQuery)
            isLoading = false
        }
    }
}
