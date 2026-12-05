import AVFoundation
import CoreImage
import ImageIO

enum InstrumentMediaKind {
    case image
    case video
}

/// 保留选择器提供的文件副本，供图片读取和整个视频会话使用。
final class InstrumentMediaFile {
    let url: URL
    let name: String
    private let directory: URL

    init(copying source: URL, name: String? = nil) throws {
        let manager = FileManager.default
        let folder = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        directory = folder
        url = folder.appendingPathComponent(source.lastPathComponent)
        self.name = name ?? source.lastPathComponent
        try manager.createDirectory(at: directory, withIntermediateDirectories: false)
        do { try manager.copyItem(at: source, to: url) }
        catch {
            try? manager.removeItem(at: directory)
            throw error
        }
    }

    deinit { try? FileManager.default.removeItem(at: directory) }
}

struct InstrumentMediaContent {
    let name: String
    let firstFrame: CIImage
    let thumbnail: CGImage
    let video: InstrumentMediaPlayback?

    /// 由后台任务调用，校正图片方向，或准备已解码的首帧与视频播放对象。
    static func load(_ file: InstrumentMediaFile, kind: InstrumentMediaKind) async throws -> InstrumentMediaContent {
        try Task.checkCancellation()
        let firstFrame: CIImage
        let video: InstrumentMediaPlayback?
        switch kind {
        case .image:
            guard let source = CGImageSourceCreateWithURL(file.url as CFURL, nil),
                  let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: 2048
                  ] as CFDictionary) else {
                throw ConfigurationError("无法读取这张图片")
            }
            firstFrame = CIImage(cgImage: image)
            video = nil
        case .video:
            let playback = try await InstrumentMediaPlayback.open(file)
            firstFrame = playback.firstFrame
            video = playback
        }
        try Task.checkCancellation()
        let bounds = firstFrame.extent
        guard bounds.width.isFinite, bounds.height.isFinite, bounds.width > 0, bounds.height > 0 else {
            throw ConfigurationError("媒体画面尺寸无效")
        }
        let scale = min(1, 640 / max(bounds.width, bounds.height))
        let preview = firstFrame.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let context = CIContext(options: [.useSoftwareRenderer: true, .cacheIntermediates: false])
        guard let thumbnail = context.createCGImage(preview, from: preview.extent.integral) else {
            throw ConfigurationError("无法生成媒体预览")
        }
        return InstrumentMediaContent(name: file.name, firstFrame: firstFrame, thumbnail: thumbnail, video: video)
    }
}

/// 使用视频轨的时间戳投送画面，文件读取和解码在独立队列中进行。
final class InstrumentMediaPlayback {
    private struct Frame {
        let image: CIImage
        let time: TimeInterval
    }

    let firstFrame: CIImage
    let duration: TimeInterval
    private let file: InstrumentMediaFile
    private let reader: AVAssetReader
    private let output: AVAssetReaderTrackOutput
    private let transform: CGAffineTransform
    private let firstTime: CMTime
    private let queue = DispatchQueue(label: "TDSCarKit.mediaPlayback", qos: .userInitiated)
    private var timer: DispatchSourceTimer?
    private var nextFrame: Frame?
    private var dueFrame: Frame?
    private var endOfFile = false
    private var elapsed: TimeInterval = 0
    private var lastFrameTime: TimeInterval = 0
    private var lastProgress: TimeInterval = -.infinity
    private var playingSince: TimeInterval?
    private var stopped = false

    private init(file: InstrumentMediaFile, reader: AVAssetReader, output: AVAssetReaderTrackOutput,
                 transform: CGAffineTransform, duration: TimeInterval, firstTime: CMTime, firstFrame: CIImage) {
        self.file = file
        self.reader = reader
        self.output = output
        self.transform = transform
        self.duration = duration
        self.firstTime = firstTime
        self.firstFrame = firstFrame
    }

    static func open(_ file: InstrumentMediaFile) async throws -> InstrumentMediaPlayback {
        let asset = AVURLAsset(url: file.url)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else {
            throw ConfigurationError("文件没有可投送的视频画面")
        }
        let transform = try await track.load(.preferredTransform)
        let range = try await track.load(.timeRange)
        let duration = range.duration.seconds
        guard duration.isFinite, duration > 0 else { throw ConfigurationError("无法读取视频时长") }
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
        ])
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { throw ConfigurationError("无法读取视频轨道") }
        reader.add(output)
        guard reader.startReading(), let sample = output.copyNextSampleBuffer(),
              let pixels = CMSampleBufferGetImageBuffer(sample) else {
            throw reader.error ?? ConfigurationError("无法解码视频首帧")
        }
        let firstTime = CMSampleBufferGetPresentationTimeStamp(sample)
        guard firstTime.isNumeric else { throw ConfigurationError("视频首帧的时间戳无效") }
        return InstrumentMediaPlayback(file: file, reader: reader, output: output,
                                       transform: transform, duration: duration, firstTime: firstTime,
                                       firstFrame: CIImage(cvPixelBuffer: pixels).transformed(by: transform))
    }

    /// 只在播放器队列调用送帧闭包，进度和结束回调交给主队列。
    func setPlaying(_ playing: Bool, offer: @escaping (CIImage) -> Bool,
                    progress: @escaping (TimeInterval) -> Void, finished: @escaping (Error?) -> Void) {
        queue.async { [weak self] in
            guard let self, !self.stopped else { return }
            if !playing {
                if let since = self.playingSince { self.elapsed += ProcessInfo.processInfo.systemUptime - since }
                self.playingSince = nil
                self.timer?.cancel()
                self.timer = nil
                return
            }
            guard self.timer == nil else { return }
            self.playingSince = ProcessInfo.processInfo.systemUptime
            let timer = DispatchSource.makeTimerSource(queue: self.queue)
            timer.schedule(deadline: .now(), repeating: .milliseconds(16), leeway: .milliseconds(2))
            timer.setEventHandler { [weak self] in
                self?.tick(offer: offer, progress: progress, finished: finished)
            }
            self.timer = timer
            timer.resume()
        }
    }

    func stop() {
        queue.async { self.stopOnQueue() }
    }

    private func stopOnQueue() {
        stopped = true
        timer?.cancel()
        timer = nil
        reader.cancelReading()
        nextFrame = nil
        dueFrame = nil
    }

    private func tick(offer: (CIImage) -> Bool, progress: @escaping (TimeInterval) -> Void,
                      finished: @escaping (Error?) -> Void) {
        guard let since = playingSince else { return }
        let time = elapsed + ProcessInfo.processInfo.systemUptime - since
        do {
            // 限制单次解码量。仪表拉取慢时保留最新可显示画面，丢弃已过时的解码帧。
            for _ in 0..<4 {
                if nextFrame == nil, !endOfFile { nextFrame = try readFrame() }
                guard let nextFrame, nextFrame.time <= time else { break }
                dueFrame = nextFrame
                self.nextFrame = nil
            }
            if let dueFrame, offer(dueFrame.image) { self.dueFrame = nil }
            if time - lastProgress >= 0.2 {
                lastProgress = time
                let displayed = min(duration, time)
                DispatchQueue.main.async { progress(displayed) }
            }
            if endOfFile, dueFrame == nil, time >= max(duration, lastFrameTime) {
                stopOnQueue()
                DispatchQueue.main.async { finished(nil) }
            }
        } catch {
            stopOnQueue()
            DispatchQueue.main.async { finished(error) }
        }
    }

    private func readFrame() throws -> Frame? {
        guard let sample = output.copyNextSampleBuffer() else {
            if let error = reader.error { throw error }
            guard reader.status == .completed else { throw ConfigurationError("视频读取意外结束") }
            endOfFile = true
            return nil
        }
        let time = CMTimeSubtract(CMSampleBufferGetPresentationTimeStamp(sample), firstTime).seconds
        guard time.isFinite, let pixels = CMSampleBufferGetImageBuffer(sample) else {
            throw ConfigurationError("视频画面无法解码")
        }
        lastFrameTime = max(lastFrameTime, time)
        return Frame(image: CIImage(cvPixelBuffer: pixels).transformed(by: transform), time: max(0, time))
    }
}
