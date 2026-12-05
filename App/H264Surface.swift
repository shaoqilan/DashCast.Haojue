import UIKit
import AVFoundation

/// Receives complete Annex-B access units; transport decryption/demux precedes this layer.
final class H264Surface: UIView {
    override class var layerClass: AnyClass { AVSampleBufferDisplayLayer.self }
    private var display: AVSampleBufferDisplayLayer { layer as! AVSampleBufferDisplayLayer }
    var sampleBufferLayer: AVSampleBufferDisplayLayer { display }
    private var builder = H264SampleBufferBuilder()
    private var format: CMVideoFormatDescription? { builder.format }
    /// 当前压缩码流的真实画面尺寸，不以视图宽高推断。
    var videoSize: InstrumentVideoProfile.Size? {
        guard let format else { return nil }
        let dimensions = CMVideoFormatDescriptionGetDimensions(format)
        return InstrumentVideoProfile.Size(width: Int(dimensions.width), height: Int(dimensions.height))
    }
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
    var onSampleBuffer: (() -> Void)?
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
        display.flushAndRemoveImage(); builder = H264SampleBufferBuilder()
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
    func enqueue(accessUnit: Data, resumesAfterLoss: Bool = false, displayFrame: Bool = true) throws -> Bool {
        dispatchPrecondition(condition: .onQueue(.main))
        let oldFormat = builder.format
        let frame = try builder.makeSample(accessUnit: accessUnit)
        if let format = builder.format, oldFormat.map({ !CMFormatDescriptionEqual($0, otherFormatDescription: format) }) ?? true {
            display.stopRequestingMediaData(); requesting = false
            pending.removeAll(); pendingBytes = 0
            recoverySamples.removeAll(); recoveryBytes = 0
            display.flush()
        }
        guard let (sample, keyframe, byteCount) = frame else { return false }
        guard !resumesAfterLoss || keyframe else { throw ProtocolError.malformed("video recovery requires IDR") }
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true) as? [NSMutableDictionary] {
            let key = displayFrame ? kCMSampleAttachmentKey_DisplayImmediately : kCMSampleAttachmentKey_DoNotDisplay
            attachments.first?[key] = true
        }
        if resumesAfterLoss {
            display.stopRequestingMediaData(); requesting = false
            pending.removeAll(); pendingBytes = 0
            display.flush()
        }
        onSampleBuffer?()
        if keyframe { recoverySamples.removeAll(); recoveryBytes = 0 }
        if keyframe || !recoverySamples.isEmpty {
            recoverySamples.append((sample, byteCount)); recoveryBytes += byteCount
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
        pending.append((sample, byteCount)); pendingBytes += byteCount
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
