import Foundation
import AVFoundation
import UIKit

/// 可选的独立静音播放器；生命周期由 CarPlay 或常驻设置决定，与真实音频/PiP 共享会话。
final class SilentAudioKeepAlive: NSObject, AVAudioPlayerDelegate {
    private let token = UUID()
    private var player: AVAudioPlayer?
    private var timer: Timer?
    private var observers: [NSObjectProtocol] = []
    private var requested = false
    private var interrupted = false
    private var acquired = false
    private var backgroundActivationDenied = false
    private var lastFailure = -Double.infinity
    private var recoveries = 0
    private var playedBefore = false
    private var reportedRunning = false
    var onLog: ((String) -> Void)?
    /// 实际播放状态变化时在主队列通知首页，不以保活开关代替运行状态。
    var onRunningChanged: ((Bool) -> Void)?

    /// 静音播放器已启动且没有被中断时才视为正在保活。
    var isRunning: Bool {
        requested && !interrupted && player?.isPlaying == true
    }

    var diagnosticSummary: String {
        "静音保活=\(requested) 播放=\(player?.isPlaying == true) 中断=\(interrupted) 等待前台激活=\(backgroundActivationDenied) 恢复次数=\(recoveries)"
    }

    func start() {
        dispatchPrecondition(condition: .onQueue(.main))
        guard !requested else { resumeIfNeeded(reason: "重复启动检查"); return }
        requested = true; interrupted = false; backgroundActivationDenied = false; recoveries = 0; playedBefore = false; lastFailure = -Double.infinity
        #if os(iOS)
        observe(AVAudioSession.interruptionNotification) { [weak self] note in self?.interruption(note) }
        observe(AVAudioSession.routeChangeNotification) { [weak self] _ in self?.resumeIfNeeded(reason: "音频路由变化") }
        observe(AVAudioSession.mediaServicesWereResetNotification) { [weak self] _ in
            guard let self, self.requested else { return }
            self.player?.stop(); self.player = nil
            PlaybackAudioSession.shared.invalidate()
            self.resumeIfNeeded(reason: "媒体服务重置")
        }
        #endif
        let timer = Timer(timeInterval: 2, repeats: true) { [weak self] _ in self?.resumeIfNeeded(reason: "播放检查") }
        RunLoop.main.add(timer, forMode: .common); self.timer = timer
        onLog?("静音音频保活已开启；一秒 PCM 静音无限循环，不改变音乐播放状态。")
        resumeIfNeeded(reason: "开启")
    }

    func stop() {
        dispatchPrecondition(condition: .onQueue(.main))
        defer { publishRunningState() }
        let wasRequested = requested
        requested = false; interrupted = false; backgroundActivationDenied = false
        timer?.invalidate(); timer = nil
        observers.forEach { NotificationCenter.default.removeObserver($0) }; observers = []
        player?.stop(); player?.delegate = nil; player = nil
        if acquired {
            do { try PlaybackAudioSession.shared.release(token); acquired = false }
            catch { onLog?("静音音频会话释放失败：\(error.localizedDescription)") }
        }
        if wasRequested { onLog?("静音音频保活已停止，恢复次数=\(recoveries)。") }
    }

    /// 只恢复已开启的静音播放器，不启动 CarPlay、不触发音乐播放。
    func resumeIfNeeded(reason: String) {
        dispatchPrecondition(condition: .onQueue(.main))
        defer { publishRunningState() }
        guard requested, !interrupted, player?.isPlaying != true else { return }
        if backgroundActivationDenied {
            guard UIApplication.shared.applicationState == .active else { return }
            backgroundActivationDenied = false
            onLog?("回到前台，重试此前被系统拒绝的静音音频激活；不重建仪表连接。")
        }
        do {
            try PlaybackAudioSession.shared.acquire(token, owner: .silentKeepAlive)
            acquired = true
            if player == nil {
                let candidate = try AVAudioPlayer(data: SilentAudioWave.make())
                candidate.numberOfLoops = -1; candidate.volume = 0; candidate.delegate = self
                player = candidate
            }
            guard player?.play() == true else { throw ConfigurationError("系统未启动静音播放器") }
            if playedBefore { recoveries += 1 }
            playedBefore = true
            onLog?("静音播放已启动（\(reason)）；\(diagnosticSummary)")
        } catch {
            let failure = error as NSError
            // !pla / !int：后台不具备开始播放或打断其它音频的资格，重复定时激活不会授予资格。
            if UIApplication.shared.applicationState != .active,
               failure.domain == NSOSStatusErrorDomain, [561015905, 560557684].contains(failure.code) {
                backgroundActivationDenied = true
                onLog?("系统拒绝后台初次音频激活（OSStatus=\(failure.code) app=\(UIApplication.shared.applicationState.rawValue)）；暂停后台定时重试，需回到 App 前台后重试。此时不能保证锁屏持续运行。")
            }
            if acquired {
                do { try PlaybackAudioSession.shared.release(token); acquired = false }
                catch { reportFailure("释放失败：\(error.localizedDescription)") }
            }
            reportFailure("启动失败（\(reason)）：\(error.localizedDescription)")
        }
    }

    private func reportFailure(_ message: String) {
        let now = ProcessInfo.processInfo.systemUptime
        guard now - lastFailure >= 30 else { return }
        lastFailure = now
        let retry = backgroundActivationDenied ? "等待回到 App 前台后重试" : "将等待后续播放检查"
        onLog?("静音音频保活\(message)；\(retry)。")
    }

    /// 只在实际运行状态变化时通知界面，定时检查不会重复启动指示动画。
    private func publishRunningState() {
        let running = isRunning
        guard reportedRunning != running else { return }
        reportedRunning = running
        onRunningChanged?(running)
    }

    private func observe(_ name: Notification.Name, handler: @escaping (Notification) -> Void) {
        observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main, using: handler))
    }

    #if os(iOS)
    private func interruption(_ note: Notification) {
        defer { publishRunningState() }
        guard requested, let raw = (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? NSNumber)?.uintValue,
              let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
        if type == .began {
            interrupted = true; player?.pause()
            PlaybackAudioSession.shared.invalidate()
            onLog?("静音播放被系统中断，暂停自动重试。")
        } else {
            let rawOptions = (note.userInfo?[AVAudioSessionInterruptionOptionKey] as? NSNumber)?.uintValue ?? 0
            let canResume = AVAudioSession.InterruptionOptions(rawValue: rawOptions).contains(.shouldResume)
            interrupted = !canResume
            if canResume { resumeIfNeeded(reason: "系统允许中断恢复") }
            else { onLog?("音频中断已结束但系统未允许恢复；静音播放保持暂停，可重新开关静音保活。") }
        }
    }
    #endif

    func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: Error?) {
        DispatchQueue.main.async { [weak self, weak player] in
            guard let self, let player, self.player === player, self.requested else { return }
            self.player?.stop(); self.player = nil
            self.publishRunningState()
            self.reportFailure("解码失败：\(error?.localizedDescription ?? "未知错误")")
        }
    }

    deinit {
        timer?.invalidate()
        observers.forEach { NotificationCenter.default.removeObserver($0) }
        player?.stop()
        if acquired { try? PlaybackAudioSession.shared.release(token) }
    }
}
