import SwiftUI

// MARK: - Shared track actions (Apple Music 里长按 / "…" 出来的那套操作)
//
// FullPlayerView 的 "…" 菜单、搜索结果的长按菜单、资料库里的行菜单
// 都用同一套按钮，保证到处行为一致。
//
// 「新建歌单」不直接在这里弹 alert（菜单内容里弹框不稳）：父视图传
// onNewPlaylist 回调，自己弹 AddToPlaylistSheet；不传时只显示已有歌单。

struct TrackMenuButtons: View {
    let track: Track
    var onNewPlaylist: (() -> Void)?

    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var downloads: DownloadManager
    @EnvironmentObject private var player: AudioPlayerManager

    var body: some View {
        Button {
            library.toggleLike(track)
        } label: {
            Label(library.isLiked(track) ? "取消喜欢" : "喜欢", systemImage: library.isLiked(track) ? "heart.slash" : "heart")
        }
        Menu("加入歌单") {
            if library.playlists.isEmpty {
                Text("还没有歌单")
            } else {
                ForEach(library.playlists) { playlist in
                    Button(playlist.name) {
                        library.addToPlaylist(track, playlist: playlist)
                    }
                }
            }
            if let onNewPlaylist {
                Button("新建歌单…", action: onNewPlaylist)
            }
        }
        Button {
            if downloads.isDownloaded(track) {
                downloads.deleteDownload(track)
            } else {
                let isCurrent = track.id == player.currentTrack?.id
                let cachedURL = isCurrent ? player.lastResolvedURL : nil
                let cachedHeaders = isCurrent ? player.lastResolvedHeaders : [:]
                Task { await downloads.download(track, resolvedURL: cachedURL, headers: cachedHeaders) }
            }
        } label: {
            Label(downloads.isDownloaded(track) ? "删除下载" : "下载", systemImage: "arrow.down.circle")
        }
        Button {
            library.toggleBlacklistTrack(track)
        } label: {
            Label(library.isBlacklisted(track) ? "移出黑名单" : "加入黑名单", systemImage: "nosign")
        }
    }
}

// MARK: - Add-to-playlist sheet (点「加入歌单」时弹的列表)

struct AddToPlaylistSheet: View {
    let track: Track
    @EnvironmentObject private var library: LibraryStore
    @Environment(\.dismiss) private var dismiss
    @State private var showNewPlaylist = false
    @State private var newPlaylistName = ""

    var body: some View {
        NavigationStack {
            List {
                ForEach(library.playlists) { playlist in
                    Button {
                        library.addToPlaylist(track, playlist: playlist)
                        dismiss()
                    } label: {
                        HStack {
                            Text(playlist.name)
                            Spacer()
                            Text("\(playlist.tracks.count) 首歌曲")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                Button {
                    showNewPlaylist = true
                } label: {
                    Label("新建歌单", systemImage: "plus")
                }
            }
            .navigationTitle("加入歌单")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
            .alert("新建歌单", isPresented: $showNewPlaylist) {
                TextField("歌单名称", text: $newPlaylistName)
                Button("取消", role: .cancel) { newPlaylistName = "" }
                Button("创建并加入") {
                    let playlist = library.createPlaylist(name: newPlaylistName)
                    library.addToPlaylist(track, playlist: playlist)
                    newPlaylistName = ""
                    dismiss()
                }
            }
        }
    }
}
