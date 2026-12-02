import XCTest
@testable import TDSCarKitCore

final class CarPlayShortcutTests: XCTestCase {
    /// 独立解析 HID 短项，检查声明的报告长度和媒体数组用法顺序。
    private func inspect(_ descriptor: Data) -> (bits: Int, usages: [UInt16]) {
        let bytes = Array(descriptor)
        var offset = 0, bits = 0, size = 0, count = 0
        var usages: [UInt16] = []
        while offset < bytes.count {
            let prefix = bytes[offset]
            let length = [0, 1, 2, 4][Int(prefix & 3)]
            guard offset + length < bytes.count else { XCTFail("HID 描述符截断"); break }
            let value = (0..<length).reduce(0) { $0 | Int(bytes[offset + 1 + $1]) << ($1 * 8) }
            switch prefix & 0xfc {
            case 0x74: size = value
            case 0x94: count = value
            case 0x80: bits += size * count
            case 0x08: usages.append(UInt16(value))
            default: break
            }
            offset += length + 1
        }
        return (bits, usages)
    }

    func testKnobReportsFitDescriptorAndReleaseEveryMomentaryButton() throws {
        XCTAssertEqual(inspect(CarPlayShortcut.knobDescriptor).bits, 32)
        for shortcut in [CarPlayShortcut.home, .previousItem, .select, .nextItem] {
            let commands = shortcut.eventCommands
            XCTAssertEqual(commands.count, 2)
            XCTAssertEqual(commands.first?["uuid"] as? String, CarPlayShortcut.knobUUID)
            let press = try XCTUnwrap(commands.first?["hidReport"] as? Data)
            let release = try XCTUnwrap(commands.last?["hidReport"] as? Data)
            XCTAssertEqual(press.count, 4)
            XCTAssertEqual(release, Data(repeating: 0, count: 4))
            if shortcut == .home { XCTAssertEqual(press[0] & 0x02, 0x02) }
            if shortcut == .select { XCTAssertEqual(press[0] & 0x01, 0x01) }
            if shortcut == .previousItem || shortcut == .nextItem {
                // 旋钮输入只改变相对滚轮；不得混入 X/Y 方向或按键位。
                XCTAssertEqual(Array(press.prefix(3)), [0, 0, 0])
                XCTAssertEqual(Int8(bitPattern: press[3]), shortcut == .previousItem ? -1 : 1)
            }
        }
        XCTAssertNotEqual(CarPlayShortcut.knobUUID, CarPlayShortcut.mediaUUID)
    }

    /// 按声明用法解码媒体索引，避免将 HID 用法数值直接当成数组索引。
    func testMediaReportsResolveToConsumerTransportUsages() throws {
        let descriptor = inspect(CarPlayShortcut.mediaDescriptor)
        XCTAssertEqual(descriptor.bits, 8)
        // 第一个 Usage 是 Consumer Control 集合；后面才是报告的数组选项。
        let options = Array(descriptor.usages.dropFirst())
        let cases: [(CarPlayShortcut, UInt16)] = [(.previous, 0x00b6), (.playPause, 0x00cd), (.next, 0x00b5)]
        for (shortcut, expectedUsage) in cases {
            let commands = shortcut.eventCommands
            let report = try XCTUnwrap(commands.first?["hidReport"] as? Data)
            XCTAssertEqual(report.count, 1)
            let index = Int(try XCTUnwrap(report.first))
            XCTAssertLessThan(index, options.count)
            if index < options.count { XCTAssertEqual(options[index], expectedUsage) }
            XCTAssertEqual(commands.last?["hidReport"] as? Data, Data([0]))
            XCTAssertEqual(commands.first?["uuid"] as? String, CarPlayShortcut.mediaUUID)
        }
    }

    /// 所有操作都能通过现有事件通道编码，按键释放也占用独立且连续的序号。
    func testCommandsRoundTripThroughEventChannel() throws {
        var sequence = 0
        for shortcut in CarPlayShortcut.allCases {
            for command in shortcut.eventCommands {
                sequence += 1
                let wire = try CarPlayEventChannel.command(command, sequence: sequence)
                var parser = RTSPParser()
                let message = try XCTUnwrap(parser.append(wire).first)
                XCTAssertEqual(message.target, "/command")
                XCTAssertEqual(message.headers["cseq"], String(sequence))
                let decoded = try XCTUnwrap(PropertyListSerialization.propertyList(from: message.body, format: nil) as? [String: Any])
                XCTAssertEqual(decoded["type"] as? String, command["type"] as? String)
                if let report = command["hidReport"] as? Data {
                    XCTAssertEqual(decoded["hidReport"] as? Data, report)
                } else {
                    let parameters = try XCTUnwrap(decoded["params"] as? [String: String])
                    XCTAssertFalse(try XCTUnwrap(parameters["url"]).isEmpty)
                }
            }
        }
        XCTAssertEqual(sequence, 16)
    }

    /// 实验页上下曲应变为旋钮单步移动，不得继续发送媒体切歌报告。
    func testExperimentalTrackButtonsSendRotarySteps() throws {
        for (action, delta) in [("previous", Int8(-1)), ("next", Int8(1))] {
            let shortcut = try XCTUnwrap(CarPlayShortcut.mediaButtonMapping(for: action))
            let commands = shortcut.eventCommands
            XCTAssertEqual(commands.count, 2)
            XCTAssertEqual(commands.first?["uuid"] as? String, CarPlayShortcut.knobUUID)
            let report = try XCTUnwrap(commands.first?["hidReport"] as? Data)
            XCTAssertEqual(Array(report.prefix(3)), [0, 0, 0])
            XCTAssertEqual(Int8(bitPattern: report[3]), delta)
            XCTAssertEqual(commands.last?["hidReport"] as? Data, Data(repeating: 0, count: 4))
        }
    }

    /// 系统对同一个播放键的三种分发方式均只确认一次，不输出媒体播放命令。
    func testExperimentalPlaybackVariantsSendSelect() throws {
        for action in ["play", "pause", "toggle"] {
            let shortcut = try XCTUnwrap(CarPlayShortcut.mediaButtonMapping(for: action))
            let commands = shortcut.eventCommands
            XCTAssertEqual(commands.count, 2)
            XCTAssertEqual(commands.first?["uuid"] as? String, CarPlayShortcut.knobUUID)
            XCTAssertEqual(commands.first?["hidReport"] as? Data, Data([1, 0, 0, 0]))
            XCTAssertEqual(commands.last?["hidReport"] as? Data, Data([0, 0, 0, 0]))
        }
    }

    /// 停止、快进、跳转及未知命令不能意外成为导航确认或焦点移动。
    func testOtherExperimentalCommandsRemainUnmapped() {
        for action in ["stop", "seekForward", "seekBackward", "skipForward", "skipBackward", "position", "rate", "volume", "", "unknown"] {
            XCTAssertNil(CarPlayShortcut.mediaButtonMapping(for: action))
        }
    }

    func testNewDevicesUseDistinctUUIDsAndTheExistingDisplay() throws {
        let devices = CarPlayShortcut.hidDevices(displayUUID: "test-display")
        XCTAssertEqual(devices.count, 2)
        XCTAssertEqual(Set(devices.compactMap { $0["uuid"] as? String }).count, 2)
        for device in devices {
            XCTAssertEqual(device["displayUUID"] as? String, "test-display")
            XCTAssertNotEqual(device["uuid"] as? String, "2a2a2a2a")
            XCTAssertFalse(try XCTUnwrap(device["hidDescriptor"] as? Data).isEmpty)
        }
    }
}
