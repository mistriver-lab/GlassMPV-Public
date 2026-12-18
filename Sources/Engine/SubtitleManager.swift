import AVFoundation
import Combine
import CoreMedia
import Foundation

final class LegibleOutputBridge: NSObject, AVPlayerItemLegibleOutputPushDelegate, @unchecked Sendable {
    private let onLines: @Sendable ([String]) -> Void

    init(onLines: @escaping @Sendable ([String]) -> Void) {
        self.onLines = onLines
        super.init()
    }

    func legibleOutput(
        _ output: AVPlayerItemLegibleOutput,
        didOutputAttributedStrings strings: [NSAttributedString],
        nativeSampleBuffers nativeSamples: [Any],
        forItemTime itemTime: CMTime
    ) {
        let lines = strings
            .map { $0.string.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        onLines(lines)
    }
}

@MainActor
final class SubtitleManager: ObservableObject {
    @Published var isEnabled: Bool = true
    @Published var availableTracks: [SubtitleTrackOption] = []
    @Published var selectedTrackID: String?
    @Published var style: SubtitleStyleSettings {
        didSet {
            persistStyle()
            if oldValue.preferredEncoding != style.preferredEncoding {
                ffmpegSubtitleEncodingHandler?(style.preferredEncoding)
                if let rawData = lastLoadedSubtitleRawData {
                    loadedCues = SubtitleParser.parse(
                        data: rawData,
                        fileExtension: lastLoadedSubtitleExtension,
                        preferredEncoding: style.preferredEncoding
                    )
                }
            }
        }
    }
    @Published var isLoadingTrack: Bool = false
    @Published var isScanningCloudDirectory: Bool = false
    @Published var statusMessage: String?
    @Published var embeddedLiveLines: [String] = []
    @Published private(set) var ffmpegActiveBitmap: FFmpegSubtitleBitmapFrame?
    private var ffmpegLiveBitmaps: [FFmpegSubtitleBitmapFrame] = []
    private var ffmpegLiveCues: [(id: Int, start: Double, expiresAt: Double, lines: [String])] = []
    private var ffmpegLiveCueSeq: Int = 0
    private var lastDisplayMediaTime: Double = -1
    var ffmpegSubtitleSelectionHandler: ((Int?) -> Void)?
    var ffmpegSubtitleEncodingHandler: ((SubtitleTextEncodingOption) -> Void)?

    private(set) var loadedCues: [SubtitleCue] = []
    private var lastLoadedSubtitleRawData: Data?
    private var lastLoadedSubtitleExtension: String = ""

    private let styleDefaultsKey = "glassmpv.subtitle.style.v2"
    private let legacyStyleDefaultsKey = "glassmpv.subtitle.style.v1"
    private let styleDefaults: UserDefaults
    var activePlayerItem: AVPlayerItem?
    private var activeLocalURL: URL?
    private var activeLegibleGroup: AVMediaSelectionGroup?
    var activeLegibleOutput: AVPlayerItemLegibleOutput?
    var legibleBridge: LegibleOutputBridge?
    private var loadGeneration: UInt64 = 0
    private var isAutoSelectedTrack: Bool = false
    private var deferredPreferredFFmpegTrackID: String?

    init(defaults: UserDefaults = .standard) {
        self.styleDefaults = defaults
        if let data = defaults.data(forKey: styleDefaultsKey),
           let decoded = try? JSONDecoder().decode(SubtitleStyleSettings.self, from: data) {
            self.style = decoded
        } else if let legacyData = defaults.data(forKey: legacyStyleDefaultsKey),
                  var migrated = try? JSONDecoder().decode(SubtitleStyleSettings.self, from: legacyData) {
            if abs(migrated.backgroundOpacity - 0.45) < 0.02 {
                migrated.backgroundOpacity = 0.0
                migrated.outlineWidth = 1.6
                migrated.shadowStrength = 0.85
                migrated.textOpacity = 0.94
                migrated.appearancePreset = .cinemaSoft
            }
            self.style = migrated
            persistStyle()
        } else {
            self.style = .default
        }
    }

    private func persistStyle() {
        if let encoded = try? JSONEncoder().encode(style) {
            styleDefaults.set(encoded, forKey: styleDefaultsKey)
        }
    }

    var activeTrack: SubtitleTrackOption? {
        guard let selectedTrackID else { return nil }
        return availableTracks.first { $0.id == selectedTrackID }
    }

    func resetForNewMedia() {
        loadGeneration &+= 1
        detachLegibleOutput()
        activePlayerItem = nil
        activeLocalURL = nil
        activeLegibleGroup = nil
        availableTracks.removeAll(); selectedTrackID = nil; isAutoSelectedTrack = false; deferredPreferredFFmpegTrackID = nil
        if style.preferredEncoding != .auto { style.preferredEncoding = .auto }
        loadedCues.removeAll(); lastLoadedSubtitleRawData = nil; lastLoadedSubtitleExtension = ""
        embeddedLiveLines.removeAll(); ffmpegLiveCues.removeAll(); ffmpegLiveBitmaps.removeAll(); ffmpegActiveBitmap = nil
        lastDisplayMediaTime = -1
        isLoadingTrack = false; isScanningCloudDirectory = false; statusMessage = nil
    }

    func attachFFmpegEmbeddedTracks(_ tracks: [SubtitleTrackOption]) {
        guard !tracks.isEmpty else { return }
        for opt in tracks where !availableTracks.contains(where: { $0.id == opt.id }) { availableTracks.append(opt) }
        if let savedID = deferredPreferredFFmpegTrackID,
           (selectedTrackID == nil || isAutoSelectedTrack),
           let savedTrack = availableTracks.first(where: { $0.id == savedID }) {
            deferredPreferredFFmpegTrackID = nil
            selectTrack(savedTrack, isAutoSelection: false)
            return
        }
        guard selectedTrackID == nil,
              let preferred = tracks.max(by: { Self.ffmpegEmbeddedTrackScore($0) < Self.ffmpegEmbeddedTrackScore($1) }) else { return }
        selectTrack(preferred, isAutoSelection: true)
    }

    private nonisolated static func ffmpegEmbeddedTrackScore(_ track: SubtitleTrackOption) -> Int {
        var score = track.detail.contains("图形") ? 0 : 20
        var text = "\(track.displayName) \(track.detail)".lowercased()
        if case .embedded(_, let lang, _) = track.source { text += " \(lang.lowercased())" }
        if ["chs", "zh-hans", "zh_hans", "sc", "gb", "简体", "简中"].contains(where: { text.contains($0) }) { score += 200 }
        else if ["chi", "zho", "zh", "chinese", "中", "繁", "cht", "zh-hant", "tc"].contains(where: { text.contains($0) }) { score += 120 }
        return score
    }

    func updateFFmpegEmbeddedLines(_ lines: [String], startTime: Double, expiresAt: Double) {
        if lines.isEmpty {
            ffmpegLiveCues.removeAll()
            lastDisplayMediaTime = -1
            return
        }
        let pruneAnchor = (lastDisplayMediaTime >= 0) ? min(startTime, lastDisplayMediaTime) : startTime
        ffmpegLiveCues.removeAll { $0.expiresAt + 30.0 < pruneAnchor }
        if !ffmpegLiveCues.contains(where: { $0.lines == lines && abs($0.start - startTime) < 0.05 }) {
            ffmpegLiveCueSeq &+= 1
            ffmpegLiveCues.append((id: ffmpegLiveCueSeq, start: startTime, expiresAt: expiresAt, lines: lines))
            if ffmpegLiveCues.count > 240 {
                ffmpegLiveCues.removeAll { $0.expiresAt + 2.0 < pruneAnchor }
                if ffmpegLiveCues.count > 240 {
                    ffmpegLiveCues.removeFirst(ffmpegLiveCues.count - 240)
                }
            }
        }
    }

    func updateFFmpegSubtitleBitmap(_ bitmap: FFmpegSubtitleBitmapFrame?) {
        guard let bitmap else {
            ffmpegLiveBitmaps.removeAll()
            ffmpegActiveBitmap = nil
            lastDisplayMediaTime = -1
            return
        }
        if bitmap.isClearCommand {
            ffmpegLiveBitmaps = ffmpegLiveBitmaps.map { $0.trimmedExpires(at: bitmap.startTime) }
            return
        }
        let pruneAnchor = (lastDisplayMediaTime >= 0) ? min(bitmap.startTime, lastDisplayMediaTime) : bitmap.startTime
        ffmpegLiveBitmaps = ffmpegLiveBitmaps
            .map { $0.trimmedExpires(at: bitmap.startTime) }
            .filter { $0.expiresAt + 20.0 >= pruneAnchor }
        if let last = ffmpegLiveBitmaps.last, bitmap.startTime < last.startTime {
            let idx = ffmpegLiveBitmaps.firstIndex { $0.startTime > bitmap.startTime } ?? ffmpegLiveBitmaps.endIndex
            ffmpegLiveBitmaps.insert(bitmap, at: idx)
        } else { ffmpegLiveBitmaps.append(bitmap) }
        if ffmpegLiveBitmaps.count > 360 {
            ffmpegLiveBitmaps.removeAll { $0.expiresAt + 2.0 < pruneAnchor }
            if ffmpegLiveBitmaps.count > 360 {
                ffmpegLiveBitmaps.removeFirst(ffmpegLiveBitmaps.count - 360)
            }
        }
        ffmpegActiveBitmap = ffmpegLiveBitmaps.last ?? bitmap
    }

    func attachCloudCandidates(
        _ candidates: [CloudSubtitleCandidate],
        preferredTitle: String,
        preferredTrackID: String? = nil,
        isSingleVideoFolder: Bool = false,
        cloudAccountSecretProvider: ((UUID) -> String)? = nil
    ) {
        guard !candidates.isEmpty else { return }
        var appended: [SubtitleTrackOption] = []
        for candidate in candidates {
            let trackID = "cloud:\(candidate.id)"
            if availableTracks.contains(where: { $0.id == trackID }) {
                continue
            }
            let opt = SubtitleTrackOption(
                id: trackID,
                displayName: candidate.name,
                detail: candidate.fileExtension.uppercased(),
                source: .externalCloud(candidate: candidate)
            )
            availableTracks.append(opt)
            appended.append(opt)
        }
        guard !appended.isEmpty else { return }

        if let preferredTrackID,
           (selectedTrackID == nil || isAutoSelectedTrack),
           selectedTrackID != preferredTrackID {
            if let preferredTrack = availableTracks.first(where: { $0.id == preferredTrackID }) {
                selectTrack(preferredTrack, cloudAccountSecretProvider: cloudAccountSecretProvider, isAutoSelection: false)
                return
            }
            if preferredTrackID.hasPrefix("ffmpeg-sub:") {
                deferredPreferredFFmpegTrackID = preferredTrackID
            }
        }

        let canSupersedeAutoEmbedded = isAutoSelectedTrack && (selectedTrackID?.hasPrefix("ffmpeg-sub:") == true)
        guard selectedTrackID == nil || canSupersedeAutoEmbedded else { return }
        if let match = SubtitleTrackMatcher.bestAutoSelectTrack(
            from: availableTracks,
            videoTitle: preferredTitle,
            preferredTrackID: preferredTrackID,
            isSingleVideoFolder: isSingleVideoFolder
        ) {
            selectTrack(match, cloudAccountSecretProvider: cloudAccountSecretProvider, isAutoSelection: true)
        }
    }

    func discoverLocalSidecarSubtitles(for videoURL: URL) {
        guard videoURL.isFileURL else { return }
        let videoStem = videoURL.deletingPathExtension().lastPathComponent
        let videoStemLower = videoStem.lowercased()
        let dirURL = videoURL.deletingLastPathComponent()
        let supported = CloudMediaItem.supportedSubtitleExtensions
        var found: [SubtitleTrackOption] = []

        if let items = try? FileManager.default.contentsOfDirectory(
            at: dirURL,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) {
            for candidateURL in items.sorted(by: { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }) {
                let ext = candidateURL.pathExtension.lowercased()
                guard supported.contains(ext) else { continue }
                let subStemLower = candidateURL.deletingPathExtension().lastPathComponent.lowercased()
                guard subStemLower == videoStemLower
                    || subStemLower.hasPrefix(videoStemLower)
                    || (videoStemLower.count >= 6 && subStemLower.contains(String(videoStemLower.prefix(min(12, videoStemLower.count))))) else {
                    continue
                }
                let trackID = "local:\(candidateURL.path)"
                if !availableTracks.contains(where: { $0.id == trackID }) {
                    found.append(
                        SubtitleTrackOption(
                            id: trackID,
                            displayName: candidateURL.lastPathComponent,
                            detail: ext.uppercased(),
                            source: .externalLocal(url: candidateURL, displayName: candidateURL.lastPathComponent)
                        )
                    )
                }
            }
        }
        guard !found.isEmpty else { return }
        availableTracks.append(contentsOf: found)
        if selectedTrackID == nil, let first = found.first {
            selectTrack(first)
        }
    }

    func inspectRemoteAsset(_ asset: AVAsset, playerItem: AVPlayerItem) {
        activePlayerItem = playerItem
        let currentGen = loadGeneration
        Task { @MainActor [weak self] in
            guard let self, self.loadGeneration == currentGen else { return }
            guard let group = try? await asset.loadMediaSelectionGroup(for: .legible) else {
                return
            }
            guard self.loadGeneration == currentGen else { return }
            self.activeLegibleGroup = group
            var newlyAdded: [SubtitleTrackOption] = []
            for (idx, option) in group.options.enumerated() {
                let lang = option.locale?.identifier ?? option.extendedLanguageTag ?? "und"
                let title = option.displayName.isEmpty ? "内嵌字幕 \(idx + 1)" : option.displayName
                let trackID = "embedded:remote:\(idx):\(title)"
                if !self.availableTracks.contains(where: { $0.id == trackID }) {
                    let track = SubtitleTrackOption(
                        id: trackID,
                        displayName: title,
                        detail: "内嵌 · \(lang)",
                        source: .embedded(optionIndex: idx, languageCode: lang, displayName: title)
                    )
                    self.availableTracks.append(track)
                    newlyAdded.append(track)
                }
            }
            if self.selectedTrackID == nil, let firstEmbedded = newlyAdded.first {
                self.selectTrack(firstEmbedded)
            }
        }
    }

    func inspectLocalAsset(_ asset: AVAsset, url: URL) {
        activeLocalURL = url
        discoverLocalSidecarSubtitles(for: url)
        let currentGen = loadGeneration
        Task { @MainActor [weak self] in
            guard let self, self.loadGeneration == currentGen else { return }
            let group = try? await asset.loadMediaSelectionGroup(for: .legible)
            let subtitleTracks = (try? await asset.loadTracks(withMediaType: .subtitle)) ?? []
            let textTracks = (try? await asset.loadTracks(withMediaType: .text)) ?? []
            guard self.loadGeneration == currentGen else { return }

            if let group, !group.options.isEmpty {
                self.activeLegibleGroup = group
                for (idx, option) in group.options.enumerated() {
                    let lang = option.locale?.identifier ?? option.extendedLanguageTag ?? "und"
                    let title = option.displayName.isEmpty ? "内嵌字幕 \(idx + 1)" : option.displayName
                    let trackID = "embedded:local:\(idx):\(title)"
                    if !self.availableTracks.contains(where: { $0.id == trackID }) {
                        self.availableTracks.append(
                            SubtitleTrackOption(
                                id: trackID,
                                displayName: title,
                                detail: "内嵌 · \(lang)",
                                source: .embedded(optionIndex: idx, languageCode: lang, displayName: title)
                            )
                        )
                    }
                }
            } else {
                let allTracks = subtitleTracks + textTracks
                for (idx, tr) in allTracks.enumerated() {
                    let lang = (try? await tr.load(.languageCode)) ?? "und"
                    let title = "内嵌字幕 \(idx + 1) (\(lang))"
                    let trackID = "embedded:local:\(idx):\(title)"
                    if !self.availableTracks.contains(where: { $0.id == trackID }) {
                        self.availableTracks.append(
                            SubtitleTrackOption(
                                id: trackID,
                                displayName: title,
                                detail: "内嵌 · \(lang)",
                                source: .embedded(optionIndex: idx, languageCode: lang, displayName: title)
                            )
                        )
                    }
                }
            }

            if self.selectedTrackID == nil,
               let firstEmbedded = self.availableTracks.first(where: {
                   if case .embedded = $0.source { return true }
                   return false
               }) {
                self.selectTrack(firstEmbedded)
            }
        }
    }

    func loadExternalSubtitleFile(url: URL) {
        let ext = url.pathExtension.lowercased()
        let trackID = "local:\(url.path)"
        let opt = SubtitleTrackOption(
            id: trackID,
            displayName: url.lastPathComponent,
            detail: ext.isEmpty ? "外挂字幕" : ext.uppercased(),
            source: .externalLocal(url: url, displayName: url.lastPathComponent)
        )
        if !availableTracks.contains(where: { $0.id == trackID }) {
            availableTracks.insert(opt, at: 0)
        }
        isEnabled = true
        selectTrack(opt)
    }

    func selectTrack(
        _ track: SubtitleTrackOption?,
        cloudAccountSecretProvider: ((UUID) -> String)? = nil,
        isAutoSelection: Bool = false
    ) {
        loadGeneration &+= 1
        let gen = loadGeneration
        statusMessage = nil

        guard let track else {
            selectedTrackID = nil
            isAutoSelectedTrack = false
            loadedCues.removeAll()
            embeddedLiveLines.removeAll()
            ffmpegLiveCues.removeAll(); ffmpegLiveBitmaps.removeAll(); ffmpegActiveBitmap = nil
            ffmpegSubtitleSelectionHandler?(nil)
            detachLegibleOutput()
            if let item = activePlayerItem, let group = activeLegibleGroup {
                item.select(nil, in: group)
            }
            return
        }

        selectedTrackID = track.id; isAutoSelectedTrack = isAutoSelection; isEnabled = true
        if !isAutoSelection { deferredPreferredFFmpegTrackID = nil }

        switch track.source {
        case .embedded(let optionIndex, _, _):
            loadedCues.removeAll(); lastLoadedSubtitleRawData = nil; lastLoadedSubtitleExtension = ""
            embeddedLiveLines.removeAll()
            ffmpegLiveCues.removeAll(); ffmpegLiveBitmaps.removeAll(); ffmpegActiveBitmap = nil
            if track.id.hasPrefix("ffmpeg-sub:") {
                detachLegibleOutput()
                ffmpegSubtitleEncodingHandler?(style.preferredEncoding)
                ffmpegSubtitleSelectionHandler?(optionIndex)
                statusMessage = "已启用 FFmpeg 内封字幕：\(track.displayName)"
                return
            }
            ffmpegSubtitleSelectionHandler?(nil)
            if let item = activePlayerItem, let group = activeLegibleGroup,
               optionIndex >= 0, optionIndex < group.options.count {
                attachLegibleOutputIfNeeded(to: item)
                item.select(group.options[optionIndex], in: group)
                statusMessage = "已启用内嵌字幕：\(track.displayName)"
            } else if let localURL = activeLocalURL {
                detachLegibleOutput()
                isLoadingTrack = true
                Task.detached(priority: .userInitiated) { [weak self] in
                    let cues = await Self.extractCuesFromLocalAsset(url: localURL, optionIndex: optionIndex)
                    await MainActor.run {
                        guard let self, self.loadGeneration == gen else { return }
                        self.isLoadingTrack = false
                        self.loadedCues = cues
                        self.statusMessage = cues.isEmpty
                            ? "内嵌字幕轨暂无可解析文本（可尝试外挂 SRT/ASS）"
                            : "已加载内嵌字幕（\(cues.count) 条）"
                    }
                }
            }

        case .externalLocal(let url, let name):
            ffmpegSubtitleSelectionHandler?(nil)
            ffmpegLiveCues.removeAll(); ffmpegLiveBitmaps.removeAll(); ffmpegActiveBitmap = nil
            detachLegibleOutput()
            embeddedLiveLines.removeAll()
            isLoadingTrack = true
            let encodingOption = style.preferredEncoding
            Task.detached(priority: .userInitiated) { [weak self] in
                do {
                    let data = try Data(contentsOf: url)
                    let cues = SubtitleParser.parse(data: data, fileExtension: url.pathExtension, preferredEncoding: encodingOption)
                    await MainActor.run {
                        guard let self, self.loadGeneration == gen else { return }
                        self.isLoadingTrack = false
                        self.lastLoadedSubtitleRawData = data
                        self.lastLoadedSubtitleExtension = url.pathExtension
                        self.loadedCues = cues
                        self.statusMessage = cues.isEmpty
                            ? "未解析到有效字幕条目（\(name)）"
                            : "已加载 \(name)（\(cues.count) 条）"
                    }
                } catch {
                    await MainActor.run {
                        guard let self, self.loadGeneration == gen else { return }
                        self.isLoadingTrack = false
                        self.lastLoadedSubtitleRawData = nil
                        self.loadedCues = []
                        self.statusMessage = "读取字幕失败：\(error.localizedDescription)"
                    }
                }
            }

        case .externalCloud(let candidate):
            ffmpegSubtitleSelectionHandler?(nil)
            ffmpegLiveCues.removeAll(); ffmpegLiveBitmaps.removeAll(); ffmpegActiveBitmap = nil
            detachLegibleOutput()
            embeddedLiveLines.removeAll()
            isLoadingTrack = true
            let encodingOption = style.preferredEncoding
            let secret = candidate.accountID.flatMap { cloudAccountSecretProvider?($0) } ?? ""
            Task.detached(priority: .userInitiated) { [weak self] in
                do {
                    let targetURL: URL
                    var headers = candidate.headers
                    if candidate.sourceKind == .googleDrive {
                        let resolved = try await GoogleDriveClient.resolveDownloadTarget(fileId: candidate.id, secret: secret)
                        targetURL = resolved.url; headers = resolved.headers
                    } else if let existingURL = candidate.directURL {
                        targetURL = existingURL
                    } else if candidate.sourceKind == .quark {
                        guard !secret.isEmpty else {
                            throw MediaSourceClientError.invalidCredentials("缺少夸克凭证，无法下载字幕")
                        }
                        headers = QuarkDriveClient.requestHeaders(cookie: secret)
                        targetURL = try await QuarkDriveClient.fetchDownloadURL(fid: candidate.id, cookie: secret)
                    } else {
                        throw MediaSourceClientError.invalidURL("字幕地址无效")
                    }

                    var req = URLRequest(url: targetURL, timeoutInterval: 20)
                    for (k, v) in headers {
                        req.setValue(v, forHTTPHeaderField: k)
                    }
                    let (data, resp) = try await URLSession.shared.data(for: req)
                    if let http = resp as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                        throw MediaSourceClientError.serverError("字幕下载失败 HTTP \(http.statusCode)")
                    }
                    let cues = SubtitleParser.parse(data: data, fileExtension: candidate.fileExtension, preferredEncoding: encodingOption)
                    await MainActor.run {
                        guard let self, self.loadGeneration == gen else { return }
                        self.isLoadingTrack = false
                        self.lastLoadedSubtitleRawData = data
                        self.lastLoadedSubtitleExtension = candidate.fileExtension
                        self.loadedCues = cues
                        self.statusMessage = cues.isEmpty
                            ? "云端字幕解析为空（\(candidate.name)）"
                            : "已加载云端字幕 \(candidate.name)（\(cues.count) 条）"
                    }
                } catch {
                    await MainActor.run {
                        guard let self, self.loadGeneration == gen else { return }
                        self.isLoadingTrack = false
                        self.lastLoadedSubtitleRawData = nil
                        self.loadedCues = []
                        self.statusMessage = "云端字幕加载失败：\(error.localizedDescription)"
                    }
                }
            }
        }
    }

    func displayLines(at mediaTime: Double) -> [String] {
        if mediaTime.isFinite && mediaTime >= 0 {
            lastDisplayMediaTime = mediaTime
        }
        guard isEnabled, selectedTrackID != nil else { return [] }
        let rawLines: [String]
        if let activeTrack, activeTrack.id.hasPrefix("ffmpeg-sub:") {
            let query = mediaTime + (style.timeOffsetSeconds.isFinite ? style.timeOffsetSeconds : 0)
            var merged: [String] = []
            for cue in ffmpegLiveCues where (cue.start - 0.15) <= query && query <= cue.expiresAt {
                for l in cue.lines where !merged.contains(l) {
                    merged.append(l)
                }
            }
            rawLines = merged
        } else if let activeTrack, case .embedded = activeTrack.source, activePlayerItem != nil {
            rawLines = embeddedLiveLines
        } else {
            let cues = SubtitleParser.activeCues(
                in: loadedCues,
                at: mediaTime,
                offset: style.timeOffsetSeconds
            )
            var deduped: [String] = []
            for text in cues.map(\.text) where !deduped.contains(text) {
                deduped.append(text)
            }
            rawLines = deduped
        }
        if style.convertTraditionalToSimplified {
            return rawLines.map { SubtitleTextConverter.toSimplifiedChinese($0) }
        }
        return rawLines
    }

    func displayBitmap(at mediaTime: Double) -> FFmpegSubtitleBitmapFrame? {
        if mediaTime.isFinite && mediaTime >= 0 {
            lastDisplayMediaTime = mediaTime
        }
        guard isEnabled, let activeTrack, activeTrack.id.hasPrefix("ffmpeg-sub:") else { return nil }
        let query = mediaTime + (style.timeOffsetSeconds.isFinite ? style.timeOffsetSeconds : 0)
        return ffmpegLiveBitmaps.last { !$0.isClearCommand && ($0.startTime - 0.15) <= query && query <= $0.expiresAt }
    }

    nonisolated static func buildCloudSubtitleCandidates(
        for videoItem: CloudMediaItem,
        directorySubtitles: [CloudMediaItem],
        account: MediaSourceAccount,
        secret: String,
        isSingleVideoFolder: Bool = false
    ) -> [CloudSubtitleCandidate] {
        var result: [CloudSubtitleCandidate] = videoItem.embeddedSubtitleCandidates.map {
            CloudSubtitleCandidate(
                id: $0.id,
                name: $0.name,
                fileExtension: $0.fileExtension,
                sourceKind: $0.sourceKind,
                accountID: account.id,
                directURL: $0.directURL,
                headers: $0.headers,
                embySubtitleStreamIndex: $0.embySubtitleStreamIndex,
                mediaSourceId: $0.mediaSourceId,
                itemId: $0.itemId
            )
        }
        let authHeaders: [String: String]
        switch account.kind {
        case .quark: authHeaders = QuarkDriveClient.requestHeaders(cookie: secret)
        case .googleDrive: authHeaders = GoogleDriveClient.decodeCredentials(from: secret).map { GoogleDriveClient.mediaHeaders(accessToken: $0.accessToken) } ?? [:]
        case .emby: authHeaders = EmbyClient.requestHeaders(token: secret)
        case .webdav: authHeaders = WebDAVClient.basicAuthHeader(username: account.username, password: secret).map { ["Authorization": $0] } ?? [:]
        }
        let sortedSubs = directorySubtitles.sorted { lhs, rhs in
            let lScore = SubtitleTrackMatcher.score(
                trackName: lhs.name,
                videoTitle: videoItem.name,
                isSingleVideoFolder: isSingleVideoFolder
            )
            let rScore = SubtitleTrackMatcher.score(
                trackName: rhs.name,
                videoTitle: videoItem.name,
                isSingleVideoFolder: isSingleVideoFolder
            )
            if lScore != rScore {
                return lScore > rScore
            }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
        for sub in sortedSubs {
            result.append(
                CloudSubtitleCandidate(
                    id: sub.id,
                    name: sub.name,
                    fileExtension: sub.fileExtension,
                    sourceKind: account.kind,
                    accountID: account.id,
                    directURL: sub.directURL,
                    headers: authHeaders
                )
            )
        }
        return result
    }
}
