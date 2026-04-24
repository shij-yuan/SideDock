import Foundation
import WebKit

@main
enum WebViewConfigurationCompatibilityCheck {
    static func main() {
        let configuration = WebViewCoordinator.makeWebViewConfiguration()
        let secondConfiguration = WebViewCoordinator.makeWebViewConfiguration()

        assertCondition(
            configuration.applicationNameForUserAgent == nil,
            "expected web view configuration to keep the default user agent"
        )

        assertCondition(
            configuration.processPool === secondConfiguration.processPool,
            "expected web view configurations to share a WKProcessPool to avoid one WebContent process per warm tab"
        )

        let developerExtrasEnabled = configuration.preferences.value(forKey: "developerExtrasEnabled") as? Bool
        assertCondition(
            developerExtrasEnabled != true,
            "expected web view configuration to avoid always-on developer extras"
        )

        assertCondition(
            configuration.userContentController.userScripts.contains { script in
                script.source.contains("sidedock-chatgpt-performance-style") &&
                script.source.contains("content-visibility: auto") &&
                script.source.contains("chatgpt.com")
            },
            "expected web view configuration to inject ChatGPT long-conversation rendering optimizations"
        )

        print("web view configuration compatibility test passed")
    }

    private static func assertCondition(_ condition: @autoclosure () -> Bool, _ message: String) {
        guard condition() else {
            fputs("\(message)\n", stderr)
            exit(1)
        }
    }
}
