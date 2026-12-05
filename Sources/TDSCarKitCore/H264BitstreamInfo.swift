import Foundation

/// 只读取 H.264 参数集及切片头的诊断字段，不解码画面，也不输出原始视频载荷。
public enum H264BitstreamInfo {
    public enum Failure: Error { case truncated, invalid }

    /// SPS 头部声明的编码参数；色度采样与位深不等同于解码后的显示缓冲格式。
    public struct Sequence: Equatable {
        public let profile: Int
        public let constraints: Int
        public let level: Int
        public let identifier: Int
        public let chromaFormat: Int
        public let separateColourPlane: Bool
        public let lumaBitDepth: Int
        public let chromaBitDepth: Int

        public var summary: String {
            let names = [66: "Baseline", 77: "Main", 88: "Extended", 100: "High", 110: "High 10", 122: "High 4:2:2", 244: "High 4:4:4"]
            let profileName = profile == 66 && constraints & 0x40 != 0 ? "Constrained Baseline" : names[profile] ?? "其他档次"
            let levelName = level == 11 && [66, 77, 88].contains(profile) && constraints & 0x10 != 0
                ? "1b" : "\(level / 10).\(level % 10)"
            let chroma = ["单色", "4:2:0", "4:2:2", "4:4:4"][chromaFormat]
            return "profile=\(profileName)(\(profile)) level=\(levelName)(\(level)) constraints=\(constraints) sps_id=\(identifier) 编码色度采样=\(chroma) 位深Y/C=\(lumaBitDepth)/\(chromaBitDepth) 独立色平面=\(separateColourPlane)"
        }
    }

    /// PPS 头部声明的熵编码方式及其关联 SPS。
    public struct Picture: Equatable {
        public let identifier: Int
        public let sequenceIdentifier: Int
        public let cabac: Bool

        public var summary: String {
            return "pps_id=\(identifier) sps_id=\(sequenceIdentifier) 熵编码=\(cabac ? "CABAC" : "CAVLC")"
        }
    }

    /// 解析 SPS 中的编码档次、色度采样和位深字段；不支持的档次保留为未知。
    public static func sequence(_ nal: Data) throws -> Sequence {
        guard let first = nal.first, first & 0x80 == 0, first & 31 == 7 else { throw Failure.invalid }
        var reader = Reader(nal)
        let profile = try reader.bits(8), constraints = try reader.bits(8), level = try reader.bits(8)
        let identifier = try reader.unsignedExpGolomb()
        guard identifier <= 31, constraints & 3 == 0 else { throw Failure.invalid }
        var chroma = 1, separate = false, lumaDepth = 8, chromaDepth = 8
        if [100, 110, 122, 244, 44, 83, 86, 118, 128, 138, 139, 134, 135, 144].contains(profile) {
            chroma = try reader.unsignedExpGolomb()
            guard chroma <= 3 else { throw Failure.invalid }
            if chroma == 3 { separate = try reader.bits(1) != 0 }
            lumaDepth += try reader.unsignedExpGolomb()
            chromaDepth += try reader.unsignedExpGolomb()
            guard lumaDepth <= 14, chromaDepth <= 14 else { throw Failure.invalid }
        } else if ![66, 77, 88].contains(profile) {
            throw Failure.invalid
        }
        return Sequence(profile: profile, constraints: constraints, level: level, identifier: identifier,
                        chromaFormat: chroma, separateColourPlane: separate, lumaBitDepth: lumaDepth, chromaBitDepth: chromaDepth)
    }

    /// 解析 PPS 开头的标识与熵编码方式。
    public static func picture(_ nal: Data) throws -> Picture {
        guard let first = nal.first, first & 0x80 == 0, first & 31 == 8 else { throw Failure.invalid }
        var reader = Reader(nal)
        let identifier = try reader.unsignedExpGolomb(), sequence = try reader.unsignedExpGolomb()
        guard identifier <= 255, sequence <= 31 else { throw Failure.invalid }
        return Picture(identifier: identifier, sequenceIdentifier: sequence, cabac: try reader.bits(1) != 0)
    }

    /// 返回普通或 IDR 切片的类型；B 类切片返回 1，无法解析时抛错。
    public static func sliceType(_ nal: Data) throws -> Int {
        guard let first = nal.first, first & 0x80 == 0, [1, 5].contains(Int(first & 31)) else { throw Failure.invalid }
        var reader = Reader(nal)
        _ = try reader.unsignedExpGolomb()
        let type = try reader.unsignedExpGolomb()
        guard type <= 9, try reader.unsignedExpGolomb() <= 255 else { throw Failure.invalid }
        return type % 5
    }

    /// 诊断只读有限的 NAL 头部，移除防竞争字节后按位读取。
    private struct Reader {
        private var bytes: [UInt8] = []
        private var offset = 0

        init(_ nal: Data) {
            var zeros = 0
            for byte in nal.dropFirst().prefix(128) {
                if zeros >= 2 && byte == 3 { zeros = 0; continue }
                bytes.append(byte)
                zeros = byte == 0 ? zeros + 1 : 0
            }
        }

        mutating func bits(_ count: Int) throws -> Int {
            guard count >= 0, count <= 30, offset + count <= bytes.count * 8 else { throw Failure.truncated }
            var result = 0
            for _ in 0..<count {
                result = (result << 1) | Int((bytes[offset / 8] >> (7 - offset % 8)) & 1)
                offset += 1
            }
            return result
        }

        mutating func unsignedExpGolomb() throws -> Int {
            var zeros = 0
            while try bits(1) == 0 {
                zeros += 1
                guard zeros <= 30 else { throw Failure.invalid }
            }
            return (1 << zeros) - 1 + (try bits(zeros))
        }
    }
}
