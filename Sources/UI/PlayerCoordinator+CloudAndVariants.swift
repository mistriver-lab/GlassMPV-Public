import Foundation

@MainActor
extension PlayerCoordinator {
    var orderedStreamVariantsForPicker: [StreamVariantOption] {
        let playable = currentStreamVariants.filter { unplayableVariantReasons[$0.id] == nil }
        let unplayable = currentStreamVariants.filter { unplayableVariantReasons[$0.id] != nil }
        return playable + unplayable
    }

    func isCurrentStreamVariant(_ variant: StreamVariantOption) -> Bool {
        if variant.url == currentURL {
            return true
        }
        if let currentReq = activeMediaRequest {
            return currentReq.sourceLabel == variant.label && currentStreamVariants.contains(where: { $0.id == variant.id })
        }
        return false
    }

    nonisolated static func shortUnplayableVariantBadge(from reason: String) -> String {
        let upper = reason.uppercased()
        if upper.contains("MKV") || upper.contains("WEBM") {
            return "MKV 不支持"
        }
        if upper.contains("AVI") || upper.contains("RIFF") {
            return "AVI 不支持"
        }
        if upper.contains("FLV") {
            return "FLV 不支持"
        }
        if upper.contains("HTML") || upper.contains("JSON") {
            return "链接失效"
        }
        return "格式不支持"
    }

    func playNextEpisode() {
        guard let idx = activePlaylistIndex, idx + 1 < activePlaylist.count else { return }
        playEpisode(at: idx + 1)
    }

    func playPreviousEpisode() {
        guard let idx = activePlaylistIndex, idx > 0 else { return }
        playEpisode(at: idx - 1)
    }

    func playEpisode(at index: Int, fromBeginning: Bool = false) {
        guard index >= 0 && index < activePlaylist.count,
              let accountID = activeMediaRequest?.accountID,
              let account = mediaSourceStore.accounts.first(where: { $0.id == accountID }) else {
            return
        }
        let targetItem = activePlaylist[index]
        let existingHistory = watchHistoryStore.entry(forCloudItemID: targetItem.id, accountID: accountID)
        let seekTarget: Double
        if !fromBeginning, let existingHistory, !existingHistory.isCompleted, existingHistory.positionSeconds >= 5.0 {
            seekTarget = max(0, existingHistory.positionSeconds - 2.0)
        } else {
            seekTarget = 0
        }

        let secret = mediaSourceStore.secret(for: account.id)
        let dirSubs = activeDirectorySubtitles
        let playlistSnapshot = activePlaylist
        let storeRef = mediaSourceStore
        isResolvingHistoryResume = true

        Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.isResolvingHistoryResume = false }
            do {
                let resolved: ResolvedPlaybackStream
                switch account.kind {
                case .quark:
                    resolved = try await QuarkDriveClient.resolvePlaybackStream(
                        item: targetItem,
                        cookie: secret,
                        preferTranscode: false,
                        onCookieRefresh: { refreshed in
                            Task { @MainActor in
                                storeRef.addOrUpdate(account: account, secret: refreshed)
                            }
                        }
                    )
                case .googleDrive:
                    resolved = try await GoogleDriveClient.resolvePlaybackStream(
                        item: targetItem,
                        secret: secret,
                        onCredentialsRefresh: { refreshed in
                            Task { @MainActor in
                                storeRef.addOrUpdate(account: account, secret: refreshed)
                            }
                        }
                    )
                case .emby:
                    guard let baseURL = EmbyClient.normalizedBaseURL(account.baseURL) else {
                        throw MediaSourceClientError.invalidURL("Emby 地址无效")
                    }
                    resolved = try EmbyClient.buildPlaybackStream(
                        item: targetItem,
                        baseURL: baseURL,
                        token: secret,
                        preferHLS: false
                    )
                case .webdav:
                    resolved = try WebDAVClient.buildPlaybackStream(
                        item: targetItem,
                        username: account.username,
                        password: secret
                    )
                }

                let subCandidates = SubtitleManager.buildCloudSubtitleCandidates(
                    for: targetItem,
                    directorySubtitles: dirSubs,
                    account: account,
                    secret: secret,
                    isSingleVideoFolder: playlistSnapshot.count <= 1
                )

                let req = PlaybackMediaRequest(
                    url: resolved.url,
                    headers: resolved.headers,
                    displayTitle: resolved.title,
                    sourceLabel: "\(account.kind.shortBadge) · \(resolved.qualityLabel)",
                    isHLS: resolved.isHLS,
                    alternatives: resolved.alternatives,
                    accountID: account.id,
                    cloudItem: targetItem,
                    subtitleCandidates: subCandidates,
                    playlist: playlistSnapshot,
                    playlistIndex: index,
                    directorySubtitles: dirSubs,
                    folderKey: self.activeMediaRequest?.folderKey,
                    cloudParentFolderKey: self.activeMediaRequest?.cloudParentFolderKey ?? resolved.parentFolderKey ?? targetItem.parentFolderKey
                )
                self.openCloudStream(req, seekTo: seekTarget)
            } catch {
                self.opticalFlowController.recordExternalError("切换选集《\(targetItem.name)》失败：\(error.localizedDescription)")
            }
        }
    }

    func openCloudStream(
        _ request: PlaybackMediaRequest,
        seekTo: Double = 0,
        preferredSubtitleTrackID: String? = nil
    ) {
        opticalFlowController.clearError()
        cloudContextGeneration &+= 1
        streamSwitchGeneration &+= 1
        isStreamFallbackInFlight = false
        didRetryLocalProxyAfter1004 = false
        autoFallbackAttemptedURLs.removeAll()
        autoFallbackAttemptedVariantIDs.removeAll()
        activeMediaRequest = request
        currentStreamVariants = request.alternatives
        unplayableVariantReasons = [:]
        activePlaylist = request.playlist
        activePlaylistIndex = request.playlistIndex
        activeDirectorySubtitles = request.directorySubtitles
        recordUISwitch("openCloudStream(\(request.sourceLabel)) -> \(request.displayTitle)")
        beginPlayback(url: request.url, seekTo: seekTo)
        if !request.subtitleCandidates.isEmpty {
            let storeRef = mediaSourceStore
            subtitleManager.attachCloudCandidates(
                request.subtitleCandidates,
                preferredTitle: request.displayTitle,
                preferredTrackID: preferredSubtitleTrackID,
                isSingleVideoFolder: request.playlist.count <= 1
            ) { accountID in
                storeRef.secret(for: accountID)
            }
        }
    }

    func switchStreamVariant(_ variant: StreamVariantOption, isAutoFallback: Bool = false) {
        guard let currentReq = activeMediaRequest,
              (variant.url != currentURL || opticalFlowController.errorMessage != nil) else {
            isStreamFallbackInFlight = false
            return
        }
        if !isAutoFallback {
            didRetryLocalProxyAfter1004 = false
        }
        // 仅在用户主动切换（或重试原画）时重置自动回退黑名单，防止自动降档命中原画时循环重入
        if !isAutoFallback && variant.id == "quark-original" {
            autoFallbackAttemptedURLs.removeAll()
            autoFallbackAttemptedVariantIDs.removeAll()
            unplayableVariantReasons.removeValue(forKey: variant.id)
        }
        streamSwitchGeneration &+= 1
        let switchGen = streamSwitchGeneration
        let resumeTime = activeCurrentTime > 0 ? activeCurrentTime : pendingSeekSeconds
        if let accountID = currentReq.accountID,
           let account = mediaSourceStore.accounts.first(where: { $0.id == accountID }),
           account.kind == .quark,
           let item = currentReq.cloudItem {
            let secret = mediaSourceStore.secret(for: account.id)
            let storeRef = mediaSourceStore
            opticalFlowController.clearError()
            isResolvingHistoryResume = true
            recordUISwitch("switchStreamVariant(refresh quark) -> \(variant.label) (t=\(String(format: "%.1f", resumeTime))s)")
            Task { @MainActor [weak self] in
                guard let self else { return }
                defer {
                    if self.streamSwitchGeneration == switchGen {
                        self.isResolvingHistoryResume = false
                        self.isStreamFallbackInFlight = false
                    }
                }
                var targetVariant = variant
                if let resolved = try? await QuarkDriveClient.resolvePlaybackStream(
                    item: item,
                    cookie: secret,
                    preferTranscode: variant.id != "quark-original",
                    onCookieRefresh: { refreshed in
                        Task { @MainActor in
                            storeRef.addOrUpdate(account: account, secret: refreshed)
                        }
                    }
                ) {
                    self.currentStreamVariants = resolved.alternatives
                    if let refreshedMatch = resolved.alternatives.first(where: { $0.id == variant.id }) {
                        targetVariant = refreshedMatch
                    }
                }
                guard self.streamSwitchGeneration == switchGen,
                      self.currentURL != nil,
                      self.activeMediaRequest?.cloudItem?.id == item.id else {
                    return
                }
                self.isStreamFallbackInFlight = false
                self.applyStreamVariantSwitch(targetVariant, currentReq: currentReq, resumeTime: resumeTime)
            }
            return
        }
        isStreamFallbackInFlight = false
        recordUISwitch("switchStreamVariant -> \(variant.label) (t=\(String(format: "%.1f", resumeTime))s)")
        applyStreamVariantSwitch(variant, currentReq: currentReq, resumeTime: resumeTime)
    }

    private func applyStreamVariantSwitch(
        _ variant: StreamVariantOption,
        currentReq: PlaybackMediaRequest,
        resumeTime: Double
    ) {
        let preservedTrackID = subtitleManager.selectedTrackID
        let updatedVariants = currentStreamVariants.isEmpty ? currentReq.alternatives : currentStreamVariants
        let updated = PlaybackMediaRequest(
            url: variant.url,
            headers: variant.headers,
            displayTitle: currentReq.displayTitle,
            sourceLabel: variant.label,
            isHLS: variant.isHLS,
            alternatives: updatedVariants,
            accountID: currentReq.accountID,
            cloudItem: currentReq.cloudItem,
            subtitleCandidates: currentReq.subtitleCandidates,
            playlist: currentReq.playlist,
            playlistIndex: currentReq.playlistIndex,
            directorySubtitles: currentReq.directorySubtitles,
            folderKey: currentReq.folderKey,
            cloudParentFolderKey: currentReq.cloudParentFolderKey
        )
        activeMediaRequest = updated
        beginPlayback(url: updated.url, seekTo: resumeTime)
        if !updated.subtitleCandidates.isEmpty {
            let storeRef = mediaSourceStore
            subtitleManager.attachCloudCandidates(
                updated.subtitleCandidates,
                preferredTitle: updated.displayTitle,
                preferredTrackID: preservedTrackID,
                isSingleVideoFolder: updated.playlist.count <= 1
            ) { accountID in
                storeRef.secret(for: accountID)
            }
        }
    }

    func showStreamNotice(_ text: String) {
        streamNoticeTask?.cancel()
        streamNoticeText = text
        streamNoticeTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(4.5))
            guard !Task.isCancelled else { return }
            self?.streamNoticeText = nil
        }
    }

    func reResolveCurrentCloudStream(preferTranscode: Bool = false) {
        guard let req = activeMediaRequest,
              let accountID = req.accountID,
              let account = mediaSourceStore.accounts.first(where: { $0.id == accountID }),
              let item = req.cloudItem else {
            return
        }
        let resumeTime = activeCurrentTime > 0 ? activeCurrentTime : pendingSeekSeconds
        let preservedTrackID = subtitleManager.selectedTrackID
        let secret = mediaSourceStore.secret(for: account.id)
        let storeRef = mediaSourceStore
        opticalFlowController.clearError()
        isResolvingHistoryResume = true
        recordUISwitch("reResolveCurrentCloudStream(\(item.name), preferTranscode=\(preferTranscode))")

        Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.isResolvingHistoryResume = false }
            do {
                let resolved: ResolvedPlaybackStream
                switch account.kind {
                case .quark:
                    resolved = try await QuarkDriveClient.resolvePlaybackStream(
                        item: item,
                        cookie: secret,
                        preferTranscode: preferTranscode,
                        onCookieRefresh: { refreshed in
                            Task { @MainActor in
                                storeRef.addOrUpdate(account: account, secret: refreshed)
                            }
                        }
                    )
                case .googleDrive:
                    resolved = try await GoogleDriveClient.resolvePlaybackStream(
                        item: item,
                        secret: secret,
                        onCredentialsRefresh: { refreshed in
                            Task { @MainActor in
                                storeRef.addOrUpdate(account: account, secret: refreshed)
                            }
                        }
                    )
                case .emby:
                    guard let baseURL = EmbyClient.normalizedBaseURL(account.baseURL) else {
                        throw MediaSourceClientError.invalidURL("Emby 地址无效")
                    }
                    resolved = try EmbyClient.buildPlaybackStream(
                        item: item,
                        baseURL: baseURL,
                        token: secret,
                        preferHLS: preferTranscode
                    )
                case .webdav:
                    resolved = try WebDAVClient.buildPlaybackStream(
                        item: item,
                        username: account.username,
                        password: secret
                    )
                }

                let updated = PlaybackMediaRequest(
                    url: resolved.url,
                    headers: resolved.headers,
                    displayTitle: resolved.title,
                    sourceLabel: "\(account.kind.shortBadge) · \(resolved.qualityLabel)",
                    isHLS: resolved.isHLS,
                    alternatives: resolved.alternatives,
                    accountID: account.id,
                    cloudItem: item,
                    subtitleCandidates: req.subtitleCandidates,
                    playlist: req.playlist,
                    playlistIndex: req.playlistIndex,
                    directorySubtitles: req.directorySubtitles,
                    folderKey: req.folderKey,
                    cloudParentFolderKey: req.cloudParentFolderKey ?? resolved.parentFolderKey ?? item.parentFolderKey
                )
                self.openCloudStream(updated, seekTo: resumeTime, preferredSubtitleTrackID: preservedTrackID)
            } catch {
                self.opticalFlowController.recordExternalError("刷新片源直链失败：\(error.localizedDescription)")
            }
        }
    }
}
