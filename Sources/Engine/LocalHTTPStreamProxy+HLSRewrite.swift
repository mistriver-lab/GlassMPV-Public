import Foundation

extension LocalHTTPStreamProxy {
    static func buildHLSSegmentRetryURL(originalURL: URL, fallbackQuery: String?) -> URL? {
        guard originalURL.query?.isEmpty != false,
              let rawQuery = fallbackQuery?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawQuery.isEmpty else {
            return nil
        }
        var comps = URLComponents(url: originalURL, resolvingAgainstBaseURL: false)
        comps?.percentEncodedQuery = rawQuery
        return comps?.url
    }

    static func rewriteHLSManifest(
        _ manifest: String,
        baseURL: URL,
        rewriteURL: (URL) -> URL
    ) -> String {
        let lines = manifest.components(separatedBy: .newlines)
        let rewritten = lines.map { line -> String in
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return line }
            if trimmed.hasPrefix("#") {
                return rewriteURIAttributes(inTagLine: line, baseURL: baseURL, rewriteURL: rewriteURL)
            }
            guard let resolved = URL(string: trimmed, relativeTo: baseURL)?.absoluteURL else {
                return line
            }
            return rewriteURL(resolved).absoluteString
        }
        return rewritten.joined(separator: "\n")
    }

    private static func rewriteURIAttributes(
        inTagLine line: String,
        baseURL: URL,
        rewriteURL: (URL) -> URL
    ) -> String {
        guard let searchStart = line.range(of: "URI=\"") else {
            return line
        }
        let afterOpen = searchStart.upperBound
        guard let closeQuote = line[afterOpen...].firstIndex(of: "\"") else {
            return line
        }
        let rawURI = String(line[afterOpen..<closeQuote])
        guard let resolved = URL(string: rawURI, relativeTo: baseURL)?.absoluteURL else {
            return line
        }
        let replaced = rewriteURL(resolved).absoluteString
        var updated = line
        updated.replaceSubrange(afterOpen..<closeQuote, with: replaced)
        return updated
    }
}
