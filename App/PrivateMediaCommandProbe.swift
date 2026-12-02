import AVFoundation
import MediaPlayer

/// 手动验证媒体命令主动接管；不创建播放器、不设置 Now Playing、不激活音频会话。
final class PrivateMediaCommandProbe {
    enum Strategy: Int {
        case registrationOnly, becomeActive, systemFallback
    }

    private let activation = PrivateNowPlayingActivation()
    private var registrations: [(MPRemoteCommand, Any, Bool)] = []
    private var observers: [AudioSessionNotificationObserver] = []
    private var generation = UUID()
    private var strategy: Strategy?
    private(set) var isRunning = false
    var mapsButtonsToCarPlay = true
    var onShortcutRequest: ((CarPlayShortcut) -> Bool)?
    var onState: ((String) -> Void)?
    var onEvent: ((String) -> Void)?

    /// 清理失败时保留停止入口，不能与上方静音测试并行运行。
    var needsStop: Bool { return isRunning || activation.needsCleanup }

    /// 每次手动启动至多调用一次选定方法，不后台重试或定时抢占。
    func start(strategy: Strategy) {
        dispatchPrecondition(condition: .onQueue(.main))
        guard !needsStop else { return }
        generation = UUID()
        self.strategy = strategy
        emit("开始独立验证；不创建播放器、不修改元数据、不主动激活音频会话。")
        emit(activation.availabilityReport())
        recordAudioSnapshot()
        isRunning = true
        registerCommands()
        observeAudio()
        if strategy != .registrationOnly {
            let method = strategy == .systemFallback ? "becomeActiveSystemFallback" : "becomeActive"
            emit("手动调用 \(method)，本轮只调用一次。")
            if let error = activation.activate(fallback: strategy == .systemFallback) {
                emit("调用未完成：\(error)")
                stop(reason: "验证调用失败")
                return
            }
            emit("\(method) 已返回；这不表示已取得媒体命令，也不证明其他音乐仍在播放。")
        } else {
            emit("仅注册命令处理器，不调用激活方法，用作对照。")
        }
        publish("验证运行中 · 等待真实媒体按键；请观察其他音乐是否继续播放")
    }

    /// 撤销处理器并清理本轮 fallback；不代替用户恢复或重启其他音乐应用。
    func stop(reason: String = "验证已停止") {
        dispatchPrecondition(condition: .onQueue(.main))
        let hadWork = needsStop
        generation = UUID()
        isRunning = false
        observers.forEach { $0.cancel() }; observers = []
        for (command, target, enabled) in registrations {
            command.removeTarget(target)
            command.isEnabled = enabled
        }
        registrations = []
        if activation.needsCleanup {
            emit("尝试清理本轮 system fallback。")
            if let error = activation.stopFallback() {
                emit("fallback 清理失败：\(error)；可再次点击停止验证重试。")
                publish("已停止接收 · fallback 未清理，请重试停止")
                return
            }
            emit("resignActiveSystemFallback 已返回。")
        }
        if hadWork {
            emit("本轮命令处理器已撤销。")
            if strategy == .becomeActive {
                emit("becomeActive 没有已确认的对称撤销方法，不推断原播放目标已恢复。")
            }
            recordAudioSnapshot()
        }
        strategy = nil
        publish(reason)
    }

    private func registerCommands() {
        let center = MPRemoteCommandCenter.shared()
        let commands: [(MPRemoteCommand, String, String)] = [
            (center.previousTrackCommand, "上一曲", "previous"),
            (center.nextTrackCommand, "下一曲", "next"),
            (center.playCommand, "播放", "play"),
            (center.pauseCommand, "暂停", "pause"),
            (center.togglePlayPauseCommand, "播放/暂停", "toggle"),
            (center.stopCommand, "停止", "stop")
        ]
        let round = generation
        for (command, name, action) in commands {
            let enabled = command.isEnabled
            let target = command.addTarget { [weak self] event in
                let timestamp = event.timestamp
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.isRunning, self.generation == round else { return }
                    var message = "收到 \(name)（\(action)），系统时间戳=\(timestamp)"
                    if self.mapsButtonsToCarPlay, let shortcut = CarPlayShortcut.mediaButtonMapping(for: action) {
                        let submitted = self.onShortcutRequest?(shortcut) == true
                        message += " · 映射 → \(shortcut.title) · " + (submitted ? "已提交 CarPlay 操作" : "CarPlay 未就绪，未发送")
                    }
                    self.emit(message)
                }
                return .success
            }
            registrations.append((command, target, enabled))
            command.isEnabled = true
        }
    }

    /// 只观察变化，不因其他音频开始或中断而自动重新激活。
    private func observeAudio() {
        observers.append(AudioSessionNotificationObserver(AVAudioSession.interruptionNotification) { [weak self] note in
            let type = (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? NSNumber)?.stringValue ?? "未知"
            self?.emit("音频中断通知 type=\(type)；只记录，不重新接管。")
        })
        observers.append(AudioSessionNotificationObserver(AVAudioSession.mediaServicesWereResetNotification) { [weak self] _ in
            self?.stop(reason: "系统媒体服务已重置，验证停止；请手动重新开启")
        })
    }

    private func recordAudioSnapshot() {
        let session = AVAudioSession.sharedInstance()
        emit("音频快照：otherAudioPlaying=\(session.isOtherAudioPlaying)，secondaryAudioHint=\(session.secondaryAudioShouldBeSilencedHint)；检测值不能代替听感验证。")
    }

    private func emit(_ message: String) {
        onEvent?(message)
        RuntimeDiagnostics.shared.record("[主动接管验证] " + message)
    }

    private func publish(_ state: String) {
        onState?(state)
        emit(state)
    }

    deinit {
        observers.forEach { $0.cancel() }
        for (command, target, enabled) in registrations {
            command.removeTarget(target)
            command.isEnabled = enabled
        }
        let cleanup = activation
        if cleanup.needsCleanup {
            if Thread.isMainThread { _ = cleanup.stopFallback() }
            else { DispatchQueue.main.async { _ = cleanup.stopFallback() } }
        }
    }
}
