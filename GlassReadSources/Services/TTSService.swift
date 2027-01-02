import AVFoundation
import Foundation
import MediaPlayer

public enum TTSEngineMode: String, CaseIterable, Codable, Identifiable, Sendable {
    case system = "system"
    case httpTTS = "httpTTS"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .system: return "系统语音（离线）"
        case .httpTTS: return "自定义 HttpTTS"
        }
    }
}

public struct TTSSettings: Codable, Equatable, Sendable {
    public var mode: TTSEngineMode = .system
    /// 语速倍率 0.5 ... 2.5（1.0 为默认正常语速）
    public var speechRate: Double = 1.0
    /// 指定系统语音 identifier（为空时自动选择中文 zh-CN 语音）
    public var systemVoiceIdentifier: String = ""
    /// HttpTTS 名称与 URL 模板，支持 {{speakText}}、{{speakSpeed}}、{{java.encodeURI(speakText)}} 及 ,{"method":"POST",...}
    public var httpTTSName: String = "轻阅读 / Legado HttpTTS"
    public var httpTTSUrlTemplate: String = ""
    public var httpTTSHeadersJSON: String = ""
    public var readChapterTitle: Bool = true
    public var defaultTimerMinutes: Int = 0

    public init() {}
}

public struct SystemVoiceOption: Identifiable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let language: String
    public let qualityLabel: String

    public init(id: String, name: String, language: String, qualityLabel: String) {
        self.id = id
        self.name = name
        self.language = language
        self.qualityLabel = qualityLabel
    }
}

/// 兼容 Legado / 轻阅读 HttpTTS 模板的纯函数请求构造器
public enum HttpTTSRequestBuilder {
    public static func buildRequest(
        template: String,
        text: String,
        speed: Double,
        headersJSON: String = ""
    ) -> URLRequest? {
        let trimmed = template.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let encodedText = text.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? text
        let speedInt = max(1, min(50, Int((speed * 10.0).rounded())))
        let speedStr = "\(speedInt)"

        var urlPart = trimmed
        var optionJSON: [String: Any]? = nil
        if let range = trimmed.range(of: ",{") {
            urlPart = String(trimmed[..<range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
            let rawOpt = String(trimmed[trimmed.index(after: range.lowerBound)...])
                .replacingOccurrences(of: "{{java.encodeURI(speakText)}}", with: encodedText)
                .replacingOccurrences(of: "{{speakText}}", with: text)
                .replacingOccurrences(of: "{{speakSpeed}}", with: speedStr)
            if let data = rawOpt.data(using: .utf8),
               let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                optionJSON = obj
            }
        }

        let resolvedURLString = urlPart
            .replacingOccurrences(of: "{{java.encodeURI(speakText)}}", with: encodedText)
            .replacingOccurrences(of: "{{speakText}}", with: encodedText)
            .replacingOccurrences(of: "{{speakSpeed}}", with: speedStr)
            .trimmingCharacters(in: .whitespacesAndNewlines)

        guard let url = URL(string: resolvedURLString),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            return nil
        }

        var request = URLRequest(url: url)
        request.httpMethod = (optionJSON?["method"] as? String)?.uppercased() ?? "GET"
        request.timeoutInterval = 20

        if let hdrData = headersJSON.trimmingCharacters(in: .whitespacesAndNewlines).data(using: .utf8),
           !headersJSON.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           let hdrDict = try? JSONSerialization.jsonObject(with: hdrData) as? [String: Any] {
            for (k, v) in hdrDict {
                request.setValue("\(v)", forHTTPHeaderField: k)
            }
        }

        if let optHeaders = optionJSON?["headers"] as? [String: Any] {
            for (k, v) in optHeaders {
                request.setValue("\(v)", forHTTPHeaderField: k)
            }
        }

        if let bodyStr = optionJSON?["body"] as? String, request.httpMethod == "POST" {
            request.httpBody = bodyStr.data(using: .utf8)
            if request.value(forHTTPHeaderField: "Content-Type") == nil {
                request.setValue("application/json; charset=UTF-8", forHTTPHeaderField: "Content-Type")
            }
        }

        return request
    }

    /// 过滤纯空白和无朗读意义的标点段
    public static func buildSpeakableSegments(
        chapterTitle: String,
        paragraphs: [ParagraphBlock],
        includeTitle: Bool
    ) -> [String] {
        var result: [String] = []
        let cleanTitle = chapterTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        if includeTitle && !cleanTitle.isEmpty {
            result.append(cleanTitle)
        }
        let punctSet = CharacterSet.punctuationCharacters
            .union(.whitespacesAndNewlines)
            .union(.symbols)
        for p in paragraphs {
            let trimmed = p.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let stripped = trimmed.unicodeScalars.filter { !punctSet.contains($0) }
            if !stripped.isEmpty {
                result.append(trimmed)
            }
        }
        return result
    }
}

/// 原生听书引擎：支持系统 AVSpeechSynthesizer + 自定义 HttpTTS、锁屏控制、后台连播、中断恢复与定时关闭
@MainActor
public final class TTSPlayerService: NSObject, ObservableObject {
    public static let shared = TTSPlayerService()

    @Published public var settings: TTSSettings {
        didSet {
            persistSettings()
            handleSettingsChanged(from: oldValue, to: settings)
        }
    }
    @Published public private(set) var isActive: Bool = false
    @Published public private(set) var isPlaying: Bool = false
    @Published public private(set) var currentSegmentIndex: Int = 0
    @Published public private(set) var totalSegments: Int = 0
    @Published public private(set) var currentSnippet: String = ""
    @Published public private(set) var remainingTimerSeconds: Int = 0
    @Published public private(set) var statusMessage: String = ""
    @Published public private(set) var activeBook: BookItem? = nil
    @Published public private(set) var activeChapterTitle: String = ""
    @Published public private(set) var activeChapterIndex: Int = 0

    public var onChapterFinished: (() -> Void)?
    public var onSegmentChanged: ((Int, Int) -> Void)?

    private let settingsKey = "glassread.tts.settings.v1"
    private let synthesizer = AVSpeechSynthesizer()
    private var audioPlayer: AVAudioPlayer?
    private var activeUtteranceId: ObjectIdentifier?
    private var activeAudioPlayerId: ObjectIdentifier?
    private var settingsReloadTask: Task<Void, Never>?
    private var currentArtwork: MPMediaItemArtwork?
    private var segments: [String] = []
    private var currentBookTitle: String = ""
    private var currentChapterTitle: String = ""
    private var httpPrefetchCache: [Int: Data] = [:]
    private var httpFetchTask: Task<Void, Never>?
    private var prefetchTask: Task<Void, Never>?
    private var sleepTimerTask: Task<Void, Never>?
    private var remoteCommandsRegistered = false
    private var wasPlayingBeforeInterruption = false
    nonisolated(unsafe) private var interruptionObserver: NSObjectProtocol?
    nonisolated(unsafe) private var routeObserver: NSObjectProtocol?

    public override init() {
        if let data = UserDefaults.standard.data(forKey: "glassread.tts.settings.v1"),
           let decoded = try? JSONDecoder().decode(TTSSettings.self, from: data) {
            self.settings = decoded
        } else {
            self.settings = TTSSettings()
        }
        super.init()
        synthesizer.delegate = self
        setupAudioNotifications()
    }

    deinit {
        if let interruptionObserver {
            NotificationCenter.default.removeObserver(interruptionObserver)
        }
        if let routeObserver {
            NotificationCenter.default.removeObserver(routeObserver)
        }
    }

    public static func availableChineseVoices() -> [SystemVoiceOption] {
        let voices = AVSpeechSynthesisVoice.speechVoices()
            .filter { $0.language.lowercased().hasPrefix("zh") }
            .sorted { lhs, rhs in
                if lhs.quality != rhs.quality {
                    return lhs.quality.rawValue > rhs.quality.rawValue
                }
                return lhs.name < rhs.name
            }
        return voices.map { voice in
            let q: String
            switch voice.quality {
            case .premium: q = "超清"
            case .enhanced: q = "增强"
            default: q = "标准"
            }
            return SystemVoiceOption(
                id: voice.identifier,
                name: voice.name,
                language: voice.language,
                qualityLabel: q
            )
        }
    }

    // MARK: - Playback Controls

    public func start(
        bookTitle: String,
        chapterTitle: String,
        paragraphs: [ParagraphBlock],
        startIndex: Int = 0,
        book: BookItem? = nil,
        chapterIndex: Int = 0
    ) {
        let built = HttpTTSRequestBuilder.buildSpeakableSegments(
            chapterTitle: chapterTitle,
            paragraphs: paragraphs,
            includeTitle: settings.readChapterTitle
        )
        guard !built.isEmpty else {
            statusMessage = "当前章节无可朗读正文"
            return
        }

        stopCurrentAudioOnly()
        currentBookTitle = bookTitle
        currentChapterTitle = chapterTitle
        activeBook = book ?? activeBook
        activeChapterTitle = chapterTitle
        activeChapterIndex = chapterIndex
        segments = built
        totalSegments = built.count
        currentSegmentIndex = max(0, min(startIndex, built.count - 1))
        httpPrefetchCache.removeAll()
        isActive = true
        isPlaying = true
        statusMessage = ""

        configureAudioSession()
        registerRemoteCommandsIfNeeded()
        if let coverUrl = (book ?? activeBook)?.coverUrl, !coverUrl.isEmpty {
            loadLockScreenArtworkIfNeeded(urlString: coverUrl)
        }
        if remainingTimerSeconds == 0 && settings.defaultTimerMinutes > 0 {
            setSleepTimer(minutes: settings.defaultTimerMinutes)
        }

        ReadLog.info(.reader, "启动听书：\(bookTitle) - \(chapterTitle)", detail: "模式=\(settings.mode.rawValue), 共 \(built.count) 段, start=\(currentSegmentIndex)")
        speakCurrentSegment()
    }

    public func currentSegmentText() -> String? {
        guard segments.indices.contains(currentSegmentIndex) else { return nil }
        return segments[currentSegmentIndex]
    }

    private func handleSettingsChanged(from oldVal: TTSSettings, to newVal: TTSSettings) {
        let audioChanged = abs(oldVal.speechRate - newVal.speechRate) > 0.01
            || oldVal.systemVoiceIdentifier != newVal.systemVoiceIdentifier
            || oldVal.mode != newVal.mode
            || oldVal.httpTTSUrlTemplate != newVal.httpTTSUrlTemplate
            || oldVal.httpTTSHeadersJSON != newVal.httpTTSHeadersJSON
        guard audioChanged else { return }
        httpPrefetchCache.removeAll()
        prefetchTask?.cancel()
        guard isActive, isPlaying else { return }
        settingsReloadTask?.cancel()
        settingsReloadTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(260))
            guard let self, !Task.isCancelled, self.isActive, self.isPlaying else { return }
            self.stopCurrentAudioOnly()
            self.speakCurrentSegment()
        }
    }

    private func loadLockScreenArtworkIfNeeded(urlString: String) {
        let key = CoverImageCache.cacheKey(for: urlString)
        if let mem = CoverMemoryCache.shared.image(forKey: key) {
            currentArtwork = MPMediaItemArtwork(boundsSize: mem.size) { _ in mem }
            updateNowPlayingInfo()
            return
        }
        Task { @MainActor [weak self] in
            guard let img = await CoverImageCache.shared.loadImage(for: urlString, maxPixelSize: 320),
                  let self, self.isActive else { return }
            CoverMemoryCache.shared.store(img, forKey: key)
            self.currentArtwork = MPMediaItemArtwork(boundsSize: img.size) { _ in img }
            self.updateNowPlayingInfo()
        }
    }

    public func togglePlayPause() {
        guard isActive else { return }
        if isPlaying {
            pause()
        } else {
            resume()
        }
    }

    public func pause() {
        guard isPlaying else { return }
        isPlaying = false
        if settings.mode == .system {
            if synthesizer.isSpeaking {
                synthesizer.pauseSpeaking(at: .immediate)
            }
        } else {
            audioPlayer?.pause()
            httpFetchTask?.cancel()
        }
        updateNowPlayingInfo()
    }

    public func resume() {
        guard isActive, !isPlaying else { return }
        configureAudioSession()
        isPlaying = true
        if settings.mode == .system {
            if synthesizer.isPaused {
                synthesizer.continueSpeaking()
            } else {
                speakCurrentSegment()
            }
        } else {
            if let player = audioPlayer, player.currentTime > 0, player.currentTime < player.duration {
                player.play()
            } else {
                speakCurrentSegment()
            }
        }
        updateNowPlayingInfo()
    }

    public func stop() {
        settingsReloadTask?.cancel()
        settingsReloadTask = nil
        stopCurrentAudioOnly()
        sleepTimerTask?.cancel()
        sleepTimerTask = nil
        remainingTimerSeconds = 0
        isActive = false
        isPlaying = false
        activeBook = nil
        activeChapterTitle = ""
        activeChapterIndex = 0
        currentArtwork = nil
        segments = []
        totalSegments = 0
        currentSegmentIndex = 0
        currentSnippet = ""
        statusMessage = ""
        httpPrefetchCache.removeAll()
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    }

    public func previousSegment() {
        guard isActive, !segments.isEmpty else { return }
        let nextIdx = max(0, currentSegmentIndex - 1)
        jumpToSegment(nextIdx)
    }

    public func nextSegment() {
        guard isActive, !segments.isEmpty else { return }
        if currentSegmentIndex + 1 < segments.count {
            jumpToSegment(currentSegmentIndex + 1)
        } else {
            onChapterFinished?()
        }
    }

    public func jumpToSegment(_ index: Int) {
        guard segments.indices.contains(index) else { return }
        stopCurrentAudioOnly()
        currentSegmentIndex = index
        isPlaying = true
        speakCurrentSegment()
    }

    public func setSleepTimer(minutes: Int) {
        sleepTimerTask?.cancel()
        sleepTimerTask = nil
        guard minutes > 0 else {
            remainingTimerSeconds = 0
            return
        }
        remainingTimerSeconds = minutes * 60
        sleepTimerTask = Task { @MainActor [weak self] in
            while let self, self.remainingTimerSeconds > 0, !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled else { return }
                self.remainingTimerSeconds -= 1
            }
            guard let self, !Task.isCancelled else { return }
            if self.isPlaying {
                self.pause()
                self.statusMessage = "定时关闭已到达，已暂停听书"
            }
        }
    }

    public var formattedRemainingTimer: String {
        guard remainingTimerSeconds > 0 else { return "定时" }
        let mins = remainingTimerSeconds / 60
        let secs = remainingTimerSeconds % 60
        return String(format: "%02d:%02d", mins, secs)
    }

    // MARK: - Internal Speak Flow

    private func speakCurrentSegment() {
        guard isActive, isPlaying, segments.indices.contains(currentSegmentIndex) else { return }
        let text = segments[currentSegmentIndex]
        currentSnippet = text
        onSegmentChanged?(currentSegmentIndex, segments.count)
        updateNowPlayingInfo()

        if settings.mode == .httpTTS,
           !settings.httpTTSUrlTemplate.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            speakViaHttpTTS(index: currentSegmentIndex, text: text)
        } else {
            speakViaSystemVoice(text: text)
        }
    }

    private func speakViaSystemVoice(text: String) {
        activeUtteranceId = nil
        if synthesizer.isSpeaking || synthesizer.isPaused {
            synthesizer.stopSpeaking(at: .immediate)
        }
        let utterance = AVSpeechUtterance(string: text)
        if !settings.systemVoiceIdentifier.isEmpty,
           let voice = AVSpeechSynthesisVoice(identifier: settings.systemVoiceIdentifier) {
            utterance.voice = voice
        } else {
            utterance.voice = AVSpeechSynthesisVoice(language: "zh-CN")
        }
        let mappedRate = Float(AVSpeechUtteranceDefaultSpeechRate) * Float(settings.speechRate)
        utterance.rate = min(AVSpeechUtteranceMaximumSpeechRate, max(AVSpeechUtteranceMinimumSpeechRate, mappedRate))
        utterance.pitchMultiplier = 1.0
        utterance.postUtteranceDelay = 0.08
        activeUtteranceId = ObjectIdentifier(utterance)
        synthesizer.speak(utterance)
    }

    private func speakViaHttpTTS(index: Int, text: String) {
        httpFetchTask?.cancel()
        if let cached = httpPrefetchCache.removeValue(forKey: index) {
            playAudioData(cached, fallbackText: text)
            prefetchNextHttpSegments(from: index + 1)
            return
        }

        guard let request = HttpTTSRequestBuilder.buildRequest(
            template: settings.httpTTSUrlTemplate,
            text: text,
            speed: settings.speechRate,
            headersJSON: settings.httpTTSHeadersJSON
        ) else {
            statusMessage = "HttpTTS 模板无效，已回退系统语音"
            speakViaSystemVoice(text: text)
            return
        }

        statusMessage = "正在合成语音..."
        httpFetchTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let (data, response) = try await URLSession.shared.data(for: request)
                guard !Task.isCancelled, self.isActive, self.isPlaying, self.currentSegmentIndex == index else { return }
                let code = (response as? HTTPURLResponse)?.statusCode ?? 0
                guard (200...299).contains(code), data.count > 128 else {
                    self.statusMessage = "HttpTTS 返回 HTTP \(code)，回退系统语音"
                    self.speakViaSystemVoice(text: text)
                    return
                }
                self.statusMessage = ""
                self.playAudioData(data, fallbackText: text)
                self.prefetchNextHttpSegments(from: index + 1)
            } catch {
                guard !Task.isCancelled, self.isActive, self.isPlaying, self.currentSegmentIndex == index else { return }
                self.statusMessage = "HttpTTS 请求失败，回退系统语音"
                ReadLog.warn(.reader, "HttpTTS 请求异常", detail: error.localizedDescription)
                self.speakViaSystemVoice(text: text)
            }
        }
    }

    private func playAudioData(_ data: Data, fallbackText: String) {
        do {
            let player = try AVAudioPlayer(data: data)
            player.delegate = self
            player.prepareToPlay()
            audioPlayer = player
            activeAudioPlayerId = ObjectIdentifier(player)
            if !player.play() {
                activeAudioPlayerId = nil
                statusMessage = "音频播放失败，回退系统语音"
                speakViaSystemVoice(text: fallbackText)
            }
        } catch {
            activeAudioPlayerId = nil
            statusMessage = "音频格式无法解码，回退系统语音"
            speakViaSystemVoice(text: fallbackText)
        }
    }

    private func prefetchNextHttpSegments(from startIdx: Int) {
        prefetchTask?.cancel()
        let endIdx = min(segments.count, startIdx + 2)
        guard startIdx < endIdx else { return }
        let template = settings.httpTTSUrlTemplate
        let speed = settings.speechRate
        let headers = settings.httpTTSHeadersJSON
        let batch: [(Int, String)] = (startIdx..<endIdx).map { ($0, segments[$0]) }

        prefetchTask = Task { @MainActor [weak self] in
            for (idx, text) in batch {
                if Task.isCancelled { return }
                guard let self, self.httpPrefetchCache[idx] == nil else { continue }
                guard let req = HttpTTSRequestBuilder.buildRequest(
                    template: template,
                    text: text,
                    speed: speed,
                    headersJSON: headers
                ) else { continue }
                if let (data, resp) = try? await URLSession.shared.data(for: req),
                   let code = (resp as? HTTPURLResponse)?.statusCode,
                   (200...299).contains(code), data.count > 128 {
                    if !Task.isCancelled {
                        self.httpPrefetchCache[idx] = data
                    }
                }
            }
        }
    }

    private func handleSegmentFinished() {
        guard isActive, isPlaying else { return }
        if currentSegmentIndex + 1 < segments.count {
            currentSegmentIndex += 1
            speakCurrentSegment()
        } else {
            onChapterFinished?()
        }
    }

    private func stopCurrentAudioOnly() {
        httpFetchTask?.cancel()
        httpFetchTask = nil
        prefetchTask?.cancel()
        prefetchTask = nil
        activeUtteranceId = nil
        activeAudioPlayerId = nil
        if synthesizer.isSpeaking || synthesizer.isPaused {
            synthesizer.stopSpeaking(at: .immediate)
        }
        audioPlayer?.stop()
        audioPlayer = nil
    }

    // MARK: - iOS System Audio & Lock Screen Integration

    private func configureAudioSession() {
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playback, mode: .spokenAudio, options: [])
            try session.setActive(true)
        } catch {
            ReadLog.warn(.reader, "配置听书音频会话失败", detail: error.localizedDescription)
        }
    }

    private func registerRemoteCommandsIfNeeded() {
        guard !remoteCommandsRegistered else { return }
        remoteCommandsRegistered = true
        let center = MPRemoteCommandCenter.shared()

        registerRemoteCommandHandler(center.playCommand) { [weak self] in
            Task { @MainActor [weak self] in self?.resume() }
        }
        registerRemoteCommandHandler(center.pauseCommand) { [weak self] in
            Task { @MainActor [weak self] in self?.pause() }
        }
        registerRemoteCommandHandler(center.togglePlayPauseCommand) { [weak self] in
            Task { @MainActor [weak self] in self?.togglePlayPause() }
        }
        registerRemoteCommandHandler(center.nextTrackCommand) { [weak self] in
            Task { @MainActor [weak self] in self?.nextSegment() }
        }
        registerRemoteCommandHandler(center.previousTrackCommand) { [weak self] in
            Task { @MainActor [weak self] in self?.previousSegment() }
        }
    }

    private func updateNowPlayingInfo() {
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: currentChapterTitle.isEmpty ? currentBookTitle : currentChapterTitle,
            MPMediaItemPropertyArtist: currentBookTitle,
            MPMediaItemPropertyAlbumTitle: "GlassRead 听书 · 第 \(currentSegmentIndex + 1)/\(max(1, totalSegments)) 段",
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? 1.0 : 0.0
        ]
        if totalSegments > 0 {
            info[MPMediaItemPropertyPlaybackDuration] = Double(totalSegments)
            info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = Double(currentSegmentIndex + 1)
        }
        if let currentArtwork {
            info[MPMediaItemPropertyArtwork] = currentArtwork
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    private func setupAudioNotifications() {
        interruptionObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let typeRaw = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            let optionsRaw = notification.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
            Task { @MainActor [weak self] in
                guard let self, let typeRaw,
                      let type = AVAudioSession.InterruptionType(rawValue: typeRaw) else { return }
                switch type {
                case .began:
                    self.wasPlayingBeforeInterruption = self.isPlaying
                    if self.isPlaying { self.pause() }
                case .ended:
                    let options = AVAudioSession.InterruptionOptions(rawValue: optionsRaw)
                    if self.wasPlayingBeforeInterruption && options.contains(.shouldResume) {
                        self.resume()
                    }
                    self.wasPlayingBeforeInterruption = false
                @unknown default:
                    break
                }
            }
        }

        routeObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let reasonRaw = notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
            Task { @MainActor [weak self] in
                guard let self, let reasonRaw,
                      let reason = AVAudioSession.RouteChangeReason(rawValue: reasonRaw) else { return }
                if reason == .oldDeviceUnavailable && self.isPlaying {
                    self.pause()
                    self.statusMessage = "音频输出设备断开，已自动暂停"
                }
            }
        }
    }

    private func persistSettings() {
        if let data = try? JSONEncoder().encode(settings) {
            UserDefaults.standard.set(data, forKey: settingsKey)
        }
    }
}

extension TTSPlayerService: AVSpeechSynthesizerDelegate {
    nonisolated public func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        let finishedId = ObjectIdentifier(utterance)
        Task { @MainActor [weak self] in
            guard let self, self.activeUtteranceId == finishedId else { return }
            self.activeUtteranceId = nil
            self.handleSegmentFinished()
        }
    }
}

extension TTSPlayerService: AVAudioPlayerDelegate {
    nonisolated public func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        let finishedId = ObjectIdentifier(player)
        Task { @MainActor [weak self] in
            guard let self, self.activeAudioPlayerId == finishedId else { return }
            self.activeAudioPlayerId = nil
            self.handleSegmentFinished()
        }
    }
}

/// Registers an `MPRemoteCommand` handler outside `@MainActor` so Swift 6 never injects
/// a main-queue isolation assertion if MediaRemote delivers callbacks off the main thread.
private func registerRemoteCommandHandler(
    _ command: MPRemoteCommand,
    action: @escaping @Sendable () -> Void
) {
    command.isEnabled = true
    command.addTarget { _ in
        action()
        return .success
    }
}
