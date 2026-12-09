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
    private var nextOutputTime: CMTime?
    private var pendingImage: CIImage?
    private var latestImage: CIImage?
    private var buttonFeedback: (button: CarPlayInputButton, expires: CMTime)?
    private var renderedButton: CarPlayInputButton?
    private static let buttonFeedbackDuration = CMTime(value: 700, timescale: 1000)
    private let clock: () -> CMTime
    private(set) var quality = InstrumentVideoProfile.Quality()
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
    init(clock: @escaping () -> CMTime = { CMClockGetTime(CMClockGetHostTimeClock()) }) {
        self.clock = clock
    }

    deinit { reset() }
    func reset(quality: InstrumentVideoProfile.Quality? = nil) {
        resetDecoder()
        if let encoder { VTCompressionSessionInvalidate(encoder) }
        encoder = nil
        epoch = nil; nextOutputTime = nil; pendingImage = nil
        latestImage = nil; buttonFeedback = nil; renderedButton = nil
        forceIDR = true
        if let quality { self.quality = quality }
    }
    /// 在握手应答之前验证编码器能否使用仪表请求的尺寸。
    func configure(size: InstrumentVideoProfile.Size) throws {
        if size != outputSize { reset(); outputSize = size }
        if encoder == nil { try createEncoder() }
    }
    func requestKeyframe() { forceIDR = true }

    /// 更新按键图标；传空值时让下一帧恢复为干净画面。
    func setButtonFeedback(_ button: CarPlayInputButton?) {
        guard let button else {
            buttonFeedback = nil
            return
        }
        guard latestImage != nil else { return }
        buttonFeedback = (button, CMTimeAdd(clock(), Self.buttonFeedbackDuration))
    }

    /// 始终先解码以保持参考帧链，仅在重新编码前按上限节流；不直接丢弃压缩 P 帧。
    func process(_ sample: CMSampleBuffer, keyframe: Bool, forceOutput: Bool = false) throws -> (sample: CMSampleBuffer, keyframe: Bool)? {
        guard let format = CMSampleBufferGetFormatDescription(sample) else { throw Failure.unavailable("输入缺少视频格式") }
        if let previous = inputFormat, !CMFormatDescriptionEqual(previous, otherFormatDescription: format) {
            reset()
        }
        guard let image = try decode(sample, format: format, keyframe: keyframe) else { return nil }
        return try processImage(image, forceOutput: forceOutput)
    }

    /// 解码主题使用的原始 CarPlay 帧，无需配置仪表编码器。
    func decode(_ sample: CMSampleBuffer, format: CMFormatDescription, keyframe: Bool) throws -> CIImage? {
        if let previous = inputFormat, !CMFormatDescriptionEqual(previous, otherFormatDescription: format) {
            resetDecoder()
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
        return CIImage(cvPixelBuffer: image)
    }

    private func resetDecoder() {
        if let decoder { VTDecompressionSessionInvalidate(decoder) }
        decoder = nil
        inputFormat = nil
        needsInputKeyframe = true
    }

    /// 接收已解码的画面，统一应用仪表尺寸、画质和输出节奏。
    func processImage(_ image: CIImage, forceOutput: Bool = false) throws -> (sample: CMSampleBuffer, keyframe: Bool)? {
        stageImage(image)
        return try encodePendingFrameIfReady(forceOutput: forceOutput)
    }

    /// 有新画面时替换待编码帧，仪表拉取时使用最新画面。
    func stageImage(_ image: CIImage) {
        if pendingImage != nil {
            VideoFrameDiagnostics.shared.record(\.frameRateSkipped)
        }
        pendingImage = image
        latestImage = image
    }

    /// 画面静止时也能用最近一帧重建输出关键帧。
    func repeatLatestFrame() {
        if pendingImage == nil { pendingImage = latestImage }
    }

    /// 静止时只在图标状态变化后使用最近一帧，正常输入继续沿用原有编码节奏。
    func encodePendingFrameIfReady(forceOutput: Bool = false) throws -> (sample: CMSampleBuffer, keyframe: Bool)? {
        guard pendingImage != nil || buttonFeedback != nil || renderedButton != nil else { return nil }
        let now = clock()
        if let feedback = buttonFeedback, CMTimeCompare(now, feedback.expires) >= 0 { buttonFeedback = nil }
        let button = buttonFeedback?.button
        guard let image = pendingImage ?? (button != renderedButton ? latestImage : nil) else { return nil }
        if !forceOutput, let nextOutputTime, CMTimeCompare(now, nextOutputTime) < 0 { return nil }
        pendingImage = nil
        if encoder == nil { try createEncoder() }
        guard let encoder, let pool = VTCompressionSessionGetPixelBufferPool(encoder) else { throw Failure.unavailable("编码缓冲池不可用") }
        var pixels: CVPixelBuffer?
        let allocation = CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &pixels)
        guard allocation == kCVReturnSuccess, let pixels else { throw Failure.operation("分配编码画面", allocation) }
        let width = outputSize.width, height = outputSize.height
        let bounds = CGRect(x: 0, y: 0, width: CGFloat(width), height: CGFloat(height))
        let source = image
        let scale = min(CGFloat(width) / source.extent.width, CGFloat(height) / source.extent.height)
        let resized = source.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let translated = resized.transformed(by: CGAffineTransform(translationX: (bounds.width - resized.extent.width) / 2 - resized.extent.minX,
            y: (bounds.height - resized.extent.height) / 2 - resized.extent.minY))
        let background = CIImage(color: CIColor(red: 0, green: 0, blue: 0, alpha: 1)).cropped(to: bounds)
        let video = translated.composited(over: background)
        let badge = button.flatMap { InstrumentButtonBadge.image(for: $0, in: translated.extent.intersection(bounds)) }
        context.render(badge?.composited(over: video) ?? video, to: pixels, bounds: bounds, colorSpace: CGColorSpaceCreateDeviceRGB())
        let origin = epoch ?? now
        epoch = origin
        let presentation = CMTimeSubtract(now, origin)
        let result = EncodedFrame()
        let properties = forceIDR ? [kVTEncodeFrameOptionKey_ForceKeyFrame: true] as CFDictionary : nil
        let frameDuration = CMTime(value: 1, timescale: Int32(quality.frameRate.rawValue))
        let status = VTCompressionSessionEncodeFrame(encoder, imageBuffer: pixels, presentationTimeStamp: presentation,
            duration: frameDuration, frameProperties: properties, infoFlagsOut: nil) { status, _, sample in
                result.status = status; result.sample = sample; result.signal.signal()
            }
        guard status == noErr else { throw Failure.operation("提交编码", status) }
        let complete = VTCompressionSessionCompleteFrames(encoder, untilPresentationTimeStamp: presentation)
        guard complete == noErr else { throw Failure.operation("完成编码", complete) }
        guard result.signal.wait(timeout: .now() + 3) == .success else { throw Failure.unavailable("编码输出超时") }
        guard result.status == noErr else { throw Failure.operation("编码输出", result.status) }
        guard let output = result.sample else { return nil }
        renderedButton = button
        if !forceOutput, let nextOutputTime {
            // 按原时间表推进，最多保留半帧的补偿，避免迟到累积或长时间静止后突发输出。
            let scheduled = CMTimeAdd(nextOutputTime, frameDuration)
            let earliest = CMTimeAdd(now, CMTimeMultiplyByRatio(frameDuration, multiplier: 1, divisor: 2))
            self.nextOutputTime = CMTimeCompare(scheduled, earliest) >= 0 ? scheduled : earliest
        } else {
            nextOutputTime = CMTimeAdd(now, frameDuration)
        }
        forceIDR = false
        let attachments = CMSampleBufferGetSampleAttachmentsArray(output, createIfNecessary: false) as? [[CFString: Any]]
        let sync = attachments?.first?[kCMSampleAttachmentKey_NotSync] as? Bool != true
        return (output, sync)
    }

    private func createEncoder() throws {
        let attributes: [CFString: Any] = [kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey: outputSize.width, kCVPixelBufferHeightKey: outputSize.height,
            kCVPixelBufferIOSurfacePropertiesKey: [:], kCVPixelBufferMetalCompatibilityKey: true]
        var session: VTCompressionSession?
        let status = VTCompressionSessionCreate(allocator: kCFAllocatorDefault, width: Int32(outputSize.width),
            height: Int32(outputSize.height), codecType: kCMVideoCodecType_H264, encoderSpecification: nil,
            imageBufferAttributes: attributes as CFDictionary, compressedDataAllocator: nil, outputCallback: nil,
            refcon: nil, compressionSessionOut: &session)
        guard status == noErr, let encoder = session else { throw Failure.operation("创建编码器", status) }
        defer {
            if self.encoder == nil { VTCompressionSessionInvalidate(encoder) }
        }
        let frameRate = quality.frameRate.rawValue
        let bitrate = quality.bitrate.bitsPerSecond
        // 预留少量码率给 Annex B 参数集和帧边界；网络协议自身仍有额外开销。
        let byteLimit = max(1, bitrate * 99 / 100 / 8)
        let limits = [NSNumber(value: byteLimit), NSNumber(value: 1)] as CFArray
        // 满足 Level 3.0 的画面大小和每秒宏块限制时沿用该等级，超出时由编码器选择。
        let macroblocks = ((outputSize.width + 15) / 16) * ((outputSize.height + 15) / 16)
        let profile = macroblocks <= 1620 && macroblocks * frameRate <= 40500
            ? kVTProfileLevel_H264_Baseline_3_0 : kVTProfileLevel_H264_Baseline_AutoLevel
        let properties: [(CFString, CFTypeRef)] = [
            (kVTCompressionPropertyKey_RealTime, kCFBooleanTrue),
            (kVTCompressionPropertyKey_AllowFrameReordering, kCFBooleanFalse),
            (kVTCompressionPropertyKey_ProfileLevel, profile),
            (kVTCompressionPropertyKey_ExpectedFrameRate, NSNumber(value: frameRate)),
            (kVTCompressionPropertyKey_MaxKeyFrameInterval, NSNumber(value: frameRate)),
            (kVTCompressionPropertyKey_AverageBitRate, NSNumber(value: bitrate)),
            (kVTCompressionPropertyKey_DataRateLimits, limits)]
        for (key, value) in properties {
            let result = VTSessionSetProperty(encoder, key: key, value: value)
            // 部分编码属性为只读；只有读回值与固定要求一致时才接受只读结果。
            if result == kVTPropertyReadOnlyErr {
                var current: CFTypeRef?
                if VTSessionCopyProperty(encoder, key: key, allocator: kCFAllocatorDefault, valueOut: &current) == noErr,
                   let current, CFEqual(current, value) { continue }
            }
            guard result == noErr else { throw Failure.operation("设置编码属性 \(key)", result) }
        }
        let prepared = VTCompressionSessionPrepareToEncodeFrames(encoder)
        guard prepared == noErr else { throw Failure.operation("准备编码", prepared) }
        self.encoder = encoder
    }
}
