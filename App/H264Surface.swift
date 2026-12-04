import UIKit
import AVFoundation

/// Receives complete Annex-B access units; transport decryption/demux precedes this layer.
final class H264Surface: UIView {
    override class var layerClass: AnyClass { AVSampleBufferDisplayLayer.self }
    private var display: AVSampleBufferDisplayLayer { layer as! AVSampleBufferDisplayLayer }
    var sampleBufferLayer: AVSampleBufferDisplayLayer { display }
    private var format: CMVideoFormatDescription?
    /// 当前压缩码流的真实画面尺寸，不以视图宽高推断。
    var videoSize: InstrumentVideoProfile.Size? {
        guard let format else { return nil }
        let dimensions = CMVideoFormatDescriptionGetDimensions(format)
        return InstrumentVideoProfile.Size(width: Int(dimensions.width), height: Int(dimensions.height))
    }
    private var sps: Data?
    private var pps: Data?
    private var pending: [(CMSampleBuffer, Int)] = []
    private var pendingBytes = 0
    private var requesting = false
    private var awaitingKeyframe = false
    // 自动化可在没有前台场景时冷启动；显示层必须显式获准后才能提交画面。
    private var renderingEnabled = false
    // 保留完整且有界的当前 GOP，显示层重建后不必无限等待下一个 IDR。
    private var recoverySamples: [(CMSampleBuffer, Int)] = []
    private var recoveryBytes = 0
    var onLog: ((String) -> Void)?
    var onTouch: ((CGPoint, Bool) -> Void)?
    var onSampleBuffer: ((CMSampleBuffer, Bool) -> Void)?
    var onVideoFormatChanged: (() -> Void)?
    var onNeedsKeyframe: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame); backgroundColor = .black; display.videoGravity = .resizeAspect
        var timebase: CMTimebase?
        if CMTimebaseCreateWithSourceClock(allocator: kCFAllocatorDefault,
            sourceClock: CMClockGetHostTimeClock(), timebaseOut: &timebase) == noErr, let timebase {
            CMTimebaseSetTime(timebase, time: CMClockGetTime(CMClockGetHostTimeClock()))
            CMTimebaseSetRate(timebase, rate: 1)
            display.controlTimebase = timebase
        }
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    func reset() {
        display.stopRequestingMediaData(); requesting = false
        pending.removeAll(); pendingBytes = 0; awaitingKeyframe = false
        recoverySamples.removeAll(); recoveryBytes = 0
        display.flushAndRemoveImage(); format = nil; sps = nil; pps = nil
    }
    /// 进入后台时停止本机显示层，亿连输出仍可独立取得压缩视频帧。
    func suspendRendering() {
        renderingEnabled = false
        display.stopRequestingMediaData(); requesting = false
        pending.removeAll(); pendingBytes = 0; awaitingKeyframe = true
        display.flush()
    }
    func resumeRendering() {
        guard !renderingEnabled || display.status == .failed || display.requiresFlushToResumeDecoding else { return }
        display.stopRequestingMediaData(); requesting = false
        pending.removeAll(); pendingBytes = 0
        renderingEnabled = true; display.flush(); awaitingKeyframe = true
        replayRecoverySamples()
        if awaitingKeyframe { onNeedsKeyframe?() }
    }
    private func replayRecoverySamples() {
        guard !recoverySamples.isEmpty else { return }
        pending = recoverySamples; pendingBytes = recoveryBytes
        awaitingKeyframe = false
        if !requesting {
            requesting = true
            display.requestMediaDataWhenReady(on: .main) { [weak self] in self?.drain() }
        }
        drain()
        onLog?("已从缓存关键帧恢复本机视频显示。")
    }
    func enqueue(accessUnit: Data) throws -> Bool {
        dispatchPrecondition(condition: .onQueue(.main))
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
            display.stopRequestingMediaData(); requesting = false
            pending.removeAll(); pendingBytes = 0
            recoverySamples.removeAll(); recoveryBytes = 0
            let previousFormat = format
            display.flush(); format = newFormat
            if previousFormat != nil { onVideoFormatChanged?() }
        }
        guard !picture.isEmpty else { return false }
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
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true) as? [NSMutableDictionary] {
            attachments.first?[kCMSampleAttachmentKey_DisplayImmediately] = true
        }
        onSampleBuffer?(sample, keyframe)
        if keyframe { recoverySamples.removeAll(); recoveryBytes = 0 }
        if keyframe || !recoverySamples.isEmpty {
            recoverySamples.append((sample, bytes.count)); recoveryBytes += bytes.count
            if recoverySamples.count > 240 || recoveryBytes > 8 * 1024 * 1024 {
                // 超限后丢弃整个 GOP，不能从依赖前帧的 P 帧开始恢复。
                recoverySamples.removeAll(); recoveryBytes = 0
            }
        }
        // 亿连输出分支不受本机显示层暂停、错误恢复或等待关键帧影响。
        guard renderingEnabled else { return false }
        if display.status == .failed || pending.count >= 300 || pendingBytes > 16 * 1024 * 1024 {
            display.stopRequestingMediaData(); requesting = false
            pending.removeAll(); pendingBytes = 0; display.flush(); awaitingKeyframe = true
            if !recoverySamples.isEmpty {
                replayRecoverySamples()
                return true
            }
            onLog?("本机视频显示层正在等待关键帧恢复，亿连输出视频仍独立处理。")
        }
        if awaitingKeyframe {
            guard keyframe else { return false }
            awaitingKeyframe = false
        }
        pending.append((sample, bytes.count)); pendingBytes += bytes.count
        // Retain dependent compressed frames until the decoder is ready. Dropping
        // an arbitrary P-frame corrupts every dependent frame up to the next IDR.
        if !requesting {
            requesting = true
            display.requestMediaDataWhenReady(on: .main) { [weak self] in self?.drain() }
        }
        return true
    }
    private func drain() {
        guard renderingEnabled else { return }
        while display.isReadyForMoreMediaData, !pending.isEmpty {
            let (sample, bytes) = pending.removeFirst(); pendingBytes -= bytes
            display.enqueue(sample)
        }
        if pending.isEmpty {
            display.stopRequestingMediaData(); requesting = false
        }
    }
    private func send(_ touches: Set<UITouch>, down: Bool) {
        guard let touch = touches.first, let format else { return }
        let dimensions = CMVideoFormatDescriptionGetDimensions(format)
        let size = CGSize(width: Int(dimensions.width), height: Int(dimensions.height))
        let rect = AVMakeRect(aspectRatio: size, insideRect: bounds)
        guard rect.width > 0, rect.height > 0 else { return }
        let point = touch.location(in: self)
        let x = min(max((point.x - rect.minX) / rect.width, 0), 1) * max(size.width - 1, 0)
        let y = min(max((point.y - rect.minY) / rect.height, 0), 1) * max(size.height - 1, 0)
        onTouch?(CGPoint(x: x, y: y), down)
    }
    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) { send(touches, down: true) }
    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) { send(touches, down: true) }
    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) { send(touches, down: false) }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) { send(touches, down: false) }
}
