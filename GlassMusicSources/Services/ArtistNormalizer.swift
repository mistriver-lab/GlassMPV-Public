import Foundation

// MARK: - Artist Name Normalization & Search Query Sanitization

/// Normalizes mixed Chinese/English artist names (e.g. "Jay Chou" -> "周杰伦",
/// "Stefanie Sun" -> "孙燕姿") and unifies multi-artist separators to " / ".
enum ArtistNormalizer {
    private static let aliasMap: [String: String] = [
        "jay chou": "周杰伦",
        "stefanie sun": "孙燕姿",
        "yanzi sun": "孙燕姿",
        "sun yanzi": "孙燕姿",
        "eason chan": "陈奕迅",
        "g.e.m.": "邓紫棋",
        "g.e.m. tang": "邓紫棋",
        "gem tang": "邓紫棋",
        "jj lin": "林俊杰",
        "jolin tsai": "蔡依林",
        "mayday": "五月天",
        "faye wong": "王菲",
        "jacky cheung": "张学友",
        "andy lau": "刘德华",
        "aaron kwok": "郭富城",
        "leon lai": "黎明",
        "eric chou": "周兴哲",
        "ronghao li": "李荣浩",
        "li ronghao": "李荣浩",
        "joker xue": "薛之谦",
        "xue zhiqian": "薛之谦",
        "mao buyi": "毛不易",
        "wang leehom": "王力宏",
        "leehom wang": "王力宏",
        "david tao": "陶喆",
        "khalil fong": "方大同",
        "hebe tien": "田馥甄",
        "yoga lin": "林宥嘉",
        "fish leong": "梁静茹",
        "karen mok": "莫文蔚",
        "rainie yang": "杨丞琳",
        "cyndi wang": "王心凌",
        "angela zhang": "张韶涵",
        "angela chang": "张韶涵",
        "landy wen": "温岚",
        "sodagreen": "苏打绿",
        "oaeen": "鱼丁糸",
        "accusefive": "告五人",
        "no party for cao dong": "草东没有派对",
        "vae xu": "许嵩",
        "xu song": "许嵩",
        "fei xu": "许飞",
        "xu fei": "许飞",
        "silence wang": "汪苏泷",
        "wang sulong": "汪苏泷",
        "zhou shen": "周深",
        "charlie zhou": "周深",
        "hua chenyu": "华晨宇",
        "tanya chua": "蔡健雅",
        "penny tai": "戴佩妮",
        "wakin chau": "周华健",
        "jonathan lee": "李宗盛",
        "lo ta-yu": "罗大佑",
        "wu bai": "伍佰",
        "wu bai & china blue": "伍佰",
        "leslie cheung": "张国荣",
        "anita mui": "梅艳芳",
        "teresa teng": "邓丽君",
        "rene liu": "刘若英",
        "sandy lam": "林忆莲",
        "coco lee": "李玟",
        "a-mei": "张惠妹",
        "a-mei chang": "张惠妹",
        "jam hsiao": "萧敬腾",
        "wei bird": "韦礼安",
        "crowd lu": "卢广仲",
        "cheer chen": "陈绮贞",
        "deserts chang": "张悬",
        "lala hsu": "徐佳莹",
        "eve ai": "艾怡良",
        "namewee": "黄明志",
        "mc hotdog": "MC HotDog 热狗",
        "mj116": "顽童MJ116",
        "higher brothers": "Higher Brothers",
        "lay": "张艺兴",
        "lay zhang": "张艺兴",
        "jackson wang": "王嘉尔",
        "henry lau": "刘宪华",
        "kris wu": "吴亦凡",
        "tfboys": "TFBOYS",
        "deng ziqi": "邓紫棋",
        "pu shu": "朴树",
        "xu wei": "许巍",
        "zhao lei": "赵雷",
        "li jian": "李健",
        "wang feng": "汪峰",
        "zhang jie": "张杰",
        "jason zhang": "张杰",
        "jane zhang": "张靓颖",
        "tan weiwei": "谭维维",
        "chris lee": "李宇春",
        "bibi zhou": "周笔畅",
        "f.i.r.": "F.I.R. 飞儿乐团",
        "s.h.e": "S.H.E",
        "twins": "Twins",
        "joey yung": "容祖儿",
        "miriam yeung": "杨千嬅",
        "hins cheung": "张敬轩",
        "hacken lee": "李克勤",
        "alan tam": "谭咏麟",
        "leo ku": "古巨基",
        "gem": "邓紫棋",
        "hu yanbin": "胡彦斌",
        "tiger hu": "胡彦斌",
        "kenji wu": "吴克群",
        "will pan": "潘玮柏",
        "show lo": "罗志祥",
        "gary chaw": "曹格",
        "tank": "Tank 吕建忠",
        "by2": "BY2",
        "yisa yu": "郁可唯",
        "tia ray": "袁娅维",
        "shan yichun": "单依纯",
        "yu jia": "郁可唯",
        "feng timo": "冯提莫",
        "a qiao": "阿悄",
        "aqiao": "阿悄",
        "ben xi": "本兮",
        "benxi": "本兮",
        "xu liang": "徐良",
        "xuliang": "徐良",
        "ada zhuang": "庄心妍",
        "zhuang xinyan": "庄心妍",
        "wang lin": "王麟",
        "xiaofengfeng": "小峰峰",
    ]

    /// Splits a raw multi-artist string into normalized, deduplicated individual artist names.
    static func splitArtists(_ raw: String) -> [String] {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != "未知艺人" else { return [] }

        // Keep known band names containing "&" intact before splitting.
        let loweredWhole = trimmed.lowercased()
        if let mapped = aliasMap[loweredWhole] {
            return [mapped]
        }

        var normalized = trimmed
        let delimiterPatterns = [
            " / ", "/", "、", "，", ", ", ",", " & ", " feat. ", " feat ", " ft. ", " ft ", " Feat. ", " FT. ", " x ", " X "
        ]
        for delim in delimiterPatterns {
            normalized = normalized.replacingOccurrences(of: delim, with: "|")
        }

        var seen = Set<String>()
        var result: [String] = []
        for piece in normalized.split(separator: "|") {
            let cleaned = normalizeSingle(String(piece))
            guard !cleaned.isEmpty else { continue }
            let dedupKey = cleaned.lowercased()
            if seen.insert(dedupKey).inserted {
                result.append(cleaned)
            }
        }
        return result
    }

    /// Extracts featured/collaborating artist names embedded in a track title,
    /// e.g. "Despacito (Mandarin Version) [feat. JJ Lin]" -> ["林俊杰"],
    /// "千里之外 (feat. 費玉清)" -> ["费玉清"].
    static func extractFeaturedArtists(from title: String) -> [String] {
        let pattern = #"[\(\[（【]\s*(?:feat\.?|ft\.?|featuring|with)\s+([^\)\]）】]+)[\)\]）】]"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return []
        }
        let nsTitle = title as NSString
        let matches = regex.matches(in: title, range: NSRange(location: 0, length: nsTitle.length))
        var result: [String] = []
        var seen = Set<String>()
        for match in matches {
            guard match.numberOfRanges >= 2 else { continue }
            let rawSegment = nsTitle.substring(with: match.range(at: 1))
            for name in splitArtists(rawSegment) {
                let key = name.lowercased()
                if !key.isEmpty, seen.insert(key).inserted {
                    result.append(name)
                }
            }
        }
        return result
    }

    /// Combines primary `artist` field and any featured artists embedded in `title`, deduplicated in order.
    static func combinedArtists(artist: String, title: String) -> [String] {
        var result = splitArtists(artist)
        var seen = Set(result.map { $0.lowercased() })
        for featured in extractFeaturedArtists(from: title) {
            let key = featured.lowercased()
            if seen.insert(key).inserted {
                result.append(featured)
            }
        }
        return result
    }

    /// Normalizes a full artist string together with any featured artists in the track title using " / ".
    static func normalize(artist: String, title: String) -> String {
        let parts = combinedArtists(artist: artist, title: title)
        guard !parts.isEmpty else {
            return artist.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return parts.joined(separator: " / ")
    }

    /// Normalizes a full artist string (potentially multi-artist) into canonical display form using " / ".
    static func normalize(_ raw: String) -> String {
        let parts = splitArtists(raw)
        guard !parts.isEmpty else {
            return raw.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return parts.joined(separator: " / ")
    }

    /// Converts Traditional Chinese characters to Simplified Chinese using Foundation's native ICU transform.
    static func toSimplifiedChinese(_ text: String) -> String {
        guard !text.isEmpty else { return text }
        let mutable = NSMutableString(string: text)
        CFStringTransform(mutable, nil, "Traditional-Simplified" as CFString, false)
        return mutable as String
    }

    /// Normalizes a single artist name: maps known English aliases to Chinese and trims redundant parenthetical English.
    static func normalizeSingle(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return "" }

        if let mapped = aliasMap[s.lowercased()] {
            return mapped
        }

        // Handle patterns like "周杰伦 (Jay Chou)" or "Jay Chou (周杰伦)"
        if let openParen = s.firstIndex(of: "("), let closeParen = s.lastIndex(of: ")"), closeParen > openParen {
            let before = String(s[..<openParen]).trimmingCharacters(in: .whitespacesAndNewlines)
            let inside = String(s[s.index(after: openParen)..<closeParen]).trimmingCharacters(in: .whitespacesAndNewlines)
            if containsChinese(before) && !containsChinese(inside) {
                s = before
            } else if containsChinese(inside) && !containsChinese(before) {
                s = inside
            }
        }

        if let mapped = aliasMap[s.lowercased()] {
            return mapped
        }
        if containsChinese(s) {
            s = toSimplifiedChinese(s)
        }
        return s
    }

    /// Extracts the primary (first) artist name for cleaner audio matching queries.
    static func primaryArtist(from raw: String) -> String {
        splitArtists(raw).first ?? raw.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Cleans a track title for audio search queries (strips extraneous "(feat. ...)" / "(Remastered)" noise
    /// while preserving intentional keywords like "Live" or "伴奏" if the track title genuinely asks for them).
    static func cleanTitleForSearch(_ title: String) -> String {
        var s = title.trimmingCharacters(in: .whitespacesAndNewlines)
        // Remove "(feat. ...)" or "[feat. ...]" suffixes that pollute Bilibili/NetEase searches
        let patterns = [
            #"\s*[\(\[（【](?:feat\.?|ft\.?|with|remaster(?:ed)?|deluxe|bonus track|album version|radio edit)[^\)\]）】]*[\)\]）】]"#,
            #"\s*-\s*(?:remaster(?:ed)?|single version|album version).*$"#
        ]
        for pattern in patterns {
            s = s.replacingOccurrences(of: pattern, with: "", options: [.regularExpression, .caseInsensitive])
        }
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Builds a clean, high-hit-rate search query for audio resolvers: "<cleanTitle> <primaryArtist>".
    static func audioSearchQuery(title: String, artist: String) -> String {
        let cleanTitle = toSimplifiedChinese(cleanTitleForSearch(title))
        let primary = primaryArtist(from: artist)
        if primary.isEmpty || primary == "未知艺人" {
            return cleanTitle
        }
        return "\(cleanTitle) \(primary)"
    }

    private static func containsChinese(_ text: String) -> Bool {
        text.unicodeScalars.contains { scalar in
            (0x4E00...0x9FFF).contains(scalar.value)
        }
    }
}
