import CoreImage
import UIKit

/// 单次展示只有一条绘图队列，同时只处理一个请求。
final class InstrumentThemeRenderSession {
    struct Frame {
        let image: CGImage
        let startupAction: InstrumentThemeAction?
    }

    private let theme: InstrumentThemeStore.Theme
    private let queue = DispatchQueue(label: "DashCast.ThemeEngine.render", qos: .userInitiated)
    private let started = ProcessInfo.processInfo.systemUptime
    private var renderer: InstrumentThemeRenderer?
    private lazy var videoContext = CIContext(options: [.useSoftwareRenderer: true, .cacheIntermediates: false])
    private var videoRevision: UInt64?
    private var videoImage: UIImage?
    private var expandRevision: UInt64?
    private var expandImage: UIImage?
    private(set) var busy = false
    private var pendingActions = 0

    init(theme: InstrumentThemeStore.Theme) {
        self.theme = theme
    }

    func draw(data: InstrumentThemeData, size: InstrumentVideoProfile.Size,
              carPlayFrame: EasyConnSender.SecondaryScreenCarPlay.Frame? = nil,
              carPlayExpandFrame: CarPlayExpandFrames.Frame? = nil,
              completion: @escaping @MainActor (Result<Frame, Error>) -> Void) {
        guard !busy else { return }
        busy = true
        let now = ProcessInfo.processInfo.systemUptime
        let elapsed = now - started
        let timeSinceAction = data.event.timestamp.map { max(0, now - $0) } ?? 0
        queue.async {
            let result = Result {
                if self.renderer == nil { self.renderer = try self.theme.makeRenderer() }
                if self.videoRevision != carPlayFrame?.revision {
                    self.videoRevision = carPlayFrame?.revision
                    self.videoImage = carPlayFrame?.image.flatMap { frame in
                        self.videoContext.createCGImage(frame, from: frame.extent).map { UIImage(cgImage: $0) }
                    }
                }
                if self.expandRevision != carPlayExpandFrame?.revision {
                    self.expandRevision = carPlayExpandFrame?.revision
                    self.expandImage = carPlayExpandFrame.map(\.image).flatMap { frame in
                        self.videoContext.createCGImage(frame, from: frame.extent).map { UIImage(cgImage: $0) }
                    }
                }
                var renderData = data
                renderData.carPlay.expandVideoReady = self.expandImage != nil
                guard let pixels = self.renderer?.image(for: renderData, size: size, elapsed: elapsed, timeSinceAction: timeSinceAction,
                                                        carPlayImage: self.videoImage, carPlayExpandImage: self.expandImage)?.cgImage else {
                    throw InstrumentThemePackage.Failure.script
                }
                return Frame(image: pixels, startupAction: self.renderer?.startupAction)
            }
            DispatchQueue.main.async {
                self.busy = false
                completion(result)
            }
        }
    }

    func submitAction(capture: () -> InstrumentThemeData,
                      completion: @escaping @MainActor (Result<InstrumentThemeAction?, Error>) -> Void) -> Bool {
        guard pendingActions < 8 else { return false }
        pendingActions += 1
        let data = capture()
        queue.async {
            let result: Result<InstrumentThemeAction?, Error> = Result { try self.renderer?.action(for: data) }
            DispatchQueue.main.async {
                self.pendingActions -= 1
                completion(result)
            }
        }
        return true
    }
}

/// 静态主题按需刷新，动画、背景视频及定时数据在各自需要的频率刷新。
final class InstrumentThemeScheduler {
    let frameRate: Int
    let animated: Bool
    private var timer: DispatchSourceTimer?

    init(theme: InstrumentThemeStore.Theme) {
        let manifest = theme.manifest
        let localVideo = theme.localBackground.map { ["mp4", "mov"].contains($0.pathExtension) } ?? false
        let packagedVideo = manifest.backgroundResource.map { ["mp4", "mov"].contains(InstrumentThemePackage.extensionOf($0.asset)) } ?? false
        let video = localVideo || packagedVideo
        let fps = manifest.fps ?? 0
        animated = video || fps > 0
        let periodic = !(manifest.sources ?? []).isDisjoint(with: [.gps, .motion, .media, .system])
        let usesCarPlayVideo = !(manifest.sources ?? []).isDisjoint(with: [.carplay, .carplayExpand])
        let carPlayFPS = usesCarPlayVideo && fps == 0 ? 30 : 0
        frameRate = max(fps, video ? 12 : 0, periodic ? 1 : 0, carPlayFPS)
    }

    func start(_ tick: @escaping () -> Void) {
        guard timer == nil, frameRate > 0 else { return }
        let timer = DispatchSource.makeTimerSource(queue: .main)
        let interval = DispatchTimeInterval.nanoseconds(1_000_000_000 / frameRate)
        timer.schedule(deadline: .now() + interval, repeating: interval, leeway: .milliseconds(2))
        timer.setEventHandler(handler: tick)
        self.timer = timer
        timer.resume()
    }

    func stop() {
        timer?.cancel()
        timer = nil
    }

    deinit { stop() }
}
