import Foundation

/// 手动连接、设置和扫码共用的配置；密码单独保存到钥匙串。
struct InstrumentSettings: Equatable {
    typealias Resolution = InstrumentVideoProfile.Size
    enum Input {
        case ssid, password, host, channel, carPlayPort, carPlaySize
    }
    static let resolutionChanged = Notification.Name("DashCastInstrumentResolutionChanged")
    private static let resumePlaybackKey = "resumePlaybackAfterButtonListening"
    private static let carPlaySizeKey = "carPlayWidthMillimeters"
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
    var liveActivityKeepAlive: Bool = false
    var silentAudioKeepAlive: Bool = true
    var locationKeepAlive: Bool = false
    var autoConnectInstrument: Bool = false
    var autoStartCarPlay: Bool = false
    var autoStopCarPlayOnDisconnect: Bool = false
    var resumePlaybackAfterButtonListening = false
    var wifiChannel: UInt8 = 36
    var squareCarPlay: Bool = false
    var discoverInstrument: Bool = false
    var instrumentName: String = ""
    var rightHandDrive: Bool = false
    var resolution: Resolution = .haojueInstrument
    var pictureQuality = InstrumentVideoProfile.Quality()
    static let weatherCacheOptions = [5, 10, 30, 60]
    var weatherCacheMinutes: Int = 30
    var carPlayPort: UInt16 = 7000
    var carPlayWidthMillimeters: Int? = nil
    var passwordIsKnown: Bool
    var effectiveCarPlayWidthMillimeters: Int {
        carPlayWidthMillimeters ?? ReceiverConfiguration.automaticPhysicalWidth(for: resolution)
    }

    static func load() throws -> InstrumentSettings {
        var value = preferences()
        let password = try WiFiCredentials.password(for: value.ssid)
        value.password = password ?? ""; value.passwordIsKnown = password != nil
        return value
    }
    static func preferences() -> InstrumentSettings {
        let defaults = UserDefaults.standard
        InstrumentVideoProfile.removeLegacyExperimentPreferences(from: defaults)
        defaults.removeObject(forKey: "mediaButtonTest")
        defaults.removeObject(forKey: "instrumentButtonBindings")
        defaults.removeObject(forKey: "carPlayResolution")
        let ssid = defaults.string(forKey: "wifiSSID") ?? ""
        let carPlayWidth = defaults.integer(forKey: Self.carPlaySizeKey)
        return InstrumentSettings(ssid: ssid, password: "", host: defaults.string(forKey: "easyConnHost") ?? "",
            liveActivityKeepAlive: defaults.bool(forKey: "liveActivityBLEKeepAlive"),
            silentAudioKeepAlive: defaults.object(forKey: "silentAudioKeepAlive") as? Bool ?? true,
            locationKeepAlive: defaults.bool(forKey: "locationKeepAlive"),
            autoConnectInstrument: defaults.bool(forKey: "autoConnectInstrument"),
            autoStartCarPlay: defaults.bool(forKey: "autoStartCarPlay"),
            autoStopCarPlayOnDisconnect: defaults.bool(forKey: "autoStopCarPlayOnDisconnect"),
            resumePlaybackAfterButtonListening: isPlaybackResumeEnabled(in: defaults),
            wifiChannel: UInt8(exactly: defaults.integer(forKey: "wifiChannel")).flatMap { (1...196).contains($0) ? $0 : nil } ?? 36,
            squareCarPlay: defaults.bool(forKey: "squareCarPlay"),
            discoverInstrument: defaults.bool(forKey: "discoverInstrument"),
            instrumentName: defaults.string(forKey: "instrumentName") ?? "",
            rightHandDrive: defaults.object(forKey: "rightHandDrive") as? Bool ?? false,
            resolution: lastConnectedResolution ?? .haojueInstrument,
            pictureQuality: InstrumentVideoProfile.Quality(
                clarity: InstrumentVideoProfile.Clarity(rawValue: defaults.integer(forKey: "pictureQualityClarity")) ?? .standard,
                frameRate: InstrumentVideoProfile.FrameRate(rawValue: defaults.integer(forKey: "pictureQualityFrameRate")) ?? .fps30,
                bitrate: InstrumentVideoProfile.Bitrate(rawValue: defaults.integer(forKey: "pictureQualityBitrate")) ?? .mbps4),
            weatherCacheMinutes: weatherCacheOptions.contains(defaults.integer(forKey: "weatherCacheMinutes")) ? defaults.integer(forKey: "weatherCacheMinutes") : 30,
            carPlayPort: UInt16(exactly: defaults.integer(forKey: "carPlayPort")).flatMap { $0 > 0 ? $0 : nil } ?? 7000,
            carPlayWidthMillimeters: ReceiverConfiguration.physicalWidthRange.contains(carPlayWidth)
                ? carPlayWidth : nil,
            passwordIsKnown: false)
    }
    static var empty: InstrumentSettings {
        InstrumentSettings(ssid: "", password: "", host: "", passwordIsKnown: false)
    }
    /// 独立保存恢复播放偏好。
    static func setPlaybackResumeEnabled(_ enabled: Bool, in defaults: UserDefaults = .standard) {
        defaults.set(enabled, forKey: resumePlaybackKey)
    }

    /// 只读取恢复播放偏好，不重新加载网络或钥匙串配置。
    static func isPlaybackResumeEnabled(in defaults: UserDefaults = .standard) -> Bool {
        return defaults.bool(forKey: resumePlaybackKey)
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
        value.host = host.trimmingCharacters(in: .whitespacesAndNewlines)
        if !value.host.isEmpty { value.host = try EasyConnInvitation.ipv4(value.host) }
        if !ssid.isEmpty {
            _ = try sharedWiFiConfiguration()
        } else if !password.isEmpty || requireInstrument {
            throw ConfigurationError("请输入 Wi-Fi 名称。")
        }
        // 手动填写与扫码使用相同规则：空 IP 自动发现，显式 IP 直接握手。
        value.discoverInstrument = value.host.isEmpty
        guard carPlayPort > 0 else { throw ConfigurationError("控制端口必须在 1～65535 之间。") }
        if let carPlayWidthMillimeters, !ReceiverConfiguration.physicalWidthRange.contains(carPlayWidthMillimeters) {
            throw ConfigurationError("CarPlay 屏幕宽度必须在 100～400 毫米之间。")
        }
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
        value = value.saveImmediatePreferences()
        let defaults = UserDefaults.standard
        InstrumentVideoProfile.removeLegacyExperimentPreferences(from: defaults)
        defaults.set(value.ssid, forKey: "wifiSSID")
        defaults.set(value.host, forKey: "easyConnHost")
        defaults.set(Int(value.wifiChannel), forKey: "wifiChannel")
        defaults.set(value.discoverInstrument, forKey: "discoverInstrument")
        defaults.set(value.instrumentName, forKey: "instrumentName")
        defaults.set(value.weatherCacheMinutes, forKey: "weatherCacheMinutes")
        defaults.set(Int(value.carPlayPort), forKey: "carPlayPort")
        Self.storeCarPlayWidth(value.carPlayWidthMillimeters, in: defaults)
        return value
    }

    private static func storeCarPlayWidth(_ width: Int?, in defaults: UserDefaults) {
        if let width { defaults.set(width, forKey: carPlaySizeKey) }
        else { defaults.removeObject(forKey: carPlaySizeKey) }
    }

    /// 即时设置独立于待保存的网络输入，不读取、校验或写入 Wi-Fi 凭据。
    func saveImmediatePreferences(in defaults: UserDefaults = .standard) -> InstrumentSettings {
        defaults.set(liveActivityKeepAlive, forKey: "liveActivityBLEKeepAlive")
        defaults.set(silentAudioKeepAlive, forKey: "silentAudioKeepAlive")
        defaults.set(locationKeepAlive, forKey: "locationKeepAlive")
        defaults.set(autoConnectInstrument, forKey: "autoConnectInstrument")
        defaults.set(autoStartCarPlay, forKey: "autoStartCarPlay")
        defaults.set(autoStopCarPlayOnDisconnect, forKey: "autoStopCarPlayOnDisconnect")
        defaults.set(resumePlaybackAfterButtonListening, forKey: Self.resumePlaybackKey)
        defaults.set(squareCarPlay, forKey: "squareCarPlay")
        defaults.set(rightHandDrive, forKey: "rightHandDrive")
        defaults.set(pictureQuality.clarity.rawValue, forKey: "pictureQualityClarity")
        defaults.set(pictureQuality.frameRate.rawValue, forKey: "pictureQualityFrameRate")
        defaults.set(pictureQuality.bitrate.rawValue, forKey: "pictureQualityBitrate")
        return self
    }

    /// 只验证和保存弹窗正在编辑的输入。Wi-Fi 密码始终按该网络名称保存到钥匙串。
    func saveInput(_ input: Input, text: String, defaults: UserDefaults = .standard,
                   credentials: WiFiCredentials.Access = .system) throws -> InstrumentSettings {
        var value = self
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        switch input {
        case .ssid:
            guard text.isEmpty || ((1...32).contains(text.utf8.count) && !text.contains("\0")) else {
                throw ConfigurationError("Wi-Fi 名称必须是 1～32 字节。")
            }
            let savedPassword = try WiFiCredentials.password(for: text, access: credentials)
            value.ssid = text
            value.password = savedPassword ?? ""
            value.passwordIsKnown = savedPassword != nil
            defaults.set(text, forKey: "wifiSSID")
        case .password:
            guard !ssid.isEmpty else { throw ConfigurationError("请先设置 Wi-Fi 名称。") }
            guard text.isEmpty || ((8...63).contains(text.utf8.count) && !text.contains("\0")) else {
                throw ConfigurationError("Wi-Fi 密码必须是 8～63 字节。开放网络可留空。")
            }
            try WiFiCredentials.save(text, for: ssid, access: credentials)
            value.password = text
            value.passwordIsKnown = true
        case .host:
            value.host = trimmed.isEmpty ? "" : try EasyConnInvitation.ipv4(trimmed)
            value.discoverInstrument = value.host.isEmpty
            defaults.set(value.host, forKey: "easyConnHost")
            defaults.set(value.discoverInstrument, forKey: "discoverInstrument")
        case .channel:
            guard let number = UInt8(trimmed), (1...196).contains(number) else {
                throw ConfigurationError("Wi-Fi 信道必须是 1～196 的整数。")
            }
            value.wifiChannel = number
            defaults.set(Int(number), forKey: "wifiChannel")
        case .carPlayPort:
            guard let number = UInt16(trimmed), number > 0 else {
                throw ConfigurationError("控制端口必须是 1～65535 的整数。")
            }
            value.carPlayPort = number
            defaults.set(Int(number), forKey: "carPlayPort")
        case .carPlaySize:
            if trimmed.isEmpty {
                value.carPlayWidthMillimeters = nil
            } else {
                guard let width = Int(trimmed), ReceiverConfiguration.physicalWidthRange.contains(width) else {
                    throw ConfigurationError("请输入 100～400 毫米之间的整数，或清空输入使用自动尺寸。")
                }
                value.carPlayWidthMillimeters = width
            }
            Self.storeCarPlayWidth(value.carPlayWidthMillimeters, in: defaults)
        }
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
}
