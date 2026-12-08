import Foundation

/// 将已验证的主题保存在应用支持目录，单独记录当前选择。
enum InstrumentThemeStore {
    private static let preference = "dashCastExperimentUsesInstalledTheme"

    static var selected: Bool {
        get { UserDefaults.standard.bool(forKey: preference) }
        set { UserDefaults.standard.set(newValue, forKey: preference) }
    }

    static func read(_ source: URL) throws -> Data {
        let file = try FileHandle(forReadingFrom: source)
        defer { try? file.close() }
        let bytes = try file.read(upToCount: InstrumentThemePackage.sizeLimit + 1) ?? Data()
        guard bytes.count <= InstrumentThemePackage.sizeLimit else { throw InstrumentThemePackage.Failure.archive }
        return bytes
    }

    static func load() throws -> InstrumentThemeRenderer? {
        let path = try location(create: false)
        guard FileManager.default.fileExists(atPath: path.path) else { return nil }
        return try InstrumentThemeRenderer(package: InstrumentThemePackage(data: read(path)))
    }

    static func install(_ data: Data) throws -> InstrumentThemeRenderer {
        let renderer = try InstrumentThemeRenderer(package: InstrumentThemePackage(data: data))
        let path = try location(create: true)
        try data.write(to: path, options: .atomic)
        selected = true
        return renderer
    }

    private static func location(create: Bool) throws -> URL {
        let manager = FileManager.default
        let base = try manager.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: create)
        let directory = base.appendingPathComponent("InstrumentThemes", isDirectory: true)
        if create { try manager.createDirectory(at: directory, withIntermediateDirectories: true) }
        return directory.appendingPathComponent("installed.dctheme")
    }
}
