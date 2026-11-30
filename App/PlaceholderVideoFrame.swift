import Foundation
import AVFoundation
import VideoToolbox
import CoreGraphics

/// 将一张占位图编码为独立 H.264 关键帧，再由仪表发送链路按协商尺寸转码。
enum PlaceholderVideoFrame {
    private final class ResultBox {
        let signal = DispatchSemaphore(value: 0)
        var sample: CMSampleBuffer?
        var status: OSStatus = noErr
    }
    enum Failure: Error, LocalizedError {
        case encode(OSStatus), unavailable, timeout
        var errorDescription: String? {
            switch self {
            case .encode(let status): return "占位画面编码失败（系统状态 \(status)）"
            case .unavailable: return "无法创建占位画面缓冲区或尺寸不受支持"
            case .timeout: return "等待占位画面关键帧超时"
            }
        }
    }

    /// 在工作队列调用，输出包含 SPS/PPS 所需格式信息的同步样本。
    static func encode(_ image: CGImage) throws -> CMSampleBuffer {
        let width = image.width, height = image.height
        guard (16...2048).contains(width), (16...2048).contains(height) else { throw Failure.unavailable }
        var buffer: CVPixelBuffer?
        let pixelStatus = CVPixelBufferCreate(kCFAllocatorDefault, width, height, kCVPixelFormatType_32BGRA,
            [kCVPixelBufferCGImageCompatibilityKey: true, kCVPixelBufferCGBitmapContextCompatibilityKey: true] as CFDictionary, &buffer)
        guard pixelStatus == kCVReturnSuccess, let buffer else { throw Failure.encode(pixelStatus) }
        let lockStatus = CVPixelBufferLockBaseAddress(buffer, [])
        guard lockStatus == kCVReturnSuccess else { throw Failure.encode(lockStatus) }
        do {
            defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
            guard let context = CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: width, height: height,
                bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue) else { throw Failure.unavailable }
            context.draw(image, in: CGRect(x: 0, y: 0, width: CGFloat(width), height: CGFloat(height)))
        }
        let result = ResultBox()
        var session: VTCompressionSession?
        let createStatus = VTCompressionSessionCreate(allocator: kCFAllocatorDefault, width: Int32(width), height: Int32(height),
            codecType: kCMVideoCodecType_H264, encoderSpecification: nil, imageBufferAttributes: nil, compressedDataAllocator: nil,
            outputCallback: { ref, _, status, _, sample in
                guard let ref else { return }
                let result = Unmanaged<ResultBox>.fromOpaque(ref).takeUnretainedValue()
                result.status = status; result.sample = sample; result.signal.signal()
            }, refcon: Unmanaged.passUnretained(result).toOpaque(), compressionSessionOut: &session)
        guard createStatus == noErr, let session else { throw Failure.encode(createStatus) }
        defer { VTCompressionSessionInvalidate(session) }
        let properties: [(CFString, CFTypeRef)] = [
            (kVTCompressionPropertyKey_RealTime, kCFBooleanTrue),
            (kVTCompressionPropertyKey_AllowFrameReordering, kCFBooleanFalse),
            (kVTCompressionPropertyKey_ProfileLevel, kVTProfileLevel_H264_Baseline_AutoLevel)]
        for (key, value) in properties {
            let status = VTSessionSetProperty(session, key: key, value: value)
            guard status == noErr else { throw Failure.encode(status) }
        }
        let prepareStatus = VTCompressionSessionPrepareToEncodeFrames(session)
        guard prepareStatus == noErr else { throw Failure.encode(prepareStatus) }
        let encodeStatus = VTCompressionSessionEncodeFrame(session, imageBuffer: buffer, presentationTimeStamp: .zero,
            duration: CMTime(value: 1, timescale: 30), frameProperties: [kVTEncodeFrameOptionKey_ForceKeyFrame: true] as CFDictionary,
            sourceFrameRefcon: nil, infoFlagsOut: nil)
        guard encodeStatus == noErr else { throw Failure.encode(encodeStatus) }
        let completeStatus = VTCompressionSessionCompleteFrames(session, untilPresentationTimeStamp: .invalid)
        guard completeStatus == noErr else { throw Failure.encode(completeStatus) }
        guard result.signal.wait(timeout: .now() + 5) == .success else { throw Failure.timeout }
        guard result.status == noErr, let sample = result.sample, CMSampleBufferDataIsReady(sample) else { throw Failure.encode(result.status) }
        return sample
    }
}
