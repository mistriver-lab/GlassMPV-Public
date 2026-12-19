import SwiftUI
import WebKit

// MARK: - In-App WKWebView Login Sheet (Auto-Captures Auth Cookies & Spotify Web Token into Keychain)

struct WebLoginResult: Sendable {
    let cookieHeader: String
    let spotifyAccessToken: String?
    let spotifyClientToken: String?
    let spotifyExpiresAtMs: Int64?

    init(
        cookieHeader: String,
        spotifyAccessToken: String? = nil,
        spotifyClientToken: String? = nil,
        spotifyExpiresAtMs: Int64? = nil
    ) {
        self.cookieHeader = cookieHeader
        self.spotifyAccessToken = spotifyAccessToken
        self.spotifyClientToken = spotifyClientToken
        self.spotifyExpiresAtMs = spotifyExpiresAtMs
    }
}

struct WebLoginSheet: View {
    let platform: LoginPlatform
    let onCaptured: (WebLoginResult) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var captured = false
    @State private var statusTip: String
    @State private var manualCheckToken = 0
    @State private var showManualCookieInput = false
    @State private var manualCookieText = ""

    init(platform: LoginPlatform, onCaptured: @escaping (WebLoginResult) -> Void) {
        self.platform = platform
        self.onCaptured = onCaptured
        self._statusTip = State(initialValue: platform.loginHint)
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        Image(systemName: captured ? "checkmark.seal.fill" : "lock.shield.fill")
                            .foregroundStyle(captured ? .green : Color.appleMusicPink)
                        Text(statusTip)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        if platform == .spotify || platform == .qqMusic || platform == .qishui {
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
                            .buttonStyle(.borderedProminent)
                            .tint(Color.appleMusicPink)
                            .controlSize(.small)
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(.ultraThinMaterial)

                LoginWebViewContainer(
                    platform: platform,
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
            }
            .navigationTitle("登录 \(platform.title)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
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

    private var manualImportButtonTitle: String {
        switch platform {
        case .qqMusic: return "QQ号同步"
        default: return "手动导入"
        }
    }

    private var manualImportPlaceholder: String {
        switch platform {
        case .spotify: return "粘贴 sp_dc Cookie 值（备选方案）"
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
    let manualCheckToken: Int
    let onStatusUpdate: (String) -> Void
    let onResultCaptured: (WebLoginResult) -> Void

    static let mobileSafariUA =
        "Mozilla/5.0 (iPhone; CPU iPhone OS 18_3 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.3 Mobile/15E148 Safari/604.1"

    func makeCoordinator() -> Coordinator {
        Coordinator(platform: platform, onStatusUpdate: onStatusUpdate, onResultCaptured: onResultCaptured)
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
            ucc.add(context.coordinator, name: "spAuth")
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
        webView.customUserAgent = platform.prefersDesktopMode
            ? BilibiliAudioResolver.desktopUA
            : Self.mobileSafariUA
        context.coordinator.webView = webView
        webView.load(URLRequest(url: platform.loginURL))
        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {
        if context.coordinator.lastCheckToken != manualCheckToken {
            context.coordinator.lastCheckToken = manualCheckToken
            context.coordinator.inspectCookies(in: uiView, forceComplete: true)
        }
    }

    static func dismantleUIView(_ uiView: WKWebView, coordinator: Coordinator) {
        uiView.configuration.userContentController.removeScriptMessageHandler(forName: "spAuth")
        uiView.navigationDelegate = nil
        uiView.uiDelegate = nil
        coordinator.cancelPendingFallback()
    }

    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler {
        let platform: LoginPlatform
        let onStatusUpdate: (String) -> Void
        let onResultCaptured: (WebLoginResult) -> Void
        weak var webView: WKWebView?
        private var didCapture = false
        private var capturedSpotifyCookie: String?
        private var capturedSpotifyToken: String?
        private var capturedSpotifyClientToken: String?
        private var capturedSpotifyExpiryMs: Int64?
        private var didKickOpenSpotify = false
        private var spotifyFallbackTask: Task<Void, Never>?
        var lastCheckToken = 0

        init(
            platform: LoginPlatform,
            onStatusUpdate: @escaping (String) -> Void,
            onResultCaptured: @escaping (WebLoginResult) -> Void
        ) {
            self.platform = platform
            self.onStatusUpdate = onStatusUpdate
            self.onResultCaptured = onResultCaptured
        }

        func cancelPendingFallback() {
            spotifyFallbackTask?.cancel()
            spotifyFallbackTask = nil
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
            let scheme = (url.scheme ?? "").lowercased()
            // Allow native QQ quick-auth handoff only during QQ Music login; block all other app deep-links.
            if scheme != "http" && scheme != "https" && scheme != "about" {
                if platform == .qqMusic && (scheme == "wtloginmqq" || scheme == "mqqapi" || scheme == "mqq") {
                    await UIApplication.shared.open(url)
                }
                return .cancel
            }
            let host = (url.host ?? "").lowercased()
            if host.contains("apps.apple.com") || host.contains("itunes.apple.com") || url.path.lowercased().contains("/download") {
                return .cancel
            }
            return .allow
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            inspectCookies(in: webView, forceComplete: false)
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
            webView.configuration.websiteDataStore.httpCookieStore.getAllCookies { [weak self] cookies in
                let matchedPairs: [(String, String)] = cookies.compactMap { cookie in
                    guard !cookie.value.isEmpty else { return nil }
                    let domain = cookie.domain.lowercased()
                    guard allowedDomains.contains(where: { domain.contains($0) }) else { return nil }
                    return (cookie.name, cookie.value)
                }
                let hasRequired = matchedPairs.contains { required.contains($0.0) }
                guard hasRequired else { return }
                let header = matchedPairs.map { "\($0.0)=\($0.1)" }.joined(separator: "; ")

                Task { @MainActor [weak self, weak webView] in
                    guard let self, !self.didCapture else { return }
                    if self.platform == .spotify {
                        self.capturedSpotifyCookie = header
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
