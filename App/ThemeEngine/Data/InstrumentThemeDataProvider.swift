import CoreLocation
import UIKit

/// 按主题声明启停设备数据，GPS 不复用天气或定位保活的模糊位置。
@MainActor
final class InstrumentThemeDataProvider: NSObject, @preconcurrency CLLocationManagerDelegate {
    struct Input {
        let navigation: RouteGuidanceState
        let media: InstrumentThemeData.Media
        let carPlayConnected: Bool
        let instrumentConnected: Bool
        let darkMode: Bool
    }

    private let location = CLLocationManager()
    private var reading: CLLocation?
    private var changes: [String: Double] = [:]
    private let motion = InstrumentMotionProvider()
    private let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .autoupdatingCurrent
        formatter.dateFormat = "yyyy.MM.dd"
        return formatter
    }()
    private var sources: Set<InstrumentThemePackage.Manifest.Source> = []
    private var batteryWasEnabled: Bool?
    private var events: InstrumentThemeEvents?
    var onChange: (() -> Void)?

    override init() {
        super.init()
        location.delegate = self
        location.desiredAccuracy = kCLLocationAccuracyBest
        location.activityType = .automotiveNavigation
        location.pausesLocationUpdatesAutomatically = false
    }

    func start(_ manifest: InstrumentThemePackage.Manifest) {
        stop()
        sources = manifest.sources ?? []
        if sources.contains(.motion) { motion.start() }
        if manifest.actions?.isEmpty == false {
            events = InstrumentThemeEvents()
        }
        if sources.contains(.system) {
            batteryWasEnabled = UIDevice.current.isBatteryMonitoringEnabled
            UIDevice.current.isBatteryMonitoringEnabled = true
        }
        if sources.contains(.gps) {
            if location.authorizationStatus == .notDetermined { location.requestWhenInUseAuthorization() }
            updateLocation()
        }
    }

    func calibrateLean() -> Bool {
        guard sources.contains(.motion) else { return false }
        if let reading, abs(reading.timestamp.timeIntervalSinceNow) < 3, reading.speed > 1 { return false }
        return motion.calibrate()
    }

    func stop() {
        motion.stop()
        changes = [:]
        location.stopUpdatingLocation()
        location.allowsBackgroundLocationUpdates = false
        reading = nil
        events = nil
        sources = []
        if let batteryWasEnabled { UIDevice.current.isBatteryMonitoringEnabled = batteryWasEnabled }
        batteryWasEnabled = nil
    }

    func receive(_ key: String, source: String, gesture: String?) {
        events?.receive(key, at: ProcessInfo.processInfo.systemUptime, source: source, gesture: gesture)
    }

    func snapshot(input: Input, manifest: InstrumentThemePackage.Manifest) -> InstrumentThemeData {
        let enabled = manifest.sources ?? []
        let nav = enabled.contains(.navigation) ? input.navigation : RouteGuidanceState()
        var data = InstrumentThemeData(navigation: .init(snapshot: nav, connected: input.carPlayConnected))
        if enabled.contains(.navigation) {
            data.distance = nav.nextDistance
            data.currentRoad = nav.currentRoad
            data.nextRoad = nav.nextManeuver?.nextRoad
            data.remainingDistance = nav.remainingDistance
            data.remainingTime = nav.remainingTime
        }
        if enabled.contains(.gps), let reading, abs(reading.timestamp.timeIntervalSinceNow) < 8 {
            var metrics = abs(reading.timestamp.timeIntervalSinceNow) < 3 ? changes : [:]
            metrics["timestamp"] = reading.timestamp.timeIntervalSince1970
            metrics["horizontalAccuracy"] = reading.horizontalAccuracy
            if reading.verticalAccuracy >= 0 { metrics["verticalAccuracy"] = reading.verticalAccuracy }
            if reading.speedAccuracy >= 0 { metrics["speedAccuracy"] = reading.speedAccuracy }
            if reading.courseAccuracy >= 0 { metrics["courseAccuracy"] = reading.courseAccuracy }
            data.gps = .init(speed: reading.speed >= 0 ? reading.speed * 3.6 : nil,
                             heading: reading.course >= 0 ? reading.course : nil,
                             altitude: reading.verticalAccuracy >= 0 ? reading.altitude : nil,
                             latitude: reading.coordinate.latitude, longitude: reading.coordinate.longitude, metrics: metrics)
        }
        if enabled.contains(.motion) {
            data.motion = motion.snapshot()
            data.calibrated = motion.calibrated
        }
        if enabled.contains(.media) { data.media = input.media }
        if enabled.contains(.system) {
            let now = Date.now
            data.time = now.formatted(date: .omitted, time: .shortened)
            data.date = dateFormatter.string(from: now)
            data.weekday = ["周日", "周一", "周二", "周三", "周四", "周五", "周六"][Calendar.current.component(.weekday, from: now) - 1]
            data.darkMode = input.darkMode
            let level = UIDevice.current.batteryLevel
            if level >= 0 { data.battery = Double(level) * 100 }
            data.instrumentConnected = input.instrumentConnected
            data.carPlayConnected = input.carPlayConnected
        }
        if let events { data.event = events.snapshot }
        return data
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        updateLocation()
        onChange?()
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard sources.contains(.gps) else { return }
        func sample(_ position: CLLocation) -> InstrumentRideSample {
            InstrumentRideSample(speed: position.speed, course: position.course, timestamp: position.timestamp.timeIntervalSince1970)
        }
        for position in locations where position.horizontalAccuracy >= 0 && CLLocationCoordinate2DIsValid(position.coordinate) {
            if let reading, position.timestamp <= reading.timestamp { continue }
            changes = reading.map { sample(position).changes(since: sample($0)) } ?? [:]
            reading = position
        }
        onChange?()
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        reading = nil
        onChange?()
    }

    private func updateLocation() {
        guard sources.contains(.gps) else { return }
        let status = location.authorizationStatus
        guard status == .authorizedAlways || status == .authorizedWhenInUse else {
            reading = nil
            location.stopUpdatingLocation()
            return
        }
        location.allowsBackgroundLocationUpdates = status == .authorizedAlways
        location.startUpdatingLocation()
    }
}
