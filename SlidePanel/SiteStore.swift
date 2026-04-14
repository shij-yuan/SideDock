import Foundation

final class SiteStore {
    private let key = "SlidePanel.savedSites"
    private let queue = DispatchQueue(label: "SlidePanel.SiteStore")

    func load() -> [WebSite] {
        guard let data = UserDefaults.standard.data(forKey: key),
              let sites = try? JSONDecoder().decode([WebSite].self, from: data)
        else { return [] }
        return sites
    }

    func save(_ sites: [WebSite], immediately: Bool = false) {
        let snapshot = sites
        let write = { [key] in
            guard let data = try? JSONEncoder().encode(snapshot) else { return }
            UserDefaults.standard.set(data, forKey: key)
        }

        if immediately {
            queue.sync(execute: write)
        } else {
            queue.async(execute: write)
        }
    }
}
