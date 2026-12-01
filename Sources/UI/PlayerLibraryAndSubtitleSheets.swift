import SwiftUI

// MARK: - Infuse-Style Watch History Cards & Sheet

struct ContinueWatchingCard: View {
    let entry: WatchHistoryEntry
    let thumbnailURL: URL?
    let onPlay: () -> Void
    let onPlayFromBeginning: () -> Void
    let onToggleCompleted: () -> Void
    let onDelete: () -> Void

    var body: some View {
        Button(action: onPlay) {
            ZStack(alignment: .bottomLeading) {
                backdropView
                    .frame(width: 248, height: 140)
                    .clipped()

                LinearGradient(
                    colors: [
                        Color.black.opacity(0.12),
                        Color.black.opacity(0.32),
                        Color.black.opacity(0.90)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )

                Image(systemName: "play.fill")
                    .font(.callout.weight(.bold))
                    .foregroundStyle(.white)
                    .frame(width: 38, height: 38)
                    .background(Color.black.opacity(0.45), in: Circle())
                    .overlay(Circle().strokeBorder(Color.white.opacity(0.30), lineWidth: 0.8))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                VStack(alignment: .leading, spacing: 0) {
                    HStack {
                        Text(entry.sourceBadge)
                            .font(.system(size: 9.5, weight: .bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(Color.black.opacity(0.55), in: Capsule())
                        Spacer()
                        Text(entry.remainingText)
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(entry.isCompleted ? .green : .cyan)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(Color.black.opacity(0.55), in: Capsule())
                    }
                    .padding(9)

                    Spacer()

                    VStack(alignment: .leading, spacing: 2) {
                        Text(entry.title)
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.white)
                            .lineLimit(1)

                        HStack(spacing: 4) {
                            Text(entry.timeProgressLabel)
                                .monospacedDigit()
                            Text("·")
                            Text(entry.relativeDateText())
                        }
                        .font(.system(size: 9.5))
                        .foregroundStyle(.white.opacity(0.78))
                        .lineLimit(1)
                    }
                    .padding(.horizontal, 10)
                    .padding(.bottom, 7)

                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Rectangle().fill(Color.white.opacity(0.22))
                            Rectangle()
                                .fill(entry.isCompleted ? Color.green : Color.cyan)
                                .frame(width: max(6, geo.size.width * entry.progress))
                        }
                    }
                    .frame(height: 3.5)
                }
            }
            .frame(width: 248, height: 140)
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.18), lineWidth: 0.8)
            )
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button(action: onPlay) {
                Label("继续播放", systemImage: "play.fill")
            }
            Button(action: onPlayFromBeginning) {
                Label("从头播放", systemImage: "backward.end.fill")
            }
            Button(action: onToggleCompleted) {
                Label(entry.isCompleted ? "标为未看完" : "标为已看完", systemImage: "checkmark.circle")
            }
            Button(role: .destructive, action: onDelete) {
                Label("移除记录", systemImage: "trash")
            }
        }
    }

    @ViewBuilder
    private var backdropView: some View {
        if let thumbURL = thumbnailURL,
           let uiImg = UIImage(contentsOfFile: thumbURL.path) {
            Image(uiImage: uiImg)
                .resizable()
                .scaledToFill()
        } else if let artStr = entry.artworkURLString,
                  let artURL = URL(string: artStr) {
            AsyncImage(url: artURL) { phase in
                switch phase {
                case .success(let image):
                    image.resizable().scaledToFill()
                default:
                    fallbackBackdrop
                }
            }
        } else {
            fallbackBackdrop
        }
    }

    private var fallbackBackdrop: some View {
        ZStack {
            LinearGradient(
                colors: [Color.cyan.opacity(0.26), Color.indigo.opacity(0.32), Color.black],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            Image(systemName: "play.rectangle.fill")
                .font(.title)
                .foregroundStyle(.white.opacity(0.25))
        }
    }
}

struct WatchHistorySheet: View {
    @ObservedObject var coordinator: PlayerCoordinator
    @ObservedObject private var watchHistoryStore: WatchHistoryStore
    @Environment(\.dismiss) private var dismiss

    init(coordinator: PlayerCoordinator) {
        self.coordinator = coordinator
        self._watchHistoryStore = ObservedObject(wrappedValue: coordinator.watchHistoryStore)
    }

    var body: some View {
        NavigationStack {
            List {
                if watchHistoryStore.entries.isEmpty {
                    ContentUnavailableView(
                        "暂无观看记录",
                        systemImage: "clock.arrow.circlepath",
                        description: Text("播放本地视频或云盘影片后将自动记录进度与剧照")
                    )
                } else {
                    ForEach(watchHistoryStore.entries) { entry in
                        Button {
                            dismiss()
                            coordinator.resumeFromHistory(entry)
                        } label: {
                            HStack(spacing: 12) {
                                historyThumb(entry)
                                    .frame(width: 96, height: 56)
                                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

                                VStack(alignment: .leading, spacing: 4) {
                                    Text(entry.title)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)

                                    HStack(spacing: 6) {
                                        Text(entry.sourceBadge)
                                            .font(.system(size: 10, weight: .bold))
                                            .foregroundStyle(.cyan)
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 2)
                                            .background(Color.cyan.opacity(0.15), in: Capsule())

                                        Text(entry.remainingText)
                                            .font(.caption2.weight(.medium))
                                            .foregroundStyle(entry.isCompleted ? .green : .secondary)

                                        Text("· \(entry.relativeDateText())")
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    }

                                    HStack(spacing: 8) {
                                        GeometryReader { geo in
                                            ZStack(alignment: .leading) {
                                                Capsule().fill(Color.white.opacity(0.14))
                                                Capsule()
                                                    .fill(entry.isCompleted ? Color.green : Color.cyan)
                                                    .frame(width: max(4, geo.size.width * entry.progress))
                                            }
                                        }
                                        .frame(height: 3.5)

                                        Text(entry.timeProgressLabel)
                                            .font(.caption2.monospacedDigit())
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            }
                            .padding(.vertical, 3)
                        }
                        .buttonStyle(.plain)
                        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                            Button(role: .destructive) {
                                watchHistoryStore.remove(id: entry.id)
                            } label: {
                                Label("删除", systemImage: "trash")
                            }
                            Button {
                                watchHistoryStore.markCompleted(id: entry.id, completed: !entry.isCompleted)
                            } label: {
                                Label(entry.isCompleted ? "标为未看" : "标为已看", systemImage: "checkmark")
                            }
                            .tint(.green)
                        }
                        .contextMenu {
                            Button {
                                dismiss()
                                coordinator.resumeFromHistory(entry)
                            } label: {
                                Label("断点续播", systemImage: "play.fill")
                            }
                            Button {
                                dismiss()
                                coordinator.resumeFromHistory(entry, fromBeginning: true)
                            } label: {
                                Label("从头开始", systemImage: "backward.end.fill")
                            }
                            Button(role: .destructive) {
                                watchHistoryStore.remove(id: entry.id)
                            } label: {
                                Label("删除记录", systemImage: "trash")
                            }
                        }
                    }
                }
            }
            .navigationTitle("观看记录")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    if !watchHistoryStore.entries.isEmpty {
                        Button("清空", role: .destructive) {
                            watchHistoryStore.clearAll()
                        }
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }

    @ViewBuilder
    private func historyThumb(_ entry: WatchHistoryEntry) -> some View {
        if let thumbURL = watchHistoryStore.thumbnailURL(for: entry),
           let uiImg = UIImage(contentsOfFile: thumbURL.path) {
            Image(uiImage: uiImg)
                .resizable()
                .scaledToFill()
        } else if let artStr = entry.artworkURLString, let artURL = URL(string: artStr) {
            AsyncImage(url: artURL) { phase in
                switch phase {
                case .success(let image):
                    image.resizable().scaledToFill()
                default:
                    placeholderRect
                }
            }
        } else {
            placeholderRect
        }
    }

    private var placeholderRect: some View {
        ZStack {
            Color.indigo.opacity(0.22)
            Image(systemName: "film.fill")
                .foregroundStyle(.white.opacity(0.45))
        }
    }
}

// MARK: - Native Subtitle Overlay & Control Sheet

struct SubtitleOverlayView: View {
    @ObservedObject var subtitleManager: SubtitleManager
    @ObservedObject var optical: OpticalFlowPlayerController
    let bottomInset: Double

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.12)) { _ in
            let lines = subtitleManager.displayLines(at: optical.currentTime)
            if !lines.isEmpty {
                VStack {
                    Spacer()
                    Text(lines.joined(separator: "\n"))
                        .font(.system(size: subtitleManager.style.fontSize, weight: .semibold, design: .rounded))
                        .foregroundStyle(foregroundColor(for: subtitleManager.style.colorPreset))
                        .multilineTextAlignment(.center)
                        .lineSpacing(3)
                        .shadow(color: .black.opacity(0.85), radius: 2.5, x: 0, y: 1)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 6)
                        .background(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(Color.black.opacity(subtitleManager.style.backgroundOpacity))
                        )
                        .padding(.horizontal, 24)
                        .padding(.bottom, subtitleManager.style.bottomPadding + bottomInset)
                }
            }
        }
    }

    private func foregroundColor(for preset: SubtitleColorPreset) -> Color {
        switch preset {
        case .white: return .white
        case .yellow: return Color(red: 1.0, green: 0.92, blue: 0.45)
        case .cyan: return .cyan
        }
    }
}

struct SubtitleSettingsSections: View {
    @ObservedObject var coordinator: PlayerCoordinator
    @ObservedObject var subtitleManager: SubtitleManager
    let onDismissForFilePicker: () -> Void

    var body: some View {
        Section("字幕轨道") {
            Toggle("显示字幕", isOn: $subtitleManager.isEnabled)

            if subtitleManager.isLoadingTrack {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("正在加载并解析字幕...")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            if let status = subtitleManager.statusMessage {
                Text(status)
                    .font(.caption2)
                    .foregroundStyle(.cyan)
            }

            if subtitleManager.availableTracks.isEmpty {
                Text("未发现内嵌或同目录字幕，可点击下方按钮导入本地 .srt / .ass / .vtt 字幕")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                Button {
                    subtitleManager.selectTrack(nil)
                } label: {
                    HStack {
                        Text("关闭字幕")
                        Spacer()
                        if subtitleManager.selectedTrackID == nil {
                            Image(systemName: "checkmark")
                                .foregroundStyle(.cyan)
                        }
                    }
                }

                ForEach(subtitleManager.availableTracks) { track in
                    Button {
                        let storeRef = coordinator.mediaSourceStore
                        subtitleManager.selectTrack(track) { accountID in
                            storeRef.secret(for: accountID)
                        }
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(track.displayName)
                                    .font(.subheadline)
                                    .foregroundStyle(.primary)
                                Text(track.detail)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            if subtitleManager.selectedTrackID == track.id {
                                Image(systemName: "checkmark.circle.fill")
                                    .foregroundStyle(.cyan)
                            }
                        }
                    }
                }
            }

            Button {
                onDismissForFilePicker()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                    coordinator.presentSubtitleFilePicker()
                }
            } label: {
                Label("导入外挂字幕 (.srt / .ass / .vtt)", systemImage: "doc.badge.plus")
                    .foregroundStyle(.cyan)
            }
        }

        Section("样式与同步微调") {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("字号大小")
                    Spacer()
                    Text("\(Int(subtitleManager.style.fontSize)) pt")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                Slider(value: $subtitleManager.style.fontSize, in: 14...34, step: 1)
                    .tint(.cyan)
            }

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("底部边距")
                    Spacer()
                    Text("\(Int(subtitleManager.style.bottomPadding)) pt")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                Slider(value: $subtitleManager.style.bottomPadding, in: 10...90, step: 2)
                    .tint(.cyan)
            }

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("背景不透明度")
                    Spacer()
                    Text("\(Int((subtitleManager.style.backgroundOpacity * 100).rounded()))%")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                Slider(value: $subtitleManager.style.backgroundOpacity, in: 0...0.85, step: 0.05)
                    .tint(.cyan)
            }

            Picker("字体颜色", selection: $subtitleManager.style.colorPreset) {
                ForEach(SubtitleColorPreset.allCases) { preset in
                    Text(preset.rawValue).tag(preset)
                }
            }
            .pickerStyle(.segmented)

            HStack {
                Text("时间偏移")
                Spacer()
                Button("-0.25s") {
                    subtitleManager.style.timeOffsetSeconds -= 0.25
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Text(String(format: "%+.2fs", subtitleManager.style.timeOffsetSeconds))
                    .font(.caption.monospacedDigit().weight(.semibold))
                    .frame(minWidth: 56)

                Button("+0.25s") {
                    subtitleManager.style.timeOffsetSeconds += 0.25
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                if abs(subtitleManager.style.timeOffsetSeconds) > 0.01 {
                    Button("归零") {
                        subtitleManager.style.timeOffsetSeconds = 0
                    }
                    .font(.caption2)
                }
            }
        }
    }
}

struct SubtitleControlSheet: View {
    @ObservedObject var coordinator: PlayerCoordinator
    @ObservedObject private var subtitleManager: SubtitleManager
    @Environment(\.dismiss) private var dismiss

    init(coordinator: PlayerCoordinator) {
        self.coordinator = coordinator
        self._subtitleManager = ObservedObject(wrappedValue: coordinator.subtitleManager)
    }

    var body: some View {
        NavigationStack {
            List {
                SubtitleSettingsSections(
                    coordinator: coordinator,
                    subtitleManager: subtitleManager,
                    onDismissForFilePicker: { dismiss() }
                )
            }
            .navigationTitle("字幕设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }
}

struct EpisodePlaylistSheet: View {
    @ObservedObject var coordinator: PlayerCoordinator
    @ObservedObject private var watchHistoryStore: WatchHistoryStore
    @Environment(\.dismiss) private var dismiss

    init(coordinator: PlayerCoordinator) {
        self.coordinator = coordinator
        self._watchHistoryStore = ObservedObject(wrappedValue: coordinator.watchHistoryStore)
    }

    var body: some View {
        NavigationStack {
            List {
                ForEach(Array(coordinator.activePlaylist.enumerated()), id: \.element.id) { index, item in
                    let isCurrent = (index == coordinator.activePlaylistIndex)
                    let history = coordinator.activeMediaRequest?.accountID.flatMap {
                        watchHistoryStore.entry(forCloudItemID: item.id, accountID: $0)
                    }
                    Button {
                        dismiss()
                        if !isCurrent {
                            coordinator.playEpisode(at: index)
                        }
                    } label: {
                        HStack(spacing: 12) {
                            Text("\(index + 1)")
                                .font(.caption.monospacedDigit().weight(.bold))
                                .foregroundStyle(isCurrent ? .black : .secondary)
                                .frame(width: 26, height: 26)
                                .background(
                                    isCurrent ? Color.cyan : Color.white.opacity(0.10),
                                    in: Circle()
                                )

                            VStack(alignment: .leading, spacing: 3) {
                                Text(item.name)
                                    .font(.subheadline.weight(isCurrent ? .bold : .medium))
                                    .foregroundStyle(isCurrent ? .cyan : .primary)
                                    .lineLimit(2)

                                HStack(spacing: 6) {
                                    if !item.subtitle.isEmpty {
                                        Text(item.subtitle)
                                    }
                                    if let history {
                                        Text("· \(history.remainingText)")
                                            .foregroundStyle(history.isCompleted ? .green : .cyan)
                                    }
                                }
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            }

                            Spacer()

                            if isCurrent {
                                Image(systemName: "waveform")
                                    .foregroundStyle(.cyan)
                            }
                        }
                        .padding(.vertical, 3)
                    }
                    .buttonStyle(.plain)
                }
            }
            .navigationTitle("剧集选集 (\(coordinator.activePlaylist.count))")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }
}
