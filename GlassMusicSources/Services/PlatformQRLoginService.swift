import Foundation
import UIKit
import CoreImage

// MARK: - Native QR Code Login Engine (QQ Music / NetEase / Qishui Douyin)
// References:
// - QQ Music: ylw1997/qqmusic-api (ptqrshow + hash33 ptqrtoken + ptqrlogin)
// - NetEase: Binaryify/NeteaseCloudMusicApi (qrcode/unikey + qrcode/client/login)
// - Qishui/Douyin: guowenye/qishui-api & mygo-music-qishui (sso.douyin.com/get_qrcode + check_qrconnect)

enum QRLoginPollState: Sendable {
    case waiting
    case scannedNeedsConfirm(message: String)
    case expired(message: String)
    case confirmed(cookieHeader: String, nickname: String?)
    case failed(message: String)
}

struct QRCodeChallenge: Sendable {
    let platform: LoginPlatform
    let token: String
    let imageData: Data
    let qrsig: String?
    let hint: String
}

enum PlatformQRLoginService {

    /// Classic QQ `ptlogin2` hash33 algorithm used to compute `ptqrtoken` from `qrsig`.
    nonisolated static func ptqrToken(for qrsig: String) -> Int {
        var e = 0
        for byte in qrsig.utf8 {
            e = e &+ (e << 5) &+ Int(byte)
        }
        return 2_147_483_647 & e
    }

    static func generateQRCodeImageData(from text: String) -> Data? {
        guard let filter = CIFilter(name: "CIQRCodeGenerator") else { return nil }
        filter.setValue(Data(text.utf8), forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        guard let output = filter.outputImage else { return nil }
        let scaled = output.transformed(by: CGAffineTransform(scaleX: 10, y: 10))
        let context = CIContext()
        guard let cgImage = context.createCGImage(scaled, from: scaled.extent) else { return nil }
        return UIImage(cgImage: cgImage).pngData()
    }

    static func supportsNativeQR(_ platform: LoginPlatform) -> Bool {
        switch platform {
        case .qqMusic, .netease: return true
        case .spotify, .youtube, .bilibili, .qishui: return false
        }
    }

    static func fetchChallenge(for platform: LoginPlatform) async -> QRCodeChallenge? {
        switch platform {
        case .qqMusic: return await fetchQQChallenge()
        case .netease: return await fetchNetEaseChallenge()
        case .qishui: return await fetchQishuiChallenge()
        case .spotify, .youtube, .bilibili: return nil
        }
    }

    static func poll(challenge: QRCodeChallenge) async -> QRLoginPollState {
        switch challenge.platform {
        case .qqMusic: return await pollQQ(qrsig: challenge.qrsig ?? challenge.token)
        case .netease: return await pollNetEase(unikey: challenge.token)
        case .qishui: return await pollQishui(token: challenge.token)
        case .spotify, .youtube, .bilibili: return .failed(message: "该平台不支持原生扫码登录")
        }
    }

    // MARK: - QQ Music QR Login (isolated ephemeral session to avoid stale shared qrsig cookies)

    private static func makeIsolatedQQSession() -> URLSession {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.httpShouldSetCookies = false
        cfg.httpCookieAcceptPolicy = .never
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        cfg.timeoutIntervalForRequest = 12
        return URLSession(configuration: cfg, delegate: NoRedirectDelegate(), delegateQueue: nil)
    }

    nonisolated static func parseQQPTUICB(_ body: String) -> (code: String, redirectURL: String?, message: String?, nickname: String?) {
        let pattern = #"ptuiCB\(\s*'([^']*)'\s*,\s*'([^']*)'\s*,\s*'([^']*)'\s*,\s*'([^']*)'\s*,\s*'([^']*)'(?:\s*,\s*'([^']*)')?"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else {
            return ("", nil, nil, nil)
        }
        let range = NSRange(body.startIndex..<body.endIndex, in: body)
        guard let match = regex.firstMatch(in: body, range: range) else {
            return ("", nil, nil, nil)
        }
        func group(_ idx: Int) -> String? {
            guard idx < match.numberOfRanges, let r = Range(match.range(at: idx), in: body) else { return nil }
            let val = String(body[r])
            return val.isEmpty ? nil : val
        }
        return (group(1) ?? "", group(3), group(5), group(6))
    }

    private static func fetchQQChallenge() async -> QRCodeChallenge? {
        let rand = Double.random(in: 0.0001...0.9999)
        guard let url = URL(string: "https://ssl.ptlogin2.qq.com/ptqrshow?appid=716027609&e=2&l=M&s=3&d=72&v=4&t=\(rand)&daid=383&pt_3rd_aid=100497308") else {
            return nil
        }
        var req = URLRequest(url: url)
        req.timeoutInterval = 12
        req.setValue(BilibiliAudioResolver.desktopUA, forHTTPHeaderField: "User-Agent")
        req.setValue("https://xui.ptlogin2.qq.com/", forHTTPHeaderField: "Referer")

        let session = makeIsolatedQQSession()
        defer { session.invalidateAndCancel() }
        guard let (data, resp) = try? await session.data(for: req),
              let http = resp as? HTTPURLResponse,
              (200..<300).contains(http.statusCode),
              !data.isEmpty else {
            return nil
        }
        let cookies = extractCookiePairs(from: http, url: url)
        var qrsig = cookies["qrsig"] ?? ""
        if qrsig.isEmpty, let setCookie = http.value(forHTTPHeaderField: "Set-Cookie") {
            qrsig = extractRegex(pattern: #"qrsig=([^;\s]+)"#, in: setCookie) ?? ""
        }
        guard !qrsig.isEmpty else { return nil }
        return QRCodeChallenge(
            platform: .qqMusic,
            token: qrsig,
            imageData: data,
            qrsig: qrsig,
            hint: "保存二维码后打开手机 QQ 扫一扫相册识别登录"
        )
    }

    private static func pollQQ(qrsig: String) async -> QRLoginPollState {
        guard !qrsig.isEmpty else { return .expired(message: "二维码凭证缺失，请刷新") }
        let token = ptqrToken(for: qrsig)
        let ts = Int(Date().timeIntervalSince1970 * 1000)
        guard let url = URL(string: "https://ssl.ptlogin2.qq.com/ptqrlogin?u1=https%3A%2F%2Fgraph.qq.com%2Foauth2.0%2Flogin_jump&ptqrtoken=\(token)&ptredirect=0&h=1&t=1&g=1&from_ui=1&ptlang=2052&action=0-0-\(ts)&js_ver=20102616&js_type=1&pt_uistyle=40&aid=716027609&daid=383&pt_3rd_aid=100497308") else {
            return .failed(message: "轮询地址无效")
        }
        var req = URLRequest(url: url)
        req.timeoutInterval = 10
        req.setValue(BilibiliAudioResolver.desktopUA, forHTTPHeaderField: "User-Agent")
        req.setValue("https://xui.ptlogin2.qq.com/", forHTTPHeaderField: "Referer")
        req.setValue("qrsig=\(qrsig)", forHTTPHeaderField: "Cookie")

        let session = makeIsolatedQQSession()
        defer { session.invalidateAndCancel() }
        guard let (data, resp) = try? await session.data(for: req),
              let http = resp as? HTTPURLResponse,
              let body = String(data: data, encoding: .utf8) else {
            return .waiting
        }
        let parsed = parseQQPTUICB(body)
        switch parsed.code {
        case "66":
            return .waiting
        case "67":
            return .scannedNeedsConfirm(message: "已扫码，请在手机 QQ 上点击确认登录")
        case "65":
            return .expired(message: "二维码已过期，请点击刷新")
        case "68":
            return .failed(message: "已在手机 QQ 取消授权，请重新扫码")
        case "0":
            var collected: [String: String] = extractCookiePairs(from: http, url: url)
            if let redirectURLString = parsed.redirectURL,
               let redirectURL = URL(string: redirectURLString) {
                let extra = await followQQRedirectCollectCookies(url: redirectURL, seedCookies: collected)
                for (k, v) in extra { collected[k] = v }
            }
            if collected.isEmpty {
                await AppLogger.shared.log(.audio, "QQ QR code=0 but empty cookies; redirect=\(parsed.redirectURL ?? "nil")")
                return .failed(message: "扫码成功但未收到 QQ 凭证，请改用网页登录或 QQ号同步")
            }
            let header = collected.map { "\($0.key)=\($0.value)" }.joined(separator: "; ")
            return .confirmed(cookieHeader: header, nickname: parsed.nickname)
        default:
            if !parsed.code.isEmpty {
                await AppLogger.shared.log(.audio, "QQ ptqrlogin code=\(parsed.code) msg=\(parsed.message ?? "")")
                if let msg = parsed.message, !msg.isEmpty, parsed.code != "66" {
                    return .failed(message: "QQ 登录提示：\(msg)")
                }
            }
            return .waiting
        }
    }

    private static func followQQRedirectCollectCookies(url: URL, seedCookies: [String: String]) async -> [String: String] {
        var collected = seedCookies
        var cookieDomains: [String: String] = [:]
        if let initialHost = url.host?.lowercased() {
            for key in seedCookies.keys {
                cookieDomains[key] = initialHost
            }
        }
        var currentURL: URL? = url
        let session = makeIsolatedQQSession()
        defer { session.invalidateAndCancel() }

        for _ in 0..<6 {
            guard let target = currentURL,
                  let targetScheme = target.scheme?.lowercased(),
                  targetScheme == "https" || targetScheme == "http",
                  let targetHost = target.host?.lowercased() else { break }
            var req = URLRequest(url: target)
            req.timeoutInterval = 10
            req.setValue(BilibiliAudioResolver.desktopUA, forHTTPHeaderField: "User-Agent")
            let scopedPairs = collected.filter { key, _ in
                guard let domain = cookieDomains[key] else { return false }
                let cleanDomain = domain.trimmingCharacters(in: CharacterSet(charactersIn: "."))
                return targetHost == cleanDomain || targetHost.hasSuffix("." + cleanDomain)
            }
            if !scopedPairs.isEmpty {
                req.setValue(scopedPairs.map { "\($0.key)=\($0.value)" }.joined(separator: "; "), forHTTPHeaderField: "Cookie")
            }
            guard let (_, resp) = try? await session.data(for: req),
                  let http = resp as? HTTPURLResponse else {
                break
            }
            if let fields = http.allHeaderFields as? [String: String] {
                for cookie in HTTPCookie.cookies(withResponseHeaderFields: fields, for: target) {
                    collected[cookie.name] = cookie.value
                    cookieDomains[cookie.name] = cookie.domain.isEmpty ? targetHost : cookie.domain.lowercased()
                }
            }
            for (k, v) in extractCookiePairs(from: http, url: target) {
                collected[k] = v
                if cookieDomains[k] == nil {
                    cookieDomains[k] = targetHost
                }
            }
            if (300..<400).contains(http.statusCode),
               let loc = http.value(forHTTPHeaderField: "Location"),
               let nextURL = URL(string: loc, relativeTo: target)?.absoluteURL {
                currentURL = nextURL
            } else {
                break
            }
        }
        return collected
    }

    // MARK: - NetEase Cloud Music QR Login

    private static func fetchNetEaseChallenge() async -> QRCodeChallenge? {
        guard let url = URL(string: "https://music.163.com/api/login/qrcode/unikey?type=1") else { return nil }
        var req = URLRequest(url: url)
        req.timeoutInterval = 10
        req.setValue(BilibiliAudioResolver.desktopUA, forHTTPHeaderField: "User-Agent")
        req.setValue("https://music.163.com/", forHTTPHeaderField: "Referer")

        guard let (data, _) = try? await URLSession.shared.data(for: req),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let unikey = json["unikey"] as? String, !unikey.isEmpty else {
            return nil
        }
        let qrURLString = "https://music.163.com/login?codekey=\(unikey)"
        guard let imageData = generateQRCodeImageData(from: qrURLString) else { return nil }
        return QRCodeChallenge(
            platform: .netease,
            token: unikey,
            imageData: imageData,
            qrsig: nil,
            hint: "保存二维码后打开网易云音乐 App 扫一扫相册识别登录"
        )
    }

    private static func pollNetEase(unikey: String) async -> QRLoginPollState {
        let ts = Int(Date().timeIntervalSince1970 * 1000)
        guard let encodedKey = unikey.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              !encodedKey.isEmpty,
              let url = URL(string: "https://music.163.com/api/login/qrcode/client/login?key=\(encodedKey)&type=1&t=\(ts)") else {
            return .failed(message: "轮询地址无效")
        }
        var req = URLRequest(url: url)
        req.timeoutInterval = 10
        req.setValue(BilibiliAudioResolver.desktopUA, forHTTPHeaderField: "User-Agent")
        req.setValue("https://music.163.com/", forHTTPHeaderField: "Referer")

        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              let http = resp as? HTTPURLResponse,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let code = json["code"] as? Int else {
            return .waiting
        }
        switch code {
        case 800:
            return .expired(message: "二维码已过期，请点击刷新")
        case 801:
            return .waiting
        case 802:
            let nick = (json["nickname"] as? String) ?? ""
            return .scannedNeedsConfirm(message: nick.isEmpty ? "已扫码，请在网易云音乐 App 确认登录" : "已扫码（\(nick)），请在手机确认登录")
        case 803:
            var pairs = extractCookiePairs(from: http, url: url)
            if pairs["MUSIC_U"] == nil, let rawCookie = json["cookie"] as? String {
                for seg in rawCookie.split(separator: ";") {
                    let trimmed = seg.trimmingCharacters(in: .whitespacesAndNewlines)
                    let parts = trimmed.split(separator: "=", maxSplits: 1)
                    if parts.count == 2 {
                        let k = String(parts[0])
                        let v = String(parts[1])
                        if k == "MUSIC_U" || k == "__csrf" || k == "NMTID" {
                            pairs[k] = v
                        }
                    }
                }
            }
            guard pairs["MUSIC_U"] != nil else {
                return .failed(message: "扫码成功但未获取到 MUSIC_U，请尝试网页登录")
            }
            let header = pairs.map { "\($0.key)=\($0.value)" }.joined(separator: "; ")
            return .confirmed(cookieHeader: header, nickname: json["nickname"] as? String)
        default:
            return .waiting
        }
    }

    // MARK: - Qishui / Douyin SSO QR Login

    private static func fetchQishuiChallenge() async -> QRCodeChallenge? {
        guard let url = URL(string: "https://sso.douyin.com/get_qrcode/?service=https%3A%2F%2Fmusic.douyin.com%2Fqishui&need_logo=false&aid=6383") else {
            return nil
        }
        var req = URLRequest(url: url)
        req.timeoutInterval = 10
        req.setValue(BilibiliAudioResolver.desktopUA, forHTTPHeaderField: "User-Agent")
        req.setValue("https://music.douyin.com/", forHTTPHeaderField: "Referer")

        guard let (data, _) = try? await URLSession.shared.data(for: req),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let payload = json["data"] as? [String: Any],
              let token = payload["token"] as? String, !token.isEmpty else {
            return nil
        }

        let imageData: Data?
        if let base64 = payload["qrcode"] as? String, !base64.isEmpty {
            let cleaned = base64.replacingOccurrences(of: #"^data:image/[^;]+;base64,"#, with: "", options: .regularExpression)
            imageData = Data(base64Encoded: cleaned)
        } else if let qrIndexURL = payload["qrcode_index_url"] as? String, !qrIndexURL.isEmpty {
            imageData = generateQRCodeImageData(from: qrIndexURL)
        } else {
            imageData = nil
        }
        guard let finalImage = imageData, !finalImage.isEmpty else { return nil }
        return QRCodeChallenge(
            platform: .qishui,
            token: token,
            imageData: finalImage,
            qrsig: nil,
            hint: "保存二维码后打开抖音或汽水音乐 App 扫一扫相册识别登录"
        )
    }

    private static func pollQishui(token: String) async -> QRLoginPollState {
        guard let encoded = token.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let url = URL(string: "https://sso.douyin.com/check_qrconnect/?service=https%3A%2F%2Fmusic.douyin.com%2Fqishui&token=\(encoded)&aid=6383") else {
            return .failed(message: "轮询地址无效")
        }
        var req = URLRequest(url: url)
        req.timeoutInterval = 10
        req.setValue(BilibiliAudioResolver.desktopUA, forHTTPHeaderField: "User-Agent")
        req.setValue("https://music.douyin.com/", forHTTPHeaderField: "Referer")

        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              let http = resp as? HTTPURLResponse,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let payload = json["data"] as? [String: Any] else {
            return .waiting
        }
        let status = (payload["status"] as? String ?? "").lowercased()
        switch status {
        case "new", "":
            return .waiting
        case "scanned":
            return .scannedNeedsConfirm(message: "已扫码，请在抖音/汽水音乐 App 点击确认登录")
        case "expired":
            return .expired(message: "二维码已过期，请点击刷新")
        case "confirmed":
            var pairs = extractCookiePairs(from: http, url: url)
            if let redirectStr = payload["redirect_url"] as? String, let rURL = URL(string: redirectStr) {
                let extra = await followQQRedirectCollectCookies(url: rURL, seedCookies: pairs)
                for (k, v) in extra { pairs[k] = v }
            }
            if pairs.isEmpty {
                return .failed(message: "抖音接口风控未下发 Cookie，请切换至「网页登录」或手动导入")
            }
            let header = pairs.map { "\($0.key)=\($0.value)" }.joined(separator: "; ")
            return .confirmed(cookieHeader: header, nickname: nil)
        default:
            if let err = payload["description"] as? String, !err.isEmpty {
                return .failed(message: err)
            }
            return .waiting
        }
    }

    // MARK: - Helpers

    private static func extractCookiePairs(from http: HTTPURLResponse, url: URL) -> [String: String] {
        var result: [String: String] = [:]
        let headers = http.allHeaderFields.reduce(into: [String: String]()) { acc, pair in
            if let k = pair.key as? String, let v = pair.value as? String {
                acc[k] = v
            }
        }
        for c in HTTPCookie.cookies(withResponseHeaderFields: headers, for: url) where !c.value.isEmpty {
            result[c.name] = c.value
        }
        return result
    }

    private static func extractRegex(pattern: String, in text: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let match = regex.firstMatch(in: text, range: range), match.numberOfRanges > 1,
              let capture = Range(match.range(at: 1), in: text) else {
            return nil
        }
        return String(text[capture])
    }
}

private final class NoRedirectDelegate: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}
