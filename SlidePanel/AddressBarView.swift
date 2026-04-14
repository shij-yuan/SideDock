import AppKit
import SwiftUI
import Combine

enum AddressInputResolver {
    static func resolve(_ rawInput: String) -> String? {
        var input = rawInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !input.isEmpty else { return nil }

        if !input.hasPrefix("http://") && !input.hasPrefix("https://") {
            if input.contains(".") && !input.contains(" ") {
                input = "https://" + input
            } else {
                let query = input.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? input
                input = "https://www.google.com/search?q=\(query)"
            }
        }

        return URL(string: input) == nil ? nil : input
    }
}

struct CompactAddressBar: View {
    @EnvironmentObject var appState: AppState
    @ObservedObject var webCoordinator: WebViewCoordinator
    @State private var urlText: String = ""
    @State private var isEditing = false

    var body: some View {
        HStack(spacing: 4) {
            navButtons
            urlField
            actionButtons
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 3)
        .background(Color(nsColor: .windowBackgroundColor))
        .onReceive(webCoordinator.$currentURL.removeDuplicates()) { u in
            if !isEditing { urlText = u }
        }
    }

    // MARK: - Navigation Buttons

    private var navButtons: some View {
        HStack(spacing: 1) {
            BarBtn(icon: "chevron.left", disabled: !webCoordinator.canGoBack) {
                webCoordinator.goBack()
            }
            BarBtn(icon: "chevron.right", disabled: !webCoordinator.canGoForward) {
                webCoordinator.goForward()
            }
            BarBtn(icon: webCoordinator.isLoading ? "xmark" : "arrow.clockwise") {
                webCoordinator.isLoading ? webCoordinator.stopLoading() : webCoordinator.reload()
            }
        }
    }

    // MARK: - URL Field

    private var urlField: some View {
        TextField("URL or search…", text: $urlText, onEditingChanged: { isEditing = $0 }, onCommit: navigate)
            .textFieldStyle(.plain)
            .font(.system(size: 11))
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(
                RoundedRectangle(cornerRadius: 4)
                    .fill(Color(nsColor: .textBackgroundColor))
            )
    }

    // MARK: - Action Buttons

    private var actionButtons: some View {
        HStack(spacing: 1) {
            BarBtn(icon: "safari", tip: "Open in browser") {
                guard let url = URL(string: webCoordinator.currentURL) else { return }
                NSWorkspace.shared.open(url)
            }
        }
    }

    // MARK: - Navigate

    private func navigate() {
        guard let input = AddressInputResolver.resolve(urlText),
              let url = URL(string: input)
        else { return }
        webCoordinator.load(url: url)
        appState.syncCurrentPage(url: input)
        isEditing = false
    }
}

// MARK: - Tiny bar button

private struct BarBtn: View {
    let icon: String
    var tip: String = ""
    var disabled: Bool = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 10, weight: .medium))
                .frame(width: 22, height: 22)
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .foregroundColor(.secondary)
        .opacity(disabled ? 0.3 : 1)
        .help(tip)
    }
}
