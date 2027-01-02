import SwiftUI

// MARK: - 1:1 Apple Music Artist Detail Page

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
    @State private var bioExpanded = false

    private var normalizedName: String {
        TextDisplayConverter.display(ArtistNormalizer.normalizeSingle(artistName))
    }

    private var displayName: String {
        if let resolved = profile?.name, !resolved.isEmpty {
            return TextDisplayConverter.display(resolved)
        }
        return normalizedName
    }

    var body: some View {
        ScrollViewReader { scrollProxy in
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
                    if let latest = profile.albums.first ?? profile.singlesAndEPs.first {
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

                    artistAboutCardSection(profile)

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
        .contentMargins(.top, 0, for: .scrollContent)
        .ignoresSafeArea(edges: .top)
        .overlay(alignment: .bottomTrailing) {
            LocateNowPlayingButton(tracks: profile?.topTracks ?? [], proxy: scrollProxy)
        }
        }
        .progressiveTopEdgeFade(
            .immersive(.black, isDark: true),
            extraTail: 22,
            isImmersiveHero: true
        )
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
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
                        .foregroundStyle(.white)
                        .frame(width: 32, height: 32)
                        .liquidGlassCapsule()
                }
            }
        }
        .sheet(item: $addSheetTrack) { track in
            AddToPlaylistSheet(track: track)
        }
        .refreshable {
            await Task { @MainActor in
                await loadProfile(isRefresh: true)
            }.value
        }
        .animation(.easeInOut(duration: 0.25), value: isLoading)
        .task(id: normalizedName) {
            await loadProfile(isRefresh: false)
        }
    }

    private func loadProfile(isRefresh: Bool = false) async {
        let hadContent = !(profile?.topTracks.isEmpty ?? true)
            || !(profile?.albums.isEmpty ?? true)
            || !(profile?.singlesAndEPs.isEmpty ?? true)
        if !isRefresh || !hadContent {
            isLoading = true
        }
        sourceNotice = nil
        // Resolve cross-script canonical name & aggregate Spotify + NetEase + iTunes so tapping an artist
        // from a track ("Fei Xu") lands on the exact same full profile as searching ("许飞").
        async let aggTask = AggregatedSearchService.fetchArtistProfile(name: normalizedName)
        let spDirectTask: Task<ArtistProfileData?, Never> = Task {
            guard spotify.isLoggedIn else { return nil }
            return await spotify.fetchArtistProfile(name: normalizedName)
        }
        var merged = await aggTask
        var spProfile = await spDirectTask.value
        if spProfile == nil, spotify.isLoggedIn, !merged.name.isEmpty, merged.name.lowercased() != normalizedName.lowercased() {
            spProfile = await spotify.fetchArtistProfile(name: merged.name)
        }
        if let sp = spProfile {
            // Prefer Spotify portrait / bio / similar artists when available, while merging all unique tracks & albums
            // so prolific artists are never artificially capped at 30 tracks.
            if let spArt = sp.artworkURL { merged.artworkURL = spArt }
            if let spBio = sp.bio, !spBio.isEmpty { merged.bio = spBio }
            if !sp.similarArtists.isEmpty { merged.similarArtists = sp.similarArtists }

            var seenTrackKeys = Set<String>()
            var combinedTracks: [Track] = []
            for t in sp.topTracks + merged.topTracks {
                let normTitle = ArtistNormalizer.toSimplifiedChinese(ArtistNormalizer.cleanTitleForSearch(t.title)).lowercased()
                let normArtist = ArtistNormalizer.toSimplifiedChinese(t.artist).lowercased()
                let key = "\(normTitle)|\(normArtist)"
                if seenTrackKeys.insert(key).inserted {
                    combinedTracks.append(t)
                }
            }
            merged.topTracks = combinedTracks

            var albumIndexByKey: [String: Int] = [:]
            var combinedAlbums: [PublicAlbum] = []
            for alb in sp.albums + merged.albums {
                let key = AggregatedSearchService.albumDeduplicationKey(alb.name)
                guard !key.isEmpty else { continue }
                if let existingIdx = albumIndexByKey[key] {
                    if AggregatedSearchService.shouldPreferAlbum(alb, over: combinedAlbums[existingIdx]) {
                        combinedAlbums[existingIdx] = alb
                    }
                } else {
                    albumIndexByKey[key] = combinedAlbums.count
                    combinedAlbums.append(alb)
                }
            }
            merged.albums = combinedAlbums

            // Cross-shelf dedup: never repeat a release in Singles & EPs if it already exists in Albums.
            let fullAlbumKeys = Set(albumIndexByKey.keys)
            var singleIndexByKey: [String: Int] = [:]
            var combinedSingles: [PublicAlbum] = []
            for single in sp.singlesAndEPs + merged.singlesAndEPs {
                let key = AggregatedSearchService.albumDeduplicationKey(single.name)
                guard !key.isEmpty, !fullAlbumKeys.contains(key) else { continue }
                if let existingIdx = singleIndexByKey[key] {
                    if AggregatedSearchService.shouldPreferAlbum(single, over: combinedSingles[existingIdx]) {
                        combinedSingles[existingIdx] = single
                    }
                } else {
                    singleIndexByKey[key] = combinedSingles.count
                    combinedSingles.append(single)
                }
            }
            merged.singlesAndEPs = combinedSingles
        }

        let newHasContent = !merged.topTracks.isEmpty || !merged.albums.isEmpty || !merged.singlesAndEPs.isEmpty
        if Task.isCancelled && hadContent {
            isLoading = false
            return
        }
        if !newHasContent && hadContent {
            sourceNotice = "刷新受限（可能触发接口限流），已保留当前曲库"
            isLoading = false
            return
        }
        profile = merged
        isLoading = false
    }

    // MARK: - Stretchy Apple Music Hero Header

    private var heroHeader: some View {
        GeometryReader { geo in
            let minY = geo.frame(in: .global).minY
            let baseHeight: CGFloat = 360
            // Extend upward well past the status bar / pull-to-refresh bounce so overscroll never exposes a black strip
            let topOvershoot: CGFloat = max(0, minY) + 120
            let bgHeight = baseHeight + topOvershoot
            ZStack(alignment: .bottomLeading) {
                ZStack(alignment: .top) {
                    if let url = profile?.artworkURL {
                        ArtworkView(url: url, size: max(geo.size.width, bgHeight), cornerRadius: 0)
                            .frame(width: geo.size.width, height: bgHeight, alignment: .top)
                            .clipped()
                    } else {
                        LinearGradient(
                            colors: [Color.appleMusicPink.opacity(0.65), Color(red: 0.10, green: 0.09, blue: 0.14)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                        .frame(width: geo.size.width, height: bgHeight)
                    }

                    LinearGradient(
                        colors: [Color.black.opacity(0.28), .clear, Color.black.opacity(0.22), Color.black.opacity(0.86)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .frame(width: geo.size.width, height: bgHeight)
                }
                .frame(width: geo.size.width, height: bgHeight)
                .offset(y: -topOvershoot)

                HStack(alignment: .bottom, spacing: 14) {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(displayName)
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
                                    .background(Color.black.opacity(0.42), in: Circle())
                                    .overlay(Circle().strokeBorder(Color.white.opacity(0.22), lineWidth: 0.7))
                            }
                            .buttonStyle(ScalePressButtonStyle())

                            Button {
                                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                                Task { await player.play(track: first, in: tracks) }
                            } label: {
                                Image(systemName: "play.fill")
                                    .font(.system(size: 18, weight: .bold))
                                    .foregroundStyle(.black)
                                    .frame(width: 48, height: 48)
                                    .background(Color.white, in: Circle())
                            }
                            .buttonStyle(ScalePressButtonStyle())
                        }
                    }
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 20)
            }
            .frame(width: geo.size.width, height: baseHeight, alignment: .bottomLeading)
        }
        .frame(height: 360)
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
                    Button(showAllTopTracks ? "收起" : "查看全部（\(tracks.count) 首）") {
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
                ForEach(Array(visible.enumerated()), id: \.element.id) { idx, track in
                    let isActive = player.currentTrack?.id == track.id
                    HStack(spacing: 12) {
                        Button {
                            Task { await player.play(track: track, in: tracks) }
                        } label: {
                            HStack(spacing: 12) {
                                if isActive {
                                    NowPlayingBars(isPlaying: player.isPlaying)
                                        .frame(width: 22)
                                } else {
                                    Text("\(idx + 1)")
                                        .font(.caption.weight(.semibold).monospacedDigit())
                                        .foregroundStyle(.secondary)
                                        .frame(width: 22, alignment: .center)
                                }
                                ArtworkView(url: track.artworkURL, size: 46, cornerRadius: 7)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(track.displayTitle)
                                        .font(.body.weight(isActive ? .semibold : .medium))
                                        .foregroundStyle(isActive ? Color.nowPlayingAccent : .primary)
                                        .lineLimit(1)
                                    Text(track.album.isEmpty ? track.displayArtist : TextDisplayConverter.display(track.album))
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
                    .background(isActive ? Color.primary.opacity(0.07) : Color.clear)
                    .id(track.id)
                    .contextMenu {
                        TrackMenuButtons(track: track) {
                            addSheetTrack = track
                        }
                    }
                }
            }
        }
    }

    // MARK: - Albums / Singles & EPs Shelf

    private func albumShelfSection(title: String, albums: [PublicAlbum]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(title)
                    .font(.title3.bold())
                Spacer()
                if albums.count > 2 {
                    NavigationLink {
                        ArtistAlbumsGridView(title: "\(normalizedName) · 全部\(title)", albums: albums)
                    } label: {
                        Text("查看全部（\(albums.count)）")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Color.appleMusicPink)
                    }
                }
            }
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

    private func artistAboutCardSection(_ profile: ArtistProfileData) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("关于")
                .font(.title3.bold())
                .padding(.horizontal, 20)

            VStack(alignment: .leading, spacing: 0) {
                ZStack(alignment: .bottomLeading) {
                    if let url = profile.artworkURL {
                        ArtworkView(url: url, size: 220, cornerRadius: 0)
                            .frame(maxWidth: .infinity)
                            .frame(height: 220)
                            .clipped()
                    } else {
                        LinearGradient(
                            colors: [Color.white.opacity(0.14), Color(white: 0.08)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                        .frame(maxWidth: .infinity)
                        .frame(height: 160)
                    }
                    LinearGradient(
                        colors: [.clear, Color.black.opacity(0.75)],
                        startPoint: .center,
                        endPoint: .bottom
                    )
                    VStack(alignment: .leading, spacing: 4) {
                        Text(normalizedName)
                            .font(.title2.bold())
                            .foregroundStyle(.white)
                        Text("\(profile.topTracks.count) 首热门曲目 · \(profile.albums.count + profile.singlesAndEPs.count) 张专辑与单曲")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.white.opacity(0.78))
                    }
                    .padding(16)
                }

                if let bio = profile.bio, !bio.isEmpty {
                    let displayBio = TextDisplayConverter.display(bio)
                    VStack(alignment: .leading, spacing: 8) {
                        Text(displayBio)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(bioExpanded ? nil : 3)
                        if displayBio.count > 60 {
                            Button(bioExpanded ? "收起" : "展开全部") {
                                withAnimation(.easeInOut(duration: 0.2)) {
                                    bioExpanded.toggle()
                                }
                            }
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.white)
                        }
                    }
                    .padding(16)
                }
            }
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .padding(.horizontal, 20)
        }
    }
}

private struct ArtistAlbumsGridView: View {
    let title: String
    let albums: [PublicAlbum]

    var body: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 14), GridItem(.flexible(), spacing: 14)], spacing: 18) {
                ForEach(albums) { album in
                    NavigationLink {
                        AppleMusicAlbumDetailView(album: album)
                    } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            ArtworkView(url: album.artworkURL, size: 162, cornerRadius: 12)
                                .frame(maxWidth: .infinity)
                            Text(TextDisplayConverter.display(album.name))
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            Text(album.trackCount > 0 ? "\(album.trackCount) 首歌曲" : album.artist)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    .buttonStyle(ScalePressButtonStyle())
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 110)
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
    }
}
