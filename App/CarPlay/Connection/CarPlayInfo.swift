// SPDX-License-Identifier: GPL-3.0-or-later
// Capability profile adapted from PlayPort AirPlayInfoPlist/AirPlayHid.
import Foundation

enum CarPlayInfo {
    static let displayID = "b7e6c5a0-1111-4000-8000-000000000001"
    static let expandDisplayID = "b7e6c5a0-1111-4000-8000-000000000002"
    static let expandMapURL = "maps:/car/instrumentcluster/map"
    static func features(audio: Bool) -> UInt64 { audio ? 0x615653aee2 : 0x615653aee2 & ~UInt64(0x10004540a00) }
    static func build(_ config: ReceiverConfiguration, iconDirectory: URL? = Bundle.main.resourceURL?.appendingPathComponent("CarPlayIcons")) -> [String: Any] {
        let area: [String: Any] = ["widthPixels": config.width, "heightPixels": config.height, "originXPixels": 0, "originYPixels": 0]
        var view = area
        if !config.squareCarPlay { var safe = area; safe["drawUIOutsideSafeArea"] = true; view["safeArea"] = safe }
        var display: [String: Any] = ["uuid": displayID, "type": 110, "maxFPS": config.maximumFPS,
            "widthPixels": config.width, "heightPixels": config.height, "widthPhysical": config.physicalWidthMillimeters,
            "heightPhysical": config.physicalHeightMillimeters,
            "features": 10, "primaryInputDevice": 1, "viewAreas": [view], "initialViewArea": 0]
        // 委托接收端裁切时手机提供矩形视频；本项目保留矩形，不对视频应用圆角蒙版。
        if config.squareCarPlay { display["cornerMasks"] = true }
        let resource: [String: Any] = ["resourceID": 1, "transferType": 1, "transferPriority": 100,
            "takeConstraint": 100, "borrowConstraint": 100, "unborrowConstraint": 100]
        var resources = [resource]
        if config.audioEnabled { var audio = resource; audio["resourceID"] = 2; resources.append(audio) }
        let modes: [String: Any] = ["resources": resources, "appStates": [
            ["appStateID": 2, "state": false], ["appStateID": 1, "speechMode": -1], ["appStateID": 3, "state": false]]]
        let hid: [String: Any] = ["hidProductID": 1, "hidVendorID": 2, "hidCountryCode": 0,
            "uuid": "2a2a2a2a", "name": "TDS Car Kit Touchscreen", "displayUUID": displayID,
            "hidDescriptor": descriptor(width: config.width, height: config.height)]
        var info: [String: Any] = ["sourceVersion": "509.11", "features": NSNumber(value: features(audio: config.audioEnabled)), "statusFlags": 4,
            "model": "TDSCarKit1,1", "manufacturer": "TDS Car Kit", "deviceID": config.deviceID,
            "bluetoothIDs": [config.deviceID], "name": config.name, "rightHandDrive": config.rightHandDrive,
            "keepAliveLowPower": false, "keepAliveSendStatsAsBody": false, "modes": modes,
            "displays": [display], "hidDevices": [hid] + CarPlayShortcut.hidDevices(displayUUID: displayID)]
        if config.carPlayExpandEnabled {
            let displays = expandDisplays(main: display, maxFPS: config.maximumFPS)
            info["displays"] = displays
            info["displayPanels"] = displays
            info["extendedFeatures"] = ["viewAreas", "altScreen"]
            info["enablesMapAppearance"] = true
        }
        info["oemIconVisible"] = true
        info["oemIconLabel"] = "仪表投屏"
        let icons: [[String: Any]] = [60, 120, 180].compactMap { size in
            guard let url = iconDirectory?.appendingPathComponent("CarPlayIcon\(size).png"),
                  let data = try? Data(contentsOf: url), !data.isEmpty else { return nil }
            return ["imageData": data, "widthPixels": size, "heightPixels": size, "prerendered": true]
        }
        if !icons.isEmpty { info["oemIcons"] = icons }
        if config.audioEnabled {
            // Wireless CarPlay requires a compressed codec for every interactive
            // voice/alternate category, even when only music is currently playing.
            let types: [(Int, String)] = [(100,"compatibility"),(101,"compatibility"),(100,"default"),
                (100,"media"),(100,"alert"),(100,"telephony"),(100,"speechRecognition"),(101,"default")]
            let profiles: [(Int, String, Int, Int)] = [
                (100, "compatibility", 0x8854, 0x54),
                (101, "compatibility", 0x8800, 0),
                (100, "default", 0x30000050, 0x30000050),
                (100, "media", 0x8800, 0),
                (100, "alert", 0x40008800, 0),
                (100, "telephony", 0x70000150, 0x70000150),
                (100, "speechRecognition", 0x20000040, 0x20000040),
                (101, "default", 0x40008800, 0),
                (102, "media", 0xc00000, 0)]
            info["audioFormats"] = profiles.map { type, audioType, output, input -> [String: Any] in
                var entry: [String: Any] = ["type": type, "audioType": audioType, "audioOutputFormats": output]
                if input != 0 { entry["audioInputFormats"] = input }
                return entry
            }
            // A type-only latency entry is the fallback for requests without an audioType.
            info["audioLatencies"] = (types + [(102,"media"),(102,"default")]).map { ["type": $0.0, "audioType": $0.1, "inputLatencyMicros": 0, "outputLatencyMicros": $0.0 == 102 ? 200000 : 50000] as [String: Any] }
                + [100, 101, 102].map { ["type": $0, "inputLatencyMicros": 0, "outputLatencyMicros": $0 == 102 ? 200000 : 50000] as [String: Any] }
        }
        return info
    }

    /// 保留主屏标识，为独立地图声明 560×384 的仪表显示面板和视频流。
    private static func expandDisplays(main: [String: Any], maxFPS: Int) -> [[String: Any]] {
        let bounds = ["originXPixels": 0, "originYPixels": 0, "widthPixels": 560, "heightPixels": 384]
        var mapArea: [String: Any] = bounds
        mapArea["safeArea"] = bounds
        var insetArea = mapArea
        insetArea["safeArea"] = ["originXPixels": 24, "originYPixels": 24, "widthPixels": 384, "heightPixels": 336]
        let mainStream: [String: Any] = ["uuid": displayID, "originXPixels": 0, "originYPixels": 0, "zIndex": 0]
        var expandStream = mainStream
        expandStream["uuid"] = expandDisplayID
        expandStream["initialURL"] = expandMapURL
        var mainPanel = main
        mainPanel["uid"] = displayID
        mainPanel["initialVideoStreams"] = [mainStream]
        let expand: [String: Any] = ["uuid": expandDisplayID, "uid": expandDisplayID, "type": 111,
            "name": "Instrument Cluster", "properties": ["Instrument Cluster", "showsInstruments"],
            "widthPixels": 560, "heightPixels": 384, "widthPhysical": 126, "heightPhysical": 86,
            "maxFPS": min(30, maxFPS), "initialURL": expandMapURL, "initialVideoStreams": [expandStream],
            "viewAreas": [mapArea, insetArea], "initialViewArea": CarPlayExpandCommand.ViewArea.full.rawValue,
            "adjacentViewAreas": CarPlayExpandCommand.ViewArea.full.adjacent,
            "nightMode": false, "cornerMasks": false, "limitedUI": false, "limitedUIElements": [Int]()]
        return [mainPanel, expand]
    }
    private static func descriptor(width: Int, height: Int) -> Data {
        let finger: [UInt8] = [0x05,0x0d,0x09,0x22,0xa1,0x02,0x09,0x38,0x75,0x08,0x95,0x01,0x81,0x02,
            0x15,0x00,0x25,0x01,0x09,0x33,0x75,0x01,0x95,0x01,0x81,0x02,0x95,0x07,0x81,0x03,
            0x05,0x01,0x26,UInt8(truncatingIfNeeded: width),UInt8(truncatingIfNeeded: width >> 8),
            0x09,0x30,0x75,0x10,0x95,0x01,0x81,0x02,0x26,UInt8(truncatingIfNeeded: height),UInt8(truncatingIfNeeded: height >> 8),
            0x09,0x31,0x81,0x02,0xc0]
        return Data([0x05,0x0d,0x09,0x04,0xa1,0x01] + finger + finger + [0xc0])
    }
}
