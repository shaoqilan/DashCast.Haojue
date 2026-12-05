import Dispatch
import Foundation

/// 按键代码独立于界面文案和系统媒体命令名称。
enum CarPlayInputButton: Int, CaseIterable, Codable {
    case volumeUp = 1, volumeDown = 2, previousTrack = 3, nextTrack = 4, playPause = 5

    var title: String {
        switch self {
        case .volumeUp: return "音量+"
        case .volumeDown: return "音量-"
        case .previousTrack: return "上一曲"
        case .nextTrack: return "下一曲"
        case .playPause: return "播放/暂停"
        }
    }
}

enum CarPlayButtonAction: String, CaseIterable, Codable {
    case previousItem, select, nextItem, home, maps, up, down, left, right

    var eventCommands: [[String: Any]] {
        switch self {
        case .previousItem: return CarPlayShortcut.previousItem.eventCommands
        case .select: return CarPlayShortcut.select.eventCommands
        case .nextItem: return CarPlayShortcut.nextItem.eventCommands
        case .home: return CarPlayShortcut.home.eventCommands
        case .maps: return CarPlayShortcut.maps.eventCommands
        case .up: return CarPlayDirection.up.eventCommands
        case .down: return CarPlayDirection.down.eventCommands
        case .left: return CarPlayDirection.left.eventCommands
        case .right: return CarPlayDirection.right.eventCommands
        }
    }

    var title: String {
        switch self {
        case .previousItem: return "上一项"
        case .select: return "确认"
        case .nextItem: return "下一项"
        case .home: return "主屏幕"
        case .maps: return "地图"
        case .up: return "上"
        case .down: return "下"
        case .left: return "左"
        case .right: return "右"
        }
    }
}

/// 绑定由按键及媒体按键是否必须开启组成。
struct CarPlayButtonBinding: Equatable, Encodable {
    let button: CarPlayInputButton
    let requiresMediaListening: Bool

    init(button: CarPlayInputButton, requiresMediaListening: Bool = false) {
        self.button = button
        self.requiresMediaListening = requiresMediaListening
    }

    var title: String {
        return requiresMediaListening ? "\(button.title) · 媒体开启时" : button.title
    }
}

struct CarPlayButtonMapping: Codable {
    private enum CodingKeys: String, CodingKey { case bindings }

    /// 兼容旧绑定格式，只读取原本是单击的绑定。
    private struct SavedBinding: Decodable {
        let button: CarPlayInputButton
        let requiresMediaListening: Bool?
        let doubleClick: Bool?
    }

    private var bindings: [CarPlayButtonAction: CarPlayButtonBinding]

    init() {
        bindings = [
            .previousItem: .init(button: .volumeUp),
            .select: .init(button: .playPause),
            .nextItem: .init(button: .volumeDown)
        ]
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        var saved = try values.nestedUnkeyedContainer(forKey: .bindings)
        bindings = [:]
        while !saved.isAtEnd {
            let rawAction = try saved.decode(String.self)
            let entry = try saved.decode(SavedBinding.self)
            guard let action = CarPlayButtonAction(rawValue: rawAction), entry.doubleClick != true else { continue }
            bindings[action] = CarPlayButtonBinding(button: entry.button, requiresMediaListening: entry.requiresMediaListening ?? false)
        }
    }

    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        var saved = values.nestedUnkeyedContainer(forKey: .bindings)
        for action in CarPlayButtonAction.allCases {
            guard let binding = bindings[action] else { continue }
            try saved.encode(action.rawValue)
            try saved.encode(binding)
        }
    }

    func binding(for action: CarPlayButtonAction) -> CarPlayButtonBinding? {
        return bindings[action]
    }

    func action(for binding: CarPlayButtonBinding) -> CarPlayButtonAction? {
        return CarPlayButtonAction.allCases.first { bindings[$0] == binding }
    }

    /// 媒体按键已开启时优先使用专用绑定，其他情况使用普通绑定。
    func resolvedAction(for button: CarPlayInputButton, mediaListening: Bool) -> CarPlayButtonAction? {
        if mediaListening {
            let restricted = CarPlayButtonBinding(button: button, requiresMediaListening: true)
            if let action = self.action(for: restricted) { return action }
        }
        return action(for: CarPlayButtonBinding(button: button))
    }

    /// 按键和媒体开启条件相同时才冲突，保留已经保存的绑定。
    @discardableResult
    mutating func assign(_ binding: CarPlayButtonBinding?, to action: CarPlayButtonAction) -> Bool {
        if let binding, let existing = self.action(for: binding), existing != action { return false }
        bindings[action] = binding
        return true
    }
}

/// 匹配固定的音量加、音量减、音量加序列，保留未匹配的普通输入。
struct MediaButtonToggleSequence {
    static let stepInterval = DispatchTimeInterval.milliseconds(1500)
    static let buttons: [CarPlayInputButton] = [.volumeUp, .volumeDown, .volumeUp]
    static var title: String { return buttons.map(\.title).joined(separator: " → ") }
    private var pending: [CarPlayInputButton] = []
    private(set) var deadline: DispatchTime?

    var matchedCount: Int { return pending.count }

    mutating func receive(_ button: CarPlayInputButton, at receivedAt: DispatchTime)
        -> (unmatched: [CarPlayInputButton], shouldToggle: Bool) {
        var unmatched: [CarPlayInputButton] = []
        if let deadline, receivedAt > deadline { unmatched = flush() }

        if button == Self.buttons[pending.count] {
            pending.append(button)
            if pending.count == Self.buttons.count {
                _ = flush()
                return (unmatched, true)
            }
        } else {
            unmatched.append(contentsOf: flush())
            if button == Self.buttons[0] {
                pending.append(button)
            } else {
                unmatched.append(button)
            }
        }
        deadline = pending.isEmpty ? nil : receivedAt + Self.stepInterval
        return (unmatched, false)
    }

    mutating func flush() -> [CarPlayInputButton] {
        let result = pending
        pending.removeAll()
        deadline = nil
        return result
    }
}
