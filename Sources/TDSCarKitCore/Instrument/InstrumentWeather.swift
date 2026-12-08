import Foundation

/// 将已取得的实时天气转换为仪表天气结果格式；本类型不联网、不读取或保存位置。
public enum InstrumentWeather {
    public static let cacheDuration: TimeInterval = 1800
    public static let retryDelay: TimeInterval = 60
    public enum Failure: Error { case invalidResponse, staleObservation }
    private struct Response: Decodable {
        let utc_offset_seconds: Int
        let current: Current
    }
    private struct Current: Decodable {
        let time: Double
        let temperature_2m: Double
        let relative_humidity_2m: Double
        let weather_code: Int
        let wind_speed_10m: Double
        let wind_direction_10m: Double
    }
    /// 输入摄氏温度、米/秒风速和 Unix 时间，输出协议要求的十个实时天气字段。
    public static func payload(from data: Data, city: String, province: String, now: Date = Date()) throws -> Data {
        let response = try JSONDecoder().decode(Response.self, from: data)
        let c = response.current
        guard c.time.isFinite, c.temperature_2m.isFinite, c.relative_humidity_2m.isFinite,
              c.wind_speed_10m.isFinite, c.wind_direction_10m.isFinite,
              (-100...70).contains(c.temperature_2m), (0...100).contains(c.relative_humidity_2m),
              (0...150).contains(c.wind_speed_10m), (0...360).contains(c.wind_direction_10m),
              (-43200...50400).contains(response.utc_offset_seconds) else { throw Failure.invalidResponse }
        let observed = Date(timeIntervalSince1970: c.time)
        guard now.timeIntervalSince(observed) >= -900, now.timeIntervalSince(observed) <= 5400 else { throw Failure.staleObservation }
        let weather = condition(code: c.weather_code)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: response.utc_offset_seconds)
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        let winds = ["北", "东北", "东", "东南", "南", "西南", "西", "西北"]
        let direction = winds[Int((c.wind_direction_10m + 22.5) / 45) % 8]
        let thresholds: [Double] = [0.3, 1.6, 3.4, 5.5, 8, 10.8, 13.9, 17.2, 20.8, 24.5, 28.5, 32.7]
        let force = thresholds.firstIndex(where: { c.wind_speed_10m < $0 }) ?? 12
        // 缺少可靠行政区划来源时保持为空，不把邮编或城市名称冒充 adCode。
        let json: [String: Any] = ["city": city, "province": province, "adCode": "",
            "temperature": String(Int(c.temperature_2m.rounded())), "humidity": String(Int(c.relative_humidity_2m.rounded())),
            "weather": weather.text, "weatherIcon": weather.icon, "reportTime": formatter.string(from: observed),
            "windDirection": direction, "windPower": String(force)]
        return try JSONSerialization.data(withJSONObject: json, options: [.sortedKeys])
    }
    /// WMO 天气码转换为中文描述及仪表图标编号。
    public static func condition(code: Int) -> (text: String, icon: Int) {
        switch code {
        case 0: return ("晴", 1)
        case 1, 2: return ("多云", 2)
        case 3: return ("阴", 3)
        case 45, 48: return ("雾", 28)
        case 51, 53, 55, 61: return ("小雨", 11)
        case 63: return ("中雨", 12)
        case 65: return ("大雨", 13)
        case 56, 57, 66, 67: return ("冻雨", 18)
        case 71, 77: return ("小雪", 19)
        case 73: return ("中雪", 21)
        case 75: return ("大雪", 22)
        case 80, 81, 82: return ("阵雨", 8)
        case 85, 86: return ("阵雪", 20)
        case 95: return ("雷阵雨", 9)
        case 96, 99: return ("雷阵雨并伴有冰雹", 10)
        default: return ("未知", 33)
        }
    }
    public static func cacheIsFresh(storedAt: Date, duration: TimeInterval = cacheDuration, now: Date = Date()) -> Bool {
        let age = now.timeIntervalSince(storedAt)
        return duration > 0 && duration.isFinite && age >= 0 && age < duration
    }
}
