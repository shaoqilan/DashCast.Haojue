import Foundation
import Darwin

struct ReceiverConfiguration {
    var name = "MotoCar"
    static let discoveryType = "_tds-carkit._tcp."
    static let defaultPhysicalWidthMillimeters = 180
    static let physicalWidthRange = 100...400
    var address: String
    var ssid: String
    var password: String
    var port: UInt16 = 7000
    var width = InstrumentVideoProfile.width
    var height = InstrumentVideoProfile.height
    var physicalWidthMillimeters = ReceiverConfiguration.defaultPhysicalWidthMillimeters
    var physicalHeightMillimeters: Int {
        max(1, Int((Double(physicalWidthMillimeters) * Double(height) / Double(width)).rounded()))
    }
    var maximumFPS = InstrumentVideoProfile.maximumFPS
    var wifiChannel: UInt8 = 36
    var squareCarPlay = false
    var carPlayExpandEnabled = false
    // 本机模式只接收视频，音乐仍由 iPhone 输出；不声明虚拟 CarPlay 音频接收能力。
    var audioEnabled = false
    var rightHandDrive = false
    let deviceID: String

    /// 以默认仪表的 800 像素和 180 毫米为基准，从协商分辨率估算物理宽度。
    static func automaticPhysicalWidth(for size: InstrumentVideoProfile.Size) -> Int {
        let referenceWidth = InstrumentVideoProfile.width
        let estimated = (size.width * defaultPhysicalWidthMillimeters + referenceWidth / 2) / referenceWidth
        return min(physicalWidthRange.upperBound, max(physicalWidthRange.lowerBound, estimated))
    }

    mutating func setDisplay(quality: InstrumentVideoProfile.Quality, instrumentSize: InstrumentVideoProfile.Size) {
        let dimensions = quality.clarity.inputDimensions(for: instrumentSize)
        width = dimensions.width
        height = dimensions.height
        maximumFPS = quality.frameRate.rawValue
    }

    static func localIPv4Addresses() -> [String] {
        var first: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&first) == 0 else { return [] }
        defer { freeifaddrs(first) }
        var result: [String] = []
        var current = first
        while let entry = current {
            defer { current = entry.pointee.ifa_next }
            guard let address = entry.pointee.ifa_addr, address.pointee.sa_family == UInt8(AF_INET),
                  entry.pointee.ifa_flags & UInt32(IFF_UP) != 0,
                  entry.pointee.ifa_flags & UInt32(IFF_LOOPBACK) == 0 else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if getnameinfo(address, socklen_t(address.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
                let value = String(cString: host)
                if String(cString: entry.pointee.ifa_name) == "en0" { result.insert(value, at: 0) }
                else { result.append(value) }
            }
        }
        return result
    }
    /// Personal Hotspot exposes an active bridge interface; never infer it from
    /// a cellular address or a hard-coded 172.20.10.x subnet.
    static func personalHotspotAddress() -> String? {
        #if targetEnvironment(macCatalyst) || os(macOS)
        return nil
        #else
        var first: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&first) == 0 else { return nil }
        defer { freeifaddrs(first) }
        var current = first
        while let entry = current {
            defer { current = entry.pointee.ifa_next }
            guard String(cString: entry.pointee.ifa_name).hasPrefix("bridge"),
                  entry.pointee.ifa_flags & UInt32(IFF_UP) != 0,
                  let address = entry.pointee.ifa_addr, address.pointee.sa_family == UInt8(AF_INET) else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if getnameinfo(address, socklen_t(address.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
                return String(cString: host)
            }
        }
        return nil
        #endif
    }
    static func persistentDeviceID() -> String {
        if let existing = UserDefaults.standard.string(forKey: "receiverDeviceID") { return existing }
        var random = [UInt8](repeating: 0, count: 6)
        _ = SecRandomCopyBytes(kSecRandomDefault, random.count, &random)
        random[0] = (random[0] | 2) & 0xfe
        let value = random.map { String(format: "%02X", $0) }.joined(separator: ":")
        UserDefaults.standard.set(value, forKey: "receiverDeviceID")
        return value
    }
    func validate(requiresLocalAddress: Bool = true, requiresWiFiCredentials: Bool = true) throws {
        guard Self.physicalWidthRange.contains(physicalWidthMillimeters) else {
            throw ConfigurationError("CarPlay 屏幕宽度必须在 100～400 毫米之间。")
        }
        var parsed = in_addr()
        guard inet_pton(AF_INET, address, &parsed) == 1 else {
            throw ConfigurationError("请选择具有有效 IPv4 地址的接收端。")
        }
        if requiresLocalAddress && !Self.localIPv4Addresses().contains(address) {
            throw ConfigurationError("请选择本机网络连接的 IP 地址。")
        }
        guard requiresWiFiCredentials else { return }
        guard !ssid.isEmpty, ssid.utf8.count <= 32 else { throw ConfigurationError(ssid.isEmpty ? "请先输入 Wi-Fi 名称，再启动连接。" : "Wi-Fi 名称不能超过 32 个 UTF-8 字节。") }
        guard password.isEmpty || (8...63).contains(password.utf8.count) else {
            throw ConfigurationError("Wi-Fi 密码应为 8 至 63 个字节；开放网络无需密码。")
        }
    }
}
import Security

struct ConfigurationError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}
