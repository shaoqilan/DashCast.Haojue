import Foundation

/// 脚本只能提交已知操作，执行仍由当前投屏会话负责。
struct InstrumentThemeAction: Decodable {
    enum Kind: String, Decodable {
        case carPlay, carPlayExpand, startCarPlay, stopCarPlay

        var permission: InstrumentThemePackage.Manifest.Permission {
            switch self {
            case .carPlay: return .carPlay
            case .carPlayExpand: return .carPlayExpand
            case .startCarPlay: return .startCarPlay
            case .stopCarPlay: return .stopCarPlay
            }
        }
    }

    enum Command: String, Decodable {
        case home, maps, nowPlaying, previousItem, select, nextItem
        case previousTrack, playPause, nextTrack, up, down, left, right

        var shortcut: CarPlayShortcut? {
            switch self {
            case .home: return .home
            case .maps: return .maps
            case .nowPlaying: return .media
            case .previousItem: return .previousItem
            case .select: return .select
            case .nextItem: return .nextItem
            case .previousTrack: return .previous
            case .playPause: return .playPause
            case .nextTrack: return .next
            case .up, .down, .left, .right: return nil
            }
        }

        var direction: CarPlayDirection? {
            switch self {
            case .up: return .up
            case .down: return .down
            case .left: return .left
            case .right: return .right
            default: return nil
            }
        }
    }

    let kind: Kind
    let command: Command?
    let expandCommand: CarPlayExpandCommand?
    let whenReady: Bool?
}
