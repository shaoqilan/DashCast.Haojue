import AVFoundation

/// 仪表直通的会话状态和 Core Media 适配。编码与拉帧仍由各自模块负责。
final class InstrumentH264Passthrough {
    enum Mode: String {
        case baseline = "转码"
        case waitingForIDR = "等待直通 IDR"
        case direct = "直通"
    }

    private(set) var mode = Mode.baseline
    private var format: CMVideoFormatDescription?
    private var packetizer: H264Passthrough?
    var isAttempting: Bool { mode != .baseline }

    func begin() {
        reset()
        mode = .waitingForIDR
    }

    func reset() {
        mode = .baseline
        format = nil
        packetizer = nil
    }

    func output(_ sample: CMSampleBuffer, targetWidth: Int, targetHeight: Int,
                maximumBytes: Int) throws -> H264Passthrough.Frame? {
        guard isAttempting, CMSampleBufferGetNumSamples(sample) == 1,
              let current = CMSampleBufferGetFormatDescription(sample),
              CMFormatDescriptionGetMediaSubType(current) == kCMVideoCodecType_H264,
              let block = CMSampleBufferGetDataBuffer(sample) else {
            throw H264Passthrough.Rejection("缺少有效的单帧 H.264 压缩样本")
        }
        if let format {
            guard CMFormatDescriptionEqual(format, otherFormatDescription: current) else {
                throw H264Passthrough.Rejection("输入 H.264 格式或参数集变化")
            }
        } else {
            let dimensions = CMVideoFormatDescriptionGetDimensions(current)
            guard dimensions.width == Int32(targetWidth), dimensions.height == Int32(targetHeight) else {
                throw H264Passthrough.Rejection("实际 H.264 尺寸 \(dimensions.width)×\(dimensions.height) 与仪表协商 \(targetWidth)×\(targetHeight) 不一致")
            }
            let parameters = try Self.readParameters(current)
            packetizer = try H264Passthrough(actualWidth: Int(dimensions.width), actualHeight: Int(dimensions.height),
                                             targetWidth: targetWidth, targetHeight: targetHeight,
                                             parameterSets: parameters.sets, lengthBytes: parameters.length)
            format = current
        }
        let length = CMBlockBufferGetDataLength(block)
        guard length > 0, length <= maximumBytes else { throw H264Passthrough.Rejection("压缩样本为空或超限") }
        var bytes = Data(count: length)
        let status = bytes.withUnsafeMutableBytes {
            CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: length, destination: $0.baseAddress!)
        }
        guard status == noErr else { throw H264Passthrough.Rejection("无法读取压缩样本") }
        let frame = try packetizer?.pack(bytes, maximumBytes: maximumBytes)
        if frame != nil { mode = .direct }
        return frame
    }

    private static func readParameters(_ format: CMVideoFormatDescription) throws -> (sets: [Data], length: Int) {
        var sets: [Data] = []
        var parameterCount = 0
        var headerLength: Int32 = 0
        for index in 0..<2 {
            var pointer: UnsafePointer<UInt8>?
            var size = 0
            let status = CMVideoFormatDescriptionGetH264ParameterSetAtIndex(format, parameterSetIndex: index,
                parameterSetPointerOut: &pointer, parameterSetSizeOut: &size,
                parameterSetCountOut: &parameterCount, nalUnitHeaderLengthOut: &headerLength)
            guard status == noErr, let pointer, size > 0, size <= 65_535, parameterCount == 2 else {
                throw H264Passthrough.Rejection("缺少可读取的单组 SPS/PPS")
            }
            sets.append(Data(bytes: pointer, count: size))
        }
        return (sets, Int(headerLength))
    }
}
