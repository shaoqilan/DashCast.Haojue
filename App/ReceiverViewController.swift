import UIKit
import AVFoundation
import MediaPlayer

/// 本机 CarPlay 与仪表 H.264 投屏控制台，不提供外部接收或 iPad 发送模式。
final class ReceiverViewController: UIViewController, DashCastAutomationTarget {
    /// 每个应用进程只消费一次启动动作，恢复前台或重新展示首页均不重试。
    private static var handledAppLaunch = false
    private let receiver = NativeReceiver()
    private let sameDevice = SameDeviceProbe()
    private let easyConn = EasyConnSender()
    private let weatherService = InstrumentWeatherService()
    private let pictureInPicture = CarPlayPictureInPicture()
    private let video = H264Surface()
    private let dashboard = CarPlayDashboardView()
    private let backgroundExperiment = CarPlayBackgroundExperiment()
    private let silentKeepAlive = SilentAudioKeepAlive()
    private let mediaCommandMonitor = MediaCommandLogMonitor()
    private var musicPlayback: CarPlayMusicControl.Playback?
    private var settings = InstrumentSettings.empty
    private var identity: AccessoryIdentity?
    private var previewLeavingForeground = false
    private var localPreviewAllowed: Bool?
    private var instrumentOutputPreviewAllowed = false
    private var pipPlaybackAllowed = true
    private var running = false, displayedVideo = false
    private var carPlayControlConnected = false
    private var instrumentState = EasyConnSender.ConnectionState.disconnected
    private var lastVideoTime = TimeInterval(0)
    private var videoCount: UInt64 = 0
    private var healthTimer: DispatchSourceTimer?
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
        updateSilentAudioKeepAlive(reason: "首页显示")
        guard !Self.handledAppLaunch else { return }
        Self.handledAppLaunch = true
        guard settings.autoConnectInstrument, instrumentState == .disconnected else { return }
        guard settings.canConnect else { log("启动自动连接已跳过：请先保存完整的仪表网络配置。"); return }
        log("应用首次打开，按设置自动连接仪表。")
        joinAndConnect(settings)
    }
    override func viewDidLoad() {
        super.viewDidLoad(); attachInlineVideo(); wireControls(); wireSessions(); backgroundExperiment.stop()
        updateLocalVideoRendering(reason: "控制台初始化")
        do { settings = try InstrumentSettings.load() }
        catch { settings = InstrumentSettings.preferences(); log(WiFiCredentials.readFailureDescription(error)) }
        updateSilentAudioKeepAlive(reason: "加载应用配置")
        loadIdentityIfNeeded()
        refreshButtons()
        RuntimeDiagnostics.shared.record("应用启动 pid=\(ProcessInfo.processInfo.processIdentifier)，构建=\(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") ?? "未知")")
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + 15, repeating: 15); timer.setEventHandler { [weak self] in self?.recordHealth() }
        healthTimer = timer; timer.resume()
        NotificationCenter.default.addObserver(self, selector: #selector(prepareForBackground), name: UIApplication.willResignActiveNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(enteredBackground), name: UIApplication.didEnterBackgroundNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(becameActive), name: UIApplication.didBecomeActiveNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(audioRouteChanged(_:)), name: AVAudioSession.routeChangeNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(audioInterruption(_:)), name: AVAudioSession.interruptionNotification, object: nil)
        log("控制台就绪：本机 CarPlay 和仪表 H.264 视频。")
        mediaCommandMonitor.start()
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
        dashboard.instrumentOutputExpand.addTarget(self, action: #selector(showInstrumentOutputFullscreen), for: .touchUpInside)
        let outputTap = UITapGestureRecognizer(target: self, action: #selector(showInstrumentOutputFullscreen))
        dashboard.instrumentOutputContainer.addGestureRecognizer(outputTap)
        dashboard.start.addTarget(self, action: #selector(toggleCarPlay), for: .touchUpInside)
        dashboard.instrument.addTarget(self, action: #selector(toggleInstrument), for: .touchUpInside)
        dashboard.scan.addTarget(self, action: #selector(scanInstrument), for: .touchUpInside)
        dashboard.settings.addTarget(self, action: #selector(openSettings), for: .touchUpInside)
        dashboard.more.addTarget(self, action: #selector(moreApplications), for: .touchUpInside)
        dashboard.expand.addTarget(self, action: #selector(showFullscreen), for: .touchUpInside)
        dashboard.pictureInPicture.addTarget(self, action: #selector(togglePictureInPicture), for: .touchUpInside)
        let tap = UITapGestureRecognizer(target: self, action: #selector(showFullscreen))
        tap.cancelsTouchesInView = true; tap.delaysTouchesBegan = true; video.addGestureRecognizer(tap)
    }
    private func wireSessions() {
        easyConn.onOutputPreview = { [weak self] bytes in
            guard let self else { return }
            guard let bytes else {
                self.dashboard.instrumentOutputPreview.reset()
                self.dashboard.setInstrumentOutputPreviewSize(nil)
                return
            }
            guard self.instrumentOutputPreviewAllowed else { return }
            do {
                if try self.dashboard.instrumentOutputPreview.enqueue(accessUnit: bytes) {
                    self.dashboard.setInstrumentOutputPreviewSize(self.dashboard.instrumentOutputPreview.videoSize)
                }
            } catch {
                self.dashboard.instrumentOutputPreview.reset()
                self.dashboard.setInstrumentOutputPreviewSize(nil)
                self.log("仪表输出预览解码失败：\(error.localizedDescription)；仪表发送继续。")
                self.easyConn.requestOutputPreviewKeyframe()
            }
        }
        dashboard.instrumentOutputPreview.onLog = { [weak self] in self?.log("[仪表输出预览] " + $0) }
        dashboard.instrumentOutputPreview.onNeedsKeyframe = { [weak self] in self?.easyConn.requestOutputPreviewKeyframe() }
        receiver.onLog = { [weak self] in self?.log($0) }
        receiver.onFailure = { [weak self] in self?.sessionFailed($0) }
        receiver.onControlConnected = { [weak self] in
            guard let self, self.running else { return }
            self.carPlayControlConnected = true
            self.sameDevice.didConnectControl()
        }
        backgroundExperiment.onLog = { RuntimeDiagnostics.shared.record("[后台实验] " + $0) }
        silentKeepAlive.onRunningChanged = { [weak self] running in
            self?.dashboard.setSilentKeepAliveRunning(running)
        }
        mediaCommandMonitor.context = { [weak self] in
            guard let self else { return "控制台已释放" }
            return "CarPlay=\(self.running) 音乐状态=\(self.musicPlayback?.title ?? "未知") \(self.silentKeepAlive.diagnosticSummary)"
        }
        silentKeepAlive.onLog = { [weak self] message in
            RuntimeDiagnostics.shared.record("[静音保活] " + message)
            self?.mediaCommandMonitor.recordContext(reason: "静音播放器状态更新")
        }
        sameDevice.onPlayback = { [weak self] state in
            guard let self else { return }
            self.musicPlayback = state
            self.mediaCommandMonitor.recordContext(reason: "CarPlay 音乐状态更新")
            self.refreshButtons()
        }
        receiver.onVehicleUIRequested = { [weak self] in self?.leaveFullscreen() }
        receiver.onVideo = { [weak self] bytes in
            guard let self, self.running else { return }
            do {
                self.updateLocalVideoRendering(reason: "收到视频")
                guard try self.video.enqueue(accessUnit: bytes) else { return }
                let needsButtonRefresh = !self.displayedVideo
                self.displayedVideo = true; self.video.isHidden = false; self.dashboard.placeholder.isHidden = true
                self.pictureInPicture.videoArrived()
                if needsButtonRefresh { self.refreshButtons() }
            } catch { self.log("视频显示失败：\(error.localizedDescription)") }
        }
        video.onLog = { [weak self] in self?.log($0) }
        video.onNeedsKeyframe = { [weak self] in self?.receiver.requestKeyframe() }
        video.onSampleBuffer = { [weak self] sample, keyframe in
            guard let self, self.running else { return }
            self.lastVideoTime = ProcessInfo.processInfo.systemUptime; self.videoCount &+= 1
            self.easyConn.enqueue(sample, keyframe: keyframe)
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
        weatherService.onLog = { [weak self] in self?.log($0) }
        easyConn.onWeatherRequest = { [weak self] completion in
            guard let self else { completion(.failure(EasyConnWire.Failure.invalid("天气服务已释放"))); return }
            self.weatherService.fetch(cacheDuration: TimeInterval(self.settings.weatherCacheMinutes * 60), completion: completion)
        }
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
            if state == .disconnected { self.stopCarPlayAfterInstrumentDisconnect(wasConnected: wasConnected) }
            if state == .connected, !wasConnected, self.settings.autoStartCarPlay, !self.running {
                self.log("仪表连接成功，按设置自动开启 CarPlay。")
                self.startCarPlay()
            }
            if state == .connected { self.instrumentOperation.finish(.success(())) }
        }
    }
    private func refreshButtons() {
        dashboard.setSilentKeepAliveRunning(silentKeepAlive.isRunning)
        dashboard.start.configuration?.title = running ? "停止CarPlay" : "开启CarPlay"
        let normalColor = UIColor(red: 0.13, green: 0.20, blue: 0.24, alpha: 1)
        dashboard.start.configuration?.baseForegroundColor = running ? .systemRed : normalColor
        dashboard.start.isEnabled = running || identity != nil
        dashboard.instrument.configuration?.title = instrumentState == .connected ? "断开仪表"
            : instrumentState == .connecting ? (waitingForWiFi ? "等待 Wi-Fi · 取消" : discoveringInstrument && !tryingDiscoveredEndpoint ? "发现仪表 · 取消" : "连接中 · 取消") : "连接仪表"
        dashboard.instrument.configuration?.baseForegroundColor = instrumentState == .connected ? .systemRed
            : instrumentState == .connecting ? .systemBlue : normalColor
        dashboard.scan.isEnabled = instrumentState == .disconnected
        let pipOpen = pictureInPicture.isActive || pictureInPicture.isStarting
        // 暂时隐藏入口，保留手动画中画和全屏实现；点视频仍可全屏。
        dashboard.expand.isHidden = true
        dashboard.pictureInPicture.isHidden = true
        dashboard.pictureInPicture.setImage(UIImage(systemName: pipOpen ? "pip.exit" : "pip.enter"), for: .normal)
        dashboard.pictureInPicture.accessibilityLabel = pipOpen ? "关闭画中画" : "开启画中画"
        backgroundExperiment.update(phase: running ? (displayedVideo ? "正在投屏" : "正在连接 CarPlay") : "CarPlay 已停止",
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
        if instrumentState == .connected { return .connected }
        try await instrumentOperation.waitForConnection { [self] in
            try reloadSavedCredentialsIfNeeded(reason: "快捷指令连接仪表")
            guard settings.canConnect else { throw ConfigurationError("请先保存仪表网络配置及 IP，或启用仪表发现。") }
            joinAndConnect(settings, automationOwned: true)
        }
        return .connected
    }
    func automationDisconnectInstrument() {
        cancelInstrumentConnection()
    }
    @objc private func toggleCarPlay() {
        if running { stopCarPlay(reason: "用户停止 CarPlay") } else { startCarPlay() }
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
        config.width = value.resolution.dimensions.width
        config.height = value.resolution.dimensions.height
        try config.validate()
        logAudioRoute("CarPlay 启动")
        log("CarPlay 与仪表共用设置中的网络配置，信道=\(network.channel)；手机需连接该 Wi-Fi，不自动读取或覆盖当前 SSID。")
        log("CarPlay 配置的控制端口：\(config.port)；实际监听端口以监听就绪日志为准。")
        log("请求 CarPlay 分辨率：\(value.resolution.title)；实际视频尺寸以收到的码流为准。")
        running = true; carPlayControlConnected = false; musicPlayback = nil
        easyConn.resetVideo()
        log("声音输出：iPhone；未声明虚拟 CarPlay 音频接收能力。")
        updateKeepAlive(previous: nil)
        displayedVideo = false; lastVideoTime = 0
        pipPlaybackAllowed = true
        pictureInPicture.configure(enabled: true)
        updateLocalVideoRendering(reason: "启动 CarPlay")
        UIApplication.shared.isIdleTimerDisabled = UIApplication.shared.applicationState == .active; refreshButtons()
        receiver.onListening = { [weak self] port in
            guard let self, self.running else { return }
            var live = config; live.port = port; self.sameDevice.start(configuration: live, identity: identity)
        }
        receiver.start(configuration: config, identity: identity)
    }
    private func stopCarPlay(reason: String) {
        RuntimeDiagnostics.shared.record("CarPlay 停止：\(reason)")
        endBackgroundTask(); pictureInPicture.stop()
        running = false; carPlayControlConnected = false; musicPlayback = nil
        backgroundExperiment.stop()
        updateSilentAudioKeepAlive(reason: "CarPlay 停止")
        receiver.onListening = nil; sameDevice.stop(); receiver.stop(); easyConn.resetVideo()
        displayedVideo = false; video.reset(); video.isHidden = true; dashboard.placeholder.isHidden = false; dashboard.expand.isHidden = true
        leaveFullscreen(); UIApplication.shared.isIdleTimerDisabled = false
        showPlaceholderOnInstrument()
        refreshButtons(); log("CarPlay 已停止：\(reason)")
    }
    @objc private func toggleInstrument() {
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
            if running { easyConn.start(host: value.host, invitationPort: invitationPort, sourceWidth: value.resolution.dimensions.width, sourceHeight: value.resolution.dimensions.height, experiment: value.videoExperiment); return }
            preparePlaceholder { [weak self] result in
                guard let self, self.instrumentRequest == request else { return }
                switch result {
                case .success(let frame):
                    if !self.running { self.easyConn.enqueuePlaceholder(frame) }
                    self.easyConn.start(host: value.host, invitationPort: invitationPort, sourceWidth: value.resolution.dimensions.width, sourceHeight: value.resolution.dimensions.height, experiment: value.videoExperiment)
                case .failure(let error):
                    self.log("未开启占位画面准备失败：\(error.localizedDescription)")
                    self.instrumentAttemptFailed()
                }
            }
        } catch { log("仪表连接失败：\(error.localizedDescription)"); instrumentAttemptFailed() }
    }
    @objc private func openSettings() { presentForm(.settings) }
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
        form.onSaved = { [weak self] in self?.applySettings($0) }
        form.onConnect = { [weak self] in self?.joinAndConnect($0) }
        present(CarPlayNavigationController(rootViewController: form), animated: true)
    }
    private func applySettings(_ value: InstrumentSettings) {
        let previous = settings; settings = value
        if previous.videoExperiment != value.videoExperiment {
            log("画质实验已保存，重新连接仪表后生效：\(value.videoExperiment.summary)")
        }
        if (waitingForWiFi || discoveringInstrument) && (previous.host != value.host || previous.ssid != value.ssid || previous.password != value.password || previous.discoverInstrument != value.discoverInstrument) {
            cancelInstrumentConnection()
        }
        updateKeepAlive(previous: previous)
        if running && (previous.carPlayPort != value.carPlayPort || previous.resolution != value.resolution || previous.rightHandDrive != value.rightHandDrive || previous.ssid != value.ssid || previous.password != value.password || previous.wifiChannel != value.wifiChannel || previous.squareCarPlay != value.squareCarPlay) {
            log("设置已保存，重新开启 CarPlay 后生效")
        }
    }
    /// 保存设置后即时切换已开启会话的保活方案；关闭状态不会创建活动或蓝牙管理器。
    private func updateKeepAlive(previous: InstrumentSettings?) {
        updateSilentAudioKeepAlive(reason: "保活设置或会话更新")
        guard running else { return }
        if settings.liveActivityKeepAlive {
            if previous?.liveActivityKeepAlive != true { backgroundExperiment.start() }
        } else if previous == nil || previous?.liveActivityKeepAlive == true { backgroundExperiment.stop() }
        RuntimeDiagnostics.shared.record("后台配置：允许连接=\(settings.allowsBackgroundConnection) 实时活动BLE=\(settings.liveActivityKeepAlive) 静音音频=\(settings.silentAudioKeepAlive) 常驻静音=\(settings.residentSilentAudioKeepAlive)")
        refreshButtons()
    }
    /// 前台可预启动常驻静音；后台只保留已启动播放器，常驻模式不自动开启 CarPlay。
    private func updateSilentAudioKeepAlive(reason: String) {
        guard settings.shouldRunSilentAudio(carPlayRunning: running) else {
            silentKeepAlive.stop()
            return
        }
        if running || UIApplication.shared.applicationState == .active {
            silentKeepAlive.start()
        } else {
            silentKeepAlive.resumeIfNeeded(reason: "常驻静音状态检查")
        }
        log("静音生命周期：\(reason)，CarPlay=\(running) 常驻=\(settings.residentSilentAudioKeepAlive)；\(silentKeepAlive.diagnosticSummary)")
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
    private func cancelInstrumentConnection() {
        let wasConnected = instrumentState == .connected
        instrumentOperation.finish(.failure(InstrumentConnectionOperation.Failure.stopped("连接已取消或仪表已手动断开。")))
        instrumentRequest = UUID(); wifiWaiter?.cancel(); wifiWaiter = nil
        stopInstrumentDiscovery()
        waitingForWiFi = false; instrumentState = .disconnected
        refreshButtons(); easyConn.stop(); log("仪表连接或网络等待已取消。")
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
    @objc private func moreApplications() {
        let menu = UIAlertController(title: "更多功能", message: nil, preferredStyle: .actionSheet)
        menu.addAction(UIAlertAction(title: "亿连音乐测试", style: .default) { [weak self] _ in
            self?.dismiss(animated: true) { self?.showInstrumentMusicTest() }
        })
        menu.addAction(UIAlertAction(title: "重置 App", style: .destructive) { [weak self] _ in
            self?.dismiss(animated: true) { self?.confirmAppReset() }
        })
        menu.addAction(UIAlertAction(title: "取消", style: .cancel))
        if let popover = menu.popoverPresentationController {
            popover.sourceView = dashboard.more; popover.sourceRect = dashboard.more.bounds
        }
        present(menu, animated: true)
    }
    /// 用户确认后恢复默认配置，保留 Identity 证书、日志及系统授权。
    private func confirmAppReset() {
        let alert = UIAlertController(title: "重置 App？",
            message: "将停止 CarPlay、断开仪表，并清除全部设置、Wi-Fi 密码、配对及最近连接记录。文件目录中的证书和日志会保留，系统权限不变。",
            preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        alert.addAction(UIAlertAction(title: "重置", style: .destructive) { [weak self] _ in self?.resetAppPreferences() })
        present(alert, animated: true)
    }
    private func resetAppPreferences() {
        Self.handledAppLaunch = true
        cancelInstrumentConnection()
        stopCarPlay(reason: "重置 App")
        weatherService.reset()
        silentKeepAlive.stop()
        placeholderFrame = nil; placeholderResolution = nil
        do {
            try AppPreferencesReset.perform()
            settings = InstrumentSettings.preferences()
            NotificationCenter.default.post(name: InstrumentSettings.resolutionChanged, object: nil)
            refreshButtons()
            log("App 设置已重置；未修改文件目录中的证书和日志。")
            showMessage("已恢复默认设置，证书文件已保留。")
        } catch {
            settings = InstrumentSettings.preferences()
            refreshButtons()
            log("App 重置未完成：\(error.localizedDescription)；连接已停止，请解锁后重试。")
            showMessage("重置未完成，请解锁后重试。证书文件未修改。")
        }
    }
    /// 仅验证仪表音乐页面的元数据接收，不建立播放器。
    private func showInstrumentMusicTest() {
        guard instrumentState == .connected else { showMessage("请先连接仪表，再进行音乐信息测试。"); return }
        let menu = UIAlertController(title: "亿连音乐测试", message: "发送固定测试歌名与播放状态，不播放声音。请在仪表上打开音乐页面查看；发送与应答详情会写入日志。", preferredStyle: .actionSheet)
        for (title, status) in [("发送播放状态", 1), ("发送暂停状态", 2), ("发送停止状态", 3)] {
            menu.addAction(UIAlertAction(title: title, style: .default) { [weak self] _ in
                self?.dismiss(animated: true) {
                    self?.easyConn.sendMusicTest(status: status) { [weak self] result in
                        switch result {
                        case .success: self?.showMessage("测试歌曲信息已写入连接。请查看仪表音乐页面；仪表应答会记录到日志。")
                        case .failure(let error): self?.showMessage(error.localizedDescription)
                        }
                    }
                }
            })
        }
        menu.addAction(UIAlertAction(title: "取消", style: .cancel))
        if let popover = menu.popoverPresentationController {
            popover.sourceView = dashboard.more; popover.sourceRect = dashboard.more.bounds
        }
        present(menu, animated: true)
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
        NSLayoutConstraint.activate(inlineConstraints); dashboard.preview.bringSubviewToFront(dashboard.expand)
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
        // 行内单击用于展开；全屏中移除展开手势，保留真实 CarPlay 触控。
        video.gestureRecognizers?.forEach { $0.isEnabled = false }
        let controller = CarPlayFullscreenViewController(surface: video)
        controller.onReturn = { [weak self] in
            guard let self else { return }; self.fullscreen = nil; self.attachInlineVideo()
            self.video.gestureRecognizers?.forEach { $0.isEnabled = true }
            self.setNeedsUpdateOfSupportedInterfaceOrientations()
            #if !targetEnvironment(macCatalyst)
            self.view.window?.windowScene?.requestGeometryUpdate(.iOS(interfaceOrientations: .portrait)) { [weak self] _ in self?.log("系统暂未切回竖屏，请检查旋转设置。") }
            #endif
        }
        fullscreen = controller; present(controller, animated: true)
    }
    /// 复用仪表输出显示层横屏查看；该预览不向 CarPlay 转发触摸。
    @objc private func showInstrumentOutputFullscreen() {
        guard dashboard.instrumentOutputPreview.videoSize != nil, fullscreen == nil, presentedViewController == nil else { return }
        dashboard.detachInstrumentOutputPreview()
        let controller = CarPlayFullscreenViewController(surface: dashboard.instrumentOutputPreview)
        controller.onReturn = { [weak self] in
            guard let self else { return }
            self.fullscreen = nil
            self.dashboard.attachInstrumentOutputPreview()
            self.setNeedsUpdateOfSupportedInterfaceOrientations()
            #if !targetEnvironment(macCatalyst)
            self.view.window?.windowScene?.requestGeometryUpdate(.iOS(interfaceOrientations: .portrait)) { [weak self] in
                self?.log("退出仪表输出全屏后暂未切回竖屏：\($0.localizedDescription)")
            }
            #endif
        }
        fullscreen = controller
        present(controller, animated: true)
    }

    private func leaveFullscreen() { fullscreen?.returnToDashboard() }
    /// 前台或已获准的手动画中画才向显示层提交帧；仪表转码不依赖本机预览。
    private func updateLocalVideoRendering(reason: String, backgroundTransition: Bool = false) {
        if backgroundTransition { previewLeavingForeground = true }
        let appState = UIApplication.shared.applicationState
        let outputAllowed = !previewLeavingForeground && appState == .active
        if instrumentOutputPreviewAllowed != outputAllowed {
            instrumentOutputPreviewAllowed = outputAllowed
            if outputAllowed { dashboard.instrumentOutputPreview.resumeRendering() }
            else { dashboard.instrumentOutputPreview.suspendRendering() }
            easyConn.setOutputPreviewEnabled(outputAllowed)
        }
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
        guard running && (settings.allowsBackgroundConnection || pictureInPicture.isActive || pictureInPicture.isStarting) else { return }
        silentKeepAlive.resumeIfNeeded(reason: "离开前台")
        RuntimeDiagnostics.shared.record("准备离开前台 app=\(UIApplication.shared.applicationState.rawValue)，允许后台连接=\(settings.allowsBackgroundConnection)")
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
        if settings.allowsBackgroundConnection || pictureInPicture.isActive || pictureInPicture.isStarting {
            // 后台不自动开启 PiP；已经手动开启的会话继续使用真实视频。
            prepareForBackground(); log("进入后台，保留 CarPlay 与仪表连接；持续运行受 iOS 限制。")
        } else { stopCarPlay(reason: "未开启后台保持连接") }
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
        updateSilentAudioKeepAlive(reason: "进入前台")
        do { try reloadSavedCredentialsIfNeeded(reason: "恢复前台") }
        catch { /* 原因已写入日志，不弹出重新输入密码提示。 */ }
        loadIdentityIfNeeded()
        endBackgroundTask(); pictureInPicture.resumeInForeground()
        if running {
            UIApplication.shared.isIdleTimerDisabled = true
            silentKeepAlive.resumeIfNeeded(reason: "返回前台")
        }
        if running {
            updateLocalVideoRendering(reason: "恢复前台")
            receiver.requestKeyframe()
        }
        refreshButtons(); recordHealth()
    }
    /// 会话断开后保持停止状态，由用户手动重新开启。
    private func sessionFailed(_ reason: String) {
        stopCarPlay(reason: reason)
        log("会话已断开，请手动点击开启 CarPlay；返回前台不会自动重启。")
    }
    private func recordHealth() {
        guard running else { return }
        let age = lastVideoTime == 0 ? -1 : ProcessInfo.processInfo.systemUptime - lastVideoTime
        RuntimeDiagnostics.shared.record(String(format: "运行检查 app=%d PiP=%@ 挂起=%@ 收帧=%llu 视频年龄=%.1fs 热状态=%d",
            UIApplication.shared.applicationState.rawValue, String(pictureInPicture.isActive), String(pictureInPicture.isSuspended), videoCount, age,
            ProcessInfo.processInfo.thermalState.rawValue) + " " + easyConn.healthSummary() + " " + PlaybackAudioSession.shared.diagnosticSummary() + " " + backgroundExperiment.diagnosticSummary + " " + silentKeepAlive.diagnosticSummary)
    }
    @objc private func audioRouteChanged(_ note: Notification) {
        let reason = (note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? NSNumber)?.uintValue ?? 0
        let previous = (note.userInfo?[AVAudioSessionRouteChangePreviousRouteKey] as? AVAudioSessionRouteDescription)?.outputs.map { $0.portType.rawValue }.joined(separator: ",") ?? "未知"
        let observed = ProcessInfo.processInfo.systemUptime
        let current = AVAudioSession.sharedInstance().currentRoute.outputs.map { $0.portType.rawValue }.joined(separator: ",")
        DispatchQueue.main.async { [weak self] in self?.logAudioRoute("路由变化 源uptime=\(observed) reason=\(reason)，之前=\(previous) 回调输出=\(current)") }
    }
    @objc private func audioInterruption(_ note: Notification) {
        let type = (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? NSNumber)?.uintValue ?? 0
        let suspended = (note.userInfo?[AVAudioSessionInterruptionWasSuspendedKey] as? NSNumber)?.boolValue ?? false
        let observed = ProcessInfo.processInfo.systemUptime
        DispatchQueue.main.async { [weak self] in self?.logAudioRoute("系统音频中断 源uptime=\(observed) type=\(type) suspended=\(suspended)") }
    }
    private func logAudioRoute(_ event: String) {
        let session = AVAudioSession.sharedInstance()
        RuntimeDiagnostics.shared.record("\(event) uptime=\(ProcessInfo.processInfo.systemUptime) 输出=\(session.currentRoute.outputs.map { $0.portType.rawValue }.joined(separator: ",")) category=\(session.category.rawValue) mode=\(session.mode.rawValue) \(PlaybackAudioSession.shared.diagnosticSummary())")
    }
}

/// 记录系统交给本应用的媒体命令，不建立播放器或执行播放操作。
private final class MediaCommandLogMonitor {
    private var registrations: [(command: MPRemoteCommand, token: Any, wasEnabled: Bool)] = []
    private var receivedCommands = 0
    /// 由控制台提供静音播放和 CarPlay 状态，只在主队列读取。
    var context: (() -> String)?

    /// 注册一次媒体命令处理器；注册成功不代表本应用获得系统媒体事件路由。
    func start() {
        guard registrations.isEmpty else { return }
        let center = MPRemoteCommandCenter.shared()
        let commands: [(MPRemoteCommand, String)] = [
            (center.playCommand, "播放"), (center.pauseCommand, "暂停"),
            (center.stopCommand, "停止"), (center.togglePlayPauseCommand, "播放/暂停"),
            (center.nextTrackCommand, "下一首"), (center.previousTrackCommand, "上一首"),
            (center.seekForwardCommand, "快进"), (center.seekBackwardCommand, "快退"),
            (center.skipForwardCommand, "向前跳转"), (center.skipBackwardCommand, "向后跳转"),
            (center.changePlaybackPositionCommand, "调整播放进度"),
            (center.changePlaybackRateCommand, "调整播放速度")
        ]
        for (command, name) in commands {
            let wasEnabled = command.isEnabled
            let token = command.addTarget { [weak self] event in
                var detail = ""
                if let seek = event as? MPSeekCommandEvent {
                    detail = " 阶段=\(seek.type == .beginSeeking ? "开始" : "结束")"
                } else if let skip = event as? MPSkipIntervalCommandEvent {
                    detail = " 间隔=\(skip.interval)秒"
                } else if let position = event as? MPChangePlaybackPositionCommandEvent {
                    detail = " 目标进度=\(position.positionTime)秒"
                } else if let rate = event as? MPChangePlaybackRateCommandEvent {
                    detail = " 速度=\(rate.playbackRate)"
                }
                DiagnosticFileLog.shared.append("[应用] [媒体命令监听] 收到：\(name)\(detail) 系统时间戳=\(event.timestamp)；仅记录，未执行。")
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    self.receivedCommands += 1
                    self.recordContext(reason: "收到\(name)后采样")
                }
                return .commandFailed
            }
            registrations.append((command, token, wasEnabled))
            command.isEnabled = true
        }
        DiagnosticFileLog.shared.append("[应用] [媒体命令监听] 已注册；仅接收系统路由至本应用的命令，不代表可监听其他音乐 App 或所有物理按键；未执行的命令返回失败。")
        recordContext(reason: "混音静音与媒体命令实验就绪")
    }

    /// 记录采样时的混音与播放器状态，不据此断言本应用已成为当前播放目标。
    func recordContext(reason: String) {
        dispatchPrecondition(condition: .onQueue(.main))
        guard !registrations.isEmpty else { return }
        let session = AVAudioSession.sharedInstance()
        let outputs = session.currentRoute.outputs.map { $0.portType.rawValue }.joined(separator: ",")
        DiagnosticFileLog.shared.append("[应用] [媒体命令监听] 实验状态：\(reason) 累计收到=\(receivedCommands) app=\(UIApplication.shared.applicationState.rawValue) category=\(session.category.rawValue) mode=\(session.mode.rawValue) 混音=\(session.categoryOptions.contains(.mixWithOthers)) 其他音频提示=\(session.isOtherAudioPlaying) 输出=\(outputs) \(context?() ?? "未提供播放器状态")；此采样不代表媒体命令路由归属。")
    }

    deinit {
        for registration in registrations {
            registration.command.removeTarget(registration.token)
            registration.command.isEnabled = registration.wasEnabled
        }
    }
}

/// 自动化和所有前台场景共享会话；查询不会创建控制器。
@MainActor
enum DashCastAutomationAccess {
    static let session = DashCastAutomation(makeController: { ReceiverViewController() })
}
