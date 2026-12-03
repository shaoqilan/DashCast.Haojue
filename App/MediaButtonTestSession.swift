import AVFoundation
import MediaPlayer

/// 用静音播放器取得媒体会话，记录系统命令，并按实验开关映射 CarPlay 操作。
final class MediaButtonTestSession: NSObject, AVAudioPlayerDelegate {
    private let token = UUID()
    private var player: AVAudioPlayer?
    private var acquired = false
    private var generation = UUID()
    private var registrations: [(MPRemoteCommand, Any, Bool)] = []
    private var volumeObservation: NSKeyValueObservation?
    private var observers: [AudioSessionNotificationObserver] = []
    private var previousInfo: [String: Any]?
    private var previousVolume: Float = 0
    private var previousIntervals: ([NSNumber], [NSNumber])?
    private var installedInfo = false
    private(set) var isRunning = false
    var onState: ((String) -> Void)?
    var onEvent: ((String, String, Date) -> Void)?
    /// 只在测试运行且系统实际分发命令时映射，不自动开启 CarPlay。
    var mapsButtonsToCarPlay = true
    /// 返回值只表示首页已受理并提交发送，不代表手机已执行操作。
    var onShortcutRequest: ((CarPlayShortcut) -> Bool)?

    /// 重复启动保留当前测试；失败时清理本轮资源并将错误交给调用方。
    func start() throws {
        dispatchPrecondition(condition: .onQueue(.main))
        guard !isRunning else { return }
        guard !acquired else {
            throw ConfigurationError("上次测试的音频会话尚未释放，请在实验页停止测试后重试。")
        }
        generation = UUID()
        do {
            let candidate = try AVAudioPlayer(data: SilentAudioWave.make())
            candidate.numberOfLoops = -1
            candidate.volume = 0
            candidate.delegate = self
            try PlaybackAudioSession.shared.acquire(token, owner: .mediaCommandTest)
            acquired = true
            player = candidate
            previousInfo = MPNowPlayingInfoCenter.default().nowPlayingInfo
            registerCommands()
            guard candidate.play() else { throw ConfigurationError("系统未启动测试静音播放器") }
            isRunning = true
            updateNowPlaying()
            observeAudio()
            publish("监听已开启 · 静音播放中 · 已设置 Now Playing")
        } catch {
            stop(reason: "启动失败：\(error.localizedDescription)")
            throw error
        }
    }

    /// 释放自己的处理器和会话；其他音频使用者仍由共享会话管理。
    func stop(reason: String = "测试已停止") {
        dispatchPrecondition(condition: .onQueue(.main))
        generation = UUID()
        isRunning = false
        volumeObservation?.invalidate(); volumeObservation = nil
        observers.forEach { $0.cancel() }; observers = []
        for (command, target, enabled) in registrations {
            command.removeTarget(target)
            command.isEnabled = enabled
        }
        registrations = []
        if let intervals = previousIntervals {
            let center = MPRemoteCommandCenter.shared()
            center.skipForwardCommand.preferredIntervals = intervals.0
            center.skipBackwardCommand.preferredIntervals = intervals.1
            previousIntervals = nil
        }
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

    private func registerCommands() {
        let center = MPRemoteCommandCenter.shared()
        previousIntervals = (center.skipForwardCommand.preferredIntervals, center.skipBackwardCommand.preferredIntervals)
        center.skipForwardCommand.preferredIntervals = [15]
        center.skipBackwardCommand.preferredIntervals = [15]
        let commands: [(MPRemoteCommand, String, String)] = [
            (center.playCommand, "播放", "play"),
            (center.pauseCommand, "暂停", "pause"),
            (center.togglePlayPauseCommand, "播放/暂停", "toggle"),
            (center.stopCommand, "停止", "stop"),
            (center.nextTrackCommand, "下一曲", "next"),
            (center.previousTrackCommand, "上一曲", "previous"),
            (center.seekForwardCommand, "快进", "seekForward"),
            (center.seekBackwardCommand, "快退", "seekBackward"),
            (center.skipForwardCommand, "向前跳转", "skipForward"),
            (center.skipBackwardCommand, "向后跳转", "skipBackward"),
            (center.changePlaybackPositionCommand, "调整进度", "position"),
            (center.changePlaybackRateCommand, "播放速度", "rate"),
            (center.changeRepeatModeCommand, "循环模式", "repeat"),
            (center.changeShuffleModeCommand, "随机模式", "shuffle"),
            (center.ratingCommand, "评分", "rating"),
            (center.likeCommand, "喜欢", "like"),
            (center.dislikeCommand, "不喜欢", "dislike"),
            (center.bookmarkCommand, "书签", "bookmark"),
            (center.enableLanguageOptionCommand, "启用语言", "enableLanguage"),
            (center.disableLanguageOptionCommand, "禁用语言", "disableLanguage")
        ]
        let round = generation
        for (command, name, action) in commands {
            let enabled = command.isEnabled
            let target = command.addTarget { [weak self] event in
                let receivedAt = Date()
                let detail = Self.describe(event)
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.isRunning, self.generation == round else { return }
                    let mapping = self.mapCommand(action)
                    let suffix = mapping.map { " · " + $0 } ?? ""
                    self.onEvent?(name, "\(action) · \(detail)\(suffix)", receivedAt)
                    if mapping == nil { self.handle(action) }
                }
                // 测试消费命令；开启映射时交给 CarPlay，其他命令操作本页静音播放器。
                return .success
            }
            registrations.append((command, target, enabled))
            command.isEnabled = true
        }
    }

    /// 映射操作不切换静音播放，避免播放键触发确认后丢失媒体按键接收。
    private func mapCommand(_ action: String) -> String? {
        guard mapsButtonsToCarPlay, let shortcut = CarPlayShortcut.mediaButtonMapping(for: action) else { return nil }
        let submitted = onShortcutRequest?(shortcut) == true
        return "映射 → \(shortcut.title) · " + (submitted ? "已提交 CarPlay 操作" : "CarPlay 未就绪，未发送")
    }

    private func handle(_ action: String) {
        switch action {
        case "play":
            guard player?.play() == true else { stop(reason: "测试播放器恢复失败，请重新开启"); return }
        case "pause": player?.pause()
        case "toggle":
            if player?.isPlaying == true { player?.pause() }
            else if player?.play() != true { stop(reason: "测试播放器恢复失败，请重新开启"); return }
        case "stop": player?.pause(); player?.currentTime = 0
        default: break
        }
        updateNowPlaying()
        publish(player?.isPlaying == true ? "监听已开启 · 静音播放中" : "监听已开启 · 静音已暂停；可按播放键或重新开启测试")
    }

    private func updateNowPlaying() {
        MPNowPlayingInfoCenter.default().nowPlayingInfo = [
            MPMediaItemPropertyTitle: "DashCast 媒体按键测试",
            MPMediaItemPropertyArtist: "操作手把、耳机或控制中心，查看按键记录",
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
        volumeObservation = session.observe(\.outputVolume, options: [.new]) { [weak self] _, change in
            guard let volume = change.newValue else { return }
            let receivedAt = Date()
            DispatchQueue.main.async { [weak self] in
                guard let self, self.isRunning, self.generation == round, volume != self.previousVolume else { return }
                let name = volume > self.previousVolume ? "音量增大" : "音量减小"
                let detail = String(format: "outputVolume：%.0f%% → %.0f%%（音量变化，无法确定物理按键来源）", self.previousVolume * 100, volume * 100)
                self.previousVolume = volume
                self.onEvent?(name, detail, receivedAt)
            }
        }
        observers.append(AudioSessionNotificationObserver(AVAudioSession.interruptionNotification) { [weak self] note in
            guard let raw = (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? NSNumber)?.uintValue,
                  raw == AVAudioSession.InterruptionType.began.rawValue else { return }
            self?.stop(reason: "音频会话被中断，测试已停止；请回到页面重新开启")
        })
        observers.append(AudioSessionNotificationObserver(AVAudioSession.mediaServicesWereResetNotification) { [weak self] _ in
            PlaybackAudioSession.shared.invalidate()
            self?.stop(reason: "系统媒体服务已重置，测试已停止；请重新开启")
        })
    }

    private static func describe(_ event: MPRemoteCommandEvent) -> String {
        var detail = "系统时间戳=\(event.timestamp)"
        if let value = event as? MPSeekCommandEvent { detail += " 阶段=\(value.type == .beginSeeking ? "开始" : "结束")" }
        if let value = event as? MPSkipIntervalCommandEvent { detail += " 间隔=\(value.interval)秒" }
        if let value = event as? MPChangePlaybackPositionCommandEvent { detail += " 目标进度=\(value.positionTime)秒" }
        if let value = event as? MPChangePlaybackRateCommandEvent { detail += " 速度=\(value.playbackRate)" }
        if let value = event as? MPChangeRepeatModeCommandEvent { detail += " 循环模式=\(value.repeatType.rawValue)" }
        if let value = event as? MPChangeShuffleModeCommandEvent { detail += " 随机模式=\(value.shuffleType.rawValue)" }
        if let value = event as? MPRatingCommandEvent { detail += " 评分=\(value.rating)" }
        if let value = event as? MPFeedbackCommandEvent { detail += " 负面反馈=\(value.isNegative)" }
        if let value = event as? MPChangeLanguageOptionCommandEvent { detail += " 语言=\(value.languageOption.identifier)" }
        return detail
    }

    private func publish(_ state: String) {
        onState?(state)
        RuntimeDiagnostics.shared.record("[媒体按键测试] " + state)
    }

    func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: Error?) {
        DispatchQueue.main.async { [weak self, weak player] in
            guard let self, let player, self.player === player else { return }
            self.stop(reason: "静音音频解码失败：\(error?.localizedDescription ?? "未知错误")")
        }
    }

    deinit {
        volumeObservation?.invalidate()
        observers.forEach { $0.cancel() }
        for (command, target, enabled) in registrations { command.removeTarget(target); command.isEnabled = enabled }
        if let intervals = previousIntervals {
            MPRemoteCommandCenter.shared().skipForwardCommand.preferredIntervals = intervals.0
            MPRemoteCommandCenter.shared().skipBackwardCommand.preferredIntervals = intervals.1
        }
        player?.stop()
        if installedInfo { MPNowPlayingInfoCenter.default().nowPlayingInfo = previousInfo }
        if acquired { try? PlaybackAudioSession.shared.release(token) }
    }
}
