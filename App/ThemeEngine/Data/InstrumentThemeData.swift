import Foundation

/// 绘图只读取快照，无需接触 CarPlay、定位权限或车辆硬件。
struct InstrumentThemeData: Equatable {
    struct GPS: Equatable {
        let speed: Double?
        let heading: Double?
        let altitude: Double?
        let latitude: Double
        let longitude: Double
        var metrics: [String: Double] = [:]
    }

    struct Media: Equatable {
        var title: String?
        var artist: String?
        var playing: Bool?
    }

    struct Vehicle: Equatable {
        var rpm: Double?
        var gear: String?
        var fuel: Double?
    }

    struct Event: Equatable {
        var key = ""
        var source: String?
        var gesture: String?
        var sequence = 0
        var timestamp: TimeInterval?
    }

    struct CarPlay: Equatable {
        var state: DashCastCarPlayState = .stopped
        var videoReady = false
        var expandVideoReady = false
        var commandReady = false
    }

    struct ActionResult: Equatable {
        var status = ""
        var key = ""
    }

    var navigation: InstrumentThemeNavigation
    var distance: UInt32?
    var currentRoad: String?
    var nextRoad: String?
    var remainingDistance: UInt32?
    var remainingTime: UInt64?
    var gps: GPS?
    var motion: [String: Double] = [:]
    var calibrated = false
    var media = Media()
    var vehicle = Vehicle()
    var time = ""
    var date = ""
    var weekday = ""
    var darkMode = false
    var battery: Double?
    var instrumentConnected = false
    var carPlayConnected = false
    var event = Event()
    var carPlay = CarPlay()
    var actionResult = ActionResult()

    static let sample = InstrumentThemeData(
        navigation: .sample, distance: 320, currentRoad: "江南大道", nextRoad: "滨江大道",
        remainingDistance: 8_600, remainingTime: 1_080,
        gps: GPS(speed: 62, heading: 180, altitude: 35, latitude: 0, longitude: 0,
                 metrics: ["acceleration": 1.18, "longitudinalG": 0.12, "estimatedLean": 20]),
        motion: ["lean": 24, "maxLeftLean": 32, "maxRightLean": 28], calibrated: true,
        media: Media(title: "示例曲目", artist: "DashCast", playing: true),
        time: "20:06", date: "2026.12.13", weekday: "周日", battery: 86, instrumentConnected: true, carPlayConnected: true,
        carPlay: CarPlay(state: .running, videoReady: true, commandReady: true)
    )

    func scriptValues(displaySpeed: Double?) -> [String: Any] {
        func optional<T>(_ value: T?) -> Any {
            if let value { return value }
            return NSNull()
        }
        func text(_ value: String?) -> String { return String((value ?? "").prefix(160)) }
        var gpsValues: [String: Any] = [
            "available": gps != nil, "speed": optional(gps?.speed), "displaySpeed": optional(displaySpeed),
            "heading": optional(gps?.heading), "altitude": optional(gps?.altitude),
            "latitude": optional(gps?.latitude), "longitude": optional(gps?.longitude)
        ]
        for key in InstrumentThemeScript.gpsMetrics { gpsValues[key] = optional(gps?.metrics[key]) }
        var motionValues: [String: Any] = ["available": !motion.isEmpty, "calibrated": calibrated]
        for key in InstrumentThemeScript.motionMetrics { motionValues[key] = optional(motion[key]) }
        return [
            "navigation": [
                "active": navigation.phase == .navigating || navigation.phase == .sample,
                "phase": navigation.phase.rawValue, "title": text(navigation.title),
                "direction": text(navigation.symbol), "distance": optional(distance),
                "distanceText": text(navigation.nextDistance), "instruction": text(navigation.instruction),
                "currentRoad": text(currentRoad), "nextRoad": text(nextRoad), "remainingDistance": optional(remainingDistance),
                "remainingDistanceText": text(navigation.remainingDistance), "remainingTime": optional(remainingTime),
                "remainingTimeText": text(navigation.remainingTime), "arrivalTime": text(navigation.arrivalTime)
            ],
            "gps": gpsValues, "motion": motionValues,
            "media": ["title": text(media.title), "artist": text(media.artist), "playing": optional(media.playing)],
            "vehicle": [
                "available": vehicle.rpm != nil || vehicle.gear != nil || vehicle.fuel != nil,
                "rpm": optional(vehicle.rpm), "gear": optional(vehicle.gear), "fuel": optional(vehicle.fuel)
            ],
            "system": [
                "time": time, "date": date, "weekday": weekday, "darkMode": darkMode, "battery": optional(battery),
                "instrumentConnected": instrumentConnected, "carPlayConnected": carPlayConnected
            ],
            "event": ["key": event.key, "sequence": event.sequence,
                      "source": optional(event.source), "gesture": optional(event.gesture)],
            "carPlay": ["state": carPlay.state.rawValue, "videoReady": carPlay.videoReady,
                        "expandVideoReady": carPlay.expandVideoReady, "commandReady": carPlay.commandReady],
            "actionResult": ["status": actionResult.status, "key": actionResult.key]
        ]
    }
}
