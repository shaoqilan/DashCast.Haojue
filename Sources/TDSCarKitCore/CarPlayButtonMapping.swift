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
    case previousItem, select, nextItem, home, maps, up, down, left, right, startListening, stopListening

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
        case .startListening, .stopListening: return nil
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
        }
    }
}

/// 绑定由按键、点击方式和媒体按键是否必须开启组成。
struct CarPlayButtonBinding: Equatable, Codable {
    let button: CarPlayInputButton
    let doubleClick: Bool
    let requiresMediaListening: Bool

    private enum CodingKeys: String, CodingKey {
        case button, doubleClick, requiresMediaListening
    }

    init(button: CarPlayInputButton, doubleClick: Bool, requiresMediaListening: Bool = false) {
        self.button = button
        self.doubleClick = doubleClick
        self.requiresMediaListening = requiresMediaListening
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        button = try values.decode(CarPlayInputButton.self, forKey: .button)
        doubleClick = try values.decode(Bool.self, forKey: .doubleClick)
        requiresMediaListening = try values.decodeIfPresent(Bool.self, forKey: .requiresMediaListening) ?? false
    }

    var title: String {
        let gesture = doubleClick ? "\(button.title) · 双击" : button.title
        return requiresMediaListening ? "\(gesture) · 媒体开启时" : gesture
    }
}

struct CarPlayButtonMapping: Codable {
    private var bindings: [CarPlayButtonAction: CarPlayButtonBinding] = [
        .previousItem: .init(button: .volumeUp, doubleClick: false),
        .select: .init(button: .playPause, doubleClick: false),
        .nextItem: .init(button: .volumeDown, doubleClick: false),
        .stopListening: .init(button: .nextTrack, doubleClick: false)
    ]

    func binding(for action: CarPlayButtonAction) -> CarPlayButtonBinding? {
        return bindings[action]
    }

    func action(for binding: CarPlayButtonBinding) -> CarPlayButtonAction? {
        return CarPlayButtonAction.allCases.first { bindings[$0] == binding }
    }

    /// 媒体按键已开启时优先使用专用绑定，其他情况使用普通绑定。
    func resolvedBinding(for button: CarPlayInputButton, doubleClick: Bool, mediaListening: Bool)
        -> (action: CarPlayButtonAction, binding: CarPlayButtonBinding)? {
        if mediaListening {
            let restricted = CarPlayButtonBinding(button: button, doubleClick: doubleClick, requiresMediaListening: true)
            if let action = action(for: restricted) { return (action, restricted) }
        }
        let standard = CarPlayButtonBinding(button: button, doubleClick: doubleClick)
        guard let action = action(for: standard) else { return nil }
        return (action, standard)
    }

    /// 三项都相同时才冲突，保留已经保存的绑定。
    @discardableResult
    mutating func assign(_ binding: CarPlayButtonBinding?, to action: CarPlayButtonAction) -> Bool {
        if let binding, let existing = self.action(for: binding), existing != action { return false }
        bindings[action] = binding
        return true
    }
}
