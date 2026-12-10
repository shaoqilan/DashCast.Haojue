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
        if manifest.actions?.isEmpty == false {
            events = InstrumentThemeEvents(pageCount: manifest.pageCount ?? 1)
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

    func stop() {
        location.stopUpdatingLocation()
        location.allowsBackgroundLocationUpdates = false
        reading = nil
        events = nil
        sources = []
        if let batteryWasEnabled { UIDevice.current.isBatteryMonitoringEnabled = batteryWasEnabled }
        batteryWasEnabled = nil
    }

    func receive(_ key: String, source: String, gesture: String?, pageStep: Int) {
        guard events != nil else { return }
        events?.receive(key, at: ProcessInfo.processInfo.systemUptime, source: source, gesture: gesture, pageStep: pageStep)
        onChange?()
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
            data.gps = .init(speed: reading.speed >= 0 ? reading.speed * 3.6 : nil,
                             heading: reading.course >= 0 ? reading.course : nil,
                             altitude: reading.verticalAccuracy >= 0 ? reading.altitude : nil,
                             latitude: reading.coordinate.latitude, longitude: reading.coordinate.longitude)
        }
        if enabled.contains(.media) { data.media = input.media }
        if enabled.contains(.system) {
            data.time = Date.now.formatted(date: .omitted, time: .shortened)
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
        guard sources.contains(.gps), let location = locations.last, location.horizontalAccuracy >= 0,
              CLLocationCoordinate2DIsValid(location.coordinate) else { return }
        reading = location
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
