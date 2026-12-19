import SwiftUI
import WebKit

// MARK: - In-App WKWebView Login Sheet (Auto-Captures Auth Cookies into Keychain)

struct WebLoginSheet: View {
    let platform: LoginPlatform
    let onCaptured: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var captured = false
    @State private var statusTip: String
    @State private var manualCheckToken = 0
    @State private var showManualCookieInput = false
    @State private var manualCookieText = ""

    init(platform: LoginPlatform, onCaptured: @escaping (String) -> Void) {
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
                        if platform == .spotify || platform == .qishui {
                            Button(showManualCookieInput ? "收起" : "手动导入") {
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
                                platform == .spotify ? "粘贴 sp_dc Cookie 值（Google 账号专用）" : "粘贴完整 Cookie 字符串",
                                text: $manualCookieText
                            )
                            .textFieldStyle(.roundedBorder)
                            .font(.caption)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            Button("保存") {
                                let raw = manualCookieText.trimmingCharacters(in: .whitespacesAndNewlines)
                                guard !raw.isEmpty else { return }
                                let formatted: String
                                if platform == .spotify && !raw.contains("sp_dc=") {
                                    formatted = "sp_dc=\(raw)"
                                } else {
                                    formatted = raw
                                }
                                captured = true
                                statusTip = "凭证已保存至 Keychain"
                                onCaptured(formatted)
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

                LoginWebViewContainer(platform: platform, manualCheckToken: manualCheckToken) { cookieHeader in
                    guard !captured else { return }
                    captured = true
                    statusTip = "登录成功，正在保存至 Keychain…"
                    onCaptured(cookieHeader)
                    Task { @MainActor in
                        try? await Task.sleep(nanoseconds: 500_000_000)
                        dismiss()
                    }
                }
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
}

private struct LoginWebViewContainer: UIViewRepresentable {
    let platform: LoginPlatform
    let manualCheckToken: Int
    let onCookieCaptured: (String) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(platform: platform, onCookieCaptured: onCookieCaptured)
    }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        // Always use a fresh non-persistent store so stale/expired cookies from previous sessions
        // never auto-dismiss the login sheet or leak cookies across platforms.
        config.websiteDataStore = .nonPersistent()
        let prefs = WKWebpagePreferences()
        prefs.preferredContentMode = platform.prefersDesktopMode ? .desktop : .mobile
        config.defaultWebpagePreferences = prefs
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        webView.customUserAgent = platform.prefersDesktopMode
            ? BilibiliAudioResolver.desktopUA
            : BilibiliAudioResolver.userAgent
        webView.load(URLRequest(url: platform.loginURL))
        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {
        if context.coordinator.lastCheckToken != manualCheckToken {
            context.coordinator.lastCheckToken = manualCheckToken
            context.coordinator.inspectCookies(in: uiView)
        }
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
        let platform: LoginPlatform
        let onCookieCaptured: (String) -> Void
        private var didCapture = false
        var lastCheckToken = 0

        init(platform: LoginPlatform, onCookieCaptured: @escaping (String) -> Void) {
            self.platform = platform
            self.onCookieCaptured = onCookieCaptured
        }

        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
            guard let url = navigationAction.request.url else { return .allow }
            let scheme = (url.scheme ?? "").lowercased()
            // Block deep-link app launches & App Store download redirects (bilibili://, qqmusic://, itms-apps://, etc.)
            if scheme != "http" && scheme != "https" && scheme != "about" {
                return .cancel
            }
            let host = (url.host ?? "").lowercased()
            if host.contains("apps.apple.com") || host.contains("itunes.apple.com") || url.path.lowercased().contains("/download") {
                return .cancel
            }
            return .allow
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            inspectCookies(in: webView)
        }

        func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse) async -> WKNavigationResponsePolicy {
            inspectCookies(in: webView)
            return .allow
        }

        func inspectCookies(in webView: WKWebView) {
            guard !didCapture else { return }
            let required = platform.requiredCookieNames
            let allowedDomains = platform.cookieDomains
            let callback = onCookieCaptured
            webView.configuration.websiteDataStore.httpCookieStore.getAllCookies { [weak self] cookies in
                guard let self, !self.didCapture else { return }
                let platformCookies = cookies.filter { cookie in
                    guard !cookie.value.isEmpty else { return false }
                    let domain = cookie.domain.lowercased()
                    return allowedDomains.contains { domain.contains($0) }
                }
                let matched = platformCookies.contains { cookie in
                    required.contains(cookie.name) && !cookie.value.isEmpty
                }
                guard matched else { return }
                let header = platformCookies
                    .map { "\($0.name)=\($0.value)" }
                    .joined(separator: "; ")
                self.didCapture = true
                Task { @MainActor in
                    callback(header)
                }
            }
        }
    }
}
