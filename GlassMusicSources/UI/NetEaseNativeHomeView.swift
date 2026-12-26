import SwiftUI

// MARK: - 1:1 网易云音乐原版「推荐」主页视图

struct NetEaseNativeHomeView: View {
    let feed: PlatformNativeHomeFeed
    let isSignedIn: Bool
    let accountName: String?
    let onRequestLogin: () -> Void
    let onSyncAccount: () -> Void

    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var library: LibraryStore
    @State private var addSheetTrack: Track?

    private let brandRed = HomeRecommendationSource.netease.brandAccentColor

    private var dayNumber: String {
        "\(Calendar.current.component(.day, from: Date()))"
    }

    private var recommendShelf: NativeHomeShelf? {
        feed.shelves.first { $0.id == "ne:recommend" }
    }

    private var radarShelf: NativeHomeShelf? {
        feed.shelves.first { $0.id == "ne:radar" }
    }

    private var accountShelf: NativeHomeShelf? {
        feed.shelves.first { $0.id == "ne:account" }
    }

    private var chartShelf: NativeHomeShelf? {
        feed.shelves.first { $0.id == "ne:charts" }
    }

    private var genreShelf: NativeHomeShelf? {
        feed.shelves.first { $0.id == "ne:genres" }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            // 1. 账号绑定 / 同步状态横幅
            accountStatusBanner

            // 2. 网易云原版顶部圆形「金刚区」图标入口栏
            neteaseKingKongBar

            // 3. 原版网易云首屏核心卡：每日推荐（大日历红卡） + 私人漫游（黑胶电台卡）
            heroFeatureRow

            // 4. 原版推荐歌单横向卡（带播放量角标）
            if let shelf = recommendShelf, !shelf.cards.isEmpty {
                playlistShelfSection(title: shelf.title, cards: shelf.cards, showPlayCountBadge: true)
            }

            // 5. 独立「云村雷达歌单」货架（登录态专属算法雷达）
            if let shelf = radarShelf, !shelf.cards.isEmpty {
                playlistShelfSection(title: shelf.title, cards: shelf.cards, showPlayCountBadge: false)
            }

            // 6. 网易云标志性「根据你常听的风格推荐」3行横向单曲滑块
            if !feed.dailyTracks.isEmpty {
                threeRowSongPager(
                    title: isSignedIn ? "每日推荐单曲" : "云村红心热门单曲",
                    subtitle: isSignedIn ? "根据你的网易云听歌口味生成" : "绑定账号解锁专属日推",
                    tracks: feed.dailyTracks
                )
            }

            // 7. 登录态专属：我的网易云歌单
            if let shelf = accountShelf, !shelf.cards.isEmpty {
                playlistShelfSection(title: shelf.title, cards: shelf.cards, showPlayCountBadge: false)
            }

            // 8. 云音乐官方排行榜（原版前3首曲目预览大卡片）
            if let shelf = chartShelf, !shelf.cards.isEmpty {
                officialChartsPreviewSection(cards: shelf.cards)
            }

            // 9. 流派精选
            if let shelf = genreShelf, !shelf.cards.isEmpty {
                playlistShelfSection(title: shelf.title, cards: shelf.cards, showPlayCountBadge: false)
            }
        }
        .sheet(item: $addSheetTrack) { track in
            AddToPlaylistSheet(track: track)
        }
    }

    // MARK: - Account Banner

    private var accountStatusBanner: some View {
        HStack(spacing: 12) {
            Image(systemName: isSignedIn ? "checkmark.seal.fill" : "cloud.fill")
                .font(.title3)
                .foregroundStyle(isSignedIn ? brandRed : .white)
                .frame(width: 38, height: 38)
                .background(brandRed.opacity(isSignedIn ? 0.16 : 0.85), in: Circle())

            VStack(alignment: .leading, spacing: 2) {
                Text(isSignedIn ? "网易云已绑定\(accountName.map { " · \($0)" } ?? "")" : "绑定网易云音乐账号")
                    .font(.subheadline.weight(.semibold))
                Text(isSignedIn ? "已接通真实每日推荐、私人漫游与红心歌单同步" : "扫码或网页登录，同步我的歌单、红心与专属每日推荐")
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
            .foregroundStyle(isSignedIn ? brandRed : .white)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(isSignedIn ? brandRed.opacity(0.16) : brandRed, in: Capsule())
        }
        .padding(12)
        .liquidGlassCard(cornerRadius: 16)
        .padding(.horizontal, 20)
    }

    // MARK: - KingKong Quick Circle Bar (原版网易云顶部圆形金刚区)

    private var neteaseKingKongBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 20) {
                NavigationLink {
                    AppleMusicPlaylistDetailView(
                        playlistID: nil,
                        title: "每日推荐",
                        subtitle: isSignedIn ? "网易云账号每日更新" : "云音乐热门每日精选",
                        artworkURL: feed.dailyTracks.first?.artworkURL,
                        initialTracks: feed.dailyTracks,
                        accentTint: brandRed
                    )
                } label: {
                    kingKongItem(icon: nil, customText: dayNumber, label: "每日推荐")
                }
                .buttonStyle(ScalePressButtonStyle())

                Button {
                    let pool = feed.secondaryTracks.isEmpty ? feed.dailyTracks : feed.secondaryTracks
                    player.setShuffle(true)
                    if let first = ShuffleEngine.spreadTracks(pool).first {
                        Task { await player.play(track: first, in: pool) }
                    }
                } label: {
                    kingKongItem(icon: "dot.radiowaves.left.and.right", customText: nil, label: "私人漫游")
                }
                .buttonStyle(ScalePressButtonStyle())

                NavigationLink {
                    PlatformShelfGridView(
                        title: "网易云歌单广场",
                        cards: (recommendShelf?.cards ?? []) + (genreShelf?.cards ?? []),
                        accent: brandRed
                    )
                } label: {
                    kingKongItem(icon: "music.note.list", customText: nil, label: "歌单")
                }
                .buttonStyle(ScalePressButtonStyle())

                NavigationLink {
                    PlatformShelfGridView(
                        title: "云音乐排行榜",
                        cards: chartShelf?.cards ?? [],
                        accent: brandRed
                    )
                } label: {
                    kingKongItem(icon: "chart.bar.fill", customText: nil, label: "排行榜")
                }
                .buttonStyle(ScalePressButtonStyle())

                NavigationLink {
                    PlatformShelfGridView(
                        title: "云村雷达歌单",
                        cards: (radarShelf?.cards ?? []).isEmpty ? (recommendShelf?.cards ?? []) : (radarShelf?.cards ?? []),
                        accent: brandRed
                    )
                } label: {
                    kingKongItem(icon: "sparkles", customText: nil, label: "雷达歌单")
                }
                .buttonStyle(ScalePressButtonStyle())
            }
            .padding(.horizontal, 22)
        }
    }

    private func kingKongItem(icon: String?, customText: String?, label: String) -> some View {
        VStack(spacing: 6) {
            ZStack {
                Circle()
                    .fill(brandRed.opacity(0.18))
                    .frame(width: 48, height: 48)
                if let customText {
                    Text(customText)
                        .font(.system(size: 17, weight: .heavy, design: .rounded))
                        .foregroundStyle(brandRed)
                } else if let icon {
                    Image(systemName: icon)
                        .font(.system(size: 19, weight: .semibold))
                        .foregroundStyle(brandRed)
                }
            }
            Text(label)
                .font(.caption2.weight(.medium))
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - Hero Dual Cards (每日推荐 + 私人漫游)

    private var heroFeatureRow: some View {
        HStack(spacing: 12) {
            // 每日推荐（带大日历数字 + 点击进入完整日推歌单）
            NavigationLink {
                AppleMusicPlaylistDetailView(
                    playlistID: nil,
                    title: "每日推荐",
                    subtitle: isSignedIn ? "网易云账号每日更新 · \(feed.dailyTracks.count) 首" : "云音乐热门每日精选",
                    artworkURL: feed.dailyTracks.first?.artworkURL,
                    initialTracks: feed.dailyTracks,
                    accentTint: brandRed
                )
            } label: {
                ZStack(alignment: .bottomLeading) {
                    ArtworkView(url: feed.dailyTracks.first?.artworkURL, size: 170, cornerRadius: 16)
                        .frame(maxWidth: .infinity)
                        .frame(height: 152)
                        .clipped()
                    LinearGradient(
                        colors: [brandRed.opacity(0.45), Color.black.opacity(0.86)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(dayNumber)
                                .font(.system(size: 28, weight: .heavy, design: .rounded))
                                .foregroundStyle(.white)
                            Spacer()
                            Button {
                                if let first = feed.dailyTracks.first {
                                    Task { await player.play(track: first, in: feed.dailyTracks) }
                                }
                            } label: {
                                Image(systemName: "play.fill")
                                    .font(.caption.bold())
                                    .foregroundStyle(.black)
                                    .frame(width: 30, height: 30)
                                    .background(Color.white, in: Circle())
                            }
                            .buttonStyle(.plain)
                        }
                        Spacer()
                        Text("每日推荐")
                            .font(.headline.bold())
                            .foregroundStyle(.white)
                        Text("从你常听的口味出发")
                            .font(.caption2)
                            .foregroundStyle(.white.opacity(0.78))
                            .lineLimit(1)
                    }
                    .padding(14)
                }
                .frame(height: 152)
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            }
            .buttonStyle(ScalePressButtonStyle())

            // 私人漫游（私人FM）
            Button {
                let pool = feed.secondaryTracks.isEmpty ? feed.dailyTracks : feed.secondaryTracks
                player.setShuffle(true)
                let spread = ShuffleEngine.spreadTracks(pool)
                if let first = spread.first {
                    Task { await player.play(track: first, in: spread) }
                }
            } label: {
                ZStack(alignment: .bottomLeading) {
                    ArtworkView(url: feed.secondaryTracks.first?.artworkURL ?? feed.dailyTracks.dropFirst().first?.artworkURL, size: 170, cornerRadius: 16)
                        .frame(maxWidth: .infinity)
                        .frame(height: 152)
                        .clipped()
                    LinearGradient(
                        colors: [Color(red: 0.14, green: 0.24, blue: 0.44).opacity(0.65), Color.black.opacity(0.88)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Image(systemName: "record.circle.fill")
                                .font(.system(size: 24))
                                .foregroundStyle(.white.opacity(0.92))
                            Spacer()
                            Text("FM")
                                .font(.caption2.bold())
                                .foregroundStyle(.white)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(Color.white.opacity(0.20), in: Capsule())
                        }
                        Spacer()
                        Text("私人漫游")
                            .font(.headline.bold())
                            .foregroundStyle(.white)
                        Text("无限随心听 · 智能连播")
                            .font(.caption2)
                            .foregroundStyle(.white.opacity(0.78))
                            .lineLimit(1)
                    }
                    .padding(14)
                }
                .frame(height: 152)
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            }
            .buttonStyle(ScalePressButtonStyle())
        }
        .padding(.horizontal, 20)
    }

    // MARK: - Playlist Horizontal Shelf

    private func playlistShelfSection(title: String, cards: [NativeHomePlaylistCard], showPlayCountBadge: Bool) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(title)
                    .font(.title3.bold())
                Spacer()
                NavigationLink {
                    PlatformShelfGridView(title: title, cards: cards, accent: brandRed)
                } label: {
                    HStack(spacing: 2) {
                        Text("更多")
                        Image(systemName: "chevron.right")
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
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
                                accentTint: brandRed
                            )
                        } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                ZStack(alignment: .topTrailing) {
                                    ArtworkView(url: card.artworkURL, size: 128, cornerRadius: 12)
                                        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.white.opacity(0.08), lineWidth: 0.6))
                                    if showPlayCountBadge {
                                        HStack(spacing: 3) {
                                            Image(systemName: "play.fill")
                                                .font(.system(size: 8))
                                            Text(card.subtitle)
                                                .font(.system(size: 10, weight: .semibold))
                                                .lineLimit(1)
                                        }
                                        .foregroundStyle(.white)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 3)
                                        .background(Color.black.opacity(0.55), in: Capsule())
                                        .padding(6)
                                    }
                                }
                                Text(TextDisplayConverter.display(card.title))
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.primary)
                                    .lineLimit(2)
                                    .multilineTextAlignment(.leading)
                            }
                            .frame(width: 128, alignment: .leading)
                        }
                        .buttonStyle(ScalePressButtonStyle())
                    }
                }
                .padding(.horizontal, 20)
            }
        }
    }

    // MARK: - 3-Row Horizontal Track Pager (网易云标志性三行单曲横滑)

    private func threeRowSongPager(title: String, subtitle: String, tracks: [Track]) -> some View {
        let pages = stride(from: 0, to: min(tracks.count, 18), by: 3).map { idx in
            Array(tracks[idx..<min(idx + 3, tracks.count)])
        }

        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.title3.bold())
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button {
                    if let first = tracks.first {
                        Task { await player.play(track: first, in: tracks) }
                    }
                } label: {
                    Label("播放", systemImage: "play.fill")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(brandRed.opacity(0.85), in: Capsule())
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 20)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 14) {
                    ForEach(Array(pages.enumerated()), id: \.offset) { _, column in
                        VStack(spacing: 10) {
                            ForEach(column) { track in
                                HStack(spacing: 10) {
                                    Button {
                                        Task { await player.play(track: track, in: tracks) }
                                    } label: {
                                        HStack(spacing: 10) {
                                            ArtworkView(url: track.artworkURL, size: 48, cornerRadius: 8)
                                            VStack(alignment: .leading, spacing: 2) {
                                                Text(track.displayTitle)
                                                    .font(.subheadline.weight(.semibold))
                                                    .foregroundStyle(player.currentTrack?.id == track.id ? brandRed : .primary)
                                                    .lineLimit(1)
                                                Text(track.displayArtist)
                                                    .font(.caption)
                                                    .foregroundStyle(.secondary)
                                                    .lineLimit(1)
                                            }
                                            Spacer(minLength: 4)
                                        }
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)

                                    Button {
                                        addSheetTrack = track
                                    } label: {
                                        Image(systemName: "ellipsis")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .frame(width: 28, height: 28)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                        .frame(width: 292)
                    }
                }
                .padding(.horizontal, 20)
            }
        }
    }

    // MARK: - Official Charts Preview Cards (前3首榜单预览卡)

    private func officialChartsPreviewSection(cards: [NativeHomePlaylistCard]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("云音乐排行榜")
                .font(.title3.bold())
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
                                accentTint: brandRed
                            )
                        } label: {
                            VStack(alignment: .leading, spacing: 10) {
                                HStack {
                                    Text(card.title)
                                        .font(.headline.bold())
                                        .foregroundStyle(.primary)
                                    Spacer()
                                    Text("每日更新")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                                ForEach(Array(card.tracks.prefix(3).enumerated()), id: \.element.id) { idx, t in
                                    HStack(spacing: 8) {
                                        ArtworkView(url: t.artworkURL, size: 36, cornerRadius: 6)
                                        Text("\(idx + 1)")
                                            .font(.caption.bold())
                                            .foregroundStyle(idx == 0 ? brandRed : .secondary)
                                            .frame(width: 14)
                                        VStack(alignment: .leading, spacing: 1) {
                                            Text(t.displayTitle)
                                                .font(.caption.weight(.semibold))
                                                .foregroundStyle(.primary)
                                                .lineLimit(1)
                                            Text(t.displayArtist)
                                                .font(.caption2)
                                                .foregroundStyle(.secondary)
                                                .lineLimit(1)
                                        }
                                        Spacer(minLength: 0)
                                    }
                                }
                            }
                            .padding(14)
                            .frame(width: 276)
                            .liquidGlassCard(cornerRadius: 16)
                        }
                        .buttonStyle(ScalePressButtonStyle())
                    }
                }
                .padding(.horizontal, 20)
            }
        }
    }
}
