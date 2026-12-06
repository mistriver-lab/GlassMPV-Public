import SwiftUI

/// Apple TV 风格网盘/媒体库海报与文件夹玻璃卡片
struct CloudMediaGridCard: View {
    let item: CloudMediaItem
    let historyEntry: WatchHistoryEntry?
    let isPinnedFolder: Bool
    let onTap: () -> Void
    let onPlayFromBeginning: () -> Void
    let onPlayPreferringAlt: () -> Void
    let onCacheOffline: () -> Void
    let onTogglePinFolder: (() -> Void)?

    var body: some View {
        Button(action: onTap) {
            VStack(alignment: .leading, spacing: 8) {
                ZStack(alignment: .bottomLeading) {
                    Color.clear
                        .frame(height: 102)
                        .overlay {
                            cardThumbnail
                        }
                        .clipped()
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .strokeBorder(Color.white.opacity(0.14), lineWidth: 0.7)
                        )

                    if item.isDirectory && isPinnedFolder {
                        Image(systemName: "star.fill")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(.yellow)
                            .padding(6)
                            .background(Color.black.opacity(0.55), in: Circle())
                            .padding(6)
                    } else if let historyEntry {
                        if historyEntry.isCompleted {
                            Label("已看完", systemImage: "checkmark.circle.fill")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(.green)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3)
                                .background(Color.black.opacity(0.65), in: Capsule())
                                .padding(6)
                        } else if historyEntry.positionSeconds >= 3.0, historyEntry.durationSeconds > 1.0 {
                            GeometryReader { geo in
                                ZStack(alignment: .leading) {
                                    Capsule().fill(Color.white.opacity(0.24))
                                    Capsule()
                                        .fill(Color.cyan)
                                        .frame(width: max(6, geo.size.width * historyEntry.progress))
                                }
                            }
                            .frame(height: 3.5)
                            .padding(.horizontal, 8)
                            .padding(.bottom, 7)
                        }
                    }
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text(item.name)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)

                    let detailText = [item.subtitle, item.formattedDurationString]
                        .filter { !$0.isEmpty }
                        .joined(separator: " · ")
                    if !detailText.isEmpty {
                        Text(detailText)
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .glassEffect(.regular.interactive(), in: .rect(cornerRadius: 18))
        }
        .buttonStyle(.plain)
        .contextMenu {
            if item.isDirectory, let onTogglePinFolder {
                Button(action: onTogglePinFolder) {
                    Label(isPinnedFolder ? "取消首页收藏" : "钉选到首页收藏", systemImage: isPinnedFolder ? "star.slash" : "star.fill")
                }
            } else if !item.isDirectory {
                Button(action: onTap) {
                    Label("智能默认流播放", systemImage: "play.fill")
                }
                if historyEntry != nil {
                    Button(action: onPlayFromBeginning) {
                        Label("从头开始播放", systemImage: "backward.end.fill")
                    }
                }
                Button(action: onPlayPreferringAlt) {
                    Label("备选转码流 (4K/HLS) 播放", systemImage: "sparkles.tv")
                }
                Button(action: onCacheOffline) {
                    Label("缓存到本地离线精播", systemImage: "arrow.down.circle")
                }
            }
        }
    }

    @ViewBuilder
    private var cardThumbnail: some View {
        if let artURL = item.artworkURL {
            AsyncImage(url: artURL) { phase in
                switch phase {
                case .success(let image):
                    image.resizable().scaledToFill()
                default:
                    fallbackCover
                }
            }
        } else {
            fallbackCover
        }
    }

    private var fallbackCover: some View {
        ZStack {
            LinearGradient(
                colors: item.isDirectory
                    ? [Color.cyan.opacity(0.26), Color.blue.opacity(0.14)]
                    : [Color.indigo.opacity(0.30), Color.purple.opacity(0.16)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            Image(systemName: item.isDirectory ? "folder.fill" : "play.circle.fill")
                .font(.system(size: 28, weight: .semibold))
                .foregroundStyle(item.isDirectory ? .cyan : .white.opacity(0.92))
        }
    }
}

/// 首页横向片源直达条（Apple TV 风格玻璃胶囊）
struct HomeQuickSourcesStrip: View {
    let coordinator: PlayerCoordinator
    @ObservedObject var mediaSourceStore: MediaSourceStore
    @ObservedObject var watchHistoryStore: WatchHistoryStore
    @ObservedObject var preferencesStore: UserPreferencesStore

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("片源直达").font(.title3.bold())
            GlassEffectContainer(spacing: 10) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        ForEach(mediaSourceStore.accounts) { account in
                            let accent: Color = account.kind == .emby ? .green : (account.kind == .quark ? .cyan : .indigo)
                            NavigationLink {
                                CloudDirectoryBrowserView(
                                    account: account, store: mediaSourceStore, watchHistoryStore: watchHistoryStore, preferencesStore: preferencesStore,
                                    showsCloseButton: false,
                                    onPlay: { request, seekTo in coordinator.openCloudStream(request, seekTo: seekTo) },
                                    onDownloadLocal: { localURL in coordinator.open(url: localURL, isSecurityScoped: false) }
                                )
                            } label: {
                                HStack(spacing: 8) {
                                    Image(systemName: account.kind.iconName).font(.callout.weight(.semibold)).foregroundStyle(accent)
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(account.name).font(.caption.weight(.bold)).foregroundStyle(.primary).lineLimit(1)
                                        Text(account.kind.shortBadge).font(.caption2).foregroundStyle(.secondary)
                                    }
                                }
                                .padding(.horizontal, 12).padding(.vertical, 9)
                                .glassEffect(.regular.interactive(), in: .rect(cornerRadius: 16))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        }
    }
}
