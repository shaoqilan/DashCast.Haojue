import Foundation
import AVFoundation
import VideoToolbox
import CoreImage
import CoreGraphics

/// 在发送队列串行调用：解码原始 H.264，等比缩放并重新编码为仪表专用 Baseline 码流。
final class InstrumentVideoTranscoder {
    private final class DecodedFrame {
        var status: OSStatus = noErr
        var image: CVPixelBuffer?
    }
    private final class EncodedFrame {
        let signal = DispatchSemaphore(value: 0)
        var status: OSStatus = noErr
        var sample: CMSampleBuffer?
    }
    private var decoder: VTDecompressionSession?
    private var encoder: VTCompressionSession?
    private var inputFormat: CMFormatDescription?
    private var epoch: CMTime?
    private var lastOutputTime: CMTime?
    private var rgbBuffer: CVPixelBuffer?
    private var checkedColorOutput = false
    private(set) var experiment = InstrumentVideoExperiment.defaults
    private(set) var outputSize: InstrumentVideoProfile.Size = .haojueInstrument
    private var forceIDR = true
    private(set) var needsInputKeyframe = true
    // 仪表转码在锁屏和后台仍会调用，不能让 Core Image 默认向 GPU 提交工作。
    // VideoToolbox 编解码维持原协议，只有缩放/合成固定使用 CPU。
    private lazy var context = CIContext(options: [.useSoftwareRenderer: true, .cacheIntermediates: false])

    enum Failure: Error, LocalizedError {
        case operation(String, OSStatus), unavailable(String)
        var errorDescription: String? {
            switch self {
            case .operation(let name, let status): return "仪表视频转码 \(name) 失败：\(status)"
            case .unavailable(let message): return "仪表视频转码：" + message
            }
        }
    }
    deinit { reset() }
    func reset() {
        if let decoder { VTDecompressionSessionInvalidate(decoder) }
        if let encoder { VTCompressionSessionInvalidate(encoder) }
        decoder = nil; encoder = nil; inputFormat = nil
        rgbBuffer = nil
        checkedColorOutput = false
        epoch = nil; lastOutputTime = nil; forceIDR = true; needsInputKeyframe = true
    }
    /// 在握手应答之前验证编码器能否使用仪表请求的尺寸。
    func configure(size: InstrumentVideoProfile.Size, experiment: InstrumentVideoExperiment = .defaults) throws {
        if size != outputSize || experiment != self.experiment { reset(); outputSize = size; self.experiment = experiment }
        if encoder == nil { try createEncoder() }
    }
    func requestKeyframe() { forceIDR = true }

    /// 始终先解码以保持参考帧链，仅在重新编码前按上限节流；不直接丢弃压缩 P 帧。
    func process(_ sample: CMSampleBuffer, keyframe: Bool, forceOutput: Bool = false) throws -> (sample: CMSampleBuffer, keyframe: Bool)? {
        guard let format = CMSampleBufferGetFormatDescription(sample) else { throw Failure.unavailable("输入缺少视频格式") }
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
            guard status == noErr else { throw Failure.operation("创建解码器", status) }
            inputFormat = format
        }
        guard let decoder else { throw Failure.unavailable("解码器不可用") }
        let decoded = DecodedFrame()
        // 不启用异步解码，回调在 DecodeFrame 返回前完成。
        let decodeStatus = VTDecompressionSessionDecodeFrame(decoder, sampleBuffer: sample, flags: [], infoFlagsOut: nil) { status, _, image, _, _ in
            decoded.status = status; decoded.image = image
        }
        guard decodeStatus == noErr else { throw Failure.operation("解码输入", decodeStatus) }
        guard decoded.status == noErr else { throw Failure.operation("解码输出", decoded.status) }
        guard let image = decoded.image else { return nil }
        needsInputKeyframe = false
        let now = CMClockGetTime(CMClockGetHostTimeClock())
        if !forceOutput, let lastOutputTime,
           CMTimeGetSeconds(CMTimeSubtract(now, lastOutputTime)) < 1.0 / Double(InstrumentVideoProfile.maximumFPS) {
            return nil
        }
        if encoder == nil { try createEncoder() }
        guard let encoder, let pool = VTCompressionSessionGetPixelBufferPool(encoder) else { throw Failure.unavailable("编码缓冲池不可用") }
        var pixels: CVPixelBuffer?
        let allocation = CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &pixels)
        guard allocation == kCVReturnSuccess, let pixels else { throw Failure.operation("分配编码画面", allocation) }
        let width = outputSize.width, height = outputSize.height
        let bounds = CGRect(x: 0, y: 0, width: CGFloat(width), height: CGFloat(height))
        let source = CIImage(cvPixelBuffer: image)
        let scale = min(CGFloat(width) / source.extent.width, CGFloat(height) / source.extent.height)
        let resized = source.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let translated = resized.transformed(by: CGAffineTransform(translationX: (bounds.width - resized.extent.width) / 2 - resized.extent.minX,
            y: (bounds.height - resized.extent.height) / 2 - resized.extent.minY))
        let background = CIImage(color: CIColor(red: 0, green: 0, blue: 0, alpha: 1)).cropped(to: bounds)
        let target: CVPixelBuffer
        if experiment.explicitColor {
            if rgbBuffer == nil {
                let attributes: [CFString: Any] = [kCVPixelBufferIOSurfacePropertiesKey: [:]]
                let status = CVPixelBufferCreate(kCFAllocatorDefault, width, height, kCVPixelFormatType_32BGRA,
                    attributes as CFDictionary, &rgbBuffer)
                guard status == kCVReturnSuccess else { throw Failure.operation("分配色彩转换缓冲", status) }
            }
            guard let rgbBuffer else { throw Failure.unavailable("色彩转换缓冲不可用") }
            target = rgbBuffer
        } else { target = pixels }
        let colorSpace = experiment.explicitColor ? CGColorSpace(name: CGColorSpace.itur_709)! : CGColorSpaceCreateDeviceRGB()
        context.render(translated.composited(over: background), to: target, bounds: bounds, colorSpace: colorSpace)
        if experiment.dither { try applyDither(target) }
        if experiment.explicitColor { try convertColor(target, to: pixels) }
        let origin = epoch ?? now
        epoch = origin
        let presentation = CMTimeSubtract(now, origin)
        let duration = CMTime(value: 1, timescale: Int32(InstrumentVideoProfile.maximumFPS))
        let result = EncodedFrame()
        let properties = forceIDR ? [kVTEncodeFrameOptionKey_ForceKeyFrame: true] as CFDictionary : nil
        let status = VTCompressionSessionEncodeFrame(encoder, imageBuffer: pixels, presentationTimeStamp: presentation,
            duration: duration, frameProperties: properties, infoFlagsOut: nil) { status, _, sample in
                result.status = status; result.sample = sample; result.signal.signal()
            }
        guard status == noErr else { throw Failure.operation("提交编码", status) }
        let complete = VTCompressionSessionCompleteFrames(encoder, untilPresentationTimeStamp: presentation)
        guard complete == noErr else { throw Failure.operation("完成编码", complete) }
        guard result.signal.wait(timeout: .now() + 3) == .success else { throw Failure.unavailable("编码输出超时") }
        guard result.status == noErr else { throw Failure.operation("编码输出", result.status) }
        guard let output = result.sample else { return nil }
        if experiment.explicitColor && !checkedColorOutput {
            try validateOutputColor(output)
            checkedColorOutput = true
        }
        lastOutputTime = now; forceIDR = false
        let attachments = CMSampleBufferGetSampleAttachmentsArray(output, createIfNecessary: false) as? [[CFString: Any]]
        let sync = attachments?.first?[kCMSampleAttachmentKey_NotSync] as? Bool != true
        return (output, sync)
    }

    private func createEncoder() throws {
        let pixelFormat = experiment.explicitColor
            ? (experiment.fullRange ? kCVPixelFormatType_420YpCbCr8BiPlanarFullRange : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange)
            : kCVPixelFormatType_32BGRA
        let attributes: [CFString: Any] = [kCVPixelBufferPixelFormatTypeKey: pixelFormat,
            kCVPixelBufferWidthKey: outputSize.width, kCVPixelBufferHeightKey: outputSize.height,
            kCVPixelBufferIOSurfacePropertiesKey: [:], kCVPixelBufferMetalCompatibilityKey: true]
        let status = VTCompressionSessionCreate(allocator: kCFAllocatorDefault, width: Int32(outputSize.width),
            height: Int32(outputSize.height), codecType: kCMVideoCodecType_H264, encoderSpecification: nil,
            imageBufferAttributes: attributes as CFDictionary, compressedDataAllocator: nil, outputCallback: nil,
            refcon: nil, compressionSessionOut: &encoder)
        guard status == noErr, let encoder else { throw Failure.operation("创建编码器", status) }
        // 预留少量码率给 Annex B 参数集和帧边界；网络协议自身仍有额外开销。
        let byteLimit = max(1, experiment.bitrate.value * 99 / 100 / 8)
        let limits = [NSNumber(value: byteLimit), NSNumber(value: 1)] as CFArray
        // 800×384 保留已验证的 Level 3.0；更大尺寸让编码器选择合规等级。
        let macroblocks = ((outputSize.width + 15) / 16) * ((outputSize.height + 15) / 16)
        let profile = macroblocks <= 1620 && macroblocks * InstrumentVideoProfile.maximumFPS <= 40500
            ? kVTProfileLevel_H264_Baseline_3_0 : kVTProfileLevel_H264_Baseline_AutoLevel
        var properties: [(CFString, CFTypeRef)] = [
            (kVTCompressionPropertyKey_RealTime, kCFBooleanTrue),
            (kVTCompressionPropertyKey_AllowFrameReordering, kCFBooleanFalse),
            (kVTCompressionPropertyKey_ProfileLevel, profile),
            (kVTCompressionPropertyKey_ExpectedFrameRate, NSNumber(value: InstrumentVideoProfile.maximumFPS)),
            (kVTCompressionPropertyKey_MaxKeyFrameInterval, NSNumber(value: InstrumentVideoProfile.maximumFPS)),
            (kVTCompressionPropertyKey_AverageBitRate, NSNumber(value: experiment.bitrate.value)),
            (kVTCompressionPropertyKey_DataRateLimits, limits)]
        if experiment.explicitColor {
            properties += [(kVTCompressionPropertyKey_ColorPrimaries, kCVImageBufferColorPrimaries_ITU_R_709_2),
                (kVTCompressionPropertyKey_TransferFunction, kCVImageBufferTransferFunction_ITU_R_709_2),
                (kVTCompressionPropertyKey_YCbCrMatrix, colorMatrix)]
        }
        for (key, value) in properties {
            let result = VTSessionSetProperty(encoder, key: key, value: value)
            // 部分编码器固定色彩属性；只有读回值与要求一致时才接受只读结果。
            if result == kVTPropertyReadOnlyErr {
                var current: CFTypeRef?
                if VTSessionCopyProperty(encoder, key: key, allocator: kCFAllocatorDefault, valueOut: &current) == noErr,
                   let current, CFEqual(current, value) { continue }
            }
            guard result == noErr else { throw Failure.operation("设置编码属性 \(key)", result) }
        }
        let prepared = VTCompressionSessionPrepareToEncodeFrames(encoder)
        guard prepared == noErr else { throw Failure.operation("准备编码", prepared) }
    }

    private var colorMatrix: CFString {
        experiment.resolvedMatrix == .bt601 ? kCVImageBufferYCbCrMatrix_ITU_R_601_4 : kCVImageBufferYCbCrMatrix_ITU_R_709_2
    }

    /// 验证实际压缩格式中的色彩和范围，编码器未遵循实验配置时明确报错。
    private func validateOutputColor(_ sample: CMSampleBuffer) throws {
        guard let format = CMSampleBufferGetFormatDescription(sample) else { throw Failure.unavailable("输出缺少色彩格式") }
        let values: [(CFString, CFString)] = [
            (kCMFormatDescriptionExtension_ColorPrimaries, kCVImageBufferColorPrimaries_ITU_R_709_2),
            (kCMFormatDescriptionExtension_TransferFunction, kCVImageBufferTransferFunction_ITU_R_709_2),
            (kCMFormatDescriptionExtension_YCbCrMatrix, colorMatrix)]
        for (key, expected) in values {
            let actual = CMFormatDescriptionGetExtension(format, extensionKey: key) as? String
            guard actual == (expected as String) else { throw Failure.unavailable("编码器未采用所选色彩参数：\(key)") }
        }
        let full = CMFormatDescriptionGetExtension(format, extensionKey: kCMFormatDescriptionExtension_FullRangeVideo) as? Bool ?? false
        guard full == experiment.fullRange else { throw Failure.unavailable("编码器未采用所选亮度范围") }
    }

    /// 在 RGB 缓冲中加入不随时间闪烁的正负一码值抖动，保持透明度不变。
    private func applyDither(_ pixels: CVPixelBuffer) throws {
        let status = CVPixelBufferLockBaseAddress(pixels, [])
        guard status == kCVReturnSuccess else { throw Failure.operation("锁定抖动缓冲", status) }
        defer { CVPixelBufferUnlockBaseAddress(pixels, []) }
        guard let base = CVPixelBufferGetBaseAddress(pixels)?.assumingMemoryBound(to: UInt8.self) else { throw Failure.unavailable("抖动缓冲为空") }
        let stride = CVPixelBufferGetBytesPerRow(pixels)
        for y in 0..<outputSize.height {
            for x in 0..<outputSize.width {
                let delta = (x + y) % 2 == 0 ? -1 : 1
                let index = y * stride + x * 4
                for component in 0..<3 { base[index + component] = UInt8(clamping: Int(base[index + component]) + delta) }
            }
        }
    }

    /// 在 CPU 上执行与编码标记一致的 RGB 到 NV12 转换；先平均色度再量化。
    private func convertColor(_ rgb: CVPixelBuffer, to output: CVPixelBuffer) throws {
        let inputStatus = CVPixelBufferLockBaseAddress(rgb, .readOnly)
        guard inputStatus == kCVReturnSuccess else { throw Failure.operation("锁定 RGB 缓冲", inputStatus) }
        defer { CVPixelBufferUnlockBaseAddress(rgb, .readOnly) }
        let outputStatus = CVPixelBufferLockBaseAddress(output, [])
        guard outputStatus == kCVReturnSuccess else { throw Failure.operation("锁定 NV12 缓冲", outputStatus) }
        defer { CVPixelBufferUnlockBaseAddress(output, []) }
        guard CVPixelBufferGetPlaneCount(output) == 2,
              let source = CVPixelBufferGetBaseAddress(rgb)?.assumingMemoryBound(to: UInt8.self),
              let luma = CVPixelBufferGetBaseAddressOfPlane(output, 0)?.assumingMemoryBound(to: UInt8.self),
              let chroma = CVPixelBufferGetBaseAddressOfPlane(output, 1)?.assumingMemoryBound(to: UInt8.self) else {
            throw Failure.unavailable("NV12 色彩转换缓冲格式无效")
        }
        let sourceStride = CVPixelBufferGetBytesPerRow(rgb)
        let yStride = CVPixelBufferGetBytesPerRowOfPlane(output, 0), uvStride = CVPixelBufferGetBytesPerRowOfPlane(output, 1)
        let full = experiment.fullRange
        for y in stride(from: 0, to: outputSize.height, by: 2) {
            for x in stride(from: 0, to: outputSize.width, by: 2) {
                var cb = 0.0, cr = 0.0
                for dy in 0..<2 {
                    for dx in 0..<2 {
                        let index = (y + dy) * sourceStride + (x + dx) * 4
                        let value = experiment.components(red: Double(source[index + 2]), green: Double(source[index + 1]), blue: Double(source[index]))
                        luma[(y + dy) * yStride + x + dx] = UInt8(clamping: Int(value.y.rounded()))
                        cb += value.cb; cr += value.cr
                    }
                }
                let index = (y / 2) * uvStride + x
                chroma[index] = UInt8(max(full ? 1 : 16, min(full ? 255 : 240, Int((cb / 4).rounded()))))
                chroma[index + 1] = UInt8(max(full ? 1 : 16, min(full ? 255 : 240, Int((cr / 4).rounded()))))
            }
        }
        CVBufferSetAttachment(output, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2, .shouldPropagate)
        CVBufferSetAttachment(output, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_709_2, .shouldPropagate)
        CVBufferSetAttachment(output, kCVImageBufferYCbCrMatrixKey, colorMatrix, .shouldPropagate)
    }
}
