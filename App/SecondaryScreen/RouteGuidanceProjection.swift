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
        let usesCarPlayExpand: Bool
        var lastCarPlayRevision: UInt64?
        var lastExpandRevision: UInt64?
        var lastData: InstrumentThemeData?
        var lastSize: InstrumentVideoProfile.Size?
        var needsRefresh = false
        var failureReported = false
        var actionResult = InstrumentThemeData.ActionResult()
        var expandActionID: UUID?
        var pendingStartupAction: (command: InstrumentThemeAction.Command, carPlaySession: UUID)?
        let completion: ((Result<String, Error>) -> Void)?

        init(theme: InstrumentThemeStore.Theme, completion: ((Result<String, Error>) -> Void)?) {
            self.theme = theme
            self.completion = completion
            session = InstrumentThemeRenderSession(theme: theme)
            scheduler = InstrumentThemeScheduler(theme: theme)
            carPlay = theme.manifest.sources?.contains(.carplay) == true ? EasyConnSender.SecondaryScreenCarPlay() : nil
            usesCarPlayExpand = theme.manifest.sources?.contains(.carplayExpand) == true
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
    }

    var activeThemeID: String? { active?.theme.id }

    func calibrateLean(themeID: String) -> Bool {
        guard activeThemeID == themeID else { return false }
        return data.calibrateLean()
    }
    var pendingThemeID: String? { pending?.theme.id ?? loadingThemeID }
    var instrumentConnected: Bool { receiver?.instrumentConnected == true }
    var activeThemeManifestID: String? { active?.theme.manifest.identifier }
    var carPlayExpandReconnectThemeID: String? {
        guard let active, active.usesCarPlayExpand, receiver?.carPlayExpandRequiresReconnect == true else { return nil }
        return active.theme.id
    }

    /// 接收器启动前读取即将投屏的主题。仪表尚未连接时采用编排中的默认主题。
    func wantsCarPlayExpandAtStartup() -> Bool {
        if let pending { return pending.usesCarPlayExpand }
        if let active { return active.usesCarPlayExpand }
        guard let id = loadingThemeID ?? (instrumentConnected ? nil : arrangement.defaultTheme) else { return false }
        return InstrumentThemeStore.load(id: id)?.manifest.sources?.contains(.carplayExpand) == true
    }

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
        snapshot.actionResult = .init()
        let startupSession = receiver.themeCarPlaySessionID
        let startupRun = receiver.themeVideoRun
        let expandFrame = selection.usesCarPlayExpand ? receiver.latestCarPlayExpandFrame() : nil
        selection.session.draw(data: snapshot, size: receiver.instrumentVideoSize,
                               carPlayExpandFrame: expandFrame) { [weak self, weak receiver, weak selection] result in
            guard let self, let receiver, let selection, self.pending === selection else { return }
            switch result {
            case .success(let output):
                receiver.beginSecondaryScreen(id: selection.id, frame: CIImage(cgImage: output.image), carPlay: selection.carPlay) { [weak self, weak selection] result in
                    guard let self, let selection, self.pending === selection else { return }
                    switch result {
                    case .success:
                        self.activate(selection)
                        if let action = output.startupAction {
                            self.executeStartup(action, selection: selection, carPlaySession: startupSession, run: startupRun)
                        }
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
        let expandFrame = active.usesCarPlayExpand ? receiver.latestCarPlayExpandFrame() : nil
        if active.lastExpandRevision != nil, expandFrame == nil { clearFrame() }
        guard active.lastData != snapshot || active.lastSize != size || active.lastCarPlayRevision != carPlayFrame?.revision ||
              active.lastExpandRevision != expandFrame?.revision ||
              (tick && active.scheduler.animated) else { return }
        active.lastData = snapshot
        active.lastSize = size
        active.lastCarPlayRevision = carPlayFrame?.revision
        active.lastExpandRevision = expandFrame?.revision
        active.session.draw(data: snapshot, size: size, carPlayFrame: carPlayFrame,
                            carPlayExpandFrame: expandFrame) { [weak self, weak active] result in
            guard let self, let active, self.active === active else { return }
            switch result {
            case .success(let output):
                active.failureReported = false
                self.frame = CIImage(cgImage: output.image)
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
        var snapshot = data.snapshot(input: input, manifest: theme.manifest)
        snapshot.carPlay = receiver.themeCarPlayState
        if theme.manifest.sources?.contains(.carplayExpand) == true {
            snapshot.carPlay.expandVideoReady = receiver.latestCarPlayExpandFrame() != nil
        }
        snapshot.actionResult = active?.actionResult ?? .init()
        return snapshot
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

    /// 只有当前投屏主题声明并绑定的操作才能进入主题。
    func receiveButton(_ key: String, themeID: String, source: String, gesture: String? = nil) -> Bool {
        guard let active, let receiver, receiver.instrumentConnected, active.theme.manifest.identifier == themeID,
              active.theme.manifest.actions?.contains(where: { $0.id == key }) == true else { return false }
        let submitted = active.session.submitAction(capture: {
            active.expandActionID = nil
            data.receive(key, source: source, gesture: gesture)
            return snapshot(for: receiver, theme: active.theme)
        }) { [weak self, weak active] result in
            guard let self, let active, self.active === active else { return }
            switch result {
            case .success(let action):
                if let action { self.executeButton(action, key: key, selection: active) }
                else {
                    active.lastData = nil
                    self.refresh()
                }
            case .failure:
                self.recordAction("failed", key: key, selection: active)
            }
        }
        if !submitted { recordAction("busy", key: key, selection: active) }
        return true
    }

    func carPlayStateChanged() {
        if let active, let pending = active.pendingStartupAction, let receiver {
            if receiver.themeCarPlaySessionID != pending.carPlaySession ||
                !active.theme.actionsApproved {
                active.pendingStartupAction = nil
                recordAction(active.theme.actionsApproved ? "notReady" : "denied", key: "onStart", selection: active)
            } else if receiver.themeCarPlayState.commandReady {
                active.pendingStartupAction = nil
                let status = receiver.requestThemeCarPlayCommand(pending.command) ? "accepted" : "notReady"
                recordAction(status, key: "onStart", selection: active)
            }
        }
        refresh()
        onChange?()
    }

    private func executeStartup(_ action: InstrumentThemeAction, selection: Selection, carPlaySession: UUID?, run: UUID?) {
        if action.kind == .carPlayExpand {
            executeThemeExpand(action, key: "onStart", selection: selection, run: run, allowWaiting: true)
            return
        }
        guard selection.theme.actionsApproved, selection.theme.manifest.permissions?.contains(.carPlay) == true,
              action.kind == .carPlay, let command = action.command, command == .maps || command == .nowPlaying else {
            recordAction("denied", key: "onStart", selection: selection)
            return
        }
        guard let receiver, let carPlaySession, receiver.themeCarPlaySessionID == carPlaySession,
              receiver.themeCarPlayState.state == .running else {
            recordAction("notReady", key: "onStart", selection: selection)
            return
        }
        if receiver.themeCarPlayState.commandReady {
            let status = receiver.requestThemeCarPlayCommand(command) ? "accepted" : "notReady"
            recordAction(status, key: "onStart", selection: selection)
        } else if action.whenReady == true {
            selection.pendingStartupAction = (command, carPlaySession)
            recordAction("waiting", key: "onStart", selection: selection)
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self, weak selection] in
                guard let self, let selection, self.active === selection, selection.pendingStartupAction != nil else { return }
                selection.pendingStartupAction = nil
                self.recordAction("notReady", key: "onStart", selection: selection)
            }
        } else {
            recordAction("notReady", key: "onStart", selection: selection)
        }
    }

    private func executeButton(_ action: InstrumentThemeAction, key: String, selection: Selection) {
        guard let receiver, selection.theme.actionsApproved,
              selection.theme.manifest.permissions?.contains(action.kind.permission) == true else {
            recordAction("denied", key: key, selection: selection)
            return
        }
        do {
            switch action.kind {
            case .carPlay:
                guard let command = action.command else {
                    recordAction("failed", key: key, selection: selection)
                    return
                }
                recordAction(receiver.requestThemeCarPlayCommand(command) ? "accepted" : "notReady", key: key, selection: selection)
            case .carPlayExpand:
                executeThemeExpand(action, key: key, selection: selection, run: receiver.themeVideoRun)
            case .startCarPlay:
                try receiver.automationStartCarPlay()
                recordAction("accepted", key: key, selection: selection)
            case .stopCarPlay:
                if receiver.themeCarPlayState.state != .stopped { receiver.automationStopCarPlay() }
                recordAction("accepted", key: key, selection: selection)
            }
        } catch {
            recordAction("failed", key: key, selection: selection)
            RuntimeDiagnostics.shared.record("[主题操作] CarPlay 启动失败：\(error.localizedDescription)")
        }
    }

    private func executeThemeExpand(_ action: InstrumentThemeAction, key: String, selection: Selection,
                                    run: UUID?, allowWaiting: Bool = false) {
        guard selection.usesCarPlayExpand, selection.theme.actionsApproved,
              selection.theme.manifest.permissions?.contains(.carPlayExpand) == true else {
            recordAction("denied", key: key, selection: selection)
            return
        }
        guard let command = action.expandCommand, let run else {
            recordAction(action.expandCommand == nil ? "failed" : "notReady", key: key, selection: selection)
            return
        }
        let id = UUID()
        selection.expandActionID = id
        let deadline: DispatchTime? = allowWaiting && action.whenReady == true ? .now() + 5 : nil
        sendThemeExpand(command, key: key, selection: selection, run: run, id: id, deadline: deadline)
    }

    private func sendThemeExpand(_ command: CarPlayExpandCommand, key: String, selection: Selection,
                                 run: UUID, id: UUID, deadline: DispatchTime?) {
        guard active === selection, selection.expandActionID == id, let receiver else { return }
        guard selection.theme.actionsApproved else {
            recordAction("denied", key: key, selection: selection)
            return
        }
        guard receiver.themeVideoRun == run else {
            recordAction("disconnected", key: key, selection: selection)
            return
        }
        receiver.requestThemeExpandCommand(command, run: run) { [weak self, weak selection] status in
            guard let self, let selection, self.active === selection, selection.expandActionID == id else { return }
            if status == .notReady, let deadline, DispatchTime.now() < deadline {
                if selection.actionResult.status != "waiting" {
                    self.recordAction("waiting", key: key, selection: selection)
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(200)) { [weak self, weak selection] in
                    guard let self, let selection else { return }
                    self.sendThemeExpand(command, key: key, selection: selection, run: run, id: id, deadline: deadline)
                }
            } else {
                self.recordAction(status.rawValue, key: key, selection: selection)
            }
        }
    }

    private func recordAction(_ status: String, key: String, selection: Selection) {
        selection.actionResult = .init(status: status, key: key)
        selection.lastData = nil
        RuntimeDiagnostics.shared.record("[主题操作] \(selection.theme.name) · \(key) · \(status)")
        refresh()
    }
}
