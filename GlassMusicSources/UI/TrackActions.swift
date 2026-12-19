import SwiftUI

// MARK: - Apple Music Floating Liquid Glass HUD / Toast Center

@MainActor
final class GlassToastCenter: ObservableObject {
    static let shared = GlassToastCenter()

    struct ToastItem: Identifiable, Equatable {
        let id = UUID()
        let icon: String
        let title: String
        let subtitle: String?
        let tint: Color
    }

    @Published private(set) var current: ToastItem?
    private var dismissTask: Task<Void, Never>?

    func show(
        icon: String,
        title: String,
        subtitle: String? = nil,
        tint: Color = .appleMusicPink,
        duration: TimeInterval = 1.8
    ) {
        dismissTask?.cancel()
        withAnimation(.spring(response: 0.34, dampingFraction: 0.82)) {
            current = ToastItem(icon: icon, title: title, subtitle: subtitle, tint: tint)
        }
        dismissTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(max(0.6, duration) * 1_000_000_000))
            guard !Task.isCancelled else { return }
            withAnimation(.easeInOut(duration: 0.22)) {
                self?.current = nil
            }
        }
    }

    func dismiss() {
        dismissTask?.cancel()
        withAnimation(.easeInOut(duration: 0.18)) {
            current = nil
        }
    }
}

struct GlassToastOverlay: View {
    @ObservedObject private var center = GlassToastCenter.shared

    var body: some View {
        Group {
            if let item = center.current {
                HStack(spacing: 10) {
                    Image(systemName: item.icon)
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(item.tint)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(item.title)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        if let sub = item.subtitle, !sub.isEmpty {
                            Text(sub)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .glassEffect(.regular, in: .capsule)
                .shadow(color: .black.opacity(0.28), radius: 14, y: 6)
                .padding(.top, 8)
                .padding(.horizontal, 20)
                .transition(.move(edge: .top).combined(with: .opacity).combined(with: .scale(scale: 0.92)))
                .allowsHitTesting(false)
            }
        }
        .animation(.spring(response: 0.34, dampingFraction: 0.82), value: center.current?.id)
    }
}

// MARK: - Apple Music Rich ContextMenu Track Card Preview

struct TrackContextMenuPreview: View {
    let track: Track

    var body: some View {
        HStack(spacing: 12) {
            ArtworkView(url: track.artworkURL, size: 54, cornerRadius: 10)
                .shadow(color: .black.opacity(0.25), radius: 6, y: 3)
            VStack(alignment: .leading, spacing: 3) {
                Text(track.displayTitle)
                    .font(.headline)
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                Text(track.displayArtist)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                if !track.album.isEmpty {
                    Text(track.album)
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 4)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(width: 280, alignment: .leading)
        .background(.ultraThinMaterial)
    }
}

struct TrackRowAccessoryMenu: View {
    let track: Track
    var onAddToPlaylist: () -> Void
    var onOpenArtist: ((String) -> Void)? = nil

    var body: some View {
        Menu {
            TrackMenuButtons(
                track: track,
                onAddToPlaylist: onAddToPlaylist,
                onOpenArtist: onOpenArtist
            )
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: 32, height: 32)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

extension View {
    /// Apple Music standard rich context menu with track preview card + grouped actions.
    func appleMusicTrackContextMenu(
        track: Track,
        onAddToPlaylist: @escaping () -> Void,
        onOpenArtist: ((String) -> Void)? = nil
    ) -> some View {
        contextMenu {
            TrackMenuButtons(
                track: track,
                onAddToPlaylist: onAddToPlaylist,
                onOpenArtist: onOpenArtist
            )
        } preview: {
            TrackContextMenuPreview(track: track)
        }
    }
}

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
                GlassToastCenter.shared.show(icon: "text.insert", title: "已设为下一首播放", subtitle: track.displayTitle)
            } label: {
                Label("下一首播放", systemImage: "text.insert")
            }

            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                player.appendToQueue(track)
                GlassToastCenter.shared.show(icon: "text.append", title: "已加入队列末尾", subtitle: track.displayTitle)
            } label: {
                Label("最后播放", systemImage: "text.append")
            }

            Button {
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                GlassToastCenter.shared.show(icon: "dot.radiowaves.left.and.right", title: "正在创建相似电台", subtitle: track.displayTitle)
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
                let wasLiked = library.isLiked(track)
                library.toggleLike(track)
                GlassToastCenter.shared.show(
                    icon: wasLiked ? "heart.slash.fill" : "heart.fill",
                    title: wasLiked ? "已取消喜欢" : "已添加到喜欢",
                    subtitle: track.displayTitle
                )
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
                    GlassToastCenter.shared.show(icon: "trash.fill", title: "已删除本地下载", subtitle: track.displayTitle)
                } label: {
                    Label("删除本地下载", systemImage: "trash")
                }
            } else if downloads.downloadingIDs.contains(track.id) {
                Label("正在下载…", systemImage: "arrow.down.circle")
            } else {
                Button {
                    GlassToastCenter.shared.show(icon: "arrow.down.circle.fill", title: "已开始离线下载", subtitle: track.displayTitle)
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
                let wasBlocked = library.isTrackBlacklisted(track)
                library.toggleBlacklistTrack(track)
                GlassToastCenter.shared.show(
                    icon: wasBlocked ? "checkmark.circle.fill" : "hand.raised.fill",
                    title: wasBlocked ? "已移出歌曲黑名单" : "已减少类似推荐",
                    subtitle: track.displayTitle
                )
            } label: {
                Label(
                    library.isTrackBlacklisted(track) ? "移出歌曲黑名单" : "不再推荐此歌曲",
                    systemImage: library.isTrackBlacklisted(track) ? "checkmark.circle" : "hand.raised"
                )
            }

            if track.displayArtist != "未知艺人" {
                let primary = ArtistNormalizer.primaryArtist(from: track.displayArtist)
                Button(role: .destructive) {
                    let wasBlocked = library.isArtistBlacklisted(primary)
                    library.toggleBlacklistArtist(primary)
                    GlassToastCenter.shared.show(
                        icon: wasBlocked ? "person.crop.circle.badge.checkmark" : "person.crop.circle.badge.xmark",
                        title: wasBlocked ? "已移出艺人黑名单" : "不再推荐「\(primary)」"
                    )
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
                            GlassToastCenter.shared.show(icon: "checkmark.circle.fill", title: "已添加到「\(created.name)」", subtitle: track.displayTitle)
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
                                GlassToastCenter.shared.show(icon: "checkmark.circle.fill", title: "已添加到「\(playlist.name)」", subtitle: track.displayTitle)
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
