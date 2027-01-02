import SwiftUI
import WebKit

// MARK: - In-App WKWebView Login Sheet (Auto-Captures Auth Cookies & Spotify Web Token into Keychain)

struct WebLoginResult: Sendable {
    let cookieHeader: String
    let spotifyAccessToken: String?
    let spotifyClientToken: String?
    let spotifyExpiresAtMs: Int64?
    let spotifyAuthCode: String?
    let spotifyAuthState: String?

    init(
        cookieHeader: String,
        spotifyAccessToken: String? = nil,
        spotifyClientToken: String? = nil,
        spotifyExpiresAtMs: Int64? = nil,
        spotifyAuthCode: String? = nil,
        spotifyAuthState: String? = nil
    ) {
        self.cookieHeader = cookieHeader
        self.spotifyAccessToken = spotifyAccessToken
        self.spotifyClientToken = spotifyClientToken
        self.spotifyExpiresAtMs = spotifyExpiresAtMs
        self.spotifyAuthCode = spotifyAuthCode
        self.spotifyAuthState = spotifyAuthState
    }
}

struct WebLoginSheet: View {
    enum LoginMode: String, CaseIterable, Identifiable {
        case qr = "扫码登录（推荐）"
        case web = "网页登录"
        var id: String { rawValue }
    }

    let platform: LoginPlatform
    let customStartURL: URL?
    let finishURLPrefixes: [String]
    let onCaptured: (WebLoginResult) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var captured = false
    @State private var statusTip: String
    @State private var manualCheckToken = 0
    @State private var showManualCookieInput = false
    @State private var manualCookieText = ""
    @State private var loginMode: LoginMode

    init(
        platform: LoginPlatform,
        customStartURL: URL? = nil,
        finishURLPrefixes: [String] = [],
        onCaptured: @escaping (WebLoginResult) -> Void
    ) {
        self.platform = platform
        self.customStartURL = customStartURL
        self.finishURLPrefixes = finishURLPrefixes
        self.onCaptured = onCaptured
        let defaultTip = (platform == .spotify && !finishURLPrefixes.isEmpty)
            ? "登录后点击同意，应用内自动截获 PKCE 授权令牌（免配置 Client ID）"
            : platform.loginHint
        self._statusTip = State(initialValue: defaultTip)
        self._loginMode = State(initialValue: PlatformQRLoginService.supportsNativeQR(platform) ? .qr : .web)
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 8) {
                    if PlatformQRLoginService.supportsNativeQR(platform) {
                        Picker("登录方式", selection: $loginMode) {
                            ForEach(LoginMode.allCases) { mode in
                                Text(mode.rawValue).tag(mode)
                            }
                        }
                        .pickerStyle(.segmented)
                    }

                    HStack(spacing: 8) {
                        Image(systemName: captured ? "checkmark.seal.fill" : "lock.shield.fill")
                            .foregroundStyle(captured ? .green : Color.appleMusicPink)
                        Text(statusTip)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        if platform == .spotify || platform == .youtube || platform == .qqMusic || platform == .qishui {
                            Button(showManualCookieInput ? "收起" : manualImportButtonTitle) {
                                withAnimation(.easeInOut(duration: 0.2)) {
                                    showManualCookieInput.toggle()
                                }
                            }
                            .font(.caption.bold())
                            .foregroundStyle(Color.appleMusicPink)
                        }
                    }
                    if showManualCookieInput {
                        HStack(spacing: 8) {
                            TextField(
                                manualImportPlaceholder,
                                text: $manualCookieText
                            )
                            .textFieldStyle(.roundedBorder)
                            .font(.caption)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            Button("保存") {
                                let raw = manualCookieText.trimmingCharacters(in: .whitespacesAndNewlines)
                                guard !raw.isEmpty else { return }
                                let formatted = formatManualCredential(raw)
                                captured = true
                                statusTip = "凭证已保存至 Keychain"
                                onCaptured(WebLoginResult(cookieHeader: formatted))
                                dismiss()
                            }
                            .buttonStyle(WhitePillButtonStyle())
                            .tint(Color.appleMusicPink)
                            .controlSize(.small)
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(.ultraThinMaterial)

                if loginMode == .qr && PlatformQRLoginService.supportsNativeQR(platform) {
                    NativeQRLoginPane(
                        platform: platform,
                        onStatusUpdate: { tip in
                            if !captured { statusTip = tip }
                        },
                        onFallbackToWeb: {
                            withAnimation(.easeInOut(duration: 0.2)) {
                                loginMode = .web
                            }
                        },
                        onConfirmed: { cookieHeader in
                            guard !captured else { return }
                            captured = true
                            statusTip = "扫码登录成功，正在保存至 Keychain…"
                            onCaptured(WebLoginResult(cookieHeader: cookieHeader))
                            Task { @MainActor in
                                try? await Task.sleep(nanoseconds: 450_000_000)
                                dismiss()
                            }
                        }
                    )
                } else {
                    LoginWebViewContainer(
                        platform: platform,
                        customStartURL: customStartURL,
                        finishURLPrefixes: finishURLPrefixes,
                        manualCheckToken: manualCheckToken,
                        onStatusUpdate: { tip in
                            if !captured {
                                statusTip = tip
                            }
                        },
                        onResultCaptured: { result in
                            guard !captured else { return }
                            captured = true
                            statusTip = "登录成功，正在保存至 Keychain…"
                            onCaptured(result)
                            Task { @MainActor in
                                try? await Task.sleep(nanoseconds: 450_000_000)
                                dismiss()
                            }
                        }
                    )
                    .ignoresSafeArea(edges: .bottom)
                }
            }
            .onChange(of: loginMode) { _, newMode in
                guard !captured else { return }
                if newMode == .web {
                    statusTip = platform.loginHint
                }
            }
            .navigationTitle("登录 \(platform.title)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
                if loginMode == .web || !PlatformQRLoginService.supportsNativeQR(platform) {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("检测凭证") {
                            statusTip = "正在读取登录凭证…"
                            manualCheckToken += 1
                        }
                        .foregroundStyle(Color.appleMusicPink)
                    }
                }
            }
        }
    }

    private var manualImportButtonTitle: String {
        switch platform {
        case .qqMusic: return "QQ号同步"
        default: return "手动导入"
        }
    }

    private var manualImportPlaceholder: String {
        switch platform {
        case .spotify: return "粘贴 sp_dc Cookie 值（备选方案）"
        case .youtube: return "粘贴 YouTube Music Cookie（含 SAPISID=... 与 LOGIN_INFO=...）"
        case .qqMusic: return "输入 QQ 号（免密同步公开歌单）或粘贴 Cookie"
        case .qishui: return "粘贴抖音/汽水 Cookie（含 sessionid=...）"
        default: return "粘贴 Cookie"
        }
    }

    private func formatManualCredential(_ raw: String) -> String {
        switch platform {
        case .spotify:
            return raw.contains("sp_dc=") ? raw : "sp_dc=\(raw)"
        case .qqMusic:
            let digits = raw.filter(\.isNumber)
            if raw.allSatisfy(\.isNumber), digits.count >= 5 {
                return "uin=\(digits)"
            }
            return raw
        case .qishui:
            return raw.contains("=") ? raw : "sessionid=\(raw)"
        default:
            return raw
        }
    }
}

private struct LoginWebViewContainer: UIViewRepresentable {
    let platform: LoginPlatform
    let customStartURL: URL?
    let finishURLPrefixes: [String]
    let manualCheckToken: Int
    let onStatusUpdate: (String) -> Void
    let onResultCaptured: (WebLoginResult) -> Void

    static let mobileSafariUA =
        "Mozilla/5.0 (iPhone; CPU iPhone OS 18_3 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.3 Mobile/15E148 Safari/604.1"

    func makeCoordinator() -> Coordinator {
        Coordinator(
            platform: platform,
            finishURLPrefixes: finishURLPrefixes,
            onStatusUpdate: onStatusUpdate,
            onResultCaptured: onResultCaptured
        )
    }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        // Always use a fresh non-persistent store so stale/expired cookies from previous sessions
        // never auto-dismiss the login sheet or leak cookies across platforms.
        config.websiteDataStore = .nonPersistent()
        let prefs = WKWebpagePreferences()
        prefs.preferredContentMode = platform.prefersDesktopMode ? .desktop : .mobile
        config.defaultWebpagePreferences = prefs

        if platform == .spotify {
            let ucc = WKUserContentController()
            ucc.add(WeakScriptMessageHandler(target: context.coordinator), name: "spAuth")
            ucc.addUserScript(WKUserScript(
                source: SpotifyWebTokenBridge.tokenHookScript,
                injectionTime: .atDocumentStart,
                forMainFrameOnly: false
            ))
            config.userContentController = ucc
        }

        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        webView.uiDelegate = context.coordinator
        webView.isOpaque = false
        webView.backgroundColor = .systemBackground
        webView.scrollView.backgroundColor = .systemBackground
        webView.scrollView.contentInsetAdjustmentBehavior = .automatic
        webView.customUserAgent = platform.prefersDesktopMode
            ? BilibiliAudioResolver.desktopUA
            : Self.mobileSafariUA
        context.coordinator.webView = webView
        context.coordinator.startPeriodicCookieCheck()
        webView.load(URLRequest(url: customStartURL ?? platform.loginURL))
        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {
        if context.coordinator.lastCheckToken != manualCheckToken {
            context.coordinator.lastCheckToken = manualCheckToken
            context.coordinator.inspectCookies(in: uiView, forceComplete: true)
        }
    }

    static func dismantleUIView(_ uiView: WKWebView, coordinator: Coordinator) {
        if coordinator.platform == .spotify {
            uiView.configuration.userContentController.removeScriptMessageHandler(forName: "spAuth")
        }
        uiView.navigationDelegate = nil
        uiView.uiDelegate = nil
        coordinator.cancelPendingFallback()
    }

    private final class WeakScriptMessageHandler: NSObject, WKScriptMessageHandler {
        weak var target: WKScriptMessageHandler?
        init(target: WKScriptMessageHandler) { self.target = target }
        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            target?.userContentController(userContentController, didReceive: message)
        }
    }

    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler {
        let platform: LoginPlatform
        let finishURLPrefixes: [String]
        let onStatusUpdate: (String) -> Void
        let onResultCaptured: (WebLoginResult) -> Void
        weak var webView: WKWebView?
        private var didCapture = false
        private var capturedSpotifyCookie: String?
        private var capturedSpotifyToken: String?
        private var capturedSpotifyClientToken: String?
        private var capturedSpotifyExpiryMs: Int64?
        private var didKickOpenSpotify = false
        private var didKickYouTubeHome = false
        private var spotifyFallbackTask: Task<Void, Never>?
        private var cookiePollTask: Task<Void, Never>?
        var lastCheckToken = 0

        init(
            platform: LoginPlatform,
            finishURLPrefixes: [String] = [],
            onStatusUpdate: @escaping (String) -> Void,
            onResultCaptured: @escaping (WebLoginResult) -> Void
        ) {
            self.platform = platform
            self.finishURLPrefixes = finishURLPrefixes
            self.onStatusUpdate = onStatusUpdate
            self.onResultCaptured = onResultCaptured
        }

        func startPeriodicCookieCheck() {
            cookiePollTask?.cancel()
            cookiePollTask = Task { @MainActor [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: 1_500_000_000)
                    guard !Task.isCancelled, let self, !self.didCapture, let wv = self.webView else { break }
                    self.inspectCookies(in: wv, forceComplete: false)
                }
            }
        }

        func cancelPendingFallback() {
            spotifyFallbackTask?.cancel()
            spotifyFallbackTask = nil
            cookiePollTask?.cancel()
            cookiePollTask = nil
        }

        // Handle target="_blank" / popup login windows inside the same WKWebView instead of silently dropping them.
        func webView(
            _ webView: WKWebView,
            createWebViewWith configuration: WKWebViewConfiguration,
            for navigationAction: WKNavigationAction,
            windowFeatures: WKWindowFeatures
        ) -> WKWebView? {
            if navigationAction.targetFrame == nil, let url = navigationAction.request.url {
                let scheme = (url.scheme ?? "").lowercased()
                if scheme == "http" || scheme == "https" {
                    webView.load(navigationAction.request)
                }
            }
            return nil
        }

        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
            guard let url = navigationAction.request.url else { return .allow }
            let rawURL = url.absoluteString
            // Coda-style in-app OAuth PKCE loopback interception (no local HTTP server needed).
            if !finishURLPrefixes.isEmpty,
               finishURLPrefixes.contains(where: { rawURL.hasPrefix($0) }) {
                if let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems {
                    if let code = items.first(where: { $0.name == "code" })?.value, !code.isEmpty {
                        let state = items.first(where: { $0.name == "state" })?.value
                        completeSpotifyPKCE(in: webView, code: code, state: state)
                        return .cancel
                    }
                    if let err = items.first(where: { $0.name == "error" })?.value, !err.isEmpty {
                        onStatusUpdate("Spotify 授权已取消（\(err)），请重新登录")
                        return .cancel
                    }
                }
                return .cancel
            }
            let scheme = (url.scheme ?? "").lowercased()
            // Allow native QQ quick-auth handoff only during QQ Music login; block all other app deep-links.
            if scheme != "http" && scheme != "https" && scheme != "about" {
                if platform == .qqMusic && (scheme == "wtloginmqq" || scheme == "mqqapi" || scheme == "mqq") {
                    await UIApplication.shared.open(url)
                }
                return .cancel
            }
            let host = (url.host ?? "").lowercased()
            let path = url.path.lowercased()
            if host.contains("apps.apple.com") || host.contains("itunes.apple.com") || path.contains("/download") {
                return .cancel
            }
            if platform == .qishui && (host.contains("douyin.com") || host.contains("qishui.com")) && (path == "/download" || path.contains("/app-download")) {
                return .cancel
            }
            return .allow
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            inspectCookies(in: webView, forceComplete: false)
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            let nsErr = error as NSError
            guard nsErr.code != NSURLErrorCancelled else { return }
            onStatusUpdate("页面加载受限（\(nsErr.localizedDescription)），可尝试切换扫码或手动导入")
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            let nsErr = error as NSError
            guard nsErr.code != NSURLErrorCancelled else { return }
            onStatusUpdate("页面加载受限（\(nsErr.localizedDescription)），可尝试刷新或切换扫码")
        }

        func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse) async -> WKNavigationResponsePolicy {
            inspectCookies(in: webView, forceComplete: false)
            return .allow
        }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            guard platform == .spotify, !didCapture,
                  let dict = message.body as? [String: Any],
                  let token = dict["accessToken"] as? String,
                  token.count > 40 else { return }
            capturedSpotifyToken = token
            if let ct = dict["clientToken"] as? String, !ct.isEmpty {
                capturedSpotifyClientToken = ct
            }
            if let exp = dict["expiresAtMs"] as? Int64 {
                capturedSpotifyExpiryMs = exp
            } else if let expNum = dict["expiresAtMs"] as? NSNumber {
                capturedSpotifyExpiryMs = expNum.int64Value
            }
            if let cookie = capturedSpotifyCookie {
                completeSpotify(cookie: cookie)
            } else if let webView {
                inspectCookies(in: webView, forceComplete: false)
            }
        }

        private func completeSpotifyPKCE(in webView: WKWebView, code: String, state: String?) {
            guard !didCapture else { return }
            didCapture = true
            cancelPendingFallback()
            let allowedDomains = platform.cookieDomains
            let callback = onResultCaptured
            webView.configuration.websiteDataStore.httpCookieStore.getAllCookies { cookies in
                var deduped: [String: String] = [:]
                var orderedNames: [String] = []
                for cookie in cookies where !cookie.value.isEmpty {
                    let domain = cookie.domain.lowercased()
                    guard allowedDomains.contains(where: { domain.contains($0) }) else { continue }
                    if deduped[cookie.name] == nil {
                        orderedNames.append(cookie.name)
                    }
                    deduped[cookie.name] = cookie.value
                }
                let header = orderedNames.compactMap { name -> String? in
                    guard let val = deduped[name] else { return nil }
                    return "\(name)=\(val)"
                }.joined(separator: "; ")
                let result = WebLoginResult(
                    cookieHeader: header,
                    spotifyAccessToken: nil,
                    spotifyClientToken: nil,
                    spotifyExpiresAtMs: nil,
                    spotifyAuthCode: code,
                    spotifyAuthState: state
                )
                Task { @MainActor in
                    callback(result)
                }
            }
        }

        private func completeSpotify(cookie: String) {
            guard !didCapture else { return }
            didCapture = true
            spotifyFallbackTask?.cancel()
            spotifyFallbackTask = nil
            let result = WebLoginResult(
                cookieHeader: cookie,
                spotifyAccessToken: capturedSpotifyToken,
                spotifyClientToken: capturedSpotifyClientToken,
                spotifyExpiresAtMs: capturedSpotifyExpiryMs
            )
            let callback = onResultCaptured
            Task { @MainActor in
                callback(result)
            }
        }

        func inspectCookies(in webView: WKWebView, forceComplete: Bool) {
            guard !didCapture else { return }
            let required = platform.requiredCookieNames
            let allowedDomains = platform.cookieDomains
            let targetPlatform = platform
            webView.configuration.websiteDataStore.httpCookieStore.getAllCookies { [weak self] cookies in
                var deduped: [String: String] = [:]
                var orderedNames: [String] = []
                var hasGoogleAuthCookie = false
                for cookie in cookies {
                    guard !cookie.value.isEmpty else { continue }
                    let domain = cookie.domain.lowercased()
                    if targetPlatform == .youtube && domain.contains("google.com") {
                        if cookie.name == "SAPISID" || cookie.name == "__Secure-1PSID" || cookie.name == "SID" {
                            hasGoogleAuthCookie = true
                        }
                    }
                    guard allowedDomains.contains(where: { domain.contains($0) }) else { continue }
                    if deduped[cookie.name] == nil {
                        orderedNames.append(cookie.name)
                    }
                    // Prefer root domain cookie (e.g. `.youtube.com` / `.qishui.com`) when duplicates exist across subdomains.
                    if deduped[cookie.name] == nil
                        || domain == ".youtube.com" || domain == "youtube.com"
                        || (targetPlatform == .qishui && domain.contains("qishui.com")) {
                        deduped[cookie.name] = cookie.value
                    }
                }
                let hasRequired = orderedNames.contains { required.contains($0) }

                if targetPlatform == .youtube {
                    let hasLoginInfo = deduped["LOGIN_INFO"] != nil
                    let hasPSID = deduped["__Secure-1PSID"] != nil || deduped["__Secure-3PSID"] != nil || deduped["SID"] != nil
                    let ready = hasRequired && (hasLoginInfo || (forceComplete && hasPSID))
                    if !ready {
                        let ytCount = orderedNames.count
                        Task { @MainActor [weak self, weak webView] in
                            guard let self, !self.didCapture else { return }
                            let currentHost = (webView?.url?.host ?? "").lowercased()
                            let currentPath = (webView?.url?.path ?? "").lowercased()
                            if forceComplete {
                                let diag = "YouTube login check: host=\(currentHost) googleAuth=\(hasGoogleAuthCookie ? 1 : 0) ytCookies=\(ytCount) sapisid=\(hasRequired ? 1 : 0) login=\(hasLoginInfo ? 1 : 0) psid=\(hasPSID ? 1 : 0)"
                                Task { await AppLogger.shared.log(.audio, diag) }
                            }
                            if hasGoogleAuthCookie {
                                let isAuthFlow = currentHost.contains("accounts.google.com")
                                    || currentHost.contains("accounts.youtube.com")
                                    || currentPath.contains("/signin")
                                // Google is signed in, but .youtube.com still lacks LOGIN_INFO / SAPISID.
                                // Kick YouTube's official passive ServiceLogin -> SetSID -> /signin?action_handle_signin=true
                                // handshake (even if already landed on unauthenticated m.youtube.com/).
                                if !isAuthFlow && (!self.didKickYouTubeHome || forceComplete) {
                                    self.didKickYouTubeHome = true
                                    self.onStatusUpdate(
                                        forceComplete
                                            ? "正在重新触发 YouTube Music 会话同步（SetSID）…"
                                            : "Google 已登录，正在同步 YouTube Music 会话（SetSID）…"
                                    )
                                    webView?.load(URLRequest(url: LoginPlatform.youtube.loginURL))
                                } else {
                                    self.onStatusUpdate("Google 已登录，正在等待 YouTube Music 下发会话凭证…")
                                }
                            } else if forceComplete {
                                self.onStatusUpdate("尚未检测到 Google/YouTube Music 登录态，请先完成账号登录")
                            }
                        }
                        return
                    }
                } else {
                    guard hasRequired else { return }
                }

                let header = orderedNames.compactMap { name -> String? in
                    guard let val = deduped[name] else { return nil }
                    return "\(name)=\(val)"
                }.joined(separator: "; ")

                Task { @MainActor [weak self, weak webView] in
                    guard let self, !self.didCapture else { return }
                    if self.platform == .spotify {
                        self.capturedSpotifyCookie = header
                        // In PKCE loopback mode, wait for the OAuth redirect (`127.0.0.1:5588/login?code=...`)
                        // unless the user explicitly taps "检测凭证" (`forceComplete`) to fall back to web cookie mode.
                        if !self.finishURLPrefixes.isEmpty && !forceComplete {
                            self.onStatusUpdate("账号已登录，请点击页面上的「同意 / Agree」完成授权…")
                            return
                        }
                        if self.capturedSpotifyToken != nil || forceComplete {
                            self.completeSpotify(cookie: header)
                            return
                        }
                        // Cookie captured! Now wait briefly on open.spotify.com so Spotify's own JS generates a real Bearer token.
                        self.onStatusUpdate("已获取 Spotify 会话，正在自动同步访问令牌…")
                        if !self.didKickOpenSpotify {
                            self.didKickOpenSpotify = true
                            let currentHost = (webView?.url?.host ?? "").lowercased()
                            if !currentHost.contains("open.spotify.com"),
                               let openURL = URL(string: "https://open.spotify.com/") {
                                webView?.load(URLRequest(url: openURL))
                            }
                            self.spotifyFallbackTask = Task { [weak self] in
                                try? await Task.sleep(nanoseconds: 5_500_000_000)
                                await MainActor.run {
                                    guard let self, !self.didCapture, let c = self.capturedSpotifyCookie else { return }
                                    self.completeSpotify(cookie: c)
                                }
                            }
                        }
                        return
                    }

                    self.didCapture = true
                    let result = WebLoginResult(cookieHeader: header, spotifyAccessToken: nil, spotifyExpiresAtMs: nil)
                    self.onResultCaptured(result)
                }
            }
        }
    }
}

// MARK: - Native QR Code Login Pane (QQ Music / NetEase / Qishui)

private struct NativeQRLoginPane: View {
    let platform: LoginPlatform
    let onStatusUpdate: (String) -> Void
    let onFallbackToWeb: () -> Void
    let onConfirmed: (String) -> Void

    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @State private var challenge: QRCodeChallenge?
    @State private var isLoading = true
    @State private var stateText = "正在生成登录二维码…"
    @State private var isExpiredOrFailed = false
    @State private var isScanned = false
    @State private var savedToPhotos = false
    @State private var pollTask: Task<Void, Never>?

    var body: some View {
        ScrollView {
            VStack(spacing: 20) {
                Spacer(minLength: 12)

                ZStack {
                    RoundedRectangle(cornerRadius: 24, style: .continuous)
                        .fill(Color.white)
                        .frame(width: 248, height: 248)
                        .shadow(color: .black.opacity(0.28), radius: 18, y: 8)

                    if isLoading {
                        ProgressView()
                            .tint(.black)
                            .scaleEffect(1.2)
                    } else if let data = challenge?.imageData, let uiImage = UIImage(data: data) {
                        Image(uiImage: uiImage)
                            .interpolation(.none)
                            .resizable()
                            .scaledToFit()
                            .frame(width: 212, height: 212)
                            .opacity(isExpiredOrFailed ? 0.25 : 1.0)
                    } else {
                        VStack(spacing: 10) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.title)
                                .foregroundStyle(.orange)
                            Text("暂未获取到二维码")
                                .font(.caption)
                                .foregroundStyle(.black.opacity(0.7))
                        }
                    }

                    if isExpiredOrFailed && !isLoading {
                        Button {
                            Task { await loadAndStartPolling() }
                        } label: {
                            Label("刷新二维码", systemImage: "arrow.clockwise")
                                .font(.subheadline.bold())
                                .foregroundStyle(.black)
                                .padding(.horizontal, 18)
                                .padding(.vertical, 10)
                                .background(Color.white, in: Capsule())
                        }
                    } else if isScanned {
                        VStack(spacing: 6) {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.system(size: 40))
                                .foregroundStyle(.white)
                            Text("已扫码")
                                .font(.caption.bold())
                                .foregroundStyle(.white)
                        }
                        .padding(16)
                        .background(.black.opacity(0.75), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    }
                }

                // Live status capsule (only spin while loading QR or confirming scan; stay calm once QR is ready)
                HStack(spacing: 8) {
                    if isLoading || isScanned {
                        ProgressView()
                            .controlSize(.mini)
                    } else if !isExpiredOrFailed {
                        Image(systemName: "qrcode.viewfinder")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                    Text(stateText)
                        .font(.subheadline.weight(.medium))
                        .multilineTextAlignment(.center)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 9)
                .background(Color(.secondarySystemGroupedBackground), in: Capsule())

                // Single-device workflow actions: Save QR -> Open target App
                VStack(spacing: 10) {
                    Button {
                        guard let data = challenge?.imageData, let uiImage = UIImage(data: data) else { return }
                        UIImageWriteToSavedPhotosAlbum(uiImage, nil, nil, nil)
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        savedToPhotos = true
                        GlassToastCenter.shared.show(
                            icon: "photo.badge.checkmark.fill",
                            title: "二维码已保存到相册",
                            subtitle: "打开 \(appDisplayName) 扫一扫 -> 相册识别"
                        )
                    } label: {
                        Label(
                            savedToPhotos ? "已保存到相册（点此再存一次）" : "保存二维码到相册",
                            systemImage: savedToPhotos ? "checkmark.circle.fill" : "square.and.arrow.down"
                        )
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Color.contrastOnAccent)
                        .frame(maxWidth: .infinity)
                        .frame(height: 46)
                        .background(Color.appleMusicPink, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                    .disabled(challenge == nil || isLoading || isExpiredOrFailed)

                    HStack(spacing: 10) {
                        if let schemeURL = targetAppSchemeURL {
                            Button {
                                openURL(schemeURL)
                            } label: {
                                Label("打开 \(appDisplayName)", systemImage: "arrow.up.forward.app")
                                    .font(.caption.weight(.semibold))
                                    .frame(maxWidth: .infinity)
                                    .frame(height: 40)
                                    .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            }
                            .buttonStyle(.plain)
                        }

                        Button {
                            Task { await loadAndStartPolling() }
                        } label: {
                            Label("刷新", systemImage: "arrow.clockwise")
                                .font(.caption.weight(.semibold))
                                .frame(width: 84, height: 40)
                                .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        }
                        .buttonStyle(.plain)
                    }

                    Button("扫码遇到风控？切换为网页登录") {
                        onFallbackToWeb()
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.top, 4)
                }
                .padding(.horizontal, 28)

                Spacer(minLength: 20)
            }
            .frame(maxWidth: .infinity)
        }
        .task(id: platform) {
            await loadAndStartPolling()
        }
        .onChange(of: scenePhase) { _, newPhase in
            guard newPhase == .active, let active = challenge, !isExpiredOrFailed, !isLoading else { return }
            Task { await pollOnce(for: active) }
        }
        .onDisappear {
            pollTask?.cancel()
            pollTask = nil
        }
    }

    private func pollOnce(for activeChallenge: QRCodeChallenge) async {
        let state = await PlatformQRLoginService.poll(challenge: activeChallenge)
        guard !Task.isCancelled else { return }
        await MainActor.run {
            switch state {
            case .waiting:
                break
            case .scannedNeedsConfirm(let msg):
                isScanned = true
                stateText = msg
                onStatusUpdate(msg)
            case .expired(let msg):
                isExpiredOrFailed = true
                stateText = msg
                onStatusUpdate(msg)
            case .failed(let msg):
                isExpiredOrFailed = true
                stateText = msg
                onStatusUpdate(msg)
            case .confirmed(let cookieHeader, let nickname):
                isScanned = true
                stateText = nickname.map { "欢迎 \($0)，正在保存凭证…" } ?? "登录成功，正在保存凭证…"
                onConfirmed(cookieHeader)
            }
        }
    }

    private var appDisplayName: String {
        switch platform {
        case .qqMusic: return "QQ"
        case .netease: return "网易云音乐"
        case .qishui: return "抖音 / 汽水音乐"
        default: return platform.title
        }
    }

    private var targetAppSchemeURL: URL? {
        switch platform {
        case .qqMusic: return URL(string: "mqq://")
        case .netease: return URL(string: "orpheus://")
        case .qishui: return URL(string: "snssdk1128://")
        default: return nil
        }
    }

    private func loadAndStartPolling() async {
        pollTask?.cancel()
        isLoading = true
        isExpiredOrFailed = false
        isScanned = false
        savedToPhotos = false
        stateText = "正在获取 \(platform.title) 登录二维码…"
        onStatusUpdate(stateText)

        guard let newChallenge = await PlatformQRLoginService.fetchChallenge(for: platform) else {
            isLoading = false
            isExpiredOrFailed = true
            stateText = "获取二维码失败，可点击刷新或切到「网页登录」"
            onStatusUpdate(stateText)
            return
        }

        challenge = newChallenge
        isLoading = false
        stateText = newChallenge.hint
        onStatusUpdate(newChallenge.hint)

        pollTask = Task {
            for _ in 0..<90 {
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                guard !Task.isCancelled else { return }
                let state = await PlatformQRLoginService.poll(challenge: newChallenge)
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    switch state {
                    case .waiting:
                        break
                    case .scannedNeedsConfirm(let msg):
                        isScanned = true
                        stateText = msg
                        onStatusUpdate(msg)
                    case .expired(let msg):
                        isExpiredOrFailed = true
                        stateText = msg
                        onStatusUpdate(msg)
                    case .failed(let msg):
                        isExpiredOrFailed = true
                        stateText = msg
                        onStatusUpdate(msg)
                    case .confirmed(let cookieHeader, let nickname):
                        isScanned = true
                        stateText = nickname.map { "欢迎 \($0)，正在保存凭证…" } ?? "登录成功，正在保存凭证…"
                        onConfirmed(cookieHeader)
                    }
                }
                switch state {
                case .expired, .failed, .confirmed:
                    return
                default:
                    continue
                }
            }
            await MainActor.run {
                if !isExpiredOrFailed {
                    isExpiredOrFailed = true
                    stateText = "二维码等待超时，请点击刷新"
                    onStatusUpdate(stateText)
                }
            }
        }
    }
}
