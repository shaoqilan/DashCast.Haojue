import CoreImage
import UIKit

/// 准备副屏画面并切换仪表视频源，复用原来的编码与传输入口。
@MainActor
final class RouteGuidanceProjection: NSObject {
    private final class Selection {
        let id = UUID()
        let theme: InstrumentThemeStore.Theme
        let session: InstrumentThemeRenderSession
        let scheduler: InstrumentThemeScheduler
        let carPlay: EasyConnSender.SecondaryScreenCarPlay?
        var lastCarPlayRevision: UInt64?
        var lastData: InstrumentThemeData?
        var lastSize: InstrumentVideoProfile.Size?
        var needsRefresh = false
        var failureReported = false
        let completion: ((Result<String, Error>) -> Void)?

        init(theme: InstrumentThemeStore.Theme, completion: ((Result<String, Error>) -> Void)?) {
            self.theme = theme
            self.completion = completion
            session = InstrumentThemeRenderSession(theme: theme)
            scheduler = InstrumentThemeScheduler(manifest: theme.manifest)
            carPlay = theme.manifest.sources?.contains(.carplay) == true ? EasyConnSender.SecondaryScreenCarPlay() : nil
        }
    }

    private weak var receiver: ReceiverViewController?
    private let data = InstrumentThemeDataProvider()
    private var active: Selection?
    private var pending: Selection?
    private var frame: CIImage?
    private var retry: DispatchWorkItem?
    private var pendingWaiters: [CheckedContinuation<Void, Never>] = []
    private var connectionID = UUID()
    private var cycleTail: Task<String, Error>?
    private var loadingThemeID: String?
    private(set) var arrangement = SecondaryScreenArrangement.load()
    var onChange: (() -> Void)?
    var onFailure: ((String) -> Void)?

    init(receiver: ReceiverViewController) {
        self.receiver = receiver
        super.init()
        receiver.routeGuidance.onChange = { [weak self] in self?.refresh() }
        data.onChange = { [weak self] in self?.refresh() }
        NotificationCenter.default.addObserver(self, selector: #selector(buttonReceived(_:)),
                                               name: InstrumentThemeEvents.buttonNotification, object: nil)
    }

    var activeThemeID: String? { active?.theme.id }
    var pendingThemeID: String? { pending?.theme.id ?? loadingThemeID }
    var instrumentConnected: Bool { receiver?.instrumentConnected == true }

    /// 编排界面和所有切换入口共用同一份顺序，修改后同步供本次连接使用。
    func updateArrangement(_ edit: (inout SecondaryScreenArrangement) -> Void) {
        let previous = arrangement
        edit(&arrangement)
        if arrangement != previous { arrangement.save() }
    }

    func select(_ theme: InstrumentThemeStore.Theme) {
        guard pendingThemeID == nil else { return }
        if activeThemeID == theme.id { stop(); return }
        start(theme)
    }

    func replaceIfActive(_ theme: InstrumentThemeStore.Theme) {
        guard activeThemeID == theme.id, pendingThemeID == nil else { return }
        start(theme)
    }

    private func start(_ theme: InstrumentThemeStore.Theme, completion: ((Result<String, Error>) -> Void)? = nil) {
        guard let receiver, receiver.instrumentConnected else {
            completion?(.failure(ConfigurationError("请先连接仪表")))
            return
        }
        let selection = Selection(theme: theme, completion: completion)
        pending = selection
        onChange?()
        var snapshot = snapshot(for: receiver, theme: theme)
        snapshot.event = .init()
        selection.session.draw(data: snapshot, size: receiver.instrumentVideoSize) { [weak self, weak receiver, weak selection] result in
            guard let self, let receiver, let selection, self.pending === selection else { return }
            switch result {
            case .success(let pixels):
                receiver.beginSecondaryScreen(id: selection.id, frame: CIImage(cgImage: pixels), carPlay: selection.carPlay) { [weak self, weak selection] result in
                    guard let self, let selection, self.pending === selection else { return }
                    switch result {
                    case .success:
                        self.activate(selection)
                        self.finish(selection, result: .success(selection.theme.name))
                    case .failure(let error):
                        self.finish(selection, result: .failure(error))
                    }
                }
            case .failure(let error):
                self.finish(selection, result: .failure(error))
            }
        }
    }

    private func activate(_ selection: Selection) {
        active?.scheduler.stop()
        clearFrame()
        active = selection
        data.start(selection.theme.manifest)
        receiver?.setRouteGuidanceRequested(selection.theme.manifest.sources?.contains(.navigation) == true)
        selection.scheduler.start { [weak self] in self?.refresh(tick: true) }
        refresh()
    }

    private func finish(_ selection: Selection, result: Result<String, Error>) {
        pending = nil
        let waiters = pendingWaiters
        pendingWaiters.removeAll()
        waiters.forEach { $0.resume() }
        selection.completion?(result)
        if selection.completion == nil, case .failure(let error) = result, !(error is CancellationError) {
            onFailure?(error.localizedDescription)
        }
        onChange?()
    }

    func stop() {
        let ids = Set([active?.id, pending?.id].compactMap { $0 })
        guard !ids.isEmpty else { return }
        active?.scheduler.stop()
        active = nil
        clearFrame()
        data.stop()
        receiver?.setRouteGuidanceRequested(false)
        receiver?.endSecondaryScreen(ids: ids)
        if let pending { finish(pending, result: .failure(CancellationError())) }
        else { onChange?() }
    }

    func connectionChanged() {
        connectionID = UUID()
        cycleTail?.cancel()
        cycleTail = nil
        loadingThemeID = nil
        if !instrumentConnected {
            stop()
        } else if let id = arrangement.defaultTheme, InstrumentThemeStore.exists(id: id) {
            let generation = connectionID
            loadingThemeID = id
            cycleTail = Task { [weak self] in
                guard let self else { throw CancellationError() }
                do { return try await self.switchSource(to: id, generation: generation) }
                catch {
                    if self.connectionID == generation, !(error is CancellationError) {
                        self.onFailure?(error.localizedDescription)
                    }
                    throw error
                }
            }
        }
        onChange?()
    }

    /// 每次触发等候前一次切换落定，以实际投屏源为当前位置。
    func cycle() async throws -> String {
        guard instrumentConnected else { throw ConfigurationError("请先连接仪表") }
        let previous = cycleTail
        let generation = connectionID
        let task = Task { [weak self] in
            _ = await previous?.result
            guard let self else { throw CancellationError() }
            while self.pending != nil {
                try self.checkConnection(generation)
                await withCheckedContinuation { self.pendingWaiters.append($0) }
            }
            try self.checkConnection(generation)
            var arrangement = self.arrangement
            for id in arrangement.themes where !InstrumentThemeStore.exists(id: id) { arrangement.remove(id) }
            return try await self.switchSource(to: arrangement.next(after: self.activeThemeID), generation: generation)
        }
        cycleTail = task
        return try await task.value
    }

    private func switchSource(to id: String?, generation: UUID) async throws -> String {
        try checkConnection(generation)
        guard let id else {
            stop()
            return "CarPlay"
        }
        loadingThemeID = id
        onChange?()
        defer {
            if connectionID == generation {
                loadingThemeID = nil
                onChange?()
            }
        }
        let theme = await Task.detached(priority: .userInitiated) { InstrumentThemeStore.load(id: id) }.value
        try checkConnection(generation)
        guard let theme else { throw ConfigurationError("编排中的主题无法读取") }
        if activeThemeID == id { return theme.name }
        return try await withCheckedThrowingContinuation { continuation in
            start(theme) { continuation.resume(with: $0) }
        }
    }

    private func checkConnection(_ generation: UUID) throws {
        try Task.checkCancellation()
        guard connectionID == generation, instrumentConnected else { throw ConfigurationError("仪表已断开") }
    }

    private func refresh(tick: Bool = false) {
        guard let active, let receiver, receiver.instrumentConnected else { return }
        // 动画主题在下一次定时帧读取最新导航数据，报文突发时不打乱播放节奏。
        guard tick || !active.scheduler.animated else { return }
        if active.session.busy {
            if !tick { active.needsRefresh = true }
            return
        }
        let size = receiver.instrumentVideoSize
        let snapshot = snapshot(for: receiver, theme: active.theme)
        let carPlayFrame = active.carPlay?.latest()
        guard active.lastData != snapshot || active.lastSize != size || active.lastCarPlayRevision != carPlayFrame?.revision ||
              (tick && active.scheduler.animated) else { return }
        active.lastData = snapshot
        active.lastSize = size
        active.lastCarPlayRevision = carPlayFrame?.revision
        active.session.draw(data: snapshot, size: size, carPlayFrame: carPlayFrame) { [weak self, weak active] result in
            guard let self, let active, self.active === active else { return }
            switch result {
            case .success(let image):
                active.failureReported = false
                self.frame = CIImage(cgImage: image)
                self.offerFrame()
            case .failure(let error):
                if !active.failureReported {
                    active.failureReported = true
                    self.onFailure?(error.localizedDescription)
                }
            }
            if active.needsRefresh {
                active.needsRefresh = false
                self.refresh()
            }
        }
    }

    private func snapshot(for receiver: ReceiverViewController, theme: InstrumentThemeStore.Theme) -> InstrumentThemeData {
        let input = InstrumentThemeDataProvider.Input(navigation: receiver.routeGuidance.snapshot, media: receiver.themeMedia,
                                                      carPlayConnected: receiver.routeGuidance.connected,
                                                      instrumentConnected: receiver.instrumentConnected,
                                                      darkMode: UIScreen.main.traitCollection.userInterfaceStyle == .dark)
        return data.snapshot(input: input, manifest: theme.manifest)
    }

    private func offerFrame() {
        guard let frame, let active, let receiver, receiver.instrumentConnected else { return }
        if receiver.secondaryScreenFrameSink(id: active.id)(frame) {
            clearFrame()
            return
        }
        guard retry == nil else { return }
        let work = DispatchWorkItem { [weak self, weak active] in
            guard let self, let active, self.active === active else { return }
            self.retry = nil
            self.offerFrame()
        }
        retry = work
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(50), execute: work)
    }

    private func clearFrame() {
        retry?.cancel()
        retry = nil
        frame = nil
    }

    @objc private func buttonReceived(_ notification: Notification) {
        guard let key = notification.object as? String else { return }
        data.receive(key)
    }
}
