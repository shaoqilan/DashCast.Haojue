import CryptoKit
import Foundation
import UIKit

/// 从文件或网络安装主题，保留旧实验主题并生成与实际绘制一致的预览。
enum InstrumentThemeStore {
    private static let orderKey = "dashCastSecondaryScreenThemeOrder"

    struct Theme {
        let id: String
        let renderer: InstrumentThemeRenderer

        var name: String { renderer.package.manifest.name }
        var version: String? { renderer.package.manifest.themeVersion }

        func image(for content: RouteGuidanceDashboard.Content, size: InstrumentVideoProfile.Size) -> UIImage? {
            return renderer.image(for: content, size: size)
        }
    }

    static func read(_ source: URL) throws -> Data {
        let file = try FileHandle(forReadingFrom: source)
        defer { try? file.close() }
        let bytes = try file.read(upToCount: InstrumentThemePackage.sizeLimit + 1) ?? Data()
        guard bytes.count <= InstrumentThemePackage.sizeLimit else { throw InstrumentThemePackage.Failure.archive }
        return bytes
    }

    static func load() -> [Theme] {
        guard let directory = try? location() else { return [] }
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        var themes: [String: Theme] = [:]
        for file in files where file.pathExtension == "dctheme" && file.lastPathComponent != "installed.dctheme" {
            guard let data = try? read(file), let theme = try? decode(data), file.lastPathComponent == theme.id + ".dctheme" else { continue }
            themes[theme.id] = theme
        }
        let legacy = directory.appendingPathComponent("installed.dctheme")
        if let data = try? read(legacy), let theme = try? decode(data), themes[theme.id] == nil {
            let target = directory.appendingPathComponent(theme.id + ".dctheme")
            try? data.write(to: target, options: .atomic)
            themes[theme.id] = theme
        }
        let sorted = themes.values.sorted {
            let order = $0.name.localizedStandardCompare($1.name)
            return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
        }
        var remaining = Dictionary(uniqueKeysWithValues: sorted.map { ($0.id, $0) })
        let arranged = (UserDefaults.standard.stringArray(forKey: orderKey) ?? []).compactMap { remaining.removeValue(forKey: $0) }
        return arranged + sorted.filter { remaining[$0.id] != nil }
    }

    static func install(_ data: Data) throws -> Theme {
        let theme = try decode(data)
        let directory = try location(create: true)
        try data.write(to: directory.appendingPathComponent(theme.id + ".dctheme"), options: .atomic)
        return theme
    }

    static func saveOrder(_ ids: [String]) {
        UserDefaults.standard.set(ids, forKey: orderKey)
    }

    static func remove(_ theme: Theme) throws {
        let directory = try location()
        let manager = FileManager.default
        let legacy = directory.appendingPathComponent("installed.dctheme")
        if let bytes = try? read(legacy), let old = try? decode(bytes), old.id == theme.id {
            try manager.removeItem(at: legacy)
        }
        let path = directory.appendingPathComponent(theme.id + ".dctheme")
        if manager.fileExists(atPath: path.path) { try manager.removeItem(at: path) }
    }

    static func download(_ url: URL) async throws -> Data {
        guard url.scheme?.lowercased() == "https", url.host != nil else { throw DownloadFailure.invalidURL }
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 20
        config.timeoutIntervalForResource = 40
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let (stream, response) = try await session.bytes(from: url)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              http.url?.scheme?.lowercased() == "https" else { throw DownloadFailure.response }
        let limit = InstrumentThemePackage.sizeLimit
        guard response.expectedContentLength <= Int64(limit) else { throw InstrumentThemePackage.Failure.archive }
        var bytes = Data()
        for try await byte in stream {
            guard bytes.count < limit else { throw InstrumentThemePackage.Failure.archive }
            bytes.append(byte)
        }
        return bytes
    }

    private static func decode(_ data: Data) throws -> Theme {
        let package = try InstrumentThemePackage(data: data)
        let key = package.manifest.identifier.map { Data($0.utf8) } ?? data
        let hash = SHA256.hash(data: key).map { String(format: "%02x", $0) }.joined()
        let id = (package.manifest.identifier == nil ? "legacy-" : "theme-") + hash
        return Theme(id: id, renderer: try InstrumentThemeRenderer(package: package))
    }

    private static func location(create: Bool = false) throws -> URL {
        let manager = FileManager.default
        let base = try manager.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: create)
        let directory = base.appendingPathComponent("InstrumentThemes", isDirectory: true)
        if create { try manager.createDirectory(at: directory, withIntermediateDirectories: true) }
        return directory
    }

    private enum DownloadFailure: LocalizedError {
        case invalidURL, response

        var errorDescription: String? {
            switch self {
            case .invalidURL: return "请输入以 https:// 开头的主题包地址。"
            case .response: return "未能下载主题包，请检查链接是否指向可下载的文件。"
            }
        }
    }
}
