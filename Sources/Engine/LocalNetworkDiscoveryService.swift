import Foundation
import Network

struct DiscoveredLANService: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let serviceType: String
    let suggestedURL: String

    var typeBadge: String {
        serviceType.contains("webdav") ? "WebDAV" : "HTTP/媒体服"
    }
}

@MainActor
final class LocalNetworkDiscoveryService: ObservableObject {
    @Published private(set) var services: [DiscoveredLANService] = []
    @Published private(set) var isScanning: Bool = false

    private var browsers: [NWBrowser] = []
    private var serviceMap: [String: DiscoveredLANService] = [:]
    private let queue = DispatchQueue(label: "com.glassmpv.bonjour.discovery")

    func start() {
        stop()
        isScanning = true
        let types = ["_webdav._tcp", "_http._tcp"]
        for serviceType in types {
            let params = NWParameters()
            params.includePeerToPeer = true
            let browser = NWBrowser(for: .bonjour(type: serviceType, domain: nil), using: params)
            browser.browseResultsChangedHandler = { [weak self] results, _ in
                let parsed = Self.extractServices(from: results, serviceType: serviceType)
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.serviceMap = self.serviceMap.filter { $0.value.serviceType != serviceType }
                    for item in parsed {
                        self.serviceMap[item.id] = item
                    }
                    self.services = self.serviceMap.values.sorted {
                        if $0.serviceType != $1.serviceType {
                            return $0.serviceType == "_webdav._tcp"
                        }
                        return $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
                    }
                }
            }
            browser.start(queue: queue)
            browsers.append(browser)
        }
    }

    func stop() {
        for browser in browsers {
            browser.cancel()
        }
        browsers.removeAll()
        serviceMap.removeAll()
        isScanning = false
    }

    nonisolated static func extractServices(
        from results: Set<NWBrowser.Result>,
        serviceType: String
    ) -> [DiscoveredLANService] {
        results.compactMap { result in
            guard case .service(let name, let type, _, _) = result.endpoint else {
                return nil
            }
            let hostToken = name
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .replacingOccurrences(of: " ", with: "-")
            guard !hostToken.isEmpty else { return nil }
            let lower = name.lowercased()
            let suggestedURL: String
            if type.contains("webdav") || lower.contains("alist") || lower.contains("webdav") {
                suggestedURL = "http://\(hostToken).local:5244/dav"
            } else if lower.contains("emby") || lower.contains("jellyfin") {
                suggestedURL = "http://\(hostToken).local:8096"
            } else {
                suggestedURL = "http://\(hostToken).local"
            }
            return DiscoveredLANService(
                id: "\(type)::\(name)",
                name: name,
                serviceType: type,
                suggestedURL: suggestedURL
            )
        }
    }
}
