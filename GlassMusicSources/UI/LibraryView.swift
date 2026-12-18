import SwiftUI
import UniformTypeIdentifiers

// MARK: - My Music (Apple Music 资料库)
//
// 分组列表：播放列表 / 艺人 / 专辑 / 歌曲 / 喜欢的歌曲 / 已下载。
// 全部是本地数据，不登录也能用；Spotify 喜欢的歌登进来后也在首页，
// 点喜欢后同样进这里的「喜欢的歌曲」。

struct LibraryView: View {
    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var downloads: DownloadManager

    @State private var showNewPlaylist = false
    @State private var newPlaylistName = ""
    @State private var renamePlaylist: LocalPlaylist?
    @State private var renameText = ""
    @State private var openedPlaylist: LocalPlaylist?
    @State private var openedArtist: IdentifiableText?
    @State private var openedAlbum: IdentifiableText?
    @State private var addSheetTrack: Track?
    @State private var showFileImporter = false
    @State private var showSpotifyImport = false
    @State private var importNotice: String?
    @State private var selectedPlatform: PlaylistPlatform = .all

    private static var importableAudioTypes: [UTType] {
        var types: [UTType] = [.mp3, .mpeg4Audio, .audio]
        if let flac = UTType(filenameExtension: "flac") { types.append(flac) }
        return types
    }

    var body: some View {
        NavigationStack {
            List {
                if let notice = importNotice ?? downloads.downloadNotice ?? downloads.downloadError {
                    Section {
                        HStack {
                            Text(notice).font(.footnote).foregroundStyle(Color.appleMusicPink)
                            Spacer()
                            Button("关闭") { importNotice = nil }.font(.caption)
                        }
                    }
                }
                Section {
                    NavigationLink {
                        PluginsCenterView()
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "arrow.triangle.2.circlepath.circle.fill")
                                .font(.title2)
                                .foregroundStyle(Color.appleMusicPink)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("插件同步歌单")
                                    .font(.headline)
                                Text("连接网易云 / QQ音乐 / Spotify / YouTube / M3U8 统一管理")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                playlistsSection
                artistsSection
                albumsSection
                songsSection
                likedSection
                downloadsSection
            }
            .navigationTitle("资料库")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button { showFileImporter = true } label: {
                            Label("导入本地音频 (MP3/M4A/FLAC)", systemImage: "folder.badge.plus")
                        }
                        Button { showSpotifyImport = true } label: {
                            Label("导入 Spotify 公开歌单", systemImage: "link.badge.plus")
                        }
                        Button { showNewPlaylist = true } label: {
                            Label("新建本地歌单", systemImage: "plus")
                        }
                    } label: {
                        Image(systemName: "plus.circle.fill")
                            .foregroundStyle(Color.appleMusicPink)
                    }
                }
            }
            .fileImporter(
                isPresented: $showFileImporter,
                allowedContentTypes: Self.importableAudioTypes,
                allowsMultipleSelection: true
            ) { result in
                switch result {
                case .success(let urls):
                    Task {
                        var count = 0
                        for url in urls {
                            if await downloads.importLocalFile(from: url) != nil { count += 1 }
                        }
                        if count > 0 { importNotice = "已成功导入 \(count) 首本地音频到「已下载」" }
                    }
                case .failure(let error):
                    importNotice = "选择文件失败：\(error.localizedDescription)"
                }
            }
            .sheet(isPresented: $showSpotifyImport) {
                SpotifyPublicImportSheet { message in importNotice = message }
            }
            .alert("新建歌单", isPresented: $showNewPlaylist) {
                TextField("歌单名称", text: $newPlaylistName)
                Button("取消", role: .cancel) { newPlaylistName = "" }
                Button("创建") {
                    _ = library.createPlaylist(name: newPlaylistName)
                    newPlaylistName = ""
                }
            }
            .alert("重命名歌单", isPresented: Binding(
                get: { renamePlaylist != nil },
                set: { if !$0 { renamePlaylist = nil } }
            )) {
                TextField("歌单名称", text: $renameText)
                Button("取消", role: .cancel) { renamePlaylist = nil }
                Button("保存") {
                    if let playlist = renamePlaylist {
                        library.renamePlaylist(playlist, name: renameText)
                    }
                    renamePlaylist = nil
                }
            }
            .sheet(item: $openedPlaylist) { playlist in
                LocalPlaylistDetailSheet(playlist: playlist)
            }
            .sheet(item: $openedArtist) { item in
                ArtistSongsSheet(artist: item.value)
            }
            .sheet(item: $openedAlbum) { item in
                AlbumSongsSheet(album: item.value)
            }
            .sheet(item: $addSheetTrack) { track in
                AddToPlaylistSheet(track: track)
            }
        }
    }

    // MARK: - Sections

    private var filteredPlaylists: [LocalPlaylist] {
        guard selectedPlatform != .all else { return library.playlists }
        return library.playlists.filter { $0.platform == selectedPlatform }
    }

    private func platformColor(_ platform: PlaylistPlatform) -> Color {
        switch platform {
        case .netease: return Color(red: 0.85, green: 0.14, blue: 0.16)
        case .qqMusic: return Color(red: 0.14, green: 0.76, blue: 0.42)
        case .spotify: return Color(red: 0.11, green: 0.72, blue: 0.33)
        case .youtube: return Color(red: 0.94, green: 0.16, blue: 0.16)
        case .local, .all: return Color.appleMusicPink
        }
    }

    private var playlistsSection: some View {
        Section("播放列表（全平台统一）") {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(PlaylistPlatform.allCases) { platform in
                        let isSelected = selectedPlatform == platform
                        Button {
                            withAnimation(.spring(response: 0.28, dampingFraction: 0.82)) {
                                selectedPlatform = platform
                            }
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: platform.systemIcon)
                                    .font(.caption2)
                                Text(platform.rawValue)
                                    .font(.caption.weight(.semibold))
                            }
                            .padding(.horizontal, 11)
                            .padding(.vertical, 6)
                            .background(
                                isSelected ? platformColor(platform) : Color.secondary.opacity(0.16),
                                in: Capsule()
                            )
                            .foregroundStyle(isSelected ? Color.white : Color.primary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.vertical, 4)
            }
            .listRowInsets(EdgeInsets(top: 4, leading: 12, bottom: 4, trailing: 12))

            Button { showNewPlaylist = true } label: {
                Label("新建歌单", systemImage: "plus").foregroundStyle(Color.appleMusicPink)
            }
            Button { showSpotifyImport = true } label: {
                Label("导入 Spotify 公开歌单链接（免登录）", systemImage: "link").foregroundStyle(Color.appleMusicPink)
            }
            Button { showFileImporter = true } label: {
                Label("从「文件」导入 MP3 / M4A / FLAC", systemImage: "doc.badge.plus").foregroundStyle(Color.appleMusicPink)
            }
            if filteredPlaylists.isEmpty && selectedPlatform != .all {
                Text("暂无「\(selectedPlatform.rawValue)」歌单，可前往上方「插件同步歌单」一键导入。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            ForEach(filteredPlaylists) { playlist in
                Button {
                    openedPlaylist = playlist
                } label: {
                    HStack(spacing: 12) {
                        if let coverURL = playlist.tracks.first?.artworkURL {
                            ArtworkView(url: coverURL, size: 42, cornerRadius: 8)
                        } else {
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(platformColor(playlist.platform).opacity(0.18))
                                .frame(width: 42, height: 42)
                                .overlay {
                                    Image(systemName: playlist.platform.systemIcon)
                                        .foregroundStyle(platformColor(playlist.platform))
                                }
                        }
                        VStack(alignment: .leading, spacing: 3) {
                            Text(playlist.name)
                                .foregroundStyle(Color.primary)
                                .lineLimit(1)
                            HStack(spacing: 6) {
                                Text(playlist.platform.rawValue)
                                    .font(.system(size: 10, weight: .bold))
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 1.5)
                                    .background(platformColor(playlist.platform).opacity(0.18), in: Capsule())
                                    .foregroundStyle(platformColor(playlist.platform))
                                Text("\(playlist.tracks.count) 首歌曲")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                    }
                }
                .contextMenu {
                    Button("重命名") {
                        renameText = playlist.name
                        renamePlaylist = playlist
                    }
                    Button("删除", role: .destructive) {
                        library.deletePlaylist(playlist)
                    }
                }
            }
        }
    }

    private var artistsSection: some View {
        Section("艺人") {
            if library.artists.isEmpty {
                Text("还没有艺人。喜欢一首歌或把它加进歌单，这里就会出现它的艺人。")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(library.artists, id: \.self) { artist in
                    Button {
                        openedArtist = IdentifiableText(value: artist)
                    } label: {
                        HStack {
                            Image(systemName: "person.fill")
                                .foregroundStyle(.secondary)
                                .frame(width: 28)
                            Text(artist)
                            Spacer()
                            Text("\(library.tracks(forArtist: artist).count) 首")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .contextMenu {
                        Button(library.isArtistBlacklisted(artist) ? "移出黑名单" : "加入黑名单") {
                            library.toggleBlacklistArtist(artist)
                        }
                    }
                }
            }
        }
    }

    private var albumsSection: some View {
        Section("专辑") {
            if library.albums.isEmpty {
                Text("还没有专辑。喜欢一首歌或把它加进歌单，这里就会出现它的专辑。")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(library.albums, id: \.self) { album in
                    Button {
                        openedAlbum = IdentifiableText(value: album)
                    } label: {
                        HStack {
                            Image(systemName: "square.stack.fill")
                                .foregroundStyle(.secondary)
                                .frame(width: 28)
                            Text(album)
                            Spacer()
                            Text("\(library.tracks(forAlbum: album).count) 首")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
    }

    private var songsSection: some View {
        Section("歌曲") {
            if library.allKnownTracks.isEmpty {
                Text("还没有歌曲。去首页播一首演示歌曲，或在搜索里找一首喜欢的歌。")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(library.allKnownTracks) { track in
                    Button {
                        Task { await player.play(track: track, in: library.allKnownTracks) }
                    } label: {
                        TrackRow(track: track)
                    }
                    .contextMenu {
                        TrackMenuButtons(track: track) {
                            addSheetTrack = track
                        }
                    }
                }
            }
        }
    }

    private var likedSection: some View {
        Section("喜欢的歌曲") {
            if library.likedTracks.isEmpty {
                Text("还没有喜欢的歌曲。在播放器点爱心，或长按任意一首歌选「喜欢」。")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(library.likedTracks) { track in
                    Button {
                        Task { await player.play(track: track, in: library.likedTracks) }
                    } label: {
                        TrackRow(track: track)
                    }
                    .contextMenu {
                        TrackMenuButtons(track: track) {
                            addSheetTrack = track
                        }
                    }
                }
                .onDelete { offsets in
                    for index in offsets.sorted(by: >) {
                        library.toggleLike(library.likedTracks[index])
                    }
                }
            }
        }
    }

    private var downloadsSection: some View {
        Section("已下载") {
            if downloads.downloads.isEmpty {
                Text("还没有下载。长按一首歌或在播放器「…」里选「下载」，下载后离线也能播。")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(downloads.downloads) { entry in
                    Button {
                        Task { await player.play(track: entry.track, in: downloads.downloads.map { $0.track }) }
                    } label: {
                        HStack {
                            TrackRow(track: entry.track)
                            Text(ByteCountFormatter.string(fromByteCount: entry.sizeBytes, countStyle: .file))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .contextMenu {
                        Button("删除下载", role: .destructive) {
                            downloads.deleteDownload(entry.track)
                        }
                    }
                }
                .onDelete { offsets in
                    for index in offsets.sorted(by: >) {
                        downloads.deleteDownload(downloads.downloads[index].track)
                    }
                }
            }
        }
    }
}

// MARK: - Detail sheets

private struct LocalPlaylistDetailSheet: View {
    let playlist: LocalPlaylist
    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var library: LibraryStore
    @Environment(\.dismiss) private var dismiss
    @State private var addSheetTrack: Track?

    private var livePlaylist: LocalPlaylist {
        library.playlists.first(where: { $0.id == playlist.id }) ?? playlist
    }

    var body: some View {
        NavigationStack {
            Group {
                if livePlaylist.tracks.isEmpty {
                    Text("这个歌单还是空的。长按任意一首歌选「加入歌单」就能加进来。")
                        .foregroundStyle(.secondary)
                        .padding()
                } else {
                    List {
                        Button {
                            Task { await player.play(track: livePlaylist.tracks[0], in: livePlaylist.tracks) }
                        } label: {
                            Label("全部播放", systemImage: "play.fill")
                        }
                        ForEach(livePlaylist.tracks) { track in
                            Button {
                                Task { await player.play(track: track, in: livePlaylist.tracks) }
                            } label: {
                                TrackRow(track: track)
                            }
                            .contextMenu {
                                TrackMenuButtons(track: track) {
                                    addSheetTrack = track
                                }
                            }
                        }
                        .onDelete { offsets in
                            for index in offsets.sorted(by: >) {
                                library.removeFromPlaylist(livePlaylist.tracks[index], playlist: livePlaylist)
                            }
                        }
                    }
                    .listStyle(.plain)
                }
            }
            .navigationTitle(livePlaylist.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
            .sheet(item: $addSheetTrack) { track in
                AddToPlaylistSheet(track: track)
            }
        }
    }
}

private struct ArtistSongsSheet: View {
    let artist: String
    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var library: LibraryStore
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List(library.tracks(forArtist: artist)) { track in
                Button {
                    Task { await player.play(track: track, in: library.tracks(forArtist: artist)) }
                } label: {
                    TrackRow(track: track)
                }
            }
            .listStyle(.plain)
            .navigationTitle(artist)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
        }
    }
}

private struct AlbumSongsSheet: View {
    let album: String
    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var library: LibraryStore
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List(library.tracks(forAlbum: album)) { track in
                Button {
                    Task { await player.play(track: track, in: library.tracks(forAlbum: album)) }
                } label: {
                    TrackRow(track: track)
                }
            }
            .listStyle(.plain)
            .navigationTitle(album)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
        }
    }
}

private struct SpotifyPublicImportSheet: View {
    let onCompleted: (String) -> Void
    @EnvironmentObject private var library: LibraryStore
    @Environment(\.dismiss) private var dismiss
    @State private var linkText = ""
    @State private var isImporting = false
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            Form {
                Section("粘贴 Spotify 公开歌单链接或 ID") {
                    TextField("https://open.spotify.com/playlist/...", text: $linkText)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                    if let errorMessage {
                        Text(errorMessage).font(.footnote).foregroundStyle(Color.appleMusicPink)
                    }
                }
                Section {
                    Button {
                        Task { await runImport() }
                    } label: {
                        if isImporting {
                            ProgressView("正在解析歌单…")
                        } else {
                            Text("免登录导入歌单").foregroundStyle(Color.appleMusicPink)
                        }
                    }
                    .disabled(isImporting || linkText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                } footer: {
                    Text("无需配置 Spotify Client ID 或登录账号，直接解析公开歌单曲目并保存到本地资料库。")
                }
            }
            .navigationTitle("导入 Spotify 歌单")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } } }
        }
    }

    private func runImport() async {
        errorMessage = nil
        guard let id = PublicMetadataService.extractSpotifyPlaylistID(from: linkText) else {
            errorMessage = "无法识别 Spotify 歌单链接或 22 位 ID。"
            return
        }
        isImporting = true
        defer { isImporting = false }
        guard let imported = await PublicMetadataService.fetchPublicSpotifyPlaylist(id: id) else {
            errorMessage = "导入失败：请确认歌单为公开状态，且当前网络可访问 open.spotify.com。"
            return
        }
        library.importPlaylist(name: imported.name, tracks: imported.tracks)
        onCompleted("已导入歌单「\(imported.name)」（\(imported.tracks.count) 首）")
        dismiss()
    }
}

struct IdentifiableText: Identifiable, Hashable {
    let value: String
    var id: String { value }
}
