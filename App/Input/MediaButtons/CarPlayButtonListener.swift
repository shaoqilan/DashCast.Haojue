import AVFoundation
import MediaPlayer
import UIKit

/// 在设置和快捷指令之间共享音量监听与可选的媒体键监听。
@MainActor
final class CarPlayButtonListener: NSObject, AVAudioPlayerDelegate {
    enum AutomationStartResult: String {
        case inactiveDevice = "当前映射设备为蓝牙外设，已跳过"
        case running = "媒体按键已开启"
        case waiting = "等待系统音频恢复后开启媒体按键"
    }

    private struct DeferredStart {
        let id = UUID()
        let deadline = DispatchTime.now() + .seconds(20)
        var remainingAttempts = 2
    }

    private struct AudioUnavailable: LocalizedError {
        let code: Int?

        var errorDescription: String? {
            let detail = code.map { "（\($0)）" } ?? ""
            return "系统当前不允许启动按键监听\(detail)。请结束通话或 Siri 后，回到仪表投屏开启监听。"
        }
    }

    /// 收到的按键及处理结果。
    struct Event {
        let time: Date
        let inputTitle: String
        let actionTitle: String?
        let result: String
    }

    private let token = UUID()
    private var player: AVAudioPlayer?
    private var acquired = false
    private var generation = UUID()
    private var mediaGeneration = UUID()
    private var registrations: [(MPRemoteCommand, Any, Bool)] = []
    private var volumeObservation: NSKeyValueObservation?
    private var observers: [AudioSessionNotificationObserver] = []
    private var previousInfo: [String: Any]?
    private var wasOtherAudioPlaying = false
    private var previousVolume: Float = 0
    private var originalVolume: Float?
    private var originalOutputIDs: [String] = []
    private var mediaOutputIDs: [String] = []
    private var pendingVolumeRestore: (target: Float, deadline: DispatchTime)?
    private var playbackResumeRound: UUID?
    private var playbackResumeWork: DispatchWorkItem?
    private var playbackResumeTask: UIBackgroundTaskIdentifier = .invalid
    private static let maxPlaybackResumeRetries = 5
    private weak var volumeControlHost: UIView?
    private let volumeView = MPVolumeView(frame: CGRect(x: -200, y: 0, width: 120, height: 32))
    private var installedInfo = false
    private nonisolated static let nowPlayingTitle = "正在监听媒体按键"
    private nonisolated static let nowPlayingArtist = "仪表投屏正在响应媒体按键映射的操作"
    private var deferredStart: DeferredStart?
    private var deferredStartObservers: [AudioSessionNotificationObserver] = []
    private var deferredStartRetry: DispatchWorkItem?
    private var deferredStartTimeout: DispatchWorkItem?
    private var deferredStartTask: UIBackgroundTaskIdentifier = .invalid
    var isStartPending: Bool { return deferredStart != nil }
    var isVolumeListening: Bool { return volumeObservation != nil }
    var isMediaListening: Bool { return installedInfo }
    var onAudioReleasedAfterInterruption: (() -> Void)?
    static let stateChanged = Notification.Name("DashCastButtonListenerStateChanged")
    static let eventsChanged = Notification.Name("DashCastButtonListenerEventsChanged")
    private(set) var events: [Event] = []
    private static let mappingsKey = "dashCastButtonMappings"
    private static let volumeListeningKey = "dashCastVolumeButtonListeningEnabled"
    private static let doubleClickIntervalKey = "dashCastDoubleClickIntervalMilliseconds"
    private static let keepsSingleClickOnDoubleClickKey = "dashCastKeepsSingleClickOnDoubleClick"
    private static let buttonFeedbackKey = "dashCastButtonFeedbackEnabled"
    private var mapping: CarPlayButtonMapping = {
        guard let data = UserDefaults.standard.data(forKey: CarPlayButtonListener.mappingsKey),
              let saved = try? JSONDecoder().decode(CarPlayButtonMapping.self, from: data) else {
            return CarPlayButtonMapping()
        }
        return saved
    }()
    private var clicks = CarPlayButtonClicks()
    private var lastThemeIDForInput: String?
    var onCarPlayRequest: ((String, [[String: Any]]) -> Bool)?
    var onButtonFeedback: ((CarPlayInputButton?) -> Void)?

    var isButtonFeedbackEnabled: Bool {
        get { return UserDefaults.standard.bool(forKey: Self.buttonFeedbackKey) }
        set {
            UserDefaults.standard.set(newValue, forKey: Self.buttonFeedbackKey)
            if !newValue { onButtonFeedback?(nil) }
        }
    }

    var keepsSingleClickOnDoubleClick: Bool {
        get { return UserDefaults.standard.object(forKey: Self.keepsSingleClickOnDoubleClickKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: Self.keepsSingleClickOnDoubleClickKey) }
    }

    private func showButtonFeedback(_ button: CarPlayInputButton) {
        guard isButtonFeedbackEnabled else { return }
        onButtonFeedback?(button)
    }

    var doubleClickIntervalMilliseconds: Int {
        let saved = UserDefaults.standard.integer(forKey: Self.doubleClickIntervalKey)
        return CarPlayButtonClicks.intervalRange.contains(saved) ? saved : CarPlayButtonClicks.defaultIntervalMilliseconds
    }

    func setDoubleClickIntervalMilliseconds(_ milliseconds: Int) {
        guard CarPlayButtonClicks.intervalRange.contains(milliseconds) else { return }
        UserDefaults.standard.set(milliseconds, forKey: Self.doubleClickIntervalKey)
        clicks = CarPlayButtonClicks()
    }

    func binding(for action: CarPlayButtonAction) -> CarPlayButtonBinding? {
        return mapping.binding(for: action)
    }

    var themeBindings: [ThemeButtonReference: CarPlayButtonBinding] { mapping.themeBindings }

    func binding(for target: CarPlayButtonTarget) -> CarPlayButtonBinding? {
        return mapping.binding(for: target)
    }

    /// 清除实验页的内存记录，监听和映射继续运行。
    func clearEvents() {
        events.removeAll()
        NotificationCenter.default.post(name: Self.eventsChanged, object: self)
    }

    func assign(_ binding: CarPlayButtonBinding?, to action: CarPlayButtonAction) throws {
        try assignTarget(binding, to: .standard(action))
    }

    func assignTarget(_ binding: CarPlayButtonBinding?, to target: CarPlayButtonTarget) throws {
        var updated = mapping
        guard updated.assignTarget(binding, to: target) else {
            let existing = binding.flatMap { mapping.action(for: $0) }
            throw ConfigurationError("「\(binding?.title ?? "该按键")」已绑定「\(existing?.title ?? "其他操作")」，请先修改原绑定。")
        }
        let data = try JSONEncoder().encode(updated)
        UserDefaults.standard.set(data, forKey: Self.mappingsKey)
        mapping = updated
        clicks = CarPlayButtonClicks()
    }

    /// 把音量控件放到页面之外；切换标签时仍附着在根视图上。
    func setVolumeControlHost(_ host: UIView) {
        volumeControlHost = host
        if originalVolume != nil { attachVolumeControl() }
    }

    /// 监听关闭时清理属于本应用监听功能的旧卡片。
    func clearInactiveNowPlaying() {
        guard !installedInfo else { return }
        let center = MPNowPlayingInfoCenter.default()
        guard Self.isListenerNowPlaying(center.nowPlayingInfo) else { return }
        center.nowPlayingInfo = nil
        RuntimeDiagnostics.shared.record("[按键监听] 已清理遗留的播放器卡片")
    }

    /// 从设置页开启媒体键监听，音量监听由独立开关控制。
    func enableMediaListening() throws {
        guard ButtonMappingDevice.current == .media else {
            throw ConfigurationError("请先将映射设备设为媒体按键。")
        }
        guard !isMediaListening else { return }
        cancelPlaybackResume()
        cancelDeferredStart()
        try startPlayback()
    }

    /// 进程启动时应用上次的选择；首次使用默认开启。
    func restoreVolumeListeningPreference() {
        setVolumeListening(isVolumeListeningPreferred)
    }

    var isVolumeListeningPreferred: Bool {
        return UserDefaults.standard.object(forKey: Self.volumeListeningKey) as? Bool ?? true
    }

    /// 独立启停音量 KVO；设置页的手动切换保存为下次启动的偏好。
    func setVolumeListening(_ enabled: Bool, savePreference: Bool = false) {
        if savePreference { UserDefaults.standard.set(enabled, forKey: Self.volumeListeningKey) }
        let shouldListen = enabled && ButtonMappingDevice.current == .media
        guard shouldListen != isVolumeListening else { return }
        if shouldListen {
            startVolumeListening()
        } else {
            stopVolumeListening()
            publish("音量键监听已关闭")
        }
    }

    /// 快捷指令仅开启媒体按键，音频不可用时等待恢复。
    func enableMediaListeningFromAutomation() throws -> AutomationStartResult {
        return try requestMediaListening(allowNewBackgroundSession: true)
    }

    private func requestMediaListening(allowNewBackgroundSession: Bool) throws -> AutomationStartResult {
        guard ButtonMappingDevice.current == .media else { return .inactiveDevice }
        if isMediaListening { return .running }
        if isStartPending { return .waiting }
        cancelPlaybackResume()
        guard !acquired else {
            throw ConfigurationError("上次监听的音频会话尚未释放，请先关闭按键监听再重试。")
        }
        // 只有显式 AudioPlaybackIntent 的执行期间可直接尝试新建后台音频会话。
        if !isUsingBackgroundVoiceRoute && (allowNewBackgroundSession || hasAudioConfigurationForStart) {
            do {
                try startPlayback(allowNewBackgroundSession: allowNewBackgroundSession)
                cancelDeferredStart()
                return .running
            } catch {
                guard Self.canWaitForAudio(after: error), !acquired else {
                    cancelDeferredStart()
                    throw error
                }
            }
        }
        waitForAudio()
        return .waiting
    }

    /// 保活恢复可能晚于路由通知，待启动时也接收这一信号。
    func audioBecameAvailable() {
        scheduleDeferredStart(after: .milliseconds(650))
    }

    private var isUsingBackgroundVoiceRoute: Bool {
        return UIApplication.shared.applicationState != .active &&
            AVAudioSession.sharedInstance().currentRoute.outputs.contains { $0.portType == .bluetoothHFP }
    }

    private var hasAudioConfigurationForStart: Bool {
        return UIApplication.shared.applicationState == .active ||
            PlaybackAudioSession.shared.hasUsablePlaybackConfiguration
    }

    private static func canWaitForAudio(after error: Error) -> Bool {
        if error is AudioUnavailable { return true }
        return (error as? PlaybackAudioSession.AcquisitionError) == .existingSessionUnavailable
    }

    private func waitForAudio() {
        let request = DeferredStart()
        deferredStart = request
        deferredStartObservers = [
            AudioSessionNotificationObserver(AVAudioSession.interruptionNotification) { [weak self] note in
                guard let self,
                      let raw = (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? NSNumber)?.uintValue,
                      let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
                if type == .ended {
                    self.audioBecameAvailable()
                } else {
                    self.deferredStartRetry?.cancel()
                    self.deferredStartRetry = nil
                }
            },
            AudioSessionNotificationObserver(AVAudioSession.routeChangeNotification) { [weak self] note in
                let previous = note.userInfo?[AVAudioSessionRouteChangePreviousRouteKey] as? AVAudioSessionRouteDescription
                if previous?.outputs.contains(where: { $0.portType == .bluetoothHFP }) == true {
                    self?.audioBecameAvailable()
                }
            },
            AudioSessionNotificationObserver(UIApplication.didBecomeActiveNotification) { [weak self] _ in
                self?.audioBecameAvailable()
            }
        ]
        let timeout = DispatchWorkItem { [weak self] in
            self?.finishWaiting(id: request.id, reason: "等待系统音频恢复超时，媒体键未开启")
        }
        deferredStartTimeout = timeout
        DispatchQueue.main.asyncAfter(deadline: request.deadline, execute: timeout)
        deferredStartTask = UIApplication.shared.beginBackgroundTask(withName: "DashCastDeferredButtonListening") { [weak self] in
            self?.finishWaiting(id: request.id, reason: "系统后台时间已用完，媒体键未开启")
        }
        publish(AutomationStartResult.waiting.rawValue)
        // 无结束通知时只做一次短延时检查，后续重试由恢复信号触发。
        scheduleDeferredStart(after: .seconds(2))
    }

    private func scheduleDeferredStart(after delay: DispatchTimeInterval) {
        guard let request = deferredStart else { return }
        deferredStartRetry?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.retryDeferredStart(id: request.id)
        }
        deferredStartRetry = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func retryDeferredStart(id: UUID) {
        guard ButtonMappingDevice.current == .media, var request = deferredStart, request.id == id else { return }
        deferredStartRetry = nil
        guard DispatchTime.now() < request.deadline else {
            finishWaiting(id: id, reason: "等待系统音频恢复超时，媒体键未开启")
            return
        }
        guard !isUsingBackgroundVoiceRoute, hasAudioConfigurationForStart else { return }
        request.remainingAttempts -= 1
        deferredStart = request
        do {
            try startPlayback()
            finishWaiting(id: id, reason: "等待期间音频已恢复，监听已开启")
        } catch {
            if !Self.canWaitForAudio(after: error) || acquired || request.remainingAttempts <= 0 {
                finishWaiting(id: id, reason: "延后启动失败：\(error.localizedDescription)")
            }
        }
    }

    private func finishWaiting(id: UUID, reason: String) {
        guard deferredStart?.id == id else { return }
        cancelDeferredStart()
        publish(reason)
    }

    private func cancelDeferredStart() {
        deferredStart = nil
        deferredStartRetry?.cancel(); deferredStartRetry = nil
        deferredStartTimeout?.cancel(); deferredStartTimeout = nil
        deferredStartObservers.forEach { $0.cancel() }
        deferredStartObservers = []
        if deferredStartTask != .invalid {
            let task = deferredStartTask
            deferredStartTask = .invalid
            UIApplication.shared.endBackgroundTask(task)
        }
    }

    /// 为当前输出设备注册音量 KVO，并保留映射前的音量。
    private func startVolumeListening() {
        let session = AVAudioSession.sharedInstance()
        generation = UUID()
        if let volumeObservation {
            volumeObservation.invalidate()
            clicks.reset([.volumeUp, .volumeDown])
            originalVolume = nil
            pendingVolumeRestore = nil
        }
        originalOutputIDs = session.currentRoute.outputs.map(\.uid)
        observeVolume(session)
        prepareVolumeRestoration(session)
        observeAudioSessionIfNeeded()
        publish("监听已开启 · 音量键（KVO）")
    }

    private func startPlayback(allowNewBackgroundSession: Bool = false) throws {
        dispatchPrecondition(condition: .onQueue(.main))
        guard !isMediaListening else { return }
        guard !acquired else {
            throw ConfigurationError("上次监听的音频会话尚未释放，请先关闭按键监听再重试。")
        }
        clearInactiveNowPlaying()
        let audioSession = AVAudioSession.sharedInstance()
        let applicationState = UIApplication.shared.applicationState
        let requiresExistingSession = applicationState != .active && !allowNewBackgroundSession
        RuntimeDiagnostics.shared.record("[按键监听] 申请音频 app=\(applicationState.rawValue) 需要已有音频配置=\(requiresExistingSession) \(PlaybackAudioSession.shared.diagnosticSummary())")
        wasOtherAudioPlaying = audioSession.isOtherAudioPlaying
        mediaOutputIDs = audioSession.currentRoute.outputs.map(\.uid)
        do {
            let candidate = try AVAudioPlayer(data: SilentAudioWave.make())
            candidate.numberOfLoops = -1
            candidate.volume = 0
            candidate.delegate = self
            try PlaybackAudioSession.shared.acquire(token, owner: .mediaCommandTest,
                requiresExistingSession: requiresExistingSession)
            acquired = true
            observeAudioSessionIfNeeded()
            player = candidate
            let currentInfo = MPNowPlayingInfoCenter.default().nowPlayingInfo
            previousInfo = Self.isListenerNowPlaying(currentInfo) ? nil : currentInfo
            registerCommands()
            guard candidate.play() else { throw AudioUnavailable(code: nil) }
            clicks.reset([.previousTrack, .nextTrack, .playPause])
            updateNowPlaying()
            prepareVolumeRestoration(audioSession)
            publish("媒体键监听已开启 · 静音播放中 · 已设置 Now Playing")
        } catch {
            let failure = error as NSError
            let permissionError = failure.domain == NSOSStatusErrorDomain &&
                [AVAudioSession.ErrorCode.cannotInterruptOthers.rawValue,
                 AVAudioSession.ErrorCode.cannotStartPlaying.rawValue,
                 AVAudioSession.ErrorCode.insufficientPriority.rawValue].contains(failure.code)
            let reportedError: Error
            if permissionError {
                reportedError = AudioUnavailable(code: failure.code)
            } else {
                reportedError = error
            }
            stopMediaListening(reason: "媒体键启动失败：\(reportedError.localizedDescription)")
            throw reportedError
        }
    }

    /// 释放自己的处理器和会话；其他音频使用者仍由共享会话管理。
    func stop(reason: String = "监听已关闭", resumePreviousAudio: Bool = false) {
        stopVolumeListening()
        finishMediaListening(reason: reason, resumePreviousAudio: resumePreviousAudio)
    }

    private func finishMediaListening(reason: String, resumePreviousAudio: Bool) {
        let shouldResume = resumePreviousAudio && isMediaListening && acquired && wasOtherAudioPlaying &&
            InstrumentSettings.isPlaybackResumeEnabled()
        let outputIDs = mediaOutputIDs
        cancelPlaybackResume()
        cancelDeferredStart()
        stopMediaListening(reason: reason)
        if shouldResume && !acquired { schedulePlaybackResume(on: outputIDs) }
    }

    private func stopVolumeListening() {
        guard isVolumeListening else { return }
        generation = UUID()
        clicks.reset([.volumeUp, .volumeDown])
        volumeObservation?.invalidate(); volumeObservation = nil
        stopObservingAudioSessionIfIdle()
        originalVolume = nil
        originalOutputIDs = []
        pendingVolumeRestore = nil
        volumeView.removeFromSuperview()
    }

    /// 清理本轮媒体命令，保留独立的音量监听。
    private func stopMediaListening(reason: String) {
        mediaGeneration = UUID()
        clicks.reset([.previousTrack, .nextTrack, .playPause])
        wasOtherAudioPlaying = false
        mediaOutputIDs = []
        for (command, target, enabled) in registrations {
            command.removeTarget(target)
            command.isEnabled = enabled
        }
        registrations = []
        player?.stop(); player?.delegate = nil; player = nil
        if installedInfo {
            Self.restoreNowPlayingIfOwned(previousInfo)
            installedInfo = false
        } else {
            clearInactiveNowPlaying()
        }
        originalVolume = nil
        volumeView.removeFromSuperview()
        previousInfo = nil
        if acquired {
            do { try PlaybackAudioSession.shared.release(token); acquired = false }
            catch {
                publish("\(reason)；音频会话释放失败：\(error.localizedDescription)，请点击停止重试")
                return
            }
        }
        stopObservingAudioSessionIfIdle()
        publish(isVolumeListening ? "\(reason)；音量键仍在监听" : reason)
    }

    /// 会话释放失败时保留停止入口，不能开始下一轮。
    var needsMediaStop: Bool { return isMediaListening || acquired || isStartPending }

    /// 关闭媒体按键并按偏好恢复播放，保留已开启的音量监听。
    func disableMediaListening() throws {
        guard needsMediaStop else { return }
        finishMediaListening(reason: "媒体键监听已关闭", resumePreviousAudio: true)
        if acquired { throw ConfigurationError("音频会话未能释放，请再次关闭媒体按键。") }
    }

    /// 等系统归还媒体焦点，每秒确认一次；后台执行时间耗尽时取消。
    private func schedulePlaybackResume(on outputIDs: [String]) {
        let round = mediaGeneration
        playbackResumeRound = round
        playbackResumeTask = UIApplication.shared.beginBackgroundTask(withName: "DashCastResumePlayback") { [weak self] in
            guard let self, self.playbackResumeRound == round else { return }
            self.cancelPlaybackResume()
        }
        schedulePlaybackResumeCheck(on: outputIDs, round: round, attempt: 1)
    }

    private func schedulePlaybackResumeCheck(on outputIDs: [String], round: UUID, attempt: Int) {
        let work = DispatchWorkItem { [weak self] in
            self?.checkPlaybackResume(on: outputIDs, round: round, attempt: attempt)
        }
        playbackResumeWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + .seconds(1), execute: work)
    }

    private func checkPlaybackResume(on outputIDs: [String], round: UUID, attempt: Int) {
        guard playbackResumeRound == round else { return }
        playbackResumeWork = nil
        let audio = AVAudioSession.sharedInstance()
        guard mediaGeneration == round, !needsMediaStop, InstrumentSettings.isPlaybackResumeEnabled(),
              audio.currentRoute.outputs.map(\.uid) == outputIDs else {
            cancelPlaybackResume()
            return
        }
        if audio.isOtherAudioPlaying {
            RuntimeDiagnostics.shared.record("[按键监听] 音频已恢复播放，停止重试")
            cancelPlaybackResume()
            return
        }
        guard attempt <= 1 + Self.maxPlaybackResumeRetries else {
            RuntimeDiagnostics.shared.record("[按键监听] 已达到恢复播放重试上限，未检测到其他音频播放")
            cancelPlaybackResume()
            return
        }
        let sent = onCarPlayRequest?("恢复播放", CarPlayShortcut.playOnlyCommands) == true
        RuntimeDiagnostics.shared.record("[按键监听] 恢复播放第 \(attempt) 次：\(sent ? "已提交给 CarPlay" : "CarPlay 未就绪，未发送")")
        if playbackResumeRound == round {
            schedulePlaybackResumeCheck(on: outputIDs, round: round, attempt: attempt + 1)
        }
    }

    /// 重开监听、关闭偏好或停止当前 CarPlay 时撤销还未发送的播放请求。
    func cancelPlaybackResume() {
        playbackResumeRound = nil
        playbackResumeWork?.cancel()
        playbackResumeWork = nil
        if playbackResumeTask != .invalid {
            let task = playbackResumeTask
            playbackResumeTask = .invalid
            UIApplication.shared.endBackgroundTask(task)
        }
    }

    private func registerCommands() {
        let center = MPRemoteCommandCenter.shared()
        let commands: [(MPRemoteCommand, CarPlayInputButton)] = [
            (center.previousTrackCommand, .previousTrack), (center.nextTrackCommand, .nextTrack),
            (center.playCommand, .playPause), (center.pauseCommand, .playPause),
            (center.togglePlayPauseCommand, .playPause)
        ]
        let round = mediaGeneration
        for (command, button) in commands {
            let enabled = command.isEnabled
            let target = command.addTarget { [weak self] _ in
                let receivedAt = DispatchTime.now()
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.isMediaListening, self.mediaGeneration == round else { return }
                    self.handleInput(button, at: receivedAt)
                }
                return .success
            }
            registrations.append((command, target, enabled))
            command.isEnabled = true
        }
    }

    /// 第一击立即执行单击；第二击命中双击时可按偏好执行两个动作。
    private func handleInput(_ button: CarPlayInputButton, at receivedAt: DispatchTime) {
        guard ButtonMappingDevice.current == .media else { return }
        let themeID = DashCastAutomationAccess.activeThemeIDForButtons
        if lastThemeIDForInput != themeID {
            clicks = CarPlayButtonClicks()
            lastThemeIDForInput = themeID
        }
        let mediaListening = isMediaListening
        let round = generation
        let isVolume = button == .volumeUp || button == .volumeDown
        let doubleAction = mapping.resolvedTarget(for: button, doubleClick: true, mediaListening: mediaListening, themeID: themeID)
        let doubleClick = clicks.isDoubleClick(button, at: receivedAt,
            intervalMilliseconds: doubleClickIntervalMilliseconds, hasDoubleAction: doubleAction != nil)
        let singleAction = mapping.resolvedTarget(for: button, doubleClick: false, mediaListening: mediaListening, themeID: themeID)
        var shouldRestoreVolume = isVolume && mediaListening
        func execute(_ target: CarPlayButtonTarget, double: Bool) {
            let input = "\(button.title) · \(double ? "双击" : "单击")"
            let submitted: Bool
            switch target {
            case .standard(let action): submitted = perform(action, button: button, input: input)
            case .theme(let action):
                submitted = DashCastAutomationAccess.requestThemeButton(action.key, themeID: action.themeID,
                    source: "mediaButton", gesture: double ? "double" : "single")
                recordEvent(input, actionTitle: action.key, result: submitted ? "已交给当前主题" : "主题未就绪")
            }
            if submitted && shouldRestoreVolume && generation == round {
                shouldRestoreVolume = false
                restoreOriginalVolume()
            }
        }

        if !doubleClick || keepsSingleClickOnDoubleClick {
            if let singleAction {
                execute(singleAction, double: false)
            } else if !doubleClick {
                recordEvent("\(button.title) · 单击", actionTitle: nil, result: "未绑定操作")
            }
        }
        if doubleClick, let doubleAction { execute(doubleAction, double: true) }
    }

    /// 执行一个映射并返回是否已提交投屏或 CarPlay 操作。
    private func perform(_ action: CarPlayButtonAction, button: CarPlayInputButton, input: String) -> Bool {
        if let commands = action.eventCommands {
            let submitted = onCarPlayRequest?(action.title, commands) == true
            if submitted { showButtonFeedback(button) }
            recordEvent(input, actionTitle: action.title, result: submitted ? "已提交给 CarPlay" : "CarPlay 未就绪，未发送")
            return submitted
        }
        do {
            switch action {
            case .cycleSecondaryScreen:
                let submitted = DashCastAutomationAccess.requestSecondaryScreenCycle { [weak self] result in
                    switch result {
                    case .success(let source):
                        self?.recordEvent(input, actionTitle: action.title, result: "已切换到「\(source)」")
                    case .failure(let error):
                        self?.recordEvent(input, actionTitle: action.title, result: error.localizedDescription)
                    }
                }
                if !submitted { recordEvent(input, actionTitle: action.title, result: "仪表未连接，未切换") }
                return submitted
            case .startListening:
                guard !isMediaListening else {
                    recordEvent(input, actionTitle: action.title, result: "媒体按键已开启，跳过重复开启")
                    return false
                }
                let state = try requestMediaListening(allowNewBackgroundSession: false)
                if state == .running { showButtonFeedback(button) }
                recordEvent(input, actionTitle: action.title, result: state.rawValue)
            case .stopListening:
                guard needsMediaStop else {
                    recordEvent(input, actionTitle: action.title, result: "媒体按键已关闭，跳过重复关闭")
                    return false
                }
                let wasMediaListening = isMediaListening
                try disableMediaListening()
                if wasMediaListening { showButtonFeedback(button) }
                recordEvent(input, actionTitle: action.title, result: "媒体按键已关闭")
            default: break
            }
        } catch {
            recordEvent(input, actionTitle: action.title, result: error.localizedDescription)
        }
        return false
    }

    private func recordEvent(_ inputTitle: String, actionTitle: String?, result: String) {
        events.insert(Event(time: Date(), inputTitle: inputTitle, actionTitle: actionTitle, result: result), at: 0)
        if events.count > 100 { events.removeLast() }
        let appState = UIApplication.shared.applicationState.rawValue
        RuntimeDiagnostics.shared.record("[按键监听] 收到 \(inputTitle) · app=\(appState) · \(actionTitle ?? "无映射") · \(result)")
        NotificationCenter.default.post(name: Self.eventsChanged, object: self)
    }

    private nonisolated static func isListenerNowPlaying(_ info: [String: Any]?) -> Bool {
        return info?[MPMediaItemPropertyTitle] as? String == nowPlayingTitle &&
            info?[MPMediaItemPropertyArtist] as? String == nowPlayingArtist
    }

    /// 仅在播放器仍展示本轮监听内容时交还先前的媒体信息。
    private nonisolated static func restoreNowPlayingIfOwned(_ previousInfo: [String: Any]?) {
        let center = MPNowPlayingInfoCenter.default()
        guard isListenerNowPlaying(center.nowPlayingInfo) else { return }
        center.nowPlayingInfo = previousInfo
    }

    private func updateNowPlaying() {
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: Self.nowPlayingTitle,
            MPMediaItemPropertyArtist: Self.nowPlayingArtist,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue,
            MPNowPlayingInfoPropertyPlaybackRate: player?.isPlaying == true ? 1.0 : 0.0,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: 0.0
        ]
        if let icon = UIImage(named: "AppIconArtwork") {
            info[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: icon.size) { _ in icon }
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        installedInfo = true
    }

    private func observeVolume(_ session: AVAudioSession) {
        let round = generation
        previousVolume = session.outputVolume
        volumeObservation = session.observe(\.outputVolume, options: [.old, .new]) { [weak self] _, change in
            guard let volume = change.newValue else { return }
            let receivedAt = DispatchTime.now()
            let oldVolume = change.oldValue
            DispatchQueue.main.async { [weak self] in
                guard let self, self.isVolumeListening, self.generation == round else { return }
                let previous = oldVolume ?? self.previousVolume
                self.previousVolume = volume
                guard self.isOnOriginalOutput else {
                    self.handleAudioOutputChanged()
                    return
                }
                if let pending = self.pendingVolumeRestore {
                    if receivedAt > pending.deadline {
                        self.pendingVolumeRestore = nil
                    } else if previous != volume, abs(volume - pending.target) < 0.0001 {
                        self.pendingVolumeRestore = nil
                        return
                    }
                }
                let button: CarPlayInputButton
                if volume > previous || (previous == 1 && volume == 1) {
                    button = .volumeUp
                } else if volume < previous || (previous == 0 && volume == 0) {
                    button = .volumeDown
                } else {
                    return
                }
                self.handleInput(button, at: receivedAt)
            }
        }
    }

    private func observeAudioSessionIfNeeded() {
        guard observers.isEmpty else { return }
        observers.append(AudioSessionNotificationObserver(AVAudioSession.interruptionNotification) { [weak self] note in
            guard let self, self.acquired,
                  let raw = (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? NSNumber)?.uintValue,
                  raw == AVAudioSession.InterruptionType.began.rawValue else { return }
            PlaybackAudioSession.shared.invalidate()
            self.stopMediaListening(reason: "音频会话被中断，媒体键已关闭")
            if !self.acquired { self.onAudioReleasedAfterInterruption?() }
        })
        observers.append(AudioSessionNotificationObserver(AVAudioSession.mediaServicesWereResetNotification) { [weak self] _ in
            guard let self else { return }
            if self.acquired { PlaybackAudioSession.shared.invalidate() }
            self.stop(reason: "系统媒体服务已重置，监听已关闭；请重新开启")
        })
        observers.append(AudioSessionNotificationObserver(AVAudioSession.mediaServicesWereLostNotification) { [weak self] _ in
            self?.stop(reason: "系统媒体服务已失效，监听已关闭；请重新开启")
        })
        observers.append(AudioSessionNotificationObserver(AVAudioSession.routeChangeNotification) { [weak self] _ in
            self?.handleAudioOutputChanged()
        })
    }

    /// 更换输出时重新注册已开启的音量监听，旧输出的媒体监听按原规则关闭。
    private func handleAudioOutputChanged() {
        let outputs = AVAudioSession.sharedInstance().currentRoute.outputs.map(\.uid)
        if isMediaListening, outputs != mediaOutputIDs {
            finishMediaListening(reason: "音频输出已更换，媒体键已关闭；请重新开启", resumePreviousAudio: false)
        }
        guard ButtonMappingDevice.current == .media, isVolumeListening, !isOnOriginalOutput else { return }
        startVolumeListening()
    }

    private func stopObservingAudioSessionIfIdle() {
        guard !isVolumeListening, !acquired else { return }
        observers.forEach { $0.cancel() }; observers = []
    }

    private var isOnOriginalOutput: Bool {
        return AVAudioSession.sharedInstance().currentRoute.outputs.map(\.uid) == originalOutputIDs
    }

    /// 两类监听都开启时，用当前音量作为本轮还原目标。
    private func prepareVolumeRestoration(_ session: AVAudioSession) {
        guard isMediaListening, isVolumeListening, isOnOriginalOutput else { return }
        originalVolume = session.outputVolume
        attachVolumeControl()
    }

    /// 保留系统滑块，只将它移出可见区域和无障碍导览。
    private func attachVolumeControl() {
        guard let host = volumeControlHost, volumeView.superview !== host else { return }
        volumeView.showsRouteButton = false
        volumeView.isUserInteractionEnabled = false
        volumeView.accessibilityElementsHidden = true
        host.addSubview(volumeView)
    }

    /// 媒体按键开启时，才通过系统滑块还原当前设备的音量。
    private func restoreOriginalVolume() {
        guard isMediaListening, isVolumeListening, let originalVolume, isOnOriginalOutput else { return }
        let current = AVAudioSession.sharedInstance().outputVolume
        guard abs(current - originalVolume) >= 0.0001 else { return }
        guard let slider = volumeView.subviews.compactMap({ $0 as? UISlider }).first else {
            RuntimeDiagnostics.shared.record("[按键监听] 系统音量滑块不可用，未能提交还原")
            return
        }
        pendingVolumeRestore = (originalVolume, .now() + .milliseconds(500))
        slider.setValue(originalVolume, animated: false)
        slider.sendActions(for: .valueChanged)
    }

    private func publish(_ state: String) {
        RuntimeDiagnostics.shared.record("[按键监听] " + state)
        NotificationCenter.default.post(name: Self.stateChanged, object: self)
    }

    nonisolated func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: Error?) {
        DispatchQueue.main.async { [weak self, weak player] in
            guard let self, let player, self.player === player else { return }
            self.stopMediaListening(reason: "静音音频解码失败，媒体键已关闭：\(error?.localizedDescription ?? "未知错误")")
        }
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        DispatchQueue.main.async { [weak self, weak player] in
            guard let self, let player, self.player === player else { return }
            self.stopMediaListening(reason: "静音播放器已结束，媒体键已关闭")
        }
    }

    deinit {
        playbackResumeWork?.cancel()
        let playbackTask = playbackResumeTask
        if playbackTask != .invalid {
            DispatchQueue.main.async { UIApplication.shared.endBackgroundTask(playbackTask) }
        }
        deferredStartRetry?.cancel()
        deferredStartTimeout?.cancel()
        deferredStartObservers.forEach { $0.cancel() }
        let task = deferredStartTask
        if task != .invalid {
            DispatchQueue.main.async { UIApplication.shared.endBackgroundTask(task) }
        }
        volumeObservation?.invalidate()
        observers.forEach { $0.cancel() }
        for (command, target, enabled) in registrations { command.removeTarget(target); command.isEnabled = enabled }
        player?.stop()
        if installedInfo { Self.restoreNowPlayingIfOwned(previousInfo) }
        if acquired { try? PlaybackAudioSession.shared.release(token) }
    }
}
