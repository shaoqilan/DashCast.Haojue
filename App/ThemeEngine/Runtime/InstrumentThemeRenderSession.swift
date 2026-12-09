import CoreImage
import UIKit

/// 单次展示只有一条绘图队列，同时只处理一个请求。
final class InstrumentThemeRenderSession {
    private let theme: InstrumentThemeStore.Theme
    private let queue = DispatchQueue(label: "DashCast.ThemeEngine.render", qos: .userInitiated)
    private let started = ProcessInfo.processInfo.systemUptime
    private var renderer: InstrumentThemeRenderer?
    private lazy var videoContext = CIContext(options: [.useSoftwareRenderer: true, .cacheIntermediates: false])
    private var videoRevision: UInt64?
    private var videoImage: UIImage?
    private(set) var busy = false

    init(theme: InstrumentThemeStore.Theme) {
        self.theme = theme
    }

    func draw(data: InstrumentThemeData, size: InstrumentVideoProfile.Size,
              carPlayFrame: EasyConnSender.SecondaryScreenCarPlay.Frame? = nil,
              completion: @escaping @MainActor (Result<CGImage, Error>) -> Void) {
        guard !busy else { return }
        busy = true
        let now = ProcessInfo.processInfo.systemUptime
        let elapsed = now - started
        let pageTime = data.event.sequence == 0 ? elapsed : max(0, now - data.event.timestamp)
        queue.async {
            let result = Result {
                if self.renderer == nil { self.renderer = try self.theme.makeRenderer() }
                if self.videoRevision != carPlayFrame?.revision {
                    self.videoRevision = carPlayFrame?.revision
                    self.videoImage = carPlayFrame?.image.flatMap { frame in
                        self.videoContext.createCGImage(frame, from: frame.extent).map { UIImage(cgImage: $0) }
                    }
                }
                guard let pixels = self.renderer?.image(for: data, size: size, elapsed: elapsed, pageTime: pageTime,
                                                        carPlayImage: self.videoImage)?.cgImage else {
                    throw InstrumentThemePackage.Failure.script
                }
                return pixels
            }
            DispatchQueue.main.async {
                self.busy = false
                completion(result)
            }
        }
    }
}

/// 静态主题按需刷新，动画、背景视频及定时数据在各自需要的频率刷新。
final class InstrumentThemeScheduler {
    let frameRate: Int
    let animated: Bool
    private var timer: DispatchSourceTimer?

    init(manifest: InstrumentThemePackage.Manifest) {
        let video = manifest.backgroundResource.map { ["mp4", "mov"].contains(InstrumentThemePackage.extensionOf($0.asset)) } ?? false
        let fps = manifest.fps ?? 0
        animated = video || fps > 0
        let periodic = !(manifest.sources ?? []).isDisjoint(with: [.gps, .media, .system])
        let carPlayFPS = manifest.sources?.contains(.carplay) == true && fps == 0 ? 30 : 0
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
