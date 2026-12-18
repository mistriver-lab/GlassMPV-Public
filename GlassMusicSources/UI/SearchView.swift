import SwiftUI

// MARK: - Search (Apple Music 搜索：歌曲 / 专辑 / 艺人 / 歌单 四类筛选)
//
// 登录后用 Spotify 搜全四类；没登录用 Piped 搜歌，专辑/艺人从结果里
// 归类，歌单搜本地歌单。所有结果都能播、能喜欢、能加歌单、能下载。

enum SearchCategory: String, CaseIterable {
    case tracks = "歌曲"
    case albums = "专辑"
    case artists = "艺人"
    case playlists = "歌单"
}

struct SearchView: View {
    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var spotify: SpotifyService
    @EnvironmentObject private var library: LibraryStore

    @State private var query = ""
    @State private var category: SearchCategory = .tracks
    @State private var trackResults: [Track] = []
    @State private var albumResults: [SpotifyAlbum] = []
    @State private var publicAlbums: [PublicAlbum] = []
    @State private var artistResults: [SpotifyArtist] = []
    @State private var playlistResults: [SpotifyPlaylist] = []
    @State private var isSearching = false
    @State private var searched = false
    @State private var searchInstance: String?
    @State private var searchError: String?
    @State private var addSheetTrack: Track?
    @State private var openedAlbum: SpotifyAlbum?
    @State private var openedPublicAlbum: PublicAlbum?
    @State private var openedArtist: SpotifyArtist?
    @State private var openedPlaylist: SpotifyPlaylist?
    @State private var openedLocalPlaylist: LocalPlaylist?

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                searchBar
                categoryChips
                if isSearching {
                    ProgressView("正在搜索…")
                        .padding(.top, 32)
                } else if searched && isCurrentEmpty {
                    VStack(spacing: 8) {
                        Text("没有找到结果，换个歌名或艺人试试")
                            .foregroundStyle(.secondary)
                        if let searchError {
                            Text("音源错误：\(searchError)")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        } else if let searchInstance {
                            Text("已尝试 \(searchInstance)，未返回匹配结果")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.top, 32)
                } else {
                    resultsList
                }
                Spacer()
            }
            .navigationTitle("搜索")
            .toolbar {
                ToolbarItem(placement: .bottomBar) {
                    Text(searchFooterText)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .sheet(item: $addSheetTrack) { track in
                AddToPlaylistSheet(track: track)
            }
            .sheet(item: $openedAlbum) { album in
                SpotifyAlbumSheet(album: album)
            }
            .sheet(item: $openedArtist) { artist in
                SpotifyArtistSheet(artist: artist)
            }
            .sheet(item: $openedPlaylist) { playlist in
                SpotifyPlaylistSheet(playlist: playlist)
            }
            .sheet(item: $openedPublicAlbum) { album in
                PublicAlbumSheet(album: album)
            }
            .sheet(item: $openedLocalPlaylist) { playlist in
                LocalPlaylistSheet(playlist: playlist)
            }
        }
    }

    private var searchFooterText: String {
        if spotify.isLoggedIn { return "Spotify 元数据 · 免费音源播放" }
        if let host = searchInstance?.replacingOccurrences(of: "https://", with: "") {
            return "Piped 回退（\(host)）"
        }
        return "iTunes 600×600 高清封面 · 免费音源播放"
    }

    private var isCurrentEmpty: Bool {
        switch category {
        case .tracks: return trackResults.isEmpty
        case .albums: return albumResults.isEmpty && publicAlbums.isEmpty && localAlbums.isEmpty
        case .artists: return artistResults.isEmpty && localArtists.isEmpty
        case .playlists: return playlistResults.isEmpty && localPlaylists.isEmpty
        }
    }

    // MARK: - Search bar + chips

    private var searchBar: some View {
        HStack {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
            TextField("搜索歌曲、艺人、专辑", text: $query)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .onSubmit { Task { await search() } }
            if !query.isEmpty {
                Button {
                    query = ""
                    clearResults()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(10)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12))
        .padding()
    }

    private var categoryChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(SearchCategory.allCases, id: \.self) { item in
                    Button {
                        category = item
                    } label: {
                        Text(item.rawValue)
                            .font(.subheadline.bold())
                            .padding(.horizontal, 14)
                            .padding(.vertical, 7)
                            .background(
                                category == item ? Color.appleMusicPink : Color.white.opacity(0.12),
                                in: Capsule()
                            )
                            .foregroundStyle(Color.white)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal)
        }
        .padding(.bottom, 8)
    }

    // MARK: - Results

    @ViewBuilder
    private var resultsList: some View {
        switch category {
        case .tracks:
            List(trackResults) { track in
                Button {
                    Task { await player.play(track: track, in: trackResults) }
                } label: {
                    HStack {
                        TrackRow(track: track)
                        Spacer()
                        if let confidence = track.matchConfidence {
                            Text("匹配 \(Int(confidence * 100))%")
                                .font(.caption2.bold())
                                .padding(.horizontal, 6)
                                .padding(.vertical, 3)
                                .background(
                                    confidence >= 0.6 ? Color.green.opacity(0.25) : Color.orange.opacity(0.25),
                                    in: Capsule()
                                )
                                .foregroundStyle(confidence >= 0.6 ? Color.green : Color.orange)
                        }
                    }
                }
                .contextMenu {
                    TrackMenuButtons(track: track) {
                        addSheetTrack = track
                    }
                }
            }
            .listStyle(.plain)
        case .albums:
            List {
                ForEach(albumResults) { album in
                    Button { openedAlbum = album } label: {
                        albumRow(name: album.name, subtitle: album.artists?.map { $0.name }.joined(separator: ", ") ?? "", artworkURL: album.artworkURL)
                    }
                }
                ForEach(publicAlbums) { album in
                    Button { openedPublicAlbum = album } label: {
                        let meta = [album.artist, album.releaseYear].compactMap { $0 }.joined(separator: " · ")
                        albumRow(name: album.title, subtitle: meta, artworkURL: album.artworkURL)
                    }
                }
                ForEach(localAlbums, id: \.self) { album in
                    let tracks = matchingTracks(forAlbum: album)
                    Button { openedLocalPlaylist = LocalPlaylist(name: album, tracks: tracks) } label: {
                        albumRow(name: album, subtitle: "\(tracks.count) 首歌曲", artworkURL: tracks.first?.artworkURL)
                    }
                }
            }
            .listStyle(.plain)
        case .artists:
            List {
                ForEach(artistResults) { artist in
                    Button { openedArtist = artist } label: {
                        artistRow(name: artist.name, artworkURL: artist.images?.first?.url.flatMap { URL(string: $0) })
                    }
                }
                ForEach(localArtists, id: \.self) { artist in
                    let tracks = matchingTracks(forArtist: artist)
                    Button {
                        openedLocalPlaylist = LocalPlaylist(name: artist, tracks: tracks)
                    } label: {
                        artistRow(name: artist, artworkURL: tracks.first?.artworkURL)
                    }
                }
            }
            .listStyle(.plain)
        case .playlists:
            List {
                ForEach(playlistResults) { playlist in
                    Button { openedPlaylist = playlist } label: {
                        albumRow(name: playlist.name, subtitle: playlist.trackCount.map { "\($0) 首歌曲" } ?? "", artworkURL: playlist.artworkURL)
                    }
                }
                ForEach(localPlaylists) { playlist in
                    Button { openedLocalPlaylist = playlist } label: {
                        albumRow(name: playlist.name, subtitle: "\(playlist.tracks.count) 首歌曲", artworkURL: nil)
                    }
                }
            }
            .listStyle(.plain)
        }
    }

    private func albumRow(name: String, subtitle: String, artworkURL: URL?) -> some View {
        HStack(spacing: 12) {
            ArtworkView(url: artworkURL, size: 48)
            VStack(alignment: .leading, spacing: 2) {
                Text(name).lineLimit(1)
                Text(subtitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer()
            Image(systemName: "chevron.right")
                .foregroundStyle(.secondary)
        }
    }

    private func artistRow(name: String, artworkURL: URL?) -> some View {
        HStack(spacing: 12) {
            ZStack {
                Circle().fill(Color(red: 0.16, green: 0.16, blue: 0.20))
                if let artworkURL {
                    AsyncImage(url: artworkURL) { phase in
                        if case .success(let image) = phase {
                            image.resizable().scaledToFill()
                        } else {
                            Image(systemName: "person.fill").foregroundStyle(Color.white)
                        }
                    }
                } else {
                    Image(systemName: "person.fill").foregroundStyle(Color.white)
                }
            }
            .frame(width: 48, height: 48)
            .clipShape(Circle())
            Text(name).lineLimit(1)
            Spacer()
            Image(systemName: "chevron.right")
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - Local fallbacks (no login: derive from Piped results + library)

    private var localAlbums: [String] {
        let names = trackResults.map { $0.album }.filter { !$0.isEmpty }
        return Array(Set(names)).sorted()
    }

    private var localArtists: [String] {
        let names = trackResults.map { $0.displayArtist }.filter { $0 != "未知艺人" }
        return Array(Set(names)).sorted()
    }

    private var localPlaylists: [LocalPlaylist] {
        let q = query.lowercased()
        let mine = library.playlists.filter { q.isEmpty || $0.name.lowercased().contains(q) }
        let featured = DemoLibrary.featuredPlaylists.filter { q.isEmpty || $0.name.lowercased().contains(q) }
        return mine + featured
    }

    private func matchingTracks(forAlbum album: String) -> [Track] {
        var seen = Set<String>()
        let combined = trackResults.filter { $0.album == album } + library.tracks(forAlbum: album)
        return combined.filter { seen.insert($0.id).inserted }
    }

    private func matchingTracks(forArtist artist: String) -> [Track] {
        var seen = Set<String>()
        let combined = trackResults.filter { $0.displayArtist == artist } + library.tracks(forArtist: artist)
        return combined.filter { seen.insert($0.id).inserted }
    }

    private func clearResults() {
        trackResults = []
        albumResults = []
        publicAlbums = []
        artistResults = []
        playlistResults = []
        searchError = nil
        searched = false
    }

    private func search() async {
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return }
        searchError = nil
        searchInstance = nil
        isSearching = true
        defer { isSearching = false }
        if spotify.isLoggedIn {
            let all = await spotify.searchAll(trimmed)
            trackResults = all.tracks
            albumResults = all.albums
            publicAlbums = []
            artistResults = all.artists
            playlistResults = all.playlists
        } else {
            async let itunesTracks = PublicMetadataService.searchTracks(query: trimmed, limit: 25)
            async let itunesAlbums = PublicMetadataService.searchAlbums(query: trimmed, limit: 15)
            let tracks = await itunesTracks
            publicAlbums = await itunesAlbums
            albumResults = []
            artistResults = []
            playlistResults = []
            if !tracks.isEmpty {
                trackResults = tracks
            } else {
                let result = await RealAudioService.searchReal(query: trimmed)
                trackResults = result.candidates.map { $0.track }
                searchInstance = result.instanceUsed
                searchError = result.error
            }
        }
        searched = true
    }
}

private struct PublicAlbumSheet: View {
    let album: PublicAlbum
    @EnvironmentObject private var player: AudioPlayerManager
    @Environment(\.dismiss) private var dismiss
    @State private var tracks: [Track] = []
    @State private var isLoading = true

    var body: some View {
        NavigationStack {
            Group {
                if isLoading {
                    ProgressView("正在加载专辑曲目…")
                } else if tracks.isEmpty {
                    Text("未找到这张专辑的曲目。").foregroundStyle(.secondary)
                } else {
                    List(tracks) { track in
                        Button {
                            Task { await player.play(track: track, in: tracks); dismiss() }
                        } label: { TrackRow(track: track) }
                    }.listStyle(.plain)
                }
            }
            .navigationTitle(album.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } } }
            .task { tracks = await PublicMetadataService.fetchAlbumTracks(collectionID: album.id); isLoading = false }
        }
    }
}

// MARK: - Spotify detail sheets

private struct SpotifyAlbumSheet: View {
    let album: SpotifyAlbum
    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var spotify: SpotifyService
    @Environment(\.dismiss) private var dismiss
    @State private var tracks: [Track] = []
    @State private var isLoading = true

    var body: some View {
        NavigationStack {
            Group {
                if isLoading {
                    ProgressView("正在加载歌曲…")
                } else if tracks.isEmpty {
                    Text("这张专辑没有找到歌曲。")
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
            .navigationTitle(album.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
            .task {
                tracks = await spotify.fetchAlbumTracks(album.id)
                isLoading = false
            }
        }
    }
}

private struct SpotifyArtistSheet: View {
    let artist: SpotifyArtist
    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var spotify: SpotifyService
    @Environment(\.dismiss) private var dismiss
    @State private var albums: [SpotifyAlbum] = []
    @State private var isLoading = true

    var body: some View {
        NavigationStack {
            Group {
                if isLoading {
                    ProgressView("正在加载专辑…")
                } else if albums.isEmpty {
                    Text("没有找到这位艺人的专辑。")
                        .foregroundStyle(.secondary)
                } else {
                    List(albums) { album in
                        NavigationLink(album.name) {
                            SpotifyAlbumTracksView(album: album)
                        }
                    }
                    .listStyle(.plain)
                }
            }
            .navigationTitle(artist.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
            .task {
                albums = await spotify.fetchArtistAlbums(artist.id)
                isLoading = false
            }
        }
    }
}

private struct SpotifyAlbumTracksView: View {
    let album: SpotifyAlbum
    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var spotify: SpotifyService
    @State private var tracks: [Track] = []
    @State private var isLoading = true

    var body: some View {
        Group {
            if isLoading {
                ProgressView("正在加载歌曲…")
            } else if tracks.isEmpty {
                Text("这张专辑没有找到歌曲。")
                    .foregroundStyle(.secondary)
            } else {
                List(tracks) { track in
                    Button {
                        Task { await player.play(track: track, in: tracks) }
                    } label: {
                        TrackRow(track: track)
                    }
                }
                .listStyle(.plain)
            }
        }
        .navigationTitle(album.name)
        .navigationBarTitleDisplayMode(.inline)
        .task {
            tracks = await spotify.fetchAlbumTracks(album.id)
            isLoading = false
        }
    }
}

private struct SpotifyPlaylistSheet: View {
    let playlist: SpotifyPlaylist
    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var spotify: SpotifyService
    @Environment(\.dismiss) private var dismiss
    @State private var tracks: [Track] = []
    @State private var isLoading = true

    var body: some View {
        NavigationStack {
            Group {
                if isLoading {
                    ProgressView("正在加载歌曲…")
                } else if tracks.isEmpty {
                    Text("这个歌单里没有歌曲，或加载失败。")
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
            .task {
                tracks = await spotify.fetchPlaylistTracks(playlist.id)
                isLoading = false
            }
        }
    }
}
