import SwiftUI

// MARK: - 1:1 QQ音乐原版主页视图

struct QQMusicNativeHomeView: View {
    let feed: PlatformNativeHomeFeed
    let isSignedIn: Bool
    let accountName: String?
    let onRequestLogin: () -> Void
    let onSyncAccount: () -> Void

    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var library: LibraryStore
    @State private var selectedRegionChip = "全部"
    @State private var addSheetTrack: Track?

    private var accent: Color { Color.appleMusicPink }
    private var contrast: Color { Color.contrastOnAccent }

    private var plazaShelf: NativeHomeShelf? {
        feed.shelves.first { $0.id == "qq:plaza" }
    }

    private var accountShelf: NativeHomeShelf? {
        feed.shelves.first { $0.id == "qq:account" }
    }

    private var chartShelf: NativeHomeShelf? {
        feed.shelves.first { $0.id == "qq:charts" }
    }

    private var regionShelf: NativeHomeShelf? {
        feed.shelves.first { $0.id == "qq:regions" }
    }

    private var regionChips: [String] {
        var list = ["全部"]
        if let cards = regionShelf?.cards {
            for card in cards {
                let short = card.title.replacingOccurrences(of: "榜", with: "")
                if !list.contains(short) { list.append(short) }
            }
        }
        return list
    }

    private var filteredRegionCards: [NativeHomePlaylistCard] {
        let cards = regionShelf?.cards ?? []
        guard selectedRegionChip != "全部" else { return cards }
        return cards.filter { $0.title.contains(selectedRegionChip) }
    }

    private var todayBadge: String {
        let cal = Calendar.current
        return "\(cal.component(.month, from: Date()))月\(cal.component(.day, from: Date()))日"
    }

    /// 剔除已在「每日30首」展示过的曲目，避免下方单曲滑块与每日30首重复
    private var uniqueTasteTracks: [Track] {
        let dailyIDs = Set(feed.dailyTracks.map(\.id))
        let secondaryUnique = feed.secondaryTracks.filter { !dailyIDs.contains($0.id) }
        if !secondaryUnique.isEmpty {
            return secondaryUnique
        }
        var seen = dailyIDs
        var pool: [Track] = []
        for card in (plazaShelf?.cards ?? []) + (chartShelf?.cards ?? []) {
            for track in card.tracks where seen.insert(track.id).inserted {
                pool.append(track)
                if pool.count >= 18 { return pool }
            }
        }
        return pool
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            // 1. 仅未绑定时显示登录提示（已登录收起横幅，同步入口在右上角刷新长按菜单）
            if !isSignedIn {
                accountBanner
            }

            // 2. QQ音乐首屏核心双卡：每日30首 + 猜你喜欢电台
            heroCardsRow

            // 3. 差异化口味推荐（已剔除每日30首，避免上下重复）
            if !uniqueTasteTracks.isEmpty {
                tasteRecommendationsPager(tracks: uniqueTasteTracks)
            }

            // 4. 官方歌单广场（真实 musicu.fcg 推荐歌单，告别纯排行榜）
            if let shelf = plazaShelf, !shelf.cards.isEmpty {
                playlistShelfSection(title: shelf.title, cards: shelf.cards)
            }

            // 5. 登录态专属：我的 QQ 音乐歌单
            if let shelf = accountShelf, !shelf.cards.isEmpty {
                playlistShelfSection(title: shelf.title, cards: shelf.cards)
            }

            // 5. QQ音乐巅峰榜（原版左图右前3首曲目大卡）
            if let shelf = chartShelf, !shelf.cards.isEmpty {
                peakChartsSection(cards: shelf.cards)
            }

            // 6. 地区与分类精选（带顶部胶囊切换）
            if !filteredRegionCards.isEmpty {
                regionDiscoverySection
            }
        }
        .sheet(item: $addSheetTrack) { track in
            AddToPlaylistSheet(track: track)
        }
    }

    // MARK: - Account Banner (仅未登录态显示)

    private var accountBanner: some View {
        HStack(spacing: 12) {
            Image(systemName: "music.quarternote.3")
                .font(.title3)
                .foregroundStyle(.primary)
                .frame(width: 38, height: 38)
                .background(Color.primary.opacity(0.10), in: Circle())

            VStack(alignment: .leading, spacing: 2) {
                Text("绑定 QQ 音乐账号")
                    .font(.subheadline.weight(.semibold))
                Text("扫码或 QQ 号免密同步个人歌单、红心与专属推荐")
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

    // MARK: - Hero Row (每日30首 + 猜你喜欢电台)

    private var heroCardsRow: some View {
        HStack(spacing: 12) {
            NavigationLink {
                AppleMusicPlaylistDetailView(
                    playlistID: nil,
                    title: "每日30首",
                    subtitle: "QQ音乐今日精选更新",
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
                        Text(todayBadge)
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Color.white.opacity(0.20), in: Capsule())
                        Spacer()
                        Text("每日30首")
                            .font(.headline.bold())
                            .foregroundStyle(.white)
                        Text("今日已为你更新")
                            .font(.caption2)
                            .foregroundStyle(.white.opacity(0.78))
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
                .accessibilityLabel("播放每日30首")
            }

            Button {
                let pool = feed.secondaryTracks.isEmpty ? feed.dailyTracks : feed.secondaryTracks
                if let seed = pool.randomElement() {
                    Task { await player.startRadio(from: seed) }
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
                            Image(systemName: "dot.radiowaves.left.and.right")
                                .font(.title3)
                                .foregroundStyle(.white.opacity(0.92))
                            Spacer()
                            Text("雷达")
                                .font(.caption2.bold())
                                .foregroundStyle(.white)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(Color.white.opacity(0.18), in: Capsule())
                        }
                        Spacer()
                        Text("猜你喜欢")
                            .font(.headline.bold())
                            .foregroundStyle(.white)
                        Text("个性电台即刻开播")
                            .font(.caption2)
                            .foregroundStyle(.white.opacity(0.78))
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

    // MARK: - 3-Row Taste Recommendations Pager

    private func tasteRecommendationsPager(tracks: [Track]) -> some View {
        let cols = stride(from: 0, to: min(tracks.count, 18), by: 3).map { idx in
            Array(tracks[idx..<min(idx + 3, tracks.count)])
        }

        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(isSignedIn ? "大家都在听 · 结合你的口味" : "精选宝藏单曲")
                    .font(.title3.bold())
                Spacer()
                Button {
                    if let first = tracks.first {
                        Task { await player.play(track: first, in: tracks) }
                    }
                } label: {
                    Label("播放全部", systemImage: "play.fill")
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
                    ForEach(Array(cols.enumerated()), id: \.offset) { _, col in
                        VStack(spacing: 10) {
                            ForEach(col) { track in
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

    // MARK: - Peak Charts (左图右前3首预览大卡)

    private func peakChartsSection(cards: [NativeHomePlaylistCard]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("QQ音乐巅峰榜")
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
                            HStack(spacing: 12) {
                                ArtworkView(url: card.artworkURL, size: 92, cornerRadius: 12)
                                VStack(alignment: .leading, spacing: 6) {
                                    Text(card.title)
                                        .font(.subheadline.bold())
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                    ForEach(Array(card.tracks.prefix(3).enumerated()), id: \.element.id) { idx, t in
                                        HStack(spacing: 5) {
                                            Text("\(idx + 1)")
                                                .font(.caption2.bold())
                                                .foregroundStyle(idx == 0 ? accent : .secondary)
                                            Text("\(t.displayTitle) - \(t.displayArtist)")
                                                .font(.caption2)
                                                .foregroundStyle(.secondary)
                                                .lineLimit(1)
                                        }
                                    }
                                }
                                Spacer(minLength: 0)
                            }
                            .padding(12)
                            .frame(width: 290)
                            .liquidGlassCard(cornerRadius: 16)
                        }
                        .buttonStyle(ScalePressButtonStyle())
                    }
                }
                .padding(.horizontal, 20)
            }
        }
    }

    // MARK: - Region Discovery with Filter Chips

    private var regionDiscoverySection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("地区与风向广场")
                .font(.title3.bold())
                .padding(.horizontal, 20)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(regionChips, id: \.self) { chip in
                        let isSel = selectedRegionChip == chip
                        Button {
                            withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) {
                                selectedRegionChip = chip
                            }
                        } label: {
                            Text(chip)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(isSel ? contrast : .primary)
                                .padding(.horizontal, 13)
                                .padding(.vertical, 6)
                                .background(isSel ? accent : Color.primary.opacity(0.08), in: Capsule())
                        }
                        .buttonStyle(ScalePressButtonStyle(scale: 0.94))
                    }
                }
                .padding(.horizontal, 20)
            }

            playlistShelfSection(title: nil, cards: filteredRegionCards)
        }
    }

    private func playlistShelfSection(title: String?, cards: [NativeHomePlaylistCard]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            if let title {
                HStack {
                    Text(title)
                        .font(.title3.bold())
                    Spacer()
                    NavigationLink {
                        PlatformShelfGridView(title: title, cards: cards, accent: accent)
                    } label: {
                        Text("更多")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal, 20)
            }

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
