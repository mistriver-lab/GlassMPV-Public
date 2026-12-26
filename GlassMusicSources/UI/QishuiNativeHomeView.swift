import SwiftUI

// MARK: - 1:1 汽水音乐原版发现/电台主页视图

struct QishuiNativeHomeView: View {
    let feed: PlatformNativeHomeFeed
    let isSignedIn: Bool
    let accountName: String?
    let onRequestLogin: () -> Void
    let onSyncAccount: () -> Void

    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var library: LibraryStore
    @State private var spotlightIndex = 0
    @State private var addSheetTrack: Track?

    private let brandCyan = HomeRecommendationSource.qishui.brandAccentColor

    private var spotlightTrack: Track? {
        guard !feed.dailyTracks.isEmpty else { return nil }
        return feed.dailyTracks[spotlightIndex % feed.dailyTracks.count]
    }

    private var accountShelf: NativeHomeShelf? {
        feed.shelves.first { $0.id == "qishui:account" }
    }

    private var featuredShelf: NativeHomeShelf? {
        feed.shelves.first { $0.id == "qishui:featured" }
    }

    private var sceneShelf: NativeHomeShelf? {
        feed.shelves.first { $0.id == "qishui:scenes" }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            // 1. 账号绑定与同步横幅
            accountBanner

            // 2. 汽水音乐标志性沉浸式「发现单曲电台」大卡（支持直接切歌与红心）
            if let track = spotlightTrack {
                immersiveDiscoveryRadioCard(track: track)
            }

            // 3. 汽水场景/心情电台 2×2 色彩快捷格
            sceneRadioGrid

            // 4. 登录态专属：我的汽水歌单与抖音收藏
            if let shelf = accountShelf, !shelf.cards.isEmpty {
                qishuiShelfSection(title: shelf.title, cards: shelf.cards)
            }

            // 5. 汽水热歌单曲流
            if !feed.dailyTracks.isEmpty {
                hotFeedTracksSection
            }

            // 6. 汽水精选与实时分类歌单
            if let shelf = featuredShelf, !shelf.cards.isEmpty {
                qishuiShelfSection(title: shelf.title, cards: shelf.cards)
            }
            if let shelf = sceneShelf, !shelf.cards.isEmpty {
                qishuiShelfSection(title: shelf.title, cards: shelf.cards)
            }
        }
        .sheet(item: $addSheetTrack) { track in
            AddToPlaylistSheet(track: track)
        }
    }

    // MARK: - Account Banner

    private var accountBanner: some View {
        HStack(spacing: 12) {
            Image(systemName: isSignedIn ? "checkmark.seal.fill" : "bubbles.and.sparkles.fill")
                .font(.title3)
                .foregroundStyle(isSignedIn ? brandCyan : .black)
                .frame(width: 38, height: 38)
                .background(brandCyan.opacity(isSignedIn ? 0.16 : 0.92), in: Circle())

            VStack(alignment: .leading, spacing: 2) {
                Text(isSignedIn ? "汽水音乐已绑定\(accountName.map { " · \($0)" } ?? "")" : "绑定汽水音乐账号")
                    .font(.subheadline.weight(.semibold))
                Text(isSignedIn ? "已同步汽水我喜欢与抖音收藏歌单" : "登录后同步汽水/抖音收藏歌单与个性化电台")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            Button(isSignedIn ? "同步歌单" : "去绑定") {
                if isSignedIn {
                    onSyncAccount()
                } else {
                    onRequestLogin()
                }
            }
            .font(.caption.weight(.bold))
            .foregroundStyle(isSignedIn ? brandCyan : .black)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(isSignedIn ? brandCyan.opacity(0.16) : brandCyan, in: Capsule())
        }
        .padding(12)
        .liquidGlassCard(cornerRadius: 16)
        .padding(.horizontal, 20)
    }

    // MARK: - Immersive Discovery Radio Card

    private func immersiveDiscoveryRadioCard(track: Track) -> some View {
        let isLiked = library.isLiked(track)
        return ZStack(alignment: .bottomLeading) {
            FlexibleArtworkView(url: track.artworkURL, cornerRadius: 22)
            LinearGradient(
                colors: [Color.black.opacity(0.18), Color.black.opacity(0.55), Color.black.opacity(0.92)],
                startPoint: .top,
                endPoint: .bottom
            )

            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Label("汽水推荐电台", systemImage: "waveform")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.black)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(brandCyan, in: Capsule())
                    Spacer()
                    Button {
                        withAnimation(.spring(response: 0.3, dampingFraction: 0.82)) {
                            spotlightIndex = (spotlightIndex + 1) % max(1, feed.dailyTracks.count)
                        }
                    } label: {
                        Label("换一首", systemImage: "shuffle")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(Color.white.opacity(0.18), in: Capsule())
                    }
                    .buttonStyle(.plain)
                }

                Spacer()

                HStack(alignment: .bottom, spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(track.displayTitle)
                            .font(.title2.bold())
                            .foregroundStyle(.white)
                            .lineLimit(1)
                        Text(track.displayArtist)
                            .font(.subheadline)
                            .foregroundStyle(.white.opacity(0.80))
                            .lineLimit(1)
                    }
                    Spacer()
                    Button {
                        library.toggleLike(track)
                    } label: {
                        Image(systemName: isLiked ? "heart.fill" : "heart")
                            .font(.title3)
                            .foregroundStyle(isLiked ? Color.pink : .white)
                            .frame(width: 40, height: 40)
                            .background(Color.white.opacity(0.16), in: Circle())
                    }
                    .buttonStyle(.plain)

                    Button {
                        player.setShuffle(true)
                        Task { await player.play(track: track, in: feed.dailyTracks) }
                    } label: {
                        Image(systemName: "play.fill")
                            .font(.title3)
                            .foregroundStyle(.black)
                            .frame(width: 46, height: 46)
                            .background(brandCyan, in: Circle())
                    }
                    .buttonStyle(ScalePressButtonStyle(scale: 0.92))
                }
            }
            .padding(18)
        }
        .frame(height: 248)
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .padding(.horizontal, 20)
    }

    // MARK: - 2×2 Scene Radio Grid

    private var sceneRadioGrid: some View {
        let presets: [(title: String, subtitle: String, icon: String, colors: [Color], pool: [Track])] = [
            ("抖音热歌", "刷屏 BGM 连播", "flame.fill",
             [Color(red: 0.10, green: 0.52, blue: 0.56), Color(red: 0.06, green: 0.24, blue: 0.34)],
             featuredShelf?.cards.first?.tracks ?? feed.dailyTracks),
            ("飙升发现", "今日高热新声", "bolt.fill",
             [Color(red: 0.36, green: 0.22, blue: 0.58), Color(red: 0.16, green: 0.10, blue: 0.32)],
             feed.secondaryTracks.isEmpty ? feed.dailyTracks : feed.secondaryTracks),
            ("深夜漫游", "沉浸情绪微醺", "moon.stars.fill",
             [Color(red: 0.12, green: 0.22, blue: 0.44), Color(red: 0.06, green: 0.10, blue: 0.22)],
             ShuffleEngine.spreadTracks(feed.dailyTracks)),
            ("新歌速递", "每日流行新单", "sparkles",
             [Color(red: 0.48, green: 0.22, blue: 0.32), Color(red: 0.24, green: 0.10, blue: 0.16)],
             sceneShelf?.cards.first?.tracks ?? feed.dailyTracks)
        ]

        return LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
            ForEach(Array(presets.enumerated()), id: \.offset) { _, item in
                Button {
                    let pool = item.pool.isEmpty ? feed.dailyTracks : item.pool
                    if let first = pool.first {
                        player.setShuffle(true)
                        Task { await player.play(track: first, in: pool) }
                    }
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: item.icon)
                            .font(.title3)
                            .foregroundStyle(.white)
                            .frame(width: 34, height: 34)
                            .background(Color.white.opacity(0.16), in: Circle())
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.title)
                                .font(.subheadline.bold())
                                .foregroundStyle(.white)
                            Text(item.subtitle)
                                .font(.caption2)
                                .foregroundStyle(.white.opacity(0.76))
                                .lineLimit(1)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(12)
                    .background(
                        LinearGradient(colors: item.colors, startPoint: .topLeading, endPoint: .bottomTrailing),
                        in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                    )
                }
                .buttonStyle(ScalePressButtonStyle())
            }
        }
        .padding(.horizontal, 20)
    }

    // MARK: - Hot Feed Tracks

    private var hotFeedTracksSection: some View {
        let tracks = Array(feed.dailyTracks.prefix(12))
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("汽水热歌单曲流")
                    .font(.title3.bold())
                Spacer()
                Button("连播") {
                    if let first = tracks.first {
                        Task { await player.play(track: first, in: tracks) }
                    }
                }
                .font(.caption.weight(.bold))
                .foregroundStyle(.black)
                .padding(.horizontal, 12)
                .padding(.vertical, 5)
                .background(brandCyan, in: Capsule())
            }
            .padding(.horizontal, 20)

            VStack(spacing: 10) {
                ForEach(tracks.prefix(6)) { track in
                    HStack(spacing: 12) {
                        Button {
                            Task { await player.play(track: track, in: tracks) }
                        } label: {
                            HStack(spacing: 12) {
                                ArtworkView(url: track.artworkURL, size: 48, cornerRadius: 10)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(track.displayTitle)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(player.currentTrack?.id == track.id ? brandCyan : .primary)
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

                        Button {
                            addSheetTrack = track
                        } label: {
                            Image(systemName: "ellipsis")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .frame(width: 40, height: 40)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 20)
                }
            }
        }
    }

    // MARK: - Playlist Shelf

    private func qishuiShelfSection(title: String, cards: [NativeHomePlaylistCard]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(title)
                    .font(.title3.bold())
                Spacer()
                if cards.count > 2 {
                    NavigationLink {
                        PlatformShelfGridView(title: title, cards: cards, accent: brandCyan)
                    } label: {
                        Text("更多")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .padding(.horizontal, 20)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 12) {
                    ForEach(cards) { card in
                        NavigationLink {
                            AppleMusicPlaylistDetailView(
                                playlistID: nil,
                                title: card.title,
                                subtitle: card.subtitle,
                                artworkURL: card.artworkURL,
                                initialTracks: card.tracks,
                                accentTint: brandCyan
                            )
                        } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                ArtworkView(url: card.artworkURL, size: 142, cornerRadius: 12)
                                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.white.opacity(0.08), lineWidth: 0.6))
                                Text(TextDisplayConverter.display(card.title))
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.primary)
                                    .lineLimit(2)
                                    .multilineTextAlignment(.leading)
                                Text(card.subtitle)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            .frame(width: 142, alignment: .leading)
                        }
                        .buttonStyle(ScalePressButtonStyle())
                    }
                }
                .padding(.horizontal, 20)
            }
        }
    }
}
