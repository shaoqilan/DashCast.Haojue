import Foundation
import Security

/// 验证分辨率保存、扫码保留，以及实际 CarPlay 显示配置。
enum InstrumentSettingsSmoke {
    static func run(iconDirectory: URL) throws {
        try verifyIndependentSettingWrites()
        verifyKeepAliveSessionHandoff()
        let defaults = UserDefaults.standard
        let keys = ["wifiSSID", "easyConnHost", "speakerAudio", "liveActivityBLEKeepAlive", "silentAudioKeepAlive", "residentSilentAudioKeepAlive", "locationKeepAlive", "instrumentButtonBindings", "rightHandDrive", "carPlayResolution", "lastConnectedInstrumentResolution", "autoConnectInstrument", "autoStartCarPlay", "autoStopCarPlayOnDisconnect", "wifiChannel", "squareCarPlay", "discoverInstrument", "instrumentName", "weatherCacheMinutes", "carPlayPort", "mediaButtonTest"]
        let retiredVideoKeys = ["videoExperimentBitrate", "videoExperimentMatrix", "videoExperimentRange", "videoExperimentDither", "videoExperimentPassthrough"]
        let previousVideoKeys = defaults.dictionaryRepresentation().keys.filter { $0.hasPrefix("videoExperiment") }
        let pictureQualityKeys = ["pictureQualityClarity", "pictureQualityFrameRate", "pictureQualityBitrate"]
        let previous = Set(keys + retiredVideoKeys + previousVideoKeys + pictureQualityKeys + ["carPlayWidthMillimeters"])
            .map { ($0, defaults.object(forKey: $0)) }
        defer {
            for (key, value) in previous {
                if let value { defaults.set(value, forKey: key) }
                else { defaults.removeObject(forKey: key) }
            }
        }
        defaults.set(true, forKey: "mediaButtonTest")
        for key in retiredVideoKeys { defaults.set("legacy-value", forKey: key) }
        _ = InstrumentSettings.preferences()
        precondition(retiredVideoKeys.allSatisfy { defaults.object(forKey: $0) == nil })
        for key in retiredVideoKeys { defaults.set(true, forKey: key) }
        _ = try InstrumentSettings.empty.save()
        precondition(retiredVideoKeys.allSatisfy { defaults.object(forKey: $0) == nil })
        print("PASS: settings load and save remove legacy video quality preferences")
        for key in pictureQualityKeys { defaults.removeObject(forKey: key) }
        let defaultQuality = InstrumentSettings.preferences().pictureQuality
        precondition(defaultQuality.clarity == .standard && defaultQuality.frameRate == .fps30)
        precondition(defaultQuality.bitrate == .mbps4 && defaultQuality.bitrate.bitsPerSecond == 4_194_304)
        var custom = InstrumentSettings.empty
        custom.pictureQuality = .init(clarity: .extreme, frameRate: .fps60, bitrate: .mbps8)
        _ = custom.saveImmediatePreferences()
        let restored = InstrumentSettings.preferences()
        precondition(restored.pictureQuality == custom.pictureQuality)
        let size = InstrumentSettings.Resolution.haojueInstrument
        var receiver = ReceiverConfiguration(address: "127.0.0.1", ssid: "", password: "", deviceID: "02:00:00:00:00:01")
        receiver.setDisplay(quality: restored.pictureQuality, instrumentSize: size)
        let displays = CarPlayInfo.build(receiver)["displays"] as! [[String: Any]]
        precondition(displays[0]["widthPixels"] as? Int == 3200 && displays[0]["heightPixels"] as? Int == 1536)
        precondition(displays[0]["maxFPS"] as? Int == 60)
        defaults.removeObject(forKey: "carPlayWidthMillimeters")
        defaults.removeObject(forKey: "lastConnectedInstrumentResolution")
        precondition(InstrumentSettings.preferences().carPlayWidthMillimeters == nil)
        precondition(InstrumentSettings.preferences().effectiveCarPlayWidthMillimeters == 180)
        precondition(displays[0]["widthPhysical"] as? Int == 180 && displays[0]["heightPhysical"] as? Int == 86)
        defaults.set("1280x720", forKey: "lastConnectedInstrumentResolution")
        precondition(InstrumentSettings.preferences().effectiveCarPlayWidthMillimeters == 288)
        let auto = InstrumentSettings.preferences()
        var autoReceiver = receiver
        autoReceiver.setDisplay(quality: auto.pictureQuality, instrumentSize: auto.resolution)
        autoReceiver.physicalWidthMillimeters = auto.effectiveCarPlayWidthMillimeters
        precondition(autoReceiver.width == 5120 && autoReceiver.physicalHeightMillimeters == 162)
        for width in [100, 200, 250, 273, 300, 350, 400] {
            let saved = try InstrumentSettings.empty.saveInput(.carPlaySize, text: String(width))
            precondition(saved.carPlayWidthMillimeters == width)
            precondition(InstrumentSettings.preferences().carPlayWidthMillimeters == width)
        }
        for invalid in ["99", "401", "250.5"] {
            precondition((try? InstrumentSettings.empty.saveInput(.carPlaySize, text: invalid)) == nil)
            precondition(InstrumentSettings.preferences().carPlayWidthMillimeters == 400)
        }
        receiver.physicalWidthMillimeters = 273
        let resizedDisplays = CarPlayInfo.build(receiver)["displays"] as! [[String: Any]]
        precondition(resizedDisplays[0]["widthPhysical"] as? Int == 273 && resizedDisplays[0]["heightPhysical"] as? Int == 131)
        precondition(resizedDisplays[0]["widthPixels"] as? Int == 3200 && resizedDisplays[0]["heightPixels"] as? Int == 1536)
        for empty in ["", "  "] {
            _ = try InstrumentSettings.preferences().saveInput(.carPlaySize, text: "250")
            let restoredAuto = try InstrumentSettings.preferences().saveInput(.carPlaySize, text: empty)
            precondition(restoredAuto.carPlayWidthMillimeters == nil && restoredAuto.effectiveCarPlayWidthMillimeters == 288)
            precondition(defaults.object(forKey: "carPlayWidthMillimeters") == nil)
        }
        defaults.set(401, forKey: "carPlayWidthMillimeters")
        precondition(InstrumentSettings.preferences().effectiveCarPlayWidthMillimeters == 288)
        defaults.removeObject(forKey: "carPlayWidthMillimeters")
        defaults.removeObject(forKey: "lastConnectedInstrumentResolution")
        print("PASS: CarPlay estimates physical size from negotiated pixels and lets custom millimeters override it")
        for key in pictureQualityKeys { defaults.set(-1, forKey: key) }
        precondition(InstrumentSettings.preferences().pictureQuality == defaultQuality)
        for key in pictureQualityKeys { defaults.removeObject(forKey: key) }
        print("PASS: picture quality defaults, persistence, invalid preference fallback and scaled CarPlay display")
        defaults.set(Data([1,2,3]), forKey: "instrumentButtonBindings")
        _ = InstrumentSettings.preferences()
        precondition(defaults.object(forKey: "mediaButtonTest") == nil)
        precondition(defaults.object(forKey: "instrumentButtonBindings") == nil)
        print("PASS: obsolete media experiment and button bindings are cleared without restoring input handlers")
        defaults.set(true, forKey: "residentSilentAudioKeepAlive")
        defaults.set(true, forKey: "silentAudioKeepAlive")
        let idle = KeepAliveContext(settings: InstrumentSettings.preferences(), instrumentActive: false, carPlayRunning: false)
        precondition(!idle.silentAudioRequested, "A legacy resident preference must not start audio without a session")
        defaults.removeObject(forKey: "locationKeepAlive")
        precondition(!InstrumentSettings.preferences().locationKeepAlive)
        precondition(!InstrumentSettings.empty.locationKeepAlive)
        defaults.removeObject(forKey: "carPlayPort")
        precondition(InstrumentSettings.preferences().carPlayPort == 7000)
        precondition(InstrumentSettings.empty.carPlayPort == 7000)
        for invalid in [-1, 0, 65536, 999999] {
            defaults.set(invalid, forKey: "carPlayPort")
            precondition(InstrumentSettings.preferences().carPlayPort == 7000)
        }
        for port in [UInt16(1), 7000, 7002, 65535] {
            var value = InstrumentSettings.empty; value.carPlayPort = port
            _ = try value.save()
            precondition(InstrumentSettings.preferences().carPlayPort == port)
        }
        var invalidPort = InstrumentSettings.empty; invalidPort.carPlayPort = 0
        precondition((try? invalidPort.validated(requireInstrument: false)) == nil)
        print("PASS: CarPlay control port default, range validation and persistence including 7002")
        defaults.removeObject(forKey: "weatherCacheMinutes")
        precondition(InstrumentSettings.preferences().weatherCacheMinutes == 30)
        precondition(InstrumentSettings.empty.weatherCacheMinutes == 30)
        for invalid in [-1, 0, 15, 999] {
            defaults.set(invalid, forKey: "weatherCacheMinutes")
            precondition(InstrumentSettings.preferences().weatherCacheMinutes == 30)
        }
        for minutes in InstrumentSettings.weatherCacheOptions {
            var value = InstrumentSettings.empty; value.weatherCacheMinutes = minutes
            _ = try value.save()
            precondition(InstrumentSettings.preferences().weatherCacheMinutes == minutes)
        }
        var invalidWeather = InstrumentSettings.empty; invalidWeather.weatherCacheMinutes = 0
        precondition((try? invalidWeather.validated(requireInstrument: false)) == nil)
        print("PASS: configurable weather cache defaults to 30 minutes, persists valid options and rejects invalid values")
        defaults.removeObject(forKey: "carPlayResolution")
        defaults.removeObject(forKey: "liveActivityBLEKeepAlive")
        defaults.removeObject(forKey: "silentAudioKeepAlive")
        defaults.removeObject(forKey: "autoConnectInstrument")
        defaults.removeObject(forKey: "autoStartCarPlay")
        defaults.removeObject(forKey: "autoStopCarPlayOnDisconnect")
        precondition(!InstrumentSettings.preferences().autoStopCarPlayOnDisconnect && !InstrumentSettings.empty.autoStopCarPlayOnDisconnect)
        defaults.removeObject(forKey: "squareCarPlay")
        precondition(!InstrumentSettings.preferences().squareCarPlay)
        precondition(!InstrumentSettings.preferences().autoConnectInstrument && !InstrumentSettings.preferences().autoStartCarPlay)
        defaults.set(true, forKey: "speakerAudio") // 旧版声音偏好不再开启虚拟 CarPlay 音频。
        precondition(!InstrumentSettings.preferences().liveActivityKeepAlive && InstrumentSettings.preferences().silentAudioKeepAlive)
        precondition(InstrumentSettings.empty.silentAudioKeepAlive)
        defaults.set(false, forKey: "silentAudioKeepAlive")
        precondition(!InstrumentSettings.preferences().silentAudioKeepAlive, "explicit opt-out must survive reload")
        defaults.set(true, forKey: "silentAudioKeepAlive")
        precondition(InstrumentSettings.preferences().silentAudioKeepAlive)
        defaults.removeObject(forKey: "lastConnectedInstrumentResolution")
        precondition(InstrumentSettings.preferences().resolution == .haojueInstrument)
        precondition(InstrumentSettings.lastConnectedResolution == nil)
        defaults.set("1280x720", forKey: "carPlayResolution")
        precondition(InstrumentSettings.preferences().resolution == .haojueInstrument, "legacy manual preset must not be mistaken for a connected instrument")
        defaults.set("invalid", forKey: "carPlayResolution")
        precondition(InstrumentSettings.preferences().resolution == .haojueInstrument)
        let invitation = try EasyConnInvitation(payload: "http://192.168.70.72/connect?action=wifi&ssid=Test&pwd=&ip=192.168.70.72")
        let carQR = try EasyConnInvitation(payload: "http://www.carbit.com.cn/downsdk/767/768/_sdk?modelid=66660798&action=9&ssid=DIRECT-go-Test&pwd=12345678&name=HJ-Sync-Test")
        var previousNetwork = InstrumentSettings.empty.applying(invitation)
        previousNetwork.autoConnectInstrument = true; previousNetwork.autoStartCarPlay = true
        previousNetwork.carPlayPort = 7002
        let discoveredNetwork = try previousNetwork.applying(carQR).validated(requireInstrument: true)
        precondition(discoveredNetwork.host.isEmpty && discoveredNetwork.discoverInstrument && discoveredNetwork.canConnect)
        precondition(discoveredNetwork.carPlayPort == 7002, "QR changes must preserve the CarPlay control port")
        precondition(discoveredNetwork.autoConnectInstrument && discoveredNetwork.autoStartCarPlay)
        // 偏好保存测试不写真实网络密码到测试机器钥匙串。
        var preferenceOnly = discoveredNetwork; preferenceOnly.ssid = ""; preferenceOnly.password = ""
        _ = try preferenceOnly.save()
        precondition(InstrumentSettings.preferences().host.isEmpty && InstrumentSettings.preferences().discoverInstrument)
        precondition(InstrumentSettings.preferences().instrumentName == "HJ-Sync-Test")
        precondition(!discoveredNetwork.applying(invitation).discoverInstrument, "explicit QR IP must bypass discovery")
        print("PASS: no-IP QR clears stale IP, persists discovery and preserves auto-connect settings")
        defaults.removeObject(forKey: "wifiChannel")
        precondition(InstrumentSettings.preferences().wifiChannel == 36)
        for invalid in [-1, 0, 197, 999] {
            defaults.set(invalid, forKey: "wifiChannel")
            precondition(InstrumentSettings.preferences().wifiChannel == 36)
        }
        for channel in [UInt8(1), 6, 36, 149, 196] {
            var value = InstrumentSettings.empty
            value.wifiChannel = channel; _ = try value.save()
            precondition(InstrumentSettings.preferences().wifiChannel == channel)
            precondition(value.applying(invitation).wifiChannel == channel)
        }
        var invalidChannel = InstrumentSettings.empty; invalidChannel.wifiChannel = 0
        precondition((try? invalidChannel.validated(requireInstrument: false)) == nil)
        print("PASS: Wi-Fi channel defaults, validation, persistence and QR preservation")
        // 同一网络配置供 CarPlay 和仪表校验，扫码整体覆盖网络值且保留其它偏好。
        var shared = InstrumentSettings.empty
        shared.ssid = "Home-Test"; shared.password = "home-test-pass"; shared.wifiChannel = 149; shared.carPlayPort = 7002
        let network = try shared.sharedWiFiConfiguration()
        precondition(network.ssid == shared.ssid && network.password == shared.password && network.channel == shared.wifiChannel)
        let start = try AccessoryMessages.startSession(address: "192.168.75.26", port: shared.carPlayPort, deviceID: "02:00:00:00:00:01", wifi: network)
        let wireless = try IAP2Parameter.parse(start.parameters.first { $0.id == 1 }!.value)
        precondition(wireless.first { $0.id == 0 }?.value == Data("Home-Test\0".utf8))
        precondition(wireless.first { $0.id == 1 }?.value == Data("home-test-pass\0".utf8))
        precondition(wireless.first { $0.id == 2 }?.value == Data([149]))
        let qrBase = "http://192.168.70.72/connect?action=wifi&ssid=Cluster-Test&pwd=cluster-pass&ip=192.168.70.72"
        for (parameter, channel) in [("channel=6", UInt8(6)), ("wifiChannel=36", UInt8(36))] {
            let scanned = try shared.applying(EasyConnInvitation(payload: qrBase + "&" + parameter)).validated(requireInstrument: true)
            let sharedNetwork = try scanned.sharedWiFiConfiguration()
            precondition(scanned.ssid == "Cluster-Test" && scanned.password == "cluster-pass" && scanned.wifiChannel == channel)
            precondition(sharedNetwork.ssid == scanned.ssid && sharedNetwork.password == scanned.password && sharedNetwork.channel == channel)
            precondition(scanned.carPlayPort == 7002)
        }
        let withoutChannel = try shared.applying(EasyConnInvitation(payload: qrBase))
        precondition(withoutChannel.wifiChannel == 149)
        for invalid in ["channel=0", "channel=197", "channel=", "channel=1.5", "channel=6&wifiChannel=36"] {
            precondition((try? EasyConnInvitation(payload: qrBase + "&" + invalid)) == nil)
        }
        print("PASS: shared Wi-Fi feeds CarPlay session fields; QR overwrites network and optional channel without resetting CarPlay port")

        for square in [false, true] {
            var value = InstrumentSettings.empty; value.squareCarPlay = square; _ = try value.save()
            precondition(InstrumentSettings.preferences().squareCarPlay == square)
            precondition(value.applying(invitation).squareCarPlay == square)
            var config = ReceiverConfiguration(address: "127.0.0.1", ssid: "", password: "", deviceID: "02:00:00:00:00:01")
            config.squareCarPlay = square
            let info = CarPlayInfo.build(config)
            precondition((info["hidDevices"] as? [[String: Any]])?.count == 3, "both display modes must retain touch, knob and media input")
            let display = (info["displays"] as! [[String: Any]])[0]
            let area = (display["viewAreas"] as! [[String: Any]])[0]
            precondition((display["cornerMasks"] as? Bool == true) == square)
            precondition((area["safeArea"] == nil) == square, "corner masks and safeArea must never be declared together")
            _ = try PropertyListSerialization.data(fromPropertyList: info, format: .binary, options: 0)
        }
        print("PASS: square CarPlay defaults, persistence, QR preservation and mutually exclusive corner-mask/safe-area declarations")
        precondition(!InstrumentSettings.empty.canConnect)
        var complete = InstrumentSettings.empty.applying(invitation)
        precondition(complete.canConnect, "configured open Wi-Fi and IPv4 must permit connection")
        complete.passwordIsKnown = false
        precondition(!complete.canConnect, "unknown credentials must not auto-connect")
        complete.passwordIsKnown = true; complete.host = ""
        precondition(complete.canConnect, "saved Wi-Fi with empty IP must support discovery without a QR scan")
        let manual = try complete.validated(requireInstrument: true)
        precondition(manual.host.isEmpty && manual.discoverInstrument)
        var padded = complete; padded.host = "  \n "
        let trimmed = try padded.validated(requireInstrument: true)
        precondition(trimmed.host.isEmpty && trimmed.discoverInstrument)
        var explicit = manual; explicit.host = "192.168.13.1"
        let explicitValidated = try explicit.validated(requireInstrument: true)
        precondition(!explicitValidated.discoverInstrument)
        explicit.host = "invalid"
        precondition((try? explicit.validated(requireInstrument: true)) == nil)
        print("PASS: first manual connection accepts empty/whitespace IP for discovery, preserves explicit-IP priority and rejects malformed IP")
        complete.host = "invalid"
        precondition(!complete.canConnect, "invalid IPv4 must not auto-connect")
        complete.host = invitation.host; complete.ssid = ""
        precondition(!complete.canConnect, "missing Wi-Fi name must not auto-connect")
        for connect in [false, true] {
            for start in [false, true] {
                var value = InstrumentSettings.empty
                value.autoConnectInstrument = connect; value.autoStartCarPlay = start
                _ = try value.save()
                let restored = InstrumentSettings.preferences()
                precondition(restored.autoConnectInstrument == connect && restored.autoStartCarPlay == start)
                let scanned = restored.applying(invitation)
                precondition(scanned.autoConnectInstrument == connect && scanned.autoStartCarPlay == start)
            }
        }
        for stop in [false, true] {
            var value = InstrumentSettings.empty
            value.autoStopCarPlayOnDisconnect = stop
            _ = try value.save()
            let restored = InstrumentSettings.preferences()
            precondition(restored.autoStopCarPlayOnDisconnect == stop)
            precondition(restored.applying(invitation).autoStopCarPlayOnDisconnect == stop)
            precondition(restored.applying(carQR).autoStopCarPlayOnDisconnect == stop)
        }
        print("PASS: auto-connect defaults/persistence/QR preservation and complete network configuration requirements")
        print("PASS: auto-stop on instrument disconnect defaults off, persists both states and survives IP/no-IP QR updates")
        for live in [false, true] {
            for silent in [false, true] {
                var settings = InstrumentSettings.empty
                settings.liveActivityKeepAlive = live; settings.silentAudioKeepAlive = silent
                _ = try settings.save()
                let restored = InstrumentSettings.preferences()
                precondition(restored.liveActivityKeepAlive == live && restored.silentAudioKeepAlive == silent)
                let scanned = restored.applying(invitation)
                precondition(scanned.liveActivityKeepAlive == live && scanned.silentAudioKeepAlive == silent)
            }
        }
        var locationOnly = InstrumentSettings.empty
        locationOnly.silentAudioKeepAlive = false
        for enabled in [true, false] {
            locationOnly.locationKeepAlive = enabled
            _ = locationOnly.saveImmediatePreferences()
            let restored = InstrumentSettings.preferences()
            precondition(restored.locationKeepAlive == enabled)
            precondition(restored.applying(invitation).locationKeepAlive == enabled)
        }
        precondition(InstrumentSettings.Resolution(rawValue: "800x384") == .haojueInstrument)
        precondition(InstrumentSettings.Resolution.haojueInstrument.dimensions.width == 800)
        precondition(InstrumentSettings.Resolution.haojueInstrument.dimensions.height == 384)
        for resolution in [InstrumentSettings.Resolution.haojueInstrument,
                           InstrumentSettings.Resolution(width: 1024, height: 600)!,
                           InstrumentSettings.Resolution(width: 1280, height: 720)!] {
            InstrumentSettings.rememberConnectedResolution(resolution)
            var settings = InstrumentSettings.empty
            settings.resolution = resolution
            _ = try settings.save()
            precondition(InstrumentSettings.preferences().resolution == resolution)
            precondition(settings.applying(invitation).resolution == resolution)
            var config = ReceiverConfiguration(address: "127.0.0.1", ssid: "", password: "", deviceID: "02:00:00:00:00:01")
            config.width = settings.resolution.dimensions.width
            config.height = settings.resolution.dimensions.height
            precondition(config.name == "MotoCar")
            precondition(!config.audioEnabled)
            let info = CarPlayInfo.build(config, iconDirectory: iconDirectory)
            precondition(info["audioFormats"] == nil && info["audioLatencies"] == nil)
            let resources = (info["modes"] as! [String: Any])["resources"] as! [[String: Any]]
            precondition(resources.count == 1 && resources[0]["resourceID"] as? Int == 1)
            precondition((info["features"] as! NSNumber).uint64Value == CarPlayInfo.features(audio: false))
            precondition(info["name"] as? String == "MotoCar")
            precondition(info["oemIconLabel"] as? String == "仪表投屏" && info["oemIconVisible"] as? Bool == true)
            guard let icons = info["oemIcons"] as? [[String: Any]] else {
                throw CocoaError(.fileReadNoSuchFile, userInfo: [NSFilePathErrorKey: iconDirectory.path])
            }
            precondition(icons.count == 3)
            for icon in icons {
                let png = icon["imageData"] as! Data
                precondition(png.starts(with: [137,80,78,71,13,10,26,10]) && icon["prerendered"] as? Bool == true)
            }
            _ = try PropertyListSerialization.data(fromPropertyList: info, format: .binary, options: 0)
            let devices = info["hidDevices"] as! [[String: Any]]
            precondition(devices.count == 3, "touch, knob and media devices must all be advertised")
            precondition(devices[0]["uuid"] as? String == "2a2a2a2a", "original touch UUID must remain stable")
            precondition(Set(devices.compactMap { $0["uuid"] as? String }) == ["2a2a2a2a", "2a2a2a2b", "2a2a2a2c"])
            precondition(devices[1]["hidDescriptor"] as? Data == CarPlayShortcut.knobDescriptor)
            precondition(devices[2]["hidDescriptor"] as? Data == CarPlayShortcut.mediaDescriptor)
            precondition(devices.allSatisfy { $0["displayUUID"] as? String == CarPlayInfo.displayID })
            let display = (info["displays"] as! [[String: Any]])[0]
            precondition(display["features"] as? Int == 10)
            precondition(display["widthPixels"] as? Int == config.width)
            precondition(display["heightPixels"] as? Int == config.height)
            let area = (display["viewAreas"] as! [[String: Any]])[0]
            precondition(area["widthPixels"] as? Int == config.width && area["heightPixels"] as? Int == config.height)
        }
        let latest = InstrumentSettings.Resolution(width: 1024, height: 600)!
        let staleDraft = InstrumentSettings.empty
        InstrumentSettings.rememberConnectedResolution(latest)
        _ = try staleDraft.save()
        precondition(InstrumentSettings.preferences().resolution == latest, "saving a stale settings form must not overwrite the latest negotiation")
        defaults.set("801x384", forKey: "lastConnectedInstrumentResolution")
        precondition(InstrumentSettings.lastConnectedResolution == nil && InstrumentSettings.preferences().resolution == .haojueInstrument)
        print("PASS: keep-alive defaults/persistence/QR preservation, video-only audio capability and connected instrument size history")
    }

    private static func verifyKeepAliveSessionHandoff() {
        var settings = InstrumentSettings.empty
        settings.silentAudioKeepAlive = true
        settings.locationKeepAlive = true
        let instrument = KeepAliveContext(settings: settings, instrumentActive: true, carPlayRunning: false)
        let both = KeepAliveContext(settings: settings, instrumentActive: true, carPlayRunning: true)
        let carPlay = KeepAliveContext(settings: settings, instrumentActive: false, carPlayRunning: true)
        let idle = KeepAliveContext(settings: settings, instrumentActive: false, carPlayRunning: false)
        precondition(instrument.needsUpdate(after: idle, event: .stateChanged))
        precondition(carPlay.needsUpdate(after: idle, event: .stateChanged))
        precondition(instrument.sessionActive && instrument.silentAudioRequested && instrument.locationEnabled)
        precondition(!both.needsUpdate(after: instrument, event: .stateChanged))
        precondition(!instrument.needsUpdate(after: both, event: .stateChanged))
        precondition(!carPlay.needsUpdate(after: both, event: .stateChanged))
        precondition(idle.needsUpdate(after: carPlay, event: .stateChanged) && !idle.sessionActive && !idle.silentAudioRequested)
        precondition(instrument.needsUpdate(after: instrument, event: .enteredForeground))
        settings.silentAudioKeepAlive = false
        let locationOnly = KeepAliveContext(settings: settings, instrumentActive: false, carPlayRunning: true)
        precondition(locationOnly.needsUpdate(after: carPlay, event: .stateChanged))
        precondition(!locationOnly.silentAudioRequested && locationOnly.locationEnabled)
        print("PASS: instrument and CarPlay share a deduplicated keep-alive lifecycle")
    }

    /// 即时偏好不写网络表单；逐项修改时，密码写往当前选定的网络。
    private static func verifyIndependentSettingWrites() throws {
        let suite = "DashCastSettingsSmoke." + UUID().uuidString
        guard let defaults = UserDefaults(suiteName: suite) else {
            throw ConfigurationError("无法创建设置测试域")
        }
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("OldNetwork", forKey: "wifiSSID")
        defaults.set("192.168.1.1", forKey: "easyConnHost")
        defaults.set(7000, forKey: "carPlayPort")
        var value = InstrumentSettings.empty
        value.ssid = "OldNetwork"
        value.password = "fixture-old-password"
        value.passwordIsKnown = true
        value.host = "unsaved input"
        value.carPlayPort = 0
        value.silentAudioKeepAlive = false
        value.rightHandDrive = true
        let updated = value.saveImmediatePreferences(in: defaults)
        precondition(!InstrumentSettings.isPlaybackResumeEnabled(in: defaults))
        var playbackResume = updated
        playbackResume.resumePlaybackAfterButtonListening = true
        _ = playbackResume.saveImmediatePreferences(in: defaults)
        precondition(InstrumentSettings.isPlaybackResumeEnabled(in: defaults))
        precondition(defaults.bool(forKey: "rightHandDrive") && !updated.silentAudioKeepAlive)
        precondition(defaults.string(forKey: "easyConnHost") == "192.168.1.1" && defaults.integer(forKey: "carPlayPort") == 7000)

        var wroteNetwork: String?
        let access = WiFiCredentials.Access(read: { _ in (errSecItemNotFound, nil) },
            update: { query, _ in
                wroteNetwork = query[kSecAttrAccount as String] as? String
                return errSecSuccess
            }, add: { _ in errSecSuccess }, delete: { _ in errSecSuccess })
        value = try updated.saveInput(.ssid, text: "NewNetwork", defaults: defaults, credentials: access)
        precondition(value.ssid == "NewNetwork" && !value.passwordIsKnown && value.password.isEmpty)
        precondition(wroteNetwork == nil && defaults.string(forKey: "wifiSSID") == "NewNetwork")
        value = try value.saveInput(.password, text: "", defaults: defaults, credentials: access)
        precondition(wroteNetwork == "NewNetwork" && value.passwordIsKnown)
        value = try value.saveInput(.carPlayPort, text: "7002", defaults: defaults, credentials: access)
        precondition(value.carPlayPort == 7002 && defaults.integer(forKey: "carPlayPort") == 7002)
        precondition(defaults.string(forKey: "easyConnHost") == "192.168.1.1")
    }
}
