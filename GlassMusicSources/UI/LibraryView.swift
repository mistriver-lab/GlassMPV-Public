import SwiftUI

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

    var body: some View {
        NavigationStack {
            List {
                playlistsSection
                artistsSection
                albumsSection
                songsSection
                likedSection
                downloadsSection
            }
            .navigationTitle("我的音乐")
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

    private var playlistsSection: some View {
        Section("播放列表") {
            Button {
                showNewPlaylist = true
            } label: {
                Label("新建歌单", systemImage: "plus")
            }
            ForEach(library.playlists) { playlist in
                Button {
                    openedPlaylist = playlist
                } label: {
                    HStack {
                        Image(systemName: "music.note.list")
                            .foregroundStyle(Color.appleMusicPink)
                            .frame(width: 28)
                        Text(playlist.name)
                        Spacer()
                        Text("\(playlist.tracks.count) 首歌曲")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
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

struct IdentifiableText: Identifiable, Hashable {
    let value: String
    var id: String { value }
}
