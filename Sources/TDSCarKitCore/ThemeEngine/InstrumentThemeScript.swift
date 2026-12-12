import Foundation

/// 将发布包中的有限 JavaScript 语句规范化，禁止循环、动态属性和宿主对象访问。
enum InstrumentThemeScript {
    static let drawingMethods = [
        "clear", "rect", "line", "circle", "arc", "path", "text", "symbol", "lanes", "image", "carplay", "carplayExpand",
        "linearGradient", "radialGradient", "setAlpha", "translate", "rotate", "scale", "clip", "shadow", "save", "restore"
    ]
    private static let objectFields = [
        "clear": "color",
        "rect": "x y width height color cornerRadius",
        "line": "x1 y1 x2 y2 color width",
        "circle": "x y radius color",
        "arc": "x y radius startAngle endAngle color width",
        "path": "points color width",
        "text": "content box.x box.y box.width box.height fontSize color align font offset.x offset.y verticalAlign box.backgroundColor box.cornerRadius fontWeight bold",
        "symbol": "name x y width height color",
        "lanes": "x y width height color",
        "image": "asset x y width height fit",
        "carplay": "x y width height fit",
        "carplayExpand": "x y width height fit",
        "linearGradient": "x y width height startColor endColor angle",
        "radialGradient": "x y width height startColor endColor",
        "setAlpha": "alpha",
        "translate": "x y",
        "rotate": "angle",
        "scale": "x y",
        "clip": "x y width height",
        "shadow": "x y blur color",
        "save": "",
        "restore": "",
        "state.set": "key value",
        "actions.carPlay": "command whenReady",
        "actions.carplayExpand": "command whenReady",
        "actions.startCarPlay": "",
        "actions.stopCarPlay": "",
        "Animation.blink": "time period",
        "Animation.pulse": "time period",
        "Animation.lerp": "from to progress",
        "Animation.smooth": "from to deltaTime rate",
        "Animation.easeInOut": "progress",
        "Animation.easeOutBounce": "progress",
        "Animation.colorLerp": "from to progress",
        "Animation.fixed": "value digits",
    ].mapValues { $0.split(separator: " ").map(String.init) }
    private static let functions = Set([
        "Math.abs", "Math.round", "Math.floor", "Math.ceil", "Math.min", "Math.max", "Math.sin", "Math.cos", "Math.exp",
        "Animation.blink", "Animation.pulse", "Animation.lerp", "Animation.smooth", "Animation.easeInOut",
        "Animation.easeOutBounce", "Animation.colorLerp", "Animation.fixed"
    ])
    static let gpsMetrics = [
        "horizontalAccuracy", "verticalAccuracy", "speedAccuracy", "courseAccuracy", "timestamp",
        "acceleration", "longitudinalG", "turnRate", "lateralAcceleration", "lateralG", "estimatedLean"
    ]
    static let motionMetrics = [
        "lean", "maxLeftLean", "maxRightLean", "roll", "pitch", "yaw", "gravityX", "gravityY", "gravityZ",
        "accelerationX", "accelerationY", "accelerationZ", "totalG", "rotationX", "rotationY", "rotationZ"
    ]
    private static let fields = Set([
        "data.motion.available", "data.motion.calibrated", "data.system.date", "data.system.weekday",
        "true", "false", "null", "Math.PI", "frame.time", "frame.deltaTime", "frame.timeSinceAction",
        "data.navigation.active", "data.navigation.phase", "data.navigation.title", "data.navigation.direction",
        "data.navigation.distance", "data.navigation.distanceText", "data.navigation.instruction", "data.navigation.currentRoad",
        "data.navigation.nextRoad", "data.navigation.remainingDistance", "data.navigation.remainingDistanceText",
        "data.navigation.remainingTime", "data.navigation.remainingTimeText", "data.navigation.arrivalTime",
        "data.gps.available", "data.gps.speed", "data.gps.displaySpeed", "data.gps.heading", "data.gps.altitude", "data.gps.latitude", "data.gps.longitude",
        "data.media.title", "data.media.artist", "data.media.playing", "data.vehicle.available", "data.vehicle.rpm",
        "data.vehicle.gear", "data.vehicle.fuel", "data.system.time", "data.system.darkMode", "data.system.battery",
        "data.system.instrumentConnected", "data.system.carPlayConnected", "data.event.key",
        "data.event.sequence", "data.event.source", "data.event.gesture",
        "data.carPlay.state", "data.carPlay.videoReady", "data.carPlay.expandVideoReady", "data.carPlay.commandReady",
        "data.actionResult.status", "data.actionResult.key",
        "data.theme.version", "data.theme.name", "data.theme.identifier", "data.theme.themeVersion",
        "data.theme.minAppBuild", "data.theme.width", "data.theme.height", "data.theme.background",
        "data.theme.fps", "data.theme.pageCount", "data.theme.backgroundResource.asset",
        "data.theme.backgroundResource.fit", "data.theme.backgroundResource.poster"
    ] + InstrumentThemePackage.Manifest.Source.allCases.map { "data.theme.sources." + $0.rawValue }
      + gpsMetrics.map { "data.gps." + $0 } + motionMetrics.map { "data.motion." + $0 })
    private static let token = try? NSRegularExpression(pattern:
        #"(?:[ \t]+|"(?:[^"\\\x00-\x1f\u2028\u2029]|\\["\\nrt]){0,160}"|[A-Za-z_][A-Za-z_0-9]*(?:\.[A-Za-z_][A-Za-z_0-9]*)*|[0-9]{1,8}(?:\.[0-9]{1,8})?|===|!==|<=|>=|&&|\|\||[{}()+,*/%?:!<>-])"#)
    private static let variable = try? NSRegularExpression(pattern: #"^const (v_[A-Za-z0-9_]{1,24}) = (.+);$"#)
    private static let stateField = try? NSRegularExpression(pattern: #"\Aframe\.state\.v_[A-Za-z0-9_]{1,24}\z"#)

    private enum Entry: String, Hashable {
        case render = "function render(ctx, data, frame) {"
        case start = "function onStart(state, data) {"
        case contextRender = "function render(context) {"
        case contextStart = "function onStart(context) {"
        case contextAction = "function onAction(context) {"

        var usesContext: Bool { self != .render && self != .start }
        var isRender: Bool { self == .render || self == .contextRender }
        var header: String {
            switch self {
            case .render, .contextRender: return Entry.render.rawValue
            case .start: return Entry.start.rawValue
            case .contextStart: return "function onStart(state, data, actions) {"
            case .contextAction: return "function onAction(state, data, actions, frame) {"
            }
        }
        var name: String {
            if isRender { return "render" }
            return self == .contextAction ? "onAction" : "onStart"
        }
        var methods: [String: [String]] {
            switch self {
            case .render, .contextRender: return ["ctx": InstrumentThemeScript.drawingMethods]
            case .start: return ["state": ["set"]]
            case .contextStart: return ["state": ["set"], "actions": ["carPlay", "carplayExpand"]]
            case .contextAction: return ["state": ["set"], "actions": ["carPlay", "carplayExpand", "startCarPlay", "stopCarPlay"]]
            }
        }
    }

    static func validate(_ source: String, allowsCarPlay: Bool = false, allowsCarPlayExpand: Bool = false,
                         allowsCarPlayExpandActions: Bool = false) throws -> String {
        let failure = InstrumentThemePackage.Failure.script
        guard source.utf8.count <= 24_576 else { throw failure }
        let lines = try statements(source)
        guard (3...198).contains(lines.count) else { throw failure }
        var remaining = lines[...]
        var entries: Set<String> = []
        var result: [String] = []
        while let header = remaining.first {
            guard let entry = Entry(rawValue: header), entries.insert(entry.name).inserted,
                  let end = remaining.firstIndex(of: "}") else { throw failure }
            let body = remaining[remaining.index(after: remaining.startIndex)..<end]
            guard entry.isRender ? (1...128).contains(body.count) : body.count <= 32 else { throw failure }
            result.append(entry.header)
            result.append(contentsOf: try validateBody(body, entry: entry, allowsCarPlay: allowsCarPlay,
                                                       allowsCarPlayExpand: allowsCarPlayExpand,
                                                       allowsCarPlayExpandActions: allowsCarPlayExpandActions))
            result.append("}")
            remaining = remaining[remaining.index(after: end)...]
        }
        guard entries.contains("render") else { throw failure }
        return result.joined(separator: "\n")
    }

    /// 合并跨行调用，保留函数边界和现有的逐语句校验。
    private static func statements(_ source: String) throws -> [String] {
        var statements: [String] = []
        var pending: [String] = []
        var depth = 0
        for raw in source.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("//") { continue }
            var quoted = false
            var escaped = false
            for character in line {
                if escaped { escaped = false; continue }
                if quoted && character == "\\" { escaped = true; continue }
                if character == "\"" { quoted.toggle(); continue }
                if !quoted && character == "(" { depth += 1 }
                if !quoted && character == ")" { depth -= 1 }
                guard (0...16).contains(depth) else { throw InstrumentThemePackage.Failure.script }
            }
            guard !quoted else { throw InstrumentThemePackage.Failure.script }
            pending.append(line)
            if depth == 0 {
                statements.append(pending.joined(separator: " "))
                pending.removeAll(keepingCapacity: true)
            }
        }
        guard pending.isEmpty else { throw InstrumentThemePackage.Failure.script }
        return statements
    }

    private static func validateBody(_ lines: ArraySlice<String>, entry: Entry, allowsCarPlay: Bool,
                                     allowsCarPlayExpand: Bool, allowsCarPlayExpandActions: Bool) throws -> [String] {
        let failure = InstrumentThemePackage.Failure.script
        var locals: Set<String> = []
        var result: [String] = []
        let methods = entry.methods
        let scope = entry.usesContext ? "context." : ""
        let prefixes = methods.keys.map { scope + $0 + "." }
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
            if line.hasPrefix("if ("),
               let split = prefixes.compactMap({ line.range(of: ") " + $0, options: .backwards) })
                .max(by: { $0.lowerBound < $1.lowerBound }) {
                guard let predicate = expression(String(line[line.index(line.startIndex, offsetBy: 4)..<split.lowerBound]),
                                                 locals: locals, entry: entry) else {
                    throw failure
                }
                condition = "if (\(predicate)) "
                call = String(line[line.index(split.lowerBound, offsetBy: 2)...])
            }
            guard let prefix = prefixes.first(where: { call.hasPrefix($0) }),
                  call.hasSuffix(");"), let open = call.firstIndex(of: "(") else { throw failure }
            let receiver = String(prefix.dropFirst(scope.count).dropLast())
            let method = String(call[call.index(call.startIndex, offsetBy: prefix.count)..<open])
            let arguments = String(call[call.index(after: open)..<call.index(call.endIndex, offsetBy: -2)])
            let schemaKey = receiver == "ctx" ? method : receiver + "." + method
            guard methods[receiver]?.contains(method) == true,
                  schemaKey != "carplay" || allowsCarPlay,
                  schemaKey != "carplayExpand" || allowsCarPlayExpand,
                  schemaKey != "actions.carplayExpand" || allowsCarPlayExpandActions,
                  let args = tokenize(arguments),
                  let value = objectArguments(args[...], method: schemaKey, locals: locals, entry: entry) else { throw failure }
            result.append("\(condition)\(receiver).\(method)(\(value));")
        }
        return result
    }

    private static func expression(_ input: String, locals: Set<String>, entry: Entry) -> String? {
        guard let tokens = tokenize(input) else { return nil }
        return expression(tokens[...], locals: locals, entry: entry)
    }

    private static func tokenize(_ input: String) -> [String]? {
        let input = input as NSString
        var position = 0
        var tokens: [String] = []
        while position < input.length, tokens.count < 256 {
            guard let match = token?.firstMatch(in: input as String, options: [.anchored],
                                                range: NSRange(location: position, length: input.length - position)),
                  match.range.location == position else { return nil }
            position += match.range.length
            let item = input.substring(with: match.range)
            if item.first == " " || item.first == "\t" { continue }
            if item == "/", tokens.last == "/" { return nil }
            tokens.append(item)
        }
        return position == input.length ? tokens : nil
    }

    /// 将已声明的对象字段按引擎内部顺序传递，其余表达式保持受限语法。
    private static func expression(_ tokens: ArraySlice<String>, locals: Set<String>, entry: Entry) -> String? {
        guard !tokens.isEmpty else { return nil }
        var depth = 0
        var index = tokens.startIndex
        var result: [String] = []
        while index < tokens.endIndex {
            let original = tokens[index]
            let item = entry.usesContext && original.hasPrefix("context.") ? String(original.dropFirst(8)) : original
            if original != item && !item.hasPrefix("data.") && !item.hasPrefix("frame.") { return nil }
            if item.hasPrefix("Animation.") {
                guard functions.contains(item), index + 1 < tokens.endIndex, tokens[index + 1] == "(",
                      let end = matchingEnd(tokens, opening: index + 1),
                      let args = objectArguments(tokens[(index + 2)..<end], method: item, locals: locals, entry: entry) else { return nil }
                result.append("\(item)(\(args))")
                index = end + 1
                continue
            }
            if item == "{" || item == "}" { return nil }
            if item.first?.isLetter == true || item.first == "_" {
                if item.hasPrefix("frame.") {
                    let state = stateField?.firstMatch(in: item, range: NSRange(item.startIndex..., in: item)) != nil
                    guard (entry.isRender && fields.contains(item)) ||
                            ((entry.isRender || entry == .contextAction) && state) else { return nil }
                } else {
                    guard fields.contains(item) || functions.contains(item) || locals.contains(item) else { return nil }
                }
            }
            if item == "(" {
                depth += 1
                if index > tokens.startIndex {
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
            result.append(item)
            index += 1
        }
        guard depth == 0 else { return nil }
        return result.joined(separator: " ")
    }

    private static func matchingEnd(_ tokens: ArraySlice<String>, opening: Int) -> Int? {
        var expected: [String] = []
        for index in opening..<tokens.endIndex {
            switch tokens[index] {
            case "(": expected.append(")")
            case "{": expected.append("}")
            case ")", "}":
                guard expected.popLast() == tokens[index] else { return nil }
                if expected.isEmpty { return index }
            default: break
            }
        }
        return nil
    }

    private static func objectArguments(_ tokens: ArraySlice<String>, method: String,
                                        locals: Set<String>, entry: Entry) -> String? {
        guard let order = objectFields[method],
              let values = objectValues(tokens, fields: Set(order), locals: locals, entry: entry) else { return nil }
        return order.map { values[$0] ?? "undefined" }.joined(separator: ", ")
    }

    private static func objectValues(_ tokens: ArraySlice<String>, fields: Set<String>,
                                     locals: Set<String>, entry: Entry) -> [String: String]? {
        guard tokens.first == "{", let end = matchingEnd(tokens, opening: tokens.startIndex),
              end == tokens.endIndex - 1 else { return nil }
        var index = tokens.startIndex + 1
        var values: [String: String] = [:]
        var seen: Set<String> = []
        while index < end {
            let rawKey = tokens[index]
            let key = rawKey.first == "\"" ? String(rawKey.dropFirst().dropLast()) : rawKey
            guard seen.insert(key).inserted, index + 2 < end, tokens[index + 1] == ":" else { return nil }
            let start = index + 2
            index = start
            while index < end && tokens[index] != "," {
                if tokens[index] == "(" || tokens[index] == "{" {
                    guard let close = matchingEnd(tokens, opening: index), close < end else { return nil }
                    index = close
                }
                index += 1
            }
            let value = tokens[start..<index]
            if fields.contains(key) {
                guard value.first != "{", let normalized = expression(value, locals: locals, entry: entry) else { return nil }
                values[key] = "(\(normalized))"
            } else {
                let prefix = key + "."
                let nestedFields = fields.filter { $0.hasPrefix(prefix) }.map { String($0.dropFirst(prefix.count)) }
                guard !nestedFields.isEmpty,
                      let nested = objectValues(value, fields: Set(nestedFields), locals: locals, entry: entry) else { return nil }
                for (name, value) in nested { values[prefix + name] = value }
            }
            if index < end { index += 1 }
        }
        return values
    }
}
