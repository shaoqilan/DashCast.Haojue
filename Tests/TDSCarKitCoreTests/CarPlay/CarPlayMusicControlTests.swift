import XCTest
@testable import TDSCarKitCore

final class CarPlayMusicControlTests: XCTestCase {
    func testPlaybackSubscriptionWireAndIdentificationLists() throws {
        XCTAssertEqual(try CarPlayMusicControl.subscription().encoded(),
            Data([0x40,0x40,0,14,0x50,0,0,8,0,1,0,4,0,0]))
        let identity = try AccessoryMessages.identification(name: "MotoCar", deviceID: "02:00:00:00:00:01")
        XCTAssertEqual(identity.parameters.first(where: { $0.id == 6 })?.value, Data([0x43,1,0x50,0,0x50,2]))
        XCTAssertEqual(identity.parameters.first(where: { $0.id == 7 })?.value, Data([0x43,0,0x50,1]))
    }
    func testActualPlaybackStatesDecodeWithoutInputActions() throws {
        for raw in [UInt8(0),1,2,3,4] {
            let attribute = try IAP2Parameter(id: 0, value: Data([raw])).encoded()
            let message = IAP2Message(id: 0x5001, parameters: [IAP2Parameter(id: 1, value: attribute)])
            let decoded = try IAP2Message.parse(message.encoded())
            let state = try XCTUnwrap(CarPlayMusicControl.playback(in: decoded))
            XCTAssertEqual(state.rawValue, raw)
        }
    }
    func testIncrementalAndInvalidStatusDoesNotInventPlaying() throws {
        XCTAssertNil(try CarPlayMusicControl.playback(in: IAP2Message(id: 0x5001, parameters: [])))
        let invalid = try IAP2Parameter(id: 0, value: Data([255])).encoded()
        XCTAssertNil(try CarPlayMusicControl.playback(in: IAP2Message(id: 0x5001, parameters: [.init(id: 1, value: invalid)])))
        let wrongSize = try IAP2Parameter(id: 0, value: Data([1,0])).encoded()
        XCTAssertThrowsError(try CarPlayMusicControl.playback(in: IAP2Message(id: 0x5001, parameters: [.init(id: 1, value: wrongSize)])))
        let valid = try IAP2Parameter(id: 0, value: Data([1])).encoded()
        XCTAssertThrowsError(try CarPlayMusicControl.playback(in: IAP2Message(id: 0x5001, parameters: [.init(id: 1, value: valid), .init(id: 1, value: valid)])))
    }
}
