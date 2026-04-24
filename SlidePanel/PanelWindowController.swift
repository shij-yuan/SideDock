import AppKit
import SwiftUI

// MARK: - Dock Edge

enum DockEdge: Int {
    case left = 0
    case right = 1
}

// MARK: - Edge-Docked Panel

final class EdgeDockedPanel: NSPanel {
    var isSliding = false

    override var canBecomeKey: Bool { true }

    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        if isSliding { return frameRect }
        return super.constrainFrameRect(frameRect, to: screen)
    }
}

// MARK: - Panel Controller

final class PanelWindowController: NSObject, NSWindowDelegate {
    let panel: EdgeDockedPanel
    var isVisible: Bool { panel.isVisible }

    private let appState: AppState
    private var dockedEdge: DockEdge
    private var isSnapping = false
    private var globalClickMonitor: Any?
    private var frameSaveWorkItem: DispatchWorkItem?

    private static let frameKey = "SlidePanel.panelFrame"
    private static let dockEdgeKey = "SlidePanel.dockEdge"
    private static let frameSaveDelay: TimeInterval = 0.18

    // MARK: - Init

    init(appState: AppState) {
        self.appState = appState
        self.dockedEdge = Self.loadDockEdge()

        let saved = Self.loadFrame()
        let screen = NSScreen.main?.visibleFrame
            ?? NSRect(x: 0, y: 0, width: 1440, height: 900)

        let initial: NSRect
        if let saved = saved {
            initial = saved
        } else {
            switch dockedEdge {
            case .right:
                initial = NSRect(x: screen.maxX - 420, y: screen.minY, width: 420, height: screen.height)
            case .left:
                initial = NSRect(x: screen.minX, y: screen.minY, width: 420, height: screen.height)
            }
        }

        let panel = EdgeDockedPanel(
            contentRect: initial,
            styleMask: [.titled, .resizable, .fullSizeContentView, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )

        self.panel = panel
        super.init()

        configurePanel(appState: appState)
        observeNotifications()
        setupGlobalClickMonitor()
    }

    deinit {
        flushFramePersistence()
        if let monitor = globalClickMonitor { NSEvent.removeMonitor(monitor) }
    }

    private func configurePanel(appState: AppState) {
        let content = MainPanelView()
            .environmentObject(appState)
            .ignoresSafeArea()

        panel.contentView = NSHostingView(rootView: content)
        panel.delegate = self

        panel.titlebarAppearsTransparent = true
        panel.titleVisibility = .hidden
        panel.isMovableByWindowBackground = true
        panel.isMovable = true

        panel.isFloatingPanel = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.hasShadow = true
        panel.backgroundColor = .windowBackgroundColor
        panel.isReleasedWhenClosed = false
        panel.minSize = NSSize(width: 280, height: 200)
        panel.tabbingMode = .disallowed

        for type: NSWindow.ButtonType in [.closeButton, .miniaturizeButton, .zoomButton] {
            panel.standardWindowButton(type)?.isHidden = true
        }
    }

    // MARK: - Show / Hide

    func toggle() {
        isVisible ? hide() : show()
    }

    func show() {
        guard let screen = NSScreen.main?.visibleFrame else { return }

        let targetFrame: NSRect
        if let saved = Self.loadFrame(),
           saved.maxX > screen.minX, saved.minX < screen.maxX,
           saved.maxY > screen.minY, saved.minY < screen.maxY {
            targetFrame = saved
        } else {
            let w = panel.frame.width > 0 ? panel.frame.width : 420
            let h = screen.height
            switch dockedEdge {
            case .right:
                targetFrame = NSRect(x: screen.maxX - w, y: screen.minY, width: w, height: h)
            case .left:
                targetFrame = NSRect(x: screen.minX, y: screen.minY, width: w, height: h)
            }
        }

        let startX: CGFloat
        switch dockedEdge {
        case .left:  startX = screen.minX - targetFrame.width
        case .right: startX = screen.maxX
        }

        panel.isSliding = true
        panel.setFrame(
            NSRect(x: startX, y: targetFrame.minY, width: targetFrame.width, height: targetFrame.height),
            display: false
        )
        panel.orderFrontRegardless()
        appState.updatePanelVisibility(true)
        NotificationCenter.default.post(
            name: .panelVisibilityDidChange,
            object: panel,
            userInfo: ["isVisible": true]
        )
        NSApp.activate(ignoringOtherApps: true)

        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = self.appState.animationDuration
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            self.panel.animator().setFrame(targetFrame, display: true)
        }, completionHandler: { [weak self] in
            self?.panel.isSliding = false
        })
    }

    func hide() {
        guard let screen = panel.screen?.visibleFrame ?? NSScreen.main?.visibleFrame else { return }
        flushFramePersistence()
        saveFrame()
        updateDockedEdge()

        let offScreenX: CGFloat
        switch dockedEdge {
        case .left:  offScreenX = screen.minX - panel.frame.width
        case .right: offScreenX = screen.maxX
        }

        let target = NSRect(
            x: offScreenX,
            y: panel.frame.minY,
            width: panel.frame.width,
            height: panel.frame.height
        )

        panel.isSliding = true
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = self.appState.animationDuration
            ctx.timingFunction = CAMediaTimingFunction(name: .easeIn)
            self.panel.animator().setFrame(target, display: true)
        }, completionHandler: { [weak self] in
            guard let self else { return }
            self.appState.updatePanelVisibility(false)
            NotificationCenter.default.post(
                name: .panelVisibilityDidChange,
                object: self.panel,
                userInfo: ["isVisible": false]
            )
            self.panel.orderOut(nil)
            self.panel.isSliding = false
        })
    }

    // MARK: - Dock Edge

    private func updateDockedEdge() {
        guard let screen = panel.screen?.visibleFrame ?? NSScreen.main?.visibleFrame else { return }
        let distToLeft = panel.frame.minX - screen.minX
        let distToRight = screen.maxX - panel.frame.maxX
        dockedEdge = distToLeft <= distToRight ? .left : .right
        saveDockEdge()
    }

    private func saveDockEdge() {
        UserDefaults.standard.set(dockedEdge.rawValue, forKey: Self.dockEdgeKey)
    }

    private static func loadDockEdge() -> DockEdge {
        guard UserDefaults.standard.object(forKey: dockEdgeKey) != nil else { return .right }
        return DockEdge(rawValue: UserDefaults.standard.integer(forKey: dockEdgeKey)) ?? .right
    }

    // MARK: - Edge Snapping

    private func snapToEdgeIfNeeded() {
        guard !isSnapping, !panel.isSliding else { return }
        guard let screen = panel.screen?.visibleFrame ?? NSScreen.main?.visibleFrame else { return }
        let snapThreshold: CGFloat = 20
        var frame = panel.frame
        var snapped = false

        if abs(frame.minX - screen.minX) < snapThreshold {
            frame.origin.x = screen.minX
            dockedEdge = .left
            snapped = true
        } else if abs(frame.maxX - screen.maxX) < snapThreshold {
            frame.origin.x = screen.maxX - frame.width
            dockedEdge = .right
            snapped = true
        }

        if snapped {
            isSnapping = true
            panel.setFrame(frame, display: true)
            isSnapping = false
            saveDockEdge()
            flushFramePersistence()
            saveFrame()
        }
    }

    // MARK: - Frame Persistence

    private func saveFrame() {
        let f = panel.frame
        let dict: [String: CGFloat] = ["x": f.origin.x, "y": f.origin.y, "w": f.width, "h": f.height]
        UserDefaults.standard.set(dict, forKey: Self.frameKey)
    }

    private func scheduleFramePersistence() {
        frameSaveWorkItem?.cancel()
        let workItem = DispatchWorkItem { [weak self] in
            self?.saveFrame()
        }
        frameSaveWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.frameSaveDelay, execute: workItem)
    }

    private func flushFramePersistence() {
        frameSaveWorkItem?.cancel()
        frameSaveWorkItem = nil
    }

    private static func loadFrame() -> NSRect? {
        guard let d = UserDefaults.standard.dictionary(forKey: frameKey),
              let x = d["x"] as? CGFloat,
              let y = d["y"] as? CGFloat,
              let w = d["w"] as? CGFloat,
              let h = d["h"] as? CGFloat,
              w > 0, h > 0
        else { return nil }
        return NSRect(x: x, y: y, width: w, height: h)
    }

    // MARK: - Notifications

    private func observeNotifications() {
        NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil, queue: .main
        ) { [weak self] _ in self?.handleScreenChange() }

        NotificationCenter.default.addObserver(
            forName: NSWindow.didResizeNotification,
            object: panel, queue: .main
        ) { [weak self] _ in self?.scheduleFramePersistence() }

        NotificationCenter.default.addObserver(
            forName: NSWindow.didMoveNotification,
            object: panel, queue: .main
        ) { [weak self] _ in
            guard let self = self, !self.isSnapping, !self.panel.isSliding else { return }
            self.scheduleFramePersistence()
            self.snapToEdgeIfNeeded()
        }
    }

    private func handleScreenChange() {
        guard panel.isVisible, !panel.isSliding else { return }
        guard let screen = panel.screen?.visibleFrame ?? NSScreen.main?.visibleFrame else { return }
        var f = panel.frame
        f.origin.x = max(screen.minX, min(f.origin.x, screen.maxX - f.width))
        panel.setFrame(f, display: true)
        flushFramePersistence()
        saveFrame()
    }

    // MARK: - Global Click Monitor

    private func setupGlobalClickMonitor() {
        globalClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            guard let self = self, self.isVisible, self.appState.autoHidePanel, !self.panel.isSliding else { return }
            self.hide()
        }
    }

    // MARK: - Window Delegate

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        hide()
        return false
    }
}
