import XCTest
@testable import TDSCarKitCore

final class InstrumentThemePackageTests: XCTestCase {
    // 由标准 ZIP 工具生成，包含最小的主题布局和脚本。
    private let fixture = """
    UEsDBBQAAAAAAMxLiF23thBotAAAALQAAAAKAAAAdGhlbWUuanNvbnsidmVyc2lvbiI6MSwibmFtZSI6IkZpeHR1cm
    UiLCJ3aWR0aCI6ODAwLCJoZWlnaHQiOjM4NCwiYmFja2dyb3VuZCI6IiMwMDAwMDAiLCJsYXllcnMiOlt7ImtpbmQi
    OiJ0ZXh0IiwieCI6MCwieSI6MCwid2lkdGgiOjEwMCwiaGVpZ2h0Ijo0MCwiY29sb3IiOiIjRkZGRkZGIiwiYmluZG
    luZyI6ImhlYWRsaW5lIn1dfVBLAwQUAAAAAADMS4hdnyJp8EkAAABJAAAACAAAAHRoZW1lLmpzZnVuY3Rpb24gcmVu
    ZGVyKG5hdikgewpyZXR1cm4gewpoZWFkbGluZTogbmF2LmhlYWRsaW5lIHx8IG5hdi50aXRsZQp9Owp9ClBLAQIUAB
    QAAAAAAMxLiF23thBotAAAALQAAAAKAAAAAAAAAAAAAACAAQAAAAB0aGVtZS5qc29uUEsBAhQAFAAAAAAAzEuIXZ8i
    afBJAAAASQAAAAgAAAAAAAAAAAAAAIAB3AAAAHRoZW1lLmpzUEsFBgAAAAACAAIAbgAAAEsBAAAAAA==
    """

    func testStoredZIPAndBindingValidation() throws {
        let data = try XCTUnwrap(Data(base64Encoded: fixture, options: .ignoreUnknownCharacters))
        let package = try InstrumentThemePackage(data: data)
        XCTAssertEqual(package.manifest.name, "Fixture")
        XCTAssertEqual(package.bindings, Set(["headline"]))
        XCTAssertEqual(package.manifest.layers.first?.binding, "headline")
        var corrupt = data
        corrupt[40] ^= 1
        XCTAssertThrowsError(try InstrumentThemePackage(data: corrupt))
        XCTAssertThrowsError(try InstrumentThemePackage(data: Data(data.dropLast())))
    }

    func testScriptRejectsOtherPropertiesCallsAndStatements() throws {
        let template = "function render(nav) {\nreturn {\nheadline: %@\n};\n}"
        let accepted = String(format: template, "nav.headline || \"等待导航\"")
        XCTAssertEqual(try InstrumentThemePackage.validateScript(accepted).outputs, Set(["headline"]))
        for expression in ["nav.constructor", "nav.title.toString()", "nav.title; while (true) {}"] {
            let script = String(format: template, expression)
            XCTAssertThrowsError(try InstrumentThemePackage.validateScript(script))
        }
    }

    func testThemeCanSelectWaitingTextByNavigationPhase() throws {
        let script = """
        function render(nav) {
        return {
        headline: nav.phase === "waitingCarPlay" ? "请连接 CarPlay" : nav.headline || nav.title
        };
        }
        """
        let validated = try InstrumentThemePackage.validateScript(script)
        XCTAssertEqual(validated.outputs, Set(["headline"]))
        XCTAssertTrue(validated.body.contains("nav.phase === \"waitingCarPlay\""))
    }
}
