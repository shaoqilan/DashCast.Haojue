import Foundation
import AVFoundation
import CoreImage
import VideoToolbox

private final class FrameResult {
    let signal = DispatchSemaphore(value: 0)
    var sample: CMSampleBuffer?
}
@main
enum EasyConnSmoke {
    static var timer: DispatchSourceTimer?
    static let sender = EasyConnSender()
    static func main() throws {
        if CommandLine.arguments.count >= 3, CommandLine.arguments[1] == "--decode" {
            let width = CommandLine.arguments.count >= 5 ? Int(CommandLine.arguments[3])! : InstrumentVideoProfile.width
            let height = CommandLine.arguments.count >= 5 ? Int(CommandLine.arguments[4])! : InstrumentVideoProfile.height
            try decodeTransportedFrame(Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[2])), expectedWidth: width, expectedHeight: height, checkCenter: true)
            return
        }
        try checkDiagnostics()
        // 协议测试需要检查落盘内容，显式开启，不依赖产品默认值。
        let previousLogging = DiagnosticFileLog.shared.isEnabled
        DiagnosticFileLog.shared.isEnabled = true
        defer { DiagnosticFileLog.shared.isEnabled = previousLogging }
        let business = EasyConnWire.business(0x70000010, Data("{\"phoneType\":\"iPhone\"}".utf8))
        var buffer = Data()
        for (index, byte) in business.enumerated() {
            buffer.append(byte)
            let packet = try EasyConnWire.next(&buffer, business: true)
            precondition((packet != nil) == (index == business.count - 1))
            if let packet { precondition(packet.command == 0x70000010) }
        }
        buffer = EasyConnWire.control(48) + EasyConnWire.control(112)
        let first = try EasyConnWire.next(&buffer, business: false), second = try EasyConnWire.next(&buffer, business: false)
        precondition(first?.command == 48 && second?.command == 112)
        func rejects(_ action: () throws -> Void) {
            do { try action(); fatalError("Invalid input accepted") } catch { }
        }
        var invalid = business; invalid[8] ^= 1
        rejects { _ = try EasyConnWire.next(&invalid, business: true) }
        var tooLarge = EasyConnWire.little(1) + EasyConnWire.little(UInt32.max) + EasyConnWire.little(UInt32.max ^ 1) + EasyConnWire.little(0)
        rejects { _ = try EasyConnWire.next(&tooLarge, business: true) }
        let qr = try EasyConnInvitation(payload: "http://192.168.137.1/connect?action=wifi&ssid=%E4%B8%AD%E6%96%87%20%2B%26&pwd=abc%2B%26%20%3D12&ip=192.168.137.1")
        precondition(qr.ssid == "中文 +&" && qr.password == "abc+& =12")
        let form = try EasyConnInvitation(payload: "http://192.168.137.1/connect?action=wifi&ssid=a+b&pwd=&ip=192.168.137.1")
        precondition(form.ssid == "a b" && form.password.isEmpty)
        for value in ["127.0.0.1", "0.0.0.0", "224.1.2.3", "1.2.3.999", "1.2.3"] { rejects { _ = try EasyConnInvitation.ipv4(value) } }
        rejects { _ = try EasyConnInvitation(payload: "http://192.168.137.1/connect?action=wifi&ssid=x&pwd=&ip=192.168.137.1&ip=192.168.137.2") }
        rejects { _ = try EasyConnInvitation(payload: "http://192.168.137.1/connect?action=wifi&ssid=%XX&pwd=&ip=192.168.137.1") }
        let jpeg = EasyConnWire.little(800, count: 2) + EasyConnWire.little(480, count: 2) + EasyConnWire.little(0) + EasyConnWire.little(1) + Data(count: 20)
        rejects { _ = try EasyConnWire.Capture(jpeg) }
        let config = EasyConnWire.little(800, count: 2) + EasyConnWire.little(480, count: 2) + EasyConnWire.little(0) + EasyConnWire.little(2) + Data(count: 20)
        let capture = try EasyConnWire.Capture(config)
        precondition(capture.encoder == 2 && capture.framesPerSecond == 0 && capture.bitrate == 0)
        var hd = EasyConnWire.little(1280, count: 2) + EasyConnWire.little(720, count: 2)
        hd.append(EasyConnWire.little(30) + EasyConnWire.little(2) + EasyConnWire.little(0))
        hd.append(EasyConnWire.little(40, count: 2) + EasyConnWire.little(60000, count: 2))
        hd.append(EasyConnWire.little(4_000_000) + Data(count: 8))
        let hdCapture = try EasyConnWire.Capture(hd)
        precondition(hdCapture.width == 1280 && hdCapture.height == 720 && hdCapture.framesPerSecond == 30 && hdCapture.bitrate == 4_000_000)
        var badFPS = hd; badFPS.replaceSubrange(4..<8, with: EasyConnWire.little(61))
        rejects { _ = try EasyConnWire.Capture(badFPS) }
        var advisoryBitrate = hd; advisoryBitrate.replaceSubrange(20..<24, with: EasyConnWire.little(UInt32.max))
        let advisoryCapture = try EasyConnWire.Capture(advisoryBitrate)
        precondition(advisoryCapture.bitrate == Int(UInt32.max))
        rejects { _ = try EasyConnWire.Capture(Data(config.prefix(31))) }
        print("PASS: fragmented/coalesced packets, malformed lengths, QR Unicode/special characters/duplicates and H264-only negotiation")
        print("PASS: legacy zero quality fields, nonzero FPS and advisory bitrate accepted; FPS above 60 rejected")

        var capabilities = config
        capabilities.replaceSubrange(12..<16, with: EasyConnWire.little(2))
        capabilities[24] = 9; capabilities[25] = 1; capabilities[26] = 1
        capabilities[29] = 1; capabilities[30] = 7
        let capable = try EasyConnWire.Capture(capabilities)
        precondition(capable.supportedCodecs == 2 && capable.captureMode == 9 && capable.touchMode == 1)
        precondition(capable.orientation == 1 && capable.displayID == 0 && capable.reserved == 7)
        precondition(capable.reply.count == 9 && capable.reply.last == 0, "must not advertise unsupported extended protocol")
        precondition(capture.reply.count == 8, "legacy response layout must remain eight bytes")
        let diagnostic = EasyConnWire.captureDiagnostic(capabilities)
        precondition(diagnostic.contains("supportCodec=2") && diagnostic.contains("touchMode=1"))
        precondition(diagnostic.contains("supportExtendProtocol=1") && diagnostic.contains("reserved=7"))
        var secondary = capabilities; secondary[27] = 1
        rejects { _ = try EasyConnWire.Capture(secondary) }
        var alternateVideo = capabilities; alternateVideo[28] = 1
        rejects { _ = try EasyConnWire.Capture(alternateVideo) }
        var unknownCaptureMode = capabilities; unknownCaptureMode[24] = 128
        rejects { _ = try EasyConnWire.Capture(unknownCaptureMode) }
        print("PASS: named capability/mode bytes, extension capability decline, legacy reply and unsupported display/video rejection")


        let frame = FrameResult(); var compression: VTCompressionSession?
        precondition(VTCompressionSessionCreate(allocator: kCFAllocatorDefault, width: 64, height: 64, codecType: kCMVideoCodecType_H264,
            encoderSpecification: nil, imageBufferAttributes: nil, compressedDataAllocator: nil, outputCallback: { ref, _, status, _, sample in
                let frame = Unmanaged<FrameResult>.fromOpaque(ref!).takeUnretainedValue()
                if status == noErr { frame.sample = sample }; frame.signal.signal()
            }, refcon: Unmanaged.passUnretained(frame).toOpaque(), compressionSessionOut: &compression) == noErr)
        let encoder = compression!
        VTSessionSetProperty(encoder, key: kVTCompressionPropertyKey_RealTime, value: kCFBooleanTrue)
        VTSessionSetProperty(encoder, key: kVTCompressionPropertyKey_AllowFrameReordering, value: kCFBooleanFalse)
        precondition(VTCompressionSessionPrepareToEncodeFrames(encoder) == noErr)
        var pixels: CVPixelBuffer?
        precondition(CVPixelBufferCreate(kCFAllocatorDefault, 64, 64, kCVPixelFormatType_32BGRA, nil, &pixels) == kCVReturnSuccess)
        CVPixelBufferLockBaseAddress(pixels!, []); memset(CVPixelBufferGetBaseAddress(pixels!), 128, CVPixelBufferGetBytesPerRow(pixels!) * 64); CVPixelBufferUnlockBaseAddress(pixels!, [])
        precondition(VTCompressionSessionEncodeFrame(encoder, imageBuffer: pixels!, presentationTimeStamp: .zero, duration: CMTime(value: 1, timescale: 30), frameProperties: nil, sourceFrameRefcon: nil, infoFlagsOut: nil) == noErr)
        VTCompressionSessionCompleteFrames(encoder, untilPresentationTimeStamp: .invalid)
        precondition(frame.signal.wait(timeout: .now() + 10) == .success)
        let sample = frame.sample!
        let annex = try EasyConnSender.annexB(sample, keyframe: true)
        checkDirectCarPlayInput(annex)
        precondition(annex.starts(with: [0,0,0,1]))
        precondition(annex[4] & 31 == 7)
        precondition(annex.suffix(6) == Data([0, 0, 0, 1, 0x09, 0xf0]), "streaming decoder must see an AU boundary before another picture arrives")
        precondition(annex.count > CMBlockBufferGetDataLength(CMSampleBufferGetDataBuffer(sample)!))
        VTCompressionSessionInvalidate(encoder)
        let transcode = InstrumentVideoTranscoder()
        var outputs = Data(); var outputCount = 0
        let encodingStart = ProcessInfo.processInfo.systemUptime
        for _ in 0..<20 {
            if let output = try transcode.process(sample, keyframe: true) {
                outputs.append(try EasyConnSender.annexB(output.sample, keyframe: output.keyframe))
                outputCount += 1
            }
        }
        let elapsed = ProcessInfo.processInfo.systemUptime - encodingStart
        precondition(outputCount > 0 && outputCount <= Int(ceil(elapsed * Double(InstrumentVideoProfile.maximumFPS))) + 1)
        precondition(outputs.count * 8 <= Int(Double(InstrumentVideoProfile.bitrate) * (elapsed + 1)))
        precondition(outputs.count > 5 && outputs[4] & 31 == 7 && outputs[5] == 66, "Output must be H264 Baseline")
        try decodeTransportedFrame(outputs, expectedWidth: 800, expectedHeight: 384, checkCenter: true)

        var clock = CMTime.zero
        let paced = InstrumentVideoTranscoder(clock: { clock })
        var outputTimes: [Int64] = []
        let inputTimes: [Int64] = [0, 32, 67, 99, 134, 140]
        for milliseconds in inputTimes {
            clock = CMTime(value: milliseconds, timescale: 1_000)
            if try paced.process(sample, keyframe: true) != nil {
                outputTimes.append(milliseconds)
            }
        }
        precondition(outputTimes == [0, 67, 99, 134], "Small timing variations must not repeatedly halve the output rate")
        let earlyPull = try paced.encodePendingFrameIfReady()
        precondition(earlyPull == nil, "Pulling before the next output slot must preserve the frame limit")
        clock = CMTime(value: 170, timescale: 1_000)
        let trailingFrame = try paced.encodePendingFrameIfReady()
        precondition(trailingFrame != nil, "The last decoded frame must be available after input stops")
        clock = CMTime(value: 300, timescale: 1_000)
        let laterPull = try paced.encodePendingFrameIfReady()
        precondition(laterPull == nil, "A held frame must be encoded only once")
        clock = CMTime(value: 301, timescale: 1_000)
        _ = try paced.process(sample, keyframe: true, forceOutput: true)
        clock = CMTime(value: 310, timescale: 1_000)
        _ = try paced.process(sample, keyframe: true)
        paced.reset()
        clock = CMTime(value: 350, timescale: 1_000)
        let resetPull = try paced.encodePendingFrameIfReady()
        precondition(resetPull == nil, "A reset must discard the held frame")
        paced.reset(quality: .init(frameRate: .fps60, bitrate: .mbps8))
        clock = .zero
        let firstFastFrame = try paced.process(sample, keyframe: true)
        clock = CMTime(value: 17, timescale: 1_000)
        let secondFastFrame = try paced.process(sample, keyframe: true)
        precondition(firstFastFrame != nil && secondFastFrame != nil, "60 fps must allow output at the 17 ms slot")
        precondition(paced.outputSize == .haojueInstrument && paced.quality.bitrate.bitsPerSecond == 8_000_000)
        print("PASS: jitter-tolerant instrument frame pacing, trailing frame and reset")

        var feedbackClock = CMTime.zero
        let feedback = InstrumentVideoTranscoder(clock: { feedbackClock })
        feedback.setButtonFeedback(.volumeUp)
        let beforeFirstFrame = try feedback.encodePendingFrameIfReady()
        precondition(beforeFirstFrame == nil, "Button feedback must not create a frame before live video")
        let firstCleanFrame = try feedback.process(sample, keyframe: true)
        precondition(firstCleanFrame != nil)
        feedbackClock = CMTime(value: 40, timescale: 1_000)
        feedback.setButtonFeedback(.volumeUp)
        let shown = try feedback.encodePendingFrameIfReady()
        precondition(shown != nil, "A static picture must get one frame with the badge")
        feedbackClock = CMTime(value: 100, timescale: 1_000)
        feedback.setButtonFeedback(.volumeUp)
        let repeated = try feedback.encodePendingFrameIfReady()
        precondition(repeated == nil, "Repeating a visible badge must only extend its duration")
        feedbackClock = CMTime(value: 799, timescale: 1_000)
        let beforeExpiry = try feedback.encodePendingFrameIfReady()
        precondition(beforeExpiry == nil)
        feedbackClock = CMTime(value: 800, timescale: 1_000)
        let cleared = try feedback.encodePendingFrameIfReady()
        precondition(cleared != nil, "Expiry must send one clean frame even without new input")
        feedbackClock = CMTime(value: 900, timescale: 1_000)
        let afterClear = try feedback.encodePendingFrameIfReady()
        precondition(afterClear == nil, "An unchanged static picture must not be encoded again")
        feedback.setButtonFeedback(.nextTrack)
        let nextBadge = try feedback.encodePendingFrameIfReady()
        precondition(nextBadge != nil)
        feedbackClock = CMTime(value: 950, timescale: 1_000)
        feedback.setButtonFeedback(nil)
        let dismissed = try feedback.encodePendingFrameIfReady()
        precondition(dismissed != nil, "Turning feedback off must clear the displayed badge before its normal expiry")
        feedbackClock = CMTime(value: 1_000, timescale: 1_000)
        let afterDismissal = try feedback.encodePendingFrameIfReady()
        precondition(afterDismissal == nil)
        for button in CarPlayInputButton.allCases {
            let badge = InstrumentButtonBadge.image(for: button, in: CGRect(x: 0, y: 0, width: 800, height: 400))
            precondition(badge?.extent == CGRect(x: 752, y: 352, width: 32, height: 32))
        }
        print("PASS: instrument button badge placement and static frame refresh")

        for (width, height) in [(1024, 600), (1280, 720), (800, 384)] {
            try transcode.configure(size: InstrumentVideoProfile.Size(width: width, height: height)!)
            let result = try transcode.process(sample, keyframe: true, forceOutput: true)!
            precondition(result.keyframe, "Changing output size must emit an IDR")
            try decodeTransportedFrame(EasyConnSender.annexB(result.sample, keyframe: true), expectedWidth: width, expectedHeight: height, checkCenter: true)
        }
        print("PASS: dynamic 1024x600 -> 1280x720 -> 800x384 Baseline output recreates encoder and decodes")
        print("PASS: real decode/resize/Baseline encode to 800x384, output frame limit and encoded rate budget")
        print("PASS: VideoToolbox compressed H264 sample converted to Annex B with SPS/PPS")
        let context = CGContext(data: nil, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 64 * 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(red: 0.2, green: 0.7, blue: 0.9, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
        let placeholder = try PlaceholderVideoFrame.encode(context.makeImage()!)
        let placeholderBytes = try EasyConnSender.annexB(placeholder, keyframe: true)
        precondition(placeholderBytes != annex)
        try decodeTransportedFrame(placeholderBytes)
        for (width, height) in [(800,384), (1024,600), (1280,720)] {
            let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            context.setFillColor(CGColor(gray: 0.9, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: CGFloat(width), height: CGFloat(height)))
            let idle = try PlaceholderVideoFrame.encode(context.makeImage()!)
            let dimensions = CMVideoFormatDescriptionGetDimensions(CMSampleBufferGetFormatDescription(idle)!)
            precondition(dimensions.width == Int32(width) && dimensions.height == Int32(height))
            let payload = try EasyConnSender.annexB(idle, keyframe: true)
            try decodeTransportedFrame(payload, expectedWidth: width, expectedHeight: height)
        }
        print("PASS: single placeholder H264 keyframe decodes; all configured video sizes preserve their dimensions")
        if CommandLine.arguments.count < 3 { return }
        let commandPath = CommandLine.arguments[2]
        try DiagnosticFileLog.shared.fileURL.path.write(toFile: commandPath + ".logpath", atomically: true, encoding: .utf8)
        sender.onLog = { print($0) }
        sender.onOutputPreview = { preview in
            dispatchPrecondition(condition: .onQueue(.main))
            if let bytes = preview?.frames.last {
                try? bytes.write(to: URL(fileURLWithPath: commandPath + ".preview"), options: .atomic)
            } else {
                try? FileManager.default.removeItem(atPath: commandPath + ".preview")
            }
        }
        sender.onConnectedResolution = { size in
            try? size.rawValue.write(toFile: commandPath + ".size", atomically: true, encoding: .utf8)
        }
        var produceFrames = false
        let sourceRun = UUID()
        let sourceStream = UUID()
        let secondaryScreenID = UUID()
        let quality = InstrumentVideoProfile.Quality()
        sender.setCarPlayInputRun(sourceRun, quality: quality)
        func submitFrame() {
            _ = sender.enqueueCarPlay(annex, resumesAfterLoss: false, run: sourceRun, stream: sourceStream)
        }
        // 先产生一张真实压缩帧，再保持静止；协商请求本身不产生新帧。
        sender.onNeedsKeyframe = { if produceFrames { submitFrame() } }
        sender.setOutputPreviewEnabled(true)
        sender.start(host: CommandLine.arguments[1], invitationPort: 10930, sourceSize: .haojueInstrument,
                     quality: quality, placeholder: placeholder)
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + 0.1, repeating: .milliseconds(100))
        timer.setEventHandler {
            if let command = try? String(contentsOfFile: commandPath, encoding: .utf8) {
                // 等待 10920 的异步 accept 完成，避免把连接建立竞态误判为音乐测试失败。
                if command.hasPrefix("music") || command == "media" {
                    guard sender.connectionSnapshot() == .connected else { return }
                }
                try? FileManager.default.removeItem(atPath: commandPath)
                if command == "restart" {
                    produceFrames = false
                    sender.start(host: CommandLine.arguments[1], invitationPort: 10930, sourceSize: .haojueInstrument, quality: quality)
                }
                if command == "stop" { sender.stop() }
                if command == "idle" {
                    produceFrames = false; sender.enqueuePlaceholder(placeholder)
                    // snapshot 在发送队列同步取值，确保前序视频与占位编码完成后才确认切换。
                    _ = sender.snapshot()
                    try? "ready".write(toFile: commandPath + ".idle-ready", atomically: true, encoding: .utf8)
                }
                if command == "animate" { produceFrames = true }
                if command == "preview-off" { sender.setOutputPreviewEnabled(false) }
                if command == "preview-on" { sender.setOutputPreviewEnabled(true) }
                if command == "media" {
                    sender.setCarPlayInputRun(nil, quality: quality)
                    let image = CIImage(color: CIColor(red: 0.9, green: 0.1, blue: 0.2, alpha: 1))
                        .cropped(to: CGRect(x: 0, y: 0, width: 96, height: 64))
                    sender.beginSecondaryScreen(id: secondaryScreenID, frame: image, quality: .init()) { result in
                        if case .failure(let error) = result { fatalError(error.localizedDescription) }
                        sender.setCarPlayInputRun(sourceRun, quality: quality)
                        submitFrame()
                        _ = sender.snapshot()
                        try? "ready".write(toFile: commandPath + ".media-ready", atomically: true, encoding: .utf8)
                    }
                }
                if command == "media-next" {
                    let image = CIImage(color: CIColor(red: 0.1, green: 0.9, blue: 0.2, alpha: 1))
                        .cropped(to: CGRect(x: 0, y: 0, width: 96, height: 64))
                    precondition(sender.offerSecondaryScreenFrame(id: secondaryScreenID, frame: image))
                }
                if command == "media-stop" {
                    submitFrame()
                    produceFrames = true
                    sender.endSecondaryScreen(ids: [secondaryScreenID], placeholder: placeholder)
                }
                if command.hasPrefix("music"), let status = Int(command.dropFirst(5)) {
                    sender.sendMusicTest(status: status) { result in print("Music test write: \(result)") }
                }
            }
            if produceFrames { submitFrame() }
        }
        self.timer = timer; timer.resume(); dispatchMain()
    }
    private static func checkDirectCarPlayInput(_ annex: Data) {
        let probe = EasyConnSender()
        let run = UUID()
        let stream = UUID()
        let finished = DispatchSemaphore(value: 0)
        let quality = InstrumentVideoProfile.Quality(frameRate: .fps60)
        probe.setCarPlayInputRun(run, quality: quality)
        DispatchQueue.global().async {
            precondition(probe.enqueueCarPlay(annex, resumesAfterLoss: false, run: run, stream: stream))
            precondition(probe.healthSummary().contains("编码输出=1帧"))
            probe.setCarPlayInputRun(nil, quality: quality)
            precondition(probe.enqueueCarPlay(annex, resumesAfterLoss: false, run: run, stream: stream))
            let summary = probe.healthSummary()
            precondition(summary.contains("编码输出=1帧"), "Stopped CarPlay input must ignore queued frames")
            precondition(summary.contains("编码上限=60 fps"), "Stopped CarPlay must retain the configured frame rate")
            finished.signal()
        }
        // 主线程不处理任何回调，后台仍应能完成样本构造和编码。
        precondition(finished.wait(timeout: .now() + 10) == .success)
        print("PASS: instrument transcodes CarPlay input without main queue and ignores stopped input")
    }

    /// 验证按键采集边界及超过旧界面条数限制的并发文件写入。
    private static func checkDiagnostics() throws {
        for status in 1...3 {
            let body = try EasyConnWire.musicTestInformation(status: status)
            let json = try JSONSerialization.jsonObject(with: body) as! [String: Any]
            precondition(Set(json.keys) == Set(["title", "artist", "album", "albumArtist", "status", "page"]))
            precondition(json["title"] as? String == "DashCast 测试歌曲")
            precondition(json["status"] as? Int == status && json["page"] as? Int == 14)
            var wire = EasyConnWire.business(0x202B0, body)
            let parsed = try EasyConnWire.next(&wire, business: true)
            precondition(parsed?.command == 0x202B0 && parsed?.body == body && wire.isEmpty)
        }
        for invalid in [-1, 0, 4] { precondition((try? EasyConnWire.musicTestInformation(status: invalid)) == nil) }
        print("PASS: official music metadata JSON, page 14, play/pause/stop states and 0x202B0 framing without audio or key control")
        let body = Data(#"{"code":4359,"type":4,"extra":"do-not-log-this"}"#.utf8)
        let button = EasyConnWire.observeBusiness(.init(command: 0x10350, body: body))
        precondition(button.reply == 0x10351 && button.message.contains("4359") && button.message.contains("长按"))
        precondition(!button.message.contains("do-not-log-this"))
        for invalid in [#"{"code":true,"type":2}"#, #"{"code":1.5,"type":2}"#, #"{"code":2147483648,"type":2}"#, #"{"code":4359}"#, "not-json"] {
            precondition(EasyConnWire.observeBusiness(.init(command: 0x10350, body: Data(invalid.utf8))).reply == 0x80000020)
        }
        let capabilities = EasyConnWire.buttonCapabilityDiagnostic(Data(#"{"supportFunction":16384,"bluetoothPolicy":2,"supportHID":true,"supportDownloadScreenEvt":false,"token":"secret-token","btName":"secret-device","sn":"secret-sn"}"#.utf8))
        precondition(capabilities.contains("BLE_HID能力位=true") && capabilities.contains("supportHID=true"))
        precondition(capabilities.contains("supportDownloadScreenEvt=false") && capabilities.contains("transportType=未声明"))
        precondition(!capabilities.contains("secret"))
        precondition(EasyConnWire.buttonCapabilityDiagnostic(Data(#"{"supportHID":"secret","supportFunction":true}"#.utf8)).contains("BLE_HID能力位=未知"))
        precondition(EasyConnWire.buttonCapabilityDiagnostic(Data("[]".utf8)).contains("无法判断"))
        for status in 0...3 {
            let observation = EasyConnWire.observeBusiness(.init(command: 0x10760, body: Data("{\"status\":\(status),\"private\":\"secret\"}".utf8)))
            precondition(observation.reply == 0x10761 && observation.message.contains("status=\(status)"))
            precondition(!observation.message.contains("secret"))
        }
        for invalid in ["{}", #"{"status":true}"#, #"{"status":1.5}"#, #"{"status":4}"#] {
            precondition(EasyConnWire.observeBusiness(.init(command: 0x10760, body: Data(invalid.utf8))).reply == 0x80000020)
        }
        let envelope = EasyConnWire.little(0x10350) + EasyConnWire.little(0) + EasyConnWire.little(7) + EasyConnWire.little(0) + body
        let extended = EasyConnWire.observeBusiness(.init(command: 0x10600, body: envelope))
        precondition(extended.message.contains("4359") && extended.message.contains("request=7") && !extended.message.contains("do-not-log-this"))
        for length in 0..<16 {
            precondition(EasyConnWire.observeBusiness(.init(command: 0x10600, body: Data(count: length))).reply == 0x80000020)
        }
        let responseEnvelope = EasyConnWire.little(0x10350) + EasyConnWire.little(0) + EasyConnWire.little(7) + EasyConnWire.little(3) + body
        precondition(!EasyConnWire.observeBusiness(.init(command: 0x10600, body: responseEnvelope)).message.contains("code="))
        print("PASS: button capability privacy, BLE HID status validation and extended event boundary diagnostics")
        let event = EasyConnWire.observeBusiness(.init(command: 0x40010, body: Data(count: 10)))
        precondition(event.reply == nil && event.message.contains("keyCode=0"))
        for command: UInt32 in [0x10351, 0x80000010, 0x60000020] {
            precondition(EasyConnWire.observeBusiness(.init(command: command, body: Data())).reply == nil)
        }
        precondition(EasyConnWire.observeBusiness(.init(command: 0x105F0, body: Data())).reply == 0x80000010)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("tds-log-smoke-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let defaults = UserDefaults.standard
        let key = "diagnosticLoggingEnabled"
        let previous = defaults.object(forKey: key)
        defer {
            if let previous { defaults.set(previous, forKey: key) }
            else { defaults.removeObject(forKey: key) }
        }
        defaults.removeObject(forKey: key)
        let fileLog = DiagnosticFileLog(directory: folder)
        precondition(!fileLog.isEnabled)
        fileLog.append("默认关闭不写入")
        precondition(!FileManager.default.fileExists(atPath: folder.path))
        fileLog.isEnabled = true
        precondition(DiagnosticFileLog(directory: folder).isEnabled)
        for index in 0..<1000 { fileLog.append("中文按键记录-\(index)") }
        DispatchQueue.concurrentPerform(iterations: 100) { fileLog.append("并发记录-\($0)") }
        let text = try String(contentsOf: fileLog.fileURL, encoding: .utf8)
        precondition(text.contains("中文按键记录-0\n") && text.contains("中文按键记录-999\n"))
        precondition(text.split(separator: "\n").count == 1101)
        fileLog.isEnabled = false
        let before = try Data(contentsOf: fileLog.fileURL)
        DispatchQueue.concurrentPerform(iterations: 100) { fileLog.append("关闭后不追加-\($0)") }
        let after = try Data(contentsOf: fileLog.fileURL)
        precondition(after == before)
        fileLog.isEnabled = true
        fileLog.append("重新开启继续记录")
        let resumed = try String(contentsOf: fileLog.fileURL, encoding: .utf8)
        precondition(resumed.contains("重新开启继续记录") && !resumed.contains("关闭后不追加"))
        print("PASS: diagnostic logging defaults off without creating files, persists across instances, stops appending when disabled and resumes without deleting history")
        let another = DiagnosticFileLog(directory: folder); another.append("新会话")
        precondition(another.fileURL != fileLog.fileURL && FileManager.default.fileExists(atPath: fileLog.fileURL.path))
        print("PASS: button collection validation, private-field omission, one-way/reply suppression and UTF-8 file logs beyond UI limits with concurrent writes")
    }
    /// 独立解码 TCP 实际收回的 Annex B 帧，验证 SPS/PPS 与 AVCC 转换后的位流。
    static func decodeTransportedFrame(_ data: Data, expectedWidth: Int = 64, expectedHeight: Int = 64, checkCenter: Bool = false) throws {
        let marker = Data([0, 0, 0, 1])
        var units: [Data] = []; var offset = 0
        while offset < data.count {
            precondition(data.subdata(in: offset..<min(offset + 4, data.count)) == marker, "Missing Annex B marker")
            let begin = offset + 4
            let end = data.range(of: marker, in: begin..<data.count)?.lowerBound ?? data.count
            units.append(data.subdata(in: begin..<end)); offset = end
        }
        var sps: Data?, pps: Data?, decoder: VTDecompressionSession?, activeSPS: Data?, activePPS: Data?
        var picture: [Data] = []; var frames = 0, decoded = 0
        defer { if let decoder { VTDecompressionSessionInvalidate(decoder) } }
        func decodePicture() throws {
            guard !picture.isEmpty else { return }
            guard let sps, let pps else { fatalError("Missing SPS/PPS before picture") }
            var format: CMVideoFormatDescription?
            let status = sps.withUnsafeBytes { a in pps.withUnsafeBytes { b in
                CMVideoFormatDescriptionCreateFromH264ParameterSets(allocator: kCFAllocatorDefault, parameterSetCount: 2,
                    parameterSetPointers: [a.bindMemory(to: UInt8.self).baseAddress!, b.bindMemory(to: UInt8.self).baseAddress!],
                    parameterSetSizes: [sps.count, pps.count], nalUnitHeaderLength: 4, formatDescriptionOut: &format)
            } }
            precondition(status == noErr && format != nil)
            let changed = activeSPS != sps || activePPS != pps
            if changed {
                if let decoder { VTDecompressionSessionInvalidate(decoder) }
                let attributes = [kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA] as CFDictionary
                precondition(VTDecompressionSessionCreate(allocator: kCFAllocatorDefault, formatDescription: format!, decoderSpecification: nil,
                    imageBufferAttributes: attributes, outputCallback: nil, decompressionSessionOut: &decoder) == noErr)
                activeSPS = sps; activePPS = pps
            }
            var avcc = Data()
            for unit in picture {
                let n = UInt32(unit.count)
                avcc.append(Data([UInt8(truncatingIfNeeded: n >> 24), UInt8(truncatingIfNeeded: n >> 16), UInt8(truncatingIfNeeded: n >> 8), UInt8(truncatingIfNeeded: n)]))
                avcc.append(unit)
            }
            var block: CMBlockBuffer?
            precondition(CMBlockBufferCreateWithMemoryBlock(allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: avcc.count,
                blockAllocator: kCFAllocatorDefault, customBlockSource: nil, offsetToData: 0, dataLength: avcc.count, flags: 0, blockBufferOut: &block) == noErr)
            precondition(avcc.withUnsafeBytes { CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block!, offsetIntoDestination: 0, dataLength: avcc.count) } == noErr)
            var sample: CMSampleBuffer?; var size = avcc.count
            var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 30), presentationTimeStamp: CMTime(value: Int64(frames), timescale: 30), decodeTimeStamp: .invalid)
            precondition(CMSampleBufferCreateReady(allocator: kCFAllocatorDefault, dataBuffer: block, formatDescription: format,
                sampleCount: 1, sampleTimingEntryCount: 1, sampleTimingArray: &timing, sampleSizeEntryCount: 1, sampleSizeArray: &size, sampleBufferOut: &sample) == noErr)
            frames += 1
            let result = VTDecompressionSessionDecodeFrame(decoder!, sampleBuffer: sample!, flags: [], infoFlagsOut: nil) { status, _, pixels, _, _ in
                precondition(status == noErr)
                guard let pixels else { fatalError("Missing decoded frame") }
                precondition(CVPixelBufferGetWidth(pixels) == expectedWidth && CVPixelBufferGetHeight(pixels) == expectedHeight)
                if checkCenter {
                    CVPixelBufferLockBaseAddress(pixels, .readOnly)
                    let base = CVPixelBufferGetBaseAddress(pixels)!.assumingMemoryBound(to: UInt8.self)
                    let index = (expectedHeight / 2) * CVPixelBufferGetBytesPerRow(pixels) + (expectedWidth / 2) * 4
                    let brightness = Int(base[index]) + Int(base[index + 1]) + Int(base[index + 2])
                    CVPixelBufferUnlockBaseAddress(pixels, .readOnly)
                    precondition(brightness > 30 && brightness < 744, "Synthetic source was replaced by a black/white frame")
                }
                decoded += 1
            }
            precondition(result == noErr)
            picture = []
        }
        for unit in units {
            guard let first = unit.first else { continue }
            switch first & 31 {
            case 7: sps = unit
            case 8: pps = unit
            case 1, 5: picture.append(unit)
            case 9: try decodePicture()
            default: break
            }
        }
        try decodePicture()
        if let decoder {
            VTDecompressionSessionFinishDelayedFrames(decoder)
            VTDecompressionSessionWaitForAsynchronousFrames(decoder)
        }
        precondition(frames > 0 && decoded == frames, "Every transmitted picture must decode")
        print("PASS: VideoToolbox decoded \(decoded) transmitted frame(s) at \(expectedWidth)x\(expectedHeight)")
    }
}
