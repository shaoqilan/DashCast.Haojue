import Foundation

/// 在 iAP2 会话所在的主队列上合并导航增量，并保留有限的实验诊断数据。
final class RouteGuidanceManager {
    struct FrameReport {
        let id: UInt16
        let sequence: Int
        let fields: [RouteGuidanceMessages.Field]
        let error: String?
    }

    private(set) var enabled = false
    private(set) var sessionOpen = false
    private(set) var snapshot = RouteGuidanceState()
    private(set) var status = "导航实验已关闭"
    private(set) var lastUpdate: Date?
    private(set) var receivedCount = 0
    private(set) var decodedCount = 0
    private(set) var subscriptionAttempts = 0
    private(set) var frameReports: [UInt16: FrameReport] = [:]
    private var recentFrames: [UInt16: [(sequence: Int, text: String)]] = [:]
    var rawFrames: [String] {
        return recentFrames.values.flatMap { $0 }.sorted { $0.sequence > $1.sequence }.map { $0.text }
    }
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
        subscriptionAttempts += 1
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

    func acceptIdentification() {
        guard enabled, sessionOpen, subscriptionAttempts == 0 else { return }
        status = "配件识别已通过，等待订阅条件就绪"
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
            guard let frame = try RouteGuidanceMessages.decode(message) else {
                recordFailure(id: message.id, reason: "显示组件 ID 缺失、格式无效或不匹配")
                log(status)
                return
            }
            if lastUpdate == nil { log("已收到首条有效导航报文") }
            lastUpdate = Date()
            decodedCount += 1
            status = frame.fields.contains(where: \.invalid) ? "已解析导航报文，部分字段格式无效" : "已解析导航报文"
            frameReports[message.id] = FrameReport(id: message.id, sequence: receivedCount, fields: frame.fields, error: nil)
            snapshot.apply(frame.update)
        } catch {
            recordFailure(id: message.id, reason: error.localizedDescription)
            log(status)
        }
    }

    func recordMalformedFrame(_ bytes: Data, id: UInt16) {
        guard enabled, sessionOpen else { return }
        recordFrame(bytes, id: id)
        recordFailure(id: id, reason: "iAP2 TLV 格式无效")
        onChange?()
    }

    private func recordFailure(id: UInt16, reason: String) {
        status = "导航报文解析失败：\(reason)"
        frameReports[id] = FrameReport(id: id, sequence: receivedCount, fields: [], error: reason)
    }

    private func recordFrame(_ bytes: Data, id: UInt16) {
        receivedCount += 1
        let hex = bytes.prefix(192).map { String(format: "%02X", $0) }.joined(separator: " ")
        let suffix = bytes.count > 192 ? " …" : ""
        let text = "#\(receivedCount) " + String(format: "RX 0x%04X", id) + " · \(bytes.count) 字节\n\(hex)\(suffix)"
        var frames = recentFrames[id, default: []]
        frames.insert((receivedCount, text), at: 0)
        if frames.count > 3 { frames.removeLast() }
        recentFrames[id] = frames
    }

    private func resetData() {
        snapshot = RouteGuidanceState()
        lastUpdate = nil
        receivedCount = 0
        decodedCount = 0
        subscriptionAttempts = 0
        frameReports.removeAll()
        recentFrames.removeAll()
    }
}
