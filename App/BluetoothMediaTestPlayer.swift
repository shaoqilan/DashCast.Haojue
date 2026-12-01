import UIKit
import AVFoundation
import MediaPlayer

/// 独立播放可听测试旋律，共用混音会话，但不控制静音保活播放器。
final class BluetoothMediaTestPlayer: NSObject, AVAudioPlayerDelegate {
    private let token = UUID()
    private var player: AVAudioPlayer?
    private var acquired = false
    private var enabled = false
    private var interrupted = false
    private var resumeAfterInterruption = false
    private var track = 0
    private var received = 0
    private var lastCommand = "无"
    private var observers: [NSObjectProtocol] = []
    private var errorText: String?
    var onChange: (() -> Void)?

    var isPlaying: Bool { player?.isPlaying == true }
    var title: String { "测试旋律 \(track + 1)" }
    var status: String {
        let state = errorText ?? (interrupted ? "被系统中断" : isPlaying ? "正在播放" : enabled ? "已暂停" : "已停止")
        return "\(state) · 蓝牙/系统命令 \(received) 次\n最近命令：\(lastCommand)"
    }

    override init() {
        super.init()
        observers.append(NotificationCenter.default.addObserver(forName: AVAudioSession.interruptionNotification,
            object: nil, queue: .main) { [weak self] in self?.handleInterruption($0) })
        observers.append(NotificationCenter.default.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification,
            object: nil, queue: .main) { [weak self] _ in
                guard let self, self.enabled else { return }
                self.stop()
                self.log("媒体服务重置，测试已停止，请手动重新播放。")
            })
    }

    /// 只切换测试播放器，不改变静音保活的请求或播放状态。
    func toggle() {
        if isPlaying { pause() } else { _ = play() }
    }

    /// 使用共享的混音播放会话启动测试音频，并发布测试曲目信息。
    @discardableResult
    func play() -> Bool {
        dispatchPrecondition(condition: .onQueue(.main))
        guard !interrupted else { return false }
        do {
            try PlaybackAudioSession.shared.acquire(token, owner: .playback)
            acquired = true
            if player == nil {
                let candidate = try AVAudioPlayer(data: Self.wave(track: track))
                candidate.numberOfLoops = -1
                candidate.volume = 0.2
                candidate.delegate = self
                player = candidate
            }
            guard player?.play() == true else { throw ConfigurationError("系统未启动测试播放器") }
            enabled = true; errorText = nil
            publishNowPlaying()
            log("播放 \(title)，混音=\(AVAudioSession.sharedInstance().categoryOptions.contains(.mixWithOthers))；只播放测试音频，不操作静音保活。")
            onChange?()
            return true
        } catch {
            stop()
            errorText = "播放失败"
            log("启动失败：\(error.localizedDescription)")
            onChange?()
            return false
        }
    }

    /// 暂停测试音频，保留测试曲目和会话以便后续恢复。
    func pause() {
        resumeAfterInterruption = false
        player?.pause()
        publishNowPlaying()
        log("测试播放器已暂停；静音保活不变。")
        onChange?()
    }

    /// 停止测试并只释放本实例的音频占用，不停用其他使用者的会话。
    func stop() {
        enabled = false; interrupted = false; resumeAfterInterruption = false
        player?.stop(); player?.delegate = nil; player = nil
        if acquired {
            do { try PlaybackAudioSession.shared.release(token); acquired = false }
            catch { log("释放测试音频占用失败：\(error.localizedDescription)") }
        }
        let center = MPNowPlayingInfoCenter.default()
        if center.nowPlayingInfo?[MPNowPlayingInfoPropertyExternalContentIdentifier] as? String == token.uuidString {
            center.nowPlayingInfo = nil
        }
        errorText = nil
        log("测试播放器已停止；静音保活不变。")
        onChange?()
    }

    /// 切换两首生成的旋律，保留当前播放或暂停状态。
    func changeTrack() {
        let wasPlaying = isPlaying
        track = 1 - track
        player?.stop(); player?.delegate = nil; player = nil
        if wasPlaying { _ = play() } else { publishNowPlaying(); onChange?() }
        log("切换到 \(title)。")
    }

    /// 仅在手动开启测试后接管支持的命令；返回真实处理结果。
    func handleCommand(_ name: String) -> MPRemoteCommandHandlerStatus {
        dispatchPrecondition(condition: .onQueue(.main))
        guard enabled else { return .commandFailed }
        received += 1; lastCommand = name
        log("收到媒体命令：\(name)，累计=\(received)；命令来源不能区分仪表与系统控件。")
        defer { onChange?() }
        switch name {
        case "播放": return play() ? .success : .commandFailed
        case "暂停": pause(); return .success
        case "停止": stop(); return .success
        case "播放/暂停":
            if isPlaying { pause(); return .success }
            return play() ? .success : .commandFailed
        case "下一首", "上一首": changeTrack(); return errorText == nil ? .success : .commandFailed
        default: return .commandFailed
        }
    }

    /// 发布本测试播放器的元数据，不把元数据写入成功视为已获得媒体命令。
    private func publishNowPlaying() {
        guard enabled else { return }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = [
            MPMediaItemPropertyTitle: title,
            MPMediaItemPropertyArtist: "仪表投屏 · 蓝牙按键测试",
            MPMediaItemPropertyPlaybackDuration: player?.duration ?? 4,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: player?.currentTime ?? 0,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? 1.0 : 0.0,
            MPNowPlayingInfoPropertyExternalContentIdentifier: token.uuidString
        ]
    }

    /// 系统允许后才恢复中断前正在播放的测试音频，不干预保活的独立恢复逻辑。
    private func handleInterruption(_ note: Notification) {
        guard enabled, let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
        if type == .began {
            resumeAfterInterruption = isPlaying
            interrupted = true
            player?.pause()
            PlaybackAudioSession.shared.invalidate()
            publishNowPlaying()
            onChange?()
        } else {
            interrupted = false
            let rawOptions = note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
            let resume = resumeAfterInterruption && AVAudioSession.InterruptionOptions(rawValue: rawOptions).contains(.shouldResume)
            resumeAfterInterruption = false
            if resume { _ = play() } else { publishNowPlaying(); onChange?() }
        }
    }

    func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: Error?) {
        DispatchQueue.main.async { [weak self, weak player] in
            guard let self, let player, self.player === player else { return }
            self.stop()
            self.errorText = "音频解码失败"
            self.log("解码失败：\(error?.localizedDescription ?? "未知错误")")
            self.onChange?()
        }
    }

    private func log(_ message: String) {
        DiagnosticFileLog.shared.append("[蓝牙播放器测试] " + message)
    }

    /// 生成四秒单声道 PCM 旋律，用淡入淡出避免音符边界的爆音。
    private static func wave(track: Int) -> Data {
        let rate = 22_050
        let notes: [Double] = track == 0 ? [261.63, 329.63, 392, 523.25, 392, 329.63, 293.66, 261.63]
            : [392, 349.23, 329.63, 293.66, 329.63, 349.23, 440, 392]
        var samples = Data(capacity: rate * 4 * 2)
        for index in 0..<(rate * 4) {
            let time = Double(index) / Double(rate)
            let phase = time.truncatingRemainder(dividingBy: 0.5)
            let envelope = max(0, min(1, min(phase / 0.02, (0.45 - phase) / 0.03)))
            let value = Int16(sin(2 * Double.pi * notes[min(7, Int(time * 2))] * time) * envelope * 12_000)
            let bits = UInt16(bitPattern: value)
            samples.append(UInt8(truncatingIfNeeded: bits)); samples.append(UInt8(truncatingIfNeeded: bits >> 8))
        }
        var result = Data("RIFF".utf8)
        func append(_ value: UInt32, bytes: Int = 4) {
            result.append(contentsOf: (0..<bytes).map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) })
        }
        append(36 + UInt32(samples.count)); result.append(Data("WAVEfmt ".utf8))
        append(16); append(1, bytes: 2); append(1, bytes: 2)
        append(UInt32(rate)); append(UInt32(rate * 2)); append(2, bytes: 2); append(16, bytes: 2)
        result.append(Data("data".utf8)); append(UInt32(samples.count)); result.append(samples)
        return result
    }

    deinit {
        observers.forEach { NotificationCenter.default.removeObserver($0) }
        player?.stop()
        if acquired { try? PlaybackAudioSession.shared.release(token) }
    }
}

/// 首页设置卡片下方的独立测试播放器，按钮操作与系统命令计数分开。
final class BluetoothMediaTestView: UIView {
    let previous = UIButton(type: .system), playPause = UIButton(type: .system)
    let stop = UIButton(type: .system), nextTrackButton = UIButton(type: .system)
    private let trackLabel = UILabel(), statusLabel = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .white.withAlphaComponent(0.8); layer.cornerRadius = 24
        let heading = UILabel(); heading.text = "蓝牙按键测试"; heading.font = .systemFont(ofSize: 20, weight: .semibold)
        trackLabel.font = .systemFont(ofSize: 16, weight: .medium)
        statusLabel.font = .systemFont(ofSize: 13); statusLabel.textColor = .secondaryLabel; statusLabel.numberOfLines = 0
        let explanation = UILabel(); explanation.text = "播放可听旋律，使用混音；蓝牙命令仅控制此播放器，静音保活保持独立。"; explanation.numberOfLines = 0
        explanation.font = .systemFont(ofSize: 13); explanation.textColor = .secondaryLabel
        for (button, title) in [(previous, "上一首"), (playPause, "播放"), (stop, "停止"), (nextTrackButton, "下一首")] {
            var config = UIButton.Configuration.tinted(); config.title = title; config.cornerStyle = .capsule
            config.contentInsets = .init(top: 12, leading: 4, bottom: 12, trailing: 4)
            button.configuration = config
        }
        let controls = UIStackView(arrangedSubviews: [previous, playPause, stop, nextTrackButton]); controls.spacing = 6; controls.distribution = .fillEqually
        let stack = UIStackView(arrangedSubviews: [heading, explanation, trackLabel, controls, statusLabel])
        stack.axis = .vertical; stack.spacing = 12; stack.translatesAutoresizingMaskIntoConstraints = false; addSubview(stack)
        NSLayoutConstraint.activate([stack.topAnchor.constraint(equalTo: topAnchor, constant: 18),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -18), stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16)])
        update(title: "测试旋律 1", status: "已停止 · 蓝牙/系统命令 0 次\n最近命令：无", playing: false)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// 显示实际测试播放状态，不改变首页保活指示灯。
    func update(title: String, status: String, playing: Bool) {
        trackLabel.text = title; statusLabel.text = status
        playPause.configuration?.title = playing ? "暂停" : "播放"
    }
}
