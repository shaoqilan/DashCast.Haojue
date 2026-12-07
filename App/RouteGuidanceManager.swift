import Foundation

/// 在 iAP2 会话所在的主队列上合并导航增量，并保留有限的实验诊断数据。
final class RouteGuidanceManager {
    private(set) var enabled = false
    private(set) var sessionOpen = false
    private(set) var snapshot = RouteGuidanceState()
    private(set) var status = "导航实验已关闭"
    private(set) var lastUpdate: Date?
    private(set) var receivedCount = 0
    private(set) var rawFrames: [String] = []
    private var startSent = false
    private var rejected = false
    var onChange: (() -> Void)?

    func setEnabled(_ enabled: Bool) {
        guard !sessionOpen else { return }
        self.enabled = enabled
        resetData()
        status = enabled ? "等待连接 CarPlay" : "导航实验已关闭"
        onChange?()
    }

    func beginSession() {
        sessionOpen = true
        rejected = false
        resetData()
        if enabled { status = "等待 iAP2 认证和 CarPlay 连接" }
        onChange?()
    }

    func requestUpdates(send: (IAP2Message) throws -> Void, log: (String) -> Void) {
        guard enabled, sessionOpen, !rejected, lastUpdate == nil else { return }
        do {
            try send(RouteGuidanceMessages.startRequest())
            startSent = true
            status = "已发送导航订阅请求，正在等待报文"
        } catch {
            status = "导航订阅发送失败：\(error.localizedDescription)"
            log(status)
        }
        onChange?()
    }

    func rejectIdentification() {
        guard enabled, sessionOpen else { return }
        rejected = true
        status = "配件识别被拒绝。关闭导航实验后可重新连接。"
    }

    func endSession(send: (IAP2Message) throws -> Void) {
        guard sessionOpen else { return }
        if startSent { try? send(RouteGuidanceMessages.stopRequest()) }
        startSent = false
        sessionOpen = false
        snapshot = RouteGuidanceState()
        if enabled, !rejected { status = "CarPlay 已断开" }
        onChange?()
    }

    func receive(_ message: IAP2Message, bytes: Data, log: (String) -> Void) {
        guard enabled, sessionOpen else { return }
        recordFrame(bytes, id: message.id)
        defer { onChange?() }
        do {
            guard let update = try RouteGuidanceMessages.decode(message) else {
                status = "收到导航报文，但显示组件 ID 不匹配"
                log(status)
                return
            }
            if lastUpdate == nil { log("已收到首条有效导航报文") }
            lastUpdate = Date()
            status = "已收到导航数据"
            snapshot.apply(update)
        } catch {
            status = "收到无法解析的导航报文"
            log("\(status)：\(error.localizedDescription)")
        }
    }

    func recordMalformedFrame(_ bytes: Data, id: UInt16) {
        guard enabled, sessionOpen else { return }
        recordFrame(bytes, id: id)
        status = "收到格式无效的导航报文"
        onChange?()
    }

    private func recordFrame(_ bytes: Data, id: UInt16) {
        receivedCount += 1
        let hex = bytes.prefix(192).map { String(format: "%02X", $0) }.joined(separator: " ")
        let suffix = bytes.count > 192 ? " …" : ""
        rawFrames.insert(String(format: "RX 0x%04X", id) + " · \(bytes.count) 字节\n\(hex)\(suffix)", at: 0)
        if rawFrames.count > 6 { rawFrames.removeLast() }
    }

    private func resetData() {
        snapshot = RouteGuidanceState()
        lastUpdate = nil
        receivedCount = 0
        rawFrames.removeAll()
    }
}
