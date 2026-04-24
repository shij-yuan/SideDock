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
    private var popupCloseObservers: [ObjectIdentifier: NSObjectProtocol] = [:]
    private var webViewStorage: WKWebView?
    private var observationCancellables: Set<AnyCancellable> = []
    private static let sharedProcessPool = WKProcessPool()

    var webView: WKWebView {
        if let existing = webViewStorage {
            return existing
        }

        let wv = WKWebView(frame: .zero, configuration: Self.makeWebViewConfiguration())
        wv.navigationDelegate = self
        wv.uiDelegate = self
        wv.allowsBackForwardNavigationGestures = true
        wv.allowsMagnification = true

        setupKVO(for: wv)
        webViewStorage = wv
        return wv
    }

    var hasActiveWebView: Bool {
        webViewStorage != nil
    }

    override init() {
        super.init()
    }

    deinit {
        closePopupWindows()
        observationCancellables.removeAll()
        if let webViewStorage {
            webViewStorage.stopLoading()
            webViewStorage.navigationDelegate = nil
            webViewStorage.uiDelegate = nil
        }
    }

    static func makeWebViewConfiguration() -> WKWebViewConfiguration {
        let config = WKWebViewConfiguration()
        config.processPool = sharedProcessPool
        config.websiteDataStore = .default()

        let prefs = WKWebpagePreferences()
        prefs.allowsContentJavaScript = true
        config.defaultWebpagePreferences = prefs
        config.mediaTypesRequiringUserActionForPlayback = []
        config.allowsAirPlayForMediaPlayback = true
        config.userContentController.addUserScript(makeChatGPTPerformanceUserScript())

#if DEBUG
        config.preferences.setValue(true, forKey: "developerExtrasEnabled")
#endif

        return config
    }

    private static func makeChatGPTPerformanceUserScript() -> WKUserScript {
        let source = """
        (() => {
            const host = window.location.hostname;
            if (host !== "chatgpt.com" && !host.endsWith(".chatgpt.com") && host !== "chat.openai.com") {
                return;
            }

            const styleId = "sidedock-chatgpt-performance-style";
            if (document.getElementById(styleId)) {
                return;
            }

            const style = document.createElement("style");
            style.id = styleId;
            style.textContent = `
                :where(
                    main article,
                    main [data-testid^="conversation-turn"],
                    main [data-message-author-role],
                    main [class*="group/conversation-turn"]
                ) {
                    content-visibility: auto !important;
                    contain-intrinsic-size: 320px !important;
                }

                :where(main pre, main table) {
                    contain: paint !important;
                }

                :where(
                    nav a[href^="/c/"],
                    aside a[href^="/c/"],
                    [data-testid="history-item"]
                ) {
                    content-visibility: auto !important;
                    contain-intrinsic-size: 44px !important;
                }
            `;

            (document.head || document.documentElement).appendChild(style);
        })();
        """

        return WKUserScript(
            source: source,
            injectionTime: .atDocumentEnd,
            forMainFrameOnly: true
        )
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

    func reduceBackgroundActivity() {
        guard let webViewStorage else { return }
        webViewStorage.stopLoading()
        if #available(macOS 12.0, *) {
            webViewStorage.pauseAllMediaPlayback(completionHandler: nil)
        }
    }

    func captureSnapshot(completion: @escaping (NSImage?) -> Void) {
        guard let webViewStorage,
              !webViewStorage.bounds.isEmpty,
              webViewStorage.window?.isVisible == true
        else {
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

    func prepareForSleep() {
        closePopupWindows()

        observationCancellables.removeAll()
        if let webViewStorage {
            webViewStorage.stopLoading()
            if #available(macOS 12.0, *) {
                webViewStorage.pauseAllMediaPlayback(completionHandler: nil)
            }
            webViewStorage.navigationDelegate = nil
            webViewStorage.uiDelegate = nil
        }
        webViewStorage = nil

        isLoading = false
        canGoBack = false
        canGoForward = false
    }

    private func closePopupWindows() {
        let windows = popupWindows
        popupWindows.removeAll()

        let observers = Array(popupCloseObservers.values)
        popupCloseObservers.removeAll()
        observers.forEach { NotificationCenter.default.removeObserver($0) }

        windows.forEach { $0.close() }
    }

    private func trackPopupWindow(_ window: NSWindow) {
        let windowID = ObjectIdentifier(window)
        let observer = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification,
            object: window,
            queue: .main
        ) { [weak self] note in
            guard let window = note.object as? NSWindow else { return }
            self?.removePopupWindow(window)
        }
        popupCloseObservers[windowID] = observer
    }

    private func removePopupWindow(_ window: NSWindow) {
        popupWindows.removeAll { $0 === window }
        let windowID = ObjectIdentifier(window)
        if let observer = popupCloseObservers.removeValue(forKey: windowID) {
            NotificationCenter.default.removeObserver(observer)
        }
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
            self?.onPageReady?()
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
        trackPopupWindow(window)

        return popupView
    }

    func webViewDidClose(_ webView: WKWebView) {
        guard let window = webView.window else { return }
        window.close()
        removePopupWindow(window)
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
