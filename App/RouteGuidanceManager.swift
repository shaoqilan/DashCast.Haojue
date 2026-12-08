import Foundation

/// 在主队列维护导航订阅与会话状态，向副屏提供最新导航数据。
final class RouteGuidanceManager {
    private(set) var requested = false
    private(set) var connected = false
    private(set) var snapshot = RouteGuidanceState()
    private(set) var hasUpdate = false
    private var subscribed = false
    var onChange: (() -> Void)?

    func setRequested(_ requested: Bool, send: (IAP2Message) throws -> Void, log: (String) -> Void) {
        guard self.requested != requested else { return }
        self.requested = requested
        if !requested { cancelSubscription(send: send, log: log) }
        resetSnapshot()
        onChange?()
    }

    func setConnected() {
        guard !connected else { return }
        connected = true
        onChange?()
    }

    func requestUpdates(send: (IAP2Message) throws -> Void, log: (String) -> Void) {
        guard requested, connected, !hasUpdate else { return }
        do {
            try send(RouteGuidanceMessages.startRequest())
            subscribed = true
        } catch {
            log("导航订阅发送失败：\(error.localizedDescription)")
        }
    }

    func endSession(send: (IAP2Message) throws -> Void, log: (String) -> Void) {
        let changed = connected || hasUpdate
        cancelSubscription(send: send, log: log)
        subscribed = false
        connected = false
        resetSnapshot()
        if changed { onChange?() }
    }

    func receive(_ message: IAP2Message, log: (String) -> Void) {
        guard requested, connected, subscribed else { return }
        do {
            guard let frame = try RouteGuidanceMessages.decode(message) else { return }
            if !hasUpdate { log("已收到首条导航报文") }
            hasUpdate = true
            snapshot.apply(frame.update)
            onChange?()
        } catch {
            log("导航报文解析失败：\(error.localizedDescription)")
        }
    }

    private func cancelSubscription(send: (IAP2Message) throws -> Void, log: (String) -> Void) {
        guard subscribed else { return }
        do {
            try send(RouteGuidanceMessages.stopRequest())
            subscribed = false
        } catch {
            log("导航退订发送失败：\(error.localizedDescription)")
        }
    }

    private func resetSnapshot() {
        snapshot = RouteGuidanceState()
        hasUpdate = false
    }
}
