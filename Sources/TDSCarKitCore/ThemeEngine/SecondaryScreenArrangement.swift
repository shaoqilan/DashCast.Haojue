import Foundation

/// nil 表示始终排在首位的 CarPlay，存储中只保存后续的主题。
struct SecondaryScreenArrangement: Codable, Equatable {
    private(set) var themes: [String] = []
    private(set) var defaultTheme: String?
    private static let key = "dashCastSecondaryScreenArrangement"

    static func load() -> Self {
        guard let bytes = UserDefaults.standard.data(forKey: key),
              var value = try? JSONDecoder().decode(Self.self, from: bytes) else { return Self() }
        var seen = Set<String>()
        value.themes = value.themes.filter { seen.insert($0).inserted }
        if let id = value.defaultTheme, !value.themes.contains(id) { value.defaultTheme = nil }
        return value
    }

    func save() {
        if let bytes = try? JSONEncoder().encode(self) { UserDefaults.standard.set(bytes, forKey: Self.key) }
    }

    mutating func add(_ ids: [String]) {
        var seen = Set(themes)
        themes.append(contentsOf: ids.filter { seen.insert($0).inserted })
    }

    mutating func move(_ theme: String, toPositionOf target: String) {
        guard theme != target, let from = themes.firstIndex(of: theme), let to = themes.firstIndex(of: target) else { return }
        themes.remove(at: from)
        themes.insert(theme, at: to)
    }

    mutating func remove(_ id: String) {
        themes.removeAll { $0 == id }
        if defaultTheme == id { defaultTheme = nil }
    }

    mutating func toggleDefault(_ id: String) {
        guard themes.contains(id) else { return }
        defaultTheme = defaultTheme == id ? nil : id
    }

    func next(after active: String?) -> String? {
        guard let active, let index = themes.firstIndex(of: active) else { return themes.first }
        let following = themes.index(after: index)
        return following < themes.endIndex ? themes[following] : nil
    }
}
