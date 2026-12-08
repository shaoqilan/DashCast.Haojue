import Foundation

/// iAP2 导航引导报文及本实验使用的字段。
enum RouteGuidanceMessages {
    static let startID: UInt16 = 0x5200
    static let routeID: UInt16 = 0x5201
    static let maneuverID: UInt16 = 0x5202
    static let stopID: UInt16 = 0x5203
    static let laneID: UInt16 = 0x5204
    static let updateIDs = [routeID, maneuverID, laneID]
    static let maneuverCapacity = 32
    static let laneGuidanceCapacity = 8
    private static let componentID: UInt16 = 4

    static func identificationComponent() throws -> IAP2Parameter {
        let fields = [componentParameter, IAP2Parameter(id: 1, value: Data("DashCast Route Guidance".utf8) + Data([0]))]
            + (UInt16(2)...5).map { numberParameter($0, 256) }
            + [numberParameter(6, UInt16(maneuverCapacity)), numberParameter(7, 256),
               numberParameter(8, UInt16(laneGuidanceCapacity))]
        let bytes = try fields.reduce(into: Data()) { $0.append(try $1.encoded()) }
        return IAP2Parameter(id: 0x001e, value: bytes)
    }

    private static var componentParameter: IAP2Parameter { numberParameter(0, componentID) }

    static func startRequest() -> IAP2Message {
        return IAP2Message(id: startID, parameters: [componentParameter,
            IAP2Parameter(id: 1, value: Data()), IAP2Parameter(id: 2, value: Data())])
    }

    static func stopRequest() -> IAP2Message {
        return IAP2Message(id: stopID, parameters: [componentParameter])
    }

    private static func numberParameter(_ id: UInt16, _ value: UInt16) -> IAP2Parameter {
        var bytes = Data()
        bytes.putBE16(value)
        return IAP2Parameter(id: id, value: bytes)
    }

    struct RouteUpdate {
        let state: UInt8?
        let source: String?
        let sourceSupportsGuidance: Bool?
        let currentRoad: String?
        let destination: String?
        let arrivalTime: UInt64?
        let nextDistance: UInt32?
        let remainingDistance: UInt32?
        let remainingTime: UInt64?
        let hasCursor: Bool
        let nextIndex: UInt16?
        let laneIndex: UInt16?
        let laneCount: UInt16?
        let lanesShowing: Bool?
    }

    struct Maneuver {
        let index: UInt16
        let instruction: String?
        let type: UInt8?
        let nextRoad: String?
    }

    enum Update {
        case route(RouteUpdate)
        case maneuver(Maneuver)
        case lanes(RouteGuidanceLane.Update)
    }

    struct DecodedFrame {
        let update: Update
        let fields: [Field]
    }

    struct Field {
        let id: UInt16
        let name: String
        let value: String
        var invalid = false
    }

    static func decode(_ message: IAP2Message) throws -> DecodedFrame? {
        guard updateIDs.contains(message.id) else { return nil }
        var fields = Fields(parameters: message.parameters)
        let components = fields.indices(0, "显示组件 ID")
        guard components?.contains(componentID) == true else { return nil }
        let update: Update
        if message.id == maneuverID {
            guard let index = fields.number(1, "步骤索引", as: UInt16.self) else {
                throw ProtocolError.malformed("Route Guidance maneuver index")
            }
            update = .maneuver(Maneuver(index: index, instruction: fields.string(2, "转向指令"),
                type: fields.number(3, "转向类型", as: UInt8.self), nextRoad: fields.string(4, "转向后道路")))
            _ = fields.number(5, "与上一步的距离", as: UInt32.self, unit: " 米")
            _ = fields.string(6, "步骤距离显示值")
            _ = fields.number(7, "步骤距离单位代码", as: UInt8.self)
            _ = fields.number(8, "行驶侧代码", as: UInt8.self)
            _ = fields.number(9, "路口类型", as: UInt8.self)
            fields.angles(0x0a, "路口分支角度")
            fields.angles(0x0b, "驶出角度")
            _ = fields.string(0x0d, "出口信息")
        } else if message.id == laneID {
            guard let index = fields.laneIndex(1, "车道引导索引"), index != UInt16.max else {
                throw ProtocolError.malformed("Route Guidance lane index")
            }
            let lanes = fields.lanes(2, "车道信息")
            let description = fields.string(3, "车道引导说明")
            update = .lanes(RouteGuidanceLane.Update(index: index, lanes: lanes, description: description))
        } else {
            let state = fields.number(1, "路线状态", as: UInt8.self)
            _ = fields.number(2, "转向进度状态", as: UInt8.self)
            let currentRoad = fields.string(3, "当前道路")
            let destination = fields.string(4, "目的地")
            let arrivalTime = fields.number(5, "预计到达时间戳", as: UInt64.self)
            let remainingTime = fields.number(6, "剩余时间", as: UInt64.self, unit: " 秒")
            let remainingDistance = fields.number(7, "剩余距离", as: UInt32.self, unit: " 米")
            _ = fields.string(8, "剩余距离显示值")
            _ = fields.number(9, "剩余距离单位代码", as: UInt8.self)
            let nextDistance = fields.number(0x0a, "距下一步", as: UInt32.self, unit: " 米")
            _ = fields.string(0x0b, "距下一步显示值")
            _ = fields.number(0x0c, "距下一步单位代码", as: UInt8.self)
            let cursor = fields.indices(0x0d, "转向索引列表")
            // 单项为下一步，多项依次从当前步骤开始，FFFF 表示无索引。
            let next = cursor.flatMap { $0.dropFirst($0.count > 1 ? 1 : 0).first }
            _ = fields.number(0x0e, "路线转向数", as: UInt16.self)
            _ = fields.number(0x0f, "导航界面可见代码", as: UInt8.self)
            let laneIndex = fields.number(0x10, "当前车道引导索引", as: UInt16.self)
            let laneCount = fields.number(0x11, "路线车道引导总数", as: UInt16.self)
            let lanesShowing = fields.boolean(0x12, "车道引导正在显示")
            let source = fields.string(0x13, "导航应用")
            let supportsGuidance = fields.boolean(0x14, "来源支持导航引导")
            update = .route(RouteUpdate(state: state, source: source, sourceSupportsGuidance: supportsGuidance,
                currentRoad: currentRoad, destination: destination, arrivalTime: arrivalTime,
                nextDistance: nextDistance, remainingDistance: remainingDistance, remainingTime: remainingTime,
                hasCursor: cursor != nil, nextIndex: next == UInt16.max ? nil : next,
                laneIndex: laneIndex, laneCount: laneCount, lanesShowing: lanesShowing))
        }
        return DecodedFrame(update: update, fields: fields.report())
    }

    private struct Fields {
        let parameters: [IAP2Parameter]
        private var decoded: [Field] = []

        init(parameters: [IAP2Parameter]) {
            self.parameters = parameters
        }

        mutating func value(_ id: UInt16, _ name: String) -> Data? {
            let matches = parameters.filter { $0.id == id }
            guard matches.count <= 1 else {
                decoded.append(.init(id: id, name: name, value: "重复字段（\(matches.count) 项）", invalid: true))
                return nil
            }
            return matches.first?.value
        }

        mutating func number<T: FixedWidthInteger & UnsignedInteger>(
            _ id: UInt16, _ name: String, as type: T.Type, unit: String = ""
        ) -> T? {
            guard let bytes = value(id, name) else { return nil }
            guard bytes.count == MemoryLayout<T>.size else {
                invalid(id, name, bytes)
                return nil
            }
            let result = bytes.reduce(T.zero) { ($0 << 8) | T($1) }
            decoded.append(.init(id: id, name: name, value: "\(result)\(unit)"))
            return result
        }

        mutating func string(_ id: UInt16, _ name: String) -> String? {
            guard let bytes = value(id, name) else { return nil }
            guard let text = String(bytes: bytes.prefix(while: { $0 != 0 }), encoding: .utf8) else {
                invalid(id, name, bytes)
                return nil
            }
            let limited = String(text.prefix(256))
            decoded.append(.init(id: id, name: name, value: limited.isEmpty ? "空字符串" : limited))
            return limited
        }

        mutating func boolean(_ id: UInt16, _ name: String) -> Bool? {
            guard let bytes = value(id, name) else { return nil }
            guard bytes.count == 1, let first = bytes.first, first <= 1 else {
                invalid(id, name, bytes)
                return nil
            }
            decoded.append(.init(id: id, name: name, value: first == 1 ? "是" : "否"))
            return first == 1
        }

        mutating func indices(_ id: UInt16, _ name: String) -> [UInt16]? {
            guard let bytes = value(id, name) else { return nil }
            guard bytes.count.isMultiple(of: 2), bytes.count <= 32 else {
                invalid(id, name, bytes)
                return nil
            }
            let values = stride(from: 0, to: bytes.count, by: 2).map { bytes.be16($0) }
            let text = values.map { $0 == UInt16.max ? "无索引" : String($0) }.joined(separator: "、")
            decoded.append(.init(id: id, name: name, value: values.isEmpty ? "空列表" : text))
            return values
        }

        mutating func angles(_ id: UInt16, _ name: String) {
            for field in parameters.filter({ $0.id == id }).prefix(16) {
                guard field.value.count == 2 else { invalid(id, name, field.value); continue }
                let angle = Int16(bitPattern: field.value.be16(0))
                decoded.append(.init(id: id, name: name, value: "\(angle)°"))
            }
        }

        mutating func laneIndex(_ id: UInt16, _ name: String) -> UInt16? {
            guard let bytes = value(id, name) else { return nil }
            guard let index = RouteGuidanceLane.indexValue(bytes) else {
                invalid(id, name, bytes)
                return nil
            }
            decoded.append(.init(id: id, name: name, value: String(index)))
            return index
        }

        mutating func lanes(_ id: UInt16, _ name: String) -> [RouteGuidanceLane]? {
            let groups = parameters.filter { $0.id == id }.map(\.value)
            guard !groups.isEmpty else { return nil }
            do {
                let lanes = try RouteGuidanceLane.decode(groups)
                decoded.append(.init(id: id, name: name, value: "\(lanes.count) 条车道"))
                for lane in lanes {
                    let angles = lane.angles.map { "\($0)°" }.joined(separator: "、")
                    let values = [lane.status.map { "状态码 \($0)" }, angles.isEmpty ? nil : "方向角 \(angles)",
                                  lane.highlightedAngle.map { "高亮角 \($0)°" }]
                    decoded.append(.init(id: id, name: "车道 \(lane.index)",
                                         value: values.compactMap { $0 }.joined(separator: " · ")))
                }
                return lanes
            } catch {
                decoded.append(.init(id: id, name: name, value: error.localizedDescription, invalid: true))
                return nil
            }
        }

        private mutating func invalid(_ id: UInt16, _ name: String, _ data: Data) {
            decoded.append(.init(id: id, name: name, value: "格式无效 · " + Self.hex(data), invalid: true))
        }

        func report() -> [Field] {
            let known = Set(decoded.map(\.id))
            let unknown = parameters.lazy.filter { !known.contains($0.id) }.prefix(12)
            return decoded + Array(unknown.map { Field(id: $0.id, name: "未解析字段", value: Self.hex($0.value)) })
        }

        private static func hex(_ data: Data) -> String {
            let bytes = data.prefix(16).map { String(format: "%02X", $0) }.joined(separator: " ")
            return "\(data.count) 字节 \(bytes)" + (data.count > 16 ? " …" : "")
        }
    }
}
