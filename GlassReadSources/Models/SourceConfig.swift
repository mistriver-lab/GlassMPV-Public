import Foundation

public enum DahuilangHosts {
    public static let defaults: [String] = [
        "https://v5.langge.uk",
        "http://219.154.201.122:5006",
        "https://v4.langge.uk",
        "https://v2.langge.uk",
        "https://v7.langge.uk",
        "https://v8.langge.uk",
        "https://v9.langge.uk",
        "https://v10.langge.uk"
    ]
}

public enum GlassReadSourceCatalog {
    /// Ordered with consistently live upstream bookstores first, followed by secondary sources.
    public static let discoverSources: [String] = [
        "番茄", "书旗", "塔读", "QQ阅读", "七猫", "69书吧"
    ]

    public static let healthyFallbackDiscoverSources: [String] = [
        "番茄", "书旗", "塔读", "QQ阅读"
    ]

    public static let searchSources: [String] = [
        "番茄", "全部", "书旗", "塔读", "QQ阅读", "七猫", "69书吧"
    ]

    public static func normalizedDiscoverSource(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if discoverSources.contains(trimmed) {
            return trimmed
        }
        return "番茄"
    }
}

public struct AccountState: Codable, Equatable, Sendable {
    public var currentHost: String = DahuilangHosts.defaults[0]
    public var customHost: String = ""
    public var qtToken: String = ""
    public var qtEmail: String = ""
    public var qtNickname: String = ""
    public var qtVipSummary: String = ""
    public var deviceId: String = UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(16).lowercased()
    public var fanqieSessionId: String = ""
    public var fanqieFullCookie: String = ""
    public var fanqieUserName: String = ""
    public var autoSyncDahuilangShelf: Bool = true
    public var experimentalFanqieWriteBack: Bool = true
    public var preferredSource: String = "番茄"

    public var effectiveHost: String {
        let trimmed = customHost.trimmingCharacters(in: .whitespacesAndNewlines)
        let raw = trimmed.hasPrefix("http") ? trimmed : currentHost
        return raw.hasSuffix("/") ? String(raw.dropLast()) : raw
    }

    public var effectiveFanqieCookie: String {
        let full = fanqieFullCookie.trimmingCharacters(in: .whitespacesAndNewlines)
        if !full.isEmpty {
            return full
        }
        let sid = fanqieSessionId.trimmingCharacters(in: .whitespacesAndNewlines)
        return sid.isEmpty ? "" : "sessionid=\(sid)"
    }

    public var isDahuilangLoggedIn: Bool {
        !qtToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    public var isFanqieLoggedIn: Bool {
        !fanqieSessionId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.currentHost = try c.decodeIfPresent(String.self, forKey: .currentHost) ?? DahuilangHosts.defaults[0]
        self.customHost = try c.decodeIfPresent(String.self, forKey: .customHost) ?? ""
        self.qtToken = try c.decodeIfPresent(String.self, forKey: .qtToken) ?? ""
        self.qtEmail = try c.decodeIfPresent(String.self, forKey: .qtEmail) ?? ""
        self.qtNickname = try c.decodeIfPresent(String.self, forKey: .qtNickname) ?? ""
        self.qtVipSummary = try c.decodeIfPresent(String.self, forKey: .qtVipSummary) ?? ""
        self.deviceId = try c.decodeIfPresent(String.self, forKey: .deviceId)
            ?? UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(16).lowercased()
        self.fanqieSessionId = try c.decodeIfPresent(String.self, forKey: .fanqieSessionId) ?? ""
        self.fanqieFullCookie = try c.decodeIfPresent(String.self, forKey: .fanqieFullCookie) ?? ""
        self.fanqieUserName = try c.decodeIfPresent(String.self, forKey: .fanqieUserName) ?? ""
        self.autoSyncDahuilangShelf = try c.decodeIfPresent(Bool.self, forKey: .autoSyncDahuilangShelf) ?? true
        self.experimentalFanqieWriteBack = try c.decodeIfPresent(Bool.self, forKey: .experimentalFanqieWriteBack) ?? true
        self.preferredSource = try c.decodeIfPresent(String.self, forKey: .preferredSource) ?? "番茄"
    }
}

@MainActor
public final class SourceConfigStore: ObservableObject {
    @Published public var account: AccountState {
        didSet { persist() }
    }

    private let storageKey = "glassread.account.state.v1"

    public init() {
        var loaded: AccountState
        if let data = UserDefaults.standard.data(forKey: storageKey),
           let decoded = try? JSONDecoder().decode(AccountState.self, from: data) {
            loaded = decoded
        } else {
            loaded = AccountState()
        }

        // Hydrate sensitive credentials from Keychain (with one-way migration from legacy UserDefaults).
        var migrated = false
        if let kcToken = KeychainVault.load(forKey: KeychainVault.AccountKey.dahuilangToken), !kcToken.isEmpty {
            loaded.qtToken = kcToken
        } else if !loaded.qtToken.isEmpty {
            KeychainVault.save(loaded.qtToken, forKey: KeychainVault.AccountKey.dahuilangToken)
            migrated = true
        }

        if let kcSid = KeychainVault.load(forKey: KeychainVault.AccountKey.fanqieSessionId), !kcSid.isEmpty {
            loaded.fanqieSessionId = kcSid
        } else if !loaded.fanqieSessionId.isEmpty {
            KeychainVault.save(loaded.fanqieSessionId, forKey: KeychainVault.AccountKey.fanqieSessionId)
            migrated = true
        }

        if let kcCookie = KeychainVault.load(forKey: KeychainVault.AccountKey.fanqieFullCookie), !kcCookie.isEmpty {
            loaded.fanqieFullCookie = kcCookie
        } else if !loaded.fanqieFullCookie.isEmpty {
            KeychainVault.save(loaded.fanqieFullCookie, forKey: KeychainVault.AccountKey.fanqieFullCookie)
            migrated = true
        }

        self.account = loaded
        if migrated {
            persist()
        }
    }

    public func updateHost(_ host: String) {
        account.currentHost = host
    }

    public func logoutDahuilang() {
        account.qtToken = ""
        account.qtNickname = ""
        account.qtVipSummary = ""
        KeychainVault.delete(forKey: KeychainVault.AccountKey.dahuilangToken)
    }

    public func logoutFanqie() {
        account.fanqieSessionId = ""
        account.fanqieFullCookie = ""
        account.fanqieUserName = ""
        KeychainVault.delete(forKey: KeychainVault.AccountKey.fanqieSessionId)
        KeychainVault.delete(forKey: KeychainVault.AccountKey.fanqieFullCookie)
    }

    private func persist() {
        KeychainVault.save(account.qtToken, forKey: KeychainVault.AccountKey.dahuilangToken)
        KeychainVault.save(account.fanqieSessionId, forKey: KeychainVault.AccountKey.fanqieSessionId)
        KeychainVault.save(account.fanqieFullCookie, forKey: KeychainVault.AccountKey.fanqieFullCookie)

        // Strip secrets before writing non-sensitive account metadata to UserDefaults.
        var redacted = account
        redacted.qtToken = ""
        redacted.fanqieSessionId = ""
        redacted.fanqieFullCookie = ""
        if let data = try? JSONEncoder().encode(redacted) {
            UserDefaults.standard.set(data, forKey: storageKey)
        }
    }
}
