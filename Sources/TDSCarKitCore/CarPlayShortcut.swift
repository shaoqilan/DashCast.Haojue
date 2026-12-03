// SPDX-License-Identifier: GPL-3.0-or-later
// Knob/media HID layouts adapted from youcci/playport AirPlayHid.kt (9a0882d).
import Foundation

/// 投屏页按从左到右、从上到下排列的九个快捷操作。
public enum CarPlayShortcut: Int, CaseIterable {
    case home, maps, media, previousItem, select, nextItem, previous, playPause, next

    /// 展示名称不包含协议术语，所有图标由界面统一着色。
    public var title: String {
        switch self {
        case .home: return "主屏幕"
        case .maps: return "地图"
        case .media: return "媒体"
        case .previousItem: return "上一项"
        case .select: return "确认"
        case .nextItem: return "下一项"
        case .previous: return "上一曲"
        case .playPause: return "播放/暂停"
        case .next: return "下一曲"
        }
    }

    /// 对应九宫格中的系统图标名称。
    public var symbolName: String {
        switch self {
        case .home: return "house"
        case .maps: return "map"
        case .media: return "music.note"
        case .previousItem: return "chevron.left"
        case .select: return "checkmark.circle"
        case .nextItem: return "chevron.right"
        case .previous: return "backward.end"
        case .playPause: return "playpause"
        case .next: return "forward.end"
        }
    }

    /// 旋钮逐项切换使用相对滚轮单步增量；其余按键成对按下与释放，入口发送界面请求。
    public var eventCommands: [[String: Any]] {
        switch self {
        case .maps: return [["type": "requestUI", "params": ["url": "maps:"]]]
        case .media: return [["type": "requestUI", "params": ["url": "nowplaying:"]]]
        case .home: return Self.hidClick(uuid: Self.knobUUID, pressed: [2, 0, 0, 0])
        case .previousItem: return Self.hidClick(uuid: Self.knobUUID, pressed: [0, 0, 0, 255])
        case .select: return Self.hidClick(uuid: Self.knobUUID, pressed: [1, 0, 0, 0])
        case .nextItem: return Self.hidClick(uuid: Self.knobUUID, pressed: [0, 0, 0, 1])
        case .previous: return Self.hidClick(uuid: Self.mediaUUID, pressed: [5])
        case .playPause: return Self.hidClick(uuid: Self.mediaUUID, pressed: [3])
        case .next: return Self.hidClick(uuid: Self.mediaUUID, pressed: [4])
        }
    }

    public static let knobUUID = "2a2a2a2b"
    public static let mediaUUID = "2a2a2a2c"

    /// 恢复播放使用 Consumer Play，重复提交不会切换成暂停。
    static var playOnlyCommands: [[String: Any]] {
        return hidClick(uuid: mediaUUID, pressed: [1])
    }

    /// 旋钮描述符中的选择、Home 和返回为三个按键位，随后为有符号方向轴和滚轮。
    public static let knobDescriptor = Data([
        0x05,0x01,0x09,0x08,0xa1,0x01,
        0x05,0x09,0x09,0x01,0x15,0x00,0x25,0x01,0x75,0x01,0x95,0x01,0x81,0x02,
        0x05,0x0c,0x0a,0x23,0x02,0x0a,0x24,0x02,0x95,0x02,0x81,0x02,
        0x95,0x05,0x81,0x01,
        0x05,0x01,0x09,0x01,0xa1,0x00,
        0x09,0x30,0x09,0x31,0x15,0x81,0x25,0x7f,0x75,0x08,0x95,0x02,0x81,0x02,0xc0,
        0x09,0x38,0x15,0x81,0x25,0x7f,0x75,0x08,0x95,0x01,0x81,0x06,0xc0
    ])

    /// 媒体报告为用法数组索引；零为释放，一为播放，三、四、五为切换播放、下一曲、上一曲。
    public static let mediaDescriptor = Data([
        0x05,0x0c,0x09,0x01,0xa1,0x01,
        0x15,0x00,0x25,0x06,0x05,0x0c,
        0x0a,0x00,0x00,0x0a,0xb0,0x00,0x0a,0xb1,0x00,0x0a,0xcd,0x00,
        0x0a,0xb5,0x00,0x0a,0xb6,0x00,0x0a,0x9e,0x02,
        0x75,0x08,0x95,0x01,0x81,0x00,0xc0
    ])

    /// 将新增输入设备绑定到同一显示器，保留原触摸设备及其 UUID。
    public static func hidDevices(displayUUID: String) -> [[String: Any]] {
        return [(knobUUID, "DashCast Knob", knobDescriptor), (mediaUUID, "DashCast Media", mediaDescriptor)].map { uuid, name, descriptor in
            return ["hidProductID": 1, "hidVendorID": 2, "hidCountryCode": 0,
                "uuid": uuid, "name": name, "displayUUID": displayUUID, "hidDescriptor": descriptor]
        }
    }

    /// 同一通道顺序发送按下与归零，避免将单击误解释为持续按住。
    fileprivate static func hidClick(uuid: String, pressed: [UInt8]) -> [[String: Any]] {
        return [Data(pressed), Data(repeating: 0, count: pressed.count)].map { report in
            return ["type": "hidSendReport", "uuid": uuid, "hidReport": report]
        }
    }
}

/// X/Y 为有符号绝对轴，方向用满幅偏转，随后回中；末字节的相对滚轮始终为零。
enum CarPlayDirection {
    case up, down, left, right

    var eventCommands: [[String: Any]] {
        let axes: (x: Int8, y: Int8)
        switch self {
        case .up: axes = (0, -127)
        case .down: axes = (0, 127)
        case .left: axes = (-127, 0)
        case .right: axes = (127, 0)
        }
        return CarPlayShortcut.hidClick(uuid: CarPlayShortcut.knobUUID,
            pressed: [0, UInt8(bitPattern: axes.x), UInt8(bitPattern: axes.y), 0])
    }
}
