import CryptoKit
import Foundation
import UIKit

/// 管理已校验的主题包、封面、顺序和上一版本。
enum InstrumentThemeStore {
    private static let orderKey = "dashCastSecondaryScreenThemeOrder"
    private static let approvalsKey = "dashCastThemeActionApprovals"
    static let appBuild = (Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String).flatMap { Int($0) } ?? 0

    struct Theme {
        let id: String
        let manifest: InstrumentThemePackage.Manifest
        let file: URL
        let thumbnail: UIImage?
        let digest: String
        var name: String { manifest.name }
        var version: String { manifest.themeVersion }
        var canRollBack: Bool { FileManager.default.fileExists(atPath: file.appendingPathExtension("previous").path) }
        var actionsApproved: Bool {
            (UserDefaults.standard.dictionary(forKey: InstrumentThemeStore.approvalsKey)?[id] as? String) == digest
        }

        @MainActor
        func setActionsApproved(_ approved: Bool) {
            let defaults = UserDefaults.standard
            var approvals = defaults.dictionary(forKey: InstrumentThemeStore.approvalsKey) ?? [:]
            approvals[id] = approved ? digest : nil
            defaults.set(approvals, forKey: InstrumentThemeStore.approvalsKey)
        }

        var backgroundSelection: InstrumentThemeBackgroundSelection {
            let directory = file.deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("ThemeOverrides").appendingPathComponent(id)
            return InstrumentThemeBackgroundSelection(directory: directory)
        }

        var localBackground: URL? { backgroundSelection.localBackground(for: manifest) }

        func selectBackground(_ source: URL) throws {
            let ext = source.pathExtension.lowercased()
            let bytes = try InstrumentThemeStore.readBackground(source)
            try backgroundSelection.select(bytes, ext: ext) {
                try InstrumentThemeResources.validateLocal(bytes, ext: ext, manifest: manifest)
            }
        }

        func makeRenderer() throws -> InstrumentThemeRenderer {
            let data = try InstrumentThemeStore.read(file)
            guard InstrumentThemeStore.digest(data) == digest else { throw InstrumentThemePackage.Failure.archive }
            let package = try InstrumentThemePackage(data: data, appBuild: InstrumentThemeStore.appBuild)
            return try InstrumentThemeRenderer(package: package, localBackground: localBackground)
        }
    }

    // 本地背景单独限制，不走主题 ZIP 的大小判断。
    static func readBackground(_ source: URL) throws -> Data {
        let ext = source.pathExtension.lowercased()
        let isVideo = ["mp4", "mov"].contains(ext)
        let limit = isVideo
            ? InstrumentThemeResources.localVideoSizeLimit
            : InstrumentThemeResources.localImageSizeLimit
        let file = try FileHandle(forReadingFrom: source)
        defer { try? file.close() }
        let bytes = try file.read(upToCount: limit + 1) ?? Data()
        guard bytes.count <= limit else {
            let kind = isVideo ? "视频" : "图片"
            throw NSError(
                domain: "DashCast.ThemeBackground",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "背景\(kind)不能超过 \(limit / (1024 * 1024)) MiB。"]
            )
        }
        return bytes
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
        let themes = files.compactMap { load(file: $0) }
        let sorted = themes.sorted {
            let order = $0.name.localizedStandardCompare($1.name)
            return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
        }
        var remaining = Dictionary(uniqueKeysWithValues: sorted.map { ($0.id, $0) })
        let arranged = (UserDefaults.standard.stringArray(forKey: orderKey) ?? []).compactMap { remaining.removeValue(forKey: $0) }
        return arranged + sorted.filter { remaining[$0.id] != nil }
    }

    static func load(id: String) -> Theme? {
        guard let file = file(for: id) else { return nil }
        return load(file: file)
    }

    static func exists(id: String) -> Bool {
        guard let file = file(for: id) else { return false }
        return FileManager.default.fileExists(atPath: file.path)
    }

    private static func file(for id: String) -> URL? {
        guard id.range(of: #"\Atheme-[0-9a-f]{64}\z"#, options: .regularExpression) != nil,
              let directory = try? location() else { return nil }
        return directory.appendingPathComponent(id).appendingPathExtension("dctheme")
    }

    private static func load(file: URL) -> Theme? {
        guard file.pathExtension == "dctheme", let data = try? read(file),
              let package = try? InstrumentThemePackage(data: data) else { return nil }
        let id = identifier(package.manifest)
        guard file.lastPathComponent == id + ".dctheme" else { return nil }
        let thumbnail = UIImage(contentsOfFile: file.appendingPathExtension("png").path)
        return Theme(id: id, manifest: package.manifest, file: file, thumbnail: thumbnail, digest: digest(data))
    }

    static func install(_ data: Data, matching entry: InstrumentThemeCatalog.Entry? = nil) throws -> Theme {
        if let minimum = entry?.minAppBuild, appBuild < minimum {
            throw InstrumentThemePackage.Failure.requiresAppBuild(minimum)
        }
        let package = try InstrumentThemePackage(data: data, appBuild: appBuild)
        if let entry, entry.id != package.manifest.identifier || entry.version != package.manifest.themeVersion {
            throw InstrumentThemeCatalog.Failure.mismatchedPackage
        }
        let renderer = try InstrumentThemeRenderer(package: package)
        let thumbnail = renderer.thumbnail()
        let directory = try location(create: true)
        let id = identifier(package.manifest)
        let file = directory.appendingPathComponent(id).appendingPathExtension("dctheme")
        let previous = file.appendingPathExtension("previous")
        if let existing = try? read(file), existing != data,
           (try? InstrumentThemePackage(data: existing)) != nil {
            try existing.write(to: previous, options: .atomic)
        }
        try data.write(to: file, options: .atomic)
        if let bytes = thumbnail?.pngData() { try? bytes.write(to: file.appendingPathExtension("png"), options: .atomic) }
        return Theme(id: id, manifest: package.manifest, file: file, thumbnail: thumbnail, digest: digest(data))
    }

    static func rollBack(_ theme: Theme) throws -> Theme {
        return try install(read(theme.file.appendingPathExtension("previous")))
    }

    static func saveOrder(_ ids: [String]) {
        UserDefaults.standard.set(ids, forKey: orderKey)
    }

    @MainActor
    static func remove(_ theme: Theme) throws {
        let manager = FileManager.default
        try theme.backgroundSelection.restoreBackground()
        for file in [theme.file, theme.file.appendingPathExtension("previous"), theme.file.appendingPathExtension("png")] {
            if manager.fileExists(atPath: file.path) { try manager.removeItem(at: file) }
        }
        theme.setActionsApproved(false)
    }

    private static func digest(_ data: Data) -> String {
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    static func download(_ url: URL) async throws -> Data {
        let (bytes, _) = try await fetch(url, limit: InstrumentThemePackage.sizeLimit)
        return bytes
    }

    static func fetch(_ url: URL, limit: Int) async throws -> (Data, URL) {
        guard InstrumentThemeCatalog.validHTTPS(url) else { throw DownloadFailure.invalidURL }
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 20
        config.timeoutIntervalForResource = 120
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let (stream, response) = try await session.bytes(from: url)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              let finalURL = http.url, InstrumentThemeCatalog.validHTTPS(finalURL) else { throw DownloadFailure.response }
        guard response.expectedContentLength <= Int64(limit) else { throw InstrumentThemePackage.Failure.archive }
        var bytes = Data()
        if response.expectedContentLength > 0 { bytes.reserveCapacity(Int(response.expectedContentLength)) }
        for try await byte in stream {
            guard bytes.count < limit else { throw InstrumentThemePackage.Failure.archive }
            bytes.append(byte)
        }
        return (bytes, finalURL)
    }

    private static func identifier(_ manifest: InstrumentThemePackage.Manifest) -> String {
        let hash = SHA256.hash(data: Data(manifest.identifier.utf8)).map { String(format: "%02x", $0) }.joined()
        return "theme-" + hash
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
