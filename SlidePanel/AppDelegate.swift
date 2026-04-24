import AppKit
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    let appState = AppState()
    var panelController: PanelWindowController?
    var statusItem: NSStatusItem?
    var hotkeyManager: HotkeyManager?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        setupStatusBar()
        setupPanel()
        setupHotkey()
    }

    func applicationWillTerminate(_ notification: Notification) {
        appState.flushSessionPersistence()
    }

    // MARK: - Status Bar

    private func setupStatusBar() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        guard let button = statusItem?.button else { return }
        button.image = NSImage(systemSymbolName: "sidebar.right", accessibilityDescription: "SideDock")
        button.target = self
        button.action = #selector(statusBarClicked(_:))
        button.sendAction(on: [.leftMouseUp, .rightMouseUp])
    }

    @objc private func statusBarClicked(_ sender: NSStatusBarButton) {
        guard let event = NSApp.currentEvent else { return }
        if event.type == .rightMouseUp {
            showStatusMenu()
        } else {
            togglePanel()
        }
    }

    private func showStatusMenu() {
        guard let button = statusItem?.button else { return }
        let previousTarget = button.target
        let previousAction = button.action
        let menu = NSMenu()

        let toggleItem = NSMenuItem(
            title: panelController?.isVisible == true ? "Hide Panel" : "Show Panel",
            action: #selector(togglePanel),
            keyEquivalent: ""
        )
        toggleItem.target = self
        menu.addItem(toggleItem)
        menu.addItem(.separator())

        let settingsItem = NSMenuItem(title: "Settings…", action: #selector(openSettings), keyEquivalent: ",")
        settingsItem.target = self
        menu.addItem(settingsItem)
        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: "Quit SideDock", action: #selector(quitApp), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        statusItem?.menu = menu
        button.target = nil
        button.action = nil
        button.performClick(nil)
        statusItem?.menu = nil
        button.target = previousTarget
        button.action = previousAction
    }

    // MARK: - Panel

    private func setupPanel() {
        panelController = PanelWindowController(appState: appState)
    }

    // MARK: - Hotkey

    private func setupHotkey() {
        hotkeyManager = HotkeyManager { [weak self] in
            self?.togglePanel()
        }
        hotkeyManager?.register(
            keyCode: appState.hotkeyKeyCode,
            modifiers: appState.hotkeyModifiers
        )

        NotificationCenter.default.addObserver(
            forName: .hotkeyDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let self = self else { return }
            self.hotkeyManager?.register(
                keyCode: self.appState.hotkeyKeyCode,
                modifiers: self.appState.hotkeyModifiers
            )
        }
    }

    // MARK: - Actions

    @objc func togglePanel() {
        panelController?.toggle()
    }

    @objc func openSettings() {
        NSApp.activate(ignoringOtherApps: true)
        if panelController?.isVisible != true {
            panelController?.show()
        }
        appState.openSettings()
    }

    @objc private func quitApp() {
        NSApp.terminate(nil)
    }
}
