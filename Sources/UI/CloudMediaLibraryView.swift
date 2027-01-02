import SwiftUI
import UIKit
import WebKit

private enum QuarkLoginTab: String, CaseIterable, Identifiable {
    case qrScan = "夸克 App 扫码"
    case mobileWeb = "网页/手机登录"
    var id: Self { self }
}

struct QuarkWebLoginSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    let onExtractedCookie: (String) -> Void

    @State private var selectedTab: QuarkLoginTab = .qrScan
    @State private var qrToken: String = ""
    @State private var qrURL: URL?
    @State private var qrImage: UIImage?
    @State private var qrStatusText: String = "正在申请夸克安全登录二维码..."
    @State private var isLoadingQR: Bool = false
    @State private var qrExpired: Bool = false
    @State private var photoSaver: QuarkPhotoSaver?

    @State private var reloadTrigger = 0
    @State private var preferDesktopMode = false
    @State private var isExtracting = false
    @State private var statusHint: String?

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("登录方式", selection: $selectedTab) {
                    ForEach(QuarkLoginTab.allCases) { tab in
                        Text(tab.rawValue).tag(tab)
                    }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)

                if let statusHint {
                    Text(statusHint)
                        .font(.caption)
                        .foregroundStyle(.yellow)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.black.opacity(0.65))
                }

                if selectedTab == .qrScan {
                    qrScanContent
                } else {
                    webLoginContent
                }
            }
            .navigationTitle("登录夸克网盘")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    if selectedTab == .qrScan {
                        Button {
                            Task { await loadFreshQR() }
                        } label: {
                            Image(systemName: "arrow.clockwise")
                        }
                    } else {
                        HStack(spacing: 12) {
                            Button(preferDesktopMode ? "手机版" : "桌面版") {
                                preferDesktopMode.toggle()
                            }
                            .font(.caption.weight(.semibold))
                            Button {
                                reloadTrigger += 1
                            } label: {
                                Image(systemName: "arrow.clockwise")
                            }
                        }
                    }
                }
            }
            .task(id: selectedTab) {
                guard selectedTab == .qrScan else { return }
                await loadFreshQR()
                await pollQRStatusLoop()
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active && selectedTab == .qrScan && !qrToken.isEmpty && !qrExpired {
                    Task { await checkQRStatusOnce() }
                }
            }
        }
    }

    private var qrScanContent: some View {
        ScrollView {
            VStack(spacing: 16) {
                VStack(spacing: 10) {
                    if let qrImage {
                        Image(uiImage: qrImage)
                            .interpolation(.none)
                            .resizable()
                            .scaledToFit()
                            .frame(width: 210, height: 210)
                            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 14, style: .continuous)
                                    .strokeBorder(Color.white.opacity(0.2), lineWidth: 1)
                            )
                            .opacity(qrExpired ? 0.35 : 1.0)
                    } else {
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(Color.white.opacity(0.08))
                            .frame(width: 210, height: 210)
                            .overlay {
                                ProgressView()
                            }
                    }

                    Text(qrStatusText)
                        .font(.caption)
                        .foregroundStyle(qrExpired ? .orange : .secondary)
                        .multilineTextAlignment(.center)
                }
                .padding(.top, 8)

                VStack(spacing: 10) {
                    Button {
                        saveQRAndOpenQuarkApp()
                    } label: {
                        Label("保存二维码并打开夸克 App", systemImage: "qrcode.viewfinder")
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.white)
                    .foregroundStyle(.black)
                    .disabled(qrImage == nil || isLoadingQR || isExtracting)

                    HStack(spacing: 10) {
                        Button {
                            saveQRToPhotos(openQuarkAfter: false)
                        } label: {
                            Label("仅存相册", systemImage: "square.and.arrow.down")
                                .font(.caption.weight(.semibold))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 9)
                        }
                        .buttonStyle(.bordered)
                        .disabled(qrImage == nil || isLoadingQR)

                        Button {
                            Task { await loadFreshQR() }
                        } label: {
                            Label("刷新二维码", systemImage: "arrow.clockwise")
                                .font(.caption.weight(.semibold))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 9)
                        }
                        .buttonStyle(.bordered)
                        .disabled(isLoadingQR)
                    }
                }

                VStack(alignment: .leading, spacing: 6) {
                    Label("单台手机推荐操作步骤：", systemImage: "iphone.and.arrow.forward")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white)
                    Text("1. 点击上方白色按钮将二维码存入相册并自动打开「夸克 App」。\n2. 在夸克 App 点击右上角/搜索栏「扫一扫」→ 右下角「相册」，选取刚才保存的二维码并点击「确认登录」。\n3. 切回 GlassMPV，程序会自动完成 Cookie（含 __puus）兑换并保存片源。")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineSpacing(3)
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
            .padding(16)
        }
    }

    private var webLoginContent: some View {
        VStack(spacing: 0) {
            QuarkLoginWebContainer(
                url: URL(string: "https://pan.quark.cn/")!,
                reloadTrigger: reloadTrigger,
                preferDesktopMode: preferDesktopMode,
                onPageFinished: {
                    autoCheckWebViewCookiesIfReady()
                }
            )

            VStack(spacing: 8) {
                Text("支持手机号验证码或跳转授权，看到「全部文件」列表后会自动提取 Cookie（或点击下方按钮手动提取）")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)

                Button {
                    extractCookies(silentIfMissing: false)
                } label: {
                    HStack(spacing: 6) {
                        if isExtracting {
                            ProgressView().controlSize(.small)
                        } else {
                            Image(systemName: "checkmark.shield.fill")
                        }
                        Text(isExtracting ? "正在验证并补全 Cookie..." : "已完成登录 · 提取夸克 Cookie")
                            .font(.subheadline.weight(.semibold))
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                }
                .buttonStyle(.borderedProminent)
                .tint(.white)
                .foregroundStyle(.black)
                .disabled(isExtracting)
            }
            .padding(14)
            .background(.ultraThinMaterial)
        }
    }

    @MainActor
    private func loadFreshQR() async {
        isLoadingQR = true
        qrExpired = false
        statusHint = nil
        qrStatusText = "正在申请夸克安全登录二维码..."
        do {
            let result = try await QuarkDriveClient.requestQRLoginToken()
            qrToken = result.token
            qrURL = result.qrURL
            qrImage = QuarkQRCodeRenderer.makeQRCodeImage(from: result.qrURL.absoluteString, size: 240)
            qrStatusText = "二维码已就绪，请用夸克 App 扫一扫确认登录（自动等待回执中...）"
        } catch {
            qrStatusText = "二维码申请失败：\(error.localizedDescription)"
        }
        isLoadingQR = false
    }

    @MainActor
    private func pollQRStatusLoop() async {
        while !Task.isCancelled && selectedTab == .qrScan {
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled, selectedTab == .qrScan else { break }
            if !qrToken.isEmpty && !qrExpired && !isExtracting {
                await checkQRStatusOnce()
            }
        }
    }

    @MainActor
    private func checkQRStatusOnce() async {
        guard !qrToken.isEmpty, !qrExpired, !isExtracting else { return }
        do {
            let state = try await QuarkDriveClient.pollQRLoginTicket(token: qrToken)
            switch state {
            case .pending:
                break
            case .expired:
                qrExpired = true
                qrStatusText = "二维码已过期，请点击「刷新二维码」重新生成。"
            case .authorized(let st):
                isExtracting = true
                qrStatusText = "扫码授权成功！正在兑换并校验夸克 Cookie..."
                let cookie = try await QuarkDriveClient.exchangeServiceTicketForCookie(serviceTicket: st)
                isExtracting = false
                onExtractedCookie(cookie)
                dismiss()
            }
        } catch {
            isExtracting = false
            statusHint = "扫码兑换遇到问题：\(error.localizedDescription)"
        }
    }

    private func saveQRAndOpenQuarkApp() {
        saveQRToPhotos(openQuarkAfter: true)
    }

    private func saveQRToPhotos(openQuarkAfter: Bool) {
        guard let qrImage else { return }
        statusHint = nil
        let saver = QuarkPhotoSaver()
        photoSaver = saver
        saver.save(qrImage) { error in
            Task { @MainActor in
                if let error {
                    statusHint = "保存相册失败（请确认已允许写入照片权限）：\(error.localizedDescription)"
                } else {
                    statusHint = openQuarkAfter
                        ? "二维码已保存至相册！正在打开夸克 App，请在「扫一扫 → 相册」中扫码确认后返回。"
                        : "二维码已保存到系统相册，可用夸克 App 扫一扫相册选图。"
                }
                if openQuarkAfter, let schemeURL = URL(string: "quark://") {
                    UIApplication.shared.open(schemeURL) { opened in
                        if !opened {
                            Task { @MainActor in
                                statusHint = "二维码已存相册，但未检测到夸克 App，请手动打开夸克或在上方切到「网页/手机登录」。"
                            }
                        }
                    }
                }
            }
        }
    }

    private func autoCheckWebViewCookiesIfReady() {
        guard selectedTab == .mobileWeb, !isExtracting else { return }
        extractCookies(silentIfMissing: true)
    }

    private func extractCookies(silentIfMissing: Bool) {
        if !silentIfMissing {
            isExtracting = true
            statusHint = nil
        }
        Task { @MainActor in
            let cookies = await WKWebsiteDataStore.default().httpCookieStore.allCookies()
            let quarkCookies = cookies.filter {
                let d = $0.domain.lowercased()
                return d.contains("quark.cn") || d.contains("uc.cn")
            }
            let cookieString = quarkCookies
                .map { "\($0.name)=\($0.value)" }
                .joined(separator: "; ")

            let hasSessionCookie = quarkCookies.contains { cookie in
                let name = cookie.name.lowercased()
                return (name == "__puus" || name == "__pus") && !cookie.value.isEmpty
            }
            guard !quarkCookies.isEmpty, !cookieString.isEmpty, hasSessionCookie else {
                if !silentIfMissing {
                    isExtracting = false
                    statusHint = quarkCookies.isEmpty
                        ? "尚未检测到夸克登录态 Cookie，请先完成账号登录后再试。"
                        : "未检测到核心凭证 __puus/__pus，请确认网页已进入「全部文件」列表页后再点击提取。"
                }
                return
            }

            isExtracting = true
            do {
                let bootstrapped = try await QuarkDriveClient.bootstrapSessionCookie(from: cookieString)
                isExtracting = false
                onExtractedCookie(bootstrapped.cookie)
                dismiss()
            } catch {
                isExtracting = false
                if !silentIfMissing {
                    statusHint = "Cookie 校验失败：\(error.localizedDescription)"
                }
            }
        }
    }
}

// MARK: - Add Media Source Sheet (Quark / Google Drive / Emby / WebDAV)

struct AddMediaSourceSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var store: MediaSourceStore
    var onSavedAccount: ((MediaSourceAccount) -> Void)?

    @State private var selectedKind: MediaSourceKind
    @State private var displayName: String = ""

    // Quark
    @State private var quarkCookie: String = ""
    @State private var showQuarkWebLogin: Bool = false

    // Google Drive
    @State private var googleLoginMode: GoogleDriveLoginMode
    @State private var googleClientID: String
    @State private var googleClientSecret: String = ""
    @State private var googleManualToken: String = ""
    @State private var googleManualRefreshToken: String = ""
    @State private var isGoogleAuthorizing: Bool = false
    @State private var showGoogleSetupGuide: Bool = false
    @State private var googleOAuthRunner = GoogleDriveOAuthSession()

    init(
        store: MediaSourceStore,
        initialKind: MediaSourceKind = .quark,
        onSavedAccount: ((MediaSourceAccount) -> Void)? = nil
    ) {
        self.store = store
        self.onSavedAccount = onSavedAccount
        _selectedKind = State(initialValue: initialKind)
        let savedCID = GoogleDriveClient.loadSavedClientID()
        _googleClientID = State(initialValue: savedCID)
        _googleLoginMode = State(initialValue: savedCID.isEmpty ? .quickPlayground : .oauthOneTap)
    }

    // Emby
    @State private var embyServerURL: String = ""
    @State private var embyUsername: String = ""
    @State private var embyPassword: String = ""
    @State private var embyUseTokenMode: Bool = false
    @State private var embyManualToken: String = ""
    @State private var embyManualUserId: String = ""

    // WebDAV / Alist
    @State private var webdavURL: String = ""
    @State private var webdavUsername: String = ""
    @State private var webdavPassword: String = ""

    @State private var isVerifying: Bool = false
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            Form {
                Section("片源类型") {
                    Picker("片源类型", selection: $selectedKind) {
                        ForEach(MediaSourceKind.allCases) { kind in
                            Text(kind.shortBadge).tag(kind)
                        }
                    }
                    .pickerStyle(.segmented)

                    TextField("显示名称（可选，如 客厅 Emby / 我的谷歌云盘）", text: $displayName)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }

                switch selectedKind {
                case .quark:
                    Section {
                        Button {
                            showQuarkWebLogin = true
                        } label: {
                            Label("内置网页一键扫码/登录夸克并提取 Cookie", systemImage: "safari.fill")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.white)
                        }

                        VStack(alignment: .leading, spacing: 6) {
                            Text("或手动粘贴夸克 Cookie")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            TextEditor(text: $quarkCookie)
                                .font(.system(.caption, design: .monospaced))
                                .frame(minHeight: 90)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                        }
                    } header: {
                        Text("夸克网盘鉴权")
                    } footer: {
                        Text("支持根目录及子文件夹浏览，自动拉取原画直链（可随时切换夸克 4K/1080P 云端转码流）。Cookie 加密存储在系统 Keychain。")
                    }

                case .googleDrive:
                    GoogleDriveSourceFormSection(
                        loginMode: $googleLoginMode,
                        clientID: $googleClientID,
                        clientSecret: $googleClientSecret,
                        manualToken: $googleManualToken,
                        manualRefreshToken: $googleManualRefreshToken,
                        showSetupGuide: $showGoogleSetupGuide,
                        isAuthorizing: isGoogleAuthorizing,
                        isVerifying: isVerifying,
                        onStartOAuth: startGoogleOAuthLogin,
                        onPasteAndVerifyToken: pasteAndVerifyGoogleToken
                    )

                case .emby:
                    Section {
                        LocalNetworkDiscoveryStripView { embyServerURL = $0 }
                        TextField("服务器地址 (如 http://192.168.1.10:8096)", text: $embyServerURL)
                            .keyboardType(.URL)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()

                        Toggle("使用 API Key / 令牌直接登录", isOn: $embyUseTokenMode).tint(.green)

                        if embyUseTokenMode {
                            SecureField("Emby AccessToken / API Key", text: $embyManualToken)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                            TextField("User Id（可选，留空自动拉取媒体库）", text: $embyManualUserId)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                        } else {
                            TextField("用户名", text: $embyUsername)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                            SecureField("密码（无密码可留空）", text: $embyPassword)
                        }
                    } header: {
                        Text("Emby 服务器连接")
                    } footer: {
                        Text("支持局域网 HTTP 与公网 HTTPS。MP4/MOV 优先原画直链，MKV/AVI 自动匹配无损 HLS 封装以驱动 ANE 补帧与 Metal 画质增强。")
                    }

                case .webdav:
                    Section {
                        LocalNetworkDiscoveryStripView { webdavURL = $0 }
                        TextField("WebDAV / Alist 地址 (如 http://192.168.1.10:5244/dav)", text: $webdavURL)
                            .keyboardType(.URL)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        TextField("用户名（可选）", text: $webdavUsername)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        SecureField("密码（可选）", text: $webdavPassword)
                    } header: {
                        Text("WebDAV / Alist 配置")
                    } footer: {
                        Text("若您本地或 NAS 上已运行 Alist，可将 Alist 的 /dav 地址直接挂载于此。")
                    }
                }

                if let errorMessage {
                    Section {
                        Text(errorMessage)
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle("添加云端片源")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        verifyAndSave()
                    } label: {
                        if isVerifying {
                            ProgressView().controlSize(.small)
                        } else {
                            Text("验证并保存").fontWeight(.semibold)
                        }
                    }
                    .disabled(isVerifying)
                }
            }
            .sheet(isPresented: $showQuarkWebLogin) {
                QuarkWebLoginSheet { extracted in
                    quarkCookie = extracted
                    errorMessage = nil
                    verifyAndSave()
                }
            }
        }
    }

    private func verifyAndSave() {
        errorMessage = nil
        isVerifying = true

        Task { @MainActor in
            do {
                switch selectedKind {
                case .quark:
                    let cookie = quarkCookie.trimmingCharacters(in: .whitespacesAndNewlines)
                    let verified = try await QuarkDriveClient.verifyAccount(cookie: cookie)
                    let finalName = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
                    let account = MediaSourceAccount(
                        kind: .quark,
                        name: finalName.isEmpty ? "夸克网盘" : finalName,
                        baseURL: QuarkDriveClient.baseAPIHost
                    )
                    store.addOrUpdate(account: account, secret: verified.refreshedCookie)
                    onSavedAccount?(account)
                    dismiss()

                case .googleDrive:
                    let creds = GoogleDriveFormHelper.mergeManualCredentials(
                        rawTokenInput: googleManualToken,
                        refreshToken: googleManualRefreshToken,
                        clientID: googleClientID,
                        clientSecret: googleClientSecret
                    )
                    guard !creds.accessToken.isEmpty || creds.canRefresh else {
                        throw MediaSourceClientError.invalidCredentials("请点击「快捷登录」粘贴令牌，或填写 Client ID 后一键授权登录")
                    }
                    if !creds.clientID.isEmpty { GoogleDriveClient.saveClientID(creds.clientID) }
                    try await saveGoogleDriveCredentials(creds)

                case .emby:
                    guard let normalizedURL = EmbyClient.normalizedBaseURL(embyServerURL) else {
                        throw MediaSourceClientError.invalidURL("请输入有效的 Emby 服务器地址，例如 http://192.168.1.10:8096")
                    }
                    let finalToken: String
                    let finalUserId: String
                    let detectedName: String
                    if embyUseTokenMode {
                        finalToken = embyManualToken.trimmingCharacters(in: .whitespacesAndNewlines)
                        finalUserId = embyManualUserId.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !finalToken.isEmpty else {
                            throw MediaSourceClientError.invalidCredentials("请输入 Emby AccessToken / API Key")
                        }
                        let tempAcc = MediaSourceAccount(
                            kind: .emby,
                            name: "Emby",
                            baseURL: normalizedURL.absoluteString,
                            userId: finalUserId
                        )
                        _ = try await EmbyClient.listLibraries(account: tempAcc, token: finalToken)
                        detectedName = normalizedURL.host ?? "Emby"
                    } else {
                        let auth = try await EmbyClient.authenticate(
                            serverURL: normalizedURL.absoluteString,
                            username: embyUsername,
                            password: embyPassword
                        )
                        finalToken = auth.accessToken
                        finalUserId = auth.userId
                        detectedName = auth.serverName
                    }
                    let finalName = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
                    let account = MediaSourceAccount(
                        kind: .emby,
                        name: finalName.isEmpty ? "Emby · \(detectedName)" : finalName,
                        baseURL: normalizedURL.absoluteString,
                        username: embyUsername.trimmingCharacters(in: .whitespacesAndNewlines),
                        userId: finalUserId
                    )
                    store.addOrUpdate(account: account, secret: finalToken)
                    dismiss()

                case .webdav:
                    var urlText = webdavURL.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !urlText.lowercased().hasPrefix("http://") && !urlText.lowercased().hasPrefix("https://") {
                        urlText = "http://" + urlText
                    }
                    if !urlText.hasSuffix("/") {
                        urlText += "/"
                    }
                    guard let parsedURL = URL(string: urlText) else {
                        throw MediaSourceClientError.invalidURL("WebDAV 地址格式无效")
                    }
                    let user = webdavUsername.trimmingCharacters(in: .whitespacesAndNewlines)
                    _ = try await WebDAVClient.listDirectory(url: parsedURL, username: user, password: webdavPassword)
                    let finalName = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
                    let account = MediaSourceAccount(
                        kind: .webdav,
                        name: finalName.isEmpty ? (parsedURL.host ?? "WebDAV") : finalName,
                        baseURL: parsedURL.absoluteString,
                        username: user
                    )
                    store.addOrUpdate(account: account, secret: webdavPassword)
                    dismiss()
                }
            } catch {
                errorMessage = error.localizedDescription
            }
            isVerifying = false
        }
    }

    private func pasteAndVerifyGoogleToken() {
        errorMessage = nil
        let pasted = (UIPasteboard.general.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !pasted.isEmpty else {
            errorMessage = "剪贴板为空，请先在 Google 授权页复制 Access token（或整段 JSON）后再点击此按钮"
            return
        }
        googleManualToken = pasted; verifyAndSave()
    }

    private func startGoogleOAuthLogin() {
        errorMessage = nil
        let cid = googleClientID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cid.isEmpty else {
            showGoogleSetupGuide = true
            errorMessage = "请先在上方填入 Google iOS Client ID（或切换到「快捷登录」免建项目直接获取令牌）"
            return
        }
        isGoogleAuthorizing = true
        let csec = googleClientSecret.trimmingCharacters(in: .whitespacesAndNewlines)
        Task { @MainActor in
            defer { isGoogleAuthorizing = false }
            do {
                let creds = try await googleOAuthRunner.authorize(clientID: cid, clientSecret: csec)
                GoogleDriveClient.saveClientID(cid)
                try await saveGoogleDriveCredentials(creds)
            } catch { errorMessage = error.localizedDescription }
        }
    }

    @MainActor
    private func saveGoogleDriveCredentials(_ creds: GoogleDriveCredentials) async throws {
        let verified = try await GoogleDriveClient.verifyAccount(secret: GoogleDriveClient.encodeCredentials(creds))
        let finalName = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        let existingID = GoogleDriveFormHelper.existingAccountID(forEmail: verified.email, in: store.accounts)
        let account = MediaSourceAccount(
            id: existingID ?? UUID(),
            kind: .googleDrive,
            name: finalName.isEmpty ? "谷歌云盘 · \(verified.displayName)" : finalName,
            baseURL: GoogleDriveClient.baseAPIHost,
            username: verified.email
        )
        store.addOrUpdate(account: account, secret: verified.updatedSecret)
        onSavedAccount?(account)
        dismiss()
    }
}

// MARK: - Cloud Source Browser Sheet

private struct CloudFolderCrumb: Identifiable, Hashable {
    let id: String
    let title: String
    let folderKey: String
}

struct CloudDirectoryBrowserView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var account: MediaSourceAccount
    @ObservedObject var store: MediaSourceStore
    @ObservedObject var watchHistoryStore: WatchHistoryStore
    @ObservedObject var preferencesStore: UserPreferencesStore
    let showsCloseButton: Bool
    let onPlay: (PlaybackMediaRequest, Double) -> Void
    let onDownloadLocal: (URL) -> Void

    @State private var crumbs: [CloudFolderCrumb]
    @State private var items: [CloudMediaItem] = []
    @State private var directoryCache: [String: [CloudMediaItem]] = [:]
    @State private var isGridMode: Bool = true
    @State private var sortMode: Int = 0 // 0=默认(文件夹优先), 1=名称, 2=大小
    @State private var filterMode: Int = 0 // 0=全部, 1=仅文件夹, 2=仅视频
    @State private var searchText: String = ""
    @State private var isLoading: Bool = false
    @State private var busyMessage: String?
    @State private var activeDownloadTask: Task<Void, Never>?
    @State private var errorMessage: String?
    @State private var showSwitchAddAccountSheet: Bool = false

    private static func defaultRootKey(for account: MediaSourceAccount) -> String {
        switch account.kind {
        case .quark: return "0"
        case .googleDrive: return GoogleDriveClient.rootFolderID
        case .emby: return ""
        case .webdav: return account.baseURL
        }
    }

    init(
        account: MediaSourceAccount, store: MediaSourceStore, watchHistoryStore: WatchHistoryStore,
        preferencesStore: UserPreferencesStore, initialFolderKey: String? = nil, initialFolderTitle: String? = nil,
        showsCloseButton: Bool = false, onPlay: @escaping (PlaybackMediaRequest, Double) -> Void, onDownloadLocal: @escaping (URL) -> Void
    ) {
        _account = State(initialValue: account)
        self.store = store; self.watchHistoryStore = watchHistoryStore; self.preferencesStore = preferencesStore
        self.showsCloseButton = showsCloseButton; self.onPlay = onPlay; self.onDownloadLocal = onDownloadLocal
        let startKey = initialFolderKey ?? Self.defaultRootKey(for: account)
        _crumbs = State(initialValue: [CloudFolderCrumb(id: startKey, title: initialFolderTitle ?? account.name, folderKey: startKey)])
    }

    private var sameKindAccounts: [MediaSourceAccount] { store.accounts.filter { $0.kind == account.kind } }

    private func switchToAccount(_ target: MediaSourceAccount) {
        let rootKey = Self.defaultRootKey(for: target)
        directoryCache = [:]; items = []; errorMessage = nil; searchText = ""; filterMode = 0
        account = target
        crumbs = [CloudFolderCrumb(id: rootKey, title: target.name, folderKey: rootKey)]
    }

    private var currentCrumb: CloudFolderCrumb {
        crumbs.last ?? CloudFolderCrumb(id: "root", title: account.name, folderKey: "")
    }

    private var directorySubtitleItems: [CloudMediaItem] {
        items.filter(\.isSubtitle)
    }

    private var filteredItems: [CloudMediaItem] {
        var base = items.filter { !$0.isSubtitle }
        if filterMode == 1 { base = base.filter(\.isDirectory) }
        else if filterMode == 2 { base = base.filter { !$0.isDirectory } }
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !query.isEmpty {
            base = base.filter { $0.name.localizedCaseInsensitiveContains(query) }
        }
        switch sortMode {
        case 1:
            return base.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        case 2:
            return base.sorted {
                if $0.isDirectory != $1.isDirectory { return $0.isDirectory }
                return ($0.sizeBytes ?? 0) > ($1.sizeBytes ?? 0)
            }
        default:
            return base
        }
    }

    var body: some View {
        let historyByItemID: [String: WatchHistoryEntry] = {
            var map: [String: WatchHistoryEntry] = [:]
            for e in watchHistoryStore.entries where e.accountID == account.id {
                if let cid = e.cloudItemID, map[cid] == nil { map[cid] = e }
            }
            return map
        }()
        Group {
            if isGridMode {
                ScrollView(showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 14) {
                        if let errorMessage {
                            HStack(spacing: 8) {
                                Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                                    .font(.caption.weight(.medium)).foregroundStyle(.orange)
                                Spacer(minLength: 4)
                                Button("重试") { Task { await loadCurrentDirectory(forceRefresh: true) } }
                                    .font(.caption.weight(.semibold)).foregroundStyle(.white)
                            }
                            .padding(12).frame(maxWidth: .infinity, alignment: .leading)
                            .glassEffect(.regular, in: .rect(cornerRadius: 14))
                        }

                        if account.kind == .quark, currentCrumb.folderKey == "0",
                           let lastFolder = preferencesStore.lastQuarkFolder(for: account.id),
                           !lastFolder.folderKey.isEmpty,
                           lastFolder.folderKey != "0" {
                            lastQuarkFolderButton(lastFolder)
                        }

                        if !directorySubtitleItems.isEmpty {
                            Label("已自动发现 \(directorySubtitleItems.count) 个外挂字幕", systemImage: "captions.bubble.fill")
                                .font(.caption.weight(.medium)).foregroundStyle(.white).padding(.horizontal, 4)
                        }

                        if filteredItems.isEmpty && !isLoading && errorMessage == nil {
                            emptyDirectoryPlaceholder.padding(.top, 40)
                        } else {
                            let columns = [GridItem(.adaptive(minimum: 156, maximum: 220), spacing: 14)]
                            GlassEffectContainer(spacing: 14) {
                                LazyVGrid(columns: columns, spacing: 14) {
                                    ForEach(filteredItems) { item in
                                        let h = item.isDirectory ? nil : historyByItemID[item.id]
                                        let seek = resumePosition(for: h)
                                        CloudMediaGridCard(
                                            item: item, historyEntry: h,
                                            isPinnedFolder: item.isDirectory && preferencesStore.isPinned(accountID: account.id, folderKey: item.id),
                                            onTap: { handleItemTap(item, seekTo: seek) },
                                            onPlayFromBeginning: { handleItemTap(item, seekTo: 0) },
                                            onPlayPreferringAlt: { handleItemTap(item, preferAlternate: true, seekTo: seek) },
                                            onCacheOffline: { cacheItemOffline(item) },
                                            onTogglePinFolder: item.isDirectory ? { preferencesStore.togglePin(account: account, folderKey: item.id, folderTitle: item.name) } : nil
                                        )
                                    }
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                }
                .scrollBounceBehavior(.always)
                .refreshable { await refreshCurrentDirectory() }
            } else {
                List {
                    if let errorMessage {
                        Section {
                            HStack {
                                Label(errorMessage, systemImage: "exclamationmark.triangle.fill").font(.caption).foregroundStyle(.orange)
                                Spacer()
                                Button("重试") { Task { await loadCurrentDirectory(forceRefresh: true) } }.font(.caption.weight(.semibold))
                            }
                        }
                    }
                    if account.kind == .quark, currentCrumb.folderKey == "0",
                       let lastFolder = preferencesStore.lastQuarkFolder(for: account.id) {
                        Section { lastQuarkFolderButton(lastFolder) }
                    }
                    if !directorySubtitleItems.isEmpty {
                        Section { Label("当前目录已自动发现 \(directorySubtitleItems.count) 个外挂字幕", systemImage: "captions.bubble.fill").font(.caption).foregroundStyle(.white) }
                    }
                    if filteredItems.isEmpty && !isLoading && errorMessage == nil {
                        emptyDirectoryPlaceholder
                    } else {
                        ForEach(filteredItems) { item in
                            let h = item.isDirectory ? nil : historyByItemID[item.id]
                            let seek = resumePosition(for: h)
                            CloudMediaRowView(
                                item: item, historyEntry: h,
                                isPinnedFolder: item.isDirectory && preferencesStore.isPinned(accountID: account.id, folderKey: item.id),
                                onTap: { handleItemTap(item, seekTo: seek) },
                                onPlayFromBeginning: { handleItemTap(item, seekTo: 0) },
                                onPlayPreferringAlt: { handleItemTap(item, preferAlternate: true, seekTo: seek) },
                                onCacheOffline: { cacheItemOffline(item) },
                                onTogglePinFolder: item.isDirectory ? { preferencesStore.togglePin(account: account, folderKey: item.id, folderTitle: item.name) } : nil
                            )
                        }
                    }
                }
                .listStyle(.insetGrouped)
                .refreshable { await refreshCurrentDirectory() }
            }
        }
        .overlay {
            if let busyMessage {
                VStack(spacing: 10) {
                    ProgressView()
                    Text(busyMessage).font(.caption.weight(.medium)).multilineTextAlignment(.center)
                    if activeDownloadTask != nil {
                        Button("取消", role: .cancel) {
                            activeDownloadTask?.cancel(); activeDownloadTask = nil; self.busyMessage = nil
                        }.font(.caption.weight(.semibold))
                    }
                }
                .padding(18).glassEffect(.regular, in: .rect(cornerRadius: 18))
            } else if isLoading && items.isEmpty {
                ProgressView("正在读取目录...")
            }
        }
        .searchable(text: $searchText, prompt: "搜索当前目录影片...")
        .glassMPVProgressiveTopEdgeFade()
        .navigationTitle(currentCrumb.title)
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(!showsCloseButton && crumbs.count > 1)
        .toolbar {
            if crumbs.count > 1 {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        navigateToCrumb(at: crumbs.count - 2)
                    } label: {
                        Label("上一级", systemImage: "chevron.left")
                    }
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                HStack(spacing: 12) {
                    if account.kind == .googleDrive || sameKindAccounts.count > 1 {
                        CloudAccountSwitcherMenu(
                            currentAccount: account,
                            sameKindAccounts: sameKindAccounts,
                            onSelectAccount: switchToAccount,
                            onAddAccount: { showSwitchAddAccountSheet = true }
                        )
                    }
                    Menu {
                        Picker("视图模式", selection: $isGridMode) {
                            Label("海报网格", systemImage: "square.grid.2x2").tag(true)
                            Label("紧凑列表", systemImage: "list.bullet").tag(false)
                        }
                        Picker("排序方式", selection: $sortMode) {
                            Text("默认排序").tag(0); Text("按名称").tag(1); Text("按大小").tag(2)
                        }
                        Picker("目录筛选", selection: $filterMode) {
                            Text("全部内容").tag(0); Text("仅看文件夹").tag(1); Text("仅看视频").tag(2)
                        }
                        Button { Task { await refreshCurrentDirectory() } } label: {
                            Label("刷新当前目录", systemImage: "arrow.clockwise")
                        }
                        if crumbs.count > 1 {
                            Button { navigateToCrumb(at: 0) } label: {
                                Label("回到根目录", systemImage: "house")
                            }
                        }
                    } label: {
                        Image(systemName: (sortMode == 0 && filterMode == 0) ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill")
                    }
                    let isCurPinned = preferencesStore.isPinned(accountID: account.id, folderKey: currentCrumb.folderKey)
                    Button {
                        preferencesStore.togglePin(account: account, folderKey: currentCrumb.folderKey, folderTitle: currentCrumb.title)
                    } label: {
                        Image(systemName: isCurPinned ? "star.fill" : "star").foregroundStyle(isCurPinned ? .yellow : .primary)
                    }
                    .accessibilityLabel(isCurPinned ? "取消首页收藏" : "钉选到首页收藏")
                    if showsCloseButton { Button("关闭") { dismiss() } }
                }
            }
        }
        .task(id: "\(account.id.uuidString)|\(currentCrumb.folderKey)") { await loadCurrentDirectory() }
        .sheet(isPresented: $showSwitchAddAccountSheet) {
            AddMediaSourceSheet(store: store, initialKind: account.kind) { saved in
                switchToAccount(saved)
            }
        }
    }

    private func navigateToCrumb(at index: Int) {
        guard index >= 0 && index < crumbs.count else { return }
        crumbs = Array(crumbs.prefix(index + 1))
    }

    private func resumePosition(for history: WatchHistoryEntry?) -> Double {
        guard let history, !history.isCompleted, history.positionSeconds >= 5.0 else { return 0 }
        return max(0, history.positionSeconds - 2.0)
    }

    private var emptyDirectoryPlaceholder: some View {
        ContentUnavailableView(
            searchText.isEmpty ? "当前目录暂无支持视频" : "无匹配结果",
            systemImage: account.kind.iconName,
            description: Text("支持 mp4 / mov / mkv / ts / avi 等主流封装")
        )
    }

    private func lastQuarkFolderButton(_ lastFolder: (folderKey: String, folderTitle: String)) -> some View {
        Button {
            PlayerHaptics.selection()
            searchText = ""
            filterMode = 0
            guard currentCrumb.folderKey != lastFolder.folderKey else { return }
            crumbs.append(CloudFolderCrumb(id: lastFolder.folderKey, title: lastFolder.folderTitle, folderKey: lastFolder.folderKey))
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "clock.arrow.circlepath").foregroundStyle(.white)
                VStack(alignment: .leading, spacing: 2) {
                    Text("继续浏览上次目录").font(.caption2).foregroundStyle(.secondary)
                    Text(lastFolder.folderTitle).font(.subheadline.weight(.semibold)).foregroundStyle(.primary).lineLimit(1)
                }
                Spacer()
                Image(systemName: "chevron.right").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .glassEffect(.regular.interactive(), in: .rect(cornerRadius: 16))
        }
        .buttonStyle(.plain)
    }

    private func refreshCurrentDirectory() async {
        await Task { @MainActor in
            await loadCurrentDirectory(forceRefresh: true)
        }.value
    }

    private func loadCurrentDirectory(forceRefresh: Bool = false) async {
        let key = currentCrumb.folderKey
        if account.kind == .quark && key != "0" {
            preferencesStore.recordQuarkFolder(accountID: account.id, folderKey: key, folderTitle: currentCrumb.title)
        }
        if !forceRefresh, let cached = directoryCache[key] {
            items = cached; errorMessage = nil; isLoading = false; return
        }
        if directoryCache[key] == nil { items = [] }
        isLoading = true; errorMessage = nil
        let secret = store.secret(for: account.id)
        do {
            let fetched: [CloudMediaItem]
            switch account.kind {
            case .quark:
                let storeRef = store; let accRef = account
                fetched = try await QuarkDriveClient.listDirectory(parentFid: key, cookie: secret) { refreshed in
                    Task { @MainActor in storeRef.addOrUpdate(account: accRef, secret: refreshed) }
                }
            case .googleDrive:
                let storeRef = store; let accRef = account
                fetched = try await GoogleDriveClient.listDirectory(parentId: key, secret: secret) { refreshed in
                    Task { @MainActor in storeRef.addOrUpdate(account: accRef, secret: refreshed) }
                }
            case .emby:
                fetched = key.isEmpty
                    ? try await EmbyClient.listLibraries(account: account, token: secret)
                    : try await EmbyClient.listItems(account: account, token: secret, parentId: key)
            case .webdav:
                let urlString = key.isEmpty ? account.baseURL : key
                guard let url = URL(string: urlString) else { throw MediaSourceClientError.invalidURL("WebDAV 路径无效") }
                fetched = try await WebDAVClient.listDirectory(url: url, username: account.username, password: secret)
            }
            directoryCache[key] = fetched; items = fetched
        } catch {
            if error is CancellationError || (error as? URLError)?.code == .cancelled { isLoading = false; return }
            errorMessage = error.localizedDescription
        }
        isLoading = false
    }

    private func buildSubtitleCandidates(
        for videoItem: CloudMediaItem,
        secret: String,
        isSingleVideoFolder: Bool
    ) -> [CloudSubtitleCandidate] {
        SubtitleManager.buildCloudSubtitleCandidates(
            for: videoItem,
            directorySubtitles: directorySubtitleItems,
            account: account,
            secret: secret,
            isSingleVideoFolder: isSingleVideoFolder
        )
    }

    private func handleItemTap(_ item: CloudMediaItem, preferAlternate: Bool = false, seekTo: Double = 0) {
        if item.isDirectory {
            let nextKey = item.id
            guard crumbs.last?.folderKey != nextKey else { return }
            crumbs.append(CloudFolderCrumb(id: nextKey, title: item.name, folderKey: nextKey))
            return
        }

        busyMessage = "正在解析播放直链..."
        errorMessage = nil
        let secret = store.secret(for: account.id)
        let videoPlaylist = items.filter { !$0.isDirectory && !$0.isSubtitle }
        let subCandidates = buildSubtitleCandidates(
            for: item,
            secret: secret,
            isSingleVideoFolder: videoPlaylist.count <= 1
        )
        let playlistIdx = videoPlaylist.firstIndex(where: { $0.id == item.id })
        let rawParentKey = currentCrumb.folderKey
        let folderKeyID = PinnedFolder.makeID(accountID: account.id, folderKey: rawParentKey)

        Task { @MainActor in
            do {
                let resolved = try await resolveStream(for: item, secret: secret, preferAlternate: preferAlternate)
                let request = PlaybackMediaRequest(
                    url: resolved.url,
                    headers: resolved.headers,
                    displayTitle: resolved.title,
                    sourceLabel: "\(account.kind.shortBadge) · \(resolved.qualityLabel)",
                    isHLS: resolved.isHLS,
                    alternatives: resolved.alternatives,
                    accountID: account.id,
                    cloudItem: item,
                    subtitleCandidates: subCandidates,
                    playlist: videoPlaylist,
                    playlistIndex: playlistIdx,
                    directorySubtitles: directorySubtitleItems,
                    folderKey: folderKeyID,
                    cloudParentFolderKey: rawParentKey
                )
                busyMessage = nil
                if showsCloseButton {
                    dismiss()
                }
                onPlay(request, seekTo)
            } catch {
                busyMessage = nil
                errorMessage = error.localizedDescription
            }
        }
    }

    private func cacheItemOffline(_ item: CloudMediaItem) {
        guard !item.isDirectory else { return }
        activeDownloadTask?.cancel()
        busyMessage = "正在准备离线缓存《\(item.name)》..."
        errorMessage = nil
        let secret = store.secret(for: account.id)
        activeDownloadTask = Task { @MainActor in
            defer { activeDownloadTask = nil }
            do {
                let resolved = try await resolveStream(for: item, secret: secret, preferAlternate: false)
                let targetStream = resolved.isHLS
                    ? resolved.alternatives.first(where: { !$0.isHLS }).map {
                        ResolvedPlaybackStream(url: $0.url, headers: $0.headers, title: resolved.title, qualityLabel: $0.label, isHLS: false, alternatives: resolved.alternatives)
                    } ?? resolved
                    : resolved
                let localURL = try await CloudOfflineDownloader.downloadToSandbox(stream: targetStream, suggestedFilename: item.name) { written, expected in
                    let text = CloudOfflineDownloader.formatProgressText(title: item.name, written: written, expected: expected)
                    Task { @MainActor in self.busyMessage = text }
                }
                busyMessage = nil
                if showsCloseButton { dismiss() }
                onDownloadLocal(localURL)
            } catch {
                busyMessage = nil
                if error is CancellationError || (error as? URLError)?.code == .cancelled { return }
                errorMessage = error.localizedDescription
            }
        }
    }

    private func resolveStream(
        for item: CloudMediaItem,
        secret: String,
        preferAlternate: Bool
    ) async throws -> ResolvedPlaybackStream {
        switch account.kind {
        case .quark:
            let storeRef = store
            let accRef = account
            return try await QuarkDriveClient.resolvePlaybackStream(
                item: item,
                cookie: secret,
                preferTranscode: preferAlternate,
                onCookieRefresh: { refreshed in
                    Task { @MainActor in
                        storeRef.addOrUpdate(account: accRef, secret: refreshed)
                    }
                }
            )
        case .googleDrive:
            let storeRef = store
            let accRef = account
            return try await GoogleDriveClient.resolvePlaybackStream(
                item: item,
                secret: secret,
                onCredentialsRefresh: { refreshed in
                    Task { @MainActor in
                        storeRef.addOrUpdate(account: accRef, secret: refreshed)
                    }
                }
            )
        case .emby:
            guard let baseURL = EmbyClient.normalizedBaseURL(account.baseURL) else {
                throw MediaSourceClientError.invalidURL("Emby 地址无效")
            }
            return try EmbyClient.buildPlaybackStream(
                item: item,
                baseURL: baseURL,
                token: secret,
                preferHLS: preferAlternate
            )
        case .webdav:
            return try WebDAVClient.buildPlaybackStream(
                item: item,
                username: account.username,
                password: secret
            )
        }
    }
}

struct CloudSourceBrowserSheet: View {
    let account: MediaSourceAccount
    @ObservedObject var store: MediaSourceStore
    @ObservedObject var watchHistoryStore: WatchHistoryStore
    @ObservedObject var preferencesStore: UserPreferencesStore
    let onPlay: (PlaybackMediaRequest, Double) -> Void
    let onDownloadLocal: (URL) -> Void

    var body: some View {
        NavigationStack {
            CloudDirectoryBrowserView(
                account: account,
                store: store,
                watchHistoryStore: watchHistoryStore,
                preferencesStore: preferencesStore,
                showsCloseButton: true,
                onPlay: onPlay,
                onDownloadLocal: onDownloadLocal
            )
        }
    }
}

private struct CloudMediaRowView: View {
    let item: CloudMediaItem
    let historyEntry: WatchHistoryEntry?
    var isPinnedFolder: Bool = false
    let onTap: () -> Void
    let onPlayFromBeginning: () -> Void
    let onPlayPreferringAlt: () -> Void
    let onCacheOffline: () -> Void
    var onTogglePinFolder: (() -> Void)? = nil

    var body: some View {
        HStack(spacing: 12) {
            thumbnailView

            VStack(alignment: .leading, spacing: 4) {
                Text(item.name)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(2)
                    .foregroundStyle(.primary)

                HStack(spacing: 6) {
                    if !item.subtitle.isEmpty { Text(item.subtitle) }
                    let dur = item.formattedDurationString
                    if !dur.isEmpty { Text("· \(dur)") }
                }
                .font(.caption2.monospacedDigit()).foregroundStyle(.secondary).lineLimit(1)

                if let historyEntry {
                    if historyEntry.isCompleted {
                        Label("已看完", systemImage: "checkmark.circle.fill").font(.caption2.weight(.semibold)).foregroundStyle(.green)
                    } else if historyEntry.positionSeconds >= 3.0 {
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 6) {
                                Text("续播 \(WatchHistoryEntry.formatClock(historyEntry.positionSeconds))").font(.caption2.monospacedDigit().weight(.semibold)).foregroundStyle(.white)
                                Text(historyEntry.remainingText).font(.caption2).foregroundStyle(.secondary)
                            }
                            if historyEntry.durationSeconds > 1.0 {
                                GeometryReader { geo in
                                    ZStack(alignment: .leading) {
                                        Capsule().fill(Color.white.opacity(0.14))
                                        Capsule().fill(Color.white).frame(width: max(4, geo.size.width * historyEntry.progress))
                                    }
                                }
                                .frame(height: 3)
                            }
                        }
                    }
                }
            }

            Spacer(minLength: 4)

            if item.isDirectory {
                HStack(spacing: 6) {
                    if isPinnedFolder {
                        Image(systemName: "star.fill")
                            .font(.caption2)
                            .foregroundStyle(.yellow)
                    }
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
            } else {
                Menu {
                    videoActionButtons
                } label: {
                    Image(systemName: "ellipsis.circle").font(.title3).foregroundStyle(.white).padding(4)
                }
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { onTap() }
        .contextMenu {
            if item.isDirectory, let onTogglePinFolder {
                Button(action: onTogglePinFolder) {
                    Label(isPinnedFolder ? "取消首页收藏" : "钉选到首页收藏", systemImage: isPinnedFolder ? "star.slash" : "star.fill")
                }
            } else if !item.isDirectory {
                videoActionButtons
            }
        }
    }

    @ViewBuilder
    private var videoActionButtons: some View {
        Button(action: onTap) {
            Label(
                (historyEntry != nil && historyEntry?.isCompleted == false && (historyEntry?.positionSeconds ?? 0) >= 5.0)
                    ? "断点续播 (\(WatchHistoryEntry.formatClock(historyEntry?.positionSeconds ?? 0)))"
                    : "智能默认流播放",
                systemImage: "play.fill"
            )
        }
        if historyEntry != nil {
            Button(action: onPlayFromBeginning) { Label("从头开始播放", systemImage: "backward.end.fill") }
        }
        Button(action: onPlayPreferringAlt) { Label("备选转码流 (4K/HLS) 播放", systemImage: "sparkles.tv") }
        Button(action: onCacheOffline) { Label("缓存到本地离线精播", systemImage: "arrow.down.circle") }
    }

    @ViewBuilder
    private var thumbnailView: some View {
        if let artURL = item.artworkURL {
            AsyncImage(url: artURL) { phase in
                if case .success(let image) = phase { image.resizable().scaledToFill() } else { placeholderIcon }
            }
            .frame(width: 44, height: 56)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        } else {
            placeholderIcon.frame(width: 44, height: item.isDirectory ? 44 : 52)
        }
    }

    private var placeholderIcon: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.white.opacity(0.12))
            Image(systemName: item.isDirectory ? "folder.fill" : "play.rectangle.fill").font(.title3).foregroundStyle(.white)
        }
    }
}
