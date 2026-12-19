import SwiftUI

// MARK: - Apple Music Standard Secondary Track Menu (ContextMenu + "..." Button)

struct TrackMenuButtons: View {
    let track: Track
    var onAddToPlaylist: () -> Void
    var onOpenArtist: ((String) -> Void)? = nil

    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var downloads: DownloadManager

    var body: some View {
        Section {
            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                player.playNext(track)
            } label: {
                Label("下一首播放", systemImage: "text.insert")
            }

            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                player.appendToQueue(track)
            } label: {
                Label("最后播放", systemImage: "text.append")
            }

            Button {
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                Task {
                    await player.startRadio(from: track)
                }
            } label: {
                Label("创建相似电台（无限推荐）", systemImage: "dot.radiowaves.left.and.right")
            }
        }

        Section {
            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                library.toggleLike(track)
            } label: {
                Label(
                    library.isLiked(track) ? "取消喜欢" : "喜欢",
                    systemImage: library.isLiked(track) ? "heart.slash" : "heart"
                )
            }

            Button(action: onAddToPlaylist) {
                Label("添加到歌单", systemImage: "text.badge.plus")
            }

            if downloads.isDownloaded(track) {
                Button(role: .destructive) {
                    downloads.deleteDownload(track)
                } label: {
                    Label("删除本地下载", systemImage: "trash")
                }
            } else if downloads.downloadingIDs.contains(track.id) {
                Label("正在下载…", systemImage: "arrow.down.circle")
            } else {
                Button {
                    Task {
                        let resolved = await AudioService.resolve(track)
                        await downloads.download(track, resolvedURL: resolved?.url, headers: resolved?.headers ?? [:])
                    }
                } label: {
                    Label("下载到本地", systemImage: "arrow.down.circle")
                }
            }
        }

        if let onOpenArtist, track.displayArtist != "未知艺人" {
            Section {
                Button {
                    onOpenArtist(ArtistNormalizer.primaryArtist(from: track.displayArtist))
                } label: {
                    Label("前往艺人：\(ArtistNormalizer.primaryArtist(from: track.displayArtist))", systemImage: "music.mic")
                }
            }
        }

        Section {
            Button(role: .destructive) {
                library.toggleBlacklistTrack(track)
            } label: {
                Label(
                    library.isTrackBlacklisted(track) ? "移出歌曲黑名单" : "不再推荐此歌曲",
                    systemImage: library.isTrackBlacklisted(track) ? "checkmark.circle" : "hand.raised"
                )
            }

            if track.displayArtist != "未知艺人" {
                let primary = ArtistNormalizer.primaryArtist(from: track.displayArtist)
                Button(role: .destructive) {
                    library.toggleBlacklistArtist(primary)
                } label: {
                    Label(
                        library.isArtistBlacklisted(primary) ? "移出艺人黑名单" : "不再推荐「\(primary)」",
                        systemImage: library.isArtistBlacklisted(primary) ? "person.crop.circle.badge.checkmark" : "person.crop.circle.badge.xmark"
                    )
                }
            }
        }
    }
}

// MARK: - Add to playlist sheet

struct AddToPlaylistSheet: View {
    let track: Track
    @EnvironmentObject private var library: LibraryStore
    @Environment(\.dismiss) private var dismiss
    @State private var newName = ""

    var body: some View {
        NavigationStack {
            List {
                Section("新建歌单") {
                    HStack {
                        TextField("输入歌单名称", text: $newName)
                        Button("创建") {
                            let created = library.createPlaylist(name: newName)
                            library.addToPlaylist(track, playlist: created)
                            dismiss()
                        }
                        .disabled(newName.trimmingCharacters(in: .whitespaces).isEmpty)
                        .foregroundStyle(Color.appleMusicPink)
                    }
                }
                if !library.playlists.isEmpty {
                    Section("添加到已有歌单") {
                        ForEach(library.playlists) { playlist in
                            Button {
                                library.addToPlaylist(track, playlist: playlist)
                                dismiss()
                            } label: {
                                HStack(spacing: 12) {
                                    ArtworkView(url: playlist.effectiveArtworkURL, size: 42, cornerRadius: 8)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(playlist.name).foregroundStyle(.primary)
                                        Text("\(playlist.tracks.count) 首歌曲")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                }
                            }
                        }
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .navigationTitle("添加到歌单")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
        }
    }
}
