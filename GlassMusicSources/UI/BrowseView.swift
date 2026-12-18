import SwiftUI

// MARK: - 1:1 Apple Music Discover / New View (Hero Carousel + Categories + Charts + Artists)

struct BrowseView: View {
    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var plugins: PluginManager
    @EnvironmentObject private var homeLayout: HomeLayoutStore

    @State private var chartTracks: [Track] = []
    @State private var featuredPlaylists: [AggregatedPlaylist] = []
    @State private var isLoading = false
    @State private var addSheetTrack: Track?

    private let categoryColumns = [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)]

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 28) {
                    sourceSelectorStrip
                    heroBannerCarousel
                    chartsSection
                    categoriesSection
                    artistsSection
                }
                .padding(.top, 6)
                .padding(.bottom, 110)
            }
            .navigationTitle("新发现")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    NavigationLink {
                        PluginsCenterView()
                    } label: {
                        Image(systemName: "person.crop.circle.fill")
                            .font(.title2)
                            .foregroundStyle(Color.appleMusicPink)
                    }
                }
            }
            .refreshable {
                await loadDiscovery(force: true)
            }
            .task {
                if chartTracks.isEmpty {
                    await loadDiscovery(force: false)
                }
            }
            .onChange(of: homeLayout.recommendationSource) { _, _ in
                Task { await loadDiscovery(force: true) }
            }
            .sheet(item: $addSheetTrack) { track in
                AddToPlaylistSheet(track: track)
            }
        }
    }

    // MARK: - Unified Content Source Strip (Ends multi-platform confusion)

    private var sourceSelectorStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(HomeRecommendationSource.allCases) { source in
                    let isSelected = homeLayout.recommendationSource == source
                    Button {
                        withAnimation(.spring(response: 0.3, dampingFraction: 0.82)) {
                            homeLayout.recommendationSource = source
                        }
                    } label: {
                        Text(source.shortLabel)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(isSelected ? Color.white : Color.primary)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 7)
                            .liquidGlassCapsule(selected: isSelected)
                    }
                    .buttonStyle(ScalePressButtonStyle())
                }
            }
            .padding(.horizontal, 16)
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
                                Text("编辑精选 · \(homeLayout.recommendationSource.shortLabel)")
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
                                        Image(systemName: "play.circle.fill")
                                            .font(.title2)
                                            .foregroundStyle(.white)
                                    }
                                    .padding(14)
                                }
                                .frame(width: 310, height: 186)
                                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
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
            .padding(.horizontal, 16)
        }
    }

    // MARK: - Top Charts (with full secondary menu & clickable artist)

    private var chartsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("热门排行榜 · \(homeLayout.recommendationSource.shortLabel)")
                    .font(.title3.bold())
                Spacer()
                if isLoading {
                    ProgressView().controlSize(.small)
                } else if let first = chartTracks.first {
                    Button {
                        Task { await player.play(track: first, in: chartTracks) }
                    } label: {
                        Label("全部播放", systemImage: "play.fill")
                            .font(.caption.bold())
                            .foregroundStyle(Color.appleMusicPink)
                    }
                }
            }
            .padding(.horizontal, 16)

            if chartTracks.isEmpty && !isLoading {
                Text("下拉刷新以获取最新榜单")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 16)
            } else {
                LazyVStack(spacing: 0) {
                    ForEach(Array(chartTracks.prefix(15).enumerated()), id: \.element.id) { index, track in
                        HStack(spacing: 12) {
                            Button {
                                Task { await player.play(track: track, in: chartTracks) }
                            } label: {
                                HStack(spacing: 12) {
                                    Text("\(index + 1)")
                                        .font(.subheadline.bold().monospacedDigit())
                                        .foregroundStyle(index < 3 ? Color.appleMusicPink : .secondary)
                                        .frame(width: 24, alignment: .trailing)
                                    ArtworkView(url: track.artworkURL, size: 50, cornerRadius: 8)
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
                            } label: {
                                Image(systemName: "ellipsis")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                                    .frame(width: 32, height: 32)
                            }
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 7)
                        .contextMenu {
                            TrackMenuButtons(track: track) {
                                addSheetTrack = track
                            }
                        }
                        Divider().padding(.leading, 90)
                    }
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
            .padding(.horizontal, 16)
        }
    }

    // MARK: - Featured Artists (Direct NavigationLink to ArtistDetailView)

    private var artistsSection: some View {
        let artistSeed: [(String, URL?)] = {
            var seen = Set<String>()
            var out: [(String, URL?)] = []
            for t in chartTracks {
                let primary = ArtistNormalizer.primaryArtist(from: t.displayArtist)
                guard !primary.isEmpty, primary != "未知艺人", seen.insert(primary.lowercased()).inserted else { continue }
                out.append((primary, t.artworkURL))
                if out.count >= 12 { break }
            }
            if out.isEmpty {
                return ["周杰伦", "孙燕姿", "陈奕迅", "林俊杰", "邓紫棋", "告五人"].map { ($0, nil) }
            }
            return out
        }()

        return VStack(alignment: .leading, spacing: 12) {
            Text("人气艺人")
                .font(.title3.bold())
                .padding(.horizontal, 16)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 16) {
                    ForEach(artistSeed, id: \.0) { item in
                        NavigationLink {
                            ArtistDetailView(artistName: item.0)
                        } label: {
                            VStack(spacing: 8) {
                                ArtworkView(url: item.1, size: 96, cornerRadius: 48)
                                    .clipShape(Circle())
                                    .shadow(color: .black.opacity(0.14), radius: 6, y: 3)
                                Text(item.0)
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                    .frame(width: 96)
                            }
                        }
                        .buttonStyle(ScalePressButtonStyle())
                    }
                }
                .padding(.horizontal, 16)
            }
        }
    }

    private func loadDiscovery(force: Bool) async {
        isLoading = true
        defer { isLoading = false }

        let source = homeLayout.recommendationSource
        async let loadedTracks: [Track] = {
            switch source {
            case .netease:
                let list = await NetEaseSyncPlugin.fetchHotChartTracks(limit: 20)
                return list.isEmpty ? await PublicMetadataService.fetchTopCharts(country: "cn", limit: 20) : list
            case .qqMusic:
                let list = await QQMusicSyncPlugin.fetchHotChartTracks(limit: 20)
                return list.isEmpty ? await PublicMetadataService.fetchTopCharts(country: "cn", limit: 20) : list
            case .spotify:
                let list = await PublicMetadataService.fetchTopCharts(country: "us", limit: 20)
                return list.isEmpty ? await PublicMetadataService.fetchTopCharts(country: "cn", limit: 20) : list
            case .youtube:
                let list = await YouTubeSyncPlugin.fetchTrendingMusicTracks(limit: 20)
                return list.isEmpty ? await PublicMetadataService.fetchTopCharts(country: "cn", limit: 20) : list
            case .apple:
                return await PublicMetadataService.fetchTopCharts(country: plugins.appleMusicCountry, limit: 20)
            }
        }()

        let bannerQuery: String = {
            switch source {
            case .spotify: return "Spotify 欧美 热门"
            case .netease: return "华语 精选 热歌"
            case .qqMusic: return "流行 金曲 榜单"
            case .youtube: return "潮流 热门单曲"
            case .apple: return "精选 歌单 流行"
            }
        }()
        async let banners = AggregatedSearchService.searchAll(query: bannerQuery)

        let (tracks, bannerRes) = await (loadedTracks, banners)
        withAnimation(.easeInOut(duration: 0.25)) {
            chartTracks = tracks
            featuredPlaylists = bannerRes.playlists
        }
    }
}
