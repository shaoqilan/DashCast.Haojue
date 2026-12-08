import Foundation
import Network
import Darwin

struct InstrumentEndpoint {
    let host: String
    let port: UInt16
    let source: String
}

/// 只发现标准 EasyConn Bonjour 服务及系统 Wi-Fi 网关；不猜测固定网段，不扫描局域网。
final class InstrumentDiscovery: NSObject, NetServiceBrowserDelegate, NetServiceDelegate {
    private var browser: NetServiceBrowser?
    private var services: [ObjectIdentifier: NetService] = [:]
    private var monitor: NWPathMonitor?
    private var tasks: [DispatchWorkItem] = []
    private var generation = UUID()
    private var seen = Set<String>()
    private var gateways: [String] = []
    private var allowGateways = false
    private var expectedName = ""
    private var onFound: ((InstrumentEndpoint) -> Void)?
    private var onFinished: (() -> Void)?
    var onLog: ((String) -> Void)?

    func start(name: String, timeout: TimeInterval = 15,
               found: @escaping (InstrumentEndpoint) -> Void, finished: @escaping () -> Void) {
        dispatchPrecondition(condition: .onQueue(.main))
        cancel()
        let run = generation
        expectedName = name; onFound = found; onFinished = finished
        if timeout <= 0 {
            schedule(after: 0, run: run) { [weak self] in self?.finish() }
            return
        }
        let browser = NetServiceBrowser(); self.browser = browser
        browser.delegate = self; browser.includesPeerToPeer = true
        browser.searchForServices(ofType: "_EasyConn._tcp.", inDomain: "local.")
        let monitor = NWPathMonitor(requiredInterfaceType: .wifi); self.monitor = monitor
        monitor.pathUpdateHandler = { [weak self] path in
            guard let self, self.generation == run else { return }
            self.gateways = path.status == .satisfied ? Self.gatewayAddresses(path.gateways) : []
            if self.allowGateways { self.emitGateways() }
        }
        monitor.start(queue: .main)
        // 优先给 mDNS 三秒解析时间；随后网关仅作为待握手候选，不冒充仪表地址。
        schedule(after: 3, run: run) { [weak self] in
            self?.allowGateways = true; self?.emitGateways()
        }
        schedule(after: max(0, timeout), run: run) { [weak self] in
            self?.finish()
        }
    }
    private func finish() {
        let callback = onFinished; cancel(); callback?()
    }
    func cancel() {
        generation = UUID()
        browser?.delegate = nil; browser?.stop(); browser = nil
        for service in services.values { service.delegate = nil; service.stop() }
        services = [:]; monitor?.cancel(); monitor = nil
        tasks.forEach { $0.cancel() }; tasks = []
        onFound = nil; onFinished = nil; seen = []; gateways = []; allowGateways = false
    }
    private func schedule(after delay: TimeInterval, run: UUID, action: @escaping () -> Void) {
        let task = DispatchWorkItem { [weak self] in
            guard self?.generation == run else { return }; action()
        }
        tasks.append(task); DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: task)
    }
    static func gatewayAddresses(_ endpoints: [NWEndpoint]) -> [String] {
        var addresses: [String] = []
        for endpoint in endpoints {
            guard case .hostPort(let host, _) = endpoint,
                  let address = try? EasyConnInvitation.ipv4(String(String(describing: host).split(separator: "%").first ?? "")),
                  !addresses.contains(address) else { continue }
            addresses.append(address)
        }
        return addresses
    }
    static func ipv4Addresses(_ addresses: [Data]) -> [String] {
        var result: [String] = []
        for data in addresses {
            guard data.count >= MemoryLayout<sockaddr_in>.size else { continue }
            var address = sockaddr_in()
            _ = withUnsafeMutableBytes(of: &address) { destination in
                data.prefix(MemoryLayout<sockaddr_in>.size).copyBytes(to: destination)
            }
            guard address.sin_family == sa_family_t(AF_INET) else { continue }
            var bytes = address.sin_addr
            var buffer = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
            guard inet_ntop(AF_INET, &bytes, &buffer, socklen_t(INET_ADDRSTRLEN)) != nil,
                  let host = try? EasyConnInvitation.ipv4(String(cString: buffer)), !result.contains(host) else { continue }
            result.append(host)
        }
        return result
    }
    static func matches(name: String, expected: String, txt: [String: Data]) -> Bool {
        guard name.range(of: "^EasyConn(?: \\([0-9]+\\))?$", options: [.regularExpression, .caseInsensitive]) != nil else { return false }
        // ec_name 可以是协议产品名，不能当作二维码中的设备名来排除候选。
        let names = ["huname"].compactMap { key in txt[key].flatMap { String(data: $0, encoding: .utf8) } }.filter { !$0.isEmpty }
        return expected.isEmpty || names.isEmpty || names.contains { $0.caseInsensitiveCompare(expected) == .orderedSame }
    }
    private func emitGateways() {
        for host in gateways { emit(InstrumentEndpoint(host: host, port: 10930, source: "系统 Wi-Fi 网关候选")) }
    }
    private func emit(_ endpoint: InstrumentEndpoint) {
        let key = "\(endpoint.host):\(endpoint.port)"
        guard seen.count < 8, seen.insert(key).inserted else { return }
        onLog?("发现 \(endpoint.source)：\(key)，仍需标准亿连邀请与握手验证。")
        onFound?(endpoint)
    }
    func netServiceBrowser(_ browser: NetServiceBrowser, didFind service: NetService, moreComing: Bool) {
        guard self.browser === browser, services.count < 16,
              Self.matches(name: service.name, expected: "", txt: [:]) else { return }
        services[ObjectIdentifier(service)] = service
        service.delegate = self; service.resolve(withTimeout: 4)
    }
    func netServiceBrowser(_ browser: NetServiceBrowser, didRemove service: NetService, moreComing: Bool) {
        guard self.browser === browser else { return }
        // didRemove 可使用不同的 NetService 实例，按服务标识停止对应解析。
        let removed = services.filter { $0.value.name == service.name && $0.value.type == service.type && $0.value.domain == service.domain }
        for (key, value) in removed { value.delegate = nil; value.stop(); services.removeValue(forKey: key) }
    }
    func netServiceBrowser(_ browser: NetServiceBrowser, didNotSearch errorDict: [String: NSNumber]) {
        guard self.browser === browser else { return }
        onLog?("mDNS 搜索未启动：\(errorDict)；继续等待系统网关候选。")
    }
    func netServiceDidResolveAddress(_ sender: NetService) {
        guard services[ObjectIdentifier(sender)] === sender else { return }
        let txt = sender.txtRecordData().map { NetService.dictionary(fromTXTRecord: $0) } ?? [:]
        guard Self.matches(name: sender.name, expected: expectedName, txt: txt),
              let port = UInt16(exactly: sender.port), port > 0 else { return }
        let resolved = Self.ipv4Addresses(sender.addresses ?? [])
        guard !resolved.isEmpty else { onLog?("mDNS 服务没有可用的 IPv4 地址。"); return }
        for host in resolved {
            emit(InstrumentEndpoint(host: host, port: port, source: "mDNS \(sender.name)"))
        }
    }
    func netService(_ sender: NetService, didNotResolve errorDict: [String: NSNumber]) {
        guard services[ObjectIdentifier(sender)] === sender else { return }
        onLog?("mDNS 服务地址解析失败：\(errorDict)")
        sender.delegate = nil; sender.stop(); services.removeValue(forKey: ObjectIdentifier(sender))
    }
    deinit {
        browser?.stop(); monitor?.cancel(); tasks.forEach { $0.cancel() }
        services.values.forEach { $0.stop() }
    }
}
