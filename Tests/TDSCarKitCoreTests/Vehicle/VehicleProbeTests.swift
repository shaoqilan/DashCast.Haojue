import XCTest
@testable import TDSCarKitCore

final class VehicleProbeTests: XCTestCase {
    func testSubscriptionAndLateNotification() {
        var probe = VehicleProbe()
        XCTAssertNil(probe.receive(.notification(5)))
        _ = probe.receive(.service(true))
        _ = probe.receive(.characteristics(request: false, notify: true))
        _ = probe.receive(.subscribed)
        XCTAssertEqual(probe.phase, .waiting)
        XCTAssertTrue(probe.receive(.timeout)!.contains("超时"))
        XCTAssertEqual(probe.receive(.notification(12)), "收到通知 · 12 字节")
        XCTAssertNil(probe.receive(.timeout))
    }

    func testFailuresStopDiscovery() {
        for event in [VehicleProbe.Event.service(false), .timeout, .failure("权限错误")] {
            var probe = VehicleProbe()
            XCTAssertNotNil(probe.receive(event))
            XCTAssertEqual(probe.phase, .ended)
            XCTAssertNil(probe.receive(.service(true)))
        }
        var probe = VehicleProbe()
        _ = probe.receive(.service(true))
        _ = probe.receive(.characteristics(request: true, notify: false))
        XCTAssertEqual(probe.phase, .ended)
    }
}
