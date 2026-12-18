import CoreImage
import CoreImage.CIFilterBuiltins
import SwiftUI
import UIKit
import WebKit

// MARK: - Embedded Quark QR + WebView Login Helpers

enum QuarkQRCodeRenderer {
    private static let ciContext = CIContext()

    static func makeQRCodeImage(from text: String, size: CGFloat = 240) -> UIImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let outputImage = filter.outputImage else { return nil }
        let scale = max(4.0, floor(size / max(1.0, outputImage.extent.width)))
        let scaled = outputImage.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        guard let cgImage = ciContext.createCGImage(scaled, from: scaled.extent) else { return nil }
        let rawQR = UIImage(cgImage: cgImage)

        let pad: CGFloat = 24
        let totalSize = CGSize(width: rawQR.size.width + pad * 2, height: rawQR.size.height + pad * 2)
        let renderer = UIGraphicsImageRenderer(size: totalSize)
        return renderer.image { ctx in
            UIColor.white.setFill()
            ctx.fill(CGRect(origin: .zero, size: totalSize))
            rawQR.draw(at: CGPoint(x: pad, y: pad))
        }
    }
}

@MainActor
final class QuarkPhotoSaver: NSObject {
    private var completion: ((Error?) -> Void)?

    func save(_ image: UIImage, completion: @escaping (Error?) -> Void) {
        self.completion = completion
        UIImageWriteToSavedPhotosAlbum(image, self, #selector(handleSave(_:didFinishWithError:contextInfo:)), nil)
    }

    @objc private func handleSave(
        _ image: UIImage,
        didFinishWithError error: Error?,
        contextInfo: UnsafeMutableRawPointer?
    ) {
        let cb = completion
        completion = nil
        cb?(error)
    }
}

@MainActor
struct QuarkLoginWebContainer: UIViewRepresentable {
    let url: URL
    let reloadTrigger: Int
    let preferDesktopMode: Bool
    let onPageFinished: () -> Void

    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        var lastReloadTrigger: Int = 0
        var lastDesktopMode: Bool = false
        var onPageFinished: () -> Void

        init(onPageFinished: @escaping () -> Void) {
            self.onPageFinished = onPageFinished
        }

        func webView(
            _ webView: WKWebView,
            createWebViewWith configuration: WKWebViewConfiguration,
            for navigationAction: WKNavigationAction,
            windowFeatures: WKWindowFeatures
        ) -> WKWebView? {
            if navigationAction.targetFrame == nil {
                webView.load(navigationAction.request)
            }
            return nil
        }

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction
        ) async -> WKNavigationActionPolicy {
            guard let targetURL = navigationAction.request.url,
                  let scheme = targetURL.scheme?.lowercased() else {
                return .allow
            }
            if scheme == "http" || scheme == "https" || scheme == "about" || scheme == "blob" || scheme == "data" {
                return .allow
            }
            _ = await UIApplication.shared.open(targetURL)
            return .cancel
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            onPageFinished()
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(onPageFinished: onPageFinished)
    }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        config.defaultWebpagePreferences.preferredContentMode = preferDesktopMode ? .desktop : .mobile
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        webView.uiDelegate = context.coordinator
        context.coordinator.lastDesktopMode = preferDesktopMode
        applyUserAgent(to: webView, desktop: preferDesktopMode)
        webView.allowsBackForwardNavigationGestures = true
        webView.load(URLRequest(url: url))
        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {
        context.coordinator.onPageFinished = onPageFinished
        if context.coordinator.lastDesktopMode != preferDesktopMode {
            context.coordinator.lastDesktopMode = preferDesktopMode
            uiView.configuration.defaultWebpagePreferences.preferredContentMode = preferDesktopMode ? .desktop : .mobile
            applyUserAgent(to: uiView, desktop: preferDesktopMode)
            uiView.reload()
            return
        }
        if context.coordinator.lastReloadTrigger != reloadTrigger {
            context.coordinator.lastReloadTrigger = reloadTrigger
            uiView.reload()
        }
    }

    private func applyUserAgent(to webView: WKWebView, desktop: Bool) {
        if desktop {
            webView.customUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.6 Safari/605.1.15"
        } else {
            webView.customUserAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1"
        }
    }
}
