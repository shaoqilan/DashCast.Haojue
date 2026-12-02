import XCTest
@testable import TDSCarKitCore

final class InstrumentVideoExperimentTests: XCTestCase {
    func testDefaultUsesExistingEncodingPath() {
        let value = InstrumentVideoExperiment.defaults
        XCTAssertEqual(value.bitrate.value, 4_194_304)
        XCTAssertFalse(value.explicitColor)
        XCTAssertFalse(value.dither)
        XCTAssertFalse(value.passthrough)
        XCTAssertEqual(InstrumentVideoExperiment(bitrate: .low).bitrate.value, 2_000_000)
        XCTAssertEqual(InstrumentVideoExperiment(bitrate: .high).bitrate.value, 6_000_000)
    }

    func testPersistenceAndDefaultRestorePreserveOtherSettings() throws {
        let suite = "video-experiment-tests-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("test-wifi", forKey: "wifiSSID")
        defaults.set(true, forKey: "silentAudioKeepAlive")
        let selected = InstrumentVideoExperiment(bitrate: .low, matrix: .bt601, range: .full, dither: true, passthrough: true)
        selected.save(to: defaults)
        XCTAssertEqual(InstrumentVideoExperiment.load(from: defaults), selected)
        InstrumentVideoExperiment.defaults.save(to: defaults)
        XCTAssertEqual(InstrumentVideoExperiment.load(from: defaults), .defaults)
        XCTAssertEqual(defaults.string(forKey: "wifiSSID"), "test-wifi")
        XCTAssertTrue(defaults.bool(forKey: "silentAudioKeepAlive"))
        for key in InstrumentVideoExperiment.preferenceKeys.prefix(3) { defaults.set("invalid", forKey: key) }
        XCTAssertEqual(InstrumentVideoExperiment.load(from: defaults), .defaults)
    }

    func testPassthroughRestartsOnlyOncePerTargetUntilReset() {
        let input = InstrumentVideoProfile.Size(width: 800, height: 384)!
        let target = InstrumentVideoProfile.Size(width: 800, height: 400)!
        var policy = InstrumentPassthroughRestartPolicy()
        XCTAssertFalse(policy.requestRestart(input: target, target: target))
        XCTAssertTrue(policy.requestRestart(input: input, target: target))
        XCTAssertFalse(policy.requestRestart(input: input, target: target))
        policy.reset()
        XCTAssertTrue(policy.requestRestart(input: input, target: target))
    }

    func testRangeEndpointsAndNeutralChroma() {
        for matrix in [InstrumentVideoExperiment.Matrix.bt601, .bt709] {
            for range in [InstrumentVideoExperiment.Range.video, .full] {
                let value = InstrumentVideoExperiment(matrix: matrix, range: range)
                let black = value.components(red: 0, green: 0, blue: 0)
                let white = value.components(red: 255, green: 255, blue: 255)
                XCTAssertEqual(black.y, range == .full ? 0 : 16, accuracy: 0.0001)
                XCTAssertEqual(white.y, range == .full ? 255 : 235, accuracy: 0.0001)
                for chroma in [black.cb, black.cr, white.cb, white.cr] { XCTAssertEqual(chroma, 128, accuracy: 0.0001) }
            }
        }
    }

    func test601And709ActuallyProduceDifferentColorSamples() {
        let sd = InstrumentVideoExperiment(matrix: .bt601, range: .video).components(red: 255, green: 0, blue: 0)
        let hd = InstrumentVideoExperiment(matrix: .bt709, range: .video).components(red: 255, green: 0, blue: 0)
        XCTAssertEqual(sd.y, 81.481, accuracy: 0.001)
        XCTAssertEqual(hd.y, 62.5594, accuracy: 0.001)
        XCTAssertEqual(sd.cr, 240, accuracy: 0.001)
        XCTAssertEqual(hd.cr, 240, accuracy: 0.001)
    }
}
