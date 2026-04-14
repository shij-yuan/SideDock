import Foundation

struct WebSite: Identifiable, Codable, Hashable {
    let id: UUID
    var name: String
    var url: String
    var iconName: String
    var isTemporary: Bool

    init(
        id: UUID = UUID(),
        name: String,
        url: String,
        iconName: String = "globe",
        isTemporary: Bool = false
    ) {
        self.id = id
        self.name = name
        self.url = url
        self.iconName = iconName
        self.isTemporary = isTemporary
    }

    enum CodingKeys: String, CodingKey {
        case id
        case name
        case url
        case iconName
        case isTemporary
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        url = try container.decode(String.self, forKey: .url)
        iconName = try container.decodeIfPresent(String.self, forKey: .iconName) ?? "globe"
        isTemporary = try container.decodeIfPresent(Bool.self, forKey: .isTemporary) ?? false
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(name, forKey: .name)
        try container.encode(url, forKey: .url)
        try container.encode(iconName, forKey: .iconName)
        try container.encode(isTemporary, forKey: .isTemporary)
    }

    /// Favicon URL via Google's public service.
    var faviconURL: URL? {
        guard let host = URL(string: url)?.host else { return nil }
        return URL(string: "https://www.google.com/s2/favicons?domain=\(host)&sz=64")
    }

    static let defaultSites: [WebSite] = [
        WebSite(name: "ChatGPT", url: "https://chatgpt.com"),
        WebSite(name: "Gmail", url: "https://mail.google.com"),
        WebSite(name: "Notion", url: "https://notion.so"),
        WebSite(name: "GitHub", url: "https://github.com"),
        WebSite(name: "YouTube", url: "https://youtube.com"),
        WebSite(name: "Twitter / X", url: "https://x.com"),
    ]
}
