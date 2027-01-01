import Foundation
import Network

// MARK: - Region / Proxy Detector (Auto-adapts Spotify / YouTube / Overseas Lyrics & Audio Sources)
//
// Detects whether the user's current network / proxy egress is overseas or HK/MO/TW:
// - When overseas or HK/MO/TW (proxy active, or YouTube reachable via split-tunnel):
//   shows Spotify & YouTube home tabs, enables Spotify/YouTube search, audio, and LRCLIB.
// - When Mainland China direct (no proxy):
//   gracefully hides overseas-only tabs and skips unreachable overseas APIs so playback,
//   search, and lyrics stay fast without stalling on timeouts.

enum RegionOverrideMode: String, CaseIterable, Identifiable, Sendable {
    case auto = "auto"
    case mainlandOnly = "mainland"
    case overseasEnabled = "overseas"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .auto: return "自动检测（推荐）"
        case .mainlandOnly: return "仅国内源（免翻墙）"
        case .overseasEnabled: return "强制开启海外源（Spotify / YouTube）"
        }
    }
}

enum NetworkRegionDetector {
    static let overrideKey = "GlassMusic.region.overrideMode"
    static let cachedOverseasKey = "GlassMusic.region.cachedOverseas"
    static let cachedCountryKey = "GlassMusic.region.cachedCountryCode"

    /// Synchronous read safe for Swift 6 concurrency across services.
    /// Defaults to `true` before the first probe finishes so existing overseas users never flash-hide tabs.
    nonisolated static var canUseOverseas: Bool {
        let modeRaw = UserDefaults.standard.string(forKey: overrideKey) ?? RegionOverrideMode.auto.rawValue
        let mode = RegionOverrideMode(rawValue: modeRaw) ?? .auto
        switch mode {
        case .mainlandOnly:
            return false
        case .overseasEnabled:
            return true
        case .auto:
            if UserDefaults.standard.object(forKey: cachedOverseasKey) == nil {
                return true
            }
            return UserDefaults.standard.bool(forKey: cachedOverseasKey)
        }
    }

    nonisolated static var currentMode: RegionOverrideMode {
        let raw = UserDefaults.standard.string(forKey: overrideKey) ?? RegionOverrideMode.auto.rawValue
        return RegionOverrideMode(rawValue: raw) ?? .auto
    }

    nonisolated static func isOverseasCountryCode(_ code: String?) -> Bool {
        guard let code = code?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased(),
              !code.isEmpty else {
            return false
        }
        // Any country/region other than Mainland China (CN) — including HK, MO, TW, US, JP, SG, etc.
        return code != "CN"
    }

    /// Pure decision helper: determines whether an overseas audio failure should trigger an automatic region re-probe.
    /// Excludes business-level "no candidates / not found" results where the network itself succeeded.
    nonisolated static func shouldTriggerFailureRecheck(
        mode: RegionOverrideMode,
        detectedOverseas: Bool,
        elapsedSinceLastRecheck: TimeInterval,
        minInterval: TimeInterval = 20,
        reason: String = ""
    ) -> Bool {
        guard mode == .auto, detectedOverseas else { return false }
        let lower = reason.lowercased()
        if lower.contains("无可用候选")
            || lower.contains("无候选")
            || lower.contains("未找到")
            || lower.contains("no candidate")
            || lower.contains("no result") {
            return false
        }
        return elapsedSinceLastRecheck >= minInterval
    }

    /// Parses `loc=XX` from Cloudflare `cdn-cgi/trace` response text.
    nonisolated static func parseCloudflareCountryCode(from traceText: String) -> String? {
        for line in traceText.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("loc=") {
                let code = String(trimmed.dropFirst(4)).trimmingCharacters(in: .whitespaces).uppercased()
                if code.count == 2 { return code }
            }
        }
        return nil
    }

    /// Runs a lightweight reachability + geo probe (handles both full proxy and split-tunnel rules like Loon/Surge).
    static func probe() async -> (isOverseas: Bool, countryCode: String?, detail: String) {
        // 1. Fast Cloudflare geo check (honors system HTTP proxy).
        let traceCountry = await fetchCloudflareCountry()
        if let code = traceCountry, isOverseasCountryCode(code) {
            return (true, code, "出口地区：\(code)（支持海外源）")
        }

        // 2. Even if Cloudflare resolved as CN (split-tunnel proxy rules), probe YouTube directly.
        let youtubeReachable = await probeYouTube204()
        if youtubeReachable {
            let label = traceCountry ?? "分流代理"
            return (true, label, "检测到分流代理可直连 YouTube（\(label)）")
        }

        // 3. Fallback: probe Spotify API edge.
        let spotifyReachable = await probeSpotifyEdge()
        if spotifyReachable {
            let label = traceCountry ?? "分流代理"
            return (true, label, "检测到分流代理可直连 Spotify（\(label)）")
        }

        if let code = traceCountry {
            return (false, code, "当前网络为中国大陆直连（\(code)），已自动切换国内源")
        }
        return (false, nil, "暂未检测到海外代理连通性，已自动优先国内源")
    }

    private static func fetchCloudflareCountry() async -> String? {
        guard let url = URL(string: "https://www.cloudflare.com/cdn-cgi/trace") else { return nil }
        var req = URLRequest(url: url)
        req.timeoutInterval = 2.8
        req.cachePolicy = .reloadIgnoringLocalCacheData
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              let http = resp as? HTTPURLResponse,
              (200..<300).contains(http.statusCode),
              let text = String(data: data, encoding: .utf8) else {
            return nil
        }
        return parseCloudflareCountryCode(from: text)
    }

    private static func probeYouTube204() async -> Bool {
        guard let url = URL(string: "https://www.youtube.com/generate_204") else { return false }
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.timeoutInterval = 3.0
        req.cachePolicy = .reloadIgnoringLocalCacheData
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              let http = resp as? HTTPURLResponse else {
            return false
        }
        // Strictly accept 204 (or empty 200) so Wi-Fi captive portals returning HTML login pages don't fake overseas reachability.
        if http.statusCode == 204 { return true }
        let contentType = (http.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased()
        return http.statusCode == 200 && data.isEmpty && !contentType.contains("text/html")
    }

    private static func probeSpotifyEdge() async -> Bool {
        guard let url = URL(string: "https://open.spotify.com/robots.txt") else { return false }
        var req = URLRequest(url: url)
        req.httpMethod = "HEAD"
        req.timeoutInterval = 2.5
        req.cachePolicy = .reloadIgnoringLocalCacheData
        guard let (_, resp) = try? await URLSession.shared.data(for: req),
              let http = resp as? HTTPURLResponse else {
            return false
        }
        return (200..<400).contains(http.statusCode)
    }
}

@MainActor
final class NetworkRegionStore: ObservableObject {
    static let shared = NetworkRegionStore()

    @Published var overrideMode: RegionOverrideMode {
        didSet {
            UserDefaults.standard.set(overrideMode.rawValue, forKey: NetworkRegionDetector.overrideKey)
            YouTubeStreamCircuitBreaker.shared.reset()
            recomputeEffectiveState()
            if overrideMode == .auto {
                Task { await refresh() }
            }
        }
    }

    @Published private(set) var detectedOverseas: Bool
    @Published private(set) var detectedCountryCode: String?
    @Published private(set) var isOverseasAvailable: Bool
    @Published private(set) var statusDescription: String = "正在检测网络地区…"
    @Published private(set) var isChecking: Bool = false

    private let monitor = NWPathMonitor()
    private var lastRefreshTime: Date = .distantPast
    private var lastFailureRecheckTime: Date = .distantPast
    private var lastPathSignature: String?

    private init() {
        let modeRaw = UserDefaults.standard.string(forKey: NetworkRegionDetector.overrideKey) ?? RegionOverrideMode.auto.rawValue
        let mode = RegionOverrideMode(rawValue: modeRaw) ?? .auto
        let cached = UserDefaults.standard.object(forKey: NetworkRegionDetector.cachedOverseasKey) == nil
            ? true
            : UserDefaults.standard.bool(forKey: NetworkRegionDetector.cachedOverseasKey)
        let country = UserDefaults.standard.string(forKey: NetworkRegionDetector.cachedCountryKey)

        self.overrideMode = mode
        self.detectedOverseas = cached
        self.detectedCountryCode = country
        switch mode {
        case .mainlandOnly:
            self.isOverseasAvailable = false
            self.statusDescription = "已手动设为仅国内源"
        case .overseasEnabled:
            self.isOverseasAvailable = true
            self.statusDescription = "已手动强制开启海外源"
        case .auto:
            self.isOverseasAvailable = cached
            if let country {
                self.statusDescription = cached ? "出口地区：\(country)（支持海外源）" : "当前网络为中国大陆（\(country)）"
            }
        }

        startPathMonitoring()
        Task { await refresh(force: false) }
    }

    func refresh(force: Bool = true) async {
        guard !isChecking else { return }
        if !force, Date().timeIntervalSince(lastRefreshTime) < 600 { return }
        isChecking = true
        let result = await NetworkRegionDetector.probe()
        lastRefreshTime = Date()
        detectedOverseas = result.isOverseas
        detectedCountryCode = result.countryCode
        UserDefaults.standard.set(result.isOverseas, forKey: NetworkRegionDetector.cachedOverseasKey)
        if let code = result.countryCode {
            UserDefaults.standard.set(code, forKey: NetworkRegionDetector.cachedCountryKey)
        }
        statusDescription = result.detail
        recomputeEffectiveState()
        isChecking = false
        await AppLogger.shared.log(.audio, "Region detect: overseas=\(result.isOverseas) code=\(result.countryCode ?? "nil") mode=\(overrideMode.rawValue)")
    }

    /// Called when an overseas source (e.g. YouTube) stalls or fails due to network timeout/drop.
    /// Re-probes connectivity in the background so dead proxies flip to `overseas=false` immediately
    /// instead of stalling subsequent tracks for 9~10s on unreachable overseas APIs.
    func triggerOverseasRecheckIfNeeded(reason: String) {
        guard !Task.isCancelled,
              !reason.contains("取消"),
              !reason.localizedCaseInsensitiveContains("cancel") else { return }
        let elapsed = Date().timeIntervalSince(lastFailureRecheckTime)
        guard NetworkRegionDetector.shouldTriggerFailureRecheck(
            mode: overrideMode,
            detectedOverseas: detectedOverseas,
            elapsedSinceLastRecheck: elapsed,
            reason: reason
        ), !isChecking else { return }
        lastFailureRecheckTime = Date()
        Task { [weak self] in
            await AppLogger.shared.log(.audio, "Region recheck triggered after overseas failure: \(reason)")
            await self?.refresh(force: true)
        }
    }

    private func recomputeEffectiveState() {
        switch overrideMode {
        case .mainlandOnly:
            isOverseasAvailable = false
        case .overseasEnabled:
            isOverseasAvailable = true
        case .auto:
            isOverseasAvailable = detectedOverseas
        }
    }

    private func startPathMonitoring() {
        monitor.pathUpdateHandler = { [weak self] path in
            let ifaceNames = path.availableInterfaces.map { "\($0.type)" }.sorted().joined(separator: ",")
            let signature = "\(path.status)|\(ifaceNames)|\(path.isExpensive)|\(path.isConstrained)"
            Task { @MainActor [weak self] in
                guard let self, self.overrideMode == .auto else { return }
                if self.lastPathSignature == signature { return }
                let hadPrevious = self.lastPathSignature != nil
                self.lastPathSignature = signature
                if hadPrevious {
                    YouTubeStreamCircuitBreaker.shared.reset()
                }
                await self.refresh(force: hadPrevious)
            }
        }
        monitor.start(queue: DispatchQueue(label: "com.glassmusic.region-monitor", qos: .utility))
    }
}

/// Short-lived media-stream circuit breaker for YouTube playback failures (e.g. repeated -1005 drops
/// when small geo-probe requests still report `overseas=true`).
/// Instead of banning YouTube outright, demotes `.youtube` behind `.bilibili` during cooldown so
/// normal tracks play immediately via Bilibili while obscure/foreign tracks can still fall back to YouTube.
final class YouTubeStreamCircuitBreaker: @unchecked Sendable {
    static let shared = YouTubeStreamCircuitBreaker()

    static let failureThreshold = 3
    static let failureWindowSeconds: TimeInterval = 300
    static let cooldownSeconds: TimeInterval = 120
    static let stableSuccessSeconds: TimeInterval = 15

    /// Progressive backoff for consecutive circuit-breaker trips without an intervening stable playback:
    /// 2m -> 10m -> 30m so persistent googlevideo -1005 failures stop stalling track switches every 2 minutes.
    static func cooldownSeconds(forTripCount tripCount: Int) -> TimeInterval {
        switch max(1, tripCount) {
        case 1: return cooldownSeconds
        case 2: return 600
        default: return 1800
        }
    }

    private let lock = NSLock()
    private var consecutiveFailures: Int = 0
    private var consecutiveTrips: Int = 0
    private var lastFailureAt: Date = .distantPast
    private var demotedUntil: Date = .distantPast
    private var lastAppliedCooldownSeconds: TimeInterval = cooldownSeconds

    var currentCooldownSeconds: TimeInterval {
        lock.lock()
        defer { lock.unlock() }
        return lastAppliedCooldownSeconds
    }

    init() {}

    /// Records a YouTube playback failure. Returns `true` when this failure trips the demotion cooldown.
    @discardableResult
    func recordFailure(now: Date = Date()) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        let wasDemoted = now < demotedUntil
        // Allow post-cooldown probe failures to escalate the backoff tier instead of resetting
        // if the previous cooldown was longer than `failureWindowSeconds` (e.g. 600s -> 1800s).
        let effectiveWindow = consecutiveTrips > 0
            ? max(Self.failureWindowSeconds, lastAppliedCooldownSeconds + Self.failureWindowSeconds)
            : Self.failureWindowSeconds
        if now.timeIntervalSince(lastFailureAt) > effectiveWindow {
            consecutiveFailures = 1
            consecutiveTrips = 0
        } else {
            consecutiveFailures += 1
        }
        lastFailureAt = now
        if consecutiveFailures >= Self.failureThreshold {
            if !wasDemoted {
                consecutiveTrips += 1
                let duration = Self.cooldownSeconds(forTripCount: consecutiveTrips)
                lastAppliedCooldownSeconds = duration
                demotedUntil = now.addingTimeInterval(duration)
                return true
            }
            demotedUntil = now.addingTimeInterval(lastAppliedCooldownSeconds)
            return false
        }
        return false
    }

    func recordSuccess() {
        lock.lock()
        defer { lock.unlock() }
        consecutiveFailures = 0
        consecutiveTrips = 0
        lastFailureAt = .distantPast
        demotedUntil = .distantPast
        lastAppliedCooldownSeconds = Self.cooldownSeconds
    }

    func reset() {
        recordSuccess()
    }

    func isDemoted(now: Date = Date()) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return now < demotedUntil
    }

    func remainingCooldownSeconds(now: Date = Date()) -> Int {
        lock.lock()
        defer { lock.unlock() }
        guard now < demotedUntil else { return 0 }
        return max(1, Int(ceil(demotedUntil.timeIntervalSince(now))))
    }

    func recentFailureCount() -> Int {
        lock.lock()
        defer { lock.unlock() }
        return consecutiveFailures
    }

    /// Reorders source priority during cooldown so `.bilibili` is tried before `.youtube`
    /// while keeping `.youtube` as a fallback if Bilibili has no candidates.
    static func effectiveSourceOrder(
        _ base: [AudioService.ResolvedSource],
        isDemoted: Bool
    ) -> [AudioService.ResolvedSource] {
        guard isDemoted,
              let ytIdx = base.firstIndex(of: .youtube),
              let biliIdx = base.firstIndex(of: .bilibili),
              ytIdx < biliIdx else {
            return base
        }
        var reordered = base
        reordered.remove(at: ytIdx)
        if let newBiliIdx = reordered.firstIndex(of: .bilibili) {
            reordered.insert(.youtube, at: newBiliIdx + 1)
        } else {
            reordered.append(.youtube)
        }
        return reordered
    }
}
