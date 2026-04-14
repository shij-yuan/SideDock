import SwiftUI
import WebKit

struct WebContainerView: NSViewRepresentable {
    let coordinator: WebViewCoordinator
    var isVisible: Bool = true

    func makeNSView(context: Context) -> WKWebView {
        let webView = coordinator.webView
        updateVisibility(for: webView)
        return webView
    }

    func updateNSView(_ nsView: WKWebView, context: Context) {
        updateVisibility(for: nsView)
    }

    private func updateVisibility(for webView: WKWebView) {
        webView.isHidden = !isVisible
        webView.alphaValue = isVisible ? 1 : 0
    }
}
