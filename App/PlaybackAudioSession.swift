import Foundation
#if os(iOS)
import AVFoundation
#endif

/// 系统音频通知只异步投递到主队列，避免通知线程与音频调用、主线程相互等待。
final class AudioSessionNotificationObserver {
    private let center: NotificationCenter
    private let lock = NSLock()
    private var active = true
    private var registration: NSObjectProtocol?

    init(_ name: Notification.Name, center: NotificationCenter = .default, handler: @escaping (Notification) -> Void) {
        self.center = center
        // queue: .main 会同步等待主队列，音频系统持锁通知时可能与主线程上的音频调用死锁。
        // 即使通知来自主线程，也必须等当前 setCategory/setActive/play 等调用返回后再处理。
        registration = center.addObserver(forName: name, object: nil, queue: nil) { [weak self] note in
            DispatchQueue.main.async { [weak self] in
                guard let self, self.isActive else { return }
                handler(note)
            }
        }
    }

    /// 取消后丢弃已排队但尚未执行的回调，防止停止或关闭界面后恢复旧状态。
    func cancel() {
        lock.lock()
        active = false
        let token = registration
        registration = nil
        lock.unlock()
        if let token { center.removeObserver(token) }
    }

    private var isActive: Bool {
        lock.lock(); defer { lock.unlock() }
        return active
    }

    deinit { cancel() }
}

/// 音频流和真实 PiP 共享媒体会话，任何一方结束都不能停用其他使用者。
final class PlaybackAudioSession {
    /// 路由切换时系统查询可能等待音频服务，诊断和界面采样不得占用主线程。
    static let inspectionQueue = DispatchQueue(label: "DashCast.audio-session-inspection", qos: .utility)
    enum Owner: Equatable { case pictureInPicture, playback, microphone, silentKeepAlive, mediaCommandTest }
    enum AcquisitionError: LocalizedError, Equatable {
        case existingSessionUnavailable
        case wouldInterfereWithOtherAudio

        var errorDescription: String? {
            switch self {
            case .existingSessionUnavailable:
                return "当前没有可用的后台音频会话。请先结束通话或 Siri，回到仪表投屏开启按键监听后再锁屏。"
            case .wouldInterfereWithOtherAudio:
                return "当前音频配置需要独占播放或使用麦克风，暂不恢复静音保活。"
            }
        }
    }
    struct Configuration: Equatable {
        let pictureInPicture: Bool
        let microphone: Bool
        var exclusiveMediaControl: Bool = false
    }
    static let shared = PlaybackAudioSession(apply: { configuration in
        #if os(iOS)
        let session = AVAudioSession.sharedInstance()
        if let configuration {
            // 本机接收时音乐源也在同一 iPhone；独占激活会打断 Music 并让源进度停止。
            var options: AVAudioSession.CategoryOptions = configuration.exclusiveMediaControl ? [] : [.mixWithOthers]
            if configuration.microphone { options.insert(.defaultToSpeaker) }
            let category: AVAudioSession.Category = configuration.microphone ? .playAndRecord : .playback
            let mode: AVAudioSession.Mode = configuration.pictureInPicture && !configuration.microphone ? .moviePlayback : .default
            let (previousCategory, previousMode, previousOptions) = (session.category, session.mode, session.categoryOptions)
            let categoryChanged = category != previousCategory || mode != previousMode || options != previousOptions
            if categoryChanged {
                try session.setCategory(category, mode: mode, options: options)
            }
            do {
                try session.setActive(true)
            } catch {
                if categoryChanged {
                    // 激活被拒绝时只回滚类别，不再尝试激活系统会话。
                    do {
                        try session.setCategory(previousCategory, mode: previousMode, options: previousOptions)
                    } catch {
                        RuntimeDiagnostics.shared.record("音频会话激活失败后回滚类别失败：\(error)")
                    }
                }
                throw error
            }
        } else { try session.setActive(false, options: .notifyOthersOnDeactivation) }
        #endif
    }, onEvent: { RuntimeDiagnostics.shared.record("音频会话 " + $0) })
    private let lock = NSLock()
    private var owners: [UUID: Owner] = [:]
    private var applied: Configuration?
    private let apply: (Configuration?) throws -> Void
    private let onEvent: ((String) -> Void)?
    init(apply: @escaping (Configuration?) throws -> Void, onEvent: ((String) -> Void)? = nil) {
        self.apply = apply; self.onEvent = onEvent
    }
    /// 缓存仅用于避免已知失效时申请音频，实际激活仍由系统决定。
    var hasUsablePlaybackConfiguration: Bool {
        lock.lock(); defer { lock.unlock() }
        return applied != nil && !owners.isEmpty
    }
    /// 后台按键监听只在已有音频配置未失效时尝试申请独占音频。
    func acquire(_ token: UUID, owner: Owner, requiresExistingSession: Bool = false, mixOnly: Bool = false) throws {
        lock.lock(); defer { lock.unlock() }
        if requiresExistingSession && (applied == nil || owners.isEmpty) {
            onEvent?("跳过申请 owner=\(owner)，当前没有可用的后台音频配置 \(summaryOnLock())")
            throw AcquisitionError.existingSessionUnavailable
        }
        var candidate = owners; candidate[token] = owner
        let config = Configuration(pictureInPicture: candidate.values.contains(.pictureInPicture), microphone: candidate.values.contains(.microphone), exclusiveMediaControl: candidate.values.contains(.mediaCommandTest))
        if mixOnly && (config.exclusiveMediaControl || config.microphone) {
            throw AcquisitionError.wouldInterfereWithOtherAudio
        }
        let changed = config != applied
        do { if changed { try apply(config); applied = config } }
        catch { onEvent?("申请失败 owner=\(owner) error=\(error)"); throw error }
        owners = candidate
        onEvent?("申请成功 owner=\(owner) 系统配置更新=\(changed) \(summaryOnLock())")
    }
    func release(_ token: UUID) throws {
        lock.lock(); defer { lock.unlock() }
        guard let owner = owners[token] else { return }
        var candidate = owners; candidate.removeValue(forKey: token)
        let config = candidate.isEmpty ? nil : Configuration(pictureInPicture: candidate.values.contains(.pictureInPicture), microphone: candidate.values.contains(.microphone), exclusiveMediaControl: candidate.values.contains(.mediaCommandTest))
        // 中断后的释放只移除自己的所有权，由剩余使用者决定何时重新激活。
        let changed = applied != nil && config != applied
        do { if changed { try apply(config); applied = config } }
        catch { onEvent?("释放失败 owner=\(owner) error=\(error)"); throw error }
        owners = candidate
        onEvent?("释放成功 owner=\(owner) 系统配置更新=\(changed) \(summaryOnLock())")
    }
    /// 系统中断后不保留“已激活”的假设，后续明确恢复时重新申请。
    func invalidate() { lock.lock(); defer { lock.unlock() }; applied = nil; onEvent?("系统配置已失效 \(summaryOnLock())") }
    func diagnosticSummary() -> String {
        lock.lock(); defer { lock.unlock() }; return summaryOnLock()
    }
    private func summaryOnLock() -> String {
        return "owners=[\(owners.values.map { String(describing: $0) }.sorted().joined(separator: ","))] 配置缓存=\(applied != nil)（不代表系统持续激活）"
    }
}
