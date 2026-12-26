import Foundation

public enum ContentHTMLParser {
    public static func parse(
        rawHTML: String,
        bookId: String,
        itemId: String,
        title: String,
        source: String,
        tab: String,
        baseHost: String,
        fanqieSessionId: String,
        includeChapterReview: Bool
    ) -> ChapterContentPayload {
        let normalizedHost = baseHost.hasSuffix("/") ? String(baseHost.dropLast()) : baseHost
        let expanded = rawHTML
            .replacingOccurrences(of: "ident=\"/", with: "ident=\"\(normalizedHost)/")
            .replacingOccurrences(of: "book_id=", with: "book_id=\(bookId)&ssionid=\(fanqieSessionId)")

        var blocks: [ParagraphBlock] = []
        let paragraphPattern = #"<p[^>]*>([\s\S]*?)</p>"#
        let matches = regexMatches(pattern: paragraphPattern, in: expanded)

        if !matches.isEmpty {
            var idx = 0
            for match in matches {
                guard match.count > 1 else { continue }
                let inner = match[1]
                let commentMeta = extractCommentMeta(from: inner)
                let godMeta = extractGodNoteMeta(from: inner)
                let cleaned = cleanText(inner)
                if cleaned.isEmpty && godMeta == nil { continue }
                blocks.append(
                    ParagraphBlock(
                        id: idx,
                        text: cleaned,
                        commentCount: commentMeta.count,
                        commentUrl: commentMeta.url,
                        godNoteText: godMeta?.text,
                        godNoteUrl: godMeta?.url
                    )
                )
                idx += 1
            }
        }

        if blocks.isEmpty {
            let lines = expanded
                .replacingOccurrences(of: "<br\\s*/?>", with: "\n", options: .regularExpression)
                .components(separatedBy: .newlines)
            var idx = 0
            for line in lines {
                let cleaned = cleanText(line)
                if cleaned.isEmpty { continue }
                blocks.append(ParagraphBlock(id: idx, text: cleaned))
                idx += 1
            }
        }

        let reviewUrl: String?
        if includeChapterReview && tab == "小说" && isReviewSupported(source: source) {
            let reviewSource = source == "svip_书旗" ? "书旗" : source
            let encodedSource = reviewSource.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? reviewSource
            let encodedTab = tab.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? tab
            let stamp = Int(Date().timeIntervalSince1970 * 1000)
            if reviewSource == "书旗" {
                reviewUrl = "\(normalizedHost)/get_para_review?book_id=\(bookId)&item_id=\(itemId)&source=\(encodedSource)&cache=\(stamp)"
            } else if reviewSource == "QQ阅读" || reviewSource == "svip_QQ阅读" {
                reviewUrl = "\(normalizedHost)/get_para_review?mode=chapter&book_id=\(bookId)&item_id=\(itemId)&source=\(encodedSource)&cache=\(stamp)"
            } else {
                let path = reviewSource == "七猫" ? "/qimao_comment?mode=chapter" : "/fanqie_comment?mode=chapter"
                reviewUrl = "\(normalizedHost)\(path)&book_id=\(bookId)&item_id=\(itemId)&source=\(encodedSource)&tab=\(encodedTab)&ssionid=\(fanqieSessionId)&cache=\(stamp)"
            }
        } else {
            reviewUrl = nil
        }

        return ChapterContentPayload(
            bookId: bookId,
            itemId: itemId,
            title: title,
            paragraphs: blocks,
            chapterReviewUrl: reviewUrl
        )
    }

    public static func isReviewSupported(source: String) -> Bool {
        let supported: Set<String> = ["番茄", "七猫", "书旗", "svip_书旗", "塔读", "QQ阅读", "svip_QQ阅读"]
        return supported.contains(source)
    }

    public static func decodeEntities(_ text: String) -> String {
        var result = text
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#34;", with: "\"")
            .replacingOccurrences(of: "&apos;", with: "'")
            .replacingOccurrences(of: "&lsquo;", with: "'")
            .replacingOccurrences(of: "&rsquo;", with: "'")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&nbsp;", with: " ")
            .replacingOccurrences(of: "&amp;", with: "&")

        // Decode decimal numeric entities like &#12345;
        if let regex = try? NSRegularExpression(pattern: #"&#(\d+);"#) {
            let ns = result as NSString
            let matches = regex.matches(in: result, range: NSRange(location: 0, length: ns.length))
            for m in matches.reversed() {
                if let code = Int(ns.substring(with: m.range(at: 1))),
                   let scalar = UnicodeScalar(code) {
                    result = (result as NSString).replacingCharacters(in: m.range, with: String(scalar))
                }
            }
        }
        return result
    }

    private static func extractCommentMeta(from html: String) -> (count: Int, url: String?) {
        let pattern = #"<comment[^>]*ident="([^"]*)"[^>]*count="(\d+)"[^>]*/?>"#
        if let m = regexMatches(pattern: pattern, in: html).first, m.count > 2 {
            return (Int(m[2]) ?? 0, decodeEntities(m[1]))
        }
        let altPattern = #"<comment[^>]*count="(\d+)"[^>]*ident="([^"]*)"[^>]*/?>"#
        if let m = regexMatches(pattern: altPattern, in: html).first, m.count > 2 {
            return (Int(m[1]) ?? 0, decodeEntities(m[2]))
        }
        return (0, nil)
    }

    private static func extractGodNoteMeta(from html: String) -> (text: String, url: String?)? {
        let pattern = #"<note\b[^>]*>(?:</note>)?"#
        guard let full = regexMatches(pattern: pattern, in: html).first?.first else {
            return nil
        }
        let ident = extractAttr("ident", from: full)
        let rawText = extractAttr("text", from: full)
        let cleaned = cleanText(decodeEntities(rawText))
        guard !cleaned.isEmpty else { return nil }
        return (cleaned, ident.isEmpty ? nil : decodeEntities(ident))
    }

    private static func extractAttr(_ name: String, from tag: String) -> String {
        let pattern = "\(name)=\"([^\"]*)\""
        return regexMatches(pattern: pattern, in: tag).first?[safe: 1] ?? ""
    }

    private static func cleanText(_ html: String) -> String {
        let stripped = html
            .replacingOccurrences(of: #"<comment\b[^>]*>(?:</comment>)?"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"<note\b[^>]*>(?:</note>)?"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"<[^>]+>"#, with: "", options: .regularExpression)
        return decodeEntities(stripped)
            .replacingOccurrences(of: "\u{3000}", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func regexMatches(pattern: String, in text: String) -> [[String]] {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return []
        }
        let ns = text as NSString
        return regex.matches(in: text, range: NSRange(location: 0, length: ns.length)).map { match in
            (0..<match.numberOfRanges).map { idx in
                let range = match.range(at: idx)
                return range.location != NSNotFound ? ns.substring(with: range) : ""
            }
        }
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}
