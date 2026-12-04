import Foundation
import AVFoundation
import UIKit

/// 仪表连接和 CarPlay 共用的静音播放器，与真实音频和画中画共享音频会话。
final class SilentAudioKeepAlive: NSObject, AVAudioPlayerDelegate, KeepAliveMethod {
    private enum Interruption {
        case none, waitingForEnd, resumeDenied
    }

    private let token = UUID()
    private var player: AVAudioPlayer?
    private var timer: Timer?
    private var observers: [AudioSessionNotificationObserver] = []
    private var requested = false
    private var interruptionState: Interruption = .none
    private var routeRecovery: DispatchWorkItem?
    private var listenerRecovery: DispatchWorkItem?
    private var didTryRouteRecovery = false
    private var interruptionTask: UIBackgroundTaskIdentifier = .invalid
    private var acquired = false
    private var backgroundActivationDenied = false
    private var lastFailure = -Double.infinity
    private var recoveries = 0
    private var playedBefore = false
    private var reportedRunning = false
    var onLog: ((String) -> Void)?
    /// 仪表连接或 CarPlay 进行期间可为音频中断恢复申请有限执行时间。
    private var shouldBridgeInterruption = false
    /// 实际播放状态变化时在主队列通知首页，不以保活开关代替运行状态。
    var onRunningChanged: ((Bool) -> Void)?

    /// 静音播放器已启动且没有被中断时才视为正在保活。
    var isRunning: Bool {
        requested && interruptionState == .none && player?.isPlaying == true
    }

    var diagnosticSummary: String {
        "静音保活=\(requested) 播放=\(player?.isPlaying == true) 中断=\(interruptionState != .none) 等待前台激活=\(backgroundActivationDenied) 恢复次数=\(recoveries)"
    }

    func update(_ context: KeepAliveContext, event: KeepAliveEvent, reason: String) {
        shouldBridgeInterruption = context.sessionActive
        if event == .leavingForeground {
            if context.sessionActive { resumeIfNeeded(reason: reason) }
            return
        }
        guard context.silentAudioRequested else { stop(); return }
        start()
        if event == .enteredForeground { recoverAfterForegrounding() }
        onLog?("静音生命周期：\(reason)，会话=\(context.sessionActive)；\(diagnosticSummary)")
    }

    private func start() {
        dispatchPrecondition(condition: .onQueue(.main))
        guard !requested else { resumeIfNeeded(reason: "重复启动检查"); return }
        requested = true; interruptionState = .none; backgroundActivationDenied = false; recoveries = 0; playedBefore = false; lastFailure = -Double.infinity
        #if os(iOS)
        observe(AVAudioSession.interruptionNotification) { [weak self] note in self?.interruption(note) }
        observe(AVAudioSession.routeChangeNotification) { [weak self] note in self?.audioRouteChanged(note) }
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

    private func stop() {
        dispatchPrecondition(condition: .onQueue(.main))
        defer { publishRunningState() }
        let wasRequested = requested
        requested = false; interruptionState = .none; backgroundActivationDenied = false
        cancelInterruptionRecovery()
        timer?.invalidate(); timer = nil
        observers.forEach { $0.cancel() }; observers = []
        player?.stop(); player?.delegate = nil; player = nil
        if acquired {
            do { try PlaybackAudioSession.shared.release(token); acquired = false }
            catch { onLog?("静音音频会话释放失败：\(error.localizedDescription)") }
        }
        if wasRequested { onLog?("静音音频保活已停止，恢复次数=\(recoveries)。") }
    }

    /// 只恢复已开启的静音播放器，不启动 CarPlay、不触发音乐播放。
    private func resumeIfNeeded(reason: String, mixOnly: Bool = false) {
        dispatchPrecondition(condition: .onQueue(.main))
        defer { publishRunningState() }
        guard requested, interruptionState == .none, player?.isPlaying != true else { return }
        if backgroundActivationDenied {
            guard UIApplication.shared.applicationState == .active else { return }
            backgroundActivationDenied = false
            onLog?("回到前台，重试此前被系统拒绝的静音音频激活；不重建仪表连接。")
        }
        var acquiredForAttempt = false
        do {
            try PlaybackAudioSession.shared.acquire(token, owner: .silentKeepAlive, mixOnly: mixOnly)
            acquired = true
            acquiredForAttempt = true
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
            // !pla / !int / !pri：系统拒绝后台播放或打断其他音频时，停止后台重试。
            if UIApplication.shared.applicationState != .active,
               failure.domain == NSOSStatusErrorDomain, [561015905, 560557684, 561017449].contains(failure.code) {
                backgroundActivationDenied = true
                onLog?("系统拒绝后台音频激活（OSStatus=\(failure.code) app=\(UIApplication.shared.applicationState.rawValue)）；暂停后台重试，需回到 App 前台后重试。此时不能保证锁屏持续运行。")
            }
            if acquiredForAttempt {
                do { try PlaybackAudioSession.shared.release(token); acquired = false }
                catch { reportFailure("释放失败：\(error.localizedDescription)") }
            }
            reportFailure("启动失败（\(reason)）：\(error.localizedDescription)")
        }
    }

    /// 回到前台后补一次缺失的中断恢复，尊重系统已明确禁止恢复的状态。
    private func recoverAfterForegrounding() {
        #if os(iOS)
        guard UIApplication.shared.applicationState == .active,
              interruptionState == .waitingForEnd,
              !AVAudioSession.sharedInstance().currentRoute.outputs.contains(where: { $0.portType == .bluetoothHFP }) else { return }
        cancelInterruptionRecovery()
        tryRecoverWithMixing(reason: "返回前台")
        #endif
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
        observers.append(AudioSessionNotificationObserver(name, handler: handler))
    }

    /// 等监听释放独占会话和蓝牙输出稳定后，只补一次混音激活。
    func recoverAfterListenerInterruption() {
        #if os(iOS)
        dispatchPrecondition(condition: .onQueue(.main))
        guard requested, playedBefore, shouldBridgeInterruption, !backgroundActivationDenied,
              listenerRecovery == nil else { return }
        routeRecovery?.cancel(); routeRecovery = nil
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.listenerRecovery = nil
            defer {
                if self.isRunning || self.interruptionState == .resumeDenied { self.endInterruptionTask() }
            }
            guard self.interruptionState != .none,
                  !AVAudioSession.sharedInstance().currentRoute.outputs.contains(where: { $0.portType == .bluetoothHFP }) else { return }
            self.tryRecoverWithMixing(reason: "按键监听因中断已释放音频会话")
        }
        listenerRecovery = work
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(750), execute: work)
        #endif
    }

    #if os(iOS)
    private func audioRouteChanged(_ note: Notification) {
        guard interruptionState == .waitingForEnd else {
            resumeIfNeeded(reason: "音频路由变化")
            return
        }
        let previous = note.userInfo?[AVAudioSessionRouteChangePreviousRouteKey] as? AVAudioSessionRouteDescription
        guard listenerRecovery == nil, !didTryRouteRecovery, !backgroundActivationDenied,
              previous?.outputs.contains(where: { $0.portType == .bluetoothHFP }) == true,
              AVAudioSession.sharedInstance().currentRoute.outputs.contains(where: { $0.portType == .bluetoothA2DP }) else { return }
        routeRecovery?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.routeRecovery = nil
            guard self.interruptionState == .waitingForEnd,
                  AVAudioSession.sharedInstance().currentRoute.outputs.contains(where: { $0.portType == .bluetoothA2DP }) else { return }
            self.didTryRouteRecovery = true
            self.tryRecoverWithMixing(reason: "蓝牙已从免提切回媒体输出")
            self.endInterruptionTask()
        }
        routeRecovery = work
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(350), execute: work)
    }

    /// 补偿恢复只申请混音，失败后保留此前的中断状态。
    private func tryRecoverWithMixing(reason: String) {
        guard requested, interruptionState != .none else { return }
        let previous = interruptionState
        interruptionState = .none
        onLog?("尝试以混音方式恢复静音保活（\(reason)）。")
        resumeIfNeeded(reason: reason, mixOnly: true)
        if !isRunning {
            interruptionState = previous
            onLog?("静音保活未恢复，等待系统结束中断或返回前台。")
        }
    }

    private func interruption(_ note: Notification) {
        defer { publishRunningState() }
        guard requested, let raw = (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? NSNumber)?.uintValue,
              let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
        if type == .began {
            interruptionState = .waitingForEnd
            didTryRouteRecovery = false
            routeRecovery?.cancel(); routeRecovery = nil
            player?.pause()
            PlaybackAudioSession.shared.invalidate()
            onLog?("静音播放被系统中断，暂停自动重试。")
            if interruptionTask == .invalid, playedBefore, shouldBridgeInterruption {
                interruptionTask = UIApplication.shared.beginBackgroundTask(withName: "DashCastAudioInterruption") { [weak self] in
                    self?.cancelInterruptionRecovery()
                    self?.onLog?("音频中断恢复的有限后台时间已结束。")
                }
            }
        } else {
            // 混音已经恢复时，迟到的结束通知不能把它重新标记为暂停。
            if isRunning { cancelInterruptionRecovery(); return }
            let rawOptions = (note.userInfo?[AVAudioSessionInterruptionOptionKey] as? NSNumber)?.uintValue ?? 0
            let canResume = AVAudioSession.InterruptionOptions(rawValue: rawOptions).contains(.shouldResume)
            interruptionState = canResume ? .none : .resumeDenied
            routeRecovery?.cancel(); routeRecovery = nil
            if canResume {
                let mixOnly = listenerRecovery != nil
                resumeIfNeeded(reason: "系统允许中断恢复", mixOnly: mixOnly)
                cancelInterruptionRecovery()
            } else if listenerRecovery == nil {
                endInterruptionTask()
                onLog?("音频中断已结束但系统未允许恢复；静音播放保持暂停。")
            } else {
                onLog?("音频中断结束后未收到恢复提示；等待按键监听释放后的混音检查。")
            }
        }
    }
    #endif

    private func cancelInterruptionRecovery() {
        routeRecovery?.cancel(); routeRecovery = nil
        listenerRecovery?.cancel(); listenerRecovery = nil
        endInterruptionTask()
    }

    private func endInterruptionTask() {
        guard interruptionTask != .invalid else { return }
        let task = interruptionTask
        interruptionTask = .invalid
        UIApplication.shared.endBackgroundTask(task)
    }

    func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: Error?) {
        DispatchQueue.main.async { [weak self, weak player] in
            guard let self, let player, self.player === player, self.requested else { return }
            self.player?.stop(); self.player = nil
            self.publishRunningState()
            self.reportFailure("解码失败：\(error?.localizedDescription ?? "未知错误")")
        }
    }

    deinit {
        routeRecovery?.cancel()
        listenerRecovery?.cancel()
        let task = interruptionTask
        if task != .invalid {
            DispatchQueue.main.async { UIApplication.shared.endBackgroundTask(task) }
        }
        timer?.invalidate()
        observers.forEach { $0.cancel() }
        player?.stop()
        if acquired { try? PlaybackAudioSession.shared.release(token) }
    }
}
