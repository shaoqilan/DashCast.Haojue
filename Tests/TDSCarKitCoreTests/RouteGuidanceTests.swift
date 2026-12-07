import XCTest
@testable import TDSCarKitCore

final class RouteGuidanceTests: XCTestCase {
    func testOptInIdentificationAndSubscriptionUseSameComponent() throws {
        let device = "02:03:04:05:06:07"
        let standard = try AccessoryMessages.identification(name: "Test", deviceID: device)
        let experimental = try AccessoryMessages.identification(name: "Test", deviceID: device, routeGuidance: true)
        XCTAssertEqual(standard.parameters.filter { ![6, 7].contains($0.id) },
                       experimental.parameters.filter { ![6, 7, 30].contains($0.id) })
        XCTAssertEqual(experimental.parameters.first { $0.id == 6 }?.value,
                       Data([0x43, 1, 0x50, 0, 0x50, 2, 0x52, 0, 0x52, 3]))
        XCTAssertEqual(experimental.parameters.first { $0.id == 7 }?.value,
                       Data([0x43, 0, 0x50, 1, 0x52, 1, 0x52, 2]))
        let component = try XCTUnwrap(experimental.parameters.first { $0.id == 30 })
        let descriptor = try IAP2Parameter.parse(component.value)
        let start = RouteGuidanceMessages.startRequest()
        let stop = RouteGuidanceMessages.stopRequest()
        XCTAssertEqual(start.id, 0x5200)
        XCTAssertEqual(stop.id, 0x5203)
        XCTAssertEqual(stop.parameters, [.init(id: 0, value: Data([0, 4]))])
        XCTAssertEqual(start.parameters, stop.parameters + [.init(id: 1, value: Data()), .init(id: 2, value: Data())])
        XCTAssertEqual(start.parameters.first, descriptor.first)
    }

    func testRouteDeltasUseTheMatchingManeuverAndClearOnRouteEnd() throws {
        var state = RouteGuidanceState()
        let frames = [
            message(0x5202, [.init(id: 1, value: Data([0, 8])), .init(id: 2, value: Data("右转\0".utf8))]),
            message(0x5202, [.init(id: 1, value: Data([0, 9])), .init(id: 2, value: Data("直行\0".utf8))]),
            message(0x5201, [.init(id: 1, value: Data([1])), .init(id: 0x0d, value: Data([0, 7, 0, 8])),
                             .init(id: 3, value: Data("人民路\0".utf8))]),
            message(0x5201, [.init(id: 0x0a, value: Data([0, 0, 1, 44]))]),
        ]
        for frame in frames {
            let roundTrip = try IAP2Message.parse(frame.encoded())
            state.apply(try XCTUnwrap(RouteGuidanceMessages.decode(roundTrip)).update)
        }
        XCTAssertEqual(state.currentRoad, "人民路")
        XCTAssertEqual(state.nextManeuver?.instruction, "右转")
        XCTAssertEqual(state.nextDistance, 300)
        state.apply(try XCTUnwrap(RouteGuidanceMessages.decode(message(0x5201, [.init(id: 1, value: Data([0]))]))).update)
        XCTAssertEqual(state.state, 0)
        XCTAssertNil(state.currentRoad)
        XCTAssertNil(state.nextDistance)
        XCTAssertNil(state.nextManeuver)
    }

    func testRejectsWrongComponentAndMissingManeuverIndex() throws {
        XCTAssertNil(try RouteGuidanceMessages.decode(.init(id: 0x5201, parameters: [.init(id: 0, value: Data([0, 9]))])))
        XCTAssertThrowsError(try RouteGuidanceMessages.decode(message(0x5202, [])))
    }

    func testDiagnosticsKeepValidFieldsWhenAnotherFieldIsInvalid() throws {
        let route = message(0x5201, [.init(id: 0x04, value: Data("人民广场\0".utf8)),
                                     .init(id: 0x05, value: Data([0, 0, 0, 0, 0x69, 0xb2, 0xd8, 0])),
                                     .init(id: 0x07, value: Data([1])), .init(id: 0x14, value: Data([0])),
                                     .init(id: 0x1a, value: Data([0xaa, 0x01]))])
        let frame = try XCTUnwrap(RouteGuidanceMessages.decode(route))
        var state = RouteGuidanceState()
        state.apply(frame.update)
        XCTAssertEqual(state.destination, "人民广场")
        XCTAssertEqual(state.arrivalTime, 0x69b2d800)
        XCTAssertEqual(state.sourceSupportsGuidance, false)
        XCTAssertNil(state.remainingDistance)
        XCTAssertTrue(frame.fields.contains { $0.id == 7 && $0.invalid })
        XCTAssertTrue(frame.fields.contains { $0.id == 0x1a && $0.value.contains("AA 01") })
    }

    func testRepeatedAnglesAndPartialManeuverUpdates() throws {
        let turn = message(0x5202, [.init(id: 1, value: Data([0, 8])), .init(id: 2, value: Data("左转\0".utf8)),
                                    .init(id: 0x0a, value: Data([0xff, 0xa6])), .init(id: 0x0a, value: Data([0, 90]))])
        let frame = try XCTUnwrap(RouteGuidanceMessages.decode(turn))
        XCTAssertEqual(frame.fields.filter { $0.id == 0x0a }.map(\.value), ["-90°", "90°"])
        let partial = message(0x5202, [.init(id: 1, value: Data([0, 8])), .init(id: 3, value: Data([1]))])
        let route = message(0x5201, [.init(id: 1, value: Data([1])), .init(id: 0x0d, value: Data([0, 7, 0, 8, 0, 9]))])
        var state = RouteGuidanceState()
        state.apply(frame.update)
        state.apply(try XCTUnwrap(RouteGuidanceMessages.decode(partial)).update)
        state.apply(try XCTUnwrap(RouteGuidanceMessages.decode(route)).update)
        XCTAssertEqual(state.nextManeuver?.instruction, "左转")
        XCTAssertEqual(state.nextManeuver?.type, 1)

        let noNext = message(0x5201, [.init(id: 0x0d, value: Data([0xff, 0xff]))])
        state.apply(try XCTUnwrap(RouteGuidanceMessages.decode(noNext)).update)
        XCTAssertNil(state.nextManeuver)
    }

    private func message(_ id: UInt16, _ fields: [IAP2Parameter]) -> IAP2Message {
        return IAP2Message(id: id, parameters: [.init(id: 0, value: Data([0, 4]))] + fields)
    }
}
