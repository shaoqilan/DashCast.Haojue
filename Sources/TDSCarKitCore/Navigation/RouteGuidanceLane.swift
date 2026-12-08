import Foundation

/// 一条车道的编号、可用状态和实际报文中的方向角。
struct RouteGuidanceLane {
    let index: UInt16
    var status: UInt8?
    var angles: [Int16] = []
    var highlightedAngle: Int16?

    struct Update {
        let index: UInt16
        let lanes: [RouteGuidanceLane]?
        let description: String?
    }

    /// 车道详情可拆成重复的外层 TLV，也可在单个 TLV 中用索引字段分隔。
    static func decode(_ groups: [Data]) throws -> [Self] {
        var lanes: [Self] = []
        for group in groups {
            var lane: Self?
            for field in try IAP2Parameter.parse(group) {
                if field.id == 0 {
                    if let lane { lanes.append(lane) }
                    guard lanes.count < 16, let index = indexValue(field.value) else {
                        throw ProtocolError.malformed("Route Guidance lane position")
                    }
                    lane = Self(index: index)
                    continue
                }
                guard (1...3).contains(field.id) else { continue }
                guard var current = lane else { throw ProtocolError.malformed("Route Guidance lane position missing") }
                switch field.id {
                case 1:
                    guard field.value.count == 1, let status = field.value.first else {
                        throw ProtocolError.malformed("Route Guidance lane status length")
                    }
                    current.status = status
                case 2:
                    let values = try angleValues(field.value)
                    guard current.angles.count + values.count <= 16 else {
                        throw ProtocolError.limitExceeded("Route Guidance lane angles")
                    }
                    current.angles.append(contentsOf: values)
                case 3:
                    let values = try angleValues(field.value)
                    guard values.count == 1 else { throw ProtocolError.malformed("Route Guidance highlighted angle") }
                    current.highlightedAngle = values.first
                default: break
                }
                lane = current
            }
            if let lane {
                lanes.append(lane)
            } else if !group.isEmpty {
                throw ProtocolError.malformed("Route Guidance lane position missing")
            }
        }
        guard Set(lanes.map(\.index)).count == lanes.count else {
            throw ProtocolError.malformed("duplicate Route Guidance lane position")
        }
        return lanes.sorted { $0.index < $1.index }
    }

    static func indexValue(_ bytes: Data) -> UInt16? {
        switch bytes.count {
        case 1: return bytes.first.map { UInt16($0) }
        case 2: return bytes.be16(0)
        default: return nil
        }
    }

    private static func angleValues(_ bytes: Data) throws -> [Int16] {
        guard !bytes.isEmpty, bytes.count <= 32 else { throw ProtocolError.malformed("Route Guidance lane angle length") }
        if bytes.count == 1, let angle = bytes.first { return [Int16(angle)] }
        guard bytes.count.isMultiple(of: 2) else { throw ProtocolError.malformed("Route Guidance lane angle length") }
        return stride(from: 0, to: bytes.count, by: 2).map { Int16(bitPattern: bytes.be16($0)) }
    }
}
