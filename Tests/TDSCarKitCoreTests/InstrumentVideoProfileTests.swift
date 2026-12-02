import XCTest
@testable import TDSCarKitCore

final class InstrumentVideoProfileTests: XCTestCase {
    func testLegacyQualityPreferencesAreRemovedWithoutChangingOtherSettings() throws {
        let suite = "fixed-video-profile-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("high", forKey: "videoExperimentBitrate")
        defaults.set("bt601", forKey: "videoExperimentMatrix")
        defaults.set("full", forKey: "videoExperimentRange")
        defaults.set(true, forKey: "videoExperimentDither")
        defaults.set(true, forKey: "videoExperimentPassthrough")
        defaults.set("saved-wifi", forKey: "wifiSSID")
        defaults.set("800x400", forKey: "lastConnectedInstrumentResolution")
        defaults.set(true, forKey: "silentAudioKeepAlive")
        defaults.set(true, forKey: "mediaButtonTest")

        InstrumentVideoProfile.removeLegacyExperimentPreferences(from: defaults)
        InstrumentVideoProfile.removeLegacyExperimentPreferences(from: defaults)

        XCTAssertFalse(defaults.dictionaryRepresentation().keys.contains { $0.hasPrefix("videoExperiment") })
        XCTAssertEqual(defaults.string(forKey: "wifiSSID"), "saved-wifi")
        XCTAssertEqual(defaults.string(forKey: "lastConnectedInstrumentResolution"), "800x400")
        XCTAssertTrue(defaults.bool(forKey: "silentAudioKeepAlive"))
        XCTAssertTrue(defaults.bool(forKey: "mediaButtonTest"))
    }

    func testReceiverDimensionsRoundTrip() {
        for (width, height) in [(800,384), (1024,600), (1280,720), (2048,2048), (16,16)] {
            let size = InstrumentVideoProfile.Size(width: width, height: height)!
            XCTAssertEqual(InstrumentVideoProfile.Size(rawValue: size.rawValue), size)
            XCTAssertEqual(size.title, "\(width) × \(height)")
        }
    }
    func testInvalidDimensionsAreRejectedWithoutRounding() {
        for (width, height) in [(0,384), (800,0), (801,384), (800,383), (15,16), (2050,384), (-1,384)] {
            XCTAssertNil(InstrumentVideoProfile.Size(width: width, height: height))
        }
        for raw in ["", "invalid", "800x384x2", "800x", "x384", "801x384"] {
            XCTAssertNil(InstrumentVideoProfile.Size(rawValue: raw))
        }
    }
}
