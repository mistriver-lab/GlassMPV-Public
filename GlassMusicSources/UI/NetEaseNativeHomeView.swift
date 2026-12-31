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

    private var accent: Color { Color.appleMusicPink }
    private var contrast: Color { Color.contrastOnAccent }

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

    /// 剔除已在「每日推荐」大卡展示过的曲目，避免首页下方单曲滑块与每日推荐重复
    private var uniqueDiscoveryTracks: [Track] {
        let dailyIDs = Set(feed.dailyTracks.map(\.id))
        let secondaryUnique = feed.secondaryTracks.filter { !dailyIDs.contains($0.id) }
        if !secondaryUnique.isEmpty {
            return secondaryUnique
        }
        // Fallback: 从推荐歌单中抽取不与每日推荐重复的单曲，绝不重复平铺 dailyTracks
        var seen = dailyIDs
        var pool: [Track] = []
        for card in (recommendShelf?.cards ?? []) + (radarShelf?.cards ?? []) {
            for track in card.tracks where seen.insert(track.id).inserted {
                pool.append(track)
                if pool.count >= 18 { return pool }
            }
        }
        return pool
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            // 1. 仅未绑定时提示登录（已登录态收起横幅，同步入口收口至右上角刷新长按菜单）
            if !isSignedIn {
                accountStatusBanner
            }

            // 2. 首屏核心双卡：每日推荐（大日历卡） + 私人漫游（黑胶电台卡）
            heroFeatureRow

            // 3. 精简快捷胶囊（去除与上方双卡重复的每日推荐/私人漫游，仅保留歌单/排行/雷达）
            neteaseQuickPillsBar

            // 4. 原版推荐歌单横向卡（带播放量角标）
            if let shelf = recommendShelf, !shelf.cards.isEmpty {
                playlistShelfSection(title: shelf.title, cards: shelf.cards, showPlayCountBadge: true)
            }

            // 5. 独立「云村雷达歌单」货架（登录态专属算法雷达）
            if let shelf = radarShelf, !shelf.cards.isEmpty {
                playlistShelfSection(title: shelf.title, cards: shelf.cards, showPlayCountBadge: false)
            }

            // 6. 差异化「风格发现」3行横向单曲滑块（已与每日推荐去重，不重复展示）
            if !uniqueDiscoveryTracks.isEmpty {
                threeRowSongPager(
                    title: isSignedIn ? "私人漫游 · 精选单曲" : "云村宝藏单曲",
                    subtitle: "与每日推荐去重后的延伸发现",
                    tracks: uniqueDiscoveryTracks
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

    // MARK: - Account Banner (仅未登录态显示)

    private var accountStatusBanner: some View {
        HStack(spacing: 12) {
            Image(systemName: "cloud.fill")
                .font(.title3)
                .foregroundStyle(.primary)
                .frame(width: 38, height: 38)
                .background(Color.primary.opacity(0.10), in: Circle())

            VStack(alignment: .leading, spacing: 2) {
                Text("绑定网易云音乐账号")
                    .font(.subheadline.weight(.semibold))
                Text("扫码或网页登录，同步我的歌单、红心与专属每日推荐")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            Button("去绑定") {
                onRequestLogin()
            }
            .font(.caption.weight(.bold))
            .foregroundStyle(contrast)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(accent, in: Capsule())
        }
        .padding(12)
        .liquidGlassCard(cornerRadius: 16)
        .padding(.horizontal, 20)
    }

    // MARK: - Compact Quick Pills (仅保留不与双主卡重复的功能入口)

    private var neteaseQuickPillsBar: some View {
        HStack(spacing: 10) {
            NavigationLink {
                PlatformShelfGridView(
                    title: "网易云歌单广场",
                    cards: (recommendShelf?.cards ?? []) + (genreShelf?.cards ?? []),
                    accent: accent
                )
            } label: {
                quickPillLabel(icon: "music.note.list", title: "歌单广场")
            }
            .buttonStyle(ScalePressButtonStyle())

            NavigationLink {
                PlatformShelfGridView(
                    title: "云音乐排行榜",
                    cards: chartShelf?.cards ?? [],
                    accent: accent
                )
            } label: {
                quickPillLabel(icon: "chart.bar.fill", title: "排行榜")
            }
            .buttonStyle(ScalePressButtonStyle())

            NavigationLink {
                PlatformShelfGridView(
                    title: "云村雷达歌单",
                    cards: (radarShelf?.cards ?? []).isEmpty ? (recommendShelf?.cards ?? []) : (radarShelf?.cards ?? []),
                    accent: accent
                )
            } label: {
                quickPillLabel(icon: "sparkles", title: "雷达歌单")
            }
            .buttonStyle(ScalePressButtonStyle())
        }
        .padding(.horizontal, 20)
    }

    private func quickPillLabel(icon: String, title: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon)
                .font(.caption.weight(.semibold))
            Text(title)
                .font(.caption.weight(.semibold))
                .lineLimit(1)
        }
        .foregroundStyle(.primary)
        .frame(maxWidth: .infinity)
        .frame(height: 38)
        .glassEffect(.regular.interactive(), in: .capsule)
    }

    // MARK: - Hero Dual Cards (每日推荐 + 私人漫游)

    private var heroFeatureRow: some View {
        HStack(spacing: 12) {
            // 每日推荐（带大日历数字 + 点击进入完整日推歌单；外层叠加独立快播按钮避免与 NavigationLink 冲突）
            NavigationLink {
                AppleMusicPlaylistDetailView(
                    playlistID: nil,
                    title: "每日推荐",
                    subtitle: isSignedIn ? "网易云账号每日更新 · \(feed.dailyTracks.count) 首" : "云音乐热门每日精选",
                    artworkURL: feed.dailyTracks.first?.artworkURL,
                    initialTracks: feed.dailyTracks,
                    accentTint: accent
                )
            } label: {
                ZStack(alignment: .bottomLeading) {
                    FlexibleArtworkView(url: feed.dailyTracks.first?.artworkURL, cornerRadius: 16)
                    LinearGradient(
                        colors: [Color.black.opacity(0.24), Color.black.opacity(0.86)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    VStack(alignment: .leading, spacing: 4) {
                        Text(dayNumber)
                            .font(.system(size: 28, weight: .heavy, design: .rounded))
                            .foregroundStyle(.white)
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
            .overlay(alignment: .topTrailing) {
                Button {
                    if let first = feed.dailyTracks.first {
                        Task { await player.play(track: first, in: feed.dailyTracks) }
                    }
                } label: {
                    Image(systemName: "play.fill")
                        .font(.caption.bold())
                        .foregroundStyle(.black)
                        .frame(width: 32, height: 32)
                        .background(Color.white, in: Circle())
                        .shadow(color: .black.opacity(0.25), radius: 4, y: 2)
                }
                .buttonStyle(ScalePressButtonStyle(scale: 0.90))
                .padding(12)
                .accessibilityLabel("播放每日推荐")
            }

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
                    FlexibleArtworkView(url: feed.secondaryTracks.first?.artworkURL ?? feed.dailyTracks.dropFirst().first?.artworkURL, cornerRadius: 16)
                    LinearGradient(
                        colors: [Color.black.opacity(0.24), Color.black.opacity(0.88)],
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
                    PlatformShelfGridView(title: title, cards: cards, accent: accent)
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
                                accentTint: accent
                            )
                        } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                ZStack(alignment: .topTrailing) {
                                    ArtworkView(url: card.artworkURL, size: 142, cornerRadius: 12)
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
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.primary)
                                    .lineLimit(2)
                                    .multilineTextAlignment(.leading)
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
                        .foregroundStyle(contrast)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(accent, in: Capsule())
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
                                                    .foregroundStyle(player.currentTrack?.id == track.id ? accent : .primary)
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
                                            .font(.subheadline)
                                            .foregroundStyle(.secondary)
                                            .frame(width: 40, height: 40)
                                            .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                        .frame(width: 316)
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
                                accentTint: accent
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
                                            .foregroundStyle(idx == 0 ? accent : .secondary)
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
