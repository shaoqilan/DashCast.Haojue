import Foundation

/// 从小型 ZIP 主题中直接读取两个文件，校验目录与 CRC，避免解包到磁盘。
enum InstrumentThemeArchive {
    static func read(_ data: Data) throws -> [String: Data] {
        let failure = InstrumentThemePackage.Failure.archive
        guard (22...InstrumentThemePackage.sizeLimit).contains(data.count) else { throw failure }
        let end = data.count - 22
        guard uint32(data, end) == 0x06054b50, uint16(data, end + 4) == 0, uint16(data, end + 6) == 0,
              uint16(data, end + 8) == 2, uint16(data, end + 10) == 2, uint16(data, end + 20) == 0 else { throw failure }
        let directorySize = Int(uint32(data, end + 12))
        let directory = Int(uint32(data, end + 16))
        guard directory <= end, directorySize == end - directory else { throw failure }

        let expected = Set(["theme.json", "theme.js"])
        var entries: [String: Data] = [:]
        var directoryOffset = directory
        var localRanges: [Range<Int>] = []
        for _ in expected {
            let offset = directoryOffset
            guard end - offset >= 46, uint32(data, offset) == 0x02014b50,
                  uint16(data, offset + 8) & ~UInt16(0x0800) == 0, uint16(data, offset + 10) == 0,
                  uint16(data, offset + 34) == 0 else { throw failure }
            let checksum = uint32(data, offset + 16)
            let length = Int(uint32(data, offset + 20))
            let nameLength = Int(uint16(data, offset + 28))
            let extraLength = Int(uint16(data, offset + 30))
            let commentLength = Int(uint16(data, offset + 32))
            let header = Int(uint32(data, offset + 42))
            let entryEnd = offset + 46 + nameLength + extraLength + commentLength
            guard entryEnd <= end, length > 0, length == Int(uint32(data, offset + 24)),
                  length <= directory, header <= directory - 30 else { throw failure }
            let nameBytes = slice(data, (offset + 46)..<(offset + 46 + nameLength))
            guard let name = String(data: nameBytes, encoding: .utf8), expected.contains(name), entries[name] == nil,
                  uint32(data, header) == 0x04034b50, uint16(data, header + 6) == uint16(data, offset + 8),
                  uint16(data, header + 8) == 0, uint32(data, header + 14) == checksum,
                  Int(uint32(data, header + 18)) == length, Int(uint32(data, header + 22)) == length,
                  Int(uint16(data, header + 26)) == nameLength else { throw failure }
            let nameStart = header + 30
            let start = nameStart + nameLength + Int(uint16(data, header + 28))
            guard start <= directory - length, slice(data, nameStart..<(nameStart + nameLength)) == nameBytes else { throw failure }
            let contents = slice(data, start..<(start + length))
            guard crc32(contents) == checksum else { throw failure }
            entries[name] = contents
            localRanges.append(header..<(start + length))
            directoryOffset = entryEnd
        }
        let ordered = localRanges.sorted { $0.lowerBound < $1.lowerBound }
        guard directoryOffset == end, ordered[0].lowerBound == 0, ordered[0].upperBound == ordered[1].lowerBound,
              ordered[1].upperBound == directory else { throw failure }
        return entries
    }

    private static func slice(_ data: Data, _ range: Range<Int>) -> Data {
        return Data(data.dropFirst(range.lowerBound).prefix(range.count))
    }

    private static func uint16(_ data: Data, _ offset: Int) -> UInt16 {
        return UInt16(data.byte(offset)) | (UInt16(data.byte(offset + 1)) << 8)
    }

    private static func uint32(_ data: Data, _ offset: Int) -> UInt32 {
        return UInt32(uint16(data, offset)) | (UInt32(uint16(data, offset + 2)) << 16)
    }

    private static func crc32(_ data: Data) -> UInt32 {
        var crc = UInt32.max
        for byte in data {
            crc ^= UInt32(byte)
            for _ in 0..<8 {
                crc = (crc >> 1) ^ (crc & 1 == 0 ? 0 : 0xedb88320)
            }
        }
        return ~crc
    }
}
