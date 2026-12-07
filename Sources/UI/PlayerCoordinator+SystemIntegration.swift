import Foundation

enum ExternalLaunchAction: Equatable, Sendable {
    case stream(url: URL, title: String?, seekSeconds: Double?)
    case subtitle(url: URL)
    case media(url: URL)
}

enum ExternalPlaybackLinkParser: Sendable {
    private static let subtitleExtensions: Set<String> = ["srt", "ass", "ssa", "vtt"]

    static func parse(_ url: URL) -> ExternalLaunchAction? {
        let scheme = url.scheme?.lowercased() ?? ""
        if scheme == "glassmpv" {
            guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
                return nil
            }
            let host = components.host?.lowercased() ?? ""
            let path = components.path.lowercased()
            let queryItems = components.queryItems ?? []
            let rawTarget = queryItems.first(where: { $0.name.lowercased() == "url" })?.value?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard (host.isEmpty || host == "play" || path.contains("play")),
                  let rawTarget,
                  let targetURL = URL(string: rawTarget),
                  let targetScheme = targetURL.scheme?.lowercased(),
                  targetScheme == "http" || targetScheme == "https" else {
                return nil
            }
            let title = queryItems.first(where: { $0.name.lowercased() == "title" })?.value?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let seekValue = queryItems.first(where: { $0.name.lowercased() == "seek" })?.value
                .flatMap { Double($0) }
                .flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
            return .stream(
                url: targetURL,
                title: (title?.isEmpty == false) ? title : nil,
                seekSeconds: seekValue
            )
        }

        if url.isFileURL {
            if subtitleExtensions.contains(url.pathExtension.lowercased()) {
                return .subtitle(url: url)
            }
            return .media(url: url)
        }

        if scheme == "http" || scheme == "https" {
            if subtitleExtensions.contains(url.pathExtension.lowercased()) {
                return .subtitle(url: url)
            }
            return .media(url: url)
        }
        return nil
    }
}

@MainActor
extension PlayerCoordinator {
    func configureNowPlayingRemoteControls() {
        nowPlayingManager.activate(
            handlers: NowPlayingRemoteControlManager.Handlers(
                onPlay: { [weak self] in
                    guard let self, self.currentURL != nil, self.activePaused else { return }
                    self.togglePlayPause()
                    self.syncNowPlayingInfo(force: true)
                },
                onPause: { [weak self] in
                    guard let self, self.currentURL != nil, !self.activePaused else { return }
                    self.togglePlayPause()
                    self.syncNowPlayingInfo(force: true)
                },
                onTogglePlayPause: { [weak self] in
                    guard let self, self.currentURL != nil else { return }
                    self.togglePlayPause()
                    self.syncNowPlayingInfo(force: true)
                },
                onSeek: { [weak self] seconds in
                    guard let self, self.currentURL != nil else { return }
                    self.seek(to: seconds)
                    self.syncNowPlayingInfo(force: true)
                },
                onSkip: { [weak self] delta in
                    guard let self, self.currentURL != nil else { return }
                    self.seekRelative(delta)
                    self.syncNowPlayingInfo(force: true)
                },
                onNextTrack: { [weak self] in
                    guard let self, self.hasNextEpisode else { return }
                    self.playNextEpisode()
                },
                onPreviousTrack: { [weak self] in
                    guard let self, self.hasPreviousEpisode else { return }
                    self.playPreviousEpisode()
                }
            )
        )
    }

    func syncNowPlayingInfo(force: Bool = false) {
        guard currentURL != nil else { return }
        let title = activeMediaRequest?.displayTitle
            ?? (opticalFlowController.displayTitle.isEmpty ? (currentURL?.lastPathComponent ?? "GlassMPV") : opticalFlowController.displayTitle)
        let sub = activeMediaRequest?.sourceLabel ?? currentEnhancementSummary
        nowPlayingManager.updateNowPlaying(
            title: title,
            subtitle: sub,
            duration: activeDuration,
            elapsed: activeCurrentTime,
            rate: speed,
            isPlaying: !activePaused,
            hasNext: hasNextEpisode,
            hasPrevious: hasPreviousEpisode,
            force: force
        )
    }

    func clearNowPlayingInfo() {
        nowPlayingManager.clear()
    }

    func configureAudioSessionObservers() {
        audioSessionObserver.start(
            isPlaying: { [weak self] in
                guard let self else { return false }
                return self.currentURL != nil && !self.activePaused
            },
            onPauseForRouteDisconnect: { [weak self] in
                guard let self, self.currentURL != nil, !self.activePaused else { return }
                self.dispatchInteraction(.routeDisconnected)
                self.opticalFlowController.pause()
                self.saveWatchProgressNow()
                self.syncNowPlayingInfo(force: true)
                self.showStreamNotice("音频输出已断开，已自动暂停")
            },
            onPauseForInterruption: { [weak self] in
                guard let self, self.currentURL != nil, !self.activePaused else { return }
                self.opticalFlowController.pause()
                self.syncNowPlayingInfo(force: true)
            },
            onResumeAfterInterruption: { [weak self] in
                guard let self, self.currentURL != nil, self.activePaused else { return }
                self.opticalFlowController.togglePlayPause()
                self.syncNowPlayingInfo(force: true)
            }
        )
    }

    func bindSubtitleEngineHandlers() {
        opticalFlowController.onRemoteAssetReady = { [weak self] asset, item in
            self?.subtitleManager.inspectRemoteAsset(asset, playerItem: item)
        }
        opticalFlowController.onLocalAssetReady = { [weak self] asset, url in
            self?.subtitleManager.inspectLocalAsset(asset, url: url)
        }
        opticalFlowController.ffmpegSubtitleTrackHandler = { [weak self] in
            self?.subtitleManager.attachFFmpegEmbeddedTracks($0)
        }
        opticalFlowController.ffmpegLiveSubtitleHandler = { [weak self] in
            self?.subtitleManager.updateFFmpegEmbeddedLines($0, startTime: $1, expiresAt: $2)
        }
        opticalFlowController.ffmpegBitmapSubtitleHandler = { [weak self] in
            self?.subtitleManager.updateFFmpegSubtitleBitmap($0)
        }
        subtitleManager.ffmpegSubtitleSelectionHandler = { [weak self] in
            self?.opticalFlowController.selectFFmpegSubtitleTrack(streamIndex: $0)
        }
        subtitleManager.ffmpegSubtitleEncodingHandler = { [weak self] in
            self?.opticalFlowController.setFFmpegSubtitleEncoding($0)
        }
        opticalFlowController.pipState.pipSubtitleSnapshotProvider = { [weak self] mediaTime in
            guard let self else { return nil }
            let mgr = self.subtitleManager
            guard mgr.isEnabled, mgr.selectedTrackID != nil else { return nil }
            let lines = mgr.displayLines(at: mediaTime)
            let bitmap = mgr.displayBitmap(at: mediaTime)
            guard !lines.isEmpty || bitmap != nil else { return nil }
            return PiPSubtitleSnapshot(lines: lines, bitmap: bitmap, style: mgr.style)
        }
    }

    func handleIncomingURL(_ url: URL) {
        guard let action = ExternalPlaybackLinkParser.parse(url) else {
            return
        }
        switch action {
        case .subtitle(let subURL):
            if currentURL != nil {
                if subURL.isFileURL {
                    let scoped = subURL.startAccessingSecurityScopedResource()
                    defer {
                        if scoped { subURL.stopAccessingSecurityScopedResource() }
                    }
                    subtitleManager.loadExternalSubtitleFile(url: subURL)
                    showStreamNotice("已加载外挂字幕：\(subURL.lastPathComponent)")
                } else {
                    let cand = CloudSubtitleCandidate(
                        id: subURL.absoluteString,
                        name: subURL.lastPathComponent,
                        fileExtension: subURL.pathExtension,
                        sourceKind: .webdav,
                        directURL: subURL
                    )
                    subtitleManager.attachCloudCandidates([cand], preferredTitle: opticalFlowController.displayTitle)
                    if let matched = subtitleManager.availableTracks.first(where: { $0.id == "cloud:\(cand.id)" }) {
                        subtitleManager.selectTrack(matched)
                    }
                    showStreamNotice("已挂载外链字幕：\(subURL.lastPathComponent)")
                }
            } else {
                showStreamNotice("请先打开视频后再导入字幕文件")
            }
        case .stream(let streamURL, let title, let seekSeconds):
            open(url: streamURL, isSecurityScoped: false, seekTo: seekSeconds)
            if let title, !title.isEmpty {
                opticalFlowController.displayTitle = title
            }
        case .media(let mediaURL):
            open(url: mediaURL, isSecurityScoped: mediaURL.isFileURL)
        }
    }
}
