import CoreImage
import SwiftUI
import UIKit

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

// MARK: - 1:1 Apple Music Album Detail View (Immersive Dominant Color Header)

struct AppleMusicAlbumDetailView: View {
    let album: PublicAlbum

    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var spotify: SpotifyService
    @State private var tracks: [Track] = []
    @State private var isLoading = true
    @State private var dominantColor: Color = Color(red: 0.24, green: 0.24, blue: 0.34)
    @State private var addSheetTrack: Track?

    private var totalDurationText: String {
        let countText = "\(tracks.isEmpty ? album.trackCount : tracks.count) 首歌曲"
        let totalSec = Int(tracks.compactMap { $0.duration }.reduce(0, +))
        guard totalSec > 60 else { return countText }
        let mins = totalSec / 60
        return "\(countText) · \(mins) 分钟"
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                ZStack(alignment: .top) {
                    LinearGradient(
                        stops: [
                            .init(color: dominantColor.opacity(0.85), location: 0.0),
                            .init(color: dominantColor.opacity(0.38), location: 0.58),
                            .init(color: Color(.systemBackground), location: 1.0)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .ignoresSafeArea(edges: .top)

                    VStack(spacing: 14) {
                        ArtworkView(url: album.artworkURL, size: 232, cornerRadius: 14)
                            .shadow(color: .black.opacity(0.38), radius: 22, y: 12)
                            .padding(.top, 16)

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

                            Text(totalDurationText)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }

                        HStack(spacing: 16) {
                            Button {
                                guard !tracks.isEmpty else { return }
                                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                                library.importPlaylist(name: album.name, tracks: tracks)
                                GlassToastCenter.shared.show(icon: "checkmark.circle.fill", title: "已收藏专辑为歌单", subtitle: album.name)
                            } label: {
                                Image(systemName: "plus.circle")
                                    .font(.system(size: 24))
                                    .foregroundStyle(.secondary)
                            }
                            .disabled(tracks.isEmpty)

                            Spacer()

                            Button {
                                guard !tracks.isEmpty else { return }
                                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                                player.setShuffle(true)
                                let spread = ShuffleEngine.spreadTracks(tracks)
                                if let first = spread.first {
                                    Task { await player.play(track: first, in: spread) }
                                }
                            } label: {
                                Image(systemName: "shuffle")
                                    .font(.system(size: 20, weight: .semibold))
                                    .foregroundStyle(player.shuffleEnabled ? Color.appleMusicPink : .secondary)
                                    .frame(width: 36, height: 36)
                            }
                            .disabled(tracks.isEmpty)

                            Button {
                                guard let first = tracks.first else { return }
                                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                                Task { await player.play(track: first, in: tracks) }
                            } label: {
                                Image(systemName: "play.fill")
                                    .font(.system(size: 22, weight: .bold))
                                    .foregroundStyle(.white)
                                    .frame(width: 52, height: 52)
                                    .background(Color.appleMusicPink, in: Circle())
                                    .shadow(color: Color.appleMusicPink.opacity(0.35), radius: 10, y: 4)
                            }
                            .buttonStyle(ScalePressButtonStyle(scale: 0.92))
                            .disabled(tracks.isEmpty)
                        }
                        .padding(.horizontal, 20)
                        .padding(.bottom, 10)
                    }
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
                            let isActive = player.currentTrack?.id == track.id
                            let isLiked = library.isLiked(track)
                            HStack(spacing: 12) {
                                Button {
                                    Task { await player.play(track: track, in: tracks) }
                                } label: {
                                    HStack(spacing: 12) {
                                        if isActive {
                                            Image(systemName: "waveform")
                                                .font(.caption.bold())
                                                .foregroundStyle(Color.appleMusicPink)
                                                .frame(width: 24, alignment: .trailing)
                                        } else {
                                            Text("\(index + 1)")
                                                .font(.subheadline.monospacedDigit())
                                                .foregroundStyle(.secondary)
                                                .frame(width: 24, alignment: .trailing)
                                        }
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(track.displayTitle)
                                                .font(.body.weight(isActive ? .semibold : .regular))
                                                .foregroundStyle(isActive ? Color.appleMusicPink : .primary)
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

                                Button {
                                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                    library.toggleLike(track)
                                    GlassToastCenter.shared.show(
                                        icon: isLiked ? "heart.slash.fill" : "heart.fill",
                                        title: isLiked ? "已取消喜欢" : "已添加到喜欢",
                                        subtitle: track.displayTitle
                                    )
                                } label: {
                                    Image(systemName: isLiked ? "checkmark.circle.fill" : "plus.circle")
                                        .font(.system(size: 18))
                                        .foregroundStyle(isLiked ? Color.appleMusicPink : .secondary.opacity(0.65))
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
            async let colorTask = ArtworkDominantColor.extract(from: album.artworkURL)
            if let spID = album.spotifyAlbumID {
                tracks = await spotify.fetchAlbumTracks(spID)
            } else {
                tracks = await PublicMetadataService.fetchAlbumTracks(collectionID: album.id)
            }
            if let extracted = await colorTask {
                withAnimation(.easeInOut(duration: 0.3)) {
                    dominantColor = extracted
                }
            }
            isLoading = false
        }
    }
}

// MARK: - Playlist Sort Order & Pure Filter Helper (Testable)

enum PlaylistSortOption: String, CaseIterable, Identifiable, Sendable {
    case defaultOrder = "默认顺序"
    case title = "按歌名"
    case artist = "按艺人"
    case duration = "按时长"

    var id: String { rawValue }
}

enum PlaylistTrackHelper {
    nonisolated static func filterAndSort(_ tracks: [Track], query: String, sort: PlaylistSortOption) -> [Track] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let filtered: [Track]
        if trimmed.isEmpty {
            filtered = tracks
        } else {
            filtered = tracks.filter {
                $0.displayTitle.lowercased().contains(trimmed)
                || $0.displayArtist.lowercased().contains(trimmed)
                || $0.album.lowercased().contains(trimmed)
            }
        }
        switch sort {
        case .defaultOrder:
            return filtered
        case .title:
            return filtered.sorted { $0.displayTitle.localizedCaseInsensitiveCompare($1.displayTitle) == .orderedAscending }
        case .artist:
            return filtered.sorted { $0.displayArtist.localizedCaseInsensitiveCompare($1.displayArtist) == .orderedAscending }
        case .duration:
            return filtered.sorted { ($0.duration ?? 0) > ($1.duration ?? 0) }
        }
    }
}

// MARK: - 1:1 Apple Music Playlist Detail View (Immersive Gradient + Search/Sort Capsules + Quick Like)

struct AppleMusicPlaylistDetailView: View {
    let playlistID: String?
    let title: String
    let subtitle: String
    let artworkURL: URL?
    let initialTracks: [Track]
    var remotePlaylistToFetch: AggregatedPlaylist? = nil
    var accentTint: Color = .appleMusicPink

    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var spotify: SpotifyService
    @StateObject private var accounts = AccountSyncManager.shared

    @State private var tracks: [Track] = []
    @State private var isLoading = false
    @State private var dominantColor: Color = Color(red: 0.24, green: 0.28, blue: 0.38)
    @State private var sortOption: PlaylistSortOption = .defaultOrder
    @State private var showSearchField = false
    @State private var searchText = ""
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

    private var visibleTracks: [Track] {
        PlaylistTrackHelper.filterAndSort(displayedTracks, query: searchText, sort: sortOption)
    }

    private var totalDurationText: String {
        let countText = "\(displayedTracks.count) 首歌曲"
        let totalSec = Int(displayedTracks.compactMap { $0.duration }.reduce(0, +))
        guard totalSec > 60 else { return countText }
        let hours = totalSec / 3600
        let mins = (totalSec % 3600) / 60
        return hours > 0 ? "\(countText) · \(hours) 小时 \(mins) 分钟" : "\(countText) · \(mins) 分钟"
    }

    private var isPlayingThisPlaylist: Bool {
        guard let cur = player.currentTrack else { return false }
        return displayedTracks.contains(where: { $0.id == cur.id }) && player.isPlaying
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                ZStack(alignment: .top) {
                    LinearGradient(
                        stops: [
                            .init(color: dominantColor.opacity(0.86), location: 0.0),
                            .init(color: dominantColor.opacity(0.42), location: 0.56),
                            .init(color: Color(.systemBackground), location: 1.0)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .ignoresSafeArea(edges: .top)

                    VStack(alignment: .leading, spacing: 14) {
                        HStack {
                            Spacer()
                            ArtworkView(
                                url: artworkURL ?? displayedTracks.first?.artworkURL,
                                size: 228,
                                cornerRadius: 12
                            )
                            .shadow(color: .black.opacity(0.40), radius: 22, y: 12)
                            Spacer()
                        }
                        .padding(.top, 14)

                        VStack(alignment: .leading, spacing: 6) {
                            Text(liveLocalPlaylist?.name ?? title)
                                .font(.title2.bold())
                                .foregroundStyle(.primary)
                                .lineLimit(2)

                            if !subtitle.isEmpty {
                                Text(subtitle)
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(2)
                            }

                            Text(totalDurationText)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }

                        if let savedBanner {
                            Text(savedBanner)
                                .font(.caption.bold())
                                .foregroundStyle(accentTint)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 5)
                                .background(accentTint.opacity(0.14), in: Capsule())
                        }

                        // Spotify-style action bar
                        HStack(spacing: 18) {
                            if liveLocalPlaylist == nil && !displayedTracks.isEmpty {
                                Button {
                                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                                    let id = remotePlaylistToFetch.map { "plugin:\($0.sourcePlatform):\($0.remoteID)" } ?? "playlist:\(title.hashValue)"
                                    library.upsertSyncedPlaylist(id: id, name: title, tracks: displayedTracks)
                                    savedBanner = "已保存到资料库歌单"
                                    GlassToastCenter.shared.show(icon: "checkmark.circle.fill", title: "已保存到资料库", subtitle: title, tint: accentTint)
                                } label: {
                                    Image(systemName: savedBanner == nil ? "plus.circle" : "checkmark.circle.fill")
                                        .font(.system(size: 24))
                                        .foregroundStyle(savedBanner == nil ? .secondary : accentTint)
                                }
                            } else if let local = liveLocalPlaylist, local.remoteSourceRaw != nil {
                                Button {
                                    Task {
                                        let count = await accounts.refreshPlaylist(local, in: library)
                                        savedBanner = "已同步最新曲目（\(count) 首）"
                                    }
                                } label: {
                                    Image(systemName: "arrow.clockwise.circle")
                                        .font(.system(size: 24))
                                        .foregroundStyle(.secondary)
                                }
                            }

                            Spacer()

                            Button {
                                guard !visibleTracks.isEmpty else { return }
                                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                                player.setShuffle(true)
                                let spread = ShuffleEngine.spreadTracks(visibleTracks)
                                if let first = spread.first {
                                    Task { await player.play(track: first, in: spread) }
                                }
                            } label: {
                                Image(systemName: "shuffle")
                                    .font(.system(size: 20, weight: .semibold))
                                    .foregroundStyle(player.shuffleEnabled ? accentTint : .secondary)
                                    .frame(width: 36, height: 36)
                            }
                            .disabled(visibleTracks.isEmpty)

                            Button {
                                guard let first = visibleTracks.first else { return }
                                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                                if isPlayingThisPlaylist {
                                    player.playPause()
                                } else {
                                    player.setShuffle(false)
                                    Task { await player.play(track: first, in: visibleTracks) }
                                }
                            } label: {
                                Image(systemName: isPlayingThisPlaylist ? "pause.fill" : "play.fill")
                                    .font(.system(size: 22, weight: .bold))
                                    .foregroundStyle(.white)
                                    .frame(width: 52, height: 52)
                                    .background(accentTint, in: Circle())
                                    .shadow(color: accentTint.opacity(0.35), radius: 10, y: 4)
                            }
                            .buttonStyle(ScalePressButtonStyle(scale: 0.92))
                            .disabled(visibleTracks.isEmpty)
                        }
                        .padding(.top, 2)

                        // Quick capsule action row (Search / Sort / Save)
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 10) {
                                Button {
                                    withAnimation(.easeInOut(duration: 0.2)) {
                                        showSearchField.toggle()
                                        if !showSearchField { searchText = "" }
                                    }
                                } label: {
                                    Label(showSearchField ? "收起搜索" : "搜索", systemImage: "magnifyingglass")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(showSearchField ? accentTint : .primary)
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 7)
                                        .background(Color(.secondarySystemGroupedBackground).opacity(0.9), in: Capsule())
                                }

                                Menu {
                                    ForEach(PlaylistSortOption.allCases) { opt in
                                        Button {
                                            sortOption = opt
                                        } label: {
                                            Label(opt.rawValue, systemImage: sortOption == opt ? "checkmark" : "arrow.up.arrow.down")
                                        }
                                    }
                                } label: {
                                    Label(sortOption == .defaultOrder ? "排序" : sortOption.rawValue, systemImage: "arrow.up.arrow.down")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(sortOption == .defaultOrder ? .primary : accentTint)
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 7)
                                        .background(Color(.secondarySystemGroupedBackground).opacity(0.9), in: Capsule())
                                }
                            }
                        }

                        if showSearchField {
                            HStack(spacing: 8) {
                                Image(systemName: "magnifyingglass")
                                    .foregroundStyle(.secondary)
                                TextField("在歌单中搜索歌曲或艺人", text: $searchText)
                                    .textFieldStyle(.plain)
                                    .font(.subheadline)
                                if !searchText.isEmpty {
                                    Button { searchText = "" } label: {
                                        Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                                    }
                                }
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.bottom, 10)
                }

                if isLoading && displayedTracks.isEmpty {
                    ProgressView("正在加载歌单…")
                        .padding(.vertical, 40)
                } else if visibleTracks.isEmpty {
                    ContentUnavailableView(
                        searchText.isEmpty ? "歌单里还没有歌曲" : "没有匹配的歌曲",
                        systemImage: "music.note.list"
                    )
                    .padding(.vertical, 32)
                } else {
                    LazyVStack(spacing: 0) {
                        ForEach(visibleTracks) { track in
                            let isActive = player.currentTrack?.id == track.id
                            let isLiked = library.isLiked(track)
                            HStack(spacing: 12) {
                                Button {
                                    Task { await player.play(track: track, in: visibleTracks) }
                                } label: {
                                    HStack(spacing: 12) {
                                        ArtworkView(url: track.artworkURL, size: 50, cornerRadius: 8)
                                        VStack(alignment: .leading, spacing: 3) {
                                            HStack(spacing: 5) {
                                                if isActive {
                                                    Image(systemName: "waveform")
                                                        .font(.caption2.bold())
                                                        .foregroundStyle(accentTint)
                                                }
                                                Text(track.displayTitle)
                                                    .font(.body.weight(isActive ? .semibold : .medium))
                                                    .foregroundStyle(isActive ? accentTint : .primary)
                                                    .lineLimit(1)
                                            }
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

                                Button {
                                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                    library.toggleLike(track)
                                    GlassToastCenter.shared.show(
                                        icon: isLiked ? "heart.slash.fill" : "heart.fill",
                                        title: isLiked ? "已取消喜欢" : "已添加到喜欢",
                                        subtitle: track.displayTitle,
                                        tint: accentTint
                                    )
                                } label: {
                                    Image(systemName: isLiked ? "checkmark.circle.fill" : "plus.circle")
                                        .font(.system(size: 18))
                                        .foregroundStyle(isLiked ? accentTint : .secondary.opacity(0.65))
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
        .sheet(item: $addSheetTrack) { track in
            AddToPlaylistSheet(track: track)
        }
        .task {
            let colorURL = artworkURL ?? displayedTracks.first?.artworkURL
            async let colorTask = ArtworkDominantColor.extract(from: colorURL)
            if let remote = remotePlaylistToFetch, tracks.isEmpty {
                isLoading = true
                tracks = await AggregatedSearchService.fetchNetEasePlaylistTracks(playlistID: remote.remoteID)
                isLoading = false
            }
            if let extracted = await colorTask {
                withAnimation(.easeInOut(duration: 0.3)) {
                    dominantColor = extracted
                }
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

// MARK: - Dominant Color Extractor for Full-Bleed Playlist Gradient Header

enum ArtworkDominantColor {
    static func extract(from url: URL?) async -> Color? {
        guard let url, let uiImage = await ArtworkImageCache.shared.image(for: url),
              let ciImage = CIImage(image: uiImage) else {
            return nil
        }
        let extent = ciImage.extent
        let filter = CIFilter(name: "CIAreaAverage", parameters: [
            kCIInputImageKey: ciImage,
            kCIInputExtentKey: CIVector(cgRect: extent)
        ])
        guard let output = filter?.outputImage else { return nil }
        var bitmap = [UInt8](repeating: 0, count: 4)
        let ctx = CIContext(options: [.workingColorSpace: kCFNull as Any])
        ctx.render(
            output,
            toBitmap: &bitmap,
            rowBytes: 4,
            bounds: CGRect(x: 0, y: 0, width: 1, height: 1),
            format: .RGBA8,
            colorSpace: nil
        )
        let r = Double(bitmap[0]) / 255.0
        let g = Double(bitmap[1]) / 255.0
        let b = Double(bitmap[2]) / 255.0
        // Slightly lift very dark colors so the header gradient stays rich and visible.
        let lum = 0.2126 * r + 0.7152 * g + 0.0722 * b
        let boost = lum < 0.22 ? 1.45 : (lum > 0.78 ? 0.76 : 1.0)
        return Color(
            red: min(max(r * boost, 0.10), 0.85),
            green: min(max(g * boost, 0.12), 0.85),
            blue: min(max(b * boost, 0.16), 0.88)
        )
    }
}

// MARK: - Spotify-Inspired Immersive Playlist Detail View (Full-Bleed Dynamic Gradient + Individual Track Artworks)

struct SpotifyPlaylistDetailView: View {
    let playlist: SpotifyPlaylist
    var subtitleHint: String = ""

    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var spotify: SpotifyService

    @State private var tracks: [Track] = []
    @State private var isLoading = true
    @State private var dominantColor: Color = Color(red: 0.24, green: 0.34, blue: 0.48)
    @State private var addSheetTrack: Track?
    @State private var isSavedToLibrary = false
    @State private var sortOption: PlaylistSortOption = .defaultOrder
    @State private var showSearchField = false
    @State private var searchText = ""

    private var visibleTracks: [Track] {
        PlaylistTrackHelper.filterAndSort(tracks, query: searchText, sort: sortOption)
    }

    private static let spotifyGreen = Color(red: 0.11, green: 0.73, blue: 0.33)

    private var heroArtworkURL: URL? {
        playlist.artworkURL ?? tracks.first?.artworkURL
    }

    private var artistSummaryText: String {
        let desc = (playlist.description ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !desc.isEmpty { return desc }
        if !subtitleHint.isEmpty { return subtitleHint }
        var seen = Set<String>()
        var names: [String] = []
        for t in tracks {
            let primary = ArtistNormalizer.primaryArtist(from: t.displayArtist)
            if !primary.isEmpty, primary != "未知艺人", seen.insert(primary).inserted {
                names.append(primary)
                if names.count >= 3 { break }
            }
        }
        guard !names.isEmpty else { return "为你打造的精选歌单" }
        return names.joined(separator: "、") + " 等更多曲风"
    }

    private var totalDurationText: String {
        let totalSec = Int(tracks.compactMap { $0.duration }.reduce(0, +))
        let countText = "\(tracks.count) 首歌曲"
        guard totalSec > 60 else { return countText }
        let hours = totalSec / 3600
        let mins = (totalSec % 3600) / 60
        if hours > 0 {
            return "\(countText) · \(hours) 小时 \(mins) 分钟"
        }
        return "\(countText) · \(mins) 分钟"
    }

    private var isPlayingThisPlaylist: Bool {
        guard let cur = player.currentTrack else { return false }
        return tracks.contains(where: { $0.id == cur.id }) && player.isPlaying
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                // Full-bleed Spotify-style gradient header fading smoothly into system background
                ZStack(alignment: .top) {
                    LinearGradient(
                        stops: [
                            .init(color: dominantColor.opacity(0.88), location: 0.0),
                            .init(color: dominantColor.opacity(0.45), location: 0.55),
                            .init(color: Color(.systemBackground), location: 1.0)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .ignoresSafeArea(edges: .top)

                    VStack(alignment: .leading, spacing: 14) {
                        HStack {
                            Spacer()
                            ArtworkView(url: heroArtworkURL, size: 228, cornerRadius: 10)
                                .shadow(color: .black.opacity(0.42), radius: 22, y: 12)
                            Spacer()
                        }
                        .padding(.top, 12)

                        VStack(alignment: .leading, spacing: 6) {
                            Text(playlist.name)
                                .font(.title2.bold())
                                .foregroundStyle(.primary)
                                .lineLimit(2)

                            Text(artistSummaryText)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)

                            HStack(spacing: 6) {
                                Image(systemName: "waveform.circle.fill")
                                    .font(.subheadline)
                                    .foregroundStyle(Self.spotifyGreen)
                                Text("为你打造")
                                    .font(.caption.weight(.bold))
                                    .foregroundStyle(.primary)
                                if !tracks.isEmpty {
                                    Text("·")
                                        .foregroundStyle(.secondary)
                                    Text(totalDurationText)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .padding(.top, 2)
                        }

                        // Spotify-style Action Bar (Save / Refresh / Menu on left, Shuffle + Big Green Play on right)
                        HStack(spacing: 18) {
                            Button {
                                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                                guard !tracks.isEmpty else { return }
                                library.upsertSyncedPlaylist(id: "sp:\(playlist.id)", name: playlist.name, tracks: tracks)
                                isSavedToLibrary = true
                                GlassToastCenter.shared.show(
                                    icon: "checkmark.circle.fill",
                                    title: "已保存到资料库歌单",
                                    subtitle: playlist.name
                                )
                            } label: {
                                Image(systemName: isSavedToLibrary ? "checkmark.circle.fill" : "plus.circle")
                                    .font(.system(size: 24, weight: .regular))
                                    .foregroundStyle(isSavedToLibrary ? Self.spotifyGreen : .secondary)
                            }
                            .disabled(tracks.isEmpty)

                            Button {
                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                Task { await loadTracks(force: true) }
                            } label: {
                                Image(systemName: "arrow.clockwise.circle")
                                    .font(.system(size: 24, weight: .regular))
                                    .foregroundStyle(.secondary)
                            }
                            .disabled(isLoading)

                            Menu {
                                Button {
                                    guard !tracks.isEmpty else { return }
                                    library.upsertSyncedPlaylist(id: "sp:\(playlist.id)", name: playlist.name, tracks: tracks)
                                    isSavedToLibrary = true
                                } label: {
                                    Label("保存到资料库歌单", systemImage: "plus.rectangle.on.folder")
                                }
                                Button {
                                    Task { await loadTracks(force: true) }
                                } label: {
                                    Label("重新拉取曲目与封面", systemImage: "arrow.clockwise")
                                }
                            } label: {
                                Image(systemName: "ellipsis")
                                    .font(.system(size: 20, weight: .semibold))
                                    .foregroundStyle(.secondary)
                                    .frame(width: 28, height: 28)
                            }

                            Spacer()

                            Button {
                                guard !tracks.isEmpty else { return }
                                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                                player.setShuffle(true)
                                let spread = ShuffleEngine.spreadTracks(tracks)
                                if let first = spread.first {
                                    Task { await player.play(track: first, in: spread) }
                                }
                            } label: {
                                Image(systemName: "shuffle")
                                    .font(.system(size: 20, weight: .semibold))
                                    .foregroundStyle(player.shuffleEnabled ? Self.spotifyGreen : .secondary)
                                    .frame(width: 36, height: 36)
                            }
                            .disabled(tracks.isEmpty)

                            Button {
                                guard let first = tracks.first else { return }
                                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                                if isPlayingThisPlaylist {
                                    player.playPause()
                                } else {
                                    player.setShuffle(false)
                                    Task { await player.play(track: first, in: tracks) }
                                }
                            } label: {
                                Image(systemName: isPlayingThisPlaylist ? "pause.fill" : "play.fill")
                                    .font(.system(size: 22, weight: .bold))
                                    .foregroundStyle(.black)
                                    .frame(width: 52, height: 52)
                                    .background(Self.spotifyGreen, in: Circle())
                                    .shadow(color: Self.spotifyGreen.opacity(0.35), radius: 10, y: 4)
                            }
                            .buttonStyle(ScalePressButtonStyle(scale: 0.92))
                            .disabled(tracks.isEmpty)
                        }
                        .padding(.top, 4)
                        .padding(.bottom, 6)

                        // Spotify-style Quick Capsule Row (Search / Sort / Save)
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 10) {
                                Button {
                                    withAnimation(.easeInOut(duration: 0.2)) {
                                        showSearchField.toggle()
                                        if !showSearchField { searchText = "" }
                                    }
                                } label: {
                                    Label(showSearchField ? "收起搜索" : "搜索", systemImage: "magnifyingglass")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(showSearchField ? Self.spotifyGreen : .primary)
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 7)
                                        .background(Color(.secondarySystemGroupedBackground).opacity(0.9), in: Capsule())
                                }

                                Menu {
                                    ForEach(PlaylistSortOption.allCases) { opt in
                                        Button {
                                            sortOption = opt
                                        } label: {
                                            Label(opt.rawValue, systemImage: sortOption == opt ? "checkmark" : "arrow.up.arrow.down")
                                        }
                                    }
                                } label: {
                                    Label(sortOption == .defaultOrder ? "排序" : sortOption.rawValue, systemImage: "arrow.up.arrow.down")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(sortOption == .defaultOrder ? .primary : Self.spotifyGreen)
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 7)
                                        .background(Color(.secondarySystemGroupedBackground).opacity(0.9), in: Capsule())
                                }

                                Button {
                                    guard !tracks.isEmpty else { return }
                                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                                    library.upsertSyncedPlaylist(id: "sp:\(playlist.id)", name: playlist.name, tracks: tracks)
                                    isSavedToLibrary = true
                                    GlassToastCenter.shared.show(icon: "checkmark.circle.fill", title: "已同步到资料库", subtitle: playlist.name, tint: Self.spotifyGreen)
                                } label: {
                                    Label(isSavedToLibrary ? "已保存" : "保存歌单", systemImage: isSavedToLibrary ? "checkmark.circle.fill" : "plus")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(isSavedToLibrary ? Self.spotifyGreen : .primary)
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 7)
                                        .background(Color(.secondarySystemGroupedBackground).opacity(0.9), in: Capsule())
                                }
                                .disabled(tracks.isEmpty)
                            }
                        }

                        if showSearchField {
                            HStack(spacing: 8) {
                                Image(systemName: "magnifyingglass")
                                    .foregroundStyle(.secondary)
                                TextField("在歌单中搜索歌曲或艺人", text: $searchText)
                                    .textFieldStyle(.plain)
                                    .font(.subheadline)
                                if !searchText.isEmpty {
                                    Button { searchText = "" } label: {
                                        Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                                    }
                                }
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.bottom, 10)
                }

                // Track List
                if isLoading && tracks.isEmpty {
                    VStack(spacing: 12) {
                        ProgressView()
                        Text("正在加载歌单曲目与高清封面…")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 52)
                } else if visibleTracks.isEmpty {
                    ContentUnavailableView(
                        searchText.isEmpty ? "暂未获取到歌单歌曲" : "没有匹配的歌曲",
                        systemImage: "music.note.list",
                        description: Text(searchText.isEmpty ? "请确认网络可访问 Spotify 或下拉重试。" : "换个关键词试试。")
                    )
                    .padding(.vertical, 40)
                } else {
                    LazyVStack(spacing: 0) {
                        ForEach(visibleTracks) { track in
                            let isActive = player.currentTrack?.id == track.id
                            let isLiked = library.isLiked(track)
                            HStack(spacing: 12) {
                                Button {
                                    Task { await player.play(track: track, in: visibleTracks) }
                                } label: {
                                    HStack(spacing: 12) {
                                        ArtworkView(url: track.artworkURL, size: 50, cornerRadius: 6)
                                        VStack(alignment: .leading, spacing: 3) {
                                            HStack(spacing: 5) {
                                                if isActive {
                                                    Image(systemName: "waveform")
                                                        .font(.caption2.bold())
                                                        .foregroundStyle(Self.spotifyGreen)
                                                }
                                                Text(track.displayTitle)
                                                    .font(.body.weight(isActive ? .semibold : .medium))
                                                    .foregroundStyle(isActive ? Self.spotifyGreen : .primary)
                                                    .lineLimit(1)
                                            }
                                            Text(track.displayArtist)
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                                .lineLimit(1)
                                        }
                                        Spacer(minLength: 6)
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)

                                // Inline Spotify green check / quick-like button
                                Button {
                                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                    library.toggleLike(track)
                                    GlassToastCenter.shared.show(
                                        icon: isLiked ? "heart.slash.fill" : "checkmark.circle.fill",
                                        title: isLiked ? "已取消喜欢" : "已添加到喜欢",
                                        subtitle: track.displayTitle,
                                        tint: Self.spotifyGreen
                                    )
                                } label: {
                                    Image(systemName: isLiked ? "checkmark.circle.fill" : "plus.circle")
                                        .font(.system(size: 18))
                                        .foregroundStyle(isLiked ? Self.spotifyGreen : .secondary.opacity(0.65))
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
                            .contextMenu {
                                TrackMenuButtons(track: track) {
                                    addSheetTrack = track
                                }
                            }
                        }
                    }
                    .padding(.top, 4)
                }
            }
            .padding(.bottom, 120)
        }
        .navigationBarTitleDisplayMode(.inline)
        .refreshable {
            await loadTracks(force: true)
        }
        .sheet(item: $addSheetTrack) { track in
            AddToPlaylistSheet(track: track)
        }
        .task(id: playlist.id) {
            isSavedToLibrary = library.playlists.contains(where: { $0.id == "sp:\(playlist.id)" })
            async let colorTask = ArtworkDominantColor.extract(from: playlist.artworkURL)
            async let tracksTask: Void = loadTracks(force: false)
            if let extracted = await colorTask {
                withAnimation(.easeInOut(duration: 0.3)) {
                    dominantColor = extracted
                }
            }
            await tracksTask
        }
    }

    private func loadTracks(force: Bool) async {
        if !force && !tracks.isEmpty { return }
        isLoading = true
        let fetched = await spotify.fetchPlaylistTracks(playlist.id)
        if !Task.isCancelled {
            tracks = fetched
            isLoading = false
        }
    }
}
