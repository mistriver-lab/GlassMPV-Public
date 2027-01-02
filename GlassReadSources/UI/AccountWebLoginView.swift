import SwiftUI
import WebKit

public struct AccountSettingsView: View {
    @ObservedObject public var configStore: SourceConfigStore
    @ObservedObject public var bookshelfStore: BookshelfStore
    @ObservedObject public var settingsStore: ReaderSettingsStore
    @ObservedObject public var bookSourceStore: BookSourceStore
    @ObservedObject public var subscriptionStore: SubscriptionStore

    private enum AccountField: Hashable {
        case fanqieToken
        case dahuilangEmail
        case dahuilangPassword
        case customHost
    }

    @FocusState private var focusedField: AccountField?
    @State private var emailInput = ""
    @State private var passwordInput = ""
    @State private var manualFanqieToken = ""
    @State private var statusBanner = ""
    @State private var isBusy = false
    @State private var isBenchmarking = false
    @State private var showFanqieWebLogin = false
    @State private var hostLatencies: [String: String] = [:]
    @State private var errorLogCount: Int = 0

    public init(
        configStore: SourceConfigStore,
        bookshelfStore: BookshelfStore,
        settingsStore: ReaderSettingsStore = ReaderSettingsStore(),
        bookSourceStore: BookSourceStore = BookSourceStore(),
        subscriptionStore: SubscriptionStore = SubscriptionStore()
    ) {
        self.configStore = configStore
        self.bookshelfStore = bookshelfStore
        self.settingsStore = settingsStore
        self.bookSourceStore = bookSourceStore
        self.subscriptionStore = subscriptionStore
    }

    public var body: some View {
        NavigationStack {
            Form {
                profileHeaderSection
                sourceAndDiagnosticsSection
                fanqieSection
                dahuilangSection
                serverSection
            }
            .scrollContentBackground(.hidden)
            .background(GlassReadPalette.pageBackground)
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("我的与同步")
            .toolbar {
                ToolbarItemGroup(placement: .keyboard) {
                    if focusedField == .dahuilangEmail {
                        Button("下一项") {
                            focusedField = .dahuilangPassword
                        }
                    } else if focusedField == .dahuilangPassword {
                        Button("上一项") {
                            focusedField = .dahuilangEmail
                        }
                    }
                    Spacer()
                    Button("完成") {
                        dismissKeyboard()
                    }
                    .fontWeight(.semibold)
                }
            }
            .onAppear {
                emailInput = configStore.account.qtEmail
                manualFanqieToken = configStore.account.fanqieSessionId
                Task {
                    let counts = await ReadDiagnosticsLogger.shared.errorAndWarnCount()
                    errorLogCount = counts.errors
                }
            }
            .sheet(isPresented: $showFanqieWebLogin) {
                FanqieWebLoginSheet { extractedCookie in
                    manualFanqieToken = FanqieSyncService.sanitizeSessionId(extractedCookie)
                    Task { await verifyAndSaveFanqieSession(extractedCookie) }
                }
            }
        }
    }

    private var profileHeaderSection: some View {
        let acc = configStore.account
        let displayName: String = {
            if !acc.fanqieUserName.isEmpty { return acc.fanqieUserName }
            if !acc.qtNickname.isEmpty { return acc.qtNickname }
            if !acc.qtEmail.isEmpty { return acc.qtEmail }
            return "GlassRead 读者"
        }()
        let cloudReadyCount = (acc.isFanqieLoggedIn ? 1 : 0) + (acc.isDahuilangLoggedIn ? 1 : 0)
        return Section {
            VStack(spacing: 14) {
                HStack(spacing: 14) {
                    ZStack {
                        Circle()
                            .fill(GlassReadPalette.heroGradient)
                            .frame(width: 52, height: 52)
                        Image(systemName: "book.pages.fill")
                            .font(.system(size: 22, weight: .semibold))
                            .foregroundStyle(.white)
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        Text(displayName)
                            .font(.headline)
                        HStack(spacing: 6) {
                            Label(
                                cloudReadyCount > 0 ? "已连通 \(cloudReadyCount) 个云端通道" : "本地阅读模式",
                                systemImage: cloudReadyCount > 0 ? "checkmark.icloud.fill" : "icloud.slash"
                            )
                            .font(.caption)
                            .foregroundStyle(cloudReadyCount > 0 ? GlassReadPalette.emerald : .secondary)
                        }
                    }
                    Spacer()
                }

                Divider()

                HStack {
                    profileMetric(value: "\(bookshelfStore.entries.count)", label: "书架藏书")
                    Divider().frame(height: 26)
                    profileMetric(value: "\(max(0, bookshelfStore.availableGroupNames.count - 1))", label: "书架分组")
                    Divider().frame(height: 26)
                    profileMetric(value: "\(bookSourceStore.enabledSources.count)", label: "启用书源")
                }
            }
            .padding(.vertical, 6)
        }
    }

    private func profileMetric(value: String, label: String) -> some View {
        VStack(spacing: 3) {
            Text(value)
                .font(.title3.weight(.bold).monospacedDigit())
                .foregroundStyle(.primary)
            Text(label)
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
    }

    private var sourceAndDiagnosticsSection: some View {
        Section {
            NavigationLink {
                BackupAndCacheView(
                    bookshelfStore: bookshelfStore,
                    settingsStore: settingsStore,
                    bookSourceStore: bookSourceStore,
                    subscriptionStore: subscriptionStore,
                    configStore: configStore
                )
            } label: {
                HStack(spacing: 12) {
                    GlassIconBadge(systemName: "externaldrive.badge.icloud", color: .blue)
                    Text("备份、离线缓存与听书")
                        .foregroundStyle(.primary)
                    Spacer()
                    Text("WebDAV · TTS")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            NavigationLink {
                BookSourceManagerView(bookSourceStore: bookSourceStore)
            } label: {
                HStack(spacing: 12) {
                    GlassIconBadge(systemName: "books.vertical.fill", color: GlassReadPalette.accent)
                    Text("书源管理（Legado 兼容）")
                        .foregroundStyle(.primary)
                    Spacer()
                    Text("\(bookSourceStore.enabledSources.count)/\(bookSourceStore.sources.count)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            NavigationLink {
                SubscriptionCenterView(
                    subscriptionStore: subscriptionStore,
                    bookSourceStore: bookSourceStore
                )
            } label: {
                HStack(spacing: 12) {
                    GlassIconBadge(systemName: "antenna.radiowaves.left.and.right", color: .purple)
                    Text("订阅中心（规则 / RSS）")
                        .foregroundStyle(.primary)
                    Spacer()
                    Text("\(subscriptionStore.subscriptions.count) 项")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            NavigationLink {
                DiagnosticsLogView(
                    configStore: configStore,
                    bookshelfStore: bookshelfStore,
                    bookSourceStore: bookSourceStore
                )
            } label: {
                HStack(spacing: 12) {
                    GlassIconBadge(systemName: "ladybug.fill", color: errorLogCount > 0 ? .red : GlassReadPalette.emerald)
                    Text("日志与 Bug 检测")
                        .foregroundStyle(.primary)
                    Spacer()
                    if errorLogCount > 0 {
                        Text("\(errorLogCount) 异常")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(Color.red, in: Capsule())
                    } else {
                        Text("正常")
                            .font(.caption)
                            .foregroundStyle(GlassReadPalette.emerald)
                    }
                }
            }
        } header: {
            Text("书源、订阅与诊断")
        } footer: {
            Text("支持网络/文件/剪贴板导入 Legado 书源、规则与 RSS 订阅、WebDAV 备份及实时日志自检。")
        }
    }

    private var fanqieSection: some View {
        Section {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text(configStore.account.isFanqieLoggedIn ? "番茄账号：\(configStore.account.fanqieUserName.isEmpty ? "已绑定" : configStore.account.fanqieUserName)" : "未绑定番茄小说账号")
                        .font(.subheadline.weight(.semibold))
                    Text("用于拉取番茄书架、分组、历史与个性推荐")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button(configStore.account.isFanqieLoggedIn ? "重登" : "网页登录") {
                    dismissKeyboard()
                    showFanqieWebLogin = true
                }
                .buttonStyle(.borderedProminent)
                .tint(.orange)
                .controlSize(.small)
            }

            HStack {
                TextField("或手动粘贴番茄 Cookie / sessionid", text: $manualFanqieToken)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .focused($focusedField, equals: .fanqieToken)
                    .submitLabel(.done)
                    .onSubmit { dismissKeyboard() }
                Button("验证") {
                    dismissKeyboard()
                    Task { await verifyAndSaveFanqieSession(manualFanqieToken) }
                }
                .disabled(manualFanqieToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isBusy)
            }

            Toggle("同步阅读进度与书架操作到番茄官方", isOn: $configStore.account.experimentalFanqieWriteBack)

            if configStore.account.isFanqieLoggedIn {
                let hasCsrf = !FanqieSyncService.extractCsrfToken(from: configStore.account.effectiveFanqieCookie).isEmpty
                HStack(spacing: 6) {
                    Image(systemName: hasCsrf ? "checkmark.shield.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(hasCsrf ? .green : .orange)
                    Text(hasCsrf ? "已含完整 Cookie（支持番茄进度回传与加/删书架）" : "缺少 passport_csrf_token，请点右上角「重登」重新提取以启用番茄回传")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Button("退出番茄绑定", role: .destructive) {
                    configStore.logoutFanqie()
                    manualFanqieToken = ""
                }
            }
        } header: {
            Text("番茄小说同步")
        } footer: {
            Text("点击「网页登录」登录番茄官网后，点右上角「提取登录态」即可自动捕获完整 Cookie（含 sessionid 与 passport_csrf_token），用于同步书架与回传阅读进度。")
        }
    }

    private var dahuilangSection: some View {
        Section {
            if configStore.account.isDahuilangLoggedIn {
                LabeledContent("昵称", value: configStore.account.qtNickname.isEmpty ? configStore.account.qtEmail : configStore.account.qtNickname)
                LabeledContent("会员状态", value: configStore.account.qtVipSummary.isEmpty ? "已登录" : configStore.account.qtVipSummary)
                Toggle("同步阅读进度到大灰狼云端书架", isOn: $configStore.account.autoSyncDahuilangShelf)
                Button("刷新会员状态") {
                    Task { await refreshDahuilangProfile() }
                }
                Button("退出大灰狼账号", role: .destructive) {
                    configStore.logoutDahuilang()
                }
            } else {
                TextField("大灰狼书源邮箱", text: $emailInput)
                    .keyboardType(.emailAddress)
                    .textContentType(.emailAddress)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .focused($focusedField, equals: .dahuilangEmail)
                    .submitLabel(.next)
                    .onSubmit {
                        focusedField = .dahuilangPassword
                    }

                SecureField("密码", text: $passwordInput)
                    .textContentType(.password)
                    .focused($focusedField, equals: .dahuilangPassword)
                    .submitLabel(.go)
                    .onSubmit {
                        dismissKeyboard()
                        if !emailInput.isEmpty && !passwordInput.isEmpty && !isBusy {
                            Task { await loginDahuilang() }
                        }
                    }

                Button("登录大灰狼书源") {
                    dismissKeyboard()
                    Task { await loginDahuilang() }
                }
                .disabled(emailInput.isEmpty || passwordInput.isEmpty || isBusy)
            }

            if !statusBanner.isEmpty {
                Text(statusBanner)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text("大灰狼聚合书源账号")
        } footer: {
            Text("输入时可点击键盘上方「完成」按钮或向下轻滑页面收起输入法。")
        }
    }

    private var serverSection: some View {
        Section {
            Picker("默认书源", selection: $configStore.account.preferredSource) {
                ForEach(GlassReadSourceCatalog.discoverSources, id: \.self) { src in
                    Text(src).tag(src)
                }
            }

            Picker("当前线路", selection: $configStore.account.currentHost) {
                ForEach(DahuilangHosts.defaults, id: \.self) { host in
                    let latency = hostLatencies[host].map { " (\($0))" } ?? ""
                    Text(host + latency).tag(host)
                }
            }
            TextField("自定义服务器地址（可留空）", text: $configStore.account.customHost)
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .focused($focusedField, equals: .customHost)
                .submitLabel(.done)
                .onSubmit { dismissKeyboard() }

            Button {
                dismissKeyboard()
                Task { await benchmarkAndSelectFastestHost() }
            } label: {
                HStack {
                    Label("一键全节点测速并优选最快线路", systemImage: "bolt.horizontal.circle.fill")
                    Spacer()
                    if isBenchmarking {
                        ProgressView()
                    }
                }
            }
            .disabled(isBenchmarking)

            Button("仅测速当前线路") {
                dismissKeyboard()
                Task { await pingCurrentHost() }
            }
            .disabled(isBenchmarking)
        } header: {
            Text("聚合线路管理")
        } footer: {
            Text("切换默认书源后，书城与搜索页会自动同步生效；阅读界面内也可随时点击右上角「换源」无缝切换。")
        }
    }

    private func dismissKeyboard() {
        focusedField = nil
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }

    private func verifyAndSaveFanqieSession(_ raw: String) async {
        isBusy = true
        defer { isBusy = false }
        let cleaned = FanqieSyncService.sanitizeSessionId(raw)
        let fullCookie = FanqieSyncService.normalizeCookieHeader(raw)
        let hasCsrf = !FanqieSyncService.extractCsrfToken(from: fullCookie).isEmpty
        let profile = await FanqieSyncService.shared.verifySession(
            sessionId: cleaned,
            host: configStore.account.effectiveHost
        )
        if profile.isValid {
            configStore.account.fanqieSessionId = cleaned
            configStore.account.fanqieFullCookie = fullCookie
            configStore.account.fanqieUserName = profile.name
            statusBanner = hasCsrf
                ? "番茄登录成功：欢迎 \(profile.name)（已启用完整同步）"
                : "番茄登录成功：欢迎 \(profile.name)（建议网页重登以补齐书架/进度回传权限）"
            ReadLog.info(.sync, "番茄账号验证成功：\(profile.name) csrf=\(hasCsrf)")
        } else if !cleaned.isEmpty {
            configStore.account.fanqieSessionId = cleaned
            configStore.account.fanqieFullCookie = fullCookie
            configStore.account.fanqieUserName = "已保存（待同步验证）"
            statusBanner = "已保存登录态，但官网校验暂未返回昵称，请尝试在书架同步"
            ReadLog.warn(.sync, "番茄 sessionid 已保存，但官网校验未返回昵称 csrf=\(hasCsrf)")
        } else {
            statusBanner = "未获取到有效 sessionid"
        }
    }

    private func loginDahuilang() async {
        isBusy = true
        defer { isBusy = false }
        do {
            let (token, _) = try await DahuilangClient.shared.login(
                email: emailInput.trimmingCharacters(in: .whitespacesAndNewlines),
                password: passwordInput,
                host: configStore.account.effectiveHost
            )
            configStore.account.qtEmail = emailInput.trimmingCharacters(in: .whitespacesAndNewlines)
            configStore.account.qtToken = token
            passwordInput = ""
            statusBanner = "大灰狼书源登录成功"
            ReadLog.info(.sync, "大灰狼书源登录成功：\(configStore.account.qtEmail)")
            await refreshDahuilangProfile()
        } catch {
            statusBanner = error.localizedDescription
            ReadLog.error(.sync, "大灰狼书源登录失败", detail: error.localizedDescription)
        }
    }

    private func refreshDahuilangProfile() async {
        let acc = configStore.account
        guard acc.isDahuilangLoggedIn else { return }
        do {
            let info = try await DahuilangClient.shared.fetchUserInfo(
                host: acc.effectiveHost,
                token: acc.qtToken,
                deviceId: acc.deviceId
            )
            configStore.account.qtNickname = info.nickname
            configStore.account.qtVipSummary = info.vipSummary
            statusBanner = "账号正常 · 今日已读 \(info.dayReadCount) · 累计 \(info.allReadCount)"
        } catch {
            statusBanner = error.localizedDescription
            ReadLog.warn(.sync, "刷新大灰狼用户信息失败", detail: error.localizedDescription)
        }
    }

    private func pingCurrentHost() async {
        let host = configStore.account.effectiveHost
        let result = await DahuilangClient.shared.healthCheck(host: host)
        hostLatencies[host] = result.healthy ? "\(result.latencyMs)ms" : "超时"
        statusBanner = result.healthy ? "线路 \(host) 正常（\(result.latencyMs)ms）" : "线路 \(host) 异常，建议切换备用线路"
        ReadLog.info(.network, "测速当前线路：\(statusBanner)")
    }

    private func benchmarkAndSelectFastestHost() async {
        isBenchmarking = true
        defer { isBenchmarking = false }
        statusBanner = "正在并发测速 \(DahuilangHosts.defaults.count) 条书源线路..."
        let results = await DahuilangClient.shared.benchmarkHosts(DahuilangHosts.defaults)
        for item in results {
            hostLatencies[item.host] = item.healthy ? "\(item.latencyMs)ms" : "超时"
        }
        if let best = results.first(where: { $0.healthy }) {
            configStore.account.customHost = ""
            configStore.updateHost(best.host)
            let healthyCount = results.filter(\.healthy).count
            statusBanner = "测速完成（\(healthyCount)/\(results.count) 可用），已优选最快线路：\(best.host)（\(best.latencyMs)ms）"
            ReadLog.info(.network, statusBanner)
        } else {
            statusBanner = "全部默认线路均超时，请检查网络或填写自定义地址"
            ReadLog.error(.network, statusBanner)
        }
    }
}

public struct FanqieWebLoginSheet: View {
    public let onExtractedSessionId: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var webViewRef: WKWebView?
    @State private var hintText = "请在下方页面登录番茄账号，登录完成后点击右上角「提取登录态」"

    public var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Text(hintText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color(.secondarySystemGroupedBackground))

                FanqieLoginWebView { web in
                    webViewRef = web
                }
            }
            .navigationTitle("番茄小说登录")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("提取登录态") {
                        extractSessionCookie()
                    }
                    .fontWeight(.semibold)
                }
            }
        }
    }

    private func extractSessionCookie() {
        guard let store = webViewRef?.configuration.websiteDataStore.httpCookieStore else {
            hintText = "网页容器未就绪，请稍后再试"
            return
        }
        store.getAllCookies { cookies in
            let fanqieCookies = cookies.filter { cookie in
                (cookie.domain.contains("fanqienovel.com") || cookie.domain.contains("snssdk.com"))
                    && !cookie.value.isEmpty
            }
            let hasSession = fanqieCookies.contains { $0.name == "sessionid" || $0.name == "sessionid_ss" }
            var deduplicated: [String: String] = [:]
            for cookie in fanqieCookies {
                if deduplicated[cookie.name] == nil || cookie.domain.contains("fanqienovel.com") {
                    deduplicated[cookie.name] = cookie.value
                }
            }
            let cookieHeader = deduplicated
                .sorted(by: { $0.key < $1.key })
                .map { "\($0.key)=\($0.value)" }
                .joined(separator: "; ")
            Task { @MainActor in
                if hasSession, !cookieHeader.isEmpty {
                    onExtractedSessionId(cookieHeader)
                    dismiss()
                } else {
                    hintText = "暂未检测到 sessionid，请确认已在页面内完成登录"
                }
            }
        }
    }
}

private struct FanqieLoginWebView: UIViewRepresentable {
    let onCreated: (WKWebView) -> Void

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        let web = WKWebView(frame: .zero, configuration: config)
        onCreated(web)
        if let url = URL(string: "https://fanqienovel.com/") {
            web.load(URLRequest(url: url))
        }
        return web
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}
}
