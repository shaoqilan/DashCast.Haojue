import UIKit
import AVFoundation
import CoreImage

/// 本机 CarPlay 与仪表 H.264 投屏控制台，不提供外部接收或 iPad 发送模式。
final class ReceiverViewController: UIViewController, DashCastAutomationTarget {
    /// 每个应用进程只消费一次启动动作，恢复前台或重新展示首页均不重试。
    private static var handledAppLaunch = false
    private let receiver = NativeReceiver()
    private let sameDevice = SameDeviceProbe()
    var routeGuidance: RouteGuidanceManager { sameDevice.routeGuidance }
    lazy var routeGuidanceProjection = RouteGuidanceProjection(receiver: self)

    func setRouteGuidanceRequested(_ requested: Bool) {
        sameDevice.setRouteGuidanceRequested(requested)
    }
    var instrumentVideoSize: InstrumentVideoProfile.Size { settings.resolution }
    var instrumentConnected: Bool { instrumentState == .connected }
    var themeMedia: InstrumentThemeData.Media {
        return .init(playing: musicPlayback?.isPlaying)
    }
    private let easyConn = EasyConnSender()
    private let pictureInPicture = CarPlayPictureInPicture()
    private let video = H264Surface()
    private let dashboard = CarPlayDashboardView()
    private let keepAlive = KeepAliveCoordinator()
    private var musicPlayback: CarPlayMusicControl.Playback?
    private var settings = InstrumentSettings.empty
    private var identity: AccessoryIdentity?
    private var previewLeavingForeground = false
    private var localPreviewAllowed: Bool?
    private var pipPlaybackAllowed = true
    private var running = false, displayedVideo = false
    private var carPlayControlConnected = false
    private var shortcutChannelReady = false
    private var instrumentState = EasyConnSender.ConnectionState.disconnected {
        didSet {
            if (oldValue == .connected) != instrumentConnected { routeGuidanceProjection.connectionChanged() }
            guard (oldValue == .disconnected) != (instrumentState == .disconnected) else { return }
            updateKeepAlive(reason: instrumentState == .disconnected ? "仪表连接结束" : "开始连接仪表")
        }
    }
    /// 菜单仅随设备信息变化重建，避免播放状态刷新打断已展开的菜单。
    private var instrumentMenuDeviceName: String?
    private var lastVideoTime = TimeInterval(0)
    private(set) var themeVideoRun: UUID?
    private var carPlayExpandFrames: CarPlayExpandFrames?
    private(set) var themeCarPlaySessionID: UUID?
    private var videoCount: UInt64 = 0
    private var healthTimer: DispatchSourceTimer?
    private var videoDiagnosticsTimer: DispatchSourceTimer?
    private var backgroundTask: UIBackgroundTaskIdentifier = .invalid
    private var inlineConstraints: [NSLayoutConstraint] = []
    private let placeholderQueue = DispatchQueue(label: "TDSCarKit.placeholder", qos: .userInitiated)
    private var placeholderFrame: CMSampleBuffer?
    private var placeholderResolution: InstrumentSettings.Resolution?
    private var instrumentRequest = UUID()
    private var wifiWaiter: InstrumentWiFiWaiter?
    private var waitingForWiFi = false
    private var instrumentBackgroundTask: UIBackgroundTaskIdentifier = .invalid
    private var instrumentBackgroundLease = UUID()
    private lazy var instrumentOperation: InstrumentConnectionOperation = {
        let operation = InstrumentConnectionOperation()
        operation.onLog = { [weak self] in self?.log("[连接操作] " + $0) }
        operation.onAttempt = { [weak self] attempt, remaining in self?.beginInstrumentRound(attempt: attempt, remaining: remaining) }
        operation.onFinished = { [weak self] result in self?.instrumentOperationFinished(result) }
        return operation
    }()
    private var instrumentDiscovery: InstrumentDiscovery?
    private var discoveredEndpoints: [InstrumentEndpoint] = []
    private var discoveringInstrument = false
    private var discoveryFinished = false
    private var tryingDiscoveredEndpoint = false
    private var fullscreen: CarPlayFullscreenViewController?
    override var supportedInterfaceOrientations: UIInterfaceOrientationMask { .portrait }
    override var preferredInterfaceOrientationForPresentation: UIInterfaceOrientation { .portrait }

    override func loadView() { view = dashboard }
    override func viewWillAppear(_ animated: Bool) { super.viewWillAppear(animated); navigationController?.setNavigationBarHidden(true, animated: false) }
    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        updateKeepAlive(reason: "首页显示")
        guard !Self.handledAppLaunch else { return }
        Self.handledAppLaunch = true
        guard settings.autoConnectInstrument, instrumentState == .disconnected else { return }
        guard settings.canConnect else { log("启动自动连接已跳过：请先保存完整的仪表网络配置。"); return }
        log("应用首次打开，按设置自动连接仪表。")
        joinAndConnect(settings)
    }
    override func viewDidLoad() {
        super.viewDidLoad(); attachInlineVideo(); wireControls(); wireSessions()
        updateLocalVideoRendering(reason: "控制台初始化")
        do { settings = try InstrumentSettings.load() }
        catch { settings = InstrumentSettings.preferences(); log(WiFiCredentials.readFailureDescription(error)) }
        updateKeepAlive(reason: "加载应用配置")
        loadIdentityIfNeeded()
        refreshButtons()
        RuntimeDiagnostics.shared.record("应用启动 pid=\(ProcessInfo.processInfo.processIdentifier)，构建=\(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") ?? "未知")")
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + 15, repeating: 15); timer.setEventHandler { [weak self] in self?.recordHealth() }
        healthTimer = timer; timer.resume()
        let videoTimer = DispatchSource.makeTimerSource(queue: .main)
        videoTimer.schedule(deadline: .now() + 5, repeating: 5, leeway: .milliseconds(250))
        videoTimer.setEventHandler { [weak self] in self?.recordVideoFrameDiagnostics() }
        videoDiagnosticsTimer = videoTimer
        videoTimer.resume()
        NotificationCenter.default.addObserver(self, selector: #selector(prepareForBackground), name: UIApplication.willResignActiveNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(enteredBackground), name: UIApplication.didEnterBackgroundNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(becameActive), name: UIApplication.didBecomeActiveNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(audioRouteChanged(_:)), name: AVAudioSession.routeChangeNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(audioInterruption(_:)), name: AVAudioSession.interruptionNotification, object: nil)
        log("控制台就绪：本机 CarPlay 和仪表 H.264 视频。")
        log("完整日志：文件 App → 我的 iPhone → 仪表投屏 → Logs → \(DiagnosticFileLog.shared.fileURL.lastPathComponent)")
    }
    /// 文件由用户放入 Documents/Identity；加载失败只记录日志，返回前台后可重新读取。
    private func loadIdentityIfNeeded() {
        guard identity == nil else { return }
        do {
            let bundled = Bundle.main.resourceURL?.appendingPathComponent("Identity", isDirectory: true)
            let documents = try FileManager.default.url(for: .documentDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            let folder = try AccessoryIdentityStore.directory(bundled: bundled, documents: documents)
            identity = try AccessoryIdentityStore.load(from: folder)
            let source = folder == bundled ? "安装包" : "应用文件夹 Identity"
            log("证书来源：\(source)；证书与私钥匹配，ECDSA 认证签名自检通过。")
        } catch { log("认证错误：\(error.localizedDescription)") }
    }
    private func wireControls() {
        dashboard.onShortcut = { [weak self] shortcut in
            _ = self?.requestCarPlayShortcut(shortcut)
        }
        dashboard.start.addTarget(self, action: #selector(toggleCarPlay), for: .touchUpInside)
        dashboard.instrument.addTarget(self, action: #selector(toggleInstrument), for: .touchUpInside)
        dashboard.scan.addTarget(self, action: #selector(scanInstrument), for: .touchUpInside)
        dashboard.expand.addTarget(self, action: #selector(showFullscreen), for: .touchUpInside)
        dashboard.pictureInPicture.addTarget(self, action: #selector(togglePictureInPicture), for: .touchUpInside)
    }
    /// 提交首页快捷操作，并复用按键映射的会话就绪校验。
    @discardableResult
    func requestCarPlayShortcut(_ shortcut: CarPlayShortcut) -> Bool {
        return requestCarPlayEvents(shortcut.eventCommands, title: shortcut.title)
    }

    /// 收到有效的 CarPlay 视频帧且事件通道已就绪即可操作，独立于本机预览。
    private var carPlayEventsReady: Bool {
        return running && lastVideoTime > 0 && shortcutChannelReady
    }

    var themeCarPlayState: InstrumentThemeData.CarPlay {
        return .init(state: automationCarPlayState, videoReady: running && lastVideoTime > 0, commandReady: carPlayEventsReady)
    }

    var carPlayExpandRequiresReconnect: Bool { running && carPlayExpandFrames == nil }

    func latestCarPlayExpandFrame() -> CarPlayExpandFrames.Frame? {
        return carPlayExpandFrames?.latest()
    }

    func requestThemeExpandCommand(_ command: CarPlayExpandCommand, run: UUID,
                                   report: @escaping (CarPlayMediaSession.ExpandCommandStatus) -> Void) {
        guard themeVideoRun == run, carPlayExpandFrames != nil else { report(.notReady); return }
        receiver.performExpandCommand(command, report: report)
    }

    func requestThemeCarPlayCommand(_ command: InstrumentThemeAction.Command) -> Bool {
        if let shortcut = command.shortcut { return requestCarPlayShortcut(shortcut) }
        if let direction = command.direction { return requestCarPlayEvents(direction.eventCommands, title: command.rawValue) }
        return false
    }

    /// 未收到视频帧或通道断开时拒绝提交，并记录缺少的条件。
    func requestCarPlayEvents(_ commands: [[String: Any]], title: String) -> Bool {
        guard carPlayEventsReady else {
            RuntimeDiagnostics.shared.record("CarPlay 快捷操作未发送：\(title) · 运行=\(running) 收到视频=\(lastVideoTime > 0) 事件通道=\(shortcutChannelReady)")
            return false
        }
        receiver.performCarPlayEvents(commands, title: title)
        return true
    }

    func setInstrumentButtonFeedback(_ button: CarPlayInputButton?) {
        guard running, lastVideoTime > 0 else { return }
        easyConn.setButtonFeedback(button)
    }

    private func wireSessions() {
        receiver.onShortcutAvailabilityChanged = { [weak self] ready in
            guard let self else { return }
            self.shortcutChannelReady = ready
            self.dashboard.setShortcutsEnabled(self.carPlayEventsReady)
            self.routeGuidanceProjection.carPlayStateChanged()
        }
        receiver.onLog = { [weak self] in self?.log($0) }
        receiver.onFailure = { [weak self] in self?.sessionFailed($0) }
        receiver.onControlConnected = { [weak self] in
            guard let self, self.running else { return }
            self.carPlayControlConnected = true
            self.themeCarPlaySessionID = UUID()
            self.sameDevice.didConnectControl()
            self.refreshButtons()
            self.routeGuidanceProjection.carPlayStateChanged()
        }
        keepAlive.onRunningChanged = { [weak self] running in
            self?.dashboard.setKeepAliveRunning(running)
        }
        keepAlive.onAudioBecameAvailable = {
            DashCastAutomationAccess.buttonListener.audioBecameAvailable()
        }
        DashCastAutomationAccess.buttonListener.onAudioReleasedAfterInterruption = { [weak self] in
            self?.keepAlive.recoverAudioAfterListenerInterruption()
        }
        sameDevice.onPlayback = { [weak self] state in
            guard let self else { return }
            self.musicPlayback = state
            self.refreshButtons()
        }
        receiver.onVehicleUIRequested = { [weak self] in self?.leaveFullscreen() }
        receiver.onVideo = { [weak self] bytes, resumesAfterLoss in
            guard let self, self.running else { return }
            do {
                self.updateLocalVideoRendering(reason: "收到视频")
                guard try self.video.enqueue(accessUnit: bytes, resumesAfterLoss: resumesAfterLoss) else { return }
                let needsButtonRefresh = !self.displayedVideo
                self.displayedVideo = true; self.video.isHidden = false; self.dashboard.placeholder.isHidden = true
                self.pictureInPicture.videoArrived()
                if needsButtonRefresh { self.refreshButtons() }
            } catch { self.log("视频显示失败：\(error.localizedDescription)") }
        }
        video.onLog = { [weak self] in self?.log($0) }
        video.onNeedsKeyframe = { [weak self] in self?.receiver.requestKeyframe() }
        video.onSampleBuffer = { [weak self] in
            guard let self, self.running else { return }
            let firstSample = self.lastVideoTime == 0
            self.lastVideoTime = ProcessInfo.processInfo.systemUptime; self.videoCount &+= 1
            VideoFrameDiagnostics.shared.record(\.processed)
            if firstSample {
                self.dashboard.setShortcutsEnabled(self.carPlayEventsReady)
                if self.themeCarPlaySessionID == nil && self.carPlayControlConnected {
                    self.themeCarPlaySessionID = UUID()
                }
                self.routeGuidanceProjection.carPlayStateChanged()
            }
        }
        video.onTouch = { [weak self] point, down in self?.receiver.touch(x: UInt16(clamping: Int(point.x)), y: UInt16(clamping: Int(point.y)), down: down) }
        sameDevice.onLog = { [weak self] in self?.log($0) }
        sameDevice.onFinished = { [weak self] in self?.sessionFailed($0) }
        pictureInPicture.onLog = { [weak self] in self?.log($0) }
        pictureInPicture.onStarted = { [weak self] in self?.endBackgroundTask() }
        pictureInPicture.onStateChanged = { [weak self] in self?.refreshButtons() }
        pictureInPicture.onRestore = { [weak self] in self?.leaveFullscreen() }
        pictureInPicture.onPlaybackChanged = { [weak self] playing in
            guard let self else { return }
            self.pipPlaybackAllowed = playing
            self.updateLocalVideoRendering(reason: "画中画播放状态")
        }
        pictureInPicture.attach(to: video.sampleBufferLayer)
        easyConn.onNeedsKeyframe = { [weak self] in self?.receiver.requestKeyframe() }

        easyConn.onConnectedResolution = { [weak self] size in
            guard let self else { return }
            let previous = self.settings.resolution
            self.settings.resolution = size
            InstrumentSettings.rememberConnectedResolution(size)
            self.log("已记录最近连接仪表的分辨率：\(size.title)。")
            if self.running && previous != size {
                self.log("CarPlay 会话继续运行，当前画面等比转码到新仪表尺寸；下次启动 CarPlay 使用该尺寸。")
            }
        }
        easyConn.onConnectionState = { [weak self] state in
            guard let self, !self.waitingForWiFi else { return }
            if state == .disconnected && self.discoveringInstrument {
                self.tryingDiscoveredEndpoint = false
                self.tryNextDiscoveredEndpoint(); return
            }
            if state == .disconnected && self.instrumentOperation.isActive {
                self.retryInstrumentConnection("仪表邀请或握手失败，重新检查网络后重试。")
                return
            }
            if state == .connected { self.stopInstrumentDiscovery() }
            let wasConnected = self.instrumentState == .connected
            self.instrumentState = state; self.refreshButtons()
            if state == .disconnected {
                self.stopCarPlayAfterInstrumentDisconnect(wasConnected: wasConnected)
            }
            if state == .connected, !wasConnected, self.settings.autoStartCarPlay, !self.running {
                self.log("仪表连接成功，按设置自动开启 CarPlay。")
                self.startCarPlay()
            }
            if state == .connected { self.instrumentOperation.finish(.success(())) }
        }
    }

    private func refreshButtons() {
        dashboard.setShortcutsEnabled(carPlayEventsReady)
        let carPlayTitle = !running ? "开启 CarPlay" : displayedVideo ? "停止 CarPlay"
            : carPlayControlConnected ? "等待画面·取消" : "连接中·取消"
        dashboard.setCarPlayButton(title: carPlayTitle, running: running, enabled: running || identity != nil)
        dashboard.placeholder.setConnectionStatus(starting: running, controlConnected: carPlayControlConnected)
        let normalColor = UIColor.label
        let instrumentTitle = instrumentState == .connected ? "已连接仪表"
            : instrumentState == .connecting ? (waitingForWiFi ? "等待 Wi-Fi · 取消" : discoveringInstrument && !tryingDiscoveredEndpoint ? "发现仪表 · 取消" : "连接中 · 取消") : "连接仪表"
        dashboard.setInstrumentStatusTitle(instrumentTitle, color: normalColor)
        dashboard.setInstrumentConnected(instrumentState == .connected)
        dashboard.instrument.showsMenuAsPrimaryAction = instrumentState == .connected
        if instrumentState == .connected {
            let deviceName = !settings.instrumentName.isEmpty ? settings.instrumentName
                : !settings.ssid.isEmpty ? settings.ssid : !settings.host.isEmpty ? settings.host : "已连接的仪表"
            if instrumentMenuDeviceName != deviceName {
                let information = UIAction(title: deviceName, attributes: .disabled) { _ in }
                let disconnect = UIAction(title: "断开仪表", image: UIImage(systemName: "link"),
                    attributes: .destructive) { [weak self] _ in
                    guard let self, self.instrumentState == .connected else { return }
                    self.cancelInstrumentConnection()
                }
                let informationGroup = UIMenu(title: "当前仪表", options: .displayInline, children: [information])
                dashboard.instrument.menu = UIMenu(children: [informationGroup, disconnect])
                instrumentMenuDeviceName = deviceName
            }
            dashboard.instrument.accessibilityLabel = "已连接仪表，点按查看连接菜单"
        } else {
            dashboard.instrument.menu = nil
            instrumentMenuDeviceName = nil
            dashboard.instrument.accessibilityLabel = instrumentTitle
        }
        dashboard.scan.isEnabled = instrumentState == .disconnected
        let pipOpen = pictureInPicture.isActive || pictureInPicture.isStarting
        // 全屏使用预览下方的独立按钮；未收到画面时置灰。
        dashboard.expand.isHidden = false
        dashboard.expand.isEnabled = displayedVideo
        dashboard.pictureInPicture.isHidden = true
        dashboard.pictureInPicture.setImage(UIImage(systemName: pipOpen ? "pip.exit" : "pip.enter"), for: .normal)
        dashboard.pictureInPicture.accessibilityLabel = pipOpen ? "关闭画中画" : "开启画中画"
        keepAlive.updateExperimentPresentation(phase: running ? (displayedVideo ? "正在投屏" : "正在连接 CarPlay") : "CarPlay 已停止",
            instrument: instrumentState == .connected ? "仪表已连接" : instrumentState == .connecting ? "仪表连接中" : "仪表未连接",
            music: musicPlayback?.title ?? "播放状态未知")
    }
    var automationCarPlayState: DashCastCarPlayState {
        guard running else { return .stopped }
        return carPlayControlConnected ? .running : .starting
    }
    var automationProjectionState: DashCastProjectionState {
        switch instrumentState {
        case .disconnected: return .disconnected
        case .connecting: return .connecting
        case .connected: return .connected
        }
    }
    /// 显式快捷指令替代本次进程的启动自动连接，避免停止后被首次展示首页重新连上。
    func prepareForAutomation() {
        Self.handledAppLaunch = true
        RuntimeDiagnostics.shared.record("[自动化执行环境] app=\(UIApplication.shared.applicationState.rawValue) 场景状态=\(UIApplication.shared.connectedScenes.map { $0.activationState.rawValue }.sorted()) 受保护数据可用=\(UIApplication.shared.isProtectedDataAvailable)")
        loadViewIfNeeded()
    }
    func automationStartCarPlay() throws {
        try requestCarPlayStart()
    }
    func automationStopCarPlay() {
        stopCarPlay(reason: "快捷指令停止 CarPlay")
    }
    func automationConnectInstrument() throws {
        guard instrumentState == .disconnected else { return }
        try reloadSavedCredentialsIfNeeded(reason: "快捷指令连接仪表")
        guard settings.canConnect else { throw ConfigurationError("请先保存完整的仪表 Wi-Fi 配置及 IP，或启用仪表发现。") }
        joinAndConnect(settings)
    }
    func automationConnectInstrumentAndWait() async throws -> DashCastProjectionState {
        try Task.checkCancellation()
        if instrumentState == .connected {
            let instrumentResponsive = easyConn.hasResponsiveConnection()
            let sourceClosed = running && lastVideoTime > 0 && !receiver.hasVideoConnection()
            if instrumentResponsive && !sourceClosed { return .connected }
            log("[连接操作] 旧连接不可复用，仪表通道响应=\(instrumentResponsive)，CarPlay 视频通道已关闭=\(sourceClosed)；本次请求重新连接。")
            cancelInstrumentConnection(reason: "旧仪表会话已清理，准备重新连接。")
            if sourceClosed && running { stopCarPlay(reason: "重新连接仪表前清理已关闭的 CarPlay 视频通道") }
        }
        try await instrumentOperation.waitForConnection { [self] in
            try reloadSavedCredentialsIfNeeded(reason: "快捷指令连接仪表")
            guard settings.canConnect else { throw ConfigurationError("请先保存仪表网络配置及 IP，或启用仪表发现。") }
            joinAndConnect(settings, automationOwned: true)
        }
        try Task.checkCancellation()
        guard easyConn.hasResponsiveConnection() else {
            throw InstrumentConnectionOperation.Failure.stopped("仪表刚建立的连接已失效，请重试。")
        }
        return .connected
    }
    func automationDisconnectInstrument() {
        cancelInstrumentConnection()
    }
    @objc private func toggleCarPlay() {
        if running { stopCarPlay(reason: displayedVideo ? "用户停止 CarPlay" : "用户取消 CarPlay 连接") } else { startCarPlay() }
    }
    private func startCarPlay() {
        loadIdentityIfNeeded()
        guard identity != nil else { return }
        do { try requestCarPlayStart() }
        catch {
            log("CarPlay 启动失败：\(error.localizedDescription)")
            if settings.ssid.isEmpty || !settings.passwordIsKnown { openSettings() }
        }
    }
    /// 共用启动入口；快捷指令失败时抛出错误，不在后台弹出设置页面。
    private func requestCarPlayStart() throws {
        guard !running else { return }
        loadIdentityIfNeeded()
        guard let identity else { throw ConfigurationError("认证证书缺失或校验失败，请检查应用文件夹 Identity 和日志。") }
        try reloadSavedCredentialsIfNeeded(reason: "启动 CarPlay")
        let value = settings
        guard !value.ssid.isEmpty, value.passwordIsKnown else { throw ConfigurationError("请先在设置中保存 Wi-Fi 名称和密码。") }
        guard let address = ReceiverConfiguration.personalHotspotAddress() ?? ReceiverConfiguration.localIPv4Addresses().first else { throw ConfigurationError("请先让手机接入 Wi-Fi。") }
        let network = try value.sharedWiFiConfiguration()
        var config = ReceiverConfiguration(address: address, ssid: network.ssid, password: network.password, wifiChannel: network.channel,
            audioEnabled: false, deviceID: ReceiverConfiguration.persistentDeviceID())
        config.port = value.carPlayPort
        config.rightHandDrive = value.rightHandDrive
        config.squareCarPlay = value.squareCarPlay
        config.carPlayExpandEnabled = routeGuidanceProjection.wantsCarPlayExpandAtStartup()
        config.physicalWidthMillimeters = value.effectiveCarPlayWidthMillimeters
        let quality = value.pictureQuality
        config.setDisplay(quality: quality, instrumentSize: value.resolution)
        try config.validate()
        logAudioRoute("CarPlay 启动")
        log("CarPlay 与仪表共用设置中的网络配置，信道=\(network.channel)；手机需连接该 Wi-Fi，不自动读取或覆盖当前 SSID。")
        log("CarPlay 配置的控制端口：\(config.port)；实际监听端口以监听就绪日志为准。")
        log("请求 CarPlay 分辨率：\(config.width) × \(config.height)，帧率上限 \(config.maximumFPS) fps；实际尺寸和帧率以收到的码流为准。")
        log("上报 CarPlay 屏幕物理尺寸：\(config.physicalWidthMillimeters) × \(config.physicalHeightMillimeters) 毫米。")
        running = true; carPlayControlConnected = false; musicPlayback = nil
        carPlayExpandFrames = config.carPlayExpandEnabled ? CarPlayExpandFrames() : nil
        if config.carPlayExpandEnabled { log("本次 CarPlay 连接申请独立地图 111 视频流。") }
        updateVideoFrameSampling()
        displayedVideo = false; lastVideoTime = 0
        let videoRun = UUID()
        themeVideoRun = videoRun
        themeCarPlaySessionID = nil
        routeGuidanceProjection.carPlayStateChanged()
        easyConn.setCarPlayInputRun(videoRun, quality: quality)
        log("声音输出：iPhone；未声明虚拟 CarPlay 音频接收能力。")
        updateKeepAlive(reason: "开始启动 CarPlay")
        pipPlaybackAllowed = true
        pictureInPicture.configure(enabled: true)
        updateLocalVideoRendering(reason: "启动 CarPlay")
        UIApplication.shared.isIdleTimerDisabled = UIApplication.shared.applicationState == .active; refreshButtons()
        receiver.onListening = { [weak self] port in
            guard let self, self.running else { return }
            var live = config; live.port = port; self.sameDevice.start(configuration: live, identity: identity)
        }
        receiver.start(configuration: config, identity: identity, expandFrames: carPlayExpandFrames,
                       instrumentVideoEnded: { [weak self, weak sender = easyConn] stream in
            sender?.endCarPlayThemeInput(run: videoRun, stream: stream)
            DispatchQueue.main.async { [weak self] in
                guard let self, self.themeVideoRun == videoRun else { return }
                self.themeCarPlaySessionID = nil
                self.lastVideoTime = 0
                self.dashboard.setShortcutsEnabled(self.carPlayEventsReady)
                self.routeGuidanceProjection.carPlayStateChanged()
            }
        }) { [weak sender = easyConn] data, resumed, stream in
            return sender?.enqueueCarPlay(data, resumesAfterLoss: resumed, run: videoRun, stream: stream) ?? false
        }
    }
    private func stopCarPlay(reason: String) {
        let wasConnected = running && lastVideoTime > 0
        shortcutChannelReady = false
        dashboard.setShortcutsEnabled(false)
        RuntimeDiagnostics.shared.record("CarPlay 停止：\(reason)")
        endBackgroundTask(); pictureInPicture.stop()
        running = false; carPlayControlConnected = false; musicPlayback = nil
        carPlayExpandFrames = nil
        themeVideoRun = nil
        themeCarPlaySessionID = nil
        routeGuidanceProjection.carPlayStateChanged()
        updateVideoFrameSampling()
        if wasConnected {
            DashCastAutomationAccess.buttonListener.cancelPlaybackResume()
        }
        updateKeepAlive(reason: "CarPlay 停止")
        receiver.onListening = nil; sameDevice.stop(); receiver.stop()
        easyConn.setCarPlayInputRun(nil, quality: settings.pictureQuality)
        displayedVideo = false; video.reset(); video.isHidden = true; dashboard.placeholder.isHidden = false; dashboard.expand.isEnabled = false
        leaveFullscreen(); UIApplication.shared.isIdleTimerDisabled = false
        showPlaceholderOnInstrument()
        refreshButtons(); log("CarPlay 已停止：\(reason)")
    }
    @objc private func toggleInstrument() {
        if instrumentState == .connected { return }
        if instrumentState != .disconnected {
            cancelInstrumentConnection(); return
        }
        if settings.canConnect { joinAndConnect(settings) } else { presentForm(.connect) }
    }
    private func connectInstrument(_ value: InstrumentSettings, invitationPort: UInt16 = 10930) {
        do {
            let value = try value.validated(requireInstrument: true)
            instrumentState = .connecting; refreshButtons()
            let request = instrumentRequest
            if running {
                easyConn.start(host: value.host, invitationPort: invitationPort, sourceSize: value.resolution, quality: value.pictureQuality)
                return
            }
            preparePlaceholder { [weak self] result in
                guard let self, self.instrumentRequest == request else { return }
                switch result {
                case .success(let frame):
                    self.easyConn.start(host: value.host, invitationPort: invitationPort, sourceSize: value.resolution,
                                       quality: value.pictureQuality, placeholder: self.running ? nil : frame)
                case .failure(let error):
                    self.log("未开启占位画面准备失败：\(error.localizedDescription)")
                    self.instrumentAttemptFailed()
                }
            }
        } catch { log("仪表连接失败：\(error.localizedDescription)"); instrumentAttemptFailed() }
    }
    /// 配置不完整时切换到设置标签；独立展示时仍可打开原设置表单。
    private func openSettings() {
        if let tabBarController,
           let settingsPage = tabBarController.viewControllers?.first(where: { $0.tabBarItem.tag == 2 }) {
            tabBarController.selectedViewController = settingsPage
        } else {
            presentForm(.settings)
        }
    }

    /// 设置标签复用当前会话配置，保存后即时应用保活等可动态更新的选项。
    func makeSettingsController() -> UIViewController {
        loadViewIfNeeded()
        let form = InstrumentSettingsViewController(settings: settings, purpose: .settings, embedded: true)
        form.settingsProvider = { [weak self] in self?.settings }
        form.onSaved = { [weak self] in self?.applySettings($0) }
        return DashCastSettingsPageViewController(form: form)
    }

    func beginSecondaryScreen(id: UUID, frame: CIImage, carPlay: EasyConnSender.SecondaryScreenCarPlay?,
                              completion: @escaping (Result<Void, Error>) -> Void) {
        easyConn.beginSecondaryScreen(id: id, frame: frame, quality: settings.pictureQuality, carPlay: carPlay, completion: completion)
        if placeholderFrame == nil { preparePlaceholder { _ in } }
    }

    /// 将副屏帧送入仪表发送端的有界入口。
    func secondaryScreenFrameSink(id: UUID) -> (CIImage) -> Bool {
        return { [weak sender = easyConn] image in
            return sender?.offerSecondaryScreenFrame(id: id, frame: image) ?? false
        }
    }

    func automationCycleSecondaryScreen() async throws -> String {
        return try await routeGuidanceProjection.cycle()
    }

    func endSecondaryScreen(ids: Set<UUID>) {
        guard !ids.isEmpty else { return }
        if let placeholderFrame {
            easyConn.endSecondaryScreen(ids: ids, placeholder: placeholderFrame)
            return
        }
        preparePlaceholder { [weak self] result in
            guard let self else { return }
            if case .failure(let error) = result { self.log("副屏结束后的占位帧准备失败：\(error.localizedDescription)") }
            self.easyConn.endSecondaryScreen(ids: ids, placeholder: try? result.get())
        }
    }

    /// 缓存单张压缩关键帧；绘图在主线程完成，H.264 编码不阻塞界面。
    private func preparePlaceholder(completion: @escaping (Result<CMSampleBuffer, Error>) -> Void) {
        let resolution = settings.resolution
        if placeholderResolution == resolution, let placeholderFrame { completion(.success(placeholderFrame)); return }
        guard let image = CarPlayPlaceholderView.image(width: resolution.dimensions.width, height: resolution.dimensions.height) else {
            completion(.failure(ConfigurationError("无法绘制占位画面"))); return
        }
        placeholderQueue.async { [weak self] in
            let result = Result { try PlaceholderVideoFrame.encode(image) }
            DispatchQueue.main.async {
                guard let self else { return }
                if case .success(let frame) = result { self.placeholderFrame = frame; self.placeholderResolution = resolution }
                completion(result)
            }
        }
    }
    /// 停止 CarPlay 后替换仪表旧画面；仅发送一张，后续拉取保持空包与心跳。
    private func showPlaceholderOnInstrument() {
        guard instrumentState != .disconnected else { return }
        let request = instrumentRequest
        preparePlaceholder { [weak self] result in
            guard let self, !self.running, self.instrumentRequest == request, self.instrumentState != .disconnected else { return }
            switch result {
            case .success(let frame):
                self.easyConn.enqueuePlaceholder(frame)
                self.log("已准备未开启 CarPlay 的仪表占位关键帧，等待仪表拉取。")
            case .failure(let error): self.log("占位画面编码失败：\(error.localizedDescription)")
            }
        }
    }
    private func presentForm(_ purpose: InstrumentSettingsViewController.Purpose) {
        let form = InstrumentSettingsViewController(settings: settings, purpose: purpose)
        form.settingsProvider = { [weak self] in self?.settings }
        form.onSaved = { [weak self] in self?.applySettings($0) }
        form.onConnect = { [weak self] in self?.joinAndConnect($0) }
        present(CarPlayNavigationController(rootViewController: form), animated: true)
    }
    private func applySettings(_ value: InstrumentSettings) {
        let previous = settings; settings = value
        if previous.resumePlaybackAfterButtonListening && !value.resumePlaybackAfterButtonListening {
            DashCastAutomationAccess.buttonListener.cancelPlaybackResume()
        }
        if (waitingForWiFi || discoveringInstrument) && (previous.host != value.host || previous.ssid != value.ssid || previous.password != value.password || previous.discoverInstrument != value.discoverInstrument) {
            cancelInstrumentConnection()
        }
        let keepAliveEvent: KeepAliveEvent = !previous.locationKeepAlive && value.locationKeepAlive ? .locationEnabledByUser : .stateChanged
        updateKeepAlive(reason: "保活设置更新", event: keepAliveEvent)
        if running { refreshButtons() }
        if running && (previous.carPlayPort != value.carPlayPort || previous.resolution != value.resolution || previous.rightHandDrive != value.rightHandDrive || previous.ssid != value.ssid || previous.password != value.password || previous.wifiChannel != value.wifiChannel || previous.squareCarPlay != value.squareCarPlay || previous.pictureQuality != value.pictureQuality || previous.carPlayWidthMillimeters != value.carPlayWidthMillimeters) {
            log("设置已保存，重新开启 CarPlay 后生效")
        }
    }
    /// 仪表连接、CarPlay、设置及前后台切换共用保活入口。
    private func updateKeepAlive(reason: String, event: KeepAliveEvent = .stateChanged) {
        keepAlive.update(settings: settings, instrumentActive: instrumentState != .disconnected,
                         carPlayRunning: running, event: event, reason: reason)
    }
    @objc private func scanInstrument() {
        guard instrumentState == .disconnected else { return }
        let scanner = EasyConnQRScanner()
        scanner.onResult = { [weak self] payload in
            guard let self else { return }
            do {
                let invitation = try EasyConnInvitation(payload: payload)
                let value = try self.settings.applying(invitation).save(requireInstrument: true)
                self.log(invitation.wifiChannel == nil ? "扫码已覆盖共用网络的 Wi-Fi 名称和密码；二维码未含信道，保留当前信道 \(value.wifiChannel)。" : "扫码已覆盖共用网络的 Wi-Fi 名称、密码和信道；未记录密码。")
                self.applySettings(value); self.joinAndConnect(value)
            } catch { self.log("扫码配置失败：\(error.localizedDescription)") }
        }
        present(CarPlayNavigationController(rootViewController: scanner), animated: true)
    }
    private func joinAndConnect(_ value: InstrumentSettings, automationOwned: Bool = false) {
        guard instrumentState == .disconnected, !instrumentOperation.isActive else { return }
        settings = value
        log("[连接网络诊断] 发起连接 app=\(UIApplication.shared.applicationState.rawValue) protectedData=\(UIApplication.shared.isProtectedDataAvailable) backgroundTimeRemaining=\(UIApplication.shared.backgroundTimeRemaining)；总期限 90 秒，最多三轮。")
        beginInstrumentBackgroundTask()
        instrumentOperation.start(automationOwned: automationOwned)
        // 不等待系统配置回调才开始网络监控，避免回调迟到阻塞整个流程。
        // 锁屏后台不反复申请加入 Wi-Fi，依靠真实网络就绪；前台只申请一次。
        if !running, UIApplication.shared.applicationState == .active {
            let lease = instrumentBackgroundLease
            InstrumentWiFiAccess.request(value) { [weak self] requested in
                guard let self, self.instrumentOperation.isActive, self.instrumentBackgroundLease == lease else { return }
                self.log(requested ? "系统已接受 Wi-Fi 配置；仍需等待实际网络及握手。" : "系统未接受 Wi-Fi 配置；继续检查真实网络，不重复弹出加入请求。")
            }
        } else { log("后台或 CarPlay 已运行：不请求系统加入 Wi-Fi，等待现有或系统自动接入的网络。") }
    }
    /// 每轮使用新的请求标记，迟到的发现、占位编码或系统回调不能启动旧连接。
    private func beginInstrumentRound(attempt: Int, remaining: TimeInterval) {
        let request = UUID(); instrumentRequest = request
        wifiWaiter?.cancel(); wifiWaiter = nil; stopInstrumentDiscovery()
        waitingForWiFi = true; instrumentState = .connecting; refreshButtons(); easyConn.stop()
        let value = settings
        let wait = min(20, remaining)
        let waiter = InstrumentWiFiWaiter(host: value.host, timeout: wait)
        waiter.onLog = { [weak self] message in
            guard let self else { return }
            self.log("\(message)；app=\(UIApplication.shared.applicationState.rawValue) protectedData=\(UIApplication.shared.isProtectedDataAvailable) backgroundTimeRemaining=\(UIApplication.shared.backgroundTimeRemaining)")
        }
        wifiWaiter = waiter
        log("第 \(attempt) 轮等待 Wi-Fi / IPv4，最多 \(Int(wait.rounded(.up))) 秒；可点击连接按钮取消。")
        waiter.start { [weak self] ready in
            guard let self, self.instrumentRequest == request, self.instrumentOperation.isActive else { return }
            self.wifiWaiter = nil; self.waitingForWiFi = false
            if ready {
                if value.host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { self.beginInstrumentDiscovery(value, request: request) }
                else {
                    self.log("Wi-Fi / IPv4 路径已就绪，按配置 IP 进行真实仪表邀请与握手。")
                    self.connectInstrument(value)
                }
            } else { self.retryInstrumentConnection("本轮 Wi-Fi 等待超时，尚未发送仪表邀请。") }
        }
    }
    private func retryInstrumentConnection(_ reason: String) {
        guard instrumentOperation.isActive else { return }
        instrumentRequest = UUID(); wifiWaiter?.cancel(); wifiWaiter = nil; stopInstrumentDiscovery()
        waitingForWiFi = true; instrumentState = .connecting; refreshButtons(); easyConn.stop()
        instrumentOperation.retry(after: InstrumentConnectionOperation.Failure.stopped(reason))
    }
    private func instrumentOperationFinished(_ result: Result<Void, Error>) {
        endInstrumentBackgroundTask()
        wifiWaiter?.cancel(); wifiWaiter = nil; stopInstrumentDiscovery(); waitingForWiFi = false
        switch result {
        case .success:
            log("[连接操作] 仪表视频通道已连接，连接等待结束。")
        case .failure(let error):
            instrumentRequest = UUID(); instrumentState = .disconnected; easyConn.stop()
            log("[连接操作] 结束：\(error.localizedDescription)")
        }
        refreshButtons()
    }
    /// 同一连接操作只申请一次有限后台额度，重试不会续租。
    private func beginInstrumentBackgroundTask() {
        endInstrumentBackgroundTask()
        let lease = UUID(); instrumentBackgroundLease = lease
        instrumentBackgroundTask = UIApplication.shared.beginBackgroundTask(withName: "InstrumentConnection") { [weak self] in
            guard let self, self.instrumentBackgroundLease == lease else { return }
            self.log("[连接操作] 系统后台时间到期，停止等待、发现和握手。")
            self.instrumentOperation.finish(.failure(InstrumentConnectionOperation.Failure.backgroundExpired))
            self.endInstrumentBackgroundTask()
        }
        log("[连接操作] 有限后台保护申请=\(instrumentBackgroundTask != .invalid)，系统剩余=\(UIApplication.shared.backgroundTimeRemaining)；不保证可运行满 90 秒。")
    }
    private func endInstrumentBackgroundTask() {
        instrumentBackgroundLease = UUID()
        guard instrumentBackgroundTask != .invalid else { return }
        let task = instrumentBackgroundTask; instrumentBackgroundTask = .invalid
        UIApplication.shared.endBackgroundTask(task)
    }
    /// 同时取消网络等待与后续编码/连接回调，避免取消后被旧请求再次连上。
    private func cancelInstrumentConnection(reason: String = "仪表连接或网络等待已取消。") {
        let wasConnected = instrumentState == .connected
        instrumentOperation.finish(.failure(InstrumentConnectionOperation.Failure.stopped("连接已取消或仪表已手动断开。")))
        instrumentRequest = UUID(); wifiWaiter?.cancel(); wifiWaiter = nil
        stopInstrumentDiscovery()
        waitingForWiFi = false; instrumentState = .disconnected
        refreshButtons(); easyConn.stop(); log(reason)
        stopCarPlayAfterInstrumentDisconnect(wasConnected: wasConnected)
    }
    /// 仅处理已连接仪表的断开；首次连接失败、取消等待和重复回调不停止独立运行的 CarPlay。
    private func stopCarPlayAfterInstrumentDisconnect(wasConnected: Bool) {
        guard wasConnected, settings.autoStopCarPlayOnDisconnect, running else { return }
        stopCarPlay(reason: "仪表已断开，按设置自动停止 CarPlay")
    }
    private func beginInstrumentDiscovery(_ value: InstrumentSettings, request: UUID) {
        discoveringInstrument = true; discoveryFinished = false; tryingDiscoveredEndpoint = false
        discoveredEndpoints = []
        let discovery = InstrumentDiscovery(); instrumentDiscovery = discovery
        discovery.onLog = { [weak self] in self?.log($0) }
        refreshButtons(); log("未配置仪表 IP，开始发现 _EasyConn._tcp 服务与系统 Wi-Fi 网关候选。")
        discovery.start(name: value.instrumentName, found: { [weak self] endpoint in
            guard let self, self.instrumentRequest == request, self.discoveringInstrument else { return }
            self.discoveredEndpoints.append(endpoint); self.tryNextDiscoveredEndpoint()
        }, finished: { [weak self] in
            guard let self, self.instrumentRequest == request, self.discoveringInstrument else { return }
            self.discoveryFinished = true; self.tryNextDiscoveredEndpoint()
        })
    }
    private func tryNextDiscoveredEndpoint() {
        guard discoveringInstrument, !tryingDiscoveredEndpoint else { return }
        if !discoveredEndpoints.isEmpty {
            let endpoint = discoveredEndpoints.removeFirst()
            tryingDiscoveredEndpoint = true
            var value = settings; value.host = endpoint.host
            log("尝试 \(endpoint.source)：\(endpoint.host):\(endpoint.port)；未通过握手前不保存为仪表地址。")
            connectInstrument(value, invitationPort: endpoint.port)
        } else if discoveryFinished {
            retryInstrumentConnection("本轮仪表发现结束，尚未找到可完成握手的候选地址。")
        } else {
            instrumentState = .connecting; refreshButtons()
        }
    }
    private func instrumentAttemptFailed() {
        if discoveringInstrument {
            tryingDiscoveredEndpoint = false; tryNextDiscoveredEndpoint()
        } else { retryInstrumentConnection("本轮仪表连接准备失败。") }
    }
    private func stopInstrumentDiscovery() {
        instrumentDiscovery?.cancel(); instrumentDiscovery = nil
        discoveredEndpoints = []; discoveringInstrument = false; discoveryFinished = false; tryingDiscoveredEndpoint = false
    }
    private func log(_ message: String) {
        DiagnosticFileLog.shared.append("[应用] " + message)
    }
    private func showMessage(_ message: String) {
        let alert = UIAlertController(title: nil, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "好", style: .default)); present(alert, animated: true)
    }
    private func attachInlineVideo() {
        video.translatesAutoresizingMaskIntoConstraints = false; dashboard.preview.addSubview(video); video.isHidden = !displayedVideo
        inlineConstraints = [video.leadingAnchor.constraint(equalTo: dashboard.preview.leadingAnchor), video.trailingAnchor.constraint(equalTo: dashboard.preview.trailingAnchor),
            video.topAnchor.constraint(equalTo: dashboard.preview.topAnchor), video.bottomAnchor.constraint(equalTo: dashboard.preview.bottomAnchor)]
        NSLayoutConstraint.activate(inlineConstraints)
        dashboard.preview.bringSubviewToFront(dashboard.pictureInPicture)
    }
    @objc private func togglePictureInPicture() {
        guard running, displayedVideo else { return }
        if pictureInPicture.isActive || pictureInPicture.isStarting {
            pictureInPicture.returnToInline { [weak self] in self?.refreshButtons() }
        } else if !pictureInPicture.startManually() {
            log("当前无法开启画中画，请等待 CarPlay 画面正常显示后重试。")
        }
    }
    @objc private func showFullscreen() {
        guard displayedVideo, fullscreen == nil else { return }
        if pictureInPicture.isActive || pictureInPicture.isStarting {
            pictureInPicture.returnToInline { [weak self] in self?.showFullscreen() }
            return
        }
        NSLayoutConstraint.deactivate(inlineConstraints); video.removeFromSuperview()
        let controller = CarPlayFullscreenViewController(surface: video)
        controller.onReturn = { [weak self] in
            guard let self else { return }; self.fullscreen = nil; self.attachInlineVideo()
            self.setNeedsUpdateOfSupportedInterfaceOrientations()
            #if !targetEnvironment(macCatalyst)
            self.view.window?.windowScene?.requestGeometryUpdate(.iOS(interfaceOrientations: .portrait)) { [weak self] _ in self?.log("系统暂未切回竖屏，请检查旋转设置。") }
            #endif
        }
        fullscreen = controller; present(controller, animated: true)
    }
    private func leaveFullscreen() { fullscreen?.returnToDashboard() }
    /// 前台或已获准的手动画中画才向显示层提交帧；仪表转码不依赖本机预览。
    private func updateLocalVideoRendering(reason: String, backgroundTransition: Bool = false) {
        if backgroundTransition { previewLeavingForeground = true }
        let appState = UIApplication.shared.applicationState
        let pip = pictureInPicture.isActive || pictureInPicture.isStarting
        let allowed = pipPlaybackAllowed && ((!previewLeavingForeground && appState == .active) || pip)
        guard localPreviewAllowed != allowed else { return }
        localPreviewAllowed = allowed
        if allowed { video.resumeRendering() } else { video.suspendRendering() }
        RuntimeDiagnostics.shared.record("本机预览执行策略：\(reason) app=\(appState.rawValue) PiP=\(pip) 允许渲染=\(allowed)；仪表视频独立转码，Core Image 使用软件渲染。")
    }
    @objc private func prepareForBackground() {
        UIApplication.shared.isIdleTimerDisabled = false
        updateLocalVideoRendering(reason: "离开前台", backgroundTransition: true)
        updateKeepAlive(reason: "离开前台", event: .leavingForeground)
        guard running else { return }
        RuntimeDiagnostics.shared.record("准备离开前台 app=\(UIApplication.shared.applicationState.rawValue)，保留投屏会话")
        if pictureInPicture.isActive { endBackgroundTask(); return }
        guard backgroundTask == .invalid else { return }
        backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "CarPlayTransition") { [weak self] in
            guard let self else { return }; self.endBackgroundTask()
            RuntimeDiagnostics.shared.record("有限后台任务到期，PiP=\(self.pictureInPicture.isActive)")
            if !self.pictureInPicture.isActive {
                self.log("有限后台时间已结束，画中画未接管；锁屏连接可能中断；断开后请手动开启 CarPlay。")
            }
        }
    }
    private func endBackgroundTask() {
        guard backgroundTask != .invalid else { return }
        let task = backgroundTask; backgroundTask = .invalid; UIApplication.shared.endBackgroundTask(task)
    }
    @objc private func enteredBackground() {
        recordHealth(); guard running else { return }
        // 后台不自动开启 PiP；已经手动开启的会话继续使用真实视频。
        prepareForBackground(); log("进入后台，保留 CarPlay 与仪表连接；持续运行受 iOS 限制。")
    }
    /// 冷启动读取失败后，每次明确启动操作都重试，避免长期使用缺少密码的内存配置。
    private func reloadSavedCredentialsIfNeeded(reason: String) throws {
        guard !settings.passwordIsKnown else { return }
        do {
            settings = try InstrumentSettings.load()
            log("Wi-Fi 凭据重试：\(reason)，已保存凭据=\(settings.passwordIsKnown)，受保护数据可用=\(UIApplication.shared.isProtectedDataAvailable)；不记录密码。")
        } catch {
            let message = WiFiCredentials.readFailureDescription(error)
            log("Wi-Fi 凭据重试失败：\(reason)，受保护数据可用=\(UIApplication.shared.isProtectedDataAvailable)；" + message)
            throw ConfigurationError(message)
        }
    }
    @objc private func becameActive() {
        previewLeavingForeground = false
        do { try reloadSavedCredentialsIfNeeded(reason: "恢复前台") }
        catch { /* 原因已写入日志，不弹出重新输入密码提示。 */ }
        loadIdentityIfNeeded()
        endBackgroundTask(); pictureInPicture.resumeInForeground()
        updateKeepAlive(reason: "进入前台", event: .enteredForeground)
        if running {
            UIApplication.shared.isIdleTimerDisabled = true
            updateLocalVideoRendering(reason: "恢复前台")
            receiver.requestKeyframe()
        }
        refreshButtons(); recordHealth()
    }
    /// 会话断开后保持停止状态，由用户手动重新开启。
    private func sessionFailed(_ reason: String) {
        guard running else { return }
        stopCarPlay(reason: reason)
        log("会话已断开，请手动点击开启 CarPlay；返回前台不会自动重启。")
    }
    private func recordHealth() {
        guard running else { return }
        let age = lastVideoTime == 0 ? -1 : ProcessInfo.processInfo.systemUptime - lastVideoTime
        RuntimeDiagnostics.shared.record(String(format: "运行检查 app=%d PiP=%@ 挂起=%@ 收帧=%llu 视频年龄=%.1fs 热状态=%d",
            UIApplication.shared.applicationState.rawValue, String(pictureInPicture.isActive), String(pictureInPicture.isSuspended), videoCount, age,
            ProcessInfo.processInfo.thermalState.rawValue) + " " + easyConn.healthSummary() + " " + PlaybackAudioSession.shared.diagnosticSummary() + " " + keepAlive.diagnosticSummary)
    }

    @discardableResult
    private func updateVideoFrameSampling() -> Bool {
        let logging = running && DiagnosticFileLog.shared.isEnabled
        VideoFrameDiagnostics.shared.setSamplingEnabled(logging, measureIngress: logging)
        return logging
    }

    /// 将视频分段和收流诊断写入文件日志。
    private func recordVideoFrameDiagnostics() {
        guard updateVideoFrameSampling(), let sample = VideoFrameDiagnostics.shared.sample() else { return }
        let message = sample.ingress.map { sample.logMessage + " | " + $0.logMessage } ?? sample.logMessage
        RuntimeDiagnostics.shared.record(message)
    }
    @objc private func audioRouteChanged(_ note: Notification) {
        let reason = (note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? NSNumber)?.uintValue ?? 0
        let previous = (note.userInfo?[AVAudioSessionRouteChangePreviousRouteKey] as? AVAudioSessionRouteDescription)?.outputs.map { $0.portType.rawValue }.joined(separator: ",") ?? "未知"
        let observed = ProcessInfo.processInfo.systemUptime
        // 通知线程只读取通知载荷；currentRoute 等系统查询推迟到音频通知返回以后。
        DispatchQueue.main.async { [weak self] in self?.logAudioRoute("路由变化（异步处理） 源uptime=\(observed) reason=\(reason)，之前=\(previous)") }
    }
    @objc private func audioInterruption(_ note: Notification) {
        let type = (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? NSNumber)?.uintValue ?? 0
        let suspended = (note.userInfo?[AVAudioSessionInterruptionWasSuspendedKey] as? NSNumber)?.boolValue ?? false
        let observed = ProcessInfo.processInfo.systemUptime
        DispatchQueue.main.async { [weak self] in self?.logAudioRoute("系统音频中断 源uptime=\(observed) type=\(type) suspended=\(suspended)") }
    }
    private func logAudioRoute(_ event: String) {
        PlaybackAudioSession.inspectionQueue.async {
            let session = AVAudioSession.sharedInstance()
            RuntimeDiagnostics.shared.record("\(event) uptime=\(ProcessInfo.processInfo.systemUptime) 输出=\(session.currentRoute.outputs.map { $0.portType.rawValue }.joined(separator: ",")) category=\(session.category.rawValue) mode=\(session.mode.rawValue) \(PlaybackAudioSession.shared.diagnosticSummary())")
        }
    }
}

/// 自动化和所有前台场景共享会话；查询不会创建控制器。
@MainActor
enum DashCastAutomationAccess {
    static let session = DashCastAutomation(makeController: { ReceiverViewController() })

    /// 设置和快捷指令共享同一轮按键监听。
    static let buttonListener: CarPlayButtonListener = {
        let listener = CarPlayButtonListener()
        listener.onCarPlayRequest = { title, commands in
            let activeSession = DashCastAutomationAccess.session
            guard activeSession.carPlayState != .stopped else { return false }
            return activeSession.controllerForDisplay().requestCarPlayEvents(commands, title: title)
        }
        listener.onButtonFeedback = { button in
            let activeSession = DashCastAutomationAccess.session
            guard activeSession.carPlayState == .running else { return }
            activeSession.controllerForDisplay().setInstrumentButtonFeedback(button)
        }
        return listener
    }()

    /// 只向现有会话提交操作，避免静音测试或快捷指令触发自动连接。
    static func requestCarPlayShortcut(_ shortcut: CarPlayShortcut) -> Bool {
        guard session.carPlayState != .stopped else { return false }
        return session.controllerForDisplay().requestCarPlayShortcut(shortcut)
    }

    static var activeThemeIDForButtons: String? {
        guard session.projectionState == .connected else { return nil }
        return session.controllerForDisplay().routeGuidanceProjection.activeThemeManifestID
    }

    static func requestThemeButton(_ key: String, themeID: String, source: String, gesture: String? = nil) -> Bool {
        guard activeThemeIDForButtons == themeID else { return false }
        return session.controllerForDisplay().routeGuidanceProjection
            .receiveButton(key, themeID: themeID, source: source, gesture: gesture)
    }

    /// 按键只切换当前仪表会话的视频源。
    static func requestSecondaryScreenCycle(completion: @escaping (Result<String, Error>) -> Void) -> Bool {
        guard session.projectionState == .connected else { return false }
        let controller = session.controllerForDisplay()
        Task {
            do { completion(.success(try await controller.automationCycleSecondaryScreen())) }
            catch { completion(.failure(error)) }
        }
        return true
    }
}
