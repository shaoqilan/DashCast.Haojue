import Foundation

/// 手动连接、设置和扫码共用的配置；密码单独保存到钥匙串。
struct InstrumentSettings: Equatable {
    typealias Resolution = InstrumentVideoProfile.Size
    static let resolutionChanged = Notification.Name("DashCastInstrumentResolutionChanged")
    /// 只有已完成视频通道连接的尺寸写入历史；旧手动预设不冒充实机协商结果。
    static var lastConnectedResolution: Resolution? {
        UserDefaults.standard.string(forKey: "lastConnectedInstrumentResolution").flatMap(Resolution.init(rawValue:))
    }
    static func rememberConnectedResolution(_ size: Resolution) {
        UserDefaults.standard.set(size.rawValue, forKey: "lastConnectedInstrumentResolution")
        NotificationCenter.default.post(name: resolutionChanged, object: nil)
    }
    var ssid: String
    var password: String
    var host: String
    var keepBackground: Bool
    var liveActivityKeepAlive: Bool = false
    var silentAudioKeepAlive: Bool = true
    var residentSilentAudioKeepAlive: Bool = false
    var autoConnectInstrument: Bool = false
    var autoStartCarPlay: Bool = false
    var autoStopCarPlayOnDisconnect: Bool = false
    var wifiChannel: UInt8 = 36
    var squareCarPlay: Bool = false
    var discoverInstrument: Bool = false
    var instrumentName: String = ""
    var rightHandDrive: Bool = false
    var resolution: Resolution = .haojueInstrument
    static let weatherCacheOptions = [5, 10, 30, 60]
    var weatherCacheMinutes: Int = 30
    var carPlayPort: UInt16 = 7000
    var videoExperiment: InstrumentVideoExperiment = .defaults
    var passwordIsKnown: Bool

    static func load() throws -> InstrumentSettings {
        var value = preferences()
        let password = try WiFiCredentials.password(for: value.ssid)
        value.password = password ?? ""; value.passwordIsKnown = password != nil
        return value
    }
    static func preferences() -> InstrumentSettings {
        let defaults = UserDefaults.standard
        defaults.removeObject(forKey: "mediaButtonTest")
        defaults.removeObject(forKey: "instrumentButtonBindings")
        defaults.removeObject(forKey: "carPlayResolution")
        let ssid = defaults.string(forKey: "wifiSSID") ?? ""
        return InstrumentSettings(ssid: ssid, password: "", host: defaults.string(forKey: "easyConnHost") ?? "",
            keepBackground: defaults.bool(forKey: "keepLocalConnectionInBackground"),
            liveActivityKeepAlive: defaults.bool(forKey: "liveActivityBLEKeepAlive"),
            silentAudioKeepAlive: defaults.object(forKey: "silentAudioKeepAlive") as? Bool ?? true,
            residentSilentAudioKeepAlive: defaults.bool(forKey: "residentSilentAudioKeepAlive") && (defaults.object(forKey: "silentAudioKeepAlive") as? Bool ?? true),
            autoConnectInstrument: defaults.bool(forKey: "autoConnectInstrument"),
            autoStartCarPlay: defaults.bool(forKey: "autoStartCarPlay"),
            autoStopCarPlayOnDisconnect: defaults.bool(forKey: "autoStopCarPlayOnDisconnect"),
            wifiChannel: UInt8(exactly: defaults.integer(forKey: "wifiChannel")).flatMap { (1...196).contains($0) ? $0 : nil } ?? 36,
            squareCarPlay: defaults.bool(forKey: "squareCarPlay"),
            discoverInstrument: defaults.bool(forKey: "discoverInstrument"),
            instrumentName: defaults.string(forKey: "instrumentName") ?? "",
            rightHandDrive: defaults.object(forKey: "rightHandDrive") as? Bool ?? false,
            resolution: lastConnectedResolution ?? .haojueInstrument,
            weatherCacheMinutes: weatherCacheOptions.contains(defaults.integer(forKey: "weatherCacheMinutes")) ? defaults.integer(forKey: "weatherCacheMinutes") : 30,
            carPlayPort: UInt16(exactly: defaults.integer(forKey: "carPlayPort")).flatMap { $0 > 0 ? $0 : nil } ?? 7000,
            videoExperiment: InstrumentVideoExperiment.load(from: defaults),
            passwordIsKnown: false)
    }
    static var empty: InstrumentSettings {
        InstrumentSettings(ssid: "", password: "", host: "", keepBackground: false, passwordIsKnown: false)
    }
    var canConnect: Bool {
        passwordIsKnown && (try? validated(requireInstrument: true)) != nil
    }
    /// CarPlay 启动与仪表连接共用这一套网络字段；不读取或猜测手机当前 SSID。
    func sharedWiFiConfiguration() throws -> AccessoryMessages.WiFi {
        return try AccessoryMessages.WiFi(ssid: ssid, password: password, channel: wifiChannel)
    }
    func validated(requireInstrument: Bool) throws -> InstrumentSettings {
        var value = self
        if !value.silentAudioKeepAlive { value.residentSilentAudioKeepAlive = false }
        value.host = host.trimmingCharacters(in: .whitespacesAndNewlines)
        if !value.host.isEmpty { value.host = try EasyConnInvitation.ipv4(value.host) }
        if !ssid.isEmpty {
            _ = try sharedWiFiConfiguration()
        } else if !password.isEmpty || requireInstrument {
            throw ConfigurationError("请输入 Wi-Fi 名称。")
        }
        // 手动填写与扫码使用相同规则：空 IP 自动发现，显式 IP 直接握手。
        value.discoverInstrument = value.host.isEmpty
        guard carPlayPort > 0 else { throw ConfigurationError("CarPlay 控制端口必须在 1～65535 之间。") }
        guard Self.weatherCacheOptions.contains(weatherCacheMinutes) else { throw ConfigurationError("天气缓存时间必须是 5、10、30 或 60 分钟。") }
        guard (1...196).contains(wifiChannel) else { throw ConfigurationError("Wi-Fi 信道必须在 1～196 之间。") }
        return value
    }
    @discardableResult
    func save(requireInstrument: Bool = false) throws -> InstrumentSettings {
        var value = try validated(requireInstrument: requireInstrument)
        // 先写钥匙串，失败时不发布不完整的网络配置。
        if !value.ssid.isEmpty {
            try WiFiCredentials.save(value.password, for: value.ssid)
            value.passwordIsKnown = true
        } else { value.passwordIsKnown = false }
        let defaults = UserDefaults.standard
        defaults.set(value.ssid, forKey: "wifiSSID")
        defaults.set(value.host, forKey: "easyConnHost")
        defaults.set(value.keepBackground, forKey: "keepLocalConnectionInBackground")
        defaults.set(value.liveActivityKeepAlive, forKey: "liveActivityBLEKeepAlive")
        defaults.set(value.silentAudioKeepAlive, forKey: "silentAudioKeepAlive")
        defaults.set(value.residentSilentAudioKeepAlive, forKey: "residentSilentAudioKeepAlive")
        defaults.set(value.autoConnectInstrument, forKey: "autoConnectInstrument")
        defaults.set(value.autoStartCarPlay, forKey: "autoStartCarPlay")
        defaults.set(value.autoStopCarPlayOnDisconnect, forKey: "autoStopCarPlayOnDisconnect")
        defaults.set(Int(value.wifiChannel), forKey: "wifiChannel")
        defaults.set(value.squareCarPlay, forKey: "squareCarPlay")
        defaults.set(value.discoverInstrument, forKey: "discoverInstrument")
        defaults.set(value.instrumentName, forKey: "instrumentName")
        defaults.set(value.rightHandDrive, forKey: "rightHandDrive")
        defaults.set(value.weatherCacheMinutes, forKey: "weatherCacheMinutes")
        defaults.set(Int(value.carPlayPort), forKey: "carPlayPort")
        value.videoExperiment.save(to: defaults)
        return value
    }
    func applying(_ invitation: EasyConnInvitation) -> InstrumentSettings {
        var value = self
        value.ssid = invitation.ssid; value.password = invitation.password
        if let channel = invitation.wifiChannel { value.wifiChannel = channel }
        value.host = invitation.host; value.passwordIsKnown = true
        value.discoverInstrument = invitation.host.isEmpty; value.instrumentName = invitation.name
        return value
    }
    /// 常驻只是延长静音播放器生命周期，不改变系统后台权限。
    func shouldRunSilentAudio(carPlayRunning: Bool) -> Bool {
        silentAudioKeepAlive && (carPlayRunning || residentSilentAudioKeepAlive)
    }
    /// 选择任一保活方案即表示允许保留后台连接；并不保证系统持续调度。
    var allowsBackgroundConnection: Bool { keepBackground || liveActivityKeepAlive || silentAudioKeepAlive }
}
