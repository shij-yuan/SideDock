import AppKit
import WebKit
import Combine

final class WebViewCoordinator: NSObject, ObservableObject {
    @Published var currentURL: String = ""
    @Published var pageTitle: String = ""
    @Published var isLoading: Bool = false
    @Published var canGoBack: Bool = false
    @Published var canGoForward: Bool = false

    var onPageReady: (() -> Void)?
    var onPageFailed: (() -> Void)?

    private var popupWindows: [NSWindow] = []
    private var webViewStorage: WKWebView?
    private var observationCancellables: Set<AnyCancellable> = []
    private var isPageMuted = false

    var webView: WKWebView {
        if let existing = webViewStorage {
            return existing
        }

        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        config.preferences.setValue(true, forKey: "developerExtrasEnabled")
        config.applicationNameForUserAgent = Self.applicationUserAgentToken

        let prefs = WKWebpagePreferences()
        prefs.allowsContentJavaScript = true
        config.defaultWebpagePreferences = prefs
        config.mediaTypesRequiringUserActionForPlayback = []
        config.allowsAirPlayForMediaPlayback = true

        let wv = WKWebView(frame: .zero, configuration: config)
        wv.navigationDelegate = self
        wv.uiDelegate = self
        wv.allowsBackForwardNavigationGestures = true
        wv.allowsMagnification = true

        setupKVO(for: wv)
        if isPageMuted {
            applyMutedState(to: wv)
        }
        webViewStorage = wv
        return wv
    }

    var hasActiveWebView: Bool {
        webViewStorage != nil
    }

    private static let applicationUserAgentToken = "SideDock/1.0"

    override init() {
        super.init()
    }

    // MARK: - KVO Bindings

    private func setupKVO(for webView: WKWebView) {
        observationCancellables.removeAll()

        webView.publisher(for: \.url)
            .compactMap { $0?.absoluteString }
            .receive(on: RunLoop.main)
            .sink { [weak self] in
                self?.currentURL = $0
            }
            .store(in: &observationCancellables)

        webView.publisher(for: \.title)
            .compactMap { $0 }
            .receive(on: RunLoop.main)
            .sink { [weak self] in
                self?.pageTitle = $0
            }
            .store(in: &observationCancellables)

        webView.publisher(for: \.isLoading)
            .receive(on: RunLoop.main)
            .sink { [weak self] in
                self?.isLoading = $0
            }
            .store(in: &observationCancellables)

        webView.publisher(for: \.canGoBack)
            .receive(on: RunLoop.main)
            .sink { [weak self] in
                self?.canGoBack = $0
            }
            .store(in: &observationCancellables)

        webView.publisher(for: \.canGoForward)
            .receive(on: RunLoop.main)
            .sink { [weak self] in
                self?.canGoForward = $0
            }
            .store(in: &observationCancellables)
    }

    // MARK: - Navigation

    func load(url: URL) {
        webView.load(URLRequest(url: url))
    }

    func goBack() { webViewStorage?.goBack() }
    func goForward() { webViewStorage?.goForward() }

    func reload() {
        guard let webViewStorage else { return }
        if webViewStorage.url != nil {
            webViewStorage.reload()
        } else if let url = URL(string: currentURL), !currentURL.isEmpty {
            webViewStorage.load(URLRequest(url: url))
        }
    }

    func stopLoading() { webViewStorage?.stopLoading() }

    func captureSnapshot(completion: @escaping (NSImage?) -> Void) {
        guard let webViewStorage, !webViewStorage.bounds.isEmpty else {
            completion(nil)
            return
        }

        let configuration = WKSnapshotConfiguration()
        configuration.afterScreenUpdates = false
        configuration.rect = webViewStorage.bounds

        webViewStorage.takeSnapshot(with: configuration) { image, _ in
            completion(image)
        }
    }

    func setPageMuted(_ muted: Bool) {
        isPageMuted = muted
        guard let webViewStorage else { return }
        applyMutedState(to: webViewStorage)
    }

    func prepareForSleep() {
        popupWindows.forEach { $0.close() }
        popupWindows.removeAll()

        observationCancellables.removeAll()
        if let webViewStorage {
            webViewStorage.stopLoading()
            webViewStorage.navigationDelegate = nil
            webViewStorage.uiDelegate = nil
        }
        webViewStorage = nil

        isLoading = false
        canGoBack = false
        canGoForward = false
    }

    private func applyMutedState(to webView: WKWebView) {
        let mutedValue = isPageMuted ? "true" : "false"
        let script = """
        (() => {
            window.__sideDockMuted = \(mutedValue);

            const syncMutedState = () => {
                const muted = !!window.__sideDockMuted;
                document.querySelectorAll('audio, video').forEach((element) => {
                    element.muted = muted;
                    element.defaultMuted = muted;
                    if (muted) {
                        element.setAttribute('muted', '');
                    } else {
                        element.removeAttribute('muted');
                    }
                });
            };

            const queueMutedStateSync = () => {
                if (window.__sideDockMuteSyncQueued) {
                    return;
                }

                window.__sideDockMuteSyncQueued = true;
                requestAnimationFrame(() => {
                    window.__sideDockMuteSyncQueued = false;
                    syncMutedState();
                });
            };

            const applyMutedStateToElement = (element) => {
                if (!(element instanceof HTMLMediaElement)) {
                    return;
                }

                const muted = !!window.__sideDockMuted;
                element.muted = muted;
                element.defaultMuted = muted;
                if (muted) {
                    element.setAttribute('muted', '');
                } else {
                    element.removeAttribute('muted');
                }
            };

            if (!window.__sideDockSyncMediaMute) {
                window.__sideDockSyncMediaMute = syncMutedState;
                window.__sideDockQueueMediaSync = queueMutedStateSync;
                window.__sideDockMuteObserver = new MutationObserver(() => {
                    window.__sideDockQueueMediaSync();
                });

                if (document.documentElement) {
                    window.__sideDockMuteObserver.observe(document.documentElement, {
                        childList: true,
                        subtree: true
                    });
                }

                window.addEventListener('play', (event) => {
                    applyMutedStateToElement(event.target);
                }, true);

                window.addEventListener('loadedmetadata', (event) => {
                    applyMutedStateToElement(event.target);
                }, true);
            }

            window.__sideDockQueueMediaSync();
        })();
        """

        webView.evaluateJavaScript(script, completionHandler: nil)
    }
}

// MARK: - WKNavigationDelegate

extension WebViewCoordinator: WKNavigationDelegate {

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
    ) {
        guard let url = navigationAction.request.url else {
            decisionHandler(.allow)
            return
        }

        if let scheme = url.scheme, !["http", "https", "about", "blob"].contains(scheme) {
            NSWorkspace.shared.open(url)
            decisionHandler(.cancel)
            return
        }

        let crossDomain: Bool = {
            guard let currentHost = webView.url?.host, let targetHost = url.host else { return false }
            return !Self.isSameSite(currentHost, targetHost)
        }()

        // target=_blank: cross-domain → default browser, same-domain → load in webview
        if navigationAction.targetFrame == nil {
            if crossDomain {
                NSWorkspace.shared.open(url)
            } else {
                webView.load(URLRequest(url: url))
            }
            decisionHandler(.cancel)
            return
        }

        // Only intercept user-clicked cross-domain links;
        // allow automatic redirects (auth/OAuth flows) to stay in webview
        if crossDomain && navigationAction.navigationType == .linkActivated {
            NSWorkspace.shared.open(url)
            decisionHandler(.cancel)
            return
        }

        decisionHandler(.allow)
    }

    private static func isSameSite(_ host1: String, _ host2: String) -> Bool {
        if host1 == host2 { return true }
        return host1.hasSuffix(".\(host2)") || host2.hasSuffix(".\(host1)")
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        DispatchQueue.main.async { [weak self] in
            self?.currentURL = webView.url?.absoluteString ?? ""
            if let self {
                self.applyMutedState(to: webView)
                self.onPageReady?()
            }
        }
    }

    func webView(
        _ webView: WKWebView,
        didFail navigation: WKNavigation!,
        withError error: Error
    ) {
        DispatchQueue.main.async { [weak self] in
            self?.onPageFailed?()
        }
    }

    func webView(
        _ webView: WKWebView,
        didFailProvisionalNavigation navigation: WKNavigation!,
        withError error: Error
    ) {
        DispatchQueue.main.async { [weak self] in
            self?.onPageFailed?()
        }
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        DispatchQueue.main.async { [weak self] in
            self?.onPageFailed?()
        }
    }
}

// MARK: - WKUIDelegate

extension WebViewCoordinator: WKUIDelegate {

    func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        configuration.applicationNameForUserAgent = Self.applicationUserAgentToken
        let popupView = WKWebView(frame: .zero, configuration: configuration)
        popupView.uiDelegate = self

        let w = (windowFeatures.width as? CGFloat) ?? 520
        let h = (windowFeatures.height as? CGFloat) ?? 640

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: w, height: h),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.contentView = popupView
        window.title = navigationAction.request.url?.host ?? "Popup"
        window.center()
        window.level = .floating
        window.isReleasedWhenClosed = false
        window.makeKeyAndOrderFront(nil)

        popupWindows.append(window)

        NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification,
            object: window,
            queue: .main
        ) { [weak self] note in
            guard let w = note.object as? NSWindow else { return }
            self?.popupWindows.removeAll { $0 === w }
        }

        return popupView
    }

    func webViewDidClose(_ webView: WKWebView) {
        guard let window = webView.window else { return }
        window.close()
        popupWindows.removeAll { $0 === window }
    }

    func webView(
        _ webView: WKWebView,
        runJavaScriptAlertPanelWithMessage message: String,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping () -> Void
    ) {
        let alert = NSAlert()
        alert.messageText = message
        alert.addButton(withTitle: "OK")
        alert.runModal()
        completionHandler()
    }

    func webView(
        _ webView: WKWebView,
        runJavaScriptConfirmPanelWithMessage message: String,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping (Bool) -> Void
    ) {
        let alert = NSAlert()
        alert.messageText = message
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Cancel")
        completionHandler(alert.runModal() == .alertFirstButtonReturn)
    }

    func webView(
        _ webView: WKWebView,
        runJavaScriptTextInputPanelWithPrompt prompt: String,
        defaultText: String?,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping (String?) -> Void
    ) {
        let alert = NSAlert()
        alert.messageText = prompt
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        field.stringValue = defaultText ?? ""
        alert.accessoryView = field
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Cancel")
        let response = alert.runModal()
        completionHandler(response == .alertFirstButtonReturn ? field.stringValue : nil)
    }
}
