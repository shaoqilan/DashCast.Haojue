import UIKit
import AVKit
import AVFoundation

/// 以真实 CarPlay 视频提供画中画播放和系统支持的后台媒体运行。
final class CarPlayPictureInPicture: NSObject, AVPictureInPictureControllerDelegate, AVPictureInPictureSampleBufferPlaybackDelegate {
    private var controller: AVPictureInPictureController?
    private var observation: NSKeyValueObservation?
    private var enabled = false
    private var hasVideo = false
    private var starting = false
    private var userStopped = false
    private var paused = false
    private var backgroundRequested = false
    private var inlineCompletion: (() -> Void)?
    private let audioSessionToken = UUID()
    private var suspendedObservation: NSKeyValueObservation?
    private var audioObservers: [AudioSessionNotificationObserver] = []
    private weak var sourceLayer: AVSampleBufferDisplayLayer?
    var onStarted: (() -> Void)?
    var onStateChanged: (() -> Void)?
    var onLog: ((String) -> Void)?
    var onPlaybackChanged: ((Bool) -> Void)?
    var onRestore: (() -> Void)?
    var onBackgroundPlaybackStopped: (() -> Void)?
    var isActive: Bool { controller?.isPictureInPictureActive == true }
    var isStarting: Bool { starting }
    var isSuspended: Bool { controller?.isPictureInPictureSuspended == true }
    func resumeInForeground() {
        backgroundRequested = false
        guard enabled else { return }
        paused = false; onPlaybackChanged?(true); controller?.invalidatePlaybackState()
        returnToInline { [weak self] in self?.onPlaybackChanged?(true) }
    }
    /// 归还 PiP 使用的视频层，并清除本次手动开启请求。
    func returnToInline(completion: @escaping () -> Void) {
        backgroundRequested = false
        guard isActive || starting else { completion(); return }
        inlineCompletion = completion; userStopped = true
        if isActive { controller?.stopPictureInPicture() }
    }
    private func finishReturningInline() {
        let completion = inlineCompletion; inlineCompletion = nil; completion?()
    }

    func attach(to layer: AVSampleBufferDisplayLayer) {
        sourceLayer = layer
        guard AVPictureInPictureController.isPictureInPictureSupported() else {
            onLog?("当前设备不支持视频画中画，无法使用画中画后台播放。")
            return
        }
        let source = AVPictureInPictureController.ContentSource(sampleBufferDisplayLayer: layer, playbackDelegate: self)
        let controller = AVPictureInPictureController(contentSource: source)
        self.controller = controller
        audioObservers.forEach { $0.cancel() }
        audioObservers = [
            AudioSessionNotificationObserver(AVAudioSession.interruptionNotification) { [weak self] in self?.audioInterrupted($0) },
            AudioSessionNotificationObserver(AVAudioSession.mediaServicesWereResetNotification) { [weak self] _ in self?.mediaReset() }
        ]
        suspendedObservation = controller.observe(\.isPictureInPictureSuspended, options: [.new]) { _, change in
            RuntimeDiagnostics.shared.record("PiP 系统挂起状态：\(change.newValue == true)")
        }
        controller.delegate = self
        controller.requiresLinearPlayback = true
        observation = controller.observe(\.isPictureInPicturePossible, options: [.new]) { [weak self] _, _ in
            DispatchQueue.main.async { self?.tryStart() }
        }
    }

    func configure(enabled: Bool) {
        self.enabled = enabled; userStopped = false
        controller?.canStartPictureInPictureAutomaticallyFromInline = false
        if !enabled { stop(); return }
    }

    func videoArrived() {
        guard !hasVideo else { return }
        hasVideo = true; controller?.invalidatePlaybackState()
        tryStart()
    }

    /// 仅响应预览区按钮；进入后台和新帧到达均不能自行开启画中画。
    func startManually() -> Bool {
        guard enabled, hasVideo, let controller else { return false }
        do {
            try PlaybackAudioSession.shared.acquire(audioSessionToken, owner: .pictureInPicture)
        } catch { onLog?("画中画媒体会话准备失败：\(error.localizedDescription)"); return false }
        guard controller.isPictureInPicturePossible else {
            try? PlaybackAudioSession.shared.release(audioSessionToken)
            return false
        }
        backgroundRequested = true
        userStopped = false
        paused = false
        onPlaybackChanged?(true)
        controller.invalidatePlaybackState()
        recordState("用户点击开启")
        tryStart()
        return starting || isActive
    }

    private func tryStart() {
        // 请求标记仅由手动按钮设置，返回前台或关闭时清除。
        guard enabled, backgroundRequested,
              hasVideo, !userStopped, !starting, !isActive,
              let controller, controller.isPictureInPicturePossible else { return }
        do {
            try PlaybackAudioSession.shared.acquire(audioSessionToken, owner: .pictureInPicture)
            starting = true
            onStateChanged?()
            recordState("请求启动")
            controller.startPictureInPicture()
        } catch { onLog?("画中画媒体会话启动失败：\(error.localizedDescription)") }
    }

    /// 记录后台接管所需的系统和显示层状态，不记录认证或业务数据。
    private func recordState(_ event: String) {
        let layerError = sourceLayer?.error.map { "\(($0 as NSError).domain)/\(($0 as NSError).code)" } ?? "无"
        RuntimeDiagnostics.shared.record("PiP \(event) app=\(UIApplication.shared.applicationState.rawValue) possible=\(controller?.isPictureInPicturePossible == true) active=\(isActive) starting=\(starting) video=\(hasVideo) paused=\(paused) layer=\(sourceLayer?.status.rawValue ?? -1) error=\(layerError)")
    }

    /// 保留有限层级的底层错误码，便于区分 AVKit 包装错误的实际来源。
    private func errorChain(_ error: Error) -> String {
        var current = error as NSError
        var parts: [String] = []
        for _ in 0..<4 {
            parts.append("\(current.domain)/\(current.code)")
            guard let underlying = current.userInfo[NSUnderlyingErrorKey] as? NSError else { break }
            current = underlying
        }
        return parts.joined(separator: " → ")
    }

    func stop() {
        inlineCompletion = nil
        enabled = false; hasVideo = false; starting = false; paused = false; backgroundRequested = false
        controller?.canStartPictureInPictureAutomaticallyFromInline = false
        controller?.stopPictureInPicture()
        try? PlaybackAudioSession.shared.release(audioSessionToken)
        onStateChanged?()
    }

    func pictureInPictureControllerWillStartPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
        // 跟踪系统实际开始启动的回调，防止用户重复请求。
        starting = true
        recordState("系统开始接管")
    }
    func pictureInPictureControllerDidStartPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
        starting = false
        onStateChanged?()
        // 过渡期间 UIKit 仍可能报告 active；只有已返回前台或明确关闭时才收回。
        if inlineCompletion != nil || !enabled || !backgroundRequested {
            pictureInPictureController.stopPictureInPicture(); return
        }
        RuntimeDiagnostics.shared.record("PiP 已实际启动")
        onStarted?()
        onLog?("CarPlay 真实视频画中画已启动，可切换应用后检查亿连接收端是否持续更新。")
    }
    func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController, failedToStartPictureInPictureWithError error: Error) {
        starting = false; userStopped = true
        backgroundRequested = false
        try? PlaybackAudioSession.shared.release(audioSessionToken)
        onStateChanged?()
        if UIApplication.shared.applicationState == .background { onBackgroundPlaybackStopped?() }
        let detail = errorChain(error)
        RuntimeDiagnostics.shared.record("PiP 启动失败 \(detail)")
        recordState("接管失败")
        onLog?("画中画启动失败：\(detail)：\(error.localizedDescription)。此次未取得画中画后台播放，有限后台时间结束后可能断开；请返回应用检查连接，断开后手动开启 CarPlay。")
        finishReturningInline()
    }
    func pictureInPictureControllerDidStopPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
        defer { finishReturningInline() }
        starting = false; userStopped = true
        backgroundRequested = false
        try? PlaybackAudioSession.shared.release(audioSessionToken)
        onStateChanged?()
        RuntimeDiagnostics.shared.record("PiP 停止，应用状态 \(UIApplication.shared.applicationState.rawValue)")
        guard enabled else { return }
        if UIApplication.shared.applicationState != .background {
            paused = false
            onPlaybackChanged?(true)
            pictureInPictureController.invalidatePlaybackState()
            onLog?("画中画已结束，继续应用内实时显示；可通过预览右下角按钮重新开启。")
        } else {
            onBackgroundPlaybackStopped?()
            onLog?("画中画在后台停止，iOS 可能暂停视频；请回到应用重新开启。")
        }
    }
    func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController,
        restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void) {
        if inlineCompletion != nil { completionHandler(true); return }
        onRestore?(); completionHandler(true)
    }
    func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController, setPlaying playing: Bool) {
        // 关闭浮窗返回应用时，系统的暂停回调不能关闭前台显示层。
        paused = !playing && UIApplication.shared.applicationState == .background
        RuntimeDiagnostics.shared.record("PiP setPlaying=\(playing)，后台暂停=\(paused)")
        onPlaybackChanged?(!paused)
    }
    func pictureInPictureControllerTimeRangeForPlayback(_ pictureInPictureController: AVPictureInPictureController) -> CMTimeRange {
        hasVideo ? CMTimeRange(start: .zero, duration: .positiveInfinity) : .invalid
    }
    func pictureInPictureControllerIsPlaybackPaused(_ pictureInPictureController: AVPictureInPictureController) -> Bool { paused }
    func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController, didTransitionToRenderSize newRenderSize: CMVideoDimensions) {}
    func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController,
        skipByInterval skipInterval: CMTime, completion completionHandler: @escaping () -> Void) { completionHandler() }
    private func audioInterrupted(_ note: Notification) {
        dispatchPrecondition(condition: .onQueue(.main))
        let type = (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? NSNumber)?.uintValue ?? 0
        let suspended = (note.userInfo?[AVAudioSessionInterruptionWasSuspendedKey] as? NSNumber)?.boolValue ?? false
        RuntimeDiagnostics.shared.record("媒体中断 type=\(type)，系统暂停=\(suspended)，PiP=\(isActive)")
        PlaybackAudioSession.shared.invalidate()
        if type == AVAudioSession.InterruptionType.ended.rawValue,
           let value = note.userInfo?[AVAudioSessionInterruptionOptionKey] as? NSNumber,
           AVAudioSession.InterruptionOptions(rawValue: value.uintValue).contains(.shouldResume), enabled, (isActive || isStarting) {
            do {
                try PlaybackAudioSession.shared.acquire(audioSessionToken, owner: .pictureInPicture)
                paused = false; onPlaybackChanged?(true); controller?.invalidatePlaybackState()
            } catch { onLog?("媒体中断后恢复失败：\(error.localizedDescription)") }
        }
    }
    private func mediaReset() {
        dispatchPrecondition(condition: .onQueue(.main))
        PlaybackAudioSession.shared.invalidate()
        RuntimeDiagnostics.shared.record("系统媒体服务已重置")
        if enabled { onBackgroundPlaybackStopped?() }
    }
}
