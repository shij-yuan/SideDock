import AppKit
import SwiftUI
import Combine

private struct PageSnapshot {
    let image: NSImage
    let capturedAt: Date
}

final class WebSessionStore: ObservableObject {
    private enum SuspensionMode {
        case manual
        case light
    }

    private var coordinators: [UUID: WebViewCoordinator] = [:]
    private var snapshots: [UUID: PageSnapshot] = [:]
    private var recentSiteIDs: [UUID] = []
    private var pendingAutoSleep: [UUID: DispatchWorkItem] = [:]
    private var pendingSuspensionTokens: [UUID: UUID] = [:]
    private var pendingSuspensionModes: [UUID: SuspensionMode] = [:]
    private var pendingSuspensionTimeouts: [UUID: DispatchWorkItem] = [:]

    @Published private(set) var manualSleepingSiteIDs: Set<UUID> = []
    @Published private(set) var lightSleepingSiteIDs: Set<UUID> = []
    @Published private(set) var restoringSiteIDs: Set<UUID> = []
    @Published private(set) var snapshotRevision = 0
    @Published private(set) var coordinatorRevision = 0

    private let warmSiteLimit = 1
    private let autoLightSleepDelay: TimeInterval = 5 * 60
    private let suspensionSnapshotTimeout: TimeInterval = 1.2
    private let maxSnapshotCount = 8

    deinit {
        pendingAutoSleep.values.forEach { $0.cancel() }
        pendingSuspensionTimeouts.values.forEach { $0.cancel() }
        coordinators.values.forEach { $0.prepareForSleep() }
    }

    @discardableResult
    func activate(_ site: WebSite, allSites: [WebSite]) -> WebViewCoordinator {
        touch(site.id)
        let coordinator = coordinator(for: site)
        refreshThermalState(allSites: allSites, selectedSiteId: site.id)
        return coordinator
    }

    func coordinator(for site: WebSite) -> WebViewCoordinator {
        wake(site.id)
        cancelAutoSleep(for: site.id)

        if let existing = coordinators[site.id] {
            return existing
        }

        let coordinator = WebViewCoordinator()
        coordinator.onPageReady = { [weak self] in
            self?.finishRestoring(site.id)
        }
        coordinator.onPageFailed = { [weak self] in
            self?.finishRestoring(site.id)
        }
        coordinators[site.id] = coordinator

        let trimmedURL = site.url.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedURL.isEmpty, let url = URL(string: trimmedURL) {
            if snapshots[site.id] != nil {
                restoringSiteIDs.insert(site.id)
            }
            coordinator.load(url: url)
        } else {
            restoringSiteIDs.remove(site.id)
        }

        coordinatorRevision += 1
        return coordinator
    }

    func loadedCoordinator(for siteId: UUID) -> WebViewCoordinator? {
        coordinators[siteId]
    }

    func coordinator(for siteId: UUID?) -> WebViewCoordinator? {
        guard let siteId else { return nil }
        return coordinators[siteId]
    }

    func snapshot(for siteId: UUID?) -> NSImage? {
        guard let siteId else { return nil }
        return snapshots[siteId]?.image
    }

    func isManuallySleeping(_ siteId: UUID) -> Bool {
        manualSleepingSiteIDs.contains(siteId)
    }

    func isLightSleeping(_ siteId: UUID) -> Bool {
        lightSleepingSiteIDs.contains(siteId)
    }

    func isSleeping(_ siteId: UUID) -> Bool {
        manualSleepingSiteIDs.contains(siteId) || lightSleepingSiteIDs.contains(siteId)
    }

    func isRestoring(_ siteId: UUID) -> Bool {
        restoringSiteIDs.contains(siteId)
    }

    func canGoBack(_ siteId: UUID) -> Bool {
        coordinators[siteId]?.canGoBack ?? false
    }

    func canGoForward(_ siteId: UUID) -> Bool {
        coordinators[siteId]?.canGoForward ?? false
    }

    func reload(_ site: WebSite) {
        let trimmedURL = site.url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedURL.isEmpty else { return }

        wake(site.id)
        cancelAutoSleep(for: site.id)

        if let coordinator = coordinators[site.id] {
            if coordinator.currentURL.isEmpty, let url = URL(string: trimmedURL) {
                coordinator.load(url: url)
            } else {
                coordinator.reload()
            }
            return
        }

        _ = coordinator(for: site)
    }

    func goBack(_ siteId: UUID) {
        coordinators[siteId]?.goBack()
    }

    func goForward(_ siteId: UUID) {
        coordinators[siteId]?.goForward()
    }

    func sleep(_ siteId: UUID) {
        suspend(siteId: siteId, mode: .manual)
    }

    func wake(_ siteId: UUID) {
        cancelPendingSuspension(for: siteId)
        cancelAutoSleep(for: siteId)
        restoringSiteIDs.remove(siteId)
        manualSleepingSiteIDs.remove(siteId)
        lightSleepingSiteIDs.remove(siteId)
    }

    func prepareForHiddenPanel(allSites: [WebSite], selectedSiteId: UUID?) {
        pendingAutoSleep.values.forEach { $0.cancel() }
        pendingAutoSleep.removeAll()

        let validIDs = Set(allSites.map(\.id))
        recentSiteIDs.removeAll { !validIDs.contains($0) }

        for siteId in Array(coordinators.keys) where validIDs.contains(siteId) {
            guard !manualSleepingSiteIDs.contains(siteId) else { continue }
            guard siteId != selectedSiteId else {
                continue
            }
            suspend(siteId: siteId, mode: .light)
        }
    }

    func removeMissingSites(keeping sites: [WebSite]) {
        let validIDs = Set(sites.map(\.id))
        let missingIDs = coordinators.keys.filter { !validIDs.contains($0) }
        missingIDs.forEach { coordinators.removeValue(forKey: $0)?.prepareForSleep() }
        if !missingIDs.isEmpty {
            coordinatorRevision += 1
        }

        for siteId in pendingAutoSleep.keys where !validIDs.contains(siteId) {
            cancelAutoSleep(for: siteId)
        }
        for siteId in Array(pendingSuspensionTokens.keys) where !validIDs.contains(siteId) {
            cancelPendingSuspension(for: siteId)
        }
        snapshots = snapshots.filter { validIDs.contains($0.key) }
        recentSiteIDs.removeAll { !validIDs.contains($0) }
        manualSleepingSiteIDs = Set(manualSleepingSiteIDs.filter { validIDs.contains($0) })
        lightSleepingSiteIDs = Set(lightSleepingSiteIDs.filter { validIDs.contains($0) })
        restoringSiteIDs = Set(restoringSiteIDs.filter { validIDs.contains($0) })
    }

    func refreshThermalState(allSites: [WebSite], selectedSiteId: UUID?) {
        let validIDs = Set(allSites.map(\.id))
        recentSiteIDs.removeAll { !validIDs.contains($0) }

        let warmIDs = Set(recentSiteIDs.prefix(warmSiteLimit))

        for site in allSites {
            let siteId = site.id
            if manualSleepingSiteIDs.contains(siteId) {
                cancelAutoSleep(for: siteId)
                continue
            }

            if warmIDs.contains(siteId) || selectedSiteId == siteId {
                cancelAutoSleep(for: siteId)
                continue
            }

            scheduleAutoLightSleep(for: siteId)
        }
    }

    private func touch(_ siteId: UUID) {
        recentSiteIDs.removeAll { $0 == siteId }
        recentSiteIDs.insert(siteId, at: 0)
    }

    private func scheduleAutoLightSleep(for siteId: UUID) {
        guard coordinators[siteId] != nil else { return }
        guard !lightSleepingSiteIDs.contains(siteId) else { return }
        guard !manualSleepingSiteIDs.contains(siteId) else { return }
        guard pendingAutoSleep[siteId] == nil else { return }

        let workItem = DispatchWorkItem { [weak self] in
            self?.pendingAutoSleep.removeValue(forKey: siteId)
            self?.suspend(siteId: siteId, mode: .light)
        }

        pendingAutoSleep[siteId] = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + autoLightSleepDelay, execute: workItem)
    }

    private func cancelAutoSleep(for siteId: UUID) {
        pendingAutoSleep[siteId]?.cancel()
        pendingAutoSleep.removeValue(forKey: siteId)
    }

    private func cancelPendingSuspension(for siteId: UUID) {
        pendingSuspensionTokens.removeValue(forKey: siteId)
        pendingSuspensionModes.removeValue(forKey: siteId)
        pendingSuspensionTimeouts[siteId]?.cancel()
        pendingSuspensionTimeouts.removeValue(forKey: siteId)
    }

    private func suspend(siteId: UUID, mode: SuspensionMode) {
        cancelAutoSleep(for: siteId)

        if let pendingMode = pendingSuspensionModes[siteId] {
            if pendingMode == .manual || mode == .light {
                return
            }
            pendingSuspensionModes[siteId] = .manual
            return
        }

        let token = UUID()
        pendingSuspensionTokens[siteId] = token
        pendingSuspensionModes[siteId] = mode

        guard let coordinator = coordinators[siteId] else {
            finishSuspension(siteId: siteId, coordinator: nil, token: token, mode: mode, snapshot: nil)
            return
        }

        coordinator.reduceBackgroundActivity()

        let timeout = DispatchWorkItem { [weak self, weak coordinator] in
            self?.finishSuspension(
                siteId: siteId,
                coordinator: coordinator,
                token: token,
                mode: mode,
                snapshot: nil
            )
        }
        pendingSuspensionTimeouts[siteId] = timeout
        DispatchQueue.main.asyncAfter(deadline: .now() + suspensionSnapshotTimeout, execute: timeout)

        coordinator.captureSnapshot { [weak self, weak coordinator] image in
            DispatchQueue.main.async {
                self?.finishSuspension(
                    siteId: siteId,
                    coordinator: coordinator,
                    token: token,
                    mode: mode,
                    snapshot: image
                )
            }
        }
    }

    private func finishSuspension(
        siteId: UUID,
        coordinator: WebViewCoordinator?,
        token: UUID,
        mode: SuspensionMode,
        snapshot: NSImage?
    ) {
        guard pendingSuspensionTokens[siteId] == token else { return }
        pendingSuspensionTokens.removeValue(forKey: siteId)
        let resolvedMode = pendingSuspensionModes.removeValue(forKey: siteId) ?? mode
        pendingSuspensionTimeouts[siteId]?.cancel()
        pendingSuspensionTimeouts.removeValue(forKey: siteId)

        if let snapshot {
            storeSnapshot(snapshot, for: siteId)
        }

        if let coordinator {
            guard coordinators[siteId] === coordinator else { return }
            coordinators.removeValue(forKey: siteId)
            coordinator.prepareForSleep()
            coordinatorRevision += 1
        }

        restoringSiteIDs.remove(siteId)

        switch resolvedMode {
        case .manual:
            manualSleepingSiteIDs.insert(siteId)
            lightSleepingSiteIDs.remove(siteId)
        case .light:
            lightSleepingSiteIDs.insert(siteId)
            manualSleepingSiteIDs.remove(siteId)
        }
    }

    private func finishRestoring(_ siteId: UUID) {
        restoringSiteIDs.remove(siteId)
    }

    private func storeSnapshot(_ image: NSImage, for siteId: UUID) {
        snapshots[siteId] = PageSnapshot(image: image, capturedAt: Date())
        trimSnapshotsIfNeeded()
        snapshotRevision += 1
    }

    private func trimSnapshotsIfNeeded() {
        guard snapshots.count > maxSnapshotCount else { return }

        let protectedIDs = Set(recentSiteIDs.prefix(warmSiteLimit))
        let overflow = snapshots
            .filter { !protectedIDs.contains($0.key) }
            .sorted { $0.value.capturedAt < $1.value.capturedAt }

        for entry in overflow.prefix(max(0, snapshots.count - maxSnapshotCount)) {
            snapshots.removeValue(forKey: entry.key)
        }
    }
}

struct MainPanelView: View {
    @EnvironmentObject var appState: AppState
    @StateObject private var sessionStore = WebSessionStore()
    @State private var isPanelVisible = false
    @State private var pendingVisibleSelectionSync: DispatchWorkItem?

    private var selectedSite: WebSite? {
        guard let selectedSiteId = appState.selectedSiteId else { return appState.sites.first }
        return appState.sites.first(where: { $0.id == selectedSiteId })
    }

    var body: some View {
        let isShowingSettings = appState.isShowingSettings
        let selectedSite = selectedSite
        let isSleepingSelectedSite = selectedSite.map { sessionStore.isManuallySleeping($0.id) } ?? false
        let selectedCoordinator = selectedSite.flatMap { site in
            isSleepingSelectedSite ? nil : sessionStore.loadedCoordinator(for: site.id)
        }
        let selectedSnapshot = selectedSite.flatMap { sessionStore.snapshot(for: $0.id) }
        let isSelectedRestoring = selectedSite.map { sessionStore.isRestoring($0.id) } ?? false
        let isShowingNewPage = !isSleepingSelectedSite && (selectedSite?.url.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        let siteIDs = appState.sites.map(\.id)

        HStack(spacing: 0) {
            IconStripView(sessionStore: sessionStore)

            Divider()

            GeometryReader { geometry in
                ZStack {
                    contentArea(
                        selectedSite: selectedSite,
                        isSleepingSelectedSite: isSleepingSelectedSite,
                        isShowingNewPage: isShowingNewPage,
                        selectedCoordinator: selectedCoordinator,
                        selectedSnapshot: selectedSnapshot,
                        isSelectedRestoring: isSelectedRestoring
                    )
                    .allowsHitTesting(!isShowingSettings)

                    if isShowingSettings {
                        Color.black.opacity(0.1)
                            .ignoresSafeArea()
                            .contentShape(Rectangle())
                            .onTapGesture {
                                appState.closeSettings()
                            }

                        SettingsCardView()
                            .environmentObject(appState)
                            .frame(
                                width: min(360, max(260, geometry.size.width - 28)),
                                height: min(430, max(320, geometry.size.height - 28))
                            )
                            .padding(14)
                            .transition(.opacity.combined(with: .scale(scale: 0.96)))
                    }
                }
            }
        }
        .frame(minWidth: 280, minHeight: 300)
        .animation(.easeOut(duration: 0.18), value: isShowingSettings)
        .onAppear {
            isPanelVisible = appState.isPanelVisible
            sessionStore.removeMissingSites(keeping: appState.sites)
            syncSelectionStateForCurrentVisibility()
        }
        .onChange(of: siteIDs) { _ in
            let sites = appState.sites
            sessionStore.removeMissingSites(keeping: sites)
            if isPanelVisible {
                sessionStore.refreshThermalState(allSites: sites, selectedSiteId: appState.selectedSiteId)
            } else {
                sessionStore.prepareForHiddenPanel(allSites: sites, selectedSiteId: appState.selectedSiteId)
            }
            let hasValidSelection = appState.selectedSiteId.map { selectedID in
                sites.contains(where: { $0.id == selectedID })
            } ?? false

            if !hasValidSelection {
                syncSelectionState()
            }
        }
        .onReceive(appState.$selectedSiteId) { _ in
            syncSelectionState()
        }
        .onReceive(appState.$isPanelVisible.removeDuplicates()) { visible in
            handlePanelVisibilityChange(visible)
        }
        .onReceive(NotificationCenter.default.publisher(for: .panelVisibilityDidChange)) { notification in
            handlePanelVisibilityChange(notification)
        }
        .onReceive(
            currentURLPublisher(for: selectedCoordinator)
        ) { newURL in
            guard !newURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            appState.syncCurrentPage(url: newURL, title: selectedCoordinator?.pageTitle)
        }
        .onReceive(
            pageTitlePublisher(for: selectedCoordinator)
        ) { newTitle in
            guard let selectedCoordinator, !selectedCoordinator.currentURL.isEmpty else { return }
            appState.syncCurrentPage(url: selectedCoordinator.currentURL, title: newTitle)
        }
        .onReceive(NotificationCenter.default.publisher(for: .reloadVisiblePage)) { _ in
            guard isPanelVisible, let selectedSite else { return }
            sessionStore.reload(selectedSite)
        }
    }

    @ViewBuilder
    private func contentArea(
        selectedSite: WebSite?,
        isSleepingSelectedSite: Bool,
        isShowingNewPage: Bool,
        selectedCoordinator: WebViewCoordinator?,
        selectedSnapshot: NSImage?,
        isSelectedRestoring: Bool
    ) -> some View {
        VStack(spacing: 0) {
            if appState.showAddressBar && !isShowingNewPage && !isSleepingSelectedSite, let selectedCoordinator {
                CompactAddressBar(webCoordinator: selectedCoordinator)
                    .id(selectedSite?.id)
                Divider()
            }

            if isSleepingSelectedSite, let selectedSite {
                SleepingPageView(site: selectedSite) {
                    _ = sessionStore.activate(selectedSite, allSites: appState.sites)
                }
                .id(selectedSite.id)
            } else if isShowingNewPage {
                if let selectedCoordinator {
                    NewPageView(webCoordinator: selectedCoordinator)
                        .id(selectedSite?.id)
                } else if let selectedSite {
                    LoadingPageView(
                        title: selectedSite.name,
                        message: "Preparing a page session..."
                    )
                    .id(selectedSite.id)
                }
            } else {
                ZStack {
                    WebViewDeck(
                        sites: appState.sites,
                        sessionStore: sessionStore,
                        selectedSiteId: selectedSite?.id
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                    if let selectedSite, let selectedSnapshot,
                       isSelectedRestoring || selectedCoordinator == nil {
                        SnapshotRestoreView(
                            title: selectedSite.name,
                            message: selectedCoordinator == nil ? "Waking tab from light sleep..." : "Restoring live page...",
                            snapshot: selectedSnapshot
                        )
                    } else if selectedCoordinator == nil, let selectedSite {
                        LoadingPageView(
                            title: selectedSite.name,
                            message: "Restoring page..."
                        )
                    }
                }
            }
        }
    }

    private func syncSelectionState() {
        guard let selectedSite else {
            appState.currentURL = ""
            sessionStore.refreshThermalState(allSites: appState.sites, selectedSiteId: nil)
            return
        }

        guard isPanelVisible else {
            appState.currentURL = selectedSite.url
            sessionStore.prepareForHiddenPanel(allSites: appState.sites, selectedSiteId: selectedSite.id)
            return
        }

        if sessionStore.isManuallySleeping(selectedSite.id) {
            appState.currentURL = selectedSite.url
            sessionStore.refreshThermalState(allSites: appState.sites, selectedSiteId: selectedSite.id)
            return
        }

        let coordinator = sessionStore.activate(selectedSite, allSites: appState.sites)
        let runtimeURL = coordinator.currentURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let siteURL = selectedSite.url.trimmingCharacters(in: .whitespacesAndNewlines)

        if !runtimeURL.isEmpty {
            if appState.currentURL != runtimeURL || selectedSite.url != runtimeURL {
                appState.syncCurrentPage(url: runtimeURL, title: coordinator.pageTitle)
            }
        } else if appState.currentURL != siteURL {
            appState.currentURL = siteURL
        }
    }

    private func syncSelectionStateForCurrentVisibility() {
        if isPanelVisible {
            scheduleVisibleSelectionSync()
        } else {
            syncSelectionState()
        }
    }

    private func scheduleVisibleSelectionSync() {
        pendingVisibleSelectionSync?.cancel()

        let workItem = DispatchWorkItem {
            guard isPanelVisible else { return }
            syncSelectionState()
        }
        pendingVisibleSelectionSync = workItem
        DispatchQueue.main.async(execute: workItem)
    }

    private func handlePanelVisibilityChange(_ notification: Notification) {
        guard let visible = notification.userInfo?["isVisible"] as? Bool else { return }
        handlePanelVisibilityChange(visible)
    }

    private func handlePanelVisibilityChange(_ visible: Bool) {
        guard isPanelVisible != visible else { return }
        isPanelVisible = visible

        if visible {
            sessionStore.removeMissingSites(keeping: appState.sites)
            scheduleVisibleSelectionSync()
        } else {
            pendingVisibleSelectionSync?.cancel()
            pendingVisibleSelectionSync = nil
            sessionStore.prepareForHiddenPanel(allSites: appState.sites, selectedSiteId: appState.selectedSiteId)
        }
    }

    private func currentURLPublisher(for coordinator: WebViewCoordinator?) -> AnyPublisher<String, Never> {
        guard let coordinator else {
            return Empty<String, Never>(completeImmediately: false).eraseToAnyPublisher()
        }

        return coordinator.$currentURL
            .dropFirst()
            .removeDuplicates()
            .debounce(for: .milliseconds(120), scheduler: RunLoop.main)
            .eraseToAnyPublisher()
    }

    private func pageTitlePublisher(for coordinator: WebViewCoordinator?) -> AnyPublisher<String, Never> {
        guard let coordinator else {
            return Empty<String, Never>(completeImmediately: false).eraseToAnyPublisher()
        }

        return coordinator.$pageTitle
            .removeDuplicates()
            .debounce(for: .milliseconds(120), scheduler: RunLoop.main)
            .eraseToAnyPublisher()
    }
}

private struct WebViewDeck: View {
    let sites: [WebSite]
    @ObservedObject var sessionStore: WebSessionStore
    let selectedSiteId: UUID?

    var body: some View {
        ZStack {
            if let selectedSite, let coordinator = sessionStore.loadedCoordinator(for: selectedSite.id) {
                WebContainerView(coordinator: coordinator)
                    .id(selectedSite.id)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var selectedSite: WebSite? {
        guard let selectedSiteId else { return nil }
        return sites.first { site in
            site.id == selectedSiteId &&
            !sessionStore.isSleeping(site.id) &&
            sessionStore.loadedCoordinator(for: site.id) != nil &&
            !site.url.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }
}

private struct LoadingPageView: View {
    let title: String
    let message: String

    var body: some View {
        ZStack {
            Color(nsColor: .windowBackgroundColor)
                .ignoresSafeArea()

            VStack(alignment: .leading, spacing: 14) {
                ProgressView()
                    .controlSize(.small)

                VStack(alignment: .leading, spacing: 6) {
                    Text(title)
                        .font(.system(size: 20, weight: .semibold))
                    Text(message)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: 420, alignment: .leading)
            .padding(.horizontal, 28)
        }
    }
}

private struct SnapshotRestoreView: View {
    let title: String
    let message: String
    let snapshot: NSImage

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            Image(nsImage: snapshot)
                .resizable()
                .interpolation(.high)
                .scaledToFill()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipped()
                .overlay {
                    LinearGradient(
                        colors: [
                            Color.black.opacity(0.10),
                            Color.black.opacity(0.28)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                }

            HStack(spacing: 12) {
                ProgressView()
                    .controlSize(.small)

                VStack(alignment: .leading, spacing: 4) {
                    Text(title)
                        .font(.system(size: 16, weight: .semibold))
                    Text(message)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .padding(18)
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
    }
}

private struct SleepingPageView: View {
    let site: WebSite
    let wake: () -> Void

    var body: some View {
        ZStack {
            Color(nsColor: .windowBackgroundColor)
                .ignoresSafeArea()

            VStack(alignment: .leading, spacing: 18) {
                Image(systemName: "moon.zzz.fill")
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(Color.accentColor)

                VStack(alignment: .leading, spacing: 8) {
                    Text(site.name)
                        .font(.system(size: 28, weight: .semibold, design: .rounded))
                    Text("This page is sleeping to reduce memory usage.")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(.secondary)
                }

                Button("Wake Page", action: wake)
                    .buttonStyle(.borderedProminent)
            }
            .frame(maxWidth: 420, alignment: .leading)
            .padding(.horizontal, 28)
            .padding(.vertical, 30)
            .background(
                RoundedRectangle(cornerRadius: 24, style: .continuous)
                    .fill(Color(nsColor: .controlBackgroundColor))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 24, style: .continuous)
                    .stroke(Color.primary.opacity(0.06), lineWidth: 1)
            )
            .padding(24)
        }
    }
}

private struct NewPageView: View {
    @EnvironmentObject var appState: AppState
    let webCoordinator: WebViewCoordinator
    @FocusState private var isAddressFocused: Bool
    @State private var addressText = ""

    private let quickLinks = [
        QuickLinkDefinition(title: "ChatGPT", subtitle: "chatgpt.com", symbol: "sparkles", value: "chatgpt.com"),
        QuickLinkDefinition(title: "Gmail", subtitle: "mail.google.com", symbol: "envelope.fill", value: "mail.google.com"),
        QuickLinkDefinition(title: "GitHub", subtitle: "github.com", symbol: "chevron.left.forwardslash.chevron.right", value: "github.com"),
        QuickLinkDefinition(title: "Notion", subtitle: "notion.so", symbol: "square.text.square", value: "notion.so")
    ]

    private var canOpenAddress: Bool {
        !addressText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        ZStack {
            Color(nsColor: .windowBackgroundColor)
                .ignoresSafeArea()

            Circle()
                .fill(Color.accentColor.opacity(0.10))
                .frame(width: 320, height: 320)
                .blur(radius: 90)
                .offset(x: -180, y: -160)
                .allowsHitTesting(false)

            Circle()
                .fill(Color(red: 0.92, green: 0.78, blue: 0.60).opacity(0.12))
                .frame(width: 280, height: 280)
                .blur(radius: 90)
                .offset(x: 210, y: 180)
                .allowsHitTesting(false)

            VStack {
                Spacer(minLength: 28)

                VStack(alignment: .leading, spacing: 26) {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("New Page")
                            .font(.system(size: 34, weight: .semibold, design: .rounded))
                            .foregroundStyle(Color.primary.opacity(0.92))

                        Text("Enter a link or start with a quick destination.")
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(.secondary)
                    }

                    VStack(alignment: .leading, spacing: 16) {
                        HStack(spacing: 12) {
                            Image(systemName: "magnifyingglass")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(.secondary)

                            TextField("Search or enter website name", text: $addressText)
                                .textFieldStyle(.plain)
                                .font(.system(size: 16, weight: .medium))
                                .focused($isAddressFocused)
                                .onSubmit(openAddress)

                            Button(action: openAddress) {
                                HStack(spacing: 6) {
                                    Text("Open")
                                    Image(systemName: "arrow.up.forward")
                                }
                                .font(.system(size: 13, weight: .semibold))
                                .padding(.horizontal, 12)
                                .padding(.vertical, 9)
                                .background(
                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        .fill(canOpenAddress ? Color.accentColor : Color.secondary.opacity(0.18))
                                )
                                .foregroundStyle(canOpenAddress ? Color.white : Color.secondary)
                            }
                            .buttonStyle(.plain)
                            .disabled(!canOpenAddress)
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 14)
                        .background(
                            RoundedRectangle(cornerRadius: 20, style: .continuous)
                                .fill(.regularMaterial)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 20, style: .continuous)
                                .stroke(Color.primary.opacity(0.08), lineWidth: 1)
                        )

                        Text("Press Return to open the current input.")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.secondary)
                    }

                    VStack(alignment: .leading, spacing: 12) {
                        Text("Quick Start")
                            .font(.system(size: 12, weight: .semibold))
                            .textCase(.uppercase)
                            .tracking(1.2)
                            .foregroundStyle(.secondary)

                        LazyVGrid(
                            columns: [GridItem(.adaptive(minimum: 150, maximum: 220), spacing: 12)],
                            alignment: .leading,
                            spacing: 12
                        ) {
                            ForEach(quickLinks) { link in
                                QuickLinkButton(link: link) {
                                    addressText = link.value
                                    openAddress()
                                }
                            }
                        }
                    }
                }
                .frame(maxWidth: 560, alignment: .leading)
                .padding(.horizontal, 28)
                .padding(.vertical, 30)
                .background(
                    RoundedRectangle(cornerRadius: 28, style: .continuous)
                        .fill(Color(nsColor: .controlBackgroundColor).opacity(0.88))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 28, style: .continuous)
                        .stroke(Color.primary.opacity(0.06), lineWidth: 1)
                )
                .shadow(color: Color.black.opacity(0.08), radius: 24, y: 14)

                Spacer()
            }
            .padding(24)
        }
        .onAppear {
            addressText = ""
            DispatchQueue.main.async {
                isAddressFocused = true
            }
        }
    }

    private func openAddress() {
        guard let resolved = AddressInputResolver.resolve(addressText),
              let url = URL(string: resolved)
        else { return }

        appState.syncCurrentPage(url: resolved)
        webCoordinator.load(url: url)
    }
}

private struct QuickLinkDefinition: Identifiable {
    let title: String
    let subtitle: String
    let symbol: String
    let value: String

    var id: String { value }
}

private struct QuickLinkButton: View {
    let link: QuickLinkDefinition
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 10) {
                Image(systemName: link.symbol)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Color.accentColor)

                VStack(alignment: .leading, spacing: 4) {
                    Text(link.title)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.primary)

                    Text(link.subtitle)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 74, alignment: .leading)
            .padding(16)
            .background(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(Color(nsColor: .windowBackgroundColor).opacity(0.92))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .stroke(Color.primary.opacity(0.06), lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
    }
}
