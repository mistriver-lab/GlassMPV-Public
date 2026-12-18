import Foundation

@MainActor
extension PlayerCoordinator {
    var currentFolderIntroSeconds: Int {
        preferencesStore.introDuration(forFolderKey: activeFolderKey)
    }

    func skipIntro() {
        let target = Double(currentFolderIntroSeconds)
        guard target >= 5 else { return }
        let clamped = activeDuration > 1 ? min(target, max(0, activeDuration - 5)) : target
        recordUISwitch("skipIntro -> \(Int(clamped))s")
        seek(to: clamped)
    }

    func rememberCurrentPositionAsIntro() {
        guard let folderKey = activeFolderKey, activeCurrentTime >= 15 else { return }
        let rounded = Int(activeCurrentTime.rounded())
        preferencesStore.setIntroDuration(rounded, forFolderKey: folderKey)
        showStreamNotice("已记住本目录片头 \(WatchHistoryEntry.formatClock(Double(rounded)))")
        recordUISwitch("rememberIntro -> \(rounded)s for \(folderKey)")
    }

    func resetCurrentFolderIntro() {
        guard let folderKey = activeFolderKey else { return }
        preferencesStore.clearIntroDuration(forFolderKey: folderKey)
        showStreamNotice("已恢复默认片头时长")
    }

    func resolveActiveHistoryEntryID(for url: URL) -> String {
        if let req = activeMediaRequest, let item = req.cloudItem {
            let kind: WatchHistorySourceKind
            switch item.sourceKind {
            case .quark: kind = .quark
            case .googleDrive: kind = .googleDrive
            case .emby: kind = .emby
            case .webdav: kind = .webdav
            }
            return WatchHistoryEntry.makeEntryID(
                sourceKind: kind,
                accountID: req.accountID,
                cloudItemID: item.id
            )
        }
        if url.isFileURL {
            return WatchHistoryEntry.makeEntryID(sourceKind: .local, localURL: url)
        }
        return WatchHistoryEntry.makeEntryID(sourceKind: .streamURL, streamURL: url)
    }

    func showResumeToast(at seconds: Double) {
        resumeToastTask?.cancel()
        resumeToastText = "已从 \(WatchHistoryEntry.formatClock(seconds)) 续播"
        resumeToastTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(4.0))
            guard !Task.isCancelled else { return }
            self?.resumeToastText = nil
        }
    }

    func saveWatchProgressNow(overridePosition: Double? = nil, forceThumbnail: Bool = false) {
        guard let url = currentURL else { return }
        let entryID = activeHistoryEntryID ?? resolveActiveHistoryEntryID(for: url)
        activeHistoryEntryID = entryID
        let pos = overridePosition ?? activeCurrentTime
        let dur = activeDuration
        guard pos.isFinite else { return }

        if let req = activeMediaRequest {
            let kind: WatchHistorySourceKind
            switch req.cloudItem?.sourceKind {
            case .quark: kind = .quark
            case .googleDrive: kind = .googleDrive
            case .emby: kind = .emby
            case .webdav: kind = .webdav
            case nil: kind = .streamURL
            }
            let badge = req.cloudItem?.sourceKind.shortBadge ?? req.sourceLabel
            watchHistoryStore.upsertProgress(
                id: entryID,
                title: req.displayTitle,
                subtitle: req.cloudItem?.subtitle ?? req.sourceLabel,
                sourceKind: kind,
                sourceBadge: badge,
                accountID: req.accountID,
                cloudItem: req.cloudItem,
                cloudParentFolderKey: req.cloudParentFolderKey ?? req.cloudItem?.parentFolderKey,
                folderKey: req.folderKey,
                subtitleCandidates: req.subtitleCandidates.isEmpty ? nil : req.subtitleCandidates,
                selectedSubtitleTrackID: subtitleManager.selectedTrackID,
                streamURL: req.cloudItem == nil ? req.url : nil,
                artworkURL: req.cloudItem?.artworkURL,
                positionSeconds: pos,
                durationSeconds: dur > 0 ? dur : (req.cloudItem?.durationSeconds ?? 0)
            )
        } else if url.isFileURL {
            let resText = (activeVideoWidth > 0 && activeVideoHeight > 0) ? "\(activeVideoWidth)×\(activeVideoHeight)" : "本地视频"
            watchHistoryStore.upsertProgress(
                id: entryID,
                title: url.lastPathComponent,
                subtitle: resText,
                sourceKind: .local,
                sourceBadge: "本地",
                localURL: url,
                positionSeconds: pos,
                durationSeconds: dur
            )
        } else {
            watchHistoryStore.upsertProgress(
                id: entryID,
                title: url.lastPathComponent.isEmpty ? url.absoluteString : url.lastPathComponent,
                subtitle: url.host ?? "网络串流",
                sourceKind: .streamURL,
                sourceBadge: "网络流",
                streamURL: url,
                positionSeconds: pos,
                durationSeconds: dur
            )
        }

        if (forceThumbnail || pos >= 3.0) && !thumbnailCapturedEntryIDs.contains(entryID) {
            captureThumbnailIfNeeded(for: entryID)
        }
    }

    private func captureThumbnailIfNeeded(for entryID: String) {
        guard let pb = opticalFlowController.captureCurrentFrameForThumbnail() else { return }
        thumbnailCapturedEntryIDs.insert(entryID)
        let box = RemoteSendablePixelBuffer(buffer: pb)
        let storeRef = watchHistoryStore
        Task.detached(priority: .utility) {
            guard let jpegData = WatchHistoryStore.renderJPEGThumbnail(from: box.buffer) else { return }
            await MainActor.run {
                storeRef.saveThumbnailJPEG(jpegData, for: entryID)
            }
        }
    }

    func recordSelectedSubtitleTrackID(_ trackID: String?) {
        guard let entryID = activeHistoryEntryID else { return }
        watchHistoryStore.updateSubtitleContext(
            forID: entryID,
            selectedSubtitleTrackID: .some(trackID)
        )
    }

    private static func extractRawFolderKey(fromPinnedID pinnedID: String?, accountID: UUID) -> String? {
        guard let pinnedID, !pinnedID.isEmpty else { return nil }
        let prefix = "\(accountID.uuidString)::"
        if pinnedID.hasPrefix(prefix) {
            return String(pinnedID.dropFirst(prefix.count))
        }
        return nil
    }

    func resumeFromHistory(_ entry: WatchHistoryEntry, fromBeginning: Bool = false) {
        let seekTarget = (fromBeginning || entry.isCompleted) ? 0 : max(0, entry.positionSeconds - 2.0)
        opticalFlowController.clearError()

        switch entry.sourceKind {
        case .local:
            guard let path = entry.localFilePath else {
                opticalFlowController.recordExternalError("该本地视频记录缺少文件路径，请重新从文件或相册打开。")
                return
            }
            let url = URL(fileURLWithPath: path)
            guard FileManager.default.isReadableFile(atPath: path) else {
                opticalFlowController.recordExternalError("本地文件《\(entry.title)》已不存在或不可读取。")
                return
            }
            open(url: url, isSecurityScoped: false, seekTo: seekTarget)

        case .streamURL:
            guard let urlStr = entry.streamURLString, let url = URL(string: urlStr) else {
                opticalFlowController.recordExternalError("该串流记录地址无效。")
                return
            }
            open(url: url, isSecurityScoped: false, seekTo: seekTarget)

        case .quark, .googleDrive, .emby, .webdav:
            guard let accountID = entry.accountID,
                  let account = mediaSourceStore.accounts.first(where: { $0.id == accountID }),
                  let itemID = entry.cloudItemID else {
                opticalFlowController.recordExternalError("关联的云端片源账号已删除或凭证缺失，请重新挂载后播放。")
                return
            }
            let secret = mediaSourceStore.secret(for: account.id)
            let initialParentKey = entry.cloudParentFolderKey
                ?? Self.extractRawFolderKey(fromPinnedID: entry.folderKey, accountID: account.id)
                ?? (account.kind == .webdav ? URL(string: itemID).flatMap { WebDAVClient.parentDirectoryURL(for: $0)?.absoluteString } : nil)
            let item = CloudMediaItem(
                id: itemID,
                name: entry.cloudItemName ?? entry.title,
                isDirectory: false,
                durationSeconds: entry.durationSeconds > 0 ? entry.durationSeconds : nil,
                fileExtension: entry.cloudItemExtension ?? (entry.title as NSString).pathExtension.lowercased(),
                subtitle: entry.subtitle,
                artworkURL: entry.artworkURLString.flatMap { URL(string: $0) },
                sourceKind: account.kind,
                mediaSourceId: entry.cloudMediaSourceID,
                container: entry.cloudContainer,
                directURL: account.kind == .webdav ? URL(string: itemID) : nil,
                parentFolderKey: initialParentKey
            )
            isResolvingHistoryResume = true
            let storeRef = mediaSourceStore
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
                            preferTranscode: false,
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
                            preferHLS: false
                        )
                    case .webdav:
                        resolved = try WebDAVClient.buildPlaybackStream(
                            item: item,
                            username: account.username,
                            password: secret
                        )
                    }
                    let effectiveParentKey = initialParentKey ?? resolved.parentFolderKey
                    let effectiveFolderKey = entry.folderKey
                        ?? effectiveParentKey.map { PinnedFolder.makeID(accountID: account.id, folderKey: $0) }
                    let cachedSubs = entry.cachedSubtitleCandidates ?? []
                    let req = PlaybackMediaRequest(
                        url: resolved.url,
                        headers: resolved.headers,
                        displayTitle: resolved.title,
                        sourceLabel: "\(account.kind.shortBadge) · \(resolved.qualityLabel)",
                        isHLS: resolved.isHLS,
                        alternatives: resolved.alternatives,
                        accountID: account.id,
                        cloudItem: item,
                        subtitleCandidates: cachedSubs,
                        folderKey: effectiveFolderKey,
                        cloudParentFolderKey: effectiveParentKey
                    )
                    self.openCloudStream(
                        req,
                        seekTo: seekTarget,
                        preferredSubtitleTrackID: entry.selectedSubtitleTrackID
                    )
                    self.hydrateCloudFolderContextAfterResume(
                        entryID: entry.id,
                        account: account,
                        item: item,
                        knownParentFolderKey: effectiveParentKey,
                        preferredSubtitleTrackID: entry.selectedSubtitleTrackID
                    )
                } catch {
                    self.opticalFlowController.recordExternalError("续播《\(entry.title)》失败：\(error.localizedDescription)")
                }
            }
        }
    }

    private func hydrateCloudFolderContextAfterResume(
        entryID: String,
        account: MediaSourceAccount,
        item: CloudMediaItem,
        knownParentFolderKey: String?,
        preferredSubtitleTrackID: String?
    ) {
        let scanGen = cloudContextGeneration
        let secret = mediaSourceStore.secret(for: account.id)
        let storeRef = mediaSourceStore
        subtitleManager.isScanningCloudDirectory = true

        Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                if self.cloudContextGeneration == scanGen {
                    self.subtitleManager.isScanningCloudDirectory = false
                }
            }

            var resolvedParentKey = knownParentFolderKey
            var effectiveItem = item
            var directoryItems: [CloudMediaItem] = []

            switch account.kind {
            case .quark:
                if resolvedParentKey == nil || resolvedParentKey?.isEmpty == true {
                    resolvedParentKey = await QuarkDriveClient.fetchParentFolderID(
                        fid: item.id,
                        cookie: secret,
                        onCookieRefresh: { refreshed in
                            Task { @MainActor in
                                storeRef.addOrUpdate(account: account, secret: refreshed)
                            }
                        }
                    )
                }
                if let parentKey = resolvedParentKey {
                    let quarkPid = parentKey.isEmpty ? "0" : parentKey
                    if let fetched = try? await QuarkDriveClient.listDirectory(
                        parentFid: quarkPid,
                        cookie: secret,
                        onCookieRefresh: { refreshed in
                            Task { @MainActor in
                                storeRef.addOrUpdate(account: account, secret: refreshed)
                            }
                        }
                    ) {
                        directoryItems = fetched
                    }
                }

            case .googleDrive:
                if resolvedParentKey == nil || resolvedParentKey?.isEmpty == true {
                    resolvedParentKey = await GoogleDriveClient.fetchParentFolderID(
                        fileId: item.id,
                        secret: secret,
                        onCredentialsRefresh: { refreshed in
                            Task { @MainActor in
                                storeRef.addOrUpdate(account: account, secret: refreshed)
                            }
                        }
                    )
                }
                if let parentKey = resolvedParentKey {
                    let drivePid = parentKey.isEmpty ? GoogleDriveClient.rootFolderID : parentKey
                    if let fetched = try? await GoogleDriveClient.listDirectory(
                        parentId: drivePid,
                        secret: secret,
                        onCredentialsRefresh: { refreshed in
                            Task { @MainActor in
                                storeRef.addOrUpdate(account: account, secret: refreshed)
                            }
                        }
                    ) {
                        directoryItems = fetched
                    }
                }

            case .emby:
                if resolvedParentKey == nil || effectiveItem.embeddedSubtitleCandidates.isEmpty {
                    if let detailed = try? await EmbyClient.fetchItemDetail(
                        account: account,
                        token: secret,
                        itemId: item.id
                    ) {
                        effectiveItem = detailed
                        if resolvedParentKey == nil {
                            resolvedParentKey = detailed.parentFolderKey
                        }
                    }
                }
                if let parentKey = resolvedParentKey, !parentKey.isEmpty,
                   let fetched = try? await EmbyClient.listItems(
                    account: account,
                    token: secret,
                    parentId: parentKey
                   ) {
                    directoryItems = fetched
                }

            case .webdav:
                let parentURL = resolvedParentKey.flatMap { URL(string: $0) }
                    ?? item.directURL.flatMap { WebDAVClient.parentDirectoryURL(for: $0) }
                if let parentURL {
                    resolvedParentKey = parentURL.absoluteString
                    if let fetched = try? await WebDAVClient.listDirectory(
                        url: parentURL,
                        username: account.username,
                        password: secret
                    ) {
                        directoryItems = fetched
                    }
                }
            }

            guard self.cloudContextGeneration == scanGen,
                  let currentReq = self.activeMediaRequest,
                  currentReq.cloudItem?.id == item.id else {
                return
            }

            if let matchedFromDir = directoryItems.first(where: { $0.id == item.id }) {
                effectiveItem = matchedFromDir
            }
            let freshSecret = storeRef.secret(for: account.id)
            let dirSubs = directoryItems.filter { $0.isSubtitle }
            let videoPlaylist = directoryItems.filter { !$0.isDirectory && !$0.isSubtitle }
            let playlistIdx = videoPlaylist.firstIndex(where: { $0.id == item.id })
            let effectiveFolderKey = currentReq.folderKey
                ?? resolvedParentKey.map { PinnedFolder.makeID(accountID: account.id, folderKey: $0) }

            let subCandidates = SubtitleManager.buildCloudSubtitleCandidates(
                for: effectiveItem,
                directorySubtitles: dirSubs,
                account: account,
                secret: freshSecret,
                isSingleVideoFolder: videoPlaylist.count <= 1
            )

            let enrichedReq = PlaybackMediaRequest(
                url: currentReq.url,
                headers: currentReq.headers,
                displayTitle: currentReq.displayTitle,
                sourceLabel: currentReq.sourceLabel,
                isHLS: currentReq.isHLS,
                alternatives: currentReq.alternatives,
                accountID: currentReq.accountID,
                cloudItem: effectiveItem,
                subtitleCandidates: subCandidates,
                playlist: videoPlaylist,
                playlistIndex: playlistIdx,
                directorySubtitles: dirSubs,
                folderKey: effectiveFolderKey,
                cloudParentFolderKey: resolvedParentKey
            )
            self.activeMediaRequest = enrichedReq
            self.activePlaylist = videoPlaylist
            self.activePlaylistIndex = playlistIdx
            self.activeDirectorySubtitles = dirSubs

            if !subCandidates.isEmpty {
                self.subtitleManager.attachCloudCandidates(
                    subCandidates,
                    preferredTitle: effectiveItem.name,
                    preferredTrackID: preferredSubtitleTrackID,
                    isSingleVideoFolder: videoPlaylist.count <= 1
                ) { accID in
                    storeRef.secret(for: accID)
                }
            }

            self.watchHistoryStore.updateSubtitleContext(
                forID: entryID,
                cloudParentFolderKey: resolvedParentKey,
                folderKey: effectiveFolderKey,
                subtitleCandidates: subCandidates.isEmpty ? nil : subCandidates
            )
            self.opticalFlowController.appendLog(
                "[sub] 历史续播已扫描原云盘目录(\(resolvedParentKey ?? "unknown"))：发现 \(dirSubs.count) 条同目录字幕 / \(subCandidates.count) 条候选"
            )
        }
    }
}
