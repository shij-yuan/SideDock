import AppKit
import SwiftUI
import WebKit

// MARK: - Hotkey Recording Coordinator

final class HotkeyRecordingCoordinator: ObservableObject {
    @Published var isRecording = false
    private var monitor: Any?

    func startRecording(appState: AppState) {
        HotkeyManager.current?.unregister()
        isRecording = true
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self, weak appState] event in
            guard let self = self else { return event }

            if event.keyCode == 53 {
                self.stopRecording()
                return nil
            }

            let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            let hasRequiredMod = mods.contains(.command) || mods.contains(.control) || mods.contains(.option)

            if hasRequiredMod, let appState = appState {
                appState.updateHotkey(
                    keyCode: UInt32(event.keyCode),
                    modifiers: HotkeyManager.carbonModifiers(from: mods)
                )
                self.stopRecording()
                return nil
            }

            return event
        }
    }

    func stopRecording() {
        if let m = monitor {
            NSEvent.removeMonitor(m)
            monitor = nil
        }
        isRecording = false
        NotificationCenter.default.post(name: .hotkeyDidChange, object: nil)
    }

    deinit {
        if let m = monitor {
            NSEvent.removeMonitor(m)
            NotificationCenter.default.post(name: .hotkeyDidChange, object: nil)
        }
    }
}

struct HotkeyRecorderView: View {
    @EnvironmentObject var appState: AppState
    @StateObject private var coordinator = HotkeyRecordingCoordinator()

    var body: some View {
        HStack(spacing: 10) {
            Text(coordinator.isRecording ? "Press shortcut…" : displayString)
                .font(.system(size: 12, design: .monospaced))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(coordinator.isRecording ? Color.accentColor : Color.secondary.opacity(0.3))
                )

            Button(coordinator.isRecording ? "Cancel" : "Record") {
                if coordinator.isRecording {
                    coordinator.stopRecording()
                } else {
                    coordinator.startRecording(appState: appState)
                }
            }
            .controlSize(.small)
        }
        .onDisappear { coordinator.stopRecording() }
    }

    private var displayString: String {
        HotkeyManager.displayString(keyCode: appState.hotkeyKeyCode, modifiers: appState.hotkeyModifiers)
    }
}

struct SettingsView: View {
    @EnvironmentObject var appState: AppState
    @State private var isSyncingChrome = false
    @State private var syncStatusMessage: String?
    @State private var animationDurationDraft = 0.22

    var body: some View {
        TabView {
            generalTab
                .tabItem { Label("General", systemImage: "gear") }

            panelTab
                .tabItem { Label("Panel", systemImage: "sidebar.right") }

            dataTab
                .tabItem { Label("Data", systemImage: "internaldrive") }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear {
            animationDurationDraft = appState.animationDuration
        }
    }

    private var generalTab: some View {
        Form {
            Section("Shortcut") {
                HotkeyRecorderView()
                    .environmentObject(appState)
                Text("Use Command, Control, or Option with another key.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Animation") {
                HStack(spacing: 10) {
                    Image(systemName: "hare.fill")
                        .foregroundStyle(.secondary)

                    Slider(
                        value: $animationDurationDraft,
                        in: 0.05...0.5,
                        step: 0.01,
                        onEditingChanged: { isEditing in
                            if !isEditing {
                                appState.updateAnimationDuration(animationDurationDraft)
                            }
                        }
                    )

                    Image(systemName: "tortoise.fill")
                        .foregroundStyle(.secondary)
                }

                Text("\(Int(animationDurationDraft * 1000)) ms")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .padding()
    }

    private var panelTab: some View {
        Form {
            Section("Display") {
                Toggle("Show Address Bar", isOn: Binding(
                    get: { appState.showAddressBar },
                    set: { appState.updateShowAddressBar($0) }
                ))

                Toggle("Auto-hide Panel", isOn: Binding(
                    get: { appState.autoHidePanel },
                    set: { appState.updateAutoHidePanel($0) }
                ))
            }

            Section {
                Text("The pin button in the sidebar uses the same auto-hide setting.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .padding()
    }

    private var dataTab: some View {
        Form {
            Section("Chrome") {
                HStack {
                    Button(isSyncingChrome ? "Syncing…" : "Sync Cookies From Chrome") {
                        syncChromeCookies()
                    }
                    .disabled(isSyncingChrome)

                    Spacer()
                }

                Text(syncStatusMessage ?? "Import Chrome cookies into SideDock's current web session store.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Website Data") {
                Button("Clear All Data") {
                    CookieManager.shared.clearAll {
                        NotificationCenter.default.post(name: .reloadVisiblePage, object: nil)
                    }
                }

                Button("Clear Cookies Only") {
                    CookieManager.shared.clearCookies {
                        NotificationCenter.default.post(name: .reloadVisiblePage, object: nil)
                    }
                }

                Button("Clear Cache Only") {
                    CookieManager.shared.clearCache {
                        NotificationCenter.default.post(name: .reloadVisiblePage, object: nil)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .padding()
    }

    private func syncChromeCookies() {
        guard !isSyncingChrome else { return }
        NSApp.activate(ignoringOtherApps: true)
        isSyncingChrome = true
        syncStatusMessage = nil

        let store = WKWebsiteDataStore.default().httpCookieStore
        ChromeCookieImporter.shared.importAllCookies(into: store) { result in
            isSyncingChrome = false

            switch result {
            case .success(let count):
                if count == 0 {
                    syncStatusMessage = "No usable cookies were imported from Chrome."
                } else {
                    syncStatusMessage = "Imported \(count) cookies from Chrome."
                    NotificationCenter.default.post(name: .reloadVisiblePage, object: nil)
                }
            case .failure(let error):
                syncStatusMessage = error.localizedDescription
            }
        }
    }
}

struct SettingsCardView: View {
    @EnvironmentObject var appState: AppState

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Settings")
                        .font(.system(size: 15, weight: .semibold))

                    Text("Shortcut, panel behavior, and website data.")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }

                Spacer(minLength: 0)

                Button {
                    appState.closeSettings()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .bold))
                        .frame(width: 22, height: 22)
                        .background(
                            Circle()
                                .fill(Color.secondary.opacity(0.12))
                        )
                }
                .buttonStyle(.plain)
                .help("Close settings")
            }
            .padding(.horizontal, 16)
            .padding(.top, 14)
            .padding(.bottom, 12)

            Divider()

            SettingsView()
                .environmentObject(appState)
        }
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(Color(nsColor: .windowBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(Color.black.opacity(0.08), lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.14), radius: 20, y: 8)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}
