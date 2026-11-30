import Foundation
import Network
import Darwin

/// 等待可路由 IPv4 的 Wi-Fi 路径；不以配置请求成功代替实际网络就绪。
final class InstrumentWiFiWaiter {
    private let host: String
    private let timeout: TimeInterval
    private var monitor: NWPathMonitor?
    private var timer: DispatchSourceTimer?
    private var completion: ((Bool) -> Void)?
    private let clock = ContinuousClock()
    private var deadline: ContinuousClock.Instant?
    private var wifiReady = false
    private var startedAt = Date()
    private var lastTick = Date()
    private var pathSummary = "尚未收到 Wi-Fi 路径回调"
    var onLog: ((String) -> Void)?

    init(host: String, timeout: TimeInterval = 30) {
        self.host = host; self.timeout = timeout
    }
    /// 完成回调只执行一次；取消不触发回调，避免旧请求重新连接。
    func start(completion: @escaping (Bool) -> Void) {
        dispatchPrecondition(condition: .onQueue(.main))
        cancel()
        self.completion = completion; wifiReady = false
        deadline = clock.now.advanced(by: .milliseconds(Int64(max(0, timeout) * 1000)))
        startedAt = Date(); lastTick = startedAt
        pathSummary = "尚未收到 Wi-Fi 路径回调"
        diagnostic("开始等待，目标=\(host.isEmpty ? "待发现" : host)，期限=\(timeout)s；路径就绪不代表已接入配置中的 SSID")
        let monitor = NWPathMonitor(requiredInterfaceType: .wifi)
        self.monitor = monitor
        monitor.pathUpdateHandler = { [weak self, weak monitor] path in
            guard let self, let monitor, self.monitor === monitor else { return }
            self.wifiReady = path.status == .satisfied && path.supportsIPv4
            let summary = "status=\(path.status) IPv4=\(path.supportsIPv4) interfaces=[\(path.availableInterfaces.map { $0.name }.sorted().joined(separator: ","))] gateways=[\(path.gateways.map { String(describing: $0) }.joined(separator: ","))]"
            if self.pathSummary != summary {
                self.pathSummary = summary
                self.diagnostic("路径变化")
            }
            self.check()
        }
        monitor.start(queue: .main)
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now(), repeating: .milliseconds(500))
        timer.setEventHandler { [weak self, weak monitor] in
            guard let self, let monitor, self.monitor === monitor else { return }
            self.check()
        }
        self.timer = timer; timer.resume()
    }
    func cancel() {
        if completion != nil { diagnostic("取消等待") }
        completion = nil
        monitor?.cancel(); monitor = nil
        timer?.cancel(); timer = nil
    }
    private func check() {
        guard let callback = completion else { return }
        let now = Date()
        let gap = now.timeIntervalSince(lastTick); lastTick = now
        if gap > 5 { diagnostic("回调间隔异常 gap=\(String(format: "%.1f", gap))s；可能挂起或队列阻塞，不能据此确认原因") }
        let expired = deadline.map { clock.now >= $0 } ?? true
        let ready = !expired && (wifiReady || Self.hasHotspotRoute(to: host))
        guard ready || expired else { return }
        diagnostic(ready ? "网络就绪" : "等待超时，未发出邀请")
        self.completion = nil
        cancel(); callback(ready)
    }
    /// 仅记录路径、局域网 IPv4 和时间，不读取 SSID、密码或设备标识。
    private func diagnostic(_ event: String) {
        onLog?("[连接网络诊断] \(event)；wallElapsed=\(String(format: "%.1f", Date().timeIntervalSince(startedAt)))s continuousDeadlineReached=\(deadline.map { clock.now >= $0 } ?? true)；\(pathSummary)；IPv4=[\(Self.localIPv4Summary())]")
    }
    private static func localIPv4Summary() -> String {
        var first: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&first) == 0 else { return "读取失败" }
        defer { freeifaddrs(first) }
        var current = first
        var result: [String] = []
        while let entry = current {
            defer { current = entry.pointee.ifa_next }
            let name = String(cString: entry.pointee.ifa_name)
            guard name == "en0" || name.hasPrefix("bridge"),
                  let address = entry.pointee.ifa_addr,
                  address.pointee.sa_family == UInt8(AF_INET) else { continue }
            var bytes = UnsafeRawPointer(address).assumingMemoryBound(to: sockaddr_in.self).pointee.sin_addr
            var buffer = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
            guard inet_ntop(AF_INET, &bytes, &buffer, socklen_t(INET_ADDRSTRLEN)) != nil else { continue }
            result.append("\(name)=\(String(cString: buffer)) up=\(entry.pointee.ifa_flags & UInt32(IFF_UP) != 0)")
        }
        return result.sorted().joined(separator: ",")
    }
    /// 保留手机热点场景，仅接受与目标地址同子网的真实活动桥接接口。
    private static func hasHotspotRoute(to host: String) -> Bool {
        #if os(iOS) && !targetEnvironment(macCatalyst)
        var destination = in_addr()
        let hasDestination = !host.isEmpty
        if hasDestination && inet_pton(AF_INET, host, &destination) != 1 { return false }
        var first: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&first) == 0 else { return false }
        defer { freeifaddrs(first) }
        var current = first
        while let entry = current {
            defer { current = entry.pointee.ifa_next }
            guard String(cString: entry.pointee.ifa_name).hasPrefix("bridge"),
                  entry.pointee.ifa_flags & UInt32(IFF_UP) != 0,
                  entry.pointee.ifa_flags & UInt32(IFF_LOOPBACK) == 0,
                  let address = entry.pointee.ifa_addr, address.pointee.sa_family == UInt8(AF_INET),
                  let netmask = entry.pointee.ifa_netmask, netmask.pointee.sa_family == UInt8(AF_INET) else { continue }
            let local = UnsafeRawPointer(address).assumingMemoryBound(to: sockaddr_in.self).pointee.sin_addr.s_addr
            let mask = UnsafeRawPointer(netmask).assumingMemoryBound(to: sockaddr_in.self).pointee.sin_addr.s_addr
            let value = UInt32(bigEndian: local)
            guard mask != 0, value != 0, value != UInt32.max, value >> 16 != 0xa9fe else { continue }
            if !hasDestination { return true }
            guard local != destination.s_addr else { continue }
            if (local & mask) == (destination.s_addr & mask) { return true }
        }
        return false
        #else
        return false
        #endif
    }
    deinit { monitor?.cancel(); timer?.cancel() }
}
