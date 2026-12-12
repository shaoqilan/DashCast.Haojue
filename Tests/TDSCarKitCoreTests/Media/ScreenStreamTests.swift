import XCTest
import CryptoKit
@testable import TDSCarKitCore

final class ScreenStreamTests: XCTestCase {
    private func header(_ length: Int, opcode: UInt8) -> Data {
        var result = Data(count: 128)
        for offset in 0..<4 { result[offset] = UInt8(truncatingIfNeeded: length >> (offset * 8)) }
        result[4] = opcode; return result
    }
    func testFragmentedEncryptedVideoAndConfiguration() throws {
        let secret = SymmetricKey(size: .bits256)
        let connectionID: UInt64 = 0xf123456789abcdef
        let key = PairVerify.derive(secret, salt: "DataStream-Salt\(connectionID)", info: "DataStream-Output-Encryption-Key")
        let receiver = ScreenStream(secret: secret, connectionID: connectionID)
        let config = Data([1, 0x64, 0, 0x28, 0xff, 0xe1, 0, 2, 0x67, 0x01, 1, 0, 2, 0x68, 0x02])
        let plain = Data([0, 0, 0, 3, 0x65, 0x88, 0x99])
        let head = header(plain.count + 16, opcode: 0)
        let box = try ChaChaPoly.seal(plain, using: key, nonce: .init(data: Data(count: 12)), authenticating: head)
        let wire = header(config.count, opcode: 1) + config + head + box.ciphertext + box.tag
        XCTAssertTrue(try receiver.append(Data(wire.prefix(13))).isEmpty)
        XCTAssertEqual(receiver.bufferedByteCount, 13)
        var output: [Data] = []
        for offset in stride(from: 13, to: wire.count, by: 13) { output += try receiver.append(Data(wire.dropFirst(offset).prefix(13))) }
        XCTAssertEqual(receiver.bufferedByteCount, 0)
        XCTAssertEqual(output, [Data([0,0,0,1,0x67,1,0,0,0,1,0x68,2]), Data([0,0,0,1,0x65,0x88,0x99])])
        var corrupt = head + box.ciphertext + box.tag; corrupt[128] ^= 1
        XCTAssertThrowsError(try receiver.append(corrupt))
        XCTAssertEqual(receiver.bufferedByteCount, 0)
        XCTAssertThrowsError(try receiver.append(Data()))
    }
    func testRejectsOversizedFrameAndTruncatedAVC() throws {
        let receiver = ScreenStream(secret: .init(size: .bits256), connectionID: 1)
        XCTAssertThrowsError(try receiver.append(header(9 * 1024 * 1024, opcode: 0)))
        XCTAssertThrowsError(try ScreenStream.configuration(Data([1,0,0,0,0xff,0xe1,0,10,0x67])))
    }

    func testAltScreenEmptyConfigurationKeepsExistingParametersAndNonce() throws {
        let secret = SymmetricKey(size: .bits256)
        let connectionID: UInt64 = 111
        let alt = ScreenStream(secret: secret, connectionID: connectionID, allowsEmptyConfiguration: true)
        let main = ScreenStream(secret: secret, connectionID: 110)
        let empty = header(0, opcode: 1)
        XCTAssertTrue(try alt.append(empty).isEmpty)
        XCTAssertThrowsError(try main.append(empty))
        let config = Data([1, 0x64, 0, 0x28, 0xff, 0xe1, 0, 2, 0x67, 0x01, 1, 0, 2, 0x68, 0x02])
        XCTAssertEqual(try alt.append(header(config.count, opcode: 1) + config).count, 1)
        let key = PairVerify.derive(secret, salt: "DataStream-Salt\(connectionID)", info: "DataStream-Output-Encryption-Key")
        let unit = Data([0, 0, 0, 3, 0x65, 0x88, 0x99])
        let head = header(unit.count + 16, opcode: 0)
        let box = try ChaChaPoly.seal(unit, using: key, nonce: .init(data: Data(count: 12)), authenticating: head)
        XCTAssertEqual(try alt.append(empty + head + box.ciphertext + box.tag), [Data([0, 0, 0, 1, 0x65, 0x88, 0x99])])
    }
    func testQueueLossWaitsForIDRWithRetainedParameters() {
        let prefix = Data([0, 0, 0, 1])
        let p = prefix + Data([0x41, 0x88])
        let sps = prefix + Data([0x67, 0x64])
        let pps = prefix + Data([0x68, 0xee])
        let idr = prefix + Data([0x65, 0xb8])
        var delivery = CarPlayVideoDelivery()
        var accepted: [Data] = []
        var recovered: [Bool] = []
        let enqueue: (Data, Bool) -> Bool = { data, resumesAfterLoss in
            accepted.append(data)
            recovered.append(resumesAfterLoss)
            return true
        }

        XCTAssertEqual(delivery.offer(p, enqueue: enqueue), .forwarded)
        XCTAssertEqual(delivery.offer(sps + pps, enqueue: { _, _ in false }), .queueFull)
        XCTAssertEqual(delivery.offer(p, enqueue: enqueue), .waitingForIDR)
        XCTAssertEqual(delivery.offer(prefix + Data([0x65]), enqueue: enqueue), .waitingForIDR)
        XCTAssertEqual(delivery.offer(idr + p, enqueue: enqueue), .waitingForIDR)
        XCTAssertEqual(delivery.offer(idr, enqueue: { _, _ in false }), .queueFull)
        XCTAssertTrue(delivery.waitingForIDR)
        XCTAssertEqual(delivery.offer(p, enqueue: enqueue), .waitingForIDR)
        XCTAssertEqual(delivery.offer(idr, enqueue: enqueue), .resumed)
        XCTAssertFalse(delivery.waitingForIDR)
        XCTAssertEqual(delivery.offer(p, enqueue: enqueue), .forwarded)
        XCTAssertEqual(accepted, [p, sps + pps + idr, p])
        XCTAssertEqual(recovered, [false, true, false])
    }

    func testRecoveryKeepsIDROriginalParameterSetsWithoutDuplication() {
        let prefix = Data([0, 0, 0, 1])
        let oldConfig = prefix + Data([0x67, 0x42]) + prefix + Data([0x68, 0x11])
        let keyframe = prefix + Data([0x67, 0x64]) + prefix + Data([0x68, 0x22]) + prefix + Data([0x65, 0xb8])
        var delivery = CarPlayVideoDelivery()
        XCTAssertEqual(delivery.offer(oldConfig, enqueue: { _, _ in false }), .queueFull)
        XCTAssertEqual(delivery.offer(keyframe) { data, recovery in
            XCTAssertEqual(data, keyframe)
            XCTAssertTrue(recovery)
            return true
        }, .resumed)
    }

    func testEventParserAcceptsResponsesWithoutTreatingThemAsRequests() throws {
        var parser = RTSPParser(allowResponses: true)
        let values = try parser.append(Data("RTSP/1.0 200 OK\r\nContent-Length: 0\r\n\r\nPOST /command RTSP/1.0\r\nContent-Length: 0\r\n\r\n".utf8))
        XCTAssertEqual(values.map(\.method), ["RTSP/1.0", "POST"])
    }
}
