import XCTest
import CryptoKit
@testable import TDSCarKitCore

final class CarPlayEventChannelTests: XCTestCase {
    private func bytes(_ hex: String) -> Data {
        let characters = Array(hex)
        return Data(stride(from: 0, to: characters.count, by: 2).map {
            UInt8(String(characters[$0...($0 + 1)]), radix: 16)!
        })
    }

    /// 固定向量由独立的 Python cryptography HKDF/ChaCha20Poly1305 实现生成。
    func testReceiverEventKeysMatchIndependentWireVectors() throws {
        let cipher = CarPlayEventChannel.receiverCipher(secret: SymmetricKey(data: Data((0..<32).map { UInt8($0) })))
        XCTAssertEqual(try cipher.encrypt(Data("event-fixture".utf8)),
            bytes("0d0050b70140d7343e4131905efdfa247b76b1d6d43e905eb66d10a0af278a"))
        let incoming = bytes("0d0031a6a4e8806a357288f2b72c2a345dc7a94551529488260cd15fba93e0")
        var plain = Data()
        for byte in incoming { plain.append(try cipher.receive(Data([byte]))) }
        XCTAssertEqual(plain, Data("event-fixture".utf8))
    }

    func testFragmentedEventCommandsAndResponsesWithOrWithoutSequence() throws {
        let secret = SymmetricKey(data: Data((0..<32).map { UInt8($0) }))
        let receiver = CarPlayEventChannel.receiverCipher(secret: secret)
        let phone = ControlCipher(
            readKey: PairVerify.derive(secret, salt: "Events-Salt", info: "Events-Write-Encryption-Key"),
            writeKey: PairVerify.derive(secret, salt: "Events-Salt", info: "Events-Read-Encryption-Key"))
        let command = try CarPlayEventChannel.command(["type": "hidSendReport", "uuid": "test-hid-fixture",
            "hidReport": Data([0xb1])], sequence: 7)
        var phoneParser = RTSPParser()
        let decoded = try XCTUnwrap(phoneParser.append(phone.receive(receiver.encrypt(command))).first)
        XCTAssertEqual(decoded.method, "POST"); XCTAssertEqual(decoded.target, "/command")
        XCTAssertEqual(decoded.headers["cseq"], "7")
        let body = try XCTUnwrap(PropertyListSerialization.propertyList(from: decoded.body, format: nil) as? [String: Any])
        XCTAssertEqual(body["type"] as? String, "hidSendReport")
        XCTAssertEqual(body["hidReport"] as? Data, Data([0xb1]))
        let status = try PropertyListSerialization.data(fromPropertyList: ["status": 0], format: .binary, options: 0)
        let messages = Data("POST /command RTSP/1.0\r\nCSeq: 22\r\nContent-Length: 0\r\n\r\nRTSP/1.0 200 OK\r\nContent-Length: 0\r\n\r\nRTSP/1.0 200 OK\r\nCSeq: 7\r\nContent-Length: \(status.count)\r\n\r\n".utf8) + status
        var parser = RTSPParser(allowResponses: true); var replies: [RTSPRequest] = []
        for byte in try phone.encrypt(messages) { replies += try parser.append(receiver.receive(Data([byte]))) }
        XCTAssertEqual(replies.count, 3)
        XCTAssertNil(replies[1].headers["cseq"])
        XCTAssertTrue(CarPlayEventChannel.responseDetails(replies[1]).contains("CSeq=缺失"))
        XCTAssertTrue(CarPlayEventChannel.responseDetails(replies[2]).contains("status=0"))
    }

    func testResponseDetailsOnlyRevealWhitelistedNumbers() throws {
        let secret = "SECRET_AUTHENTICATION_CONTENT"
        let values: [String: Any] = ["status": -1234, "message": secret, "privateKey": Data(secret.utf8),
            "error": ["code": 17, "message": secret], "params": [
                "resources": [["resourceID": 2, "entity": 1, "permanentEntity": 1, "certificate": secret]],
                "appStates": [["appStateID": 1, "entity": 0, "speechMode": -1]], "token": secret]]
        let body = try PropertyListSerialization.data(fromPropertyList: values, format: .binary, options: 0)
        let reply = RTSPRequest(method: "RTSP/1.0", target: "200", version: "RTSP/1.0",
            headers: ["authorization": secret], body: body)
        let details = CarPlayEventChannel.responseDetails(reply)
        XCTAssertTrue(details.contains("CSeq=缺失"))
        XCTAssertTrue(details.contains("status=-1234"))
        XCTAssertTrue(details.contains("error.code=17"))
        XCTAssertTrue(details.contains("params.resource.resourceID=2"))
        XCTAssertFalse(details.contains(secret))
        XCTAssertFalse(details.contains("certificate"))
        XCTAssertFalse(details.contains("privateKey"))
        let malformed = RTSPRequest(method: "RTSP/1.0", target: "200", version: "RTSP/1.0", headers: [:], body: Data(secret.utf8))
        XCTAssertTrue(CarPlayEventChannel.responseDetails(malformed).contains("解析失败"))
        XCTAssertFalse(CarPlayEventChannel.responseDetails(malformed).contains(secret))
    }

    func testExpandCommandsAddressOnlyTheSpecifiedDisplay() throws {
        let id = "alt-display"
        let url = "maps:/car/instrumentcluster/map"
        let cases: [(CarPlayExpandCommand, String, [String: Any])] = [
            (.zoomIn, "changeMapZoomLevel", ["zoomDirection": 0]),
            (.zoomOut, "changeMapZoomLevel", ["zoomDirection": 1]),
            (.day, "setNightMode", ["nightMode": false]),
            (.night, "setNightMode", ["nightMode": true]),
            (.fullArea, "updateViewArea", ["viewAreaIndex": 0, "adjacentViewAreas": [Int](), "animationDurationMillis": 250]),
            (.insetArea, "updateViewArea", ["viewAreaIndex": 1, "adjacentViewAreas": [0], "animationDurationMillis": 250]),
            (.showMap, "showUI", ["url": url])
        ]
        for (action, type, arguments) in cases {
            let event = try XCTUnwrap(action.event(displayID: id, mapURL: url))
            let wire = try CarPlayEventChannel.command(event, sequence: 42)
            var parser = RTSPParser()
            let request = try XCTUnwrap(parser.append(wire).first)
            XCTAssertEqual(request.headers["cseq"], "42")
            let decoded = try XCTUnwrap(PropertyListSerialization.propertyList(from: request.body, format: nil) as? [String: Any])
            var expected = arguments
            expected["uuid"] = id
            XCTAssertEqual(decoded["type"] as? String, type)
            XCTAssertEqual(try XCTUnwrap(decoded["params"] as? NSDictionary), expected as NSDictionary)
        }
        XCTAssertNil(CarPlayExpandCommand.showMap.event(displayID: id, mapURL: nil))
        XCTAssertNil(CarPlayExpandCommand(rawValue: "forceKeyFrame"))
        XCTAssertNil(CarPlayExpandCommand(rawValue: "recenter"))
    }

}
