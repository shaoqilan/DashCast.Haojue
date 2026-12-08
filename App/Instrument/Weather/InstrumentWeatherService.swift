import Foundation
import CoreLocation
import UIKit

/// 按需单次定位并查询天气；缓存仅在内存保存，不运行持续后台定位。
final class InstrumentWeatherService: NSObject, CLLocationManagerDelegate {
    private enum Failure: Error, LocalizedError {
        case unavailable(String)
        var errorDescription: String? {
            switch self { case .unavailable(let reason): return reason }
        }
    }
    private var locationManager: CLLocationManager?
    private var task: URLSessionDataTask?
    private var timeout: DispatchWorkItem?
    private var callbacks: [(Result<Data, Error>) -> Void] = []
    private var cache: (data: Data, storedAt: Date)?
    private var retryAfter = Date.distantPast
    private var requestID: UUID?
    private var locating = false
    private lazy var session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 20
        config.waitsForConnectivity = false
        config.urlCache = nil
        return URLSession(configuration: config)
    }()
    var onLog: ((String) -> Void)?

    func fetch(cacheDuration: TimeInterval, completion: @escaping (Result<Data, Error>) -> Void) {
        dispatchPrecondition(condition: .onQueue(.main))
        let manager: CLLocationManager
        if let existing = locationManager { manager = existing }
        else {
            manager = CLLocationManager(); locationManager = manager
            manager.desiredAccuracy = kCLLocationAccuracyKilometer
            manager.delegate = self
        }
        guard manager.authorizationStatus != .denied, manager.authorizationStatus != .restricted else {
            cache = nil
            completion(.failure(Failure.unavailable("天气查询未获位置授权；请在系统设置允许使用期间定位。"))); return
        }
        if let cache, InstrumentWeather.cacheIsFresh(storedAt: cache.storedAt, duration: cacheDuration) {
            onLog?("天气查询命中内存缓存，当前有效期 \(Int(cacheDuration / 60)) 分钟。")
            completion(.success(cache.data)); return
        }
        guard Date() >= retryAfter else {
            completion(.failure(Failure.unavailable("天气查询失败后的 60 秒冷却期，暂不重复联网。"))); return
        }
        callbacks.append(completion)
        guard requestID == nil else { return }
        let id = UUID(); requestID = id
        let timer = DispatchWorkItem { [weak self] in
            guard let self, self.requestID == id else { return }
            self.finish(.failure(Failure.unavailable("天气查询超时；未返回虚构或过期天气。")))
        }
        timeout = timer; DispatchQueue.main.asyncAfter(deadline: .now() + 45, execute: timer)
        if manager.authorizationStatus == .notDetermined {
            guard UIApplication.shared.applicationState == .active else {
                finish(.failure(Failure.unavailable("首次天气查询需回到前台授予位置权限。"))); return
            }
            onLog?("天气查询申请使用期间定位；约一公里精度坐标将发送至 Open-Meteo，不写入日志。")
            manager.requestWhenInUseAuthorization()
        } else { locate() }
    }
    private func locate() {
        guard requestID != nil, !locating, task == nil else { return }
        locating = true; locationManager?.requestLocation()
    }
    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        guard requestID != nil else { return }
        switch manager.authorizationStatus {
        case .authorizedAlways, .authorizedWhenInUse: locate()
        case .denied, .restricted:
            cache = nil; finish(.failure(Failure.unavailable("天气查询的位置权限被拒绝或受限。")))
        default: break
        }
    }
    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        guard requestID != nil, locating else { return }
        finish(.failure(Failure.unavailable("天气定位失败，错误码 \((error as NSError).code)。")))
    }
    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let id = requestID, locating, task == nil else { return }
        guard let location = locations.last, location.horizontalAccuracy >= 0,
              CLLocationCoordinate2DIsValid(location.coordinate), abs(location.timestamp.timeIntervalSinceNow) <= 300 else {
            finish(.failure(Failure.unavailable("天气定位没有提供五分钟内的有效位置。"))); return
        }
        locating = false
        // 用户授权仅上传天气所需粗略坐标，不上传仪表或手机身份；不额外请求逆地理编码服务。
        let latitude = (location.coordinate.latitude * 100).rounded() / 100
        let longitude = (location.coordinate.longitude * 100).rounded() / 100
        query(latitude: latitude, longitude: longitude, id: id)
    }
    private func query(latitude: Double, longitude: Double, id: UUID) {
        var components = URLComponents(string: "https://api.open-meteo.com/v1/forecast")!
        components.queryItems = [URLQueryItem(name: "latitude", value: String(latitude)), URLQueryItem(name: "longitude", value: String(longitude)),
            URLQueryItem(name: "current", value: "temperature_2m,relative_humidity_2m,weather_code,wind_speed_10m,wind_direction_10m"),
            URLQueryItem(name: "wind_speed_unit", value: "ms"), URLQueryItem(name: "temperature_unit", value: "celsius"),
            URLQueryItem(name: "timeformat", value: "unixtime"), URLQueryItem(name: "timezone", value: "auto"), URLQueryItem(name: "forecast_days", value: "1")]
        guard let url = components.url else { finish(.failure(Failure.unavailable("天气请求配置无效。"))); return }
        onLog?("正在查询 Open-Meteo 实时天气，返回仪表标准天气 JSON。")
        task = session.dataTask(with: url) { [weak self] data, response, error in
            DispatchQueue.main.async {
                guard let self, self.requestID == id else { return }
                guard error == nil, let response = response as? HTTPURLResponse, response.statusCode == 200,
                      let data, data.count <= 65536 else {
                    self.finish(.failure(Failure.unavailable("天气联网失败或服务返回异常；请确认蜂窝网络或 Wi-Fi 可以访问互联网。"))); return
                }
                do {
                    // 当前数据源不提供可靠城市名、省份与 adCode，按协议保留空字段。
                    let payload = try InstrumentWeather.payload(from: data, city: "", province: "")
                    self.cache = (payload, Date())
                    self.finish(.success(payload))
                } catch {
                    self.finish(.failure(Failure.unavailable("天气数据缺失、超出范围或已过期，未发送仪表。")))
                }
            }
        }
        task?.resume()
    }
    /// 重置内存缓存并取消未完成请求，不改变系统位置权限。
    func reset() {
        finish(.failure(Failure.unavailable("App 已重置，天气请求已取消。")))
        cache = nil; retryAfter = .distantPast
    }
    private func finish(_ result: Result<Data, Error>) {
        requestID = nil; locating = false
        timeout?.cancel(); timeout = nil
        task?.cancel(); task = nil; locationManager?.stopUpdatingLocation()
        if case .failure = result { retryAfter = Date().addingTimeInterval(InstrumentWeather.retryDelay) }
        let pending = callbacks; callbacks = []
        for callback in pending { callback(result) }
    }
}
