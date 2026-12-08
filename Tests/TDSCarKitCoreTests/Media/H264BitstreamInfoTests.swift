import XCTest
@testable import TDSCarKitCore

final class H264BitstreamInfoTests: XCTestCase {
    func testBaselineAndHighHeaders() throws {
        let baseline = try H264BitstreamInfo.sequence(Data([0x67, 66, 0xc0, 30, 0x80]))
        XCTAssertEqual(baseline.profile, 66)
        XCTAssertEqual(baseline.chromaFormat, 1)
        XCTAssertEqual(baseline.lumaBitDepth, 8)
        XCTAssertTrue(baseline.summary.contains("Constrained Baseline"))
        let high = try H264BitstreamInfo.sequence(Data([0x67, 100, 0, 40, 0xac]))
        XCTAssertEqual(high.chromaFormat, 1)
        XCTAssertEqual(high.chromaBitDepth, 8)
        let high10 = try H264BitstreamInfo.sequence(Data([0x67, 110, 0, 40]) + packed("1010011011"))
        XCTAssertEqual(high10.lumaBitDepth, 10)
        XCTAssertEqual(high10.chromaBitDepth, 10)
    }

    func testPPSAndBSliceEvidence() throws {
        XCTAssertFalse(try H264BitstreamInfo.picture(Data([0x68, 0xc0])).cabac)
        XCTAssertTrue(try H264BitstreamInfo.picture(Data([0x68, 0xe0])).cabac)
        XCTAssertEqual(try H264BitstreamInfo.sliceType(Data([0x41, 0xe0])), 0)
        XCTAssertEqual(try H264BitstreamInfo.sliceType(Data([0x41, 0xa8])), 1)
        XCTAssertEqual(try H264BitstreamInfo.sliceType(Data([0x41, 0x9e])), 1)
        XCTAssertEqual(try H264BitstreamInfo.sliceType(Data([0x65, 0xb8])), 2)
    }

    func testEmulationPreventionAndTruncatedInputs() throws {
        let bits = String(repeating: "0", count: 24) + "1" + String(repeating: "0", count: 24) + "0101"
        var escaped = Data([0x41]), zeros = 0
        for byte in packed(bits) {
            if zeros == 2 && byte <= 3 { escaped.append(3); zeros = 0 }
            escaped.append(byte); zeros = byte == 0 ? zeros + 1 : 0
        }
        XCTAssertEqual(try H264BitstreamInfo.sliceType(escaped), 1)
        for bytes in [Data(), Data([0x67]), Data([0x67, 100, 0, 40]), Data([0x67, 255, 0, 30, 0x80])] {
            XCTAssertThrowsError(try H264BitstreamInfo.sequence(bytes))
        }
        XCTAssertThrowsError(try H264BitstreamInfo.sliceType(Data([0x41, 0, 0, 0, 0, 0])))
        XCTAssertThrowsError(try H264BitstreamInfo.sliceType(Data([0x14, 0xe0])))
    }

    /// 测试数据只包含协议头部位串，不依赖录制的视频或认证材料。
    private func packed(_ bits: String) -> Data {
        var values = Array(bits)
        while !values.count.isMultiple(of: 8) { values.append("0") }
        return Data(stride(from: 0, to: values.count, by: 8).map {
            UInt8(String(values[$0..<($0 + 8)]), radix: 2)!
        })
    }
}
