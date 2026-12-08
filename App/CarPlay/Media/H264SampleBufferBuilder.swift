import Foundation
import CoreMedia

/// 按视频流保存 H.264 参数集，供独立的显示和转码队列构造压缩样本。
struct H264SampleBufferBuilder {
    private(set) var format: CMVideoFormatDescription?
    private var sps: Data?
    private var pps: Data?

    mutating func makeSample(accessUnit: Data) throws -> (sample: CMSampleBuffer, keyframe: Bool, byteCount: Int)? {
        let units = try AnnexB.units(in: accessUnit)
        var picture: [Data] = []
        var changed = false
        for unit in units {
            switch unit.first! & 0x1f {
            case 7: if sps != unit { sps = unit; changed = true }
            case 8: if pps != unit { pps = unit; changed = true }
            default: picture.append(unit)
            }
        }
        if changed || format == nil, let sps, let pps {
            var newFormat: CMVideoFormatDescription?
            let status = sps.withUnsafeBytes { s in pps.withUnsafeBytes { p in
                let pointers = [s.bindMemory(to: UInt8.self).baseAddress!, p.bindMemory(to: UInt8.self).baseAddress!]
                let sizes = [sps.count, pps.count]
                return CMVideoFormatDescriptionCreateFromH264ParameterSets(allocator: kCFAllocatorDefault,
                    parameterSetCount: 2, parameterSetPointers: pointers, parameterSetSizes: sizes,
                    nalUnitHeaderLength: 4, formatDescriptionOut: &newFormat)
            } }
            guard status == noErr else { throw ProtocolError.malformed("H.264 parameters (\(status))") }
            format = newFormat
        }
        guard !picture.isEmpty else { return nil }
        guard let format else { throw ProtocolError.malformed("H.264 frame arrived before SPS/PPS") }
        let keyframe = picture.contains { ($0.first! & 0x1f) == 5 }
        let bytes = try AnnexB.lengthPrefixed(picture)
        var block: CMBlockBuffer?
        var status = CMBlockBufferCreateWithMemoryBlock(allocator: kCFAllocatorDefault, memoryBlock: nil,
            blockLength: bytes.count, blockAllocator: kCFAllocatorDefault, customBlockSource: nil,
            offsetToData: 0, dataLength: bytes.count, flags: 0, blockBufferOut: &block)
        guard status == noErr, let block else { throw ProtocolError.malformed("video buffer allocation") }
        status = bytes.withUnsafeBytes { CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: bytes.count) }
        guard status == noErr else { throw ProtocolError.malformed("video buffer copy") }
        var sample: CMSampleBuffer?
        var size = bytes.count
        var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 30),
            presentationTimeStamp: CMClockGetTime(CMClockGetHostTimeClock()), decodeTimeStamp: .invalid)
        status = CMSampleBufferCreateReady(allocator: kCFAllocatorDefault, dataBuffer: block, formatDescription: format,
            sampleCount: 1, sampleTimingEntryCount: 1, sampleTimingArray: &timing,
            sampleSizeEntryCount: 1, sampleSizeArray: &size, sampleBufferOut: &sample)
        guard status == noErr, let sample else { throw ProtocolError.malformed("video sample construction") }
        return (sample, keyframe, bytes.count)
    }
}
