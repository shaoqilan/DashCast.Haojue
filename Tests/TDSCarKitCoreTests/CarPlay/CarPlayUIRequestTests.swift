import XCTest
@testable import TDSCarKitCore

final class CarPlayUIRequestTests: XCTestCase {
    func testVehicleRequest() {
        XCTAssertTrue(CarPlayUIRequest.requestsVehicleUI(["type": "requestUI"]))
        XCTAssertTrue(CarPlayUIRequest.requestsVehicleUI(["type": "requestUI", "params": [String: Any]()]))
        XCTAssertTrue(CarPlayUIRequest.requestsVehicleUI(["type": "requestUI", "params": ["url": ""]]))
    }
    func testOtherRequestsMustNotExitFullscreen() {
        XCTAssertFalse(CarPlayUIRequest.requestsVehicleUI(["type": "modesChanged"]))
        XCTAssertFalse(CarPlayUIRequest.requestsVehicleUI(["type": "requestUI", "params": ["url": "maps:/car"]]))
        XCTAssertFalse(CarPlayUIRequest.requestsVehicleUI(["type": "requestUI", "url": "maps:/car"]))
        XCTAssertFalse(CarPlayUIRequest.requestsVehicleUI(["type": "requestUI", "params": ["url": 1]]))
        XCTAssertFalse(CarPlayUIRequest.requestsVehicleUI(["type": "requestUI", "params": "invalid"]))
    }
}
