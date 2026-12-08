import XCTest
@testable import TDSCarKitCore

final class InstrumentWeatherTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1700000000)
    private func fixture(time: Double = 1700000000, humidity: Double = 80, code: Int = 63, wind: Double = 5.5, direction: Double = 360) throws -> Data {
        return try JSONSerialization.data(withJSONObject: ["utc_offset_seconds": 28800,
            "current": ["time": time, "temperature_2m": -2.6, "relative_humidity_2m": humidity,
                        "weather_code": code, "wind_speed_10m": wind, "wind_direction_10m": direction]])
    }
    func testProtocolFieldsTypesAndUnits() throws {
        let payload = try InstrumentWeather.payload(from: fixture(), city: "测试城市", province: "测试省", now: now)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: payload) as? [String: Any])
        XCTAssertEqual(Set(json.keys), Set(["city", "province", "adCode", "temperature", "humidity", "weather", "weatherIcon", "reportTime", "windDirection", "windPower"]))
        XCTAssertEqual(json["temperature"] as? String, "-3")
        XCTAssertEqual(json["humidity"] as? String, "80")
        XCTAssertEqual(json["windPower"] as? String, "4")
        XCTAssertEqual(json["windDirection"] as? String, "北")
        XCTAssertEqual(json["weather"] as? String, "中雨")
        XCTAssertEqual(json["weatherIcon"] as? Int, 12)
        XCTAssertEqual(json["reportTime"] as? String, "2023-11-15 06:13:20")
        XCTAssertEqual(json["adCode"] as? String, "")
    }
    func testCacheExpiryAndClockRollback() {
        XCTAssertTrue(InstrumentWeather.cacheIsFresh(storedAt: now, now: now.addingTimeInterval(1799)))
        XCTAssertFalse(InstrumentWeather.cacheIsFresh(storedAt: now, now: now.addingTimeInterval(1800)))
        XCTAssertFalse(InstrumentWeather.cacheIsFresh(storedAt: now, now: now.addingTimeInterval(-1)))
        XCTAssertFalse(InstrumentWeather.cacheIsFresh(storedAt: now, duration: 300, now: now.addingTimeInterval(300)))
        XCTAssertTrue(InstrumentWeather.cacheIsFresh(storedAt: now, duration: 3600, now: now.addingTimeInterval(1800)))
        XCTAssertEqual(InstrumentWeather.retryDelay, 60)
    }
    func testRejectsStaleFutureAndInvalidMeasurements() throws {
        for data in [try fixture(time: 1699994599), try fixture(time: 1700000901), try fixture(humidity: 101), try fixture(wind: -1), try fixture(direction: 361), Data("{}".utf8)] {
            XCTAssertThrowsError(try InstrumentWeather.payload(from: data, city: "", province: "", now: now))
        }
    }
    func testUnknownAndSevereWeatherIcons() {
        XCTAssertEqual(InstrumentWeather.condition(code: 999).icon, 33)
        XCTAssertEqual(InstrumentWeather.condition(code: 99).icon, 10)
        XCTAssertEqual(InstrumentWeather.condition(code: 75).icon, 22)
        XCTAssertEqual(InstrumentWeather.condition(code: 45).icon, 28)
    }
}
