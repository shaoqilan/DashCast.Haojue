import Foundation

/// 已校验的实验主题、图层配置及导航脚本。
struct InstrumentThemePackage: Equatable {
    static let sizeLimit = 128 * 1024

    enum Phase: String, Decodable, Equatable {
        case waitingCarPlay, waitingNavigation, navigating, arrived, loading, locating, rerouting, sample
    }

    struct Manifest: Decodable, Equatable {
        let version: Int
        let name: String
        let identifier: String?
        let themeVersion: String?
        let width: Int
        let height: Int
        let background: String
        let layers: [Layer]
    }

    struct Layer: Decodable, Equatable {
        enum Kind: String, Decodable, Equatable { case rectangle, text, symbol, lanes }
        enum Alignment: String, Decodable, Equatable { case left, center, right }

        let kind: Kind
        let x: Int
        let y: Int
        let width: Int
        let height: Int
        let color: String
        let value: String?
        let binding: String?
        let fontSize: Int?
        let radius: Int?
        let bold: Bool?
        let align: Alignment?
        let when: Phase?
    }

    let manifest: Manifest
    let script: String
    let bindings: Set<String>

    init(data: Data) throws {
        let entries = try InstrumentThemeArchive.read(data)
        guard let json = entries["theme.json"], let scriptData = entries["theme.js"],
              let source = String(data: scriptData, encoding: .utf8) else { throw Failure.archive }
        do { manifest = try JSONDecoder().decode(Manifest.self, from: json) }
        catch { throw Failure.manifest }
        guard manifest.version == 1 else { throw Failure.version }
        guard (200...2048).contains(manifest.width), (120...2048).contains(manifest.height),
              (1...32).contains(manifest.layers.count), (1...48).contains(manifest.name.count),
              Self.colorValue(manifest.background) != nil else { throw Failure.manifest }
        if let identifier = manifest.identifier,
           identifier.range(of: #"\A[A-Za-z0-9][A-Za-z0-9._-]{0,63}\z"#, options: .regularExpression) == nil {
            throw Failure.manifest
        }
        if let version = manifest.themeVersion, !(1...24).contains(version.count) { throw Failure.manifest }

        let validated = try Self.validateScript(source)
        script = validated.body
        bindings = validated.outputs
        for layer in manifest.layers {
            guard (0..<manifest.width).contains(layer.x), (0..<manifest.height).contains(layer.y),
                  (1...(manifest.width - layer.x)).contains(layer.width),
                  (1...(manifest.height - layer.y)).contains(layer.height),
                  Self.colorValue(layer.color) != nil, (0...128).contains(layer.radius ?? 0) else { throw Failure.manifest }
            if layer.kind == .text || layer.kind == .symbol {
                let validReference = layer.binding.map { bindings.contains($0) } ?? false
                let validLiteral = layer.value.map { (1...160).contains($0.count) } ?? false
                guard (validReference && layer.value == nil || validLiteral && layer.binding == nil),
                      (8...180).contains(layer.fontSize ?? 32) else { throw Failure.manifest }
            }
        }
    }

    static func colorValue(_ value: String) -> UInt32? {
        guard value.utf8.count == 7, value.first == "#",
              value.dropFirst().utf8.allSatisfy({ (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) }) else {
            return nil
        }
        return UInt32(value.dropFirst(), radix: 16)
    }

    /// 允许主题生成绑定值，脚本只访问明确提供的字符串字段并拼接或回退。
    static func validateScript(_ source: String) throws -> (body: String, outputs: Set<String>) {
        guard source.utf8.count <= 8192 else { throw Failure.script }
        let lines = source.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        guard (4...27).contains(lines.count), lines.first == "function render(nav) {", lines[1] == "return {",
              lines[lines.count - 2] == "};", lines.last == "}" else { throw Failure.script }
        let property = #"[A-Za-z][A-Za-z0-9_]{0,31}"#
        let field = #"nav\.(?:phase|title|headline|instruction|road|symbol|remainingDistance|remainingTime|arrivalTime)"#
        let literal = #""(?:[^"\\\x00-\x1f\u2028\u2029]|\\(?:["\\/bfnrt]|u[0-9A-Fa-f]{4})){0,160}""#
        let operand = "(?:\(field)|\(literal))"
        let value = operand + #"(?: +(?>\|\||\+) +"# + operand + #"){0,3}"#
        let condition = #"nav\.phase +=== +"# + literal + #" +\? +"# + value + #" +: +"# + value
        let choices = "(?:\(condition)|\(value))"
        let pattern = #"\A("# + property + #") *: *("# + choices + #") *,?\z"#
        let expression = try NSRegularExpression(pattern: pattern)
        var normalized: [String] = []
        var keys: Set<String> = []
        for line in lines.dropFirst(2).dropLast(2) {
            guard let match = expression.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)),
                  let keyRange = Range(match.range(at: 1), in: line), let valueRange = Range(match.range(at: 2), in: line),
                  keys.insert(String(line[keyRange])).inserted else { throw Failure.script }
            normalized.append("\(line[keyRange]): \(line[valueRange])")
        }
        return ("function render(nav) { return {\(normalized.joined(separator: ","))}; }", keys)
    }

    enum Failure: LocalizedError {
        case archive, manifest, version, script

        var errorDescription: String? {
            switch self {
            case .archive: return "主题包格式无效。请选择包含 theme.json 和 theme.js 的无压缩 .dctheme 文件。"
            case .manifest: return "主题布局无效，请检查画布尺寸、颜色和图层配置。"
            case .version: return "当前版本不支持这个主题包版本。"
            case .script: return "主题脚本无效。当前支持导航字段、文字拼接、回退和导航状态判断。"
            }
        }
    }
}
