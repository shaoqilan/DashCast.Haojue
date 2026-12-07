import Foundation

/// iAP2 导航引导报文及本实验使用的字段。
enum RouteGuidanceMessages {
    static let startID: UInt16 = 0x5200
    static let routeID: UInt16 = 0x5201
    static let maneuverID: UInt16 = 0x5202
    static let stopID: UInt16 = 0x5203
    static let maneuverCapacity = 32
    private static let componentID: UInt16 = 4

    static func identificationComponent() throws -> IAP2Parameter {
        let fields = [componentParameter, IAP2Parameter(id: 1, value: Data("DashCast Route Guidance".utf8) + Data([0]))]
            + (UInt16(2)...5).map { numberParameter($0, 256) }
            + [numberParameter(6, UInt16(maneuverCapacity))]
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
        let currentRoad: String?
        let destination: String?
        let nextDistance: UInt32?
        let remainingDistance: UInt32?
        let remainingTime: UInt64?
        let hasCursor: Bool
        let nextIndex: UInt16?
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
    }

    static func decode(_ message: IAP2Message) throws -> Update? {
        let fields = Fields(parameters: message.parameters)
        guard message.id == routeID || message.id == maneuverID, let components = try fields.value(0),
              components.count.isMultiple(of: 2),
              stride(from: 0, to: components.count, by: 2).contains(where: { components.be16($0) == componentID }) else {
            return nil
        }
        if message.id == maneuverID {
            guard let index = try fields.number(1, as: UInt16.self) else {
                throw ProtocolError.malformed("Route Guidance maneuver index")
            }
            return try .maneuver(Maneuver(index: index, instruction: fields.string(2),
                type: fields.number(3, as: UInt8.self), nextRoad: fields.string(4)))
        }
        let cursor = try fields.value(0x0d)
        let index: UInt16?
        // 单项为下一步，两项依次为当前和下一步，FFFF 表示无索引。
        if let cursor, cursor.count == 2 || cursor.count == 4 {
            let candidate = cursor.be16(cursor.count - 2)
            index = candidate == UInt16.max ? nil : candidate
        } else {
            index = nil
        }
        return try .route(RouteUpdate(state: fields.number(1, as: UInt8.self), source: fields.string(0x13),
            currentRoad: fields.string(3), destination: fields.string(4),
            nextDistance: fields.number(0x0a, as: UInt32.self), remainingDistance: fields.number(7, as: UInt32.self),
            remainingTime: fields.number(6, as: UInt64.self), hasCursor: cursor != nil, nextIndex: index))
    }

    private struct Fields {
        let parameters: [IAP2Parameter]

        func value(_ id: UInt16) throws -> Data? {
            let matches = parameters.filter { $0.id == id }
            guard matches.count <= 1 else { throw ProtocolError.malformed("duplicate Route Guidance field \(id)") }
            return matches.first?.value
        }

        func number<T: FixedWidthInteger & UnsignedInteger>(_ id: UInt16, as type: T.Type) throws -> T? {
            guard let bytes = try value(id) else { return nil }
            guard bytes.count == MemoryLayout<T>.size else {
                throw ProtocolError.malformed("Route Guidance number length for field \(id)")
            }
            return bytes.reduce(T.zero) { ($0 << 8) | T($1) }
        }

        func string(_ id: UInt16) throws -> String? {
            guard let bytes = try value(id) else { return nil }
            guard let text = String(bytes: bytes.prefix(while: { $0 != 0 }), encoding: .utf8) else {
                throw ProtocolError.malformed("Route Guidance text for field \(id)")
            }
            return String(text.prefix(256))
        }
    }
}
