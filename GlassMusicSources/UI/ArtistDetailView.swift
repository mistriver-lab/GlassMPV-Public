import SwiftUI

// MARK: - 1:1 Apple Music Artist Detail Page

struct ArtistNavTarget: Identifiable, Hashable {
    var id: String { name }
    let name: String
}

struct ArtistDetailView: View {
    let artistName: String

    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var spotify: SpotifyService
    @EnvironmentObject private var homeLayout: HomeLayoutStore

    @State private var profile: ArtistProfileData?
    @State private var isLoading = true
    @State private var sourceNotice: String?
    @State private var addSheetTrack: Track?
    @State private var showAllTopTracks = false

    private var normalizedName: String {
        ArtistNormalizer.normalizeSingle(artistName)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                heroHeader

                if let notice = sourceNotice {
                    Text(notice)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 20)
                }

                if isLoading && profile == nil {
                    VStack(spacing: 12) {
                        ProgressView()
                        Text("正在加载 \(normalizedName) 的作品集…")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 48)
                } else if let profile {
                    if let latest = profile.latestRelease {
                        latestReleaseSection(latest)
                    }

                    if !profile.topTracks.isEmpty {
                        topSongsSection(profile.topTracks)
                    }

                    if !profile.albums.isEmpty {
                        albumShelfSection(title: "专辑", albums: profile.albums)
                    }

                    if !profile.singlesAndEPs.isEmpty {
                        albumShelfSection(title: "单曲与 EP", albums: profile.singlesAndEPs)
                    }

                    if !profile.similarArtists.isEmpty {
                        similarArtistsSection(profile.similarArtists)
                    }

                    if profile.topTracks.isEmpty && profile.albums.isEmpty {
                        ContentUnavailableView(
                            "暂无更多作品",
                            systemImage: "music.mic",
                            description: Text("未检索到 \(normalizedName) 的在线曲库，请检查网络后下拉重试。")
                        )
                        .padding(.top, 24)
                    }
                }
            }
            .padding(.bottom, 110)
        }
        .ignoresSafeArea(edges: .top)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Menu {
                    Picker("数据来源", selection: $homeLayout.artistProfileSource) {
                        ForEach(ArtistProfileSource.allCases) { source in
                            Text(source.shortLabel).tag(source)
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(homeLayout.artistProfileSource.shortLabel)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.primary)
                        Image(systemName: "chevron.down")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(.ultraThinMaterial, in: Capsule())
                }

                Menu {
                    if let tracks = profile?.topTracks, !tracks.isEmpty {
                        Button {
                            Task { await player.play(track: tracks[0], in: tracks) }
                        } label: {
                            Label("播放热门歌曲", systemImage: "play.fill")
                        }
                        Button {
                            player.setShuffle(true)
                            let shuffled = ShuffleEngine.spreadTracks(tracks)
                            if let first = shuffled.first {
                                Task { await player.play(track: first, in: shuffled) }
                            }
                        } label: {
                            Label("随机播放", systemImage: "shuffle")
                        }
                    }
                    Divider()
                    Button(role: .destructive) {
                        library.toggleBlacklistArtist(normalizedName)
                    } label: {
                        Label(
                            library.isArtistBlacklisted(normalizedName) ? "取消拉黑此艺人" : "不再推荐此艺人",
                            systemImage: "hand.raised"
                        )
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.primary)
                        .frame(width: 32, height: 32)
                        .background(.ultraThinMaterial, in: Circle())
                }
            }
        }
        .sheet(item: $addSheetTrack) { track in
            AddToPlaylistSheet(track: track)
        }
        .task(id: "\(normalizedName)|\(homeLayout.artistProfileSource.rawValue)") {
            await loadProfile()
        }
    }

    private func loadProfile() async {
        isLoading = true
        sourceNotice = nil
        switch homeLayout.artistProfileSource {
        case .spotify:
            if spotify.isLoggedIn, let sp = await spotify.fetchArtistProfile(name: normalizedName) {
                profile = sp
            } else {
                sourceNotice = spotify.isLoggedIn
                    ? "Spotify 未检索到该艺人，已自动回退至 Apple Music 美区"
                    : "未登录 Spotify，当前以 Apple Music 美区展示（登录后自动切换为 Spotify 歌手主页）"
                profile = await AggregatedSearchService.fetchAppleMusicUSArtistProfile(name: normalizedName)
            }
        case .appleMusicUS:
            profile = await AggregatedSearchService.fetchAppleMusicUSArtistProfile(name: normalizedName)
        case .aggregated:
            async let aggTask = AggregatedSearchService.fetchArtistProfile(name: normalizedName)
            let spProfile: ArtistProfileData? = spotify.isLoggedIn
                ? await spotify.fetchArtistProfile(name: normalizedName)
                : nil
            var merged = await aggTask
            if let sp = spProfile {
                if merged.artworkURL == nil { merged.artworkURL = sp.artworkURL }
                if (merged.bio ?? "").isEmpty { merged.bio = sp.bio }
                var seenTrackKeys = Set(merged.topTracks.map { "\($0.title.lowercased())|\($0.artist.lowercased())" })
                for t in sp.topTracks {
                    let key = "\(t.title.lowercased())|\(t.artist.lowercased())"
                    if seenTrackKeys.insert(key).inserted {
                        merged.topTracks.append(t)
                    }
                }
                var seenAlbums = Set((merged.albums + merged.singlesAndEPs).map { $0.name.lowercased() })
                for alb in sp.albums where seenAlbums.insert(alb.name.lowercased()).inserted {
                    merged.albums.append(alb)
                }
                for single in sp.singlesAndEPs where seenAlbums.insert(single.name.lowercased()).inserted {
                    merged.singlesAndEPs.append(single)
                }
                if merged.similarArtists.isEmpty {
                    merged.similarArtists = sp.similarArtists
                }
            }
            profile = merged
        }
        isLoading = false
    }

    // MARK: - Stretchy Apple Music Hero Header

    private var heroHeader: some View {
        GeometryReader { geo in
            let minY = geo.frame(in: .global).minY
            let height = max(320, 320 + max(0, minY))
            ZStack(alignment: .bottomLeading) {
                if let url = profile?.artworkURL {
                    ArtworkView(url: url, size: max(geo.size.width, height), cornerRadius: 0)
                        .frame(width: geo.size.width, height: height)
                        .clipped()
                } else {
                    LinearGradient(
                        colors: [Color.appleMusicPink.opacity(0.65), Color(red: 0.10, green: 0.09, blue: 0.14)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                    .frame(width: geo.size.width, height: height)
                }

                LinearGradient(
                    colors: [.clear, Color.black.opacity(0.22), Color.black.opacity(0.84)],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .frame(width: geo.size.width, height: height)

                HStack(alignment: .bottom, spacing: 14) {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(normalizedName)
                            .font(.system(size: 34, weight: .bold))
                            .foregroundStyle(.white)
                            .lineLimit(2)
                        if let bio = profile?.bio, !bio.isEmpty {
                            Text(bio)
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.white.opacity(0.82))
                                .lineLimit(1)
                        } else if let count = profile?.topTracks.count, count > 0 {
                            Text("\(count) 首热门曲目 · \((profile?.albums.count ?? 0) + (profile?.singlesAndEPs.count ?? 0)) 张专辑与单曲")
                                .font(.caption)
                                .foregroundStyle(.white.opacity(0.76))
                        }
                    }
                    Spacer()
                    if let tracks = profile?.topTracks, let first = tracks.first {
                        HStack(spacing: 10) {
                            Button {
                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                player.setShuffle(true)
                                let shuffled = ShuffleEngine.spreadTracks(tracks)
                                if let pick = shuffled.first {
                                    Task { await player.play(track: pick, in: shuffled) }
                                }
                            } label: {
                                Image(systemName: "shuffle")
                                    .font(.system(size: 15, weight: .semibold))
                                    .foregroundStyle(.white)
                                    .frame(width: 42, height: 42)
                                    .background(.ultraThinMaterial, in: Circle())
                            }
                            .buttonStyle(ScalePressButtonStyle())

                            Button {
                                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                                Task { await player.play(track: first, in: tracks) }
                            } label: {
                                Image(systemName: "play.fill")
                                    .font(.system(size: 18, weight: .bold))
                                    .foregroundStyle(.white)
                                    .frame(width: 48, height: 48)
                                    .background(Color.appleMusicPink, in: Circle())
                                    .shadow(color: Color.appleMusicPink.opacity(0.45), radius: 10, y: 4)
                            }
                            .buttonStyle(ScalePressButtonStyle())
                        }
                    }
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 20)
            }
            .offset(y: minY > 0 ? -minY : 0)
        }
        .frame(height: 320)
    }

    // MARK: - Latest Release

    private func latestReleaseSection(_ album: PublicAlbum) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("最新发布")
                .font(.title3.bold())
                .padding(.horizontal, 20)

            NavigationLink {
                AppleMusicAlbumDetailView(album: album)
            } label: {
                HStack(spacing: 14) {
                    ArtworkView(url: album.artworkURL, size: 88, cornerRadius: 12)
                        .shadow(color: .black.opacity(0.18), radius: 8, y: 4)
                    VStack(alignment: .leading, spacing: 5) {
                        Text("精选发行")
                            .font(.caption.bold())
                            .foregroundStyle(Color.appleMusicPink)
                        Text(album.name)
                            .font(.headline)
                            .foregroundStyle(.primary)
                            .lineLimit(2)
                        Text(album.trackCount > 0 ? "\(album.trackCount) 首歌曲" : album.artist)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.caption.bold())
                        .foregroundStyle(.tertiary)
                }
                .padding(14)
                .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .padding(.horizontal, 20)
            }
            .buttonStyle(ScalePressButtonStyle())
        }
    }

    // MARK: - Top Songs (Apple Music 3-row horizontal pages or expandable list)

    private func topSongsSection(_ tracks: [Track]) -> some View {
        let visible = showAllTopTracks ? tracks : Array(tracks.prefix(8))
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("热门歌曲")
                    .font(.title3.bold())
                Spacer()
                if tracks.count > 8 {
                    Button(showAllTopTracks ? "收起" : "查看全部") {
                        withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) {
                            showAllTopTracks.toggle()
                        }
                    }
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color.appleMusicPink)
                }
            }
            .padding(.horizontal, 20)

            LazyVStack(spacing: 0) {
                ForEach(visible) { track in
                    HStack(spacing: 12) {
                        Button {
                            Task { await player.play(track: track, in: tracks) }
                        } label: {
                            HStack(spacing: 12) {
                                ArtworkView(url: track.artworkURL, size: 48, cornerRadius: 8)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(track.displayTitle)
                                        .font(.body.weight(.medium))
                                        .foregroundStyle(player.currentTrack?.id == track.id ? Color.appleMusicPink : .primary)
                                        .lineLimit(1)
                                    Text(track.album.isEmpty ? track.displayArtist : track.album)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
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

    // MARK: - Albums / Singles & EPs Shelf

    private func albumShelfSection(title: String, albums: [PublicAlbum]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title)
                .font(.title3.bold())
                .padding(.horizontal, 20)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 14) {
                    ForEach(albums) { album in
                        NavigationLink {
                            AppleMusicAlbumDetailView(album: album)
                        } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                ArtworkView(url: album.artworkURL, size: 152, cornerRadius: 12)
                                    .shadow(color: .black.opacity(0.14), radius: 6, y: 3)
                                Text(album.name)
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                Text(album.trackCount > 0 ? "\(album.trackCount) 首歌曲" : album.artist)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            .frame(width: 152)
                        }
                        .buttonStyle(ScalePressButtonStyle())
                    }
                }
                .padding(.horizontal, 20)
            }
        }
    }

    // MARK: - Similar Artists (Drill-down NavigationLink)

    private func similarArtistsSection(_ artists: [AggregatedArtist]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("相似艺人")
                .font(.title3.bold())
                .padding(.horizontal, 20)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 16) {
                    ForEach(artists) { artist in
                        NavigationLink {
                            ArtistDetailView(artistName: artist.name)
                        } label: {
                            VStack(spacing: 8) {
                                ArtworkView(url: artist.artworkURL, size: 96, cornerRadius: 48)
                                    .clipShape(Circle())
                                    .shadow(color: .black.opacity(0.14), radius: 6, y: 3)
                                Text(artist.name)
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                    .frame(width: 96)
                            }
                        }
                        .buttonStyle(ScalePressButtonStyle())
                    }
                }
                .padding(.horizontal, 20)
            }
        }
    }
}
