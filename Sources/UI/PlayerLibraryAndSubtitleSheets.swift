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
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background(Color(red: 0.06, green: 0.07, blue: 0.10).ignoresSafeArea())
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

// MARK: - Native Cinema Subtitle Overlay & Control Sheet

struct CinematicSubtitleBlock: View, Equatable {
    let lines: [StyledSubtitleLine]
    let style: SubtitleStyleSettings

    private static let outlineDirections: [(CGFloat, CGFloat)] = [
        (-1, 0), (1, 0), (0, -1), (0, 1),
        (-0.707, -0.707), (0.707, -0.707), (-0.707, 0.707), (0.707, 0.707)
    ]

    var body: some View {
        let baseColor = foregroundColor(for: style.colorPreset)
        let strokeRadius = CGFloat(max(0, style.outlineWidth)) * 0.68
        let shadowAlpha = min(1.0, max(0.0, style.shadowStrength))
        let bgAlpha = min(0.85, max(0.0, style.backgroundOpacity))

        VStack(spacing: 3) {
            ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                let lineSize = line.isSecondary
                    ? CGFloat(max(12.0, style.fontSize * 0.78))
                    : CGFloat(style.fontSize)
                let lineWeight: Font.Weight = line.isSecondary ? .regular : .medium
                let lineOpacity = line.isSecondary ? (style.textOpacity * 0.84) : style.textOpacity
                let font = Font.system(size: lineSize, weight: lineWeight, design: swiftUIDesign(for: style.fontDesign))

                ZStack {
                    if strokeRadius > 0.08 {
                        ZStack {
                            ForEach(0..<Self.outlineDirections.count, id: \.self) { idx in
                                let dir = Self.outlineDirections[idx]
                                Text(line.text)
                                    .font(font)
                                    .foregroundStyle(Color.black.opacity(0.76))
                                    .offset(x: dir.0 * strokeRadius, y: dir.1 * strokeRadius)
                            }
                        }
                        .blur(radius: 0.35)
                        .compositingGroup()
                    }

                    Text(line.text)
                        .font(font)
                        .foregroundStyle(baseColor.opacity(lineOpacity))
                        .shadow(
                            color: Color.black.opacity(0.68 * shadowAlpha),
                            radius: 2.2,
                            x: 0,
                            y: 1
                        )
                        .shadow(
                            color: Color.black.opacity(0.42 * shadowAlpha),
                            radius: 7.0,
                            x: 0,
                            y: 2.5
                        )
                }
                .multilineTextAlignment(.center)
                .lineSpacing(2)
            }
        }
        .padding(.horizontal, bgAlpha > 0.01 ? 12 : 0)
        .padding(.vertical, bgAlpha > 0.01 ? 5 : 0)
        .background {
            if bgAlpha > 0.01 {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [
                                Color.black.opacity(bgAlpha * 0.85),
                                Color.black.opacity(bgAlpha)
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
            }
        }
    }

    private func swiftUIDesign(for design: SubtitleFontDesign) -> Font.Design {
        switch design {
        case .sans: return .default
        case .serif: return .serif
        case .rounded: return .rounded
        }
    }

    private func foregroundColor(for preset: SubtitleColorPreset) -> Color {
        switch preset {
        case .softWhite: return Color(red: 0.94, green: 0.94, blue: 0.92)
        case .pureWhite: return .white
        case .yellow: return Color(red: 0.96, green: 0.88, blue: 0.56)
        case .cyan: return Color(red: 0.62, green: 0.92, blue: 0.98)
        }
    }
}

struct SubtitleOverlayView: View {
    @ObservedObject var subtitleManager: SubtitleManager
    @ObservedObject var optical: OpticalFlowPlayerController
    let bottomInset: Double

    var body: some View {
        GeometryReader { geo in
            let maxLineWidth = min(max(240, geo.size.width * 0.78), 680)
            TimelineView(.periodic(from: .now, by: 0.05)) { _ in
                let rawLines = subtitleManager.displayLines(at: optical.currentTime)
                let styledLines = SubtitleTextLayout.classifyLines(
                    rawLines,
                    bilingualHierarchy: subtitleManager.style.bilingualHierarchy
                )
                let bitmap = subtitleManager.displayBitmap(at: optical.currentTime)
                ZStack(alignment: .bottom) {
                    if let bitmap, let uiImage = bitmap.makeUIImage() {
                        let cw = max(1, CGFloat(bitmap.canvasWidth))
                        let ch = max(1, CGFloat(bitmap.canvasHeight))
                        Image(uiImage: uiImage)
                            .resizable()
                            .interpolation(.high)
                            .frame(
                                width: geo.size.width * CGFloat(bitmap.width) / cw,
                                height: geo.size.height * CGFloat(bitmap.height) / ch
                            )
                            .position(
                                x: geo.size.width * (CGFloat(bitmap.x) + CGFloat(bitmap.width) * 0.5) / cw,
                                y: geo.size.height * (CGFloat(bitmap.y) + CGFloat(bitmap.height) * 0.5) / ch
                            )
                    }
                    VStack {
                        Spacer()
                        if !styledLines.isEmpty {
                            CinematicSubtitleBlock(lines: styledLines, style: subtitleManager.style)
                                .equatable()
                                .frame(maxWidth: maxLineWidth)
                                .transition(.opacity)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(.bottom, subtitleManager.style.bottomPadding + bottomInset)
                    .animation(.easeOut(duration: 0.10), value: styledLines)
                    .animation(.easeOut(duration: 0.22), value: bottomInset)
                }
            }
        }
    }
}

struct SubtitleSettingsSections: View {
    let coordinator: PlayerCoordinator
    let subtitleManager: SubtitleManager
    let onDismissForFilePicker: () -> Void

    @State private var isEnabled: Bool = true
    @State private var availableTracks: [SubtitleTrackOption] = []
    @State private var selectedTrackID: String?
    @State private var isLoadingTrack: Bool = false
    @State private var isScanningCloudDirectory: Bool = false
    @State private var statusMessage: String?
    @State private var styleMirror: SubtitleStyleSettings = .default

    var body: some View {
        Group {
        Section("字幕轨道") {
            Toggle("显示字幕", isOn: Binding(
                get: { isEnabled },
                set: { isEnabled = $0; subtitleManager.isEnabled = $0 }
            ))

            if isScanningCloudDirectory {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("正在扫描原云盘目录字幕...")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            if isLoadingTrack {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("正在加载并解析字幕...")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            if let status = statusMessage {
                Text(status)
                    .font(.caption2)
                    .foregroundStyle(.cyan)
            }

            if availableTracks.isEmpty {
                if !isScanningCloudDirectory {
                    Text("未发现内嵌或同目录字幕，可点击下方按钮导入外挂字幕（支持 SRT/ASS/SSA/VTT/SUB/SUP/SMI/LRC/SBV/TXT 等）")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } else {
                Button {
                    subtitleManager.selectTrack(nil)
                    coordinator.recordSelectedSubtitleTrackID(nil)
                } label: {
                    HStack {
                        Text("关闭字幕")
                        Spacer()
                        if selectedTrackID == nil {
                            Image(systemName: "checkmark")
                                .foregroundStyle(.cyan)
                        }
                    }
                }

                ForEach(availableTracks) { track in
                    Button {
                        let storeRef = coordinator.mediaSourceStore
                        subtitleManager.selectTrack(track) { accountID in
                            storeRef.secret(for: accountID)
                        }
                        coordinator.recordSelectedSubtitleTrackID(track.id)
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
                            if selectedTrackID == track.id {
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
                Label("导入外挂字幕 (SRT/ASS/SUB/SUP/VTT/SMI/LRC...)", systemImage: "doc.badge.plus")
                    .foregroundStyle(.cyan)
            }
        }

        Section("影院融合预设与效果预览") {
            ZStack(alignment: .bottom) {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [
                                Color(red: 0.08, green: 0.13, blue: 0.20),
                                Color(red: 0.28, green: 0.34, blue: 0.42),
                                Color(red: 0.56, green: 0.52, blue: 0.44),
                                Color(red: 0.11, green: 0.12, blue: 0.16)
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .frame(height: 98)

                CinematicSubtitleBlock(
                    lines: SubtitleTextLayout.classifyLines(
                        ["这就是我想让你看到的画面\nThis is what I wanted you to see"],
                        bilingualHierarchy: styleMirror.bilingualHierarchy
                    ),
                    style: styleMirror
                )
                .padding(.horizontal, 10)
                .padding(.bottom, 10)
            }
            .drawingGroup()
            .listRowInsets(EdgeInsets(top: 8, leading: 12, bottom: 8, trailing: 12))

            HStack(spacing: 8) {
                ForEach(SubtitleAppearancePreset.allCases) { preset in
                    let isSelected = styleMirror.appearancePreset == preset
                    Button {
                        styleMirror.applyPreset(preset)
                    } label: {
                        Text(preset.rawValue)
                            .font(.caption.weight(.semibold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 7)
                            .background(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(isSelected ? Color.cyan.opacity(0.22) : Color.secondary.opacity(0.12))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .strokeBorder(isSelected ? Color.cyan : Color.clear, lineWidth: 1)
                            )
                            .foregroundStyle(isSelected ? .cyan : .primary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.vertical, 4)

            Toggle("双语自动分层 (中文主 / 英文次)", isOn: $styleMirror.bilingualHierarchy)
            Toggle("繁体转简体 (零依赖)", isOn: $styleMirror.convertTraditionalToSimplified)
            Picker("文本编码", selection: $styleMirror.preferredEncoding) {
                ForEach(SubtitleTextEncodingOption.allCases) { opt in
                    Text(opt.rawValue).tag(opt)
                }
            }

            Picker("字体风格", selection: $styleMirror.fontDesign) {
                ForEach(SubtitleFontDesign.allCases) { design in
                    Text(design.rawValue).tag(design)
                }
            }
            .pickerStyle(.segmented)

            Picker("字体颜色", selection: $styleMirror.colorPreset) {
                ForEach(SubtitleColorPreset.allCases) { preset in
                    Text(preset.rawValue).tag(preset)
                }
            }
            .pickerStyle(.segmented)
        }

        Section("样式与同步微调") {
            VStack(alignment: .leading, spacing: 6) {
                HStack { Text("字号大小"); Spacer(); Text("\(Int(styleMirror.fontSize)) pt").font(.caption.monospacedDigit()).foregroundStyle(.secondary) }
                Slider(value: $styleMirror.fontSize, in: 14...34, step: 1).tint(.cyan)
            }
            VStack(alignment: .leading, spacing: 6) {
                HStack { Text("柔边描边粗细"); Spacer(); Text(String(format: "%.1f px", styleMirror.outlineWidth)).font(.caption.monospacedDigit()).foregroundStyle(.secondary) }
                Slider(value: $styleMirror.outlineWidth, in: 0...3.0, step: 0.2).tint(.cyan)
            }
            VStack(alignment: .leading, spacing: 6) {
                HStack { Text("画面融合透明度"); Spacer(); Text("\(Int((styleMirror.textOpacity * 100).rounded()))%").font(.caption.monospacedDigit()).foregroundStyle(.secondary) }
                Slider(value: $styleMirror.textOpacity, in: 0.65...1.0, step: 0.02).tint(.cyan)
            }
            VStack(alignment: .leading, spacing: 6) {
                HStack { Text("阴影深度"); Spacer(); Text("\(Int((styleMirror.shadowStrength * 100).rounded()))%").font(.caption.monospacedDigit()).foregroundStyle(.secondary) }
                Slider(value: $styleMirror.shadowStrength, in: 0...1.0, step: 0.05).tint(.cyan)
            }
            VStack(alignment: .leading, spacing: 6) {
                HStack { Text("背景底衬 (0% 即无框)"); Spacer(); Text("\(Int((styleMirror.backgroundOpacity * 100).rounded()))%").font(.caption.monospacedDigit()).foregroundStyle(.secondary) }
                Slider(value: $styleMirror.backgroundOpacity, in: 0...0.85, step: 0.05).tint(.cyan)
            }
            VStack(alignment: .leading, spacing: 6) {
                HStack { Text("底部边距"); Spacer(); Text("\(Int(styleMirror.bottomPadding)) pt").font(.caption.monospacedDigit()).foregroundStyle(.secondary) }
                Slider(value: $styleMirror.bottomPadding, in: 8...90, step: 2).tint(.cyan)
            }

            HStack {
                Text("时间偏移")
                Spacer()
                Button("-0.25s") { styleMirror.timeOffsetSeconds -= 0.25 }.buttonStyle(.bordered).controlSize(.small)
                Text(String(format: "%+.2fs", styleMirror.timeOffsetSeconds)).font(.caption.monospacedDigit().weight(.semibold)).frame(minWidth: 56)
                Button("+0.25s") { styleMirror.timeOffsetSeconds += 0.25 }.buttonStyle(.bordered).controlSize(.small)
                if abs(styleMirror.timeOffsetSeconds) > 0.01 {
                    Button("归零") { styleMirror.timeOffsetSeconds = 0 }.font(.caption2)
                }
            }
        }
        }
        .onAppear {
            isEnabled = subtitleManager.isEnabled; availableTracks = subtitleManager.availableTracks
            selectedTrackID = subtitleManager.selectedTrackID; isLoadingTrack = subtitleManager.isLoadingTrack
            isScanningCloudDirectory = subtitleManager.isScanningCloudDirectory; statusMessage = subtitleManager.statusMessage
            styleMirror = subtitleManager.style
        }
        .onReceive(subtitleManager.$isEnabled.removeDuplicates()) { isEnabled = $0 }
        .onReceive(subtitleManager.$availableTracks) { availableTracks = $0 }
        .onReceive(subtitleManager.$selectedTrackID.removeDuplicates()) { selectedTrackID = $0 }
        .onReceive(subtitleManager.$isLoadingTrack.removeDuplicates()) { isLoadingTrack = $0 }
        .onReceive(subtitleManager.$isScanningCloudDirectory.removeDuplicates()) { isScanningCloudDirectory = $0 }
        .onReceive(subtitleManager.$statusMessage.removeDuplicates()) { statusMessage = $0 }
        .onReceive(subtitleManager.$style.removeDuplicates()) { if styleMirror != $0 { styleMirror = $0 } }
        .onChange(of: styleMirror) { _, next in if subtitleManager.style != next { subtitleManager.style = next } }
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
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background(Color(red: 0.06, green: 0.07, blue: 0.10).ignoresSafeArea())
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
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background(Color(red: 0.06, green: 0.07, blue: 0.10).ignoresSafeArea())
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
