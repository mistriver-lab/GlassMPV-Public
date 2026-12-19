import SwiftUI
import WebKit

// MARK: - In-App WKWebView Login Sheet (Auto-Captures Auth Cookies into Keychain)

struct WebLoginSheet: View {
    let platform: LoginPlatform
    let onCaptured: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var captured = false
    @State private var statusTip = "完成登录后将自动安全保存凭证"
    @State private var manualCheckToken = 0

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    Image(systemName: captured ? "checkmark.seal.fill" : "lock.shield.fill")
                        .foregroundStyle(captured ? .green : Color.appleMusicPink)
                    Text(statusTip)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Spacer()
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
        config.websiteDataStore = .default()
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        webView.customUserAgent = (platform == .spotify || platform == .qishui)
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
            let callback = onCookieCaptured
            webView.configuration.websiteDataStore.httpCookieStore.getAllCookies { [weak self] cookies in
                guard let self, !self.didCapture else { return }
                let matched = cookies.contains { cookie in
                    required.contains(cookie.name) && !cookie.value.isEmpty
                }
                guard matched else { return }
                let header = cookies
                    .filter { !$0.value.isEmpty }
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
