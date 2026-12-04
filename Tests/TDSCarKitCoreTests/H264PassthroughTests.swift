import XCTest
@testable import TDSCarKitCore

final class H264PassthroughTests: XCTestCase {
    private let sps = Data([0x67, 66, 0xc0, 30, 0xda, 0x03, 0x20, 0xc6, 0x40])
    private let pps = Data([0x68, 0xce, 0x3c, 0x80])
    private let idr = Data([0x65, 0xb8, 0x60, 0x9a])
    private let p1 = Data([0x41, 0xe3, 0x76])
    private let p2 = Data([0x41, 0xe5, 0x54])

    private func makePacketizer(width: Int = 800, sets: [Data]? = nil, length: Int = 2) throws -> H264Passthrough {
        return try H264Passthrough(actualWidth: width, actualHeight: 384, targetWidth: 800, targetHeight: 384,
                                   parameterSets: sets ?? [sps, pps], lengthBytes: length)
    }

    private func sample(_ nal: Data, length: Int = 2) -> Data {
        return Data((0..<length).reversed().map { UInt8(truncatingIfNeeded: nal.count >> (8 * $0)) }) + nal
    }

    func testRepackUsesActualLengthAndRetainsOriginalPicture() throws {
        for length in [1, 2, 4] {
            var video = try makePacketizer(length: length)
            XCTAssertNil(try video.pack(sample(p1, length: length), maximumBytes: 4096))
            let packed = try XCTUnwrap(video.pack(sample(idr, length: length), maximumBytes: 4096))
            XCTAssertTrue(packed.isIDR)
            XCTAssertEqual(try AnnexB.units(in: packed.bytes), [sps, pps, idr, Data([9, 0xf0])])
            let next = try XCTUnwrap(video.pack(sample(p1, length: length), maximumBytes: 4096))
            XCTAssertFalse(next.isIDR)
            XCTAssertEqual(try AnnexB.units(in: next.bytes), [p1, Data([9, 0xf0])])
        }
    }

    func testIncompatibleOrMalformedInput() throws {
        XCTAssertThrowsError(try makePacketizer(width: 640))
        XCTAssertThrowsError(try makePacketizer(sets: [sps]))
        XCTAssertThrowsError(try makePacketizer(length: 3))
        var level = sps
        level[3] = 31
        XCTAssertThrowsError(try makePacketizer(sets: [level, pps]))
        var poc = sps
        poc[4] = 0xe0
        XCTAssertThrowsError(try makePacketizer(sets: [poc, pps]))
        var video = try makePacketizer()
        XCTAssertThrowsError(try video.pack(Data([0, 9, 0x65]), maximumBytes: 4096))
        XCTAssertThrowsError(try video.pack(sample(idr + Data([0, 0, 1])), maximumBytes: 4096))
        XCTAssertThrowsError(try video.pack(sample(Data([0x41, 0xa8, 0xc0])), maximumBytes: 4096)) {
            XCTAssertEqual($0.localizedDescription, "观察到 B 帧")
        }
        XCTAssertThrowsError(try video.pack(sample(level) + sample(idr), maximumBytes: 4096))
    }

    func testContinuityLossAndFreshIDR() throws {
        var video = try makePacketizer()
        _ = try XCTUnwrap(video.pack(sample(idr), maximumBytes: 4096))
        XCTAssertThrowsError(try video.pack(sample(p2), maximumBytes: 4096))
        video = try makePacketizer()
        XCTAssertNil(try video.pack(sample(p1), maximumBytes: 4096))
        XCTAssertTrue(try XCTUnwrap(video.pack(sample(idr), maximumBytes: 4096)).isIDR)
    }
}
