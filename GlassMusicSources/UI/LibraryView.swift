import SwiftUI
import UniformTypeIdentifiers

// MARK: - 1:1 Apple Music Clean Library View + Sync Capsule & Recently Added Grid

struct LibraryView: View {
    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var spotify: SpotifyService
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var downloads: DownloadManager
    @EnvironmentObject private var plugins: PluginManager
    @ObservedObject private var accounts = AccountSyncManager.shared

    @State private var showNewPlaylistAlert = false
    @State private var newPlaylistName = ""
    @State private var showLinkImportSheet = false
    @State private var importLinkInput = ""
    @State private var showLocalFileImporter = false
    @State private var addSheetTrack: Track?
    @State private var syncBanner: String?

    private let gridColumns = [GridItem(.flexible(), spacing: 14), GridItem(.flexible(), spacing: 14)]

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    syncStatusCapsule
                    connectedAccountsSyncBar
                    categoryNavigationList
                    recentlyAddedSection
                }
                .padding(.top, 4)
                .padding(.bottom, 110)
            }
            .progressiveTopEdgeFade(.systemBackground)
            .navigationTitle("资料库")
            .appGlobalNavigationDestinations(tabIndex: 1)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    HStack(spacing: 14) {
                        Menu {
                        Button {
                            showNewPlaylistAlert = true
                        } label: {
                            Label("新建歌单", systemImage: "plus.rectangle.on.folder")
                        }
                        Button {
                            showLinkImportSheet = true
                        } label: {
                            Label("粘贴链接导入歌单（网易云 / QQ / 汽水 / Spotify）", systemImage: "link.badge.plus")
                        }
                        Button {
                            showLocalFileImporter = true
                        } label: {
                            Label("导入本地音乐文件", systemImage: "folder.badge.plus")
                        }
                        Divider()
                        if accounts.isSpotifySignedIn || spotify.isLoggedIn {
                            Button {
                                Task { syncBanner = await spotify.syncPersonalPlaylists(into: library) }
                            } label: {
                                Label("同步 Spotify 个人歌单", systemImage: "dot.radiowaves.left.and.right")
                            }
                        }
                        if accounts.isNetEaseSignedIn {
                            Button {
                                Task { syncBanner = await accounts.syncNetEasePersonalPlaylists(into: library) }
                            } label: {
                                Label("同步网易云个人歌单", systemImage: "cloud.fill")
                            }
                        }
                        if accounts.isQQMusicSignedIn {
                            Button {
                                Task { syncBanner = await accounts.syncQQMusicPersonalPlaylists(into: library) }
                            } label: {
                                Label("同步 QQ 音乐个人歌单", systemImage: "music.quarternote.3")
                            }
                        }
                        if accounts.isQishuiSignedIn {
                            Button {
                                Task { syncBanner = await accounts.syncQishuiPlaylists(into: library) }
                            } label: {
                                Label("同步汽水音乐歌单", systemImage: "bubbles.and.sparkles.fill")
                            }
                        }
                        if accounts.isBilibiliSignedIn {
                            Button {
                                Task { syncBanner = await accounts.syncBilibiliFavorites(into: library) }
                            } label: {
                                Label("同步 Bilibili 收藏夹", systemImage: "play.tv.fill")
                            }
                        }
                        if accounts.isWebDAVConfigured {
                            Button {
                                Task { syncBanner = await accounts.pullLibraryFromWebDAV(library) }
                            } label: {
                                Label("从 WebDAV 云端合并", systemImage: "icloud.and.arrow.down")
                            }
                        }
                    } label: {
                        Image(systemName: "plus")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(Color.appleMusicPink)
                    }

                    NavigationLink {
                        SettingsView()
                    } label: {
                        Image(systemName: "person.crop.circle.fill")
                            .font(.system(size: 20))
                            .foregroundStyle(.primary)
                    }
                    .accessibilityLabel("个人中心与设置")
                    }
                }
            }
            .alert("新建歌单", isPresented: $showNewPlaylistAlert) {
                TextField("歌单名称", text: $newPlaylistName)
                Button("创建") {
                    _ = library.createPlaylist(name: newPlaylistName)
                    newPlaylistName = ""
                }
                Button("取消", role: .cancel) { newPlaylistName = "" }
            }
            .sheet(isPresented: $showLinkImportSheet) {
                linkImportSheet
            }
            .sheet(item: $addSheetTrack) { track in
                AddToPlaylistSheet(track: track)
            }
            .fileImporter(
                isPresented: $showLocalFileImporter,
                allowedContentTypes: [.audio],
                allowsMultipleSelection: true
            ) { result in
                if case .success(let urls) = result, !urls.isEmpty {
                    Task {
                        var importedCount = 0
                        for url in urls {
                            if await downloads.importLocalFile(from: url) != nil {
                                importedCount += 1
                            }
                        }
                        if importedCount > 0 {
                            syncBanner = "已导入 \(importedCount) 首本地音乐，可在「已下载」中离线播放"
                        }
                    }
                }
            }
        }
    }

    // MARK: - Subtle Liquid Glass Sync Capsule (Our signature feature)

    @ViewBuilder
    private var syncStatusCapsule: some View {
        if let msg = spotify.isSyncingPlaylists ? spotify.syncProgressMessage : syncBanner {
            HStack(spacing: 8) {
                if spotify.isSyncingPlaylists {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(Color.appleMusicPink)
                }
                Text(msg)
                    .font(.caption.weight(.medium))
                Spacer()
                if !spotify.isSyncingPlaylists {
                    Button {
                        withAnimation { syncBanner = nil }
                    } label: {
                        Image(systemName: "xmark")
                            .font(.caption2.bold())
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .liquidGlassCapsule()
            .padding(.horizontal, 16)
        } else if !accounts.isSpotifySignedIn && !spotify.isLoggedIn && !accounts.isNetEaseSignedIn && !accounts.isBilibiliSignedIn && library.playlists.isEmpty {
            NavigationLink {
                PluginsCenterView(initialTab: .accounts)
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "arrow.triangle.2.circlepath.circle.fill")
                        .font(.title2)
                        .foregroundStyle(Color.appleMusicPink)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("登录并同步你的歌单")
                            .font(.subheadline.bold())
                            .foregroundStyle(.primary)
                        Text("支持网易云、Bilibili、Spotify 一键同步与 WebDAV 云备份")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.caption.bold())
                        .foregroundStyle(.tertiary)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .padding(.horizontal, 16)
            }
            .buttonStyle(ScalePressButtonStyle())
        }
    }

    // MARK: - 1:1 Apple Music Top Category Navigation List

    // MARK: - Compact Quick Sync Bar for Signed-In Accounts

    @ViewBuilder
    private var connectedAccountsSyncBar: some View {
        let hasAny = accounts.isSpotifySignedIn || spotify.isLoggedIn || accounts.isNetEaseSignedIn || accounts.isQQMusicSignedIn || accounts.isQishuiSignedIn || accounts.isBilibiliSignedIn
        if hasAny {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    if accounts.isSpotifySignedIn || spotify.isLoggedIn {
                        Button {
                            Task { syncBanner = await spotify.syncPersonalPlaylists(into: library) }
                        } label: {
                            Label(
                                spotify.isSyncingPlaylists ? "Spotify 同步中…" : "同步 Spotify 歌单",
                                systemImage: "arrow.triangle.2.circlepath"
                            )
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Color(red: 0.11, green: 0.73, blue: 0.33))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(Color(red: 0.11, green: 0.73, blue: 0.33).opacity(0.14), in: Capsule())
                        }
                        .disabled(spotify.isSyncingPlaylists)
                    }
                    if accounts.isNetEaseSignedIn {
                        Button {
                            Task { syncBanner = await accounts.syncNetEasePersonalPlaylists(into: library) }
                        } label: {
                            Label("同步网易云", systemImage: "arrow.triangle.2.circlepath")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.red)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 8)
                                .background(Color.red.opacity(0.14), in: Capsule())
                        }
                    }
                    if accounts.isQQMusicSignedIn {
                        Button {
                            Task { syncBanner = await accounts.syncQQMusicPersonalPlaylists(into: library) }
                        } label: {
                            Label("同步 QQ音乐", systemImage: "arrow.triangle.2.circlepath")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.green)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 8)
                                .background(Color.green.opacity(0.14), in: Capsule())
                        }
                    }
                    if accounts.isQishuiSignedIn {
                        Button {
                            Task { syncBanner = await accounts.syncQishuiPlaylists(into: library) }
                        } label: {
                            Label("同步汽水", systemImage: "arrow.triangle.2.circlepath")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.cyan)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 8)
                                .background(Color.cyan.opacity(0.14), in: Capsule())
                        }
                    }
                    if accounts.isBilibiliSignedIn {
                        Button {
                            Task { syncBanner = await accounts.syncBilibiliFavorites(into: library) }
                        } label: {
                            Label("同步 B站", systemImage: "arrow.triangle.2.circlepath")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(Color.appleMusicPink)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 8)
                                .background(Color.appleMusicPink.opacity(0.14), in: Capsule())
                        }
                    }
                }
                .padding(.horizontal, 16)
            }
        }
    }

    private var categoryNavigationList: some View {
        VStack(spacing: 0) {
            NavigationLink {
                LibraryPlaylistsSubView()
            } label: {
                libraryNavRow(icon: "music.note.list", title: "播放列表", count: library.playlists.count)
            }
            Divider().padding(.leading, 56)

            NavigationLink {
                LibraryArtistsSubView()
            } label: {
                libraryNavRow(icon: "music.mic", title: "艺人", count: library.artists.count)
            }
            Divider().padding(.leading, 56)

            NavigationLink {
                LibraryAlbumsSubView()
            } label: {
                libraryNavRow(icon: "square.stack", title: "专辑", count: library.albums.count)
            }
            Divider().padding(.leading, 56)

            NavigationLink {
                LibrarySongsSubView(title: "歌曲", tracks: library.allKnownTracks)
            } label: {
                libraryNavRow(icon: "music.note", title: "歌曲", count: library.allKnownTracks.count)
            }
            Divider().padding(.leading, 56)

            NavigationLink {
                LibrarySongsSubView(title: "我喜欢的音乐", tracks: library.likedTracks)
            } label: {
                libraryNavRow(icon: "heart.fill", title: "我喜欢的音乐", count: library.likedTracks.count)
            }
            Divider().padding(.leading, 56)

            NavigationLink {
                LibrarySongsSubView(title: "已下载", tracks: downloads.downloads.map(\.track))
            } label: {
                libraryNavRow(icon: "arrow.down.circle", title: "已下载", count: downloads.downloads.count)
            }
        }
        .padding(.horizontal, 16)
    }

    private func libraryNavRow(icon: String, title: String, count: Int) -> some View {
        HStack(spacing: 14) {
            Image(systemName: icon)
                .font(.system(size: 20, weight: .regular))
                .foregroundStyle(Color.appleMusicPink)
                .frame(width: 28)
            Text(title)
                .font(.title3)
                .foregroundStyle(.primary)
            Spacer()
            if count > 0 {
                Text("\(count)")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            Image(systemName: "chevron.right")
                .font(.caption.bold())
                .foregroundStyle(.tertiary)
        }
        .padding(.vertical, 12)
        .contentShape(Rectangle())
    }

    // MARK: - 1:1 Apple Music Recently Added 2-Column Grid

    private var recentlyAddedSection: some View {
        let recentItems = library.recentlyAddedTracks
        return VStack(alignment: .leading, spacing: 14) {
            Text("最近添加")
                .font(.title3.bold())
                .padding(.horizontal, 16)

            if recentItems.isEmpty && library.playlists.isEmpty {
                ContentUnavailableView(
                    "资料库还是空的",
                    systemImage: "music.note.house",
                    description: Text("去首页或搜索页收藏喜欢的歌曲，或点击右上角「+」导入/同步你的歌单。")
                )
                .padding(.vertical, 28)
            } else {
                LazyVGrid(columns: gridColumns, spacing: 16) {
                    ForEach(library.playlists.prefix(4)) { pl in
                        NavigationLink {
                            AppleMusicPlaylistDetailView(
                                playlistID: pl.id,
                                title: pl.name,
                                subtitle: pl.platform.rawValue,
                                artworkURL: pl.effectiveArtworkURL,
                                initialTracks: pl.tracks
                            )
                        } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                ZStack(alignment: .bottomTrailing) {
                                    ArtworkView(url: pl.effectiveArtworkURL, size: 170, cornerRadius: 12)
                                        .aspectRatio(1, contentMode: .fit)
                                    if pl.platform != .local {
                                        Text(pl.platform.rawValue)
                                            .font(.system(size: 10, weight: .bold))
                                            .foregroundStyle(.white)
                                            .padding(.horizontal, 7)
                                            .padding(.vertical, 3)
                                            .background(.black.opacity(0.62), in: Capsule())
                                            .padding(8)
                                    }
                                }
                                Text(pl.name)
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                Text("歌单 · \(pl.tracks.count) 首")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                        .buttonStyle(ScalePressButtonStyle())
                    }

                    ForEach(recentItems.prefix(12)) { track in
                        Button {
                            Task { await player.play(track: track, in: recentItems) }
                        } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                ArtworkView(url: track.artworkURL, size: 170, cornerRadius: 12)
                                    .aspectRatio(1, contentMode: .fit)
                                Text(track.displayTitle)
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                Text(track.displayArtist)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                        .buttonStyle(ScalePressButtonStyle())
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

    private var linkImportSheet: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("粘贴网易云 / QQ / 汽水 / Spotify 歌单链接", text: $importLinkInput)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                } header: {
                    Text("跨平台公开歌单导入")
                } footer: {
                    Text("自动识别网易云、QQ音乐、汽水音乐、Spotify 歌单链接或分享文案并导入全部曲目。")
                }
                Section {
                    Button("开始解析并导入") {
                        let raw = importLinkInput.trimmingCharacters(in: .whitespacesAndNewlines)
                        Task {
                            if raw.contains("spotify.com") || raw.hasPrefix("spotify:playlist:") {
                                await plugins.syncPublicSpotifyPlaylist(raw, into: library)
                            } else if raw.contains("y.qq.com") || raw.contains("qq.com") {
                                await plugins.syncQQMusicPlaylist(raw, into: library)
                            } else if raw.contains("douyin.com") || raw.contains("qishui") {
                                await plugins.syncQishuiPlaylist(raw, into: library)
                            } else {
                                await plugins.syncSingleNetEasePlaylist(raw, into: library)
                            }
                            syncBanner = plugins.syncStatusMessage ?? "歌单导入完成"
                            importLinkInput = ""
                            showLinkImportSheet = false
                        }
                    }
                    .disabled(importLinkInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || plugins.isSyncing)
                    .foregroundStyle(Color.appleMusicPink)
                }
            }
            .navigationTitle("导入歌单")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { showLinkImportSheet = false }
                }
            }
        }
    }
}

// MARK: - Clean Apple Music Secondary Library Subviews

private struct LibraryPlaylistsSubView: View {
    @EnvironmentObject private var library: LibraryStore
    @State private var selectedPlatform: PlaylistPlatform = .all

    enum SortMode: String, CaseIterable, Identifiable {
        case recentAdded = "添加时间"
        case recentSynced = "最近同步"
        case name = "名称"
        case count = "歌曲数"
        var id: String { rawValue }
    }

    @AppStorage("GlassMusic.library.playlists.grid") private var useGrid = false
    @AppStorage("GlassMusic.library.playlists.sort") private var sortRaw = SortMode.recentAdded.rawValue

    private var sortMode: SortMode { SortMode(rawValue: sortRaw) ?? .recentAdded }

    private var filtered: [LocalPlaylist] {
        let base = selectedPlatform == .all ? library.playlists : library.playlists.filter { $0.platform == selectedPlatform }
        switch sortMode {
        case .recentAdded: return base.sorted { $0.createdAt > $1.createdAt }
        case .recentSynced: return base.sorted { ($0.lastSyncedAt ?? $0.createdAt) > ($1.lastSyncedAt ?? $1.createdAt) }
        case .name: return base.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        case .count: return base.sorted { $0.tracks.count > $1.tracks.count }
        }
    }

    @ViewBuilder
    private func detailLink(_ pl: LocalPlaylist) -> some View {
        AppleMusicPlaylistDetailView(
            playlistID: pl.id,
            title: pl.name,
            subtitle: pl.platform.rawValue,
            artworkURL: pl.effectiveArtworkURL,
            initialTracks: pl.tracks
        )
    }

    private var gridView: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 14), GridItem(.flexible(), spacing: 14)], spacing: 18) {
                ForEach(filtered) { pl in
                    NavigationLink {
                        detailLink(pl)
                    } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            ArtworkView(url: pl.effectiveArtworkURL, size: 160, cornerRadius: 12)
                                .frame(maxWidth: .infinity)
                            Text(pl.name).font(.subheadline.weight(.semibold)).lineLimit(1)
                            Text("\(pl.platform.rawValue) · \(pl.tracks.count) 首")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        Button(role: .destructive) { library.deletePlaylist(pl) } label: {
                            Label("删除歌单", systemImage: "trash")
                        }
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 110)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            platformFilterBar
            if useGrid { gridView } else { listBody }
        }
        .navigationTitle("播放列表")
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Menu {
                    Picker("排序", selection: $sortRaw) {
                        ForEach(SortMode.allCases) { m in Text(m.rawValue).tag(m.rawValue) }
                    }
                } label: {
                    Image(systemName: "arrow.up.arrow.down")
                }
                Button {
                    withAnimation(.easeInOut(duration: 0.2)) { useGrid.toggle() }
                } label: {
                    Image(systemName: useGrid ? "list.bullet" : "square.grid.2x2")
                }
            }
        }
    }

    private var platformFilterBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(PlaylistPlatform.allCases) { p in
                    let sel = selectedPlatform == p
                    Button {
                        withAnimation(.spring(response: 0.28, dampingFraction: 0.82)) {
                            selectedPlatform = p
                        }
                    } label: {
                        Text(p.rawValue)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(sel ? Color.contrastOnAccent : Color.primary)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .liquidGlassCapsule(selected: sel)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
        }
    }

    private var listBody: some View {
        List {
            ForEach(filtered) { pl in
                NavigationLink {
                    detailLink(pl)
                } label: {
                    HStack(spacing: 12) {
                        ArtworkView(url: pl.effectiveArtworkURL, size: 54, cornerRadius: 9)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(pl.name).font(.body.weight(.medium)).lineLimit(1)
                            Text("\(pl.platform.rawValue) · \(pl.tracks.count) 首歌曲")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .onDelete { offsets in
                for idx in offsets {
                    library.deletePlaylist(filtered[idx])
                }
            }
        }
        .listStyle(.plain)
    }
}

private struct LibraryArtistsSubView: View {
    @EnvironmentObject private var library: LibraryStore

    var body: some View {
        List {
            ForEach(library.artists, id: \.self) { artist in
                let artURL = library.tracks(forArtist: artist).first?.artworkURL
                NavigationLink {
                    ArtistDetailView(artistName: artist)
                } label: {
                    HStack(spacing: 12) {
                        ArtworkView(url: artURL, size: 46, cornerRadius: 23)
                            .clipShape(Circle())
                        Text(artist).font(.body.weight(.medium))
                    }
                }
            }
        }
        .listStyle(.plain)
        .navigationTitle("艺人")
    }
}

private struct LibraryAlbumsSubView: View {
    @EnvironmentObject private var library: LibraryStore

    var body: some View {
        List {
            ForEach(library.albums, id: \.self) { albumName in
                let tracks = library.tracks(forAlbum: albumName)
                NavigationLink {
                    AppleMusicPlaylistDetailView(
                        playlistID: nil,
                        title: albumName,
                        subtitle: tracks.first?.displayArtist ?? "专辑",
                        artworkURL: tracks.first?.artworkURL,
                        initialTracks: tracks
                    )
                } label: {
                    HStack(spacing: 12) {
                        ArtworkView(url: tracks.first?.artworkURL, size: 52, cornerRadius: 8)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(albumName).font(.body.weight(.medium)).lineLimit(1)
                            Text("\(tracks.first?.displayArtist ?? "") · \(tracks.count) 首")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
        .listStyle(.plain)
        .navigationTitle("专辑")
    }
}

private struct LibrarySongsSubView: View {
    let title: String
    let tracks: [Track]
    @EnvironmentObject private var player: AudioPlayerManager
    @State private var addSheetTrack: Track?

    var body: some View {
        List {
            if !tracks.isEmpty {
                HStack(spacing: 12) {
                    Button {
                        Task { await player.play(track: tracks[0], in: tracks) }
                    } label: {
                        Label("播放", systemImage: "play.fill")
                            .font(.subheadline.bold())
                            .foregroundStyle(Color.contrastOnAccent)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                            .background(Color.appleMusicPink, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                    .buttonStyle(ScalePressButtonStyle())

                    Button {
                        player.setShuffle(true)
                        let spread = ShuffleEngine.spreadTracks(tracks)
                        if let first = spread.first {
                            Task { await player.play(track: first, in: spread) }
                        }
                    } label: {
                        Label("随机播放", systemImage: "shuffle")
                            .font(.subheadline.bold())
                            .foregroundStyle(Color.appleMusicPink)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                    .buttonStyle(ScalePressButtonStyle())
                }
                .listRowSeparator(.hidden)
            }

            ForEach(tracks) { track in
                HStack(spacing: 12) {
                    Button {
                        Task { await player.play(track: track, in: tracks) }
                    } label: {
                        HStack(spacing: 12) {
                            ArtworkView(url: track.artworkURL, size: 46, cornerRadius: 8)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(track.displayTitle)
                                    .font(.body.weight(.medium))
                                    .foregroundStyle(player.currentTrack?.id == track.id ? Color.nowPlayingAccent : .primary)
                                    .lineLimit(1)
                                Text(track.displayArtist)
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
                            .foregroundStyle(.secondary)
                            .frame(width: 30, height: 30)
                    }
                }
                .contextMenu {
                    TrackMenuButtons(track: track) {
                        addSheetTrack = track
                    }
                }
            }
        }
        .listStyle(.plain)
        .navigationTitle(title)
        .sheet(item: $addSheetTrack) { track in
            AddToPlaylistSheet(track: track)
        }
    }
}
