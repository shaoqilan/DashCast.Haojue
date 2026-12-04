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
    case previousItem, select, nextItem, home, maps, up, down, left, right, stopListening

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
        case .stopListening: return nil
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
        case .stopListening: return "关闭按键监听"
        }
    }
}

/// 同一个按键的单击和双击是两个独立的绑定。
struct CarPlayButtonBinding: Equatable, Codable {
    let button: CarPlayInputButton
    let doubleClick: Bool

    var title: String {
        return doubleClick ? "\(button.title) · 双击" : button.title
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

    /// 拒绝重复绑定，保留原配置；同一按钮的另一种点击方式仍可使用。
    @discardableResult
    mutating func assign(_ binding: CarPlayButtonBinding?, to action: CarPlayButtonAction) -> Bool {
        if let binding, let existing = self.action(for: binding), existing != action { return false }
        bindings[action] = binding
        return true
    }
}
