import SwiftUI

// MARK: - 1:1 Apple Music Discover / New View (Hero Carousel + Categories + Charts + Artists)

struct BrowseView: View {
    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var plugins: PluginManager
    @EnvironmentObject private var homeLayout: HomeLayoutStore

    @State private var newReleaseTracks: [Track] = []
    @State private var globalChartCards: [(title: String, subtitle: String, tracks: [Track])] = []
    @State private var featuredPlaylists: [AggregatedPlaylist] = []
    @State private var isLoading = false
    @State private var addSheetTrack: Track?

    private let categoryColumns = [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)]

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 28) {
                    heroBannerCarousel
                    newReleasesSection
                    categoriesSection
                    globalChartsGridSection
                }
                .padding(.top, 6)
                .padding(.bottom, 110)
            }
            .navigationTitle("新发现")
            .refreshable {
                await loadDiscovery(force: true)
            }
            .task {
                if newReleaseTracks.isEmpty {
                    await loadDiscovery(force: false)
                }
            }
            .sheet(item: $addSheetTrack) { track in
                AddToPlaylistSheet(track: track)
            }
        }
    }

    // MARK: - Apple Music Full-Width Featured Hero Carousel (matching Screenshot 3)

    private var heroBannerCarousel: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 14) {
                if !featuredPlaylists.isEmpty {
                    ForEach(featuredPlaylists.prefix(6)) { pl in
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
                                Text("编辑推荐歌单")
                                    .font(.caption.bold())
                                    .foregroundStyle(.secondary)
                                Text(pl.name)
                                    .font(.headline.bold())
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                ZStack(alignment: .bottomLeading) {
                                    ArtworkView(url: pl.artworkURL, size: 310, cornerRadius: 16)
                                        .frame(width: 310, height: 186)
                                        .clipped()
                                    LinearGradient(
                                        colors: [.clear, .black.opacity(0.62)],
                                        startPoint: .center,
                                        endPoint: .bottom
                                    )
                                    HStack {
                                        Text(pl.creator)
                                            .font(.caption.weight(.medium))
                                            .foregroundStyle(.white.opacity(0.9))
                                            .lineLimit(1)
                                        Spacer()
                                        Image(systemName: "play.fill")
                                            .font(.system(size: 13, weight: .bold))
                                            .foregroundStyle(.white)
                                            .frame(width: 32, height: 32)
                                            .background(.ultraThinMaterial, in: Circle())
                                    }
                                    .padding(14)
                                }
                                .frame(width: 310, height: 186)
                                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                                        .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.6)
                                )
                                .shadow(color: .black.opacity(0.16), radius: 10, y: 5)
                            }
                            .frame(width: 310)
                        }
                        .buttonStyle(ScalePressButtonStyle())
                    }
                } else {
                    ForEach(MusicCatalogCategories.all.prefix(4)) { cat in
                        NavigationLink {
                            AppleMusicGenreDetailView(category: cat)
                        } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                Text("精选频道")
                                    .font(.caption.bold())
                                    .foregroundStyle(.secondary)
                                Text(cat.title)
                                    .font(.headline.bold())
                                    .foregroundStyle(.primary)
                                ZStack(alignment: .bottomLeading) {
                                    LinearGradient(colors: cat.colors, startPoint: .topLeading, endPoint: .bottomTrailing)
                                    Image(systemName: cat.icon)
                                        .font(.system(size: 72, weight: .bold))
                                        .foregroundStyle(.white.opacity(0.2))
                                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
                                        .padding(.trailing, 24)
                                    Text(cat.subtitle)
                                        .font(.subheadline.weight(.medium))
                                        .foregroundStyle(.white.opacity(0.92))
                                        .padding(16)
                                }
                                .frame(width: 310, height: 186)
                                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                            }
                            .frame(width: 310)
                        }
                        .buttonStyle(ScalePressButtonStyle())
                    }
                }
            }
            .padding(.horizontal, 20)
        }
    }

    // MARK: - New Releases (Distinct from Home personal feed)

    private var newReleasesSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("最新发行")
                    .font(.title3.bold())
                Spacer()
                if isLoading {
                    ProgressView().controlSize(.small)
                } else if let first = newReleaseTracks.first {
                    Button {
                        Task { await player.play(track: first, in: newReleaseTracks) }
                    } label: {
                        Label("全部播放", systemImage: "play.fill")
                            .font(.caption.bold())
                            .foregroundStyle(Color.appleMusicPink)
                    }
                }
            }
            .padding(.horizontal, 16)

            if newReleaseTracks.isEmpty && !isLoading {
                Text("下拉刷新获取最新发行单曲")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 16)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHGrid(rows: [GridItem(.fixed(64)), GridItem(.fixed(64)), GridItem(.fixed(64))], spacing: 12) {
                        ForEach(newReleaseTracks.prefix(15)) { track in
                            HStack(spacing: 12) {
                                Button {
                                    Task { await player.play(track: track, in: newReleaseTracks) }
                                } label: {
                                    HStack(spacing: 12) {
                                        ArtworkView(url: track.artworkURL, size: 52, cornerRadius: 8)
                                        VStack(alignment: .leading, spacing: 3) {
                                            Text(track.displayTitle)
                                                .font(.subheadline.weight(.semibold))
                                                .foregroundStyle(player.currentTrack?.id == track.id ? Color.nowPlayingAccent : .primary)
                                                .lineLimit(1)
                                            Text(track.displayArtist)
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                                .lineLimit(1)
                                        }
                                        Spacer(minLength: 4)
                                    }
                                    .frame(width: 248, alignment: .leading)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)

                                Menu {
                                    TrackMenuButtons(track: track) {
                                        addSheetTrack = track
                                    }
                                } label: {
                                    Image(systemName: "ellipsis")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .frame(width: 28, height: 28)
                                }
                            }
                            .contextMenu {
                                TrackMenuButtons(track: track) {
                                    addSheetTrack = track
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 16)
                }
            }
        }
    }

    // MARK: - Categories Grid (Pushes native AppleMusicGenreDetailView)

    private var categoriesSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("流派与心情")
                .font(.title3.bold())
                .padding(.horizontal, 16)

            LazyVGrid(columns: categoryColumns, spacing: 12) {
                ForEach(MusicCatalogCategories.all) { category in
                    NavigationLink {
                        AppleMusicGenreDetailView(category: category)
                    } label: {
                        ZStack(alignment: .bottomLeading) {
                            LinearGradient(colors: category.colors, startPoint: .topLeading, endPoint: .bottomTrailing)
                            Image(systemName: category.icon)
                                .font(.system(size: 46, weight: .bold))
                                .foregroundStyle(.white.opacity(0.20))
                                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                                .padding(12)
                            Text(category.title)
                                .font(.headline.bold())
                                .foregroundStyle(.white)
                                .padding(14)
                        }
                        .frame(height: 92)
                        .clipShape(RoundedRectangle(cornerRadius: 15, style: .continuous))
                    }
                    .buttonStyle(ScalePressButtonStyle())
                }
            }
            .padding(.horizontal, 20)
        }
    }

    // MARK: - Global Multi-Region Charts Grid (Tap to open full playlist)

    private var globalChartsGridSection: some View {
        Group {
            if !globalChartCards.isEmpty {
                VStack(alignment: .leading, spacing: 12) {
                    Text("全球排行榜")
                        .font(.title3.bold())
                        .padding(.horizontal, 16)

                    LazyVGrid(columns: categoryColumns, spacing: 14) {
                        ForEach(globalChartCards, id: \.title) { card in
                            NavigationLink {
                                AppleMusicPlaylistDetailView(
                                    playlistID: nil,
                                    title: card.title,
                                    subtitle: card.subtitle,
                                    artworkURL: card.tracks.first?.artworkURL,
                                    initialTracks: card.tracks
                                )
                            } label: {
                                VStack(alignment: .leading, spacing: 6) {
                                    ZStack(alignment: .bottomLeading) {
                                        ArtworkView(url: card.tracks.first?.artworkURL, size: 170, cornerRadius: 14)
                                            .frame(maxWidth: .infinity)
                                            .aspectRatio(1, contentMode: .fit)
                                            .clipped()
                                        LinearGradient(
                                            colors: [.clear, .black.opacity(0.75)],
                                            startPoint: .center,
                                            endPoint: .bottom
                                        )
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(card.title)
                                                .font(.subheadline.bold())
                                                .foregroundStyle(.white)
                                                .lineLimit(1)
                                            Text("\(card.tracks.count) 首曲目")
                                                .font(.caption2)
                                                .foregroundStyle(.white.opacity(0.8))
                                        }
                                        .padding(10)
                                    }
                                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                                }
                            }
                            .buttonStyle(ScalePressButtonStyle())
                        }
                    }
                    .padding(.horizontal, 16)
                }
            }
        }
    }

    private func loadDiscovery(force: Bool) async {
        isLoading = true
        defer { isLoading = false }

        async let neNewPl = NetEaseSyncPlugin.fetchPlaylistTracks(playlistID: "3779629")
        async let cnChart = PublicMetadataService.fetchTopCharts(country: "cn", limit: 20)
        async let usChart = PublicMetadataService.fetchTopCharts(country: "us", limit: 20)
        async let jpChart = PublicMetadataService.fetchTopCharts(country: "jp", limit: 20)
        async let banners = AggregatedSearchService.searchAll(query: "精选 流行 编辑 歌单")

        let (newPl, cn, us, jp, bannerRes) = await (neNewPl, cnChart, usChart, jpChart, banners)
        let fresh = (newPl?.tracks ?? []).isEmpty ? cn : (newPl?.tracks ?? [])

        var cards: [(title: String, subtitle: String, tracks: [Track])] = []
        if !cn.isEmpty { cards.append(("中国大陆 Top 20", "Apple Music 实时热榜", cn)) }
        if !us.isEmpty { cards.append(("欧美流行 Top 20", "Apple Music 美国热榜", us)) }
        if !jp.isEmpty { cards.append(("日本流行 Top 20", "Apple Music 日本热榜", jp)) }
        if let newTracks = newPl?.tracks, !newTracks.isEmpty {
            cards.append(("华语新歌榜", "最新发行单曲", newTracks))
        }

        withAnimation(.easeInOut(duration: 0.25)) {
            newReleaseTracks = Array(fresh.prefix(18))
            globalChartCards = cards
            featuredPlaylists = bannerRes.playlists
        }
    }
}
