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
        let cases: [([[String: Any]], UInt16)] = [
            (CarPlayShortcut.previous.eventCommands, 0x00b6),
            (CarPlayShortcut.playPause.eventCommands, 0x00cd),
            (CarPlayShortcut.next.eventCommands, 0x00b5),
            (CarPlayShortcut.playOnlyCommands, 0x00b0)
        ]
        for (commands, expectedUsage) in cases {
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

    /// 同一个按键可绑定不同手势；第二个相同手势不能覆盖已有设置。
    func testButtonMappingAllowsDifferentGesturesAndRejectsDuplicates() throws {
        let single = CarPlayButtonBinding(button: .playPause, doubleClick: false)
        let double = CarPlayButtonBinding(button: .playPause, doubleClick: true)
        let defaultStop = CarPlayButtonBinding(button: .nextTrack, doubleClick: false)
        var mapping = CarPlayButtonMapping()

        XCTAssertEqual(mapping.action(for: single), .select)
        XCTAssertEqual(mapping.action(for: defaultStop), .stopListening)
        XCTAssertFalse(mapping.assign(single, to: .stopListening))
        XCTAssertEqual(mapping.binding(for: .stopListening), defaultStop)
        XCTAssertTrue(mapping.assign(double, to: .stopListening))
        XCTAssertEqual(mapping.action(for: double), .stopListening)
        XCTAssertTrue(mapping.assign(nil, to: .select))
        XCTAssertTrue(mapping.assign(single, to: .home))

        let data = try JSONEncoder().encode(mapping)
        let reloaded = try JSONDecoder().decode(CarPlayButtonMapping.self, from: data)
        XCTAssertEqual(reloaded.action(for: single), .home)
        XCTAssertEqual(reloaded.action(for: double), .stopListening)
        XCTAssertNil(reloaded.action(for: defaultStop))
        XCTAssertNil(reloaded.binding(for: .select))
        XCTAssertNil(CarPlayButtonAction.stopListening.eventCommands)
    }

    func testButtonMappingUsesMediaConditionForConflictsAndResolution() throws {
        let standard = CarPlayButtonBinding(button: .volumeUp, doubleClick: true)
        let restricted = CarPlayButtonBinding(button: .volumeUp, doubleClick: true, requiresMediaListening: true)
        var mapping = CarPlayButtonMapping()
        XCTAssertTrue(mapping.assign(standard, to: .startListening))
        XCTAssertTrue(mapping.assign(restricted, to: .stopListening))
        XCTAssertFalse(mapping.assign(standard, to: .home))
        XCTAssertFalse(mapping.assign(restricted, to: .home))
        XCTAssertEqual(mapping.resolvedBinding(for: .volumeUp, doubleClick: true, mediaListening: false)?.action, .startListening)
        XCTAssertEqual(mapping.resolvedBinding(for: .volumeUp, doubleClick: true, mediaListening: true)?.action, .stopListening)
        XCTAssertEqual(mapping.resolvedBinding(for: .volumeUp, doubleClick: false, mediaListening: true)?.action, .previousItem)

        let data = try JSONEncoder().encode(mapping)
        var reloaded = try JSONDecoder().decode(CarPlayButtonMapping.self, from: data)
        XCTAssertEqual(reloaded.binding(for: .stopListening), restricted)
        XCTAssertTrue(reloaded.assign(nil, to: .startListening))
        XCTAssertNil(reloaded.resolvedBinding(for: .volumeUp, doubleClick: true, mediaListening: false))
    }

    func testLegacyButtonMappingIsUnrestricted() throws {
        let data = Data(#"{"bindings":["stopListening",{"button":4,"doubleClick":false}]}"#.utf8)
        let mapping = try JSONDecoder().decode(CarPlayButtonMapping.self, from: data)
        XCTAssertEqual(mapping.binding(for: .stopListening), CarPlayButtonBinding(button: .nextTrack, doubleClick: false))
        XCTAssertNil(mapping.binding(for: .startListening))
    }

    /// 四个方向使用 X/Y 绝对轴并回中，不发送滚轮增量。
    func testDirectionalMappingsMoveAxesWithoutTurningWheel() throws {
        let expected: [(CarPlayButtonAction, [UInt8])] = [
            (.up, [0, 0, 129, 0]), (.down, [0, 0, 127, 0]),
            (.left, [0, 129, 0, 0]), (.right, [0, 127, 0, 0])
        ]
        for (action, report) in expected {
            let commands = try XCTUnwrap(action.eventCommands)
            XCTAssertEqual(commands.count, 2)
            XCTAssertEqual(commands.first?["uuid"] as? String, CarPlayShortcut.knobUUID)
            XCTAssertEqual(commands.first?["hidReport"] as? Data, Data(report))
            XCTAssertEqual(commands.last?["hidReport"] as? Data, Data(repeating: 0, count: 4))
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
