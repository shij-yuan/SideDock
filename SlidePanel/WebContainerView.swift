import SwiftUI
import WebKit

struct WebContainerView: NSViewRepresentable {
    let coordinator: WebViewCoordinator

    func makeNSView(context: Context) -> WKWebView {
        coordinator.webView
    }

    func updateNSView(_ nsView: WKWebView, context: Context) {}
}
