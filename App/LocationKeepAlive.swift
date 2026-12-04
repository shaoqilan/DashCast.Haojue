import CoreLocation
import UIKit

/// 使用「始终」定位权限，在 CarPlay 运行期间请求位置更新。
final class LocationKeepAlive: NSObject, CLLocationManagerDelegate {
    private enum State: String {
        case disabled = "关闭"
        case idle = "等待 CarPlay"
        case needsAlwaysAuthorization = "需要在系统设置中允许始终定位"
        case waitingForPermission = "已请求始终定位授权"
        case denied = "定位权限被拒绝或受限"
        case locating = "已请求位置更新"
        case receiving = "已收到位置更新"
        case unavailable = "暂未收到有效位置"
    }

    private var manager: CLLocationManager?
    private var carPlayRunning = false
    private var authorizationRequested = false
    private var updating = false
    private var state = State.disabled

    var diagnosticSummary: String { "定位保活=\(state.rawValue)" }
    var isRunning: Bool { return state == .receiving }
    var onRunningChanged: (() -> Void)?

    /// 仅在前台申请授权；已获「始终」授权时可随 CarPlay 在后台尝试启动定位。
    func update(enabled: Bool, carPlayRunning: Bool, requestAuthorization: Bool = false) {
        self.carPlayRunning = carPlayRunning
        guard enabled else {
            stopUpdates()
            manager?.delegate = nil
            manager = nil
            authorizationRequested = false
            setState(.disabled)
            return
        }
        if !carPlayRunning { stopUpdates() }
        guard carPlayRunning || requestAuthorization else {
            setState(.idle)
            return
        }
        if manager == nil {
            let manager = CLLocationManager()
            self.manager = manager
            manager.desiredAccuracy = kCLLocationAccuracyKilometer
            manager.pausesLocationUpdatesAutomatically = false
            manager.showsBackgroundLocationIndicator = true
            manager.delegate = self
        }
        refresh(requestAuthorization: requestAuthorization || carPlayRunning)
    }

    private func refresh(requestAuthorization: Bool) {
        guard let manager else { return }
        switch manager.authorizationStatus {
        case .authorizedAlways:
            guard carPlayRunning else { setState(.idle); return }
            guard !updating else { return }
            manager.allowsBackgroundLocationUpdates = true
            updating = true
            setState(.locating)
            manager.startUpdatingLocation()
        case .notDetermined, .authorizedWhenInUse:
            stopUpdates()
            guard requestAuthorization, UIApplication.shared.applicationState == .active, !authorizationRequested else {
                setState(.needsAlwaysAuthorization)
                return
            }
            authorizationRequested = true
            setState(.waitingForPermission)
            manager.requestAlwaysAuthorization()
        case .denied, .restricted:
            stopUpdates()
            setState(.denied)
        @unknown default:
            stopUpdates()
            setState(.unavailable)
        }
    }

    private func stopUpdates() {
        guard updating else { return }
        updating = false
        manager?.stopUpdatingLocation()
        manager?.allowsBackgroundLocationUpdates = false
    }

    private func setState(_ value: State) {
        guard state != value else { return }
        let wasRunning = isRunning
        state = value
        RuntimeDiagnostics.shared.record("[定位保活] \(value.rawValue)")
        if wasRunning != isRunning { onRunningChanged?() }
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        guard manager === self.manager else { return }
        refresh(requestAuthorization: false)
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard manager === self.manager, updating, !locations.isEmpty else { return }
        // 仅记录服务状态；不读取、保存或转发坐标。
        setState(.receiving)
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        guard manager === self.manager, updating else { return }
        if (error as? CLError)?.code == .denied {
            stopUpdates()
            setState(.denied)
        } else {
            setState(.unavailable)
        }
    }
}
