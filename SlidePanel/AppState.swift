import Foundation
import Combine

final class AppState: ObservableObject {
    var currentURL: String = "https://chatgpt.com"
    @Published var sites: [WebSite] = []
    @Published var selectedSiteId: UUID?
    @Published var isShowingSettings = false
    @Published private(set) var isPanelVisible = false

    @Published var hotkeyKeyCode: UInt32 = 49
    @Published var hotkeyModifiers: UInt32 = 0x0300
    @Published var animationDuration: Double = 0.22
    @Published var showAddressBar: Bool = false
    @Published var autoHidePanel: Bool = true

    private let siteStore = SiteStore()
    private let newPageTitle = "New Page"
    private let selectedSiteIDKey = "SlidePanel.selectedSiteID"
    private var persistWorkItem: DispatchWorkItem?
    private let persistDelay: TimeInterval = 0.35

    init() {
        let storedKeyCode = UserDefaults.standard.integer(forKey: "SlidePanel.hotkeyKeyCode")
        if storedKeyCode > 0 { hotkeyKeyCode = UInt32(storedKeyCode) }

        let storedModifiers = UserDefaults.standard.integer(forKey: "SlidePanel.hotkeyModifiers")
        if storedModifiers > 0 { hotkeyModifiers = UInt32(storedModifiers) }

        let storedDuration = UserDefaults.standard.double(forKey: "SlidePanel.animationDuration")
        if storedDuration > 0 { animationDuration = storedDuration }

        showAddressBar = UserDefaults.standard.bool(forKey: "SlidePanel.showAddressBar")

        if let stored = UserDefaults.standard.object(forKey: "SlidePanel.autoHidePanel") as? Bool {
            autoHidePanel = stored
        }

        sites = siteStore.load()
        if sites.isEmpty {
            sites = WebSite.defaultSites
            persistSession(immediately: true)
        }

        if let storedSelectedSiteID = loadSelectedSiteID(),
           sites.contains(where: { $0.id == storedSelectedSiteID }) {
            selectedSiteId = storedSelectedSiteID
        } else {
            selectedSiteId = sites.first?.id
        }

        currentURL = sites.first(where: { $0.id == selectedSiteId })?.url ?? ""
    }

    func selectSite(_ site: WebSite) {
        isShowingSettings = false
        selectedSiteId = site.id
        currentURL = site.url
        persistSelectedSiteID()
    }

    func openNewPage() {
        isShowingSettings = false
        let site = WebSite(
            name: newPageTitle,
            url: "",
            iconName: "plus.square",
            isTemporary: true
        )
        sites.append(site)
        selectedSiteId = site.id
        currentURL = ""
        persistSession()
    }

    func openSettings() {
        isShowingSettings = true
    }

    func closeSettings() {
        isShowingSettings = false
    }

    func updatePanelVisibility(_ visible: Bool) {
        guard isPanelVisible != visible else { return }
        isPanelVisible = visible
    }

    func removeSite(_ site: WebSite) {
        let removedIndex = sites.firstIndex(where: { $0.id == site.id })
        sites.removeAll { $0.id == site.id }

        if selectedSiteId == site.id {
            if let removedIndex {
                let nextIndex = min(removedIndex, sites.count - 1)
                if nextIndex >= 0, sites.indices.contains(nextIndex) {
                    selectSite(sites[nextIndex])
                } else {
                    selectedSiteId = nil
                    currentURL = ""
                }
            } else {
                selectedSiteId = nil
                currentURL = ""
            }
        }

        persistSession()
    }

    func syncCurrentPage(url: String, title: String? = nil) {
        let trimmedURL = url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let selectedIndex = sites.firstIndex(where: { $0.id == selectedSiteId }) else {
            guard currentURL != trimmedURL else { return }
            currentURL = trimmedURL
            persistSession()
            return
        }

        let currentSite = sites[selectedIndex]
        let currentTitle = currentSite.name
        let resolvedTitle = currentSite.isTemporary
            ? resolvedPageTitle(url: trimmedURL, title: title)
            : currentTitle

        let urlChanged = currentSite.url != trimmedURL
        let titleChanged = currentSite.isTemporary && currentTitle != resolvedTitle
        let currentURLChanged = currentURL != trimmedURL

        guard urlChanged || titleChanged || currentURLChanged else { return }

        if currentURLChanged {
            currentURL = trimmedURL
        }

        var updatedSite = currentSite
        if urlChanged {
            updatedSite.url = trimmedURL
        }

        if titleChanged {
            updatedSite.name = resolvedTitle
        }

        if urlChanged || titleChanged {
            sites[selectedIndex] = updatedSite
            persistSession()
        }
    }

    func flushSessionPersistence() {
        persistWorkItem?.cancel()
        persistWorkItem = nil
        writeSessionToDisk(immediately: true)
    }

    private func persistSession(immediately: Bool = false) {
        persistWorkItem?.cancel()

        if immediately {
            writeSessionToDisk(immediately: true)
            return
        }

        let workItem = DispatchWorkItem { [weak self] in
            self?.writeSessionToDisk(immediately: false)
        }
        persistWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + persistDelay, execute: workItem)
    }

    private func writeSessionToDisk(immediately: Bool) {
        let snapshot = sites
        siteStore.save(snapshot, immediately: immediately)
        persistSelectedSiteID()
    }

    private func persistSelectedSiteID() {
        if let selectedSiteId {
            UserDefaults.standard.set(selectedSiteId.uuidString, forKey: selectedSiteIDKey)
        } else {
            UserDefaults.standard.removeObject(forKey: selectedSiteIDKey)
        }
    }

    private func loadSelectedSiteID() -> UUID? {
        guard let storedValue = UserDefaults.standard.string(forKey: selectedSiteIDKey) else { return nil }
        return UUID(uuidString: storedValue)
    }

    private func resolvedPageTitle(url: String, title: String?) -> String {
        let cleanedTitle = title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !cleanedTitle.isEmpty {
            return cleanedTitle
        }

        if let host = URL(string: url)?.host {
            return host.replacingOccurrences(of: "www.", with: "")
        }

        return newPageTitle
    }

    func updateHotkey(keyCode: UInt32, modifiers: UInt32) {
        hotkeyKeyCode = keyCode
        hotkeyModifiers = modifiers
        UserDefaults.standard.set(Int(keyCode), forKey: "SlidePanel.hotkeyKeyCode")
        UserDefaults.standard.set(Int(modifiers), forKey: "SlidePanel.hotkeyModifiers")
        NotificationCenter.default.post(name: .hotkeyDidChange, object: nil)
    }

    func updateAnimationDuration(_ duration: Double) {
        animationDuration = duration
        UserDefaults.standard.set(duration, forKey: "SlidePanel.animationDuration")
    }

    func updateShowAddressBar(_ show: Bool) {
        showAddressBar = show
        UserDefaults.standard.set(show, forKey: "SlidePanel.showAddressBar")
    }

    func updateAutoHidePanel(_ autoHide: Bool) {
        autoHidePanel = autoHide
        UserDefaults.standard.set(autoHide, forKey: "SlidePanel.autoHidePanel")
    }
}

// MARK: - Notification Names

extension Notification.Name {
    static let toggleAlwaysOnTop = Notification.Name("SlidePanel.toggleAlwaysOnTop")
    static let hotkeyDidChange = Notification.Name("SlidePanel.hotkeyDidChange")
    static let reloadVisiblePage = Notification.Name("SlidePanel.reloadVisiblePage")
    static let panelVisibilityDidChange = Notification.Name("SlidePanel.panelVisibilityDidChange")
}

// MARK: - UserDefaults Helper

extension UserDefaults {
    func contains(key: String) -> Bool {
        object(forKey: key) != nil
    }
}
