import Foundation

/// 将发布包中的有限 JavaScript 语句规范化，禁止循环、动态属性和宿主对象访问。
enum InstrumentThemeScript {
    static let drawingMethods = [
        "clear", "rect", "line", "circle", "arc", "path", "text", "symbol", "lanes", "image",
        "linearGradient", "radialGradient", "setAlpha", "translate", "rotate", "scale", "clip", "shadow", "save", "restore"
    ]
    private static let functions = Set([
        "Math.abs", "Math.round", "Math.floor", "Math.ceil", "Math.min", "Math.max", "Math.sin", "Math.cos", "Math.exp",
        "Animation.blink", "Animation.pulse", "Animation.lerp", "Animation.smooth", "Animation.easeInOut",
        "Animation.easeOutBounce", "Animation.colorLerp", "Animation.fixed"
    ])
    private static let fields = Set([
        "true", "false", "null", "Math.PI", "frame.time", "frame.deltaTime", "frame.pageTime",
        "data.navigation.active", "data.navigation.phase", "data.navigation.title", "data.navigation.direction",
        "data.navigation.distance", "data.navigation.distanceText", "data.navigation.instruction", "data.navigation.currentRoad",
        "data.navigation.nextRoad", "data.navigation.remainingDistance", "data.navigation.remainingDistanceText",
        "data.navigation.remainingTime", "data.navigation.remainingTimeText", "data.navigation.arrivalTime",
        "data.gps.available", "data.gps.speed", "data.gps.displaySpeed", "data.gps.heading", "data.gps.altitude", "data.gps.latitude", "data.gps.longitude",
        "data.media.title", "data.media.artist", "data.media.playing", "data.vehicle.available", "data.vehicle.rpm",
        "data.vehicle.gear", "data.vehicle.fuel", "data.system.time", "data.system.darkMode", "data.system.battery",
        "data.system.instrumentConnected", "data.system.carPlayConnected", "data.event.key",
        "data.event.page", "data.event.previousPage", "data.event.sequence"
    ])
    private static let token = try? NSRegularExpression(pattern:
        #"(?:[ \t]+|"(?:[^"\\\x00-\x1f\u2028\u2029]|\\["\\nrt]){0,160}"|[A-Za-z_][A-Za-z_0-9]*(?:\.[A-Za-z_][A-Za-z_0-9]*)*|[0-9]{1,8}(?:\.[0-9]{1,8})?|===|!==|<=|>=|&&|\|\||[()+,*/%?:!<>-])"#)
    private static let variable = try? NSRegularExpression(pattern: #"^const (v_[A-Za-z0-9_]{1,24}) = (.+);$"#)
    private static let stateField = try? NSRegularExpression(pattern: #"\Aframe\.state\.v_[A-Za-z0-9_]{1,24}\z"#)

    private enum Entry: String, Hashable {
        case render = "function render(ctx, data, frame) {"
        case start = "function onStart(state, data) {"

        var receiver: String { self == .render ? "ctx" : "state" }
        var methods: [String] { self == .render ? InstrumentThemeScript.drawingMethods : ["set", "setPage"] }
    }

    static func validate(_ source: String) throws -> String {
        let failure = InstrumentThemePackage.Failure.script
        guard source.utf8.count <= 24_576 else { throw failure }
        let lines = source.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix("//") }
        guard (3...164).contains(lines.count) else { throw failure }
        var remaining = lines[...]
        var entries: Set<Entry> = []
        var result: [String] = []
        while let header = remaining.first {
            guard let entry = Entry(rawValue: header), entries.insert(entry).inserted,
                  let end = remaining.firstIndex(of: "}") else { throw failure }
            let body = remaining[remaining.index(after: remaining.startIndex)..<end]
            guard entry == .render ? (1...128).contains(body.count) : body.count <= 32 else { throw failure }
            result.append(header)
            result.append(contentsOf: try validateBody(body, entry: entry))
            result.append("}")
            remaining = remaining[remaining.index(after: end)...]
        }
        guard entries.contains(.render) else { throw failure }
        return result.joined(separator: "\n")
    }

    private static func validateBody(_ lines: ArraySlice<String>, entry: Entry) throws -> [String] {
        let failure = InstrumentThemePackage.Failure.script
        var locals: Set<String> = []
        var result: [String] = []
        let prefix = entry.receiver + "."
        for line in lines {
            if let match = variable?.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)),
               let nameRange = Range(match.range(at: 1), in: line), let valueRange = Range(match.range(at: 2), in: line) {
                let name = String(line[nameRange])
                guard locals.count < 24, !locals.contains(name),
                      let value = expression(String(line[valueRange]), locals: locals, entry: entry) else { throw failure }
                // 所有局部变量均保存有限数值，避免脚本通过重复拼接放大字符串。
                locals.insert(name)
                result.append("const \(name) = Animation.finite((\(value)));")
                continue
            }
            var call = line
            var condition = ""
            if line.hasPrefix("if ("), let split = line.range(of: ") " + prefix, options: .backwards) {
                guard let predicate = expression(String(line[line.index(line.startIndex, offsetBy: 4)..<split.lowerBound]),
                                                 locals: locals, entry: entry) else {
                    throw failure
                }
                condition = "if (\(predicate)) "
                call = prefix + String(line[split.upperBound...])
            }
            guard call.hasPrefix(prefix), call.hasSuffix(");"), let open = call.firstIndex(of: "(") else { throw failure }
            let method = String(call[call.index(call.startIndex, offsetBy: prefix.count)..<open])
            let arguments = String(call[call.index(after: open)..<call.index(call.endIndex, offsetBy: -2)])
            guard entry.methods.contains(method), let value = expression(arguments, locals: locals, entry: entry) else { throw failure }
            result.append("\(condition)\(prefix)\(method)(\(value));")
        }
        return result
    }

    private static func expression(_ input: String, locals: Set<String>, entry: Entry) -> String? {
        let input = input as NSString
        var position = 0
        var tokens: [String] = []
        while position < input.length, tokens.count < 96 {
            guard let match = token?.firstMatch(in: input as String, options: [.anchored],
                                                range: NSRange(location: position, length: input.length - position)),
                  match.range.location == position else { return nil }
            position += match.range.length
            let item = input.substring(with: match.range)
            if item.first == " " || item.first == "\t" { continue }
            if item.first?.isLetter == true || item.first == "_" {
                if item.hasPrefix("frame.") {
                    guard entry == .render, fields.contains(item) ||
                            stateField?.firstMatch(in: item, range: NSRange(item.startIndex..., in: item)) != nil else { return nil }
                } else {
                    guard fields.contains(item) || functions.contains(item) || locals.contains(item) else { return nil }
                }
            }
            if item == "/", tokens.last == "/" { return nil }
            tokens.append(item)
        }
        guard position == input.length else { return nil }
        var depth = 0
        for (index, item) in tokens.enumerated() {
            if item == "(" {
                depth += 1
                if index > 0 {
                    let preceding = tokens[index - 1]
                    // 只允许直接调用明确列出的纯函数，禁止调用数组、值或原型方法。
                    if preceding == ")" || preceding.first?.isLetter == true || preceding.first == "_" {
                        guard functions.contains(preceding) else { return nil }
                    }
                }
            } else if item == ")" {
                depth -= 1
            }
            guard (0...16).contains(depth) else { return nil }
        }
        guard depth == 0 else { return nil }
        return tokens.joined(separator: " ")
    }
}
