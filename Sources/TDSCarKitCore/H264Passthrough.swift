import Foundation

/// 将受限的 H.264 访问单元换封包，保留画面 NAL，不接触解码器。
struct H264Passthrough {
    struct Rejection: LocalizedError {
        let reason: String
        init(_ reason: String) { self.reason = reason }
        var errorDescription: String? { reason }
    }

    struct Frame {
        let bytes: Data
        let isIDR: Bool
    }

    let sequence: H264BitstreamInfo.Sequence
    private let sps: Data
    private let pps: Data
    private let pictureID: Int
    private let frameNumberBits: Int
    private let lengthBytes: Int
    private var lastFrameNumber: Int?

    init(actualWidth: Int, actualHeight: Int, targetWidth: Int, targetHeight: Int,
         parameterSets: [Data], lengthBytes: Int) throws {
        guard actualWidth == targetWidth, actualHeight == targetHeight,
              actualWidth > 0, actualHeight > 0 else {
            throw Rejection("实际 H.264 尺寸与仪表协商尺寸不一致")
        }
        guard [1, 2, 4].contains(lengthBytes), parameterSets.count == 2,
              let sps = parameterSets.first, let pps = parameterSets.last,
              sps.count <= 65_535, pps.count <= 65_535 else {
            throw Rejection("缺少单组 SPS/PPS，或 NAL 长度字段不受支持")
        }
        guard Self.hasValidEscaping(sps), Self.hasValidEscaping(pps) else {
            throw Rejection("SPS/PPS 的防竞争字节无效")
        }
        let sequence: H264BitstreamInfo.Sequence
        let picture: H264BitstreamInfo.Picture
        do {
            sequence = try H264BitstreamInfo.sequence(sps)
            picture = try H264BitstreamInfo.picture(pps)
        } catch { throw Rejection("SPS/PPS 无法解析") }
        // Level 3.0 Baseline 已作为本项目转码输出使用，其他档次和级别留待真机验证。
        guard sequence.profile == 66, sequence.level == 30 else {
            throw Rejection("Profile/Level 未验证，\(sequence.summary)")
        }
        let macroblocks = ((actualWidth + 15) / 16) * ((actualHeight + 15) / 16)
        guard macroblocks <= 1_620, macroblocks * InstrumentVideoProfile.maximumFPS <= 40_500,
              picture.sequenceIdentifier == sequence.identifier, !picture.cabac else {
            throw Rejection("尺寸超出 Level 3.0，或 PPS 与 SPS 不匹配／使用 CABAC")
        }
        do {
            frameNumberBits = try H264BitstreamInfo.passthroughFrameNumberBits(sps)
            try H264BitstreamInfo.verifyPassthroughPicture(pps)
        } catch let error as Rejection { throw error }
        catch { throw Rejection("SPS/PPS 顺序相关字段不完整") }
        self.sequence = sequence
        self.sps = sps
        self.pps = pps
        pictureID = picture.identifier
        self.lengthBytes = lengthBytes
    }

    /// 仅接受每个 AU 一个完整画面的保守子集，起播前跳过任何非 IDR。
    mutating func pack(_ payload: Data, maximumBytes: Int) throws -> Frame? {
        guard !payload.isEmpty, payload.count <= maximumBytes else { throw Rejection("压缩样本为空或过大") }
        var offset = payload.startIndex
        var unitCount = 0
        var units: [Data] = []
        var picture: (number: Int, idr: Bool)?
        while offset < payload.endIndex {
            guard payload.endIndex - offset >= lengthBytes else { throw Rejection("NAL 长度字段截断") }
            let end = offset + lengthBytes
            let size = payload[offset..<end].reduce(0) { ($0 << 8) | Int($1) }
            offset = end
            guard size > 0, size <= payload.endIndex - offset, unitCount < 128 else {
                throw Rejection("NAL 长度无效或访问单元的 NAL 过多")
            }
            unitCount += 1
            let nal = payload.subdata(in: offset..<(offset + size))
            offset += size
            let header = nal[nal.startIndex]
            guard header & 0x80 == 0, Self.hasValidEscaping(nal) else {
                throw Rejection("NAL 头无效或包含未转义的 Annex B 起始码")
            }
            switch header & 31 {
            case 7 where nal == sps, 8 where nal == pps:
                continue // 起播时统一写入与切片匹配的参数集。
            case 7, 8:
                throw Rejection("访问单元中的 SPS/PPS 发生变化")
            case 1, 5:
                let slice: (firstMacroblock: Int, type: Int, pps: Int, frame: Int)
                do { slice = try H264BitstreamInfo.passthroughSlice(nal, frameNumberBits: frameNumberBits) }
                catch { throw Rejection("切片头无效，B 帧及帧序无法确认") }
                if slice.type == 1 { throw Rejection("观察到 B 帧") }
                let idr = header & 31 == 5
                guard picture == nil, slice.firstMacroblock == 0, slice.pps == pictureID,
                      header & 0x60 != 0,
                      idr ? (slice.type == 2 && slice.frame == 0) : [0, 2].contains(slice.type) else {
                    throw Rejection("多切片、非参考帧、未知 PPS 或不受支持的切片类型")
                }
                picture = (slice.frame, idr)
            case 9:
                continue // 用包尾 AUD 提供与转码模式相同的访问单元边界。
            case 6, 12:
                break
            default:
                throw Rejection("不支持的 NAL 类型 \(header & 31)")
            }
            units.append(nal)
        }
        guard let picture else { throw Rejection("访问单元缺少画面切片") }
        if !picture.idr {
            guard let lastFrameNumber else { return nil }
            guard picture.number == (lastFrameNumber + 1) % (1 << frameNumberBits) else {
                throw Rejection("参考帧号不连续，或出现未验证的帧重排序")
            }
        }

        var result = Data()
        let startCode = Data([0, 0, 0, 1])
        for unit in (picture.idr ? [sps, pps] : []) + units {
            result.append(startCode)
            result.append(unit)
        }
        result.append(contentsOf: [0, 0, 0, 1, 9, 0xf0])
        guard result.count <= maximumBytes else { throw Rejection("Annex B 输出包超出协议上限") }
        lastFrameNumber = picture.number
        return Frame(bytes: result, isIDR: picture.idr)
    }

    /// 长度前缀载荷直接写入 Annex B，所以不能含裸起始码或无效的防竞争字节。
    private static func hasValidEscaping(_ nal: Data) -> Bool {
        return nal.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            guard bytes.count > 1 else { return false }
            var zeros = 0
            for index in 1..<bytes.count {
                let byte = bytes[index]
                if zeros == 2 {
                    if byte < 3 { return false }
                    if byte == 3 {
                        guard index + 1 < bytes.count, bytes[index + 1] <= 3 else { return false }
                        zeros = 0
                        continue
                    }
                }
                zeros = byte == 0 ? zeros + 1 : 0
            }
            return true
        }
    }
}
