import Foundation

/// 已校验的主题描述、脚本及本地资源。
struct InstrumentThemePackage: Equatable {
    static let sizeLimit = 24 * 1024 * 1024

    enum Phase: String, Decodable, Equatable {
        case waitingCarPlay, waitingNavigation, navigating, arrived, loading, locating, rerouting, sample
    }

    struct Manifest: Decodable, Equatable {
        enum Source: String, CaseIterable, Decodable, Hashable {
            case navigation, gps, motion, media, vehicle, system, buttons, carplay, carplayExpand
        }

        enum Permission: String, Decodable, Hashable {
            case carPlay = "actions.carPlay"
            case carPlayExpand = "actions.carplayExpand"
            case startCarPlay = "actions.startCarPlay"
            case stopCarPlay = "actions.stopCarPlay"
            // Build 133 的主题仍可绘制。旧声明不授予操作权限。
            case legacySession = "carPlay.session"
            case legacyCommands = "carPlay.commands"
            case legacyStartup = "carPlay.startup"

            var title: String? {
                switch self {
                case .carPlay: return "发送 CarPlay 指令"
                case .carPlayExpand: return "控制 CarPlay 独立地图"
                case .startCarPlay: return "启动 CarPlay"
                case .stopCarPlay: return "停止 CarPlay"
                case .legacySession, .legacyCommands, .legacyStartup: return nil
                }
            }
        }

        struct Action: Decodable, Hashable {
            let id: String
            let title: String
        }

        struct Background: Decodable, Equatable {
            enum Fit: String, Decodable, Equatable { case cover, contain, stretch }
            let asset: String
            let fit: Fit?
            let poster: String?
        }

        struct BackgroundOverride: Decodable, Equatable {
            let allowedTypes: Set<String>

            func allows(_ ext: String) -> Bool {
                if ["png", "jpg", "jpeg", "webp", "heic"].contains(ext) { return allowedTypes.contains("image") }
                return ["mp4", "mov"].contains(ext) && allowedTypes.contains("video")
            }
        }

        let backgroundOverride: BackgroundOverride?
        let version: Int
        let name: String
        let identifier: String
        let themeVersion: String
        let minAppBuild: Int?
        let width: Int
        let height: Int
        let background: String
        let fps: Int?
        let sources: Set<Source>?
        let backgroundResource: Background?
        let pageCount: Int?
        let permissions: Set<Permission>?
        let actions: [Action]?

        var actionPermissionTitles: [String] {
            return (permissions ?? []).compactMap(\.title).sorted()
        }

        /// 供主题脚本读取的配置，使用与渲染器一致的默认值。
        var scriptValues: [String: Any] {
            let sourceFlags = Dictionary(uniqueKeysWithValues: Source.allCases.map {
                ($0.rawValue, sources?.contains($0) == true)
            })
            let backgroundValues: [String: Any] = [
                "asset": (backgroundResource?.asset).map { $0 as Any } ?? NSNull(),
                "fit": backgroundResource.map { ($0.fit ?? .cover).rawValue as Any } ?? NSNull(),
                "poster": (backgroundResource?.poster).map { $0 as Any } ?? NSNull()
            ]
            return [
                "version": version, "name": name, "identifier": identifier, "themeVersion": themeVersion,
                "minAppBuild": minAppBuild.map { $0 as Any } ?? NSNull(),
                "width": width, "height": height, "background": background, "fps": fps ?? 0,
                "pageCount": pageCount ?? 1, "sources": sourceFlags, "backgroundResource": backgroundValues
            ]
        }
    }

    let manifest: Manifest
    let script: String
    let resources: [String: Data]

    init(data: Data, appBuild: Int? = nil) throws {
        let entries = try InstrumentThemeArchive.read(data)
        guard let json = entries["manifest.json"], json.count <= 64 * 1024,
              let scriptData = entries["theme.js"], let source = String(data: scriptData, encoding: .utf8) else {
            throw Failure.archive
        }
        do { manifest = try JSONDecoder().decode(Manifest.self, from: json) }
        catch { throw Failure.manifest }
        guard manifest.version == 2 else { throw Failure.version }
        let actions = manifest.actions ?? []
        guard (200...2048).contains(manifest.width), (120...2048).contains(manifest.height),
              (1...48).contains(manifest.name.count), (1...24).contains(manifest.themeVersion.count),
              manifest.identifier.range(of: #"\A[A-Za-z0-9][A-Za-z0-9._-]{0,63}\z"#, options: .regularExpression) != nil,
              Self.colorValue(manifest.background) != nil, Self.validMinimumAppBuild(manifest.minAppBuild),
              (0...60).contains(manifest.fps ?? 0), (1...8).contains(manifest.pageCount ?? 1),
              actions.count <= 16, Set(actions.map(\.id)).count == actions.count,
              actions.allSatisfy({
                  $0.id.range(of: #"\A[A-Za-z][A-Za-z0-9_]{0,31}\z"#, options: .regularExpression) != nil &&
                  (1...32).contains($0.title.trimmingCharacters(in: .whitespacesAndNewlines).count) &&
                  $0.title.rangeOfCharacter(from: .controlCharacters) == nil
              }) else { throw Failure.manifest }

        let usesCarPlayExpand = manifest.sources?.contains(.carplayExpand) == true
        let controlsCarPlayExpand = manifest.permissions?.contains(.carPlayExpand) == true
        guard !controlsCarPlayExpand || usesCarPlayExpand else { throw Failure.manifest }
        let minimum = max(manifest.minAppBuild ?? 0, manifest.actionPermissionTitles.isEmpty ? 0 : 134,
                          usesCarPlayExpand ? 136 : 0, controlsCarPlayExpand ? 137 : 0,
                          manifest.sources?.contains(.motion) == true ? 138 : 0)
        if let appBuild, appBuild < minimum {
            throw Failure.requiresAppBuild(minimum)
        }
        resources = entries.filter { !["manifest.json", "theme.js"].contains($0.key) }
        let images = ["png", "jpg", "jpeg", "heic", "webp"]
        if let background = manifest.backgroundResource {
            guard resources[background.asset] != nil, (images + ["mp4", "mov"]).contains(Self.extensionOf(background.asset)) else {
                throw Failure.resource
            }
            if let poster = background.poster {
                guard resources[poster] != nil, images.contains(Self.extensionOf(poster)) else { throw Failure.resource }
            }
        }
        for (name, bytes) in resources {
            let ext = Self.extensionOf(name)
            let limit: Int
            if images.contains(ext) { limit = 4 * 1024 * 1024 }
            else if ext == "ttf" || ext == "otf" { limit = 1024 * 1024 }
            else if name == manifest.backgroundResource?.asset, ext == "mp4" || ext == "mov" { limit = 20 * 1024 * 1024 }
            else { throw Failure.resource }
            guard bytes.count <= limit else { throw Failure.resource }
        }
        script = try InstrumentThemeScript.validate(source, allowsCarPlay: manifest.sources?.contains(.carplay) == true,
                                                    allowsCarPlayExpand: usesCarPlayExpand,
                                                    allowsCarPlayExpandActions: controlsCarPlayExpand)
    }

    static func validMinimumAppBuild(_ build: Int?) -> Bool {
        guard let build else { return true }
        return (1...999_999_999).contains(build)
    }

    static func extensionOf(_ name: String) -> String {
        return (name as NSString).pathExtension.lowercased()
    }

    static func colorValue(_ value: String) -> UInt32? {
        guard value.utf8.count == 7, value.first == "#",
              value.dropFirst().utf8.allSatisfy({ (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) }) else {
            return nil
        }
        return UInt32(value.dropFirst(), radix: 16)
    }

    enum Failure: LocalizedError {
        case archive, manifest, version, script, resource
        case requiresAppBuild(Int)

        var errorDescription: String? {
            switch self {
            case .archive: return "主题包格式无效，请选择包含 manifest.json 和 theme.js 的新版无压缩 .dctheme 文件。"
            case .manifest: return "主题配置无效，请检查名称、画布尺寸、颜色、帧率和最低 App 构建号。"
            case .version: return "当前引擎需要新版主题包。"
            case .script: return "主题脚本无效，或使用了当前绘图引擎不支持的语法。"
            case .resource: return "主题图片、视频或字体无法读取，或超出了资源大小限制。"
            case .requiresAppBuild(let build): return "此主题需要 App Build \(build) 或更高版本，请更新 App。"
            }
        }
    }
}

/// 先保存经校验的副本，再原子切换当前选择。
struct InstrumentThemeBackgroundSelection {
    let directory: URL

    private var selection: URL { directory.appendingPathComponent("selection") }
    var hasSelection: Bool { FileManager.default.fileExists(atPath: selection.path) }

    func localBackground(for manifest: InstrumentThemePackage.Manifest) -> URL? {
        guard let name = try? String(contentsOf: selection, encoding: .utf8),
              name == (name as NSString).lastPathComponent,
              manifest.backgroundOverride?.allows(InstrumentThemePackage.extensionOf(name)) == true else { return nil }
        let url = directory.appendingPathComponent(name)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    func select(_ bytes: Data, ext: String, validate: () throws -> Void) throws {
        try validate()
        let manager = FileManager.default
        try manager.createDirectory(at: directory, withIntermediateDirectories: true)
        let previous = try? String(contentsOf: selection, encoding: .utf8)
        let target = directory.appendingPathComponent(UUID().uuidString).appendingPathExtension(ext)
        try bytes.write(to: target, options: .atomic)
        do {
            try target.lastPathComponent.write(to: selection, atomically: true, encoding: .utf8)
        } catch {
            try? manager.removeItem(at: target)
            throw error
        }
        if let previous, UUID(uuidString: (previous as NSString).deletingPathExtension) != nil,
           previous == (previous as NSString).lastPathComponent {
            try? manager.removeItem(at: directory.appendingPathComponent(previous))
        }
    }

    func restoreBackground() throws {
        let manager = FileManager.default
        if manager.fileExists(atPath: directory.path) { try manager.removeItem(at: directory) }
    }

}
