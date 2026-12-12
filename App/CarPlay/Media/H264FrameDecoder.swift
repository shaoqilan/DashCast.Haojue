import Foundation
import AVFoundation
import CoreImage
import VideoToolbox

/// 单条 H.264 输入的格式、参考帧和解码器由调用方的串行队列维护。
final class H264FrameDecoder {
    struct Failure: LocalizedError {
        let operation: String
        let status: OSStatus

        var errorDescription: String? { "H.264 \(operation)失败：\(status)" }
    }

    private final class DecodedFrame {
        var status: OSStatus = noErr
        var image: CVPixelBuffer?
    }
    private var decoder: VTDecompressionSession?
    private(set) var inputFormat: CMFormatDescription?
    private(set) var needsInputKeyframe = true

    deinit { reset() }

    /// 解码主题使用的原始 CarPlay 帧，无需配置仪表编码器。
    func decode(_ sample: CMSampleBuffer, format: CMFormatDescription, keyframe: Bool) throws -> CIImage? {
        if let previous = inputFormat, !CMFormatDescriptionEqual(previous, otherFormatDescription: format) {
            reset()
        }
        guard !needsInputKeyframe || keyframe else { return nil }
        if decoder == nil {
            let attributes: [CFString: Any] = [kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA,
                kCVPixelBufferIOSurfacePropertiesKey: [:], kCVPixelBufferMetalCompatibilityKey: true]
            let status = VTDecompressionSessionCreate(allocator: kCFAllocatorDefault, formatDescription: format,
                decoderSpecification: nil, imageBufferAttributes: attributes as CFDictionary,
                outputCallback: nil, decompressionSessionOut: &decoder)
            guard status == noErr else { throw Failure(operation: "创建解码器", status: status) }
            inputFormat = format
        }
        guard let decoder else { throw Failure(operation: "创建解码器", status: kVTInvalidSessionErr) }
        let decoded = DecodedFrame()
        // 不启用异步解码，回调在 DecodeFrame 返回前完成。
        let decodeStatus = VTDecompressionSessionDecodeFrame(decoder, sampleBuffer: sample, flags: [], infoFlagsOut: nil) { status, _, image, _, _ in
            decoded.status = status; decoded.image = image
        }
        guard decodeStatus == noErr else { throw Failure(operation: "解码输入", status: decodeStatus) }
        guard decoded.status == noErr else { throw Failure(operation: "解码输出", status: decoded.status) }
        guard let image = decoded.image else { return nil }
        needsInputKeyframe = false
        return CIImage(cvPixelBuffer: image)
    }

    func reset() {
        if let decoder { VTDecompressionSessionInvalidate(decoder) }
        decoder = nil
        inputFormat = nil
        needsInputKeyframe = true
    }
}
