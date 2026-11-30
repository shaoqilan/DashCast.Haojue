import XCTest
@testable import TDSCarKitCore

final class InstrumentVideoProfileTests: XCTestCase {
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
