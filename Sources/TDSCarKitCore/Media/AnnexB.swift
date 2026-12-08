import Foundation

public enum AnnexB {
    /// Splits complete Annex-B access units into raw NAL units (without start codes).
    public static func units(in data: Data) throws -> [Data] {
        let bytes = [UInt8](data)
        guard bytes.count <= 8 * 1024 * 1024 else { throw ProtocolError.limitExceeded("video access unit") }
        var starts: [(Int, Int)] = []; var i = 0
        while i + 2 < bytes.count {
            if bytes[i] == 0, bytes[i + 1] == 0 {
                if bytes[i + 2] == 1 { starts.append((i, 3)); i += 3; continue }
                if i + 3 < bytes.count, bytes[i + 2] == 0, bytes[i + 3] == 1 {
                    starts.append((i, 4)); i += 4; continue
                }
            }
            i += 1
        }
        guard let first = starts.first, bytes.prefix(first.0).allSatisfy({ $0 == 0 }) else {
            throw ProtocolError.malformed("Annex B start code")
        }
        return try starts.enumerated().map { index, entry in
            let begin = entry.0 + entry.1
            let end = index + 1 < starts.count ? starts[index + 1].0 : bytes.count
            guard end > begin else { throw ProtocolError.malformed("empty NAL unit") }
            return Data(bytes[begin..<end])
        }
    }
    public static func lengthPrefixed(_ units: [Data]) throws -> Data {
        var result = Data()
        for unit in units {
            guard !unit.isEmpty, unit.count <= 8 * 1024 * 1024 else { throw ProtocolError.malformed("NAL unit size") }
            result.putBE32(UInt32(unit.count)); result.append(unit)
        }
        return result
    }
}

/// 上游丢帧后，保留丢帧期间收到的参数集，从成功交付的 IDR 重新起播。
struct CarPlayVideoDelivery {
    enum Result: Equatable {
        case forwarded, queueFull, waitingForIDR, resumed
    }

    private(set) var waitingForIDR = false
    private var sps: Data?
    private var pps: Data?

    mutating func offer(_ data: Data, enqueue: (Data, Bool) -> Bool) -> Result {
        if !waitingForIDR {
            if enqueue(data, false) { return .forwarded }
            waitingForIDR = true
            if let units = try? AnnexB.units(in: data) { rememberParameters(in: units) }
            return .queueFull
        }

        guard let units = try? AnnexB.units(in: data) else { return .waitingForIDR }
        rememberParameters(in: units)
        var hasIDR = false
        var hasSPS = false
        var hasPPS = false
        for unit in units {
            guard let header = unit.first, header & 0x80 == 0 else { return .waitingForIDR }
            let type = header & 0x1f
            if (1...4).contains(type) || (19...21).contains(type) { return .waitingForIDR }
            if type == 5 {
                guard header & 0x60 != 0, let slice = try? H264BitstreamInfo.sliceType(unit),
                      slice == 2 || slice == 4 else { return .waitingForIDR }
                hasIDR = true
            }
            if type == 7 { hasSPS = true }
            if type == 8 { hasPPS = true }
        }
        guard hasIDR else { return .waitingForIDR }

        var payload = Data()
        for parameter in [hasSPS ? nil : sps, hasPPS ? nil : pps].compactMap({ $0 }) {
            payload.append(contentsOf: [0, 0, 0, 1])
            payload.append(parameter)
        }
        payload.append(data)
        guard payload.count <= 8 * 1024 * 1024 else { return .waitingForIDR }
        guard enqueue(payload, true) else { return .queueFull }
        self = CarPlayVideoDelivery()
        return .resumed
    }

    private mutating func rememberParameters(in units: [Data]) {
        for unit in units {
            guard let header = unit.first, header & 0x80 == 0, (2...65535).contains(unit.count) else { continue }
            switch header & 0x1f {
            case 7: sps = unit
            case 8: pps = unit
            default: break
            }
        }
    }
}
