import Foundation
import UIKit
import WebKit

// MARK: - iOS Native Silent WKWebView YouTube Audio Extractor
//
// Why this works when pure URLSession InnerTube fails behind shared/proxy IPs:
//  * YouTube enforces BotGuard / PoToken / SABR checks on anonymous InnerTube API calls,
//    returning `LOGIN_REQUIRED: Sign in to confirm you're not a bot`.
//  * Loading `https://m.youtube.com/watch?v=<id>` inside a real iOS WKWebView runs YouTube's
//    official mobile web JS (BotGuard + signature deciphering) and generates iOS Safari-compatible
//    HLS (`.m3u8`) or `audio/mp4` / progressive MP4 streams (`googlevideo.com/videoplayback`).
//  * We hook `window.fetch`, `XMLHttpRequest`, `ytInitialPlayerResponse`, and `<video>.currentSrc`
//    via a lightweight WKUserScript and immediately hand the real stream URL + matching headers
//    to AVPlayer for native lock-screen / background playback.

@MainActor
final class YouTubeWebExtractor: NSObject {
    static let shared = YouTubeWebExtractor()

    private static let mobileSafariUA =
        "Mozilla/5.0 (iPhone; CPU iPhone OS 18_3 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.3 Mobile/15E148 Safari/604.1"

    enum Priority: Int, Sendable {
        case prewarm = 0
        case playback = 1
    }

    private var activeWebView: WKWebView?
    private var activeWebViewDisableMSE: Bool?
    private var activeWebViewSkipInitialFmt: Bool?
    private var activeHandler: MessageBridge?
    private var activeContinuation: CheckedContinuation<ResolvedAudio?, Never>?
    private var activePriority: Priority = .prewarm
    private var activeVideoID: String = ""
    private var loadGeneration: Int = 0
    private var timeoutTask: Task<Void, Never>?
    private var embedFallbackTask: Task<Void, Never>?
    private var pureAudioFallbackTask: Task<Void, Never>?
    private var startedAt: Date = .distantPast
    private var totalTimeoutSeconds: TimeInterval = 15.0
    private var isPureAudioStage = false
    private var skipInitialFmtForCurrent = false
    private var didSwitchToEmbed = false
    private var sawSABR = false
    private var sawCipher = false
    private var watchPlayability: String?
    private var embedPlayability: String?
    private var lastStreamingSummary: String?
    private var lastNavError: String?
    private var lastLoadedURL: String?
    private var injectedCookieCount = 0
    private var isFinalizingCapture = false
    private var cookiesInjectedAt: Date = .distantPast
    /// Cooldown when YouTube enforces SABR or rejects probed pure-audio URLs for the current session.
    private var pureAudioCooldownUntil: Date = .distantPast
    private var consecutivePureAudioFailures = 0

    /// Exponential backoff for WebKit Stage-1 pure-audio probe failures (SABR / 1.8s timeout):
    /// 10m -> 30m -> 60m -> 120m so repeated SABR sessions go straight to Stage-2 progressive extraction.
    nonisolated static func pureAudioStageCooldownSeconds(consecutiveFailures: Int) -> TimeInterval {
        switch max(1, consecutiveFailures) {
        case 1: return 600
        case 2: return 1800
        case 3: return 3600
        default: return 7200
        }
    }

    func notePureAudioFailure(cooldownSeconds: TimeInterval? = nil) {
        consecutivePureAudioFailures += 1
        let duration = cooldownSeconds ?? Self.pureAudioStageCooldownSeconds(consecutiveFailures: consecutivePureAudioFailures)
        pureAudioCooldownUntil = Date().addingTimeInterval(duration)
    }

    func resetPureAudioCooldown() {
        consecutivePureAudioFailures = 0
        pureAudioCooldownUntil = .distantPast
    }

    /// Strips per-chunk query parameters (`range`, `rn`, `rbuf`) from intercepted `googlevideo.com` URLs
    /// so `AVPlayer` and HTTP Range probes stream the full audio track instead of a single chunk.
    /// Rejects SABR/UMP control URLs, WebM/Opus streams unsupported by native `AVPlayer`, and ad streams.
    nonisolated static func sanitizeGoogleVideoURL(_ urlString: String) -> URL? {
        guard urlString.hasPrefix("https://"),
              let components = URLComponents(string: urlString) else {
            return nil
        }
        let lower = urlString.lowercased()
        if lower.contains("sabr=1") || lower.contains("ump=1") {
            return nil
        }
        if lower.contains("mime=audio/webm") || lower.contains("mime=audio%2fwebm")
            || lower.contains("mime=video/webm") || lower.contains("mime=video%2fwebm")
            || lower.contains("adformat=") || lower.contains("source=yt_ad") {
            return nil
        }
        guard let parsedURL = components.url,
              var comps = URLComponents(url: parsedURL, resolvingAgainstBaseURL: false) else {
            return components.url
        }
        if let items = comps.queryItems, !items.isEmpty {
            let blockedWebMItags: Set<String> = ["249", "250", "251", "242", "243", "244", "247", "248", "271", "313"]
            if let itag = items.first(where: { $0.name.lowercased() == "itag" })?.value,
               blockedWebMItags.contains(itag) {
                return nil
            }
            let blockedKeys: Set<String> = ["range", "rn", "rbuf"]
            let filtered = items.filter { !blockedKeys.contains($0.name.lowercased()) }
            comps.queryItems = filtered.isEmpty ? nil : filtered
        }
        return comps.url
    }

    /// Extracts concise diagnostic metadata (`itag`, `mime`, `c`, `host`) from a googlevideo/HLS URL for logs.
    nonisolated static func summarizeStreamURL(_ url: URL) -> String {
        guard let comps = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return url.host ?? "unknown"
        }
        let items = comps.queryItems ?? []
        func val(_ name: String) -> String? {
            items.first(where: { $0.name.lowercased() == name })?.value
        }
        var parts: [String] = []
        if let itag = val("itag") { parts.append("itag=\(itag)") }
        if let mime = val("mime") { parts.append("mime=\(mime)") }
        if let client = val("c") { parts.append("c=\(client)") }
        if let host = url.host {
            let shortHost = host.split(separator: ".").first.map(String.init) ?? host
            parts.append("host=\(shortHost)")
        }
        return parts.isEmpty ? (url.host ?? "stream") : parts.joined(separator: " ")
    }

    func extractAudio(
        videoID: String,
        timeoutSeconds: TimeInterval = 11.5,
        preferPureAudio: Bool = true,
        skipInitialFmt: Bool = false,
        priority: Priority = .playback
    ) async -> ResolvedAudio? {
        guard !videoID.isEmpty else { return nil }
        // Never allow a background prewarm to abort an active foreground playback extraction (prevents webkit=0.0s).
        if activeContinuation != nil && priority.rawValue < activePriority.rawValue {
            return nil
        }
        // Cancel any previous in-flight extraction of equal or lower priority cleanly
        finish(with: nil)

        let tryPureAudio = preferPureAudio && Date() >= pureAudioCooldownUntil
        return await withCheckedContinuation { continuation in
            self.activeContinuation = continuation
            self.activePriority = priority
            self.activeVideoID = videoID
            self.startedAt = Date()
            self.totalTimeoutSeconds = timeoutSeconds
            self.isPureAudioStage = tryPureAudio
            self.skipInitialFmtForCurrent = skipInitialFmt
            self.didSwitchToEmbed = false
            self.sawSABR = false
            self.sawCipher = false
            self.watchPlayability = nil
            self.embedPlayability = nil
            self.lastStreamingSummary = nil
            self.lastNavError = nil
            self.lastLoadedURL = "https://m.youtube.com/watch?v=\(videoID)"
            if Date().timeIntervalSince(self.cookiesInjectedAt) > 600 {
                self.injectedCookieCount = 0
            }

            self.startWebViewLoad(
                videoID: videoID,
                disableMSE: !tryPureAudio,
                skipInitialFmt: skipInitialFmt,
                injectCookies: true,
                timeoutSeconds: timeoutSeconds
            )

            timeoutTask = Task { [weak self] in
                do {
                    try await Task.sleep(nanoseconds: UInt64(timeoutSeconds * 1_000_000_000))
                } catch {
                    // Task cancelled (e.g. superseded by next track or finished cleanly) — do not log 0.0s false timeout.
                    return
                }
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    guard let self, self.activeContinuation != nil else { return }
                    let vid = self.activeVideoID
                    let elapsed = String(format: "%.1fs", Date().timeIntervalSince(self.startedAt))
                    let urlStr = self.activeWebView?.url?.absoluteString ?? self.lastLoadedURL ?? "none"
                    let watchP = self.watchPlayability ?? "none"
                    let embedP = self.embedPlayability ?? "none"
                    let sdInfo = self.lastStreamingSummary ?? "none"
                    let sabr = self.sawSABR ? "yes" : "no"
                    let cipher = self.sawCipher ? "yes" : "no"
                    let embed = self.didSwitchToEmbed ? "yes" : "no"
                    let navErr = self.lastNavError ?? "none"
                    let cookieCount = self.injectedCookieCount
                    let authSummary = YouTubeAuthHelper.cookieAuthSummary()
                    Task {
                        await AppLogger.shared.log(.audio, "YouTube WebKit timeout \(vid) (\(elapsed)): cookies=\(cookieCount)(\(authSummary)) url=\(urlStr) watchPlay=\(watchP) embedPlay=\(embedP) sd=\(sdInfo) sabr=\(sabr) cipher=\(cipher) embed=\(embed) navErr=\(navErr)")
                    }
                    self.finish(with: nil)
                }
            }
        }
    }

    private func startWebViewLoad(videoID: String, disableMSE: Bool, skipInitialFmt: Bool, injectCookies: Bool, timeoutSeconds: TimeInterval) {
        loadGeneration &+= 1
        let generation = loadGeneration
        isFinalizingCapture = false
        embedFallbackTask?.cancel()
        embedFallbackTask = nil
        pureAudioFallbackTask?.cancel()
        pureAudioFallbackTask = nil

        let webView: WKWebView
        if let existing = activeWebView,
           activeWebViewDisableMSE == disableMSE,
           activeWebViewSkipInitialFmt == skipInitialFmt {
            // Reuse warm WKWebView (keeps WebContent process, TLS sockets & JS JIT hot — saves ~2-4s per song).
            existing.stopLoading()
            webView = existing
        } else {
            teardownWebView()

            let config = WKWebViewConfiguration()
            config.websiteDataStore = .default()
            config.allowsInlineMediaPlayback = true
            config.mediaTypesRequiringUserActionForPlayback = []
            let prefs = WKWebpagePreferences()
            prefs.preferredContentMode = .mobile
            config.defaultWebpagePreferences = prefs

            let bridge = MessageBridge { [weak self] payload in
                self?.handleCapturedPayload(payload)
            }
            self.activeHandler = bridge

            let ucc = WKUserContentController()
            ucc.add(bridge, name: "ytAudio")
            ucc.addUserScript(WKUserScript(
                source: Self.makeHookScript(disableMSE: disableMSE, skipInitialFmt: skipInitialFmt),
                injectionTime: .atDocumentStart,
                forMainFrameOnly: false
            ))
            config.userContentController = ucc

            let created = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 300), configuration: config)
            // 未挂载到窗口层级的 WKWebView 在 iOS 上会被节流（定时器/自动播放不执行），导致提取超时；
            // 这里以近乎透明的视图挂到 key window，常驻复用并在提取完成后静默置空媒体元素。
            created.alpha = 0.01
            created.isUserInteractionEnabled = false
            created.frame = CGRect(x: 0, y: 0, width: 390, height: 300)
            created.customUserAgent = Self.mobileSafariUA
            created.navigationDelegate = self
            self.activeWebView = created
            self.activeWebViewDisableMSE = disableMSE
            self.activeWebViewSkipInitialFmt = skipInitialFmt
            webView = created
        }

        if webView.superview == nil {
            let windows = UIApplication.shared.connectedScenes
                .compactMap { $0 as? UIWindowScene }
                .filter { $0.activationState == .foregroundActive || $0.activationState == .foregroundInactive }
                .flatMap(\.windows)
            if let window = windows.first(where: { $0.isKeyWindow }) ?? windows.first(where: { !$0.isHidden }) {
                window.insertSubview(webView, at: 0)
            }
        }

        guard let watchURL = URL(string: "https://m.youtube.com/watch?v=\(videoID)&hl=en&app=m") else {
            finish(with: nil)
            return
        }
        var req = URLRequest(url: watchURL)
        req.timeoutInterval = max(4.0, timeoutSeconds)
        let initialRequest = req
        let needsCookieInject = injectCookies && Date().timeIntervalSince(cookiesInjectedAt) > 600
        if needsCookieInject {
            // WebLoginSheet uses `.nonPersistent()` so YouTube cookies only live in Keychain.
            // Inject them into this WKWebView's cookie store before loading so BotGuard sees the signed-in session.
            Self.injectStoredCookies(into: webView.configuration.websiteDataStore.httpCookieStore) { [weak self, weak webView] count in
                Task { @MainActor in
                    guard let self, self.loadGeneration == generation,
                          self.activeContinuation != nil, let webView, self.activeWebView === webView else { return }
                    self.injectedCookieCount = count
                    self.cookiesInjectedAt = Date()
                    webView.load(initialRequest)
                }
            }
        } else {
            webView.load(initialRequest)
        }

        if !disableMSE {
            // Stage 1 (pure-audio MSE probe): give YouTube's player up to 1.8s to request audio/mp4 (itag 140/141).
            // If SABR is seen earlier or 1.8s elapses without pure audio, seamlessly switch to Stage 2 (progressive fallback).
            pureAudioFallbackTask = Task { [weak self] in
                do {
                    try await Task.sleep(nanoseconds: 1_800_000_000)
                } catch {
                    return
                }
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    guard let self, self.loadGeneration == generation,
                          self.activeContinuation != nil, self.isPureAudioStage else { return }
                    self.notePureAudioFailure()
                    self.switchToProgressiveStage(reason: "pure-audio timeout (1.8s)")
                }
            }
        } else {
            // Stage 2 fallback: if mobile watch page hasn't yielded a stream (and didn't report OK playability),
            // switch to the lightweight embed player. If watchPlayability is already OK, let m.youtube.com finish loading.
            let remaining = max(3.5, totalTimeoutSeconds - Date().timeIntervalSince(startedAt))
            let fallbackDelay = min(max(3.8, remaining * 0.45), 5.2)
            embedFallbackTask = Task { [weak self] in
                do {
                    try await Task.sleep(nanoseconds: UInt64(fallbackDelay * 1_000_000_000))
                } catch {
                    return
                }
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    guard let self, self.loadGeneration == generation,
                          self.activeContinuation != nil, let webView = self.activeWebView else { return }
                    if let wp = self.watchPlayability, wp.hasPrefix("OK") {
                        return
                    }
                    if let embedURL = URL(string: "https://www.youtube.com/embed/\(videoID)?autoplay=1&playsinline=1&enablejsapi=1&hl=en") {
                        self.didSwitchToEmbed = true
                        self.lastLoadedURL = embedURL.absoluteString
                        var req = URLRequest(url: embedURL)
                        req.setValue("https://www.youtube.com/", forHTTPHeaderField: "Referer")
                        req.timeoutInterval = max(4.0, remaining - fallbackDelay)
                        webView.load(req)
                    }
                }
            }
        }
    }

    private func switchToProgressiveStage(reason: String) {
        guard activeContinuation != nil, isPureAudioStage else { return }
        isPureAudioStage = false
        let vid = activeVideoID
        let sdInfo = lastStreamingSummary ?? "none"
        let remaining = max(4.0, totalTimeoutSeconds - Date().timeIntervalSince(startedAt))
        Task {
            await AppLogger.shared.log(.audio, "YouTube WebKit \(reason) for \(vid) [sd=\(sdInfo)] -> switching to progressive fallback")
        }
        startWebViewLoad(
            videoID: vid,
            disableMSE: true,
            skipInitialFmt: skipInitialFmtForCurrent,
            injectCookies: false,
            timeoutSeconds: remaining
        )
    }

    private func handleCapturedPayload(_ payload: [String: Any]) {
        guard activeContinuation != nil else { return }
        if let diag = payload["diag"] as? String {
            switch diag {
            case "sabr":
                sawSABR = true
                if isPureAudioStage {
                    notePureAudioFailure()
                    switchToProgressiveStage(reason: "pure-audio saw SABR")
                }
            case "cipher":
                sawCipher = true
            case "sd":
                if let summary = payload["summary"] as? String, !summary.isEmpty {
                    lastStreamingSummary = summary
                }
            case "playability":
                let status = payload["status"] as? String ?? "?"
                let reason = payload["reason"] as? String ?? ""
                let combined = reason.isEmpty ? status : "\(status):\(reason)"
                let clipped = String(combined.prefix(120))
                if didSwitchToEmbed {
                    embedPlayability = clipped
                } else {
                    watchPlayability = clipped
                }
            default:
                break
            }
            return
        }
        guard !isFinalizingCapture else { return }
        guard let urlStr = payload["url"] as? String,
              let streamURL = Self.sanitizeGoogleVideoURL(urlStr) else { return }

        isFinalizingCapture = true
        let cleanedStr = streamURL.absoluteString.lowercased()
        let rawFmt = (payload["format"] as? String ?? "").lowercased()
        let format: AudioStreamFormat = (rawFmt == "hls" || cleanedStr.contains(".m3u8") || cleanedStr.contains("manifest.googlevideo.com"))
            ? .hls
            : .aacMP4
        let kind = payload["kind"] as? String ?? "web"
        let vid = activeVideoID
        let cookieStore = activeWebView?.configuration.websiteDataStore.httpCookieStore
        let streamMeta = Self.summarizeStreamURL(streamURL)
        let sdTag = lastStreamingSummary.map { " sd=\($0)" } ?? ""

        Task { @MainActor [weak self] in
            guard let self, self.activeContinuation != nil, self.activeVideoID == vid else { return }
            let cookies = await cookieStore?.allCookies() ?? []
            guard self.activeContinuation != nil, self.activeVideoID == vid else { return }
            var headers: [String: String] = [
                "User-Agent": Self.mobileSafariUA,
                "Referer": "https://m.youtube.com/",
                "Origin": "https://m.youtube.com",
            ]
            let cookieHeader = Self.buildCookieHeader(from: cookies, for: streamURL.host)
            if let cookieHeader, !cookieHeader.isEmpty {
                headers["Cookie"] = cookieHeader
            }
            let ckCount = cookieHeader?.split(separator: ";").count ?? 0
            let resolved = ResolvedAudio(
                url: streamURL,
                source: .youtube,
                format: format,
                providerDetail: "yt-webkit:\(kind)(\(format.rawValue)):\(vid)",
                headers: headers,
                candidateID: "yt:\(vid)"
            )
            await AppLogger.shared.log(.audio, "YouTube WebKit extracted \(vid) via \(kind) (\(format.rawValue)) [\(streamMeta) ck=\(ckCount)\(sdTag)]")
            self.finish(with: resolved)
        }
    }

    /// Builds a `Cookie` header from WKWebView cookies relevant to YouTube / GoogleVideo playback,
    /// filtering out expired cookies and unrelated domains so AVPlayer inherits the WebKit session.
    nonisolated static func buildCookieHeader(from cookies: [HTTPCookie], for host: String?, now: Date = Date()) -> String? {
        let targetHost = (host ?? "").lowercased()
        var pairs: [String] = []
        var seenNames = Set<String>()
        for cookie in cookies {
            if let exp = cookie.expiresDate, exp <= now { continue }
            let domain = cookie.domain.lowercased()
            let cleanDomain = domain.hasPrefix(".") ? String(domain.dropFirst()) : domain
            let isYouTubeDomain = cleanDomain == "youtube.com" || cleanDomain.hasSuffix(".youtube.com")
                || cleanDomain == "googlevideo.com" || cleanDomain.hasSuffix(".googlevideo.com")
            let matchesTarget = !targetHost.isEmpty && (targetHost == cleanDomain || targetHost.hasSuffix(".\(cleanDomain)"))
            guard isYouTubeDomain || matchesTarget else { continue }
            guard !cookie.name.isEmpty, seenNames.insert(cookie.name).inserted else { continue }
            pairs.append("\(cookie.name)=\(cookie.value)")
        }
        return pairs.isEmpty ? nil : pairs.joined(separator: "; ")
    }

    private func parkWarmWebView() {
        embedFallbackTask?.cancel()
        embedFallbackTask = nil
        pureAudioFallbackTask?.cancel()
        pureAudioFallbackTask = nil
        if let webView = activeWebView {
            webView.stopLoading()
            webView.evaluateJavaScript(
                "try{document.querySelectorAll('video,audio').forEach(function(v){v.pause();v.removeAttribute('src');v.load();});}catch(e){}",
                completionHandler: nil
            )
            webView.loadHTMLString("<html></html>", baseURL: nil)
        }
    }

    private func teardownWebView() {
        embedFallbackTask?.cancel()
        embedFallbackTask = nil
        pureAudioFallbackTask?.cancel()
        pureAudioFallbackTask = nil
        if let webView = activeWebView {
            webView.stopLoading()
            webView.navigationDelegate = nil
            webView.configuration.userContentController.removeScriptMessageHandler(forName: "ytAudio")
            webView.loadHTMLString("", baseURL: nil)
            webView.removeFromSuperview()
        }
        activeWebView = nil
        activeWebViewDisableMSE = nil
        activeWebViewSkipInitialFmt = nil
        activeHandler = nil
    }

    private func finish(with result: ResolvedAudio?) {
        isFinalizingCapture = false
        timeoutTask?.cancel()
        timeoutTask = nil
        if result != nil {
            parkWarmWebView()
        } else {
            teardownWebView()
        }
        if let cont = activeContinuation {
            activeContinuation = nil
            cont.resume(returning: result)
        }
    }

    /// Removes all `.youtube.com` cookies from the shared WKWebView store so stale or incomplete sessions never linger.
    static func clearStoredWebCookies() {
        shared.cookiesInjectedAt = .distantPast
        shared.teardownWebView()
        let store = WKWebsiteDataStore.default().httpCookieStore
        store.getAllCookies { cookies in
            for cookie in cookies where cookie.domain.lowercased().contains("youtube.com") {
                store.delete(cookie, completionHandler: nil)
            }
        }
    }

    private static func injectStoredCookies(into cookieStore: WKHTTPCookieStore, completion: @escaping @Sendable (Int) -> Void) {
        cookieStore.getAllCookies { existing in
            let deleteGroup = DispatchGroup()
            for cookie in existing where cookie.domain.lowercased().contains("youtube.com") {
                deleteGroup.enter()
                cookieStore.delete(cookie) {
                    deleteGroup.leave()
                }
            }
            deleteGroup.notify(queue: .main) {
                guard let raw = YouTubeAuthHelper.storedCookieHeader(), !raw.isEmpty else {
                    completion(0)
                    return
                }
                var deduped: [String: String] = [:]
                var orderedNames: [String] = []
                for part in raw.split(separator: ";") {
                    let trimmed = part.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard let eq = trimmed.firstIndex(of: "=") else { continue }
                    let name = String(trimmed[..<eq]).trimmingCharacters(in: .whitespaces)
                    let value = String(trimmed[trimmed.index(after: eq)...]).trimmingCharacters(in: .whitespaces)
                    guard !name.isEmpty, !value.isEmpty, !name.hasPrefix("__Host-") else { continue }
                    if deduped[name] == nil {
                        orderedNames.append(name)
                    }
                    deduped[name] = value
                }
                let expiry = Date().addingTimeInterval(86_400 * 30)
                var cookies: [HTTPCookie] = []
                for name in orderedNames {
                    guard let value = deduped[name] else { continue }
                    let props: [HTTPCookiePropertyKey: Any] = [
                        .name: name,
                        .value: value,
                        .domain: ".youtube.com",
                        .path: "/",
                        .secure: "TRUE",
                        .expires: expiry,
                    ]
                    if let cookie = HTTPCookie(properties: props) {
                        cookies.append(cookie)
                    }
                }
                guard !cookies.isEmpty else {
                    completion(0)
                    return
                }
                let setGroup = DispatchGroup()
                for cookie in cookies {
                    setGroup.enter()
                    cookieStore.setCookie(cookie) {
                        setGroup.leave()
                    }
                }
                let count = cookies.count
                setGroup.notify(queue: .main) {
                    completion(count)
                }
            }
        }
    }

    private static func makeHookScript(disableMSE: Bool, skipInitialFmt: Bool = false) -> String {
        let mseDisableBlock = disableMSE
            ? """
              // Disable ManagedMediaSource / MediaSource so m.youtube.com uses native iOS HLS (.m3u8) / progressive MP4
              // instead of SABR/UMP chunks that AVPlayer cannot play directly.
              try { Object.defineProperty(window, 'ManagedMediaSource', { value: undefined, configurable: true }); } catch (e) {}
              try { Object.defineProperty(window, 'MediaSource', { value: undefined, configurable: true }); } catch (e) {}
              """
            : """
              // Stage 1: Keep MediaSource enabled briefly so YouTube's player fetches pure audio/mp4 (itag 140/141).
              """
        let allowMuxedJS = disableMSE ? "true" : "false"
        let skipInitialFmtJS = skipInitialFmt ? "true" : "false"
        return """
    (function() {
      if (window.__gmYTHooked) return;
      window.__gmYTHooked = true;
      var allowMuxed = \(allowMuxedJS);
      var skipInitialFmt = \(skipInitialFmtJS);
      var pendingMuxedFallback = null;
    \(mseDisableBlock)
      var sent = false;
      function postDiag(msg) {
        try { window.webkit.messageHandlers.ytAudio.postMessage(msg); } catch (e) {}
      }
      var diagSent = {};
      function reportPlayability(resp) {
        if (!resp || !resp.playabilityStatus) return;
        var ps = resp.playabilityStatus;
        var key = 'p:' + (ps.status || '') + ':' + (ps.reason || '');
        if (diagSent[key]) return;
        diagSent[key] = true;
        postDiag({ diag: 'playability', status: String(ps.status || ''), reason: String(ps.reason || '') });
      }
      function ensureStreamingSummary() {
        if (diagSent.sd) return;
        try {
          if (window.ytInitialPlayerResponse && window.ytInitialPlayerResponse.streamingData) {
            pickFromStreamingData(window.ytInitialPlayerResponse.streamingData, 'initial');
          } else if (window.ytplayer && window.ytplayer.config && window.ytplayer.config.args && window.ytplayer.config.args.raw_player_response && window.ytplayer.config.args.raw_player_response.streamingData) {
            pickFromStreamingData(window.ytplayer.config.args.raw_player_response.streamingData, 'ytplayer');
          }
        } catch (e) {}
      }
      function emit(url, format, kind) {
        if (sent || !url || typeof url !== 'string') return;
        if (!url.startsWith('https://')) return;
        var lower = url.toLowerCase();
        if (lower.indexOf('googlevideo.com') === -1 && lower.indexOf('.m3u8') === -1) return;
        if (lower.indexOf('sabr=1') !== -1 || lower.indexOf('ump=1') !== -1) {
          ensureStreamingSummary();
          if (!diagSent.sabr) { diagSent.sabr = true; postDiag({ diag: 'sabr' }); }
          return;
        }
        sent = true;
        try {
          window.webkit.messageHandlers.ytAudio.postMessage({ url: url, format: format, kind: kind });
        } catch (e) {}
      }

      function pickFromStreamingData(sd, kind) {
        if (!sd || sent) return;
        var af = Array.isArray(sd.adaptiveFormats) ? sd.adaptiveFormats : [];
        var fmts = Array.isArray(sd.formats) ? sd.formats : [];
        var hasCipher = false;
        var directAudio = 0;
        for (var i = 0; i < af.length; i++) {
          var f = af[i];
          if (!f) continue;
          if (f.signatureCipher || f.cipher) hasCipher = true;
          if (f.url && f.mimeType && f.mimeType.toLowerCase().indexOf('audio/mp4') !== -1) directAudio++;
        }
        for (var j = 0; j < fmts.length; j++) {
          if (fmts[j] && (fmts[j].signatureCipher || fmts[j].cipher)) hasCipher = true;
        }
        if (hasCipher && !diagSent.cipher) {
          diagSent.cipher = true;
          postDiag({ diag: 'cipher' });
        }
        if (!diagSent.sd) {
          diagSent.sd = true;
          var summary = 'af=' + af.length + ',dirA=' + directAudio + ',fmt=' + fmts.length + ',cipher=' + (hasCipher ? 1 : 0) + ',hls=' + (sd.hlsManifestUrl ? 1 : 0) + ',sabr=' + (sd.serverAbrStreamingUrl ? 1 : 0);
          postDiag({ diag: 'sd', summary: summary });
        }
        // 1. Prefer direct audio/mp4 (itag 141/140)
        if (af.length > 0) {
          var mp4Audios = af.filter(function(f) {
            return f && f.url && f.mimeType && f.mimeType.toLowerCase().indexOf('audio/mp4') !== -1;
          });
          mp4Audios.sort(function(a, b) {
            if (a.itag === 141 && b.itag !== 141) return -1;
            if (b.itag === 141 && a.itag !== 141) return 1;
            if (a.itag === 140 && b.itag !== 140) return -1;
            if (b.itag === 140 && a.itag !== 140) return 1;
            return (b.bitrate || 0) - (a.bitrate || 0);
          });
          if (mp4Audios.length > 0) {
            emit(mp4Audios[0].url, 'aacMP4', kind + '-af');
            return;
          }
        }
        // 2. Native iOS HLS manifest (AVPlayer plays this natively with full seek & background audio)
        if (sd.hlsManifestUrl) {
          emit(sd.hlsManifestUrl, 'hls', kind + '-hls');
          return;
        }
        // 3. Progressive MP4 (itag 18 etc.) — defer raw `initial-fmt` so YouTube's `<video>` player
        // can attach PO-token / `n`-transformed `video-src` first (raw `initial-fmt` often returns HTTP 403 under SABR).
        if (allowMuxed && !skipInitialFmt && fmts.length > 0 && !pendingMuxedFallback) {
          var muxed = fmts.filter(function(f) {
            return f && f.url && f.mimeType && f.mimeType.toLowerCase().indexOf('mp4') !== -1;
          });
          if (muxed.length > 0) {
            pendingMuxedFallback = { url: muxed[0].url, kind: kind + '-fmt', savedAt: Date.now() };
          }
        }
      }

      function matchesCapturedVideoPlayback(lowerUrl) {
        if (lowerUrl.indexOf('googlevideo.com/videoplayback') === -1) return false;
        if (lowerUrl.indexOf('sabr=1') !== -1 || lowerUrl.indexOf('ump=1') !== -1) {
          ensureStreamingSummary();
          if (!diagSent.sabr) { diagSent.sabr = true; postDiag({ diag: 'sabr' }); }
          return false;
        }
        var isPureAudio = lowerUrl.indexOf('mime=audio%2fmp4') !== -1
          || lowerUrl.indexOf('mime=audio/mp4') !== -1
          || lowerUrl.indexOf('itag=140') !== -1
          || lowerUrl.indexOf('itag=141') !== -1;
        if (isPureAudio) return true;
        return allowMuxed && lowerUrl.indexOf('itag=18') !== -1;
      }

      // Hook fetch to intercept /youtubei/v1/player responses and direct videoplayback requests
      var origFetch = window.fetch;
      if (typeof origFetch === 'function') {
        window.fetch = function(input, init) {
          var reqUrl = (typeof input === 'string') ? input : (input && input.url ? input.url : '');
          var lowerReq = reqUrl.toLowerCase();
          if (matchesCapturedVideoPlayback(lowerReq)) {
            emit(reqUrl, 'aacMP4', 'fetch-gv');
          } else if (lowerReq.indexOf('manifest.googlevideo.com') !== -1 || (lowerReq.indexOf('googlevideo.com') !== -1 && lowerReq.indexOf('.m3u8') !== -1)) {
            emit(reqUrl, 'hls', 'fetch-hls');
          }
          var p = origFetch.apply(this, arguments);
          if (reqUrl.indexOf('/youtubei/v1/player') !== -1) {
            p.then(function(res) {
              try {
                res.clone().json().then(function(data) {
                  if (data) {
                    reportPlayability(data);
                    if (data.streamingData) pickFromStreamingData(data.streamingData, 'fetch-player');
                  }
                }).catch(function(){});
              } catch (e) {}
            }).catch(function(){});
          }
          return p;
        };
      }

      // Hook XHR as well
      var origOpen = XMLHttpRequest.prototype.open;
      XMLHttpRequest.prototype.open = function(method, url) {
        this.__gmURL = (typeof url === 'string') ? url : '';
        var lowerXHR = this.__gmURL.toLowerCase();
        if (matchesCapturedVideoPlayback(lowerXHR)) {
          emit(this.__gmURL, 'aacMP4', 'xhr-gv');
        } else if (lowerXHR.indexOf('manifest.googlevideo.com') !== -1 || (lowerXHR.indexOf('googlevideo.com') !== -1 && lowerXHR.indexOf('.m3u8') !== -1)) {
          emit(this.__gmURL, 'hls', 'xhr-hls');
        }
        this.addEventListener('load', function() {
          if (this.__gmURL && this.__gmURL.indexOf('/youtubei/v1/player') !== -1) {
            try {
              var data = JSON.parse(this.responseText);
              if (data) {
                reportPlayability(data);
                if (data.streamingData) pickFromStreamingData(data.streamingData, 'xhr-player');
              }
            } catch (e) {}
          }
        });
        return origOpen.apply(this, arguments);
      };

      // Poll ytInitialPlayerResponse and <video> element once DOM is ready
      function scanDOM() {
        if (sent) return;
        try {
          if (window.ytInitialPlayerResponse) {
            reportPlayability(window.ytInitialPlayerResponse);
            if (window.ytInitialPlayerResponse.streamingData) {
              pickFromStreamingData(window.ytInitialPlayerResponse.streamingData, 'initial');
            }
          }
          if (!sent && window.ytplayer && window.ytplayer.config && window.ytplayer.config.args && window.ytplayer.config.args.raw_player_response) {
            reportPlayability(window.ytplayer.config.args.raw_player_response);
            if (window.ytplayer.config.args.raw_player_response.streamingData) {
              pickFromStreamingData(window.ytplayer.config.args.raw_player_response.streamingData, 'ytplayer');
            }
          }
          var isAdPlaying = !!document.querySelector('.ad-showing, .ad-interrupting, .ytp-ad-player-overlay');
          if (isAdPlaying) {
            var skipBtn = document.querySelector('.ytp-ad-skip-button, .ytp-skip-ad-button, .ytp-ad-skip-button-modern');
            if (skipBtn) { try { skipBtn.click(); } catch(e) {} }
            return;
          }
          var v = document.querySelector('video');
          if (v) {
            v.muted = true;
            var src = v.currentSrc || v.src || '';
            var lowerSrc = src.toLowerCase();
            var isUnsupported = lowerSrc.indexOf('mime=audio/webm') !== -1
              || lowerSrc.indexOf('mime=audio%2fwebm') !== -1
              || lowerSrc.indexOf('mime=video/webm') !== -1
              || lowerSrc.indexOf('mime=video%2fwebm') !== -1
              || lowerSrc.indexOf('adformat=') !== -1
              || lowerSrc.indexOf('source=yt_ad') !== -1;
            if (src && src.startsWith('https://') && !isUnsupported) {
              var isHls = lowerSrc.indexOf('.m3u8') !== -1 || lowerSrc.indexOf('manifest.googlevideo.com') !== -1;
              if (isHls || allowMuxed) {
                emit(src, isHls ? 'hls' : 'aacMP4', 'video-src');
              }
            } else if (v.paused) {
              try { v.play().catch(function(){}); } catch(e) {}
            }
          }
          if (!sent && allowMuxed && !skipInitialFmt && pendingMuxedFallback && (Date.now() - pendingMuxedFallback.savedAt) >= 3200) {
            var fb = pendingMuxedFallback;
            pendingMuxedFallback = null;
            emit(fb.url, 'aacMP4', fb.kind);
          }
        } catch (e) {}
      }
      var timer = setInterval(function() {
        if (sent) { clearInterval(timer); return; }
        scanDOM();
      }, 350);
      setTimeout(function() { clearInterval(timer); }, 13500);
    })();
    """
    }
}

extension YouTubeWebExtractor: WKNavigationDelegate {
    nonisolated func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        Task { @MainActor in
            if let u = webView.url?.absoluteString { self.lastLoadedURL = u }
            _ = try? await webView.evaluateJavaScript("""
            (function(){
              var v = document.querySelector('video');
              if (v) { v.muted = true; try { v.play().catch(function(){}); } catch(e){} }
              var btn = document.querySelector('.ytp-large-play-button, button[aria-label*="Play"], .player-controls-content button');
              if (btn) { try { btn.click(); } catch(e){} }
            })();
            """)
        }
    }

    nonisolated func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        let msg = error.localizedDescription
        Task { @MainActor in
            self.lastNavError = String(msg.prefix(120))
        }
    }

    nonisolated func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        let msg = error.localizedDescription
        Task { @MainActor in
            self.lastNavError = String(msg.prefix(120))
        }
    }
}

@MainActor
private final class MessageBridge: NSObject, WKScriptMessageHandler {
    let onMessage: @MainActor ([String: Any]) -> Void
    init(onMessage: @escaping @MainActor ([String: Any]) -> Void) {
        self.onMessage = onMessage
    }
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        if let dict = message.body as? [String: Any] {
            onMessage(dict)
        }
    }
}
