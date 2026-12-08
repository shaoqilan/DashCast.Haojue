import Foundation

/// 用户配置的主题商店索引，只提供包的元数据和下载地址。
enum InstrumentThemeCatalog {
    struct Entry: Decodable, Equatable {
        let id: String
        let name: String
        let version: String
        let url: String
        let description: String?
        let minAppBuild: Int?

        func downloadURL(relativeTo source: URL) -> URL? {
            guard !url.isEmpty, let address = URL(string: url, relativeTo: source)?.absoluteURL,
                  InstrumentThemeCatalog.validHTTPS(address) else { return nil }
            return address
        }
    }

    struct Listing {
        let source: URL
        let entries: [Entry]
    }

    private struct Catalog: Decodable { let themes: [Entry] }
    private static let key = "dashCastInstrumentThemeCatalogURL"

    static var address: URL? {
        get { return UserDefaults.standard.string(forKey: key).flatMap { URL(string: $0) } }
        set { UserDefaults.standard.set(newValue?.absoluteString, forKey: key) }
    }

    static func validHTTPS(_ url: URL) -> Bool {
        return url.scheme?.lowercased() == "https" && url.host?.isEmpty == false && url.user == nil && url.password == nil
    }

    static func load(_ url: URL) async throws -> Listing {
        let (bytes, source) = try await InstrumentThemeStore.fetch(url, limit: 1024 * 1024)
        let decoder = JSONDecoder()
        let entries: [Entry]
        if let catalog = try? decoder.decode(Catalog.self, from: bytes) { entries = catalog.themes }
        else if let list = try? decoder.decode([Entry].self, from: bytes) { entries = list }
        else { throw Failure.invalidCatalog }
        var unique = Set<String>()
        guard entries.count <= 500, entries.allSatisfy({
            (1...48).contains($0.name.count) && (1...24).contains($0.version.count) &&
                InstrumentThemePackage.validMinimumAppBuild($0.minAppBuild) &&
                $0.id.range(of: #"\A[A-Za-z0-9][A-Za-z0-9._-]{0,63}\z"#, options: .regularExpression) != nil &&
                unique.insert($0.id).inserted && $0.downloadURL(relativeTo: source) != nil
        }) else { throw Failure.invalidCatalog }
        return Listing(source: source, entries: entries)
    }

    enum Failure: LocalizedError {
        case invalidCatalog, mismatchedPackage

        var errorDescription: String? {
            switch self {
            case .invalidCatalog: return "主题源返回的 JSON 格式或下载地址无效。"
            case .mismatchedPackage: return "下载的主题标识或版本与商店列表不一致。"
            }
        }
    }
}
