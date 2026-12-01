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
        super.viewDidLoad(); …9905 tokens truncated…itle: "重置 App？",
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
