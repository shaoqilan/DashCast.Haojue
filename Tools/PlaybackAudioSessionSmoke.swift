import Foundation

@main
enum PlaybackAudioSessionSmoke {
    static func main() throws {
        var effects: [PlaybackAudioSession.Configuration?] = []
        let session = PlaybackAudioSession(apply: { effects.append($0) })
        let pip = UUID(), navigation = UUID(), voice = UUID()
        try session.acquire(pip, owner: .pictureInPicture)
        try session.acquire(navigation, owner: .playback)
        precondition(effects.count == 1, "ordinary audio must not reconfigure a valid PiP session")
        try session.release(navigation)
        precondition(effects.count == 1 && effects.last! != nil, "navigation ending deactivated PiP")
        try session.acquire(voice, owner: .microphone)
        precondition(effects.last!! == .init(pictureInPicture: true, microphone: true))
        try session.release(voice)
        precondition(effects.last!! == .init(pictureInPicture: true, microphone: false))
        try session.acquire(pip, owner: .pictureInPicture)
        precondition(effects.count == 3)
        session.invalidate()
        try session.acquire(pip, owner: .pictureInPicture)
        precondition(effects.count == 4, "interruption recovery must reactivate")
        try session.release(pip)
        precondition(effects.count == 5 && effects.last! == nil)
        try session.release(pip)
        precondition(effects.count == 5, "duplicate release changed session")
        let audio = UUID()
        try session.acquire(audio, owner: .playback)
        try session.acquire(pip, owner: .pictureInPicture)
        try session.release(pip)
        precondition(effects.last!! == .init(pictureInPicture: false, microphone: false), "stopping PiP deactivated remaining audio")
        try session.release(audio)
        let keepAlive = UUID()
        try session.acquire(keepAlive, owner: .silentKeepAlive)
        // 实际音乐申请主媒体会话，但不能停掉静音保活；退出后恢复原混音配置。
        let music = UUID()
        let keepAliveEffectCount = effects.count
        try session.acquire(music, owner: .musicPlayback)
        precondition(effects.count == keepAliveEffectCount + 1 && effects.last!!.exclusiveMediaControl,
            "music playback did not acquire a non-mixable media session")
        try session.acquire(audio, owner: .playback)
        try session.release(audio)
        precondition(effects.last!!.exclusiveMediaControl, "casting audio replaced the music session")
        try session.release(music)
        precondition(effects.count == keepAliveEffectCount + 2 && effects.last! != nil && !effects.last!!.exclusiveMediaControl,
            "music release did not restore the remaining mixed session")
        precondition(session.diagnosticSummary().contains("silentKeepAlive"), "music pause released silent keep-alive")
        try session.acquire(audio, owner: .playback)
        try session.release(audio)
        precondition(effects.last! != nil && session.diagnosticSummary().contains("silentKeepAlive"), "audio teardown deactivated silent keep-alive")
        try session.acquire(pip, owner: .pictureInPicture)
        try session.release(keepAlive)
        precondition(effects.last!! == .init(pictureInPicture: true, microphone: false), "stopping silent keep-alive deactivated PiP")
        try session.release(pip)
        precondition(effects.last! == nil)
        // 测试独占会话退出时恢复保活/PiP 的混音配置，不能停用仍在使用的音频。
        let mediaTest = UUID()
        try session.acquire(keepAlive, owner: .silentKeepAlive)
        try session.acquire(mediaTest, owner: .mediaCommandTest)
        precondition(effects.last!! == .init(pictureInPicture: false, microphone: false, exclusiveMediaControl: true))
        try session.acquire(pip, owner: .pictureInPicture)
        precondition(effects.last!!.exclusiveMediaControl, "PiP acquisition removed media test exclusivity")
        try session.release(mediaTest)
        precondition(effects.last!! == .init(pictureInPicture: true, microphone: false), "media test did not restore remaining mixed audio")
        try session.release(pip)
        try session.release(keepAlive)
        precondition(effects.last! == nil)
        var rejected = true; var activations = 0
        let failing = PlaybackAudioSession(apply: { _ in
            activations += 1
            if rejected { throw NSError(domain: "expected", code: 1) }
        })
        do { try failing.acquire(pip, owner: .pictureInPicture); fatalError("expected activation failure") } catch { }
        rejected = false
        try failing.acquire(pip, owner: .pictureInPicture)
        precondition(activations == 2, "failed activation was incorrectly cached")
        try failing.release(pip)
        var rejectRelease = true
        let retryRelease = PlaybackAudioSession(apply: { value in
            if value == nil && rejectRelease { throw NSError(domain: "expected-release", code: 2) }
        })
        try retryRelease.acquire(audio, owner: .playback)
        do { try retryRelease.release(audio); fatalError("expected release failure") } catch { }
        precondition(retryRelease.diagnosticSummary().contains("playback"))
        rejectRelease = false
        try retryRelease.release(audio)
        precondition(!retryRelease.diagnosticSummary().contains("playback"))
        print("PASS: PiP/silent keep-alive/audio ownership, microphone transitions, final release and activation/release retry")
        try checkNotificationHandoff()
    }

    /// 模拟主线程申请音频期间系统线程发通知，验证通知不等待主线程且不会重入会话锁。
    private static func checkNotificationHandoff() throws {
        precondition(Thread.isMainThread)
        let center = NotificationCenter()
        let name = Notification.Name("AudioRouteDeadlockRegression")
        let notificationThread = DispatchQueue(label: "audio-notification-regression")
        var applying = false
        var delivered: [Int] = []
        let session = PlaybackAudioSession(apply: { _ in
            applying = true
            defer { applying = false }
            let returned = DispatchSemaphore(value: 0)
            notificationThread.async {
                center.post(name: name, object: nil, userInfo: ["sequence": 1])
                returned.signal()
            }
            precondition(returned.wait(timeout: .now() + 2) == .success,
                "Audio notification waited for the main thread during session activation")
            center.post(name: name, object: nil, userInfo: ["sequence": 2])
        })
        let observer = AudioSessionNotificationObserver(name, center: center) { note in
            precondition(Thread.isMainThread && !applying, "Audio notification reentered session configuration")
            // 原来的同步回调会在这里再次等待 acquire 持有的锁。
            precondition(session.diagnosticSummary().contains("silentKeepAlive"))
            delivered.append(note.userInfo?["sequence"] as! Int)
        }
        try session.acquire(UUID(), owner: .silentKeepAlive)
        precondition(delivered.isEmpty, "Main-thread notifications must also be deferred")
        let deadline = Date().addingTimeInterval(2)
        while delivered.count < 2 && Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
        precondition(delivered == [1, 2], "Deferred notifications were lost or reordered")
        center.post(name: name, object: nil, userInfo: ["sequence": 3])
        observer.cancel()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        precondition(delivered == [1, 2], "Cancelled observer delivered an already queued callback")
        print("PASS: audio notification thread returns while main waits, no session-lock reentry, ordered main delivery and cancellation")
    }
}
