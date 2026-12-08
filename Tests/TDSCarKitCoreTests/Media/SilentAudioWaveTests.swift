import XCTest
@testable import TDSCarKitCore

final class SilentAudioWaveTests: XCTestCase {
    func testSilentWaveContainsOneSecondOfValidPCM() throws {
        let wave = SilentAudioWave.make()
        func integer(_ offset: Int, _ bytes: Int) -> UInt32 {
            (0..<bytes).reduce(0) { $0 | UInt32(wave[offset + $1]) << ($1 * 8) }
        }
        XCTAssertEqual(wave.count, 16_044)
        XCTAssertEqual(String(data: wave.prefix(4), encoding: .ascii), "RIFF")
        XCTAssertEqual(integer(4, 4), UInt32(wave.count - 8))
        XCTAssertEqual(String(data: wave[8..<16], encoding: .ascii), "WAVEfmt ")
        XCTAssertEqual(integer(16, 4), 16)
        XCTAssertEqual(integer(20, 2), 1) // PCM。
        XCTAssertEqual(integer(22, 2), 1) // 单声道。
        XCTAssertEqual(integer(24, 4), 8_000)
        XCTAssertEqual(integer(28, 4), 16_000)
        XCTAssertEqual(integer(32, 2), 2)
        XCTAssertEqual(integer(34, 2), 16)
        XCTAssertEqual(String(data: wave[36..<40], encoding: .ascii), "data")
        XCTAssertEqual(integer(40, 4), 16_000)
        XCTAssertTrue(wave.dropFirst(44).allSatisfy { $0 == 0 })
        XCTAssertEqual(wave, SilentAudioWave.make())
    }
}
