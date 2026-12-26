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
    public static let discoverSources: [String] = [
        "番茄", "七猫", "书旗", "塔读", "QQ阅读", "69书吧"
    ]

    public static let searchSources: [String] = [
        "番茄", "全部", "七猫", "书旗", "塔读", "QQ阅读", "69书吧"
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
    public var fanqieUserName: String = ""
    public var autoSyncDahuilangShelf: Bool = true
    public var experimentalFanqieWriteBack: Bool = true
    public var preferredSource: String = "番茄"

    public var effectiveHost: String {
        let trimmed = customHost.trimmingCharacters(in: .whitespacesAndNewlines)
        let raw = trimmed.hasPrefix("http") ? trimmed : currentHost
        return raw.hasSuffix("/") ? String(raw.dropLast()) : raw
    }

    public var isDahuilangLoggedIn: Bool {
        !qtToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    public var isFanqieLoggedIn: Bool {
        !fanqieSessionId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    public init() {}
}

@MainActor
public final class SourceConfigStore: ObservableObject {
    @Published public var account: AccountState {
        didSet { persist() }
    }

    private let storageKey = "glassread.account.state.v1"

    public init() {
        if let data = UserDefaults.standard.data(forKey: storageKey),
           let decoded = try? JSONDecoder().decode(AccountState.self, from: data) {
            self.account = decoded
        } else {
            self.account = AccountState()
        }
    }

    public func updateHost(_ host: String) {
        account.currentHost = host
    }

    public func logoutDahuilang() {
        account.qtToken = ""
        account.qtNickname = ""
        account.qtVipSummary = ""
    }

    public func logoutFanqie() {
        account.fanqieSessionId = ""
        account.fanqieUserName = ""
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(account) {
            UserDefaults.standard.set(data, forKey: storageKey)
        }
    }
}
