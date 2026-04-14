import AppKit
import SwiftUI

// MARK: - Icon Strip

struct IconStripView: View {
    @EnvironmentObject var appState: AppState
    @ObservedObject var sessionStore: WebSessionStore

    var body: some View {
        VStack(spacing: 0) {
            Spacer().frame(height: 6)

            ScrollView(.vertical, showsIndicators: false) {
                LazyVStack(spacing: 2) {
                    ForEach(appState.sites) { site in
                        SiteIcon(
                            site: site,
                            isSelected: appState.selectedSiteId == site.id,
                            isMuted: sessionStore.isMuted(site.id),
                            isSleeping: sessionStore.isSleeping(site.id)
                        )
                            .contentShape(Rectangle())
                            .onTapGesture {
                                _ = sessionStore.activate(site, allSites: appState.sites)
                                appState.selectSite(site)
                            }
                            .contextMenu {
                                Button {
                                    sessionStore.goBack(site.id)
                                } label: {
                                    Label("Back", systemImage: "chevron.left")
                                }
                                .disabled(!sessionStore.canGoBack(site.id))

                                Button {
                                    sessionStore.goForward(site.id)
                                } label: {
                                    Label("Forward", systemImage: "chevron.right")
                                }
                                .disabled(!sessionStore.canGoForward(site.id))

                                Button {
                                    sessionStore.reload(site)
                                } label: {
                                    Label("Refresh", systemImage: "arrow.clockwise")
                                }
                                .disabled(site.url.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                                Divider()

                                Button {
                                    sessionStore.toggleMute(for: site.id)
                                } label: {
                                    Label(
                                        sessionStore.isMuted(site.id) ? "Unmute" : "Mute",
                                        systemImage: sessionStore.isMuted(site.id) ? "speaker.wave.2" : "speaker.slash"
                                    )
                                }
                                .disabled(!canToggleSessionState(for: site))

                                Button {
                                    if sessionStore.isSleeping(site.id) {
                                        _ = sessionStore.activate(site, allSites: appState.sites)
                                    } else {
                                        sessionStore.sleep(site.id)
                                    }
                                } label: {
                                    Label(
                                        sessionStore.isSleeping(site.id) ? "Wake" : "Sleep",
                                        systemImage: sessionStore.isSleeping(site.id) ? "sun.max" : "moon.zzz"
                                    )
                                }
                                .disabled(!canSleep(site))

                                Divider()

                                Button(role: .destructive) {
                                    appState.removeSite(site)
                                } label: {
                                    Label("Close", systemImage: "xmark")
                                }
                            }
                    }
                }
                .padding(.horizontal, 3)
            }

            Spacer()
            Divider().padding(.horizontal, 4)

            VStack(spacing: 2) {
                IconBarButton(icon: "plus", tip: "New page") {
                    appState.openNewPage()
                }
                IconBarButton(
                    icon: appState.autoHidePanel ? "pin.slash" : "pin.fill",
                    tip: appState.autoHidePanel ? "Pin panel (stay visible)" : "Unpin panel (auto-hide)"
                ) {
                    appState.updateAutoHidePanel(!appState.autoHidePanel)
                }
                IconBarButton(
                    icon: appState.isShowingSettings ? "xmark.circle" : "gearshape",
                    tip: appState.isShowingSettings ? "Close settings" : "Settings"
                ) {
                    if appState.isShowingSettings {
                        appState.closeSettings()
                    } else {
                        appState.openSettings()
                    }
                }
            }
            .padding(.vertical, 5)
        }
        .frame(width: 36)
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.6))
    }

    private func canSleep(_ site: WebSite) -> Bool {
        sessionStore.isSleeping(site.id) || sessionStore.loadedCoordinator(for: site.id) != nil
    }

    private func canToggleSessionState(for site: WebSite) -> Bool {
        sessionStore.isSleeping(site.id) || sessionStore.loadedCoordinator(for: site.id) != nil
    }
}

// MARK: - Site Icon (Favicon from web)

struct SiteIcon: View {
    let site: WebSite
    let isSelected: Bool
    let isMuted: Bool
    let isSleeping: Bool

    var body: some View {
        HStack(spacing: 0) {
            RoundedRectangle(cornerRadius: 1.5)
                .fill(isSelected ? Color.accentColor : Color.clear)
                .frame(width: 2.5)

            Spacer()

            faviconView
                .frame(width: 16, height: 16)

            Spacer()
        }
        .frame(width: 36, height: 28)
        .background(
            RoundedRectangle(cornerRadius: 5)
                .fill(isSelected ? Color.accentColor.opacity(0.12) : Color.clear)
                .padding(.horizontal, 3)
        )
        .overlay(alignment: .bottomTrailing) {
            if isSleeping || isMuted {
                Image(systemName: isSleeping ? "moon.fill" : "speaker.slash.fill")
                    .font(.system(size: 6, weight: .bold))
                    .foregroundStyle(.white)
                    .padding(2.5)
                    .background(
                        Circle()
                            .fill(isSleeping ? Color.indigo : Color.secondary)
                    )
                    .offset(x: -5, y: -4)
            }
        }
        .help(helpText)
    }

    @ViewBuilder
    private var faviconView: some View {
        if let faviconURL = site.faviconURL {
            AsyncImage(url: faviconURL) { phase in
                switch phase {
                case .success(let image):
                    image.resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                        .clipShape(RoundedRectangle(cornerRadius: 4))
                case .failure:
                    fallbackIcon
                default:
                    ProgressView()
                        .scaleEffect(0.4)
                        .frame(width: 16, height: 16)
                }
            }
        } else {
            fallbackIcon
        }
    }

    private var fallbackIcon: some View {
        Image(systemName: site.iconName)
            .font(.system(size: 11))
            .foregroundColor(isSelected ? .accentColor : .secondary)
    }

    private var helpText: String {
        if isSleeping {
            return "\(site.name) (Sleeping)"
        }
        if isMuted {
            return "\(site.name) (Muted)"
        }
        return site.name
    }
}

// MARK: - Icon Bar Button

struct IconBarButton: View {
    let icon: String
    let tip: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 10))
                .frame(width: 24, height: 22)
        }
        .buttonStyle(.plain)
        .foregroundColor(.secondary)
        .help(tip)
    }
}
