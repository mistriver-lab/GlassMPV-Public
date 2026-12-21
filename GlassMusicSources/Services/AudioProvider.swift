import Foundation

enum AudioStreamFormat: String, Codable, Sendable {
    case aacMP4
    case hls
    case mp3
}

struct ResolvedAudio: Sendable {
    let url: URL
    let source: AudioService.ResolvedSource
    let format: AudioStreamFormat
    let providerDetail: String
    let headers: [String: String]
    let candidateID: String?
    let sourceTitle: String?
    let sourceArtist: String?

    init(
        url: URL,
        source: AudioService.ResolvedSource,
        format: AudioStreamFormat,
        providerDetail: String,
        headers: [String: String],
        candidateID: String? = nil,
        sourceTitle: String? = nil,
        sourceArtist: String? = nil
    ) {
        self.url = url
        self.source = source
        self.format = format
        self.providerDetail = providerDetail
        self.headers = headers
        self.candidateID = candidateID
        self.sourceTitle = sourceTitle
        self.sourceArtist = sourceArtist
    }

    func withCandidateMetadata(
        id: String?,
        title: String?,
        artist: String?
    ) -> ResolvedAudio {
        ResolvedAudio(
            url: url,
            source: source,
            format: format,
            providerDetail: providerDetail,
            headers: headers,
            candidateID: id ?? candidateID,
            sourceTitle: (title?.isEmpty == false ? title : nil) ?? sourceTitle,
            sourceArtist: (artist?.isEmpty == false ? artist : nil) ?? sourceArtist
        )
    }

    func withCandidateMetadata(_ candidate: AudioService.AudioCandidate) -> ResolvedAudio {
        withCandidateMetadata(id: candidate.id, title: candidate.title, artist: candidate.artist)
    }
}

enum AudioResolveError: Error, Sendable {
    case notConfigured
    case noVideoID
    case httpStatus(Int)
    case remoteError(String)
    case emptyStreams
    case network(String)

    var message: String {
        switch self {
        case .notConfigured: return "未配置解析器"
        case .noVideoID: return "未找到匹配的视频 ID"
        case .httpStatus(let code): return "HTTP \(code)"
        case .remoteError(let msg): return msg
        case .emptyStreams: return "返回了空的音频流列表"
        case .network(let msg): return msg
        }
    }
}

protocol AudioResolverProvider: Sendable {
    var source: AudioService.ResolvedSource { get }
    var displayName: String { get }
    func resolve(track: Track, videoID: String?) async -> Result<ResolvedAudio, AudioResolveError>
}

actor AudioDiagnosticsStore {
    static let shared = AudioDiagnosticsStore()

    struct Snapshot: Sendable {
        var lastInstanceUsed: String?
        var lastProviderDetail: String?
        var lastResolveError: String?
        var recentFailures: [String] = []
    }

    private var lastInstanceUsed: String?
    private var lastProviderDetail: String?
    private var lastResolveError: String?
    private var recentFailures: [String] = []

    func recordInstance(_ instance: String) {
        lastInstanceUsed = instance
    }

    func recordSuccess(provider: String) {
        lastProviderDetail = provider
        lastResolveError = nil
    }

    func recordFailure(provider: String, reason: String) {
        let trimmed = String(reason.trimmingCharacters(in: .whitespacesAndNewlines).prefix(140))
        let entry = "[\(provider)] \(trimmed)"
        lastResolveError = entry
        recentFailures.insert(entry, at: 0)
        if recentFailures.count > 8 {
            recentFailures = Array(recentFailures.prefix(8))
        }
    }

    func clearErrors() {
        lastResolveError = nil
        recentFailures = []
    }

    func snapshot() -> Snapshot {
        Snapshot(
            lastInstanceUsed: lastInstanceUsed,
            lastProviderDetail: lastProviderDetail,
            lastResolveError: lastResolveError,
            recentFailures: recentFailures
        )
    }
}

enum CustomResolverConfig {
    static let baseURLKey = "GlassMusic.customResolver.baseURL"
    static let tokenKey = "GlassMusic.customResolver.apiToken"

    static var baseURLString: String {
        get { UserDefaults.standard.string(forKey: baseURLKey) ?? "" }
        set { UserDefaults.standard.set(newValue.trimmingCharacters(in: .whitespacesAndNewlines), forKey: baseURLKey) }
    }

    static var apiToken: String {
        get {
            KeychainStore.readOrMigrate(keychainKey: tokenKey, legacyDefaultsKey: tokenKey) ?? ""
        }
        set {
            let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                KeychainStore.delete(forKey: tokenKey)
            } else {
                KeychainStore.save(trimmed, forKey: tokenKey)
            }
            UserDefaults.standard.removeObject(forKey: tokenKey)
        }
    }

    static func normalizedBaseURL(_ raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let withScheme = (trimmed.hasPrefix("http://") || trimmed.hasPrefix("https://")) ? trimmed : "http://\(trimmed)"
        let cleaned = withScheme.hasSuffix("/") ? String(withScheme.dropLast()) : withScheme
        return URL(string: cleaned)
    }

    static var isConfigured: Bool {
        normalizedBaseURL(baseURLString) != nil
    }
}

struct CustomResolverResponse: Decodable {
    var url: String?
    var format: String?
    var headers: [String: String]?
    var provider: String?
    var error: String?

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        url = try c.decodeIfPresent(String.self, forKey: .url)
        format = try c.decodeIfPresent(String.self, forKey: .format)
        headers = try c.decodeIfPresent([String: String].self, forKey: .headers)
        provider = try c.decodeIfPresent(String.self, forKey: .provider)
        error = try c.decodeIfPresent(String.self, forKey: .error)
    }

    enum CodingKeys: String, CodingKey {
        case url, format, headers, provider, error
    }
}

struct CustomResolverProvider: AudioResolverProvider {
    let source: AudioService.ResolvedSource = .custom
    let displayName = "自建解析器"

    func resolve(track: Track, videoID: String?) async -> Result<ResolvedAudio, AudioResolveError> {
        guard let baseURL = CustomResolverConfig.normalizedBaseURL(CustomResolverConfig.baseURLString) else {
            return .failure(.notConfigured)
        }
        var components = URLComponents(url: baseURL.appendingPathComponent("resolve"), resolvingAgainstBaseURL: false)
        var items: [URLQueryItem] = []
        if let videoID, !videoID.isEmpty {
            items.append(URLQueryItem(name: "v", value: videoID))
        }
        let query = "\(track.title) \(track.artist)".trimmingCharacters(in: .whitespaces)
        if !query.isEmpty {
            items.append(URLQueryItem(name: "q", value: query))
        }
        components?.queryItems = items
        guard let url = components?.url else { return .failure(.notConfigured) }

        var req = AudioService.request(url: url, timeout: 20)
        let token = CustomResolverConfig.apiToken
        if !token.isEmpty {
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        do {
            let (data, response) = try await URLSession.shared.data(for: req)
            if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                if let err = try? JSONDecoder().decode(CustomResolverResponse.self, from: data),
                   let msg = err.error, !msg.isEmpty {
                    return .failure(.remoteError(msg))
                }
                return .failure(.httpStatus(http.statusCode))
            }
            let decoded = try JSONDecoder().decode(CustomResolverResponse.self, from: data)
            if let msg = decoded.error, !msg.isEmpty {
                return .failure(.remoteError(msg))
            }
            guard let urlString = decoded.url, let streamURL = URL(string: urlString) else {
                return .failure(.emptyStreams)
            }
            let fmt: AudioStreamFormat
            let rawFmt = (decoded.format ?? "").lowercased()
            if rawFmt.contains("hls") || rawFmt.contains("m3u8") || streamURL.pathExtension.lowercased() == "m3u8" {
                fmt = .hls
            } else if rawFmt.contains("mp3") || streamURL.pathExtension.lowercased() == "mp3" {
                fmt = .mp3
            } else {
                fmt = .aacMP4
            }
            let detail = decoded.provider ?? "custom:\(baseURL.host ?? "self-hosted")"
            return .success(ResolvedAudio(
                url: streamURL,
                source: .custom,
                format: fmt,
                providerDetail: detail,
                headers: decoded.headers ?? [:]
            ))
        } catch {
            return .failure(.network(error.localizedDescription))
        }
    }
}
