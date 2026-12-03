import AVFoundation
import MediaPlayer
import UIKit

/// 在设置和快捷指令之间共享按键监听及其音频会话。
@MainActor
final class CarPlayButtonListener: NSObject, AVAudioPlayerDelegate {
    /// 已判定点击方式的输入及处理结果。
    struct Event {
        let time: Date
        let binding: CarPlayButtonBinding
        let action: CarPlayButtonAction?
        let result: String
    }

    private let token = UUID()
    private var player: AVAudioPlayer?
    private var acquired = false
    private var generation = UUID()
    private var registrations: [(MPRemoteCommand, Any, Bool)] = []
    private var volumeObservation: NSKeyValueObservation?
    private var observers: [AudioSessionNotificationObserver] = []
    private var previousInfo: [String: Any]?
    private var previousVolume: Float = 0
    private var originalVolume: Float?
    private var originalOutputIDs: [String] = []
    private var restoreDeadline: DispatchTime?
    private weak var volumeControlHost: UIView?
    private let volumeView = MPVolumeView(frame: CGRect(x: -200, y: 0, width: 120, height: 32))
    private var installedInfo = false
    private(set) var isRunning = false
    static let stateChanged = Notification.Name("DashCastButtonListenerStateChanged")
    static let eventsChanged = Notification.Name("DashCastButtonListenerEventsChanged")
    private(set) var events: [Event] = []
    private static let mappingsKey = "dashCastButtonMappings"
    private var mapping: CarPlayButtonMapping = {
        guard let data = UserDefaults.standard.data(forKey: CarPlayButtonListener.mappingsKey),
              let saved = try? JSONDecoder().decode(CarPlayButtonMapping.self, from: data) else {
            return CarPlayButtonMapping()
        }
        return saved
    }()
    private var pendingClicks: [CarPlayInputButton: DispatchTime] = [:]
    private let doubleClickInterval = DispatchTimeInterval.milliseconds(320)
    var onCarPlayRequest: ((String, [[String: Any]]) -> Bool)?

    func binding(for action: CarPlayButtonAction) -> CarPlayButtonBinding? {
        return mapping.binding(for: action)
    }

    /// 清除实验页的内存记录，监听和映射继续运行。
    func clearEvents() {
        events.removeAll()
        NotificationCenter.default.post(name: Self.eventsChanged, object: self)
    }

    func assign(_ binding: CarPlayButtonBinding?, to action: CarPlayButtonAction) throws {
        var updated = mapping
        guard updated.assign(binding, to: action) else {
            let existing = binding.flatMap { mapping.action(for: $0) }
            throw ConfigurationError("「\(binding?.title ?? "该按键")」已绑定「\(existing?.title ?? "其他操作")」，请先修改原绑定。")
        }
        let data = try JSONEncoder().encode(updated)
        UserDefaults.standard.set(data, forKey: Self.mappingsKey)
        mapping = updated
        pendingClicks.removeAll()
    }

    /// 把音量控件放到页面之外；切换标签时仍附着在根视图上。
    func setVolumeControlHost(_ host: UIView) {
        volumeControlHost = host
        if originalVolume != nil { attachVolumeControl() }
    }

    /// 重复启动保留当前监听；失败时清理本轮资源并将错误交给调用方。
    func start() throws {
        dispatchPrecondition(condition: .onQueue(.main))
        guard !isRunning else { return }
        guard !acquired else {
            throw ConfigurationError("上次监听的音频会话尚未释放，请先关闭按键监听再重试。")
        }
        generation = UUID()
        let audioSession = AVAudioSession.sharedInstance()
        let applicationState = UIApplication.shared.applicationState
        RuntimeDiagnostics.shared.record("[按键监听] 申请音频 app=\(applicationState.rawValue) \(PlaybackAudioSession.shared.diagnosticSummary())")
        originalVolume = audioSession.outputVolume
        originalOutputIDs = audioSession.currentRoute.outputs.map(\.uid)
        restoreDeadline = nil
        do {
            let candidate = try AVAudioPlayer(data: SilentAudioWave.make())
            candidate.numberOfLoops = -1
            candidate.volume = 0
            candidate.delegate = self
            try PlaybackAudioSession.shared.acquire(token, owner: .mediaCommandTest,
                requiresExistingSession: applicationState != .active)
            acquired = true
            player = candidate
            previousInfo = MPNowPlayingInfoCenter.default().nowPlayingInfo
            registerCommands()
            guard candidate.play() else { throw ConfigurationError("系统未启动监听静音播放器") }
            isRunning = true
            updateNowPlaying()
            attachVolumeControl()
            observeAudio()
            publish("监听已开启 · 静音播放中 · 已设置 Now Playing")
        } catch {
            let failure = error as NSError
            let permissionError = failure.domain == NSOSStatusErrorDomain &&
                [AVAudioSession.ErrorCode.cannotInterruptOthers.rawValue,
                 AVAudioSession.ErrorCode.cannotStartPlaying.rawValue,
                 AVAudioSession.ErrorCode.insufficientPriority.rawValue].contains(failure.code)
            let reportedError: Error
            if permissionError {
                reportedError = ConfigurationError("系统当前不允许启动按键监听（\(failure.code)）。请结束通话或 Siri 后，回到仪表投屏开启监听。")
            } else {
                reportedError = error
            }
            stop(reason: "启动失败：\(reportedError.localizedDescription)")
            throw reportedError
        }
    }

    /// 释放自己的处理器和会话；其他音频使用者仍由共享会话管理。
    func stop(reason: String = "监听已关闭") {
        dispatchPrecondition(condition: .onQueue(.main))
        generation = UUID()
        let wasRunning = isRunning
        isRunning = false
        pendingClicks.removeAll()
        volumeObservation?.invalidate(); volumeObservation = nil
        observers.forEach { $0.cancel() }; observers = []
        if wasRunning { restoreOriginalVolume() }
        originalVolume = nil
        originalOutputIDs = []
        restoreDeadline = nil
        volumeView.removeFromSuperview()
        for (command, target, enabled) in registrations {
            command.removeTarget(target)
            command.isEnabled = enabled
        }
        registrations = []
        player?.stop(); player?.delegate = nil; player = nil
        if installedInfo {
            MPNowPlayingInfoCenter.default().nowPlayingInfo = previousInfo
            installedInfo = false
        }
        previousInfo = nil
        if acquired {
            do { try PlaybackAudioSession.shared.release(token); acquired = false }
            catch {
                publish("\(reason)；音频会话释放失败：\(error.localizedDescription)，请点击停止重试")
                return
            }
        }
        publish(reason)
    }

    /// 会话释放失败时保留停止入口，不能开始下一轮。
    var needsStop: Bool { isRunning || acquired }

    /// 设置和自动化共用关闭入口；释放音频失败时把错误返回给调用方。
    func disable() throws {
        guard needsStop else { return }
        stop(reason: "按键监听已关闭")
        if acquired { throw ConfigurationError("音频会话未能释放，请再次关闭按键监听。") }
    }

    private func registerCommands() {
        let center = MPRemoteCommandCenter.shared()
        let commands: [(MPRemoteCommand, CarPlayInputButton)] = [
            (center.previousTrackCommand, .previousTrack), (center.nextTrackCommand, .nextTrack),
            (center.playCommand, .playPause), (center.pauseCommand, .playPause),
            (center.togglePlayPauseCommand, .playPause)
        ]
        let round = generation
        for (command, button) in commands {
            let enabled = command.isEnabled
            let target = command.addTarget { [weak self] _ in
                let receivedAt = DispatchTime.now()
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.isRunning, self.generation == round else { return }
                    self.handleInput(button, at: receivedAt)
                }
                return .success
            }
            registrations.append((command, target, enabled))
            command.isEnabled = true
        }
    }

    /// 只有配置了双击的按键才推迟单击；先处理超过窗口的上一击。
    private func handleInput(_ button: CarPlayInputButton, at receivedAt: DispatchTime) {
        let round = generation
        defer {
            if generation == round { restoreOriginalVolume() }
        }
        let single = CarPlayButtonBinding(button: button, doubleClick: false)
        let double = CarPlayButtonBinding(button: button, doubleClick: true)
        guard let doubleAction = mapping.action(for: double) else {
            performMapping(single)
            return
        }

        if let first = pendingClicks.removeValue(forKey: button) {
            if receivedAt <= first + doubleClickInterval {
                perform(doubleAction, binding: double)
                return
            }
            performMapping(single)
            guard isRunning, generation == round else { return }
        }

        pendingClicks[button] = receivedAt
        DispatchQueue.main.asyncAfter(deadline: receivedAt + doubleClickInterval) { [weak self] in
            guard let self, self.isRunning, self.generation == round,
                  self.pendingClicks[button] == receivedAt else { return }
            self.pendingClicks.removeValue(forKey: button)
            self.performMapping(single)
        }
    }

    private func performMapping(_ binding: CarPlayButtonBinding) {
        guard let action = mapping.action(for: binding) else {
            recordEvent(binding, action: nil, result: "未绑定操作")
            return
        }
        perform(action, binding: binding)
    }

    private func perform(_ action: CarPlayButtonAction, binding: CarPlayButtonBinding) {
        if let commands = action.eventCommands {
            let result = onCarPlayRequest?(action.title, commands) == true ? "已提交给 CarPlay" : "CarPlay 未就绪，未发送"
            recordEvent(binding, action: action, result: result)
        } else {
            stop(reason: "通过「\(binding.title)」关闭按键监听")
            recordEvent(binding, action: action, result: acquired ? "监听已关闭，音频会话释放失败" : "监听已关闭")
        }
    }

    private func recordEvent(_ binding: CarPlayButtonBinding, action: CarPlayButtonAction?, result: String) {
        events.insert(Event(time: Date(), binding: binding, action: action, result: result), at: 0)
        if events.count > 100 { events.removeLast() }
        if let action {
            RuntimeDiagnostics.shared.record("[按键监听] \(binding.title) → \(action.title) · \(result)")
        }
        NotificationCenter.default.post(name: Self.eventsChanged, object: self)
    }

    private func updateNowPlaying() {
        MPNowPlayingInfoCenter.default().nowPlayingInfo = [
            MPMediaItemPropertyTitle: "正在监听媒体按键",
            MPMediaItemPropertyArtist: "仪表投屏正在响应媒体按键映射的操作",
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue,
            MPNowPlayingInfoPropertyPlaybackRate: player?.isPlaying == true ? 1.0 : 0.0,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: 0.0
        ]
        installedInfo = true
    }

    private func observeAudio() {
        let session = AVAudioSession.sharedInstance()
        let round = generation
        previousVolume = session.outputVolume
        volumeObservation = session.observe(\.outputVolume, options: [.old, .new]) { [weak self] _, change in
            guard let volume = change.newValue else { return }
            let receivedAt = DispatchTime.now()
            let oldVolume = change.oldValue
            DispatchQueue.main.async { [weak self] in
                guard let self, self.isRunning, self.generation == round else { return }
                let previous = oldVolume ?? self.previousVolume
                self.previousVolume = volume
                guard self.isOnOriginalOutput else {
                    self.stop(reason: "音频输出已更换，监听已关闭；请重新开启")
                    return
                }
                if let deadline = self.restoreDeadline {
                    if DispatchTime.now() > deadline {
                        self.restoreDeadline = nil
                    } else if previous != volume, let original = self.originalVolume, abs(volume - original) < 0.0001 {
                        self.restoreDeadline = nil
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
        observers.append(AudioSessionNotificationObserver(AVAudioSession.interruptionNotification) { [weak self] note in
            guard let raw = (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? NSNumber)?.uintValue,
                  raw == AVAudioSession.InterruptionType.began.rawValue else { return }
            self?.stop(reason: "音频会话被中断，监听已关闭；请回到页面重新开启")
        })
        observers.append(AudioSessionNotificationObserver(AVAudioSession.mediaServicesWereResetNotification) { [weak self] _ in
            PlaybackAudioSession.shared.invalidate()
            self?.stop(reason: "系统媒体服务已重置，监听已关闭；请重新开启")
        })
        observers.append(AudioSessionNotificationObserver(AVAudioSession.mediaServicesWereLostNotification) { [weak self] _ in
            self?.stop(reason: "系统媒体服务已失效，监听已关闭；请重新开启")
        })
        observers.append(AudioSessionNotificationObserver(AVAudioSession.routeChangeNotification) { [weak self] _ in
            guard let self, !self.isOnOriginalOutput else { return }
            self.stop(reason: "音频输出已更换，监听已关闭；请重新开启")
        })
    }

    private var isOnOriginalOutput: Bool {
        return AVAudioSession.sharedInstance().currentRoute.outputs.map(\.uid) == originalOutputIDs
    }

    /// 保留系统滑块，只将它移出可见区域和无障碍导览。
    private func attachVolumeControl() {
        guard let host = volumeControlHost, volumeView.superview !== host else { return }
        volumeView.showsRouteButton = false
        volumeView.isUserInteractionEnabled = false
        volumeView.accessibilityElementsHidden = true
        host.addSubview(volumeView)
    }

    /// 尝试通过 MPVolumeView 的滑块还原音量，避免把原音量写入其他输出设备。
    private func restoreOriginalVolume() {
        guard let originalVolume, isOnOriginalOutput else { return }
        let current = AVAudioSession.sharedInstance().outputVolume
        guard abs(current - originalVolume) >= 0.0001 else { return }
        guard let slider = volumeView.subviews.compactMap({ $0 as? UISlider }).first else {
            RuntimeDiagnostics.shared.record("[按键监听] 系统音量滑块不可用，未能提交还原")
            return
        }
        restoreDeadline = .now() + .milliseconds(500)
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
            self.stop(reason: "静音音频解码失败：\(error?.localizedDescription ?? "未知错误")")
        }
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        DispatchQueue.main.async { [weak self, weak player] in
            guard let self, let player, self.player === player else { return }
            self.stop(reason: "静音播放器已结束，监听已关闭；请重新开启")
        }
    }

    deinit {
        volumeObservation?.invalidate()
        observers.forEach { $0.cancel() }
        for (command, target, enabled) in registrations { command.removeTarget(target); command.isEnabled = enabled }
        player?.stop()
        if installedInfo { MPNowPlayingInfoCenter.default().nowPlayingInfo = previousInfo }
        if acquired { try? PlaybackAudioSession.shared.release(token) }
    }
}
