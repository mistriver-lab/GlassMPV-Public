import SwiftUI
import UniformTypeIdentifiers

public struct BackupAndCacheView: View {
    @ObservedObject public var bookshelfStore: BookshelfStore
    @ObservedObject public var settingsStore: ReaderSettingsStore
    @ObservedObject public var bookSourceStore: BookSourceStore
    @ObservedObject public var subscriptionStore: SubscriptionStore
    @ObservedObject public var backupManager: BackupManager
    @ObservedObject public var ttsService: TTSPlayerService
    @ObservedObject public var configStore: SourceConfigStore
    @ObservedObject private var downloadManager = OfflineDownloadManager.shared

    @State private var cacheStats = OfflineCacheStats()
    @State private var statusBanner = ""
    @State private var isBusy = false
    @State private var showImportPicker = false
    @State private var showReplaceRestoreAlert = false
    @State private var showClearCacheAlert = false
    @State private var showClearTempCacheAlert = false
    @State private var exportedFileURL: URL?
    @State private var pendingImportData: Data?
    @State private var showImportModeDialog = false

    private let chineseVoices = TTSPlayerService.availableChineseVoices()

    public init(
        bookshelfStore: BookshelfStore,
        settingsStore: ReaderSettingsStore,
        bookSourceStore: BookSourceStore,
        subscriptionStore: SubscriptionStore,
        backupManager: BackupManager = .shared,
        ttsService: TTSPlayerService = .shared,
        configStore: SourceConfigStore = SourceConfigStore()
    ) {
        self.bookshelfStore = bookshelfStore
        self.settingsStore = settingsStore
        self.bookSourceStore = bookSourceStore
        self.subscriptionStore = subscriptionStore
        self.backupManager = backupManager
        self.ttsService = ttsService
        self.configStore = configStore
    }

    public var body: some View {
        Form {
            if !statusBanner.isEmpty {
                Section {
                    Text(statusBanner)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            offlineCacheSection
            if !downloadManager.pendingRecords.isEmpty {
                pendingDownloadsSection
            }
            webdavSection
            localBackupSection
            ttsConfigSection
        }
        .navigationTitle("备份、缓存与听书")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            await refreshCacheStats()
        }
        .fileImporter(
            isPresented: $showImportPicker,
            allowedContentTypes: [.json],
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case .success(let urls):
                guard let url = urls.first else { return }
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                if let data = try? Data(contentsOf: url) {
                    pendingImportData = data
                    showImportModeDialog = true
                } else {
                    statusBanner = "读取本地备份文件失败"
                }
            case .failure(let err):
                statusBanner = "选择文件失败：\(err.localizedDescription)"
            }
        }
        .confirmationDialog("选择恢复方式", isPresented: $showImportModeDialog, titleVisibility: .visible) {
            Button("智能合并（保留较新进度）") {
                restorePendingLocalData(replaceExisting: false)
            }
            Button("完全覆盖本地数据", role: .destructive) {
                restorePendingLocalData(replaceExisting: true)
            }
            Button("取消", role: .cancel) {
                pendingImportData = nil
            }
        }
        .alert("确认清理临时与封面缓存？", isPresented: $showClearTempCacheAlert) {
            Button("仅清理临时缓存", role: .destructive) {
                Task {
                    await OfflineChapterCache.shared.clearTemporaryCache()
                    await refreshCacheStats()
                    statusBanner = "已清理临时浏览缓存与封面图，保留永久离线书库"
                }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("仅删除临时浏览章节（L2）和封面图缓存，你主动下载的永久离线全本（L3）会完整保留。")
        }
        .alert("确认清空全部离线缓存？", isPresented: $showClearCacheAlert) {
            Button("清空全部", role: .destructive) {
                Task {
                    await OfflineChapterCache.shared.clearAll()
                    await refreshCacheStats()
                    statusBanner = "已清空所有离线书库、临时缓存与封面图"
                }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将同时删除永久离线全本、临时浏览章节与封面图缓存，不影响书架和阅读进度。")
        }
        .alert("云端覆盖恢复确认", isPresented: $showReplaceRestoreAlert) {
            Button("覆盖恢复", role: .destructive) {
                Task { await restoreFromWebDAV(replaceExisting: true) }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将使用 WebDAV 云端快照完全替换当前本地书架、书源与订阅。")
        }
    }

    // MARK: - 离线缓存

    private var offlineCacheSection: some View {
        Section {
            LabeledContent("已缓存书籍 / 章节", value: "\(cacheStats.bookCount) 本 · \(cacheStats.chapterCount) 章")
            LabeledContent("永久离线书库 (L3)", value: cacheStats.formattedPermanentSize)
            LabeledContent("临时浏览缓存 (L2)", value: cacheStats.formattedTemporarySize)
            LabeledContent("封面图片缓存", value: "\(cacheStats.coverImageCount) 张 · \(cacheStats.formattedCoverSize)")
            LabeledContent("总占用磁盘空间", value: cacheStats.formattedSize)

            Picker("阅读时静默预缓存", selection: $downloadManager.policy.autoPrefetchAheadCount) {
                ForEach(CachePolicySettings.prefetchOptions, id: \.self) { count in
                    Text(count == 0 ? "仅预载相邻 1 章" : "后续 \(count) 章").tag(count)
                }
            }

            Picker("临时缓存上限 (LRU)", selection: $downloadManager.policy.temporaryCacheLimitMB) {
                ForEach(CachePolicySettings.cacheLimitOptionsMB, id: \.self) { mb in
                    Text(mb >= 1024 ? "\(mb / 1024) GB" : "\(mb) MB").tag(mb)
                }
            }

            Toggle("仅 Wi-Fi 批量离线下载", isOn: $downloadManager.policy.wifiOnlyBatchDownload)

            Button("刷新缓存统计") {
                Task { await refreshCacheStats() }
            }

            Button("清理临时与封面缓存（保留离线全本）") {
                showClearTempCacheAlert = true
            }
            .disabled(cacheStats.temporaryBytes == 0 && cacheStats.coverBytes == 0)

            Button("清空全部缓存（含永久离线书库）", role: .destructive) {
                showClearCacheAlert = true
            }
            .disabled(cacheStats.totalBytes == 0)
        } header: {
            Text("多级缓存与离线引擎（L1/L2/L3）")
        } footer: {
            Text("主动批量下载的书籍存放在 Application Support 永久离线区（防 iOS 自动清空）；自动预读与封面图存放在临时缓存区并按 LRU 上限自动淘汰。")
        }
    }

    // MARK: - 断点续传与失败重试队列

    private var pendingDownloadsSection: some View {
        Section {
            ForEach(downloadManager.pendingRecords, id: \.bookKey) { record in
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(record.bookName)
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                        Spacer()
                        Text("待续 \(record.remainingItemIds.count) · 失败 \(record.failedItemIds.count)")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    HStack(spacing: 10) {
                        Button(record.remainingItemIds.isEmpty ? "重试失败章" : "断点续传") {
                            Task {
                                let ok = await downloadManager.resumePendingRecord(
                                    record,
                                    retryFailedOnly: record.remainingItemIds.isEmpty,
                                    account: configStore.account,
                                    showParagraphComments: settingsStore.settings.showParagraphComments,
                                    showChapterReview: settingsStore.settings.showChapterReview
                                )
                                statusBanner = ok ? "已启动《\(record.bookName)》断点续传" : "未能启动续传（请检查 Wi-Fi 策略或目录）"
                            }
                        }
                        .font(.caption.weight(.semibold))
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)

                        Button("清除记录", role: .destructive) {
                            downloadManager.discardPendingRecord(bookKey: record.bookKey)
                        }
                        .font(.caption)
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }
                .padding(.vertical, 4)
            }
        } header: {
            Text("未完成与失败离线任务（断点续传）")
        }
    }

    // MARK: - WebDAV 备份

    private var webdavSection: some View {
        Section {
            TextField("WebDAV 服务器地址", text: $backupManager.config.serverURL)
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()

            TextField("账号 / 邮箱", text: $backupManager.config.username)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()

            SecureField("应用专用密码", text: $backupManager.config.password)

            TextField("云端备份目录名", text: $backupManager.config.remoteFolder)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()

            Toggle("退后台自动静默备份", isOn: $backupManager.config.autoBackupEnabled)

            if backupManager.config.autoBackupEnabled {
                Picker("自动备份间隔", selection: $backupManager.config.autoBackupIntervalHours) {
                    Text("每 6 小时").tag(6)
                    Text("每 12 小时").tag(12)
                    Text("每天 (24h)").tag(24)
                    Text("每 3 天 (72h)").tag(72)
                }
            }

            if let lastDate = backupManager.config.lastBackupAt {
                LabeledContent("上次云备份", value: lastDate.formatted(date: .abbreviated, time: .shortened))
            }

            Button("测试 WebDAV 连通性") {
                Task { await testWebDAV() }
            }
            .disabled(isBusy || !backupManager.config.isConfigured)

            Button("一键上传备份到 WebDAV") {
                Task { await uploadToWebDAV() }
            }
            .disabled(isBusy || !backupManager.config.isConfigured)

            Button("从 WebDAV 智能合并恢复") {
                Task { await restoreFromWebDAV(replaceExisting: false) }
            }
            .disabled(isBusy || !backupManager.config.isConfigured)

            Button("从 WebDAV 完全覆盖恢复", role: .destructive) {
                showReplaceRestoreAlert = true
            }
            .disabled(isBusy || !backupManager.config.isConfigured)
        } header: {
            Text("WebDAV 云端备份（推荐自签/巨魔用户）")
        } footer: {
            Text("自签 IPA 通常无法使用 iCloud 同步。配置坚果云（https://dav.jianguoyun.com/dav/）或自建 WebDAV，即可完整同步书架、阅读进度、排版、听书、书源与订阅。")
        }
    }

    // MARK: - 本地 JSON 备份

    private var localBackupSection: some View {
        Section {
            Button("生成本地 JSON 备份文件") {
                generateLocalBackupFile()
            }
            if let exportedFileURL {
                ShareLink(item: exportedFileURL) {
                    Label("导出 / 分享备份文件（\(exportedFileURL.lastPathComponent)）", systemImage: "square.and.arrow.up")
                }
            }
            Button("从本地 JSON 文件恢复") {
                showImportPicker = true
            }
        } header: {
            Text("本地文件备份")
        }
    }

    // MARK: - 听书语音设置

    private var ttsConfigSection: some View {
        Section {
            Picker("听书引擎", selection: $ttsService.settings.mode) {
                ForEach(TTSEngineMode.allCases) { mode in
                    Text(mode.displayName).tag(mode)
                }
            }

            HStack {
                Text("语速")
                Slider(value: $ttsService.settings.speechRate, in: 0.5...2.2, step: 0.1)
                Text(String(format: "%.1fx", ttsService.settings.speechRate))
                    .font(.caption.monospacedDigit())
                    .frame(width: 38)
            }

            Toggle("切换章节时朗读章节标题", isOn: $ttsService.settings.readChapterTitle)

            Picker("默认定时关闭", selection: $ttsService.settings.defaultTimerMinutes) {
                Text("关闭").tag(0)
                Text("15 分钟").tag(15)
                Text("30 分钟").tag(30)
                Text("45 分钟").tag(45)
                Text("60 分钟").tag(60)
            }

            if ttsService.settings.mode == .system {
                Picker("系统中文音色", selection: $ttsService.settings.systemVoiceIdentifier) {
                    Text("自动选择默认中文").tag("")
                    ForEach(chineseVoices) { v in
                        Text("\(v.name)（\(v.qualityLabel)）").tag(v.id)
                    }
                }
            } else {
                TextField("HttpTTS URL 模板（支持 {{speakText}} / {{speakSpeed}}）", text: $ttsService.settings.httpTTSUrlTemplate, axis: .vertical)
                    .lineLimit(2...4)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                TextField("可选 Headers JSON（如 {\"Authorization\":\"Bearer ...\"}）", text: $ttsService.settings.httpTTSHeadersJSON, axis: .vertical)
                    .lineLimit(2...3)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            }
        } header: {
            Text("听书（TTS）语音配置")
        } footer: {
            Text("支持后台锁屏连播、耳机拔出自动暂停与来电中断恢复。HttpTTS 兼容轻阅读 / Legado 模板，如 http://ip:8080/api/5/tts?text={{speakText}}&speakSpeed={{speakSpeed}}，请求异常时自动回退系统语音。")
        }
    }

    // MARK: - Actions

    private func refreshCacheStats() async {
        cacheStats = await OfflineChapterCache.shared.stats()
    }

    private func testWebDAV() async {
        isBusy = true
        defer { isBusy = false }
        do {
            let msg = try await WebDAVClient.shared.testConnection(config: backupManager.config)
            statusBanner = "WebDAV \(msg)"
            backupManager.config.lastStatusMessage = msg
        } catch {
            statusBanner = error.localizedDescription
        }
    }

    private func uploadToWebDAV() async {
        isBusy = true
        defer { isBusy = false }
        do {
            let (snapshot, data) = try backupManager.encodeSnapshot(
                bookshelfStore: bookshelfStore,
                settingsStore: settingsStore,
                ttsService: ttsService,
                bookSourceStore: bookSourceStore,
                subscriptionStore: subscriptionStore
            )
            try await WebDAVClient.shared.uploadBackup(data, config: backupManager.config)
            backupManager.config.lastBackupAt = Date()
            let msg = "云端备份成功：\(snapshot.summaryText)"
            backupManager.config.lastStatusMessage = msg
            statusBanner = msg
            ReadLog.info(.sync, "WebDAV 上传备份成功", detail: msg)
        } catch {
            statusBanner = error.localizedDescription
            ReadLog.error(.sync, "WebDAV 上传备份失败", detail: error.localizedDescription)
        }
    }

    private func restoreFromWebDAV(replaceExisting: Bool) async {
        isBusy = true
        defer { isBusy = false }
        do {
            let data = try await WebDAVClient.shared.downloadBackup(config: backupManager.config)
            let snapshot = try BackupManager.decodeSnapshot(from: data)
            let msg = backupManager.applySnapshot(
                snapshot,
                replaceExisting: replaceExisting,
                bookshelfStore: bookshelfStore,
                settingsStore: settingsStore,
                ttsService: ttsService,
                bookSourceStore: bookSourceStore,
                subscriptionStore: subscriptionStore
            )
            statusBanner = "WebDAV \(msg)"
        } catch {
            statusBanner = error.localizedDescription
            ReadLog.error(.sync, "WebDAV 恢复失败", detail: error.localizedDescription)
        }
    }

    private func generateLocalBackupFile() {
        do {
            let (snapshot, data) = try backupManager.encodeSnapshot(
                bookshelfStore: bookshelfStore,
                settingsStore: settingsStore,
                ttsService: ttsService,
                bookSourceStore: bookSourceStore,
                subscriptionStore: subscriptionStore
            )
            exportedFileURL = try backupManager.writeLocalExportFile(data)
            statusBanner = "已生成本地备份：\(snapshot.summaryText)，点击下方按钮即可分享保存。"
        } catch {
            statusBanner = "生成本地备份失败：\(error.localizedDescription)"
        }
    }

    private func restorePendingLocalData(replaceExisting: Bool) {
        guard let data = pendingImportData else { return }
        pendingImportData = nil
        do {
            let snapshot = try BackupManager.decodeSnapshot(from: data)
            let msg = backupManager.applySnapshot(
                snapshot,
                replaceExisting: replaceExisting,
                bookshelfStore: bookshelfStore,
                settingsStore: settingsStore,
                ttsService: ttsService,
                bookSourceStore: bookSourceStore,
                subscriptionStore: subscriptionStore
            )
            statusBanner = "本地恢复完成：\(msg)"
        } catch {
            statusBanner = error.localizedDescription
        }
    }
}
