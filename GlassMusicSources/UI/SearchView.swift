import SwiftUI

// MARK: - Search Engine Router (Overseas -> Spotify, Mainland China -> Apple Music CN)

enum ActiveSearchEngine: String, Equatable, Sendable {
    case spotify
    case appleMusicCN

    var displayName: String {
        switch self {
        case .spotify: return "Spotify"
        case .appleMusicCN: return "Apple Music 国区"
        }
    }

    var badgeColor: Color {
        switch self {
        case .spotify: return Color(red: 0.11, green: 0.76, blue: 0.35)
        case .appleMusicCN: return Color.appleMusicPink
        }
    }
}

enum SearchEngineRouter {
    /// 国外网络优先使用 Spotify；中国大陆直连严格使用 Apple Music 国区（`cn`）。
    nonisolated static func preferredEngine(isOverseas: Bool) -> ActiveSearchEngine {
        isOverseas ? .spotify : .appleMusicCN
    }

    /// 实际执行引擎：海外且已登录 Spotify 走 Spotify；其余统一走 Apple Music 国区（绝不切美区、绝不混排）。
    nonisolated static func effectiveEngine(isOverseas: Bool, isSpotifySignedIn: Bool) -> ActiveSearchEngine {
        (isOverseas && isSpotifySignedIn) ? .spotify : .appleMusicCN
    }
}

// MARK: - Search View (Overseas Spotify / Mainland Apple Music CN + Visual Category Grid)

struct SearchView: View {
    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var spotify: SpotifyService
    @EnvironmentObject private var library: LibraryStore
    @ObservedObject private var region = NetworkRegionStore.shared
    @ObservedObject private var accountSync = AccountSyncManager.shared

    enum Scope: String, CaseIterable, Identifiable {
        case tracks = "歌曲"
        case artists = "艺人"
        case albums = "专辑"
        case playlists = "歌单"
        var id: String { rawValue }
    }

    @State private var query = ""
    @State private var scope: Scope = .tracks
    @State private var result = AggregatedSearchResult()
    @State private var spotifyPlaylists: [SpotifyPlaylist] = []
    @State private var isSearching = false
    @State private var isLoadingMore = false
    @State private var currentOffset = 0
    @State private var hasMoreTracks = true
    @State private var searched = false
    @State private var searchDebounceTask: Task<Void, Never>?
    @State private var addSheetTrack: Track?
    @State private var showSpotifyLogin = false
    @State private var recentQueries: [String] = UserDefaults.standard.stringArray(forKey: "GlassMusic.recentSearches") ?? []
    @FocusState private var isSearchFocused: Bool

    private var isSpotifyReady: Bool {
        spotify.isLoggedIn || accountSync.isSpotifySignedIn
    }

    private var activeEngine: ActiveSearchEngine {
        SearchEngineRouter.effectiveEngine(isOverseas: region.isOverseasAvailable, isSpotifySignedIn: isSpotifyReady)
    }

    private var needsOverseasSpotifyLoginHint: Bool {
        region.isOverseasAvailable && !isSpotifyReady
    }

    private let hotSearches = ["周杰伦", "孙燕姿", "陈奕迅", "林俊杰", "邓紫棋", "屋顶", "告五人", "Taylor Swift"]
    private let categoryColumns = [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)]

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                persistentSearchBar

                Group {
                    if !searched && query.trimmingCharacters(in: .whitespaces).isEmpty {
                        browseDiscoveryBody
                    } else {
                        searchResultsBody
                    }
                }
                .overlay(alignment: .top) {
                    ProgressiveHeaderSeamFade()
                }
            }
            .progressiveTopEdgeFade(.systemBackground, extraTail: 16)
            .navigationTitle("搜索")
            .appGlobalNavigationDestinations(tabIndex: 2)
            .onChange(of: query) { _, newValue in
                searchDebounceTask?.cancel()
                let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.isEmpty {
                    clearResults()
                } else {
                    searchDebounceTask = Task {
                        try? await Task.sleep(nanoseconds: 450_000_000)
                        guard !Task.isCancelled else { return }
                        await performSearch(reset: true, saveHistory: false)
                    }
                }
            }
            .onChange(of: activeEngine) { _, _ in
                let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
                if searched && !trimmed.isEmpty {
                    searchDebounceTask?.cancel()
                    Task { await performSearch(reset: true, saveHistory: false) }
                }
            }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    NavigationLink {
                        SettingsView()
                    } label: {
                        Image(systemName: "person.crop.circle.fill")
                            .font(.title2)
                            .foregroundStyle(Color.appleMusicPink)
                    }
                    .accessibilityLabel("个人与设置")
                }
            }
            .sheet(item: $addSheetTrack) { track in
                AddToPlaylistSheet(track: track)
            }
            .sheet(isPresented: $showSpotifyLogin) {
                WebLoginSheet(
                    platform: .spotify,
                    customStartURL: spotify.inAppPKCEAuthorizationURL(),
                    finishURLPrefixes: [SpotifyConfig.loopbackRedirectURI]
                ) { result in
                    Task {
                        if let code = result.spotifyAuthCode, !code.isEmpty {
                            _ = await spotify.handleInAppPKCECallback(
                                code: code,
                                state: result.spotifyAuthState,
                                capturedCookie: result.cookieHeader
                            )
                        } else if !result.cookieHeader.isEmpty {
                            accountSync.saveCookie(result.cookieHeader, for: .spotify)
                        }
                        accountSync.refreshAuthStates()
                        if !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            await performSearch(reset: true)
                        }
                    }
                }
            }
        }
    }

    // MARK: - Always-Visible Liquid Glass Search Bar (fixes iOS 26 TabView .searchable hiding)

    private var persistentSearchBar: some View {
        HStack(spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(isSearchFocused ? Color.appleMusicPink : .secondary)

                TextField("艺人、歌曲、专辑以及更多内容", text: $query)
                    .textFieldStyle(.plain)
                    .font(.body)
                    .submitLabel(.search)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .focused($isSearchFocused)
                    .onSubmit {
                        isSearchFocused = false
                        searchDebounceTask?.cancel()
                        Task { await performSearch(reset: true) }
                    }

                if !query.isEmpty {
                    Button {
                        query = ""
                        clearResults()
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 16))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(Color(.secondarySystemGroupedBackground), in: Capsule())
            .overlay(
                Capsule()
                    .strokeBorder(isSearchFocused ? Color.appleMusicPink.opacity(0.65) : Color.primary.opacity(0.10), lineWidth: 1)
            )

            if isSearchFocused || searched {
                Button("取消") {
                    isSearchFocused = false
                    query = ""
                    clearResults()
                }
                .font(.subheadline.weight(.medium))
                .foregroundStyle(Color.appleMusicPink)
                .transition(.move(edge: .trailing).combined(with: .opacity))
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 4)
        .padding(.bottom, 10)
        .animation(.spring(response: 0.28, dampingFraction: 0.85), value: isSearchFocused)
        .animation(.spring(response: 0.28, dampingFraction: 0.85), value: searched)
    }

    // MARK: - Empty State: Recent Searches + Hot Keywords + 2-Column Apple Music Category Cards

    private var browseDiscoveryBody: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                if !recentQueries.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text("最近搜索")
                                .font(.headline)
                            Spacer()
                            Button("清空") {
                                withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
                                    recentQueries = []
                                    UserDefaults.standard.removeObject(forKey: "GlassMusic.recentSearches")
                                }
                            }
                            .font(.subheadline)
                            .foregroundStyle(Color.appleMusicPink)
                        }
                        .padding(.horizontal, 16)

                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(recentQueries, id: \.self) { term in
                                    Button {
                                        query = term
                                        Task { await performSearch(reset: true) }
                                    } label: {
                                        Text(term)
                                            .font(.subheadline)
                                            .foregroundStyle(.primary)
                                            .padding(.horizontal, 14)
                                            .padding(.vertical, 7)
                                            .liquidGlassCapsule()
                                    }
                                    .buttonStyle(ScalePressButtonStyle())
                                }
                            }
                            .padding(.horizontal, 16)
                        }
                    }
                }

                VStack(alignment: .leading, spacing: 10) {
                    Text("热门搜索")
                        .font(.headline)
                        .padding(.horizontal, 16)

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(hotSearches, id: \.self) { term in
                                Button {
                                    query = term
                                    Task { await performSearch(reset: true) }
                                } label: {
                                    HStack(spacing: 4) {
                                        Image(systemName: "magnifyingglass")
                                            .font(.caption2)
                                            .foregroundStyle(Color.appleMusicPink)
                                        Text(term)
                                            .font(.subheadline.weight(.medium))
                                            .foregroundStyle(.primary)
                                    }
                                    .padding(.horizontal, 13)
                                    .padding(.vertical, 7)
                                    .liquidGlassCapsule()
                                }
                                .buttonStyle(ScalePressButtonStyle())
                            }
                        }
                        .padding(.horizontal, 16)
                    }
                }

                VStack(alignment: .leading, spacing: 12) {
                    Text("浏览分类")
                        .font(.title3.bold())
                        .padding(.horizontal, 16)

                    LazyVGrid(columns: categoryColumns, spacing: 12) {
                        ForEach(MusicCatalogCategories.all) { category in
                            NavigationLink {
                                AppleMusicGenreDetailView(category: category)
                            } label: {
                                ZStack(alignment: .bottomLeading) {
                                    LinearGradient(
                                        colors: category.colors,
                                        startPoint: .topLeading,
                                        endPoint: .bottomTrailing
                                    )
                                    Image(systemName: category.icon)
                                        .font(.system(size: 52, weight: .bold))
                                        .foregroundStyle(.white.opacity(0.20))
                                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                                        .padding(14)

                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(category.title)
                                            .font(.headline.bold())
                                            .foregroundStyle(.white)
                                        Text(category.subtitle)
                                            .font(.caption2)
                                            .foregroundStyle(.white.opacity(0.82))
                                            .lineLimit(1)
                                    }
                                    .padding(14)
                                }
                                .frame(height: 112)
                                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                                .shadow(color: category.colors.first?.opacity(0.22) ?? .clear, radius: 8, y: 4)
                            }
                            .buttonStyle(ScalePressButtonStyle())
                        }
                    }
                    .padding(.horizontal, 16)
                }
            }
            .padding(.top, 8)
            .padding(.bottom, 110)
        }
    }

    // MARK: - Active Search Results

    private var searchResultsBody: some View {
        VStack(spacing: 0) {
            searchEngineStatusBar
            scopeBar

            if isSearching {
                ProgressView("正在 \(activeEngine.displayName) 检索…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if isCurrentScopeEmpty {
                ContentUnavailableView(
                    XiaomanCompanionStore.isEasterEggEnabledNonisolated
                        ? String(localized: "小满翻遍了曲库，没找到这首歌")
                        : String(localized: "未找到相关内容"),
                    systemImage: XiaomanCompanionStore.isEasterEggEnabledNonisolated ? "pawprint" : "magnifyingglass",
                    description: Text("试试换个关键词，或切换上方「歌曲 / 艺人 / 专辑 / 歌单」标签。")
                )
            } else {
                resultsList
            }
        }
    }

    private var searchEngineStatusBar: some View {
        HStack(spacing: 8) {
            HStack(spacing: 5) {
                Circle()
                    .fill(activeEngine.badgeColor)
                    .frame(width: 7, height: 7)
                Text("当前引擎：\(activeEngine.displayName)")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if needsOverseasSpotifyLoginHint {
                Button {
                    showSpotifyLogin = true
                } label: {
                    Text("绑定 Spotify 切海外引擎")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color(red: 0.11, green: 0.76, blue: 0.35))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(Color(red: 0.11, green: 0.76, blue: 0.35).opacity(0.14), in: Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 4)
    }

    private var scopeBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(Scope.allCases) { item in
                    let isSelected = scope == item
                    Button {
                        withAnimation(.spring(response: 0.3, dampingFraction: 0.82)) {
                            scope = item
                        }
                    } label: {
                        Text(scopeLabel(item))
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(isSelected ? Color.contrastOnAccent : Color.primary)
                            .padding(.horizontal, 15)
                            .padding(.vertical, 7)
                            .liquidGlassCapsule(selected: isSelected)
                    }
                    .buttonStyle(ScalePressButtonStyle())
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
        }
    }

    private func scopeLabel(_ s: Scope) -> String {
        switch s {
        case .tracks: return result.tracks.isEmpty ? "歌曲" : "歌曲 (\(result.tracks.count))"
        case .artists: return result.artists.isEmpty ? "艺人" : "艺人 (\(result.artists.count))"
        case .albums: return result.albums.isEmpty ? "专辑" : "专辑 (\(result.albums.count))"
        case .playlists:
            let total = result.playlists.count + spotifyPlaylists.count
            return total == 0 ? "歌单" : "歌单 (\(total))"
        }
    }

    private var isCurrentScopeEmpty: Bool {
        switch scope {
        case .tracks: return result.tracks.isEmpty
        case .artists: return result.artists.isEmpty
        case .albums: return result.albums.isEmpty
        case .playlists: return result.playlists.isEmpty && spotifyPlaylists.isEmpty
        }
    }

    @ViewBuilder
    private var resultsList: some View {
        switch scope {
        case .tracks:
            List {
                ForEach(Array(result.tracks.enumerated()), id: \.element.id) { index, track in
                    HStack(spacing: 12) {
                        Button {
                            Task { await player.play(track: track, in: result.tracks) }
                        } label: {
                            HStack(spacing: 12) {
                                ArtworkView(url: track.artworkURL, size: 50, cornerRadius: 8)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(track.displayTitle)
                                        .font(.body.weight(.medium))
                                        .foregroundStyle(player.currentTrack?.id == track.id ? Color.nowPlayingAccent : .primary)
                                        .lineLimit(1)
                                    HStack(spacing: 5) {
                                        if let platformLabel = track.sourcePlatformLabel {
                                            Text(platformLabel)
                                                .font(.system(size: 10, weight: .semibold))
                                                .foregroundStyle(platformBadgeColor(for: platformLabel))
                                                .padding(.horizontal, 5)
                                                .padding(.vertical, 1.5)
                                                .background(platformBadgeColor(for: platformLabel).opacity(0.16), in: Capsule())
                                                .fixedSize()
                                        }
                                        Text(track.displayArtist)
                                        if !track.album.isEmpty {
                                            Text("· \(track.album)")
                                        }
                                    }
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
                    .contextMenu {
                        TrackMenuButtons(track: track) {
                            addSheetTrack = track
                        }
                    }
                    .onAppear {
                        // Auto-load next page when user nears the end of the track list.
                        if hasMoreTracks && !isLoadingMore && !isSearching && index >= max(0, result.tracks.count - 3) {
                            Task { await performSearch(reset: false) }
                        }
                    }
                }

                if !result.tracks.isEmpty {
                    Group {
                        if hasMoreTracks {
                            Button {
                                Task { await performSearch(reset: false) }
                            } label: {
                                HStack(spacing: 8) {
                                    Spacer()
                                    if isLoadingMore {
                                        ProgressView().controlSize(.small)
                                        Text("正在加载更多…")
                                            .font(.footnote.weight(.medium))
                                            .foregroundStyle(.secondary)
                                    } else {
                                        Text("加载更多歌曲")
                                            .font(.footnote.weight(.semibold))
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                }
                                .padding(.vertical, 10)
                            }
                            .buttonStyle(.plain)
                            .onAppear {
                                if !isLoadingMore && !isSearching {
                                    Task { await performSearch(reset: false) }
                                }
                            }
                        } else {
                            HStack {
                                Spacer()
                                Text("已加载全部歌曲")
                                    .font(.caption)
                                    .foregroundStyle(.tertiary)
                                Spacer()
                            }
                            .padding(.vertical, 10)
                        }
                    }
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 8, trailing: 16))
                }
            }
            .listStyle(.plain)
            .contentMargins(.bottom, 110, for: .scrollContent)

        case .artists:
            List {
                ForEach(result.artists) { artist in
                    NavigationLink {
                        ArtistDetailView(artistName: artist.name)
                    } label: {
                        HStack(spacing: 12) {
                            ArtworkView(url: artist.artworkURL, size: 50, cornerRadius: 25)
                                .clipShape(Circle())
                            VStack(alignment: .leading, spacing: 2) {
                                Text(TextDisplayConverter.display(artist.name))
                                    .font(.body.weight(.medium))
                                if let albums = artist.albumCount, let tracks = artist.trackCount {
                                    Text("\(tracks) 首歌曲 · \(albums) 张专辑")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                } else {
                                    Text("艺人")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
            }
            .listStyle(.plain)
            .contentMargins(.bottom, 110, for: .scrollContent)

        case .albums:
            List {
                ForEach(result.albums) { album in
                    NavigationLink {
                        AppleMusicAlbumDetailView(album: album)
                    } label: {
                        HStack(spacing: 12) {
                            ArtworkView(url: album.artworkURL, size: 52, cornerRadius: 9)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(TextDisplayConverter.display(album.name))
                                    .font(.body.weight(.medium))
                                    .lineLimit(1)
                                Text(TextDisplayConverter.display(ArtistNormalizer.normalize(album.artist)))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                    }
                }
            }
            .listStyle(.plain)
            .contentMargins(.bottom, 110, for: .scrollContent)

        case .playlists:
            List {
                ForEach(result.playlists) { pl in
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
                        HStack(spacing: 12) {
                            ArtworkView(url: pl.artworkURL, size: 52, cornerRadius: 9)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(pl.name)
                                    .font(.body.weight(.medium))
                                    .lineLimit(1)
                                Text("\(pl.creator)\(pl.trackCount.map { " · \($0) 首" } ?? "")")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                    }
                }
                ForEach(spotifyPlaylists) { pl in
                    NavigationLink {
                        SpotifyPlaylistDetailView(playlist: pl)
                    } label: {
                        HStack(spacing: 12) {
                            ArtworkView(url: pl.artworkURL, size: 52, cornerRadius: 9)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(pl.name).font(.body.weight(.medium)).lineLimit(1)
                                Text("Spotify").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
            .listStyle(.plain)
            .contentMargins(.bottom, 110, for: .scrollContent)
        }
    }

    // MARK: - Search Actions

    private func clearResults() {
        searchDebounceTask?.cancel()
        result = AggregatedSearchResult()
        spotifyPlaylists = []
        currentOffset = 0
        hasMoreTracks = true
        searched = false
    }

    private func saveRecentQuery(_ term: String) {
        var list = recentQueries.filter { $0.lowercased() != term.lowercased() }
        list.insert(term, at: 0)
        if list.count > 10 { list = Array(list.prefix(10)) }
        recentQueries = list
        UserDefaults.standard.set(list, forKey: "GlassMusic.recentSearches")
    }

    private func performSearch(reset: Bool, saveHistory: Bool = true) async {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        if reset {
            if saveHistory {
                saveRecentQuery(trimmed)
            }
            isSearching = true
            currentOffset = 0
            hasMoreTracks = true
        } else {
            guard !isLoadingMore, !isSearching, hasMoreTracks else { return }
            isLoadingMore = true
            currentOffset += 25
        }
        defer {
            isSearching = false
            isLoadingMore = false
        }

        // 严格区域引擎分流：
        // - 海外（且已登录 Spotify）：纯 Spotify 搜索（歌曲 / 艺人 / 专辑 / 歌单全量返回，不混排）
        // - 国内（或海外尚未绑定 Spotify 时兜底）：纯 Apple Music 国区（强制 country=cn，支持分页加载）
        if activeEngine == .spotify {
            let sp = await spotify.searchAll(trimmed, offset: currentOffset, limit: 25)
            // Discard stale response if user kept typing.
            guard query.trimmingCharacters(in: .whitespacesAndNewlines) == trimmed else { return }
            let hasAnySpotifyResult = !sp.tracks.isEmpty || !sp.albums.isEmpty || !sp.artists.isEmpty || !sp.playlists.isEmpty
            if hasAnySpotifyResult || !reset {
                if reset {
                    let mappedAlbums: [PublicAlbum] = sp.albums.compactMap { album in
                        guard !album.name.isEmpty else { return nil }
                        return PublicAlbum(
                            id: abs(album.id.hashValue),
                            title: TextDisplayConverter.display(album.name),
                            artist: TextDisplayConverter.display(album.artistNames),
                            artworkURL: album.artworkURL,
                            trackCount: album.totalTracks ?? 0,
                            releaseYear: album.releaseDate.map { String($0.prefix(4)) },
                            spotifyAlbumID: album.id.isEmpty ? nil : album.id
                        )
                    }
                    let mappedArtists: [AggregatedArtist] = sp.artists.compactMap { artist in
                        guard !artist.name.isEmpty else { return nil }
                        let artURL = artist.images?.first?.url.flatMap(URL.init(string:))
                        return AggregatedArtist(
                            id: "spotify:artist:\(artist.id)",
                            name: artist.name,
                            artworkURL: artURL,
                            albumCount: nil,
                            trackCount: nil,
                            sourceLabel: "Spotify"
                        )
                    }
                    result = AggregatedSearchResult(
                        tracks: sp.tracks,
                        albums: mappedAlbums,
                        artists: mappedArtists,
                        playlists: []
                    )
                    spotifyPlaylists = sp.playlists
                    hasMoreTracks = sp.tracks.count >= 20
                } else {
                    var seen = Set(result.tracks.map(\.id))
                    var added = 0
                    for t in sp.tracks where seen.insert(t.id).inserted {
                        result.tracks.append(t)
                        added += 1
                    }
                    hasMoreTracks = added > 0 && sp.tracks.count >= 15
                }
                searched = true
                return
            }
        }

        // 国内引擎（或海外未登录 / Spotify 限流兜底）：Apple Music（cn 优先 + 自动 hk/us 容错）
        if !reset && !hasMoreTracks {
            searched = true
            return
        }
        let cn = await PublicMetadataService.searchAppleMusicCN(query: trimmed, limit: 25, offset: currentOffset)
        guard query.trimmingCharacters(in: .whitespacesAndNewlines) == trimmed else { return }
        let hasAppleResults = !cn.tracks.isEmpty || !cn.albums.isEmpty || !cn.artists.isEmpty
        if hasAppleResults {
            if reset {
                result = AggregatedSearchResult(
                    tracks: cn.tracks,
                    albums: cn.albums,
                    artists: cn.artists,
                    playlists: []
                )
                spotifyPlaylists = []
                hasMoreTracks = cn.tracks.count >= 15
            } else {
                var seen = Set(result.tracks.map(\.id))
                var added = 0
                for t in cn.tracks where seen.insert(t.id).inserted {
                    result.tracks.append(t)
                    added += 1
                }
                hasMoreTracks = added > 0
            }
            searched = true
            return
        }

        // 第三级终极兜底：若 Spotify 与 Apple Music 均受限流/网络波动返回空，自动切聚合检索（网易云曲库），绝不让热门歌手搜出 0 结果
        let fallback = await AggregatedSearchService.searchAll(query: trimmed, offset: currentOffset)
        guard query.trimmingCharacters(in: .whitespacesAndNewlines) == trimmed else { return }
        if reset {
            result = fallback
            spotifyPlaylists = []
            hasMoreTracks = fallback.tracks.count >= 15
        } else {
            var seen = Set(result.tracks.map(\.id))
            var added = 0
            for t in fallback.tracks where seen.insert(t.id).inserted {
                result.tracks.append(t)
                added += 1
            }
            hasMoreTracks = added > 0
        }
        searched = true
    }

    private func platformBadgeColor(for label: String) -> Color {
        switch label {
        case "网易云": return Color(red: 0.92, green: 0.24, blue: 0.27)
        case "QQ音乐": return Color(red: 0.19, green: 0.78, blue: 0.50)
        case "Spotify": return Color(red: 0.11, green: 0.76, blue: 0.35)
        case "Bilibili": return Color(red: 0.98, green: 0.45, blue: 0.60)
        case "YouTube": return Color(red: 1.00, green: 0.28, blue: 0.28)
        case "汽水": return Color(red: 0.20, green: 0.85, blue: 0.80)
        case "Apple Music", "Apple Music 国区": return Color(red: 0.98, green: 0.30, blue: 0.42)
        default: return Color.white.opacity(0.85)
        }
    }
}
