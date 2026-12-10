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

enum CarPlayButtonAction: String, CaseIterable, Codable, Sendable {
    case previousItem, select, nextItem, home, maps, up, down, left, right, startListening, stopListening, cycleSecondaryScreen

    var allowedButtons: [CarPlayInputButton] {
        return self == .startListening ? [.volumeUp, .volumeDown] : CarPlayInputButton.allCases
    }

    var allowsMediaCondition: Bool { return self != .startListening }

    func allows(_ binding: CarPlayButtonBinding) -> Bool {
        return allowedButtons.contains(binding.button) && (allowsMediaCondition || !binding.requiresMediaListening)
    }

    var eventCommands: [[String: Any]]? {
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
        case .startListening, .stopListening, .cycleSecondaryScreen: return nil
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
        case .startListening: return "开启媒体按键"
        case .stopListening: return "关闭媒体按键"
        case .cycleSecondaryScreen: return "切换副屏"
        }
    }
}

/// 绑定由按键、单击或双击、媒体按键是否必须开启组成。
struct CarPlayButtonBinding: Equatable, Codable {
    let button: CarPlayInputButton
    let doubleClick: Bool
    let requiresMediaListening: Bool

    init(button: CarPlayInputButton, doubleClick: Bool = false, requiresMediaListening: Bool = false) {
        self.button = button
        self.doubleClick = doubleClick
        self.requiresMediaListening = requiresMediaListening
    }

    var title: String {
        let press = doubleClick ? "\(button.title) · 双击" : button.title
        return requiresMediaListening ? "\(press) · 媒体开启时" : press
    }
}

struct ThemeButtonReference: Codable, Hashable, Sendable {
    let themeID: String
    let key: String
}

enum CarPlayButtonTarget: Hashable, Sendable {
    case standard(CarPlayButtonAction)
    case theme(ThemeButtonReference)

    var allowedButtons: [CarPlayInputButton] {
        if case .standard(let action) = self { return action.allowedButtons }
        return CarPlayInputButton.allCases
    }

    var allowsMediaCondition: Bool {
        if case .standard(let action) = self { return action.allowsMediaCondition }
        return true
    }
}

struct CarPlayButtonMapping: Codable {
    private enum CodingKeys: String, CodingKey { case bindings, themeBindings }

    /// 兼容缺少点击方式或媒体条件的旧格式。
    private struct SavedBinding: Decodable {
        let button: CarPlayInputButton
        let requiresMediaListening: Bool?
        let doubleClick: Bool?
    }

    private var bindings: [CarPlayButtonAction: CarPlayButtonBinding]
    private(set) var themeBindings: [ThemeButtonReference: CarPlayButtonBinding] = [:]

    init() {
        bindings = [
            .previousItem: .init(button: .volumeUp, requiresMediaListening: true),
            .select: .init(button: .playPause, requiresMediaListening: true),
            .nextItem: .init(button: .volumeDown, requiresMediaListening: true),
            .startListening: .init(button: .volumeUp, doubleClick: true),
            .stopListening: .init(button: .nextTrack, requiresMediaListening: true)
        ]
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        var saved = try values.nestedUnkeyedContainer(forKey: .bindings)
        bindings = [:]
        while !saved.isAtEnd {
            let rawAction = try saved.decode(String.self)
            let entry = try saved.decode(SavedBinding.self)
            guard let action = CarPlayButtonAction(rawValue: rawAction) else { continue }
            let binding = CarPlayButtonBinding(button: entry.button, doubleClick: entry.doubleClick ?? false,
                                               requiresMediaListening: entry.requiresMediaListening ?? false)
            if action.allows(binding) { bindings[action] = binding }
        }
        themeBindings = (try? values.decode([ThemeButtonReference: CarPlayButtonBinding].self, forKey: .themeBindings)) ?? [:]
    }

    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        var saved = values.nestedUnkeyedContainer(forKey: .bindings)
        for action in CarPlayButtonAction.allCases {
            guard let binding = bindings[action] else { continue }
            try saved.encode(action.rawValue)
            try saved.encode(binding)
        }
        if !themeBindings.isEmpty { try values.encode(themeBindings, forKey: .themeBindings) }
    }

    func binding(for action: CarPlayButtonAction) -> CarPlayButtonBinding? {
        return bindings[action]
    }

    func action(for binding: CarPlayButtonBinding) -> CarPlayButtonAction? {
        return CarPlayButtonAction.allCases.first { bindings[$0] == binding }
    }

    /// 媒体按键已开启时优先使用专用绑定，其他情况使用普通绑定。
    func resolvedAction(for button: CarPlayInputButton, doubleClick: Bool = false, mediaListening: Bool) -> CarPlayButtonAction? {
        if mediaListening {
            let restricted = CarPlayButtonBinding(button: button, doubleClick: doubleClick, requiresMediaListening: true)
            if let action = self.action(for: restricted) { return action }
        }
        return action(for: CarPlayButtonBinding(button: button, doubleClick: doubleClick))
    }

    /// 按键、点击方式及媒体开启条件相同时才冲突。
    @discardableResult
    mutating func assign(_ binding: CarPlayButtonBinding?, to action: CarPlayButtonAction) -> Bool {
        if let binding {
            guard action.allows(binding) else { return false }
            if let existing = self.action(for: binding), existing != action { return false }
            guard !themeBindings.values.contains(binding) else { return false }
        }
        bindings[action] = binding
        return true
    }

    func binding(for target: CarPlayButtonTarget) -> CarPlayButtonBinding? {
        switch target {
        case .standard(let action): return binding(for: action)
        case .theme(let action): return themeBindings[action]
        }
    }

    mutating func assignTarget(_ binding: CarPlayButtonBinding?, to target: CarPlayButtonTarget) -> Bool {
        switch target {
        case .standard(let action):
            return assign(binding, to: action)
        case .theme(let action):
            if let binding {
                guard self.action(for: binding) == nil,
                      !themeBindings.contains(where: {
                          $0.key != action && $0.key.themeID == action.themeID && $0.value == binding
                      }) else { return false }
            }
            themeBindings[action] = binding
            return true
        }
    }

    func resolvedTarget(for button: CarPlayInputButton, doubleClick: Bool, mediaListening: Bool,
                        themeID: String?) -> CarPlayButtonTarget? {
        func target(restricted: Bool) -> CarPlayButtonTarget? {
            let binding = CarPlayButtonBinding(button: button, doubleClick: doubleClick, requiresMediaListening: restricted)
            if let action = action(for: binding) { return .standard(action) }
            guard let themeID, let action = themeBindings.first(where: {
                $0.key.themeID == themeID && $0.value == binding
            })?.key else { return nil }
            return .theme(action)
        }
        if mediaListening, let restricted = target(restricted: true) { return restricted }
        return target(restricted: false)
    }
}

/// 第一击立即按单击处理，只有可执行的第二击才消费为双击。
struct CarPlayButtonClicks {
    static let defaultIntervalMilliseconds = 1500
    static let intervalRange = 100...3000
    private var firstClicks: [CarPlayInputButton: DispatchTime] = [:]

    mutating func isDoubleClick(_ button: CarPlayInputButton, at time: DispatchTime,
                                intervalMilliseconds: Int, hasDoubleAction: Bool) -> Bool {
        if hasDoubleAction, let first = firstClicks[button], time >= first,
           time <= first + .milliseconds(intervalMilliseconds) {
            firstClicks.removeValue(forKey: button)
            return true
        }
        firstClicks[button] = time
        return false
    }

    mutating func reset(_ buttons: [CarPlayInputButton]) {
        for button in buttons { firstClicks.removeValue(forKey: button) }
    }
}
