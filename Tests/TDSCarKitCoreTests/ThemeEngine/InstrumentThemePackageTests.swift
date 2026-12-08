import XCTest
@testable import TDSCarKitCore

final class InstrumentThemePackageTests: XCTestCase {
    private let fixture = """
    UEsDBBQAAAAAAEpviF14EonF3gAAAN4AAAANAAAAbWFuaWZlc3QuanNvbnsidmVyc2lvbiI6MiwiaWRlbnRpZmll
    ciI6ImRhc2hjYXN0LmZpeHR1cmUiLCJuYW1lIjoiRml4dHVyZSIsInRoZW1lVmVyc2lvbiI6IjEuMC4wIiwid2lk
    dGgiOjgwMCwiaGVpZ2h0IjozODQsImJhY2tncm91bmQiOiIjMDAwMDAwIiwiZnBzIjozMCwic291cmNlcyI6WyJu
    YXZpZ2F0aW9uIiwiZ3BzIl0sImJhY2tncm91bmRSZXNvdXJjZSI6eyJhc3NldCI6ImFzc2V0cy9yb2FkLnBuZyJ9
    fVBLAwQUAAAAAABKb4hd5+IlJtMAAADTAAAACAAAAHRoZW1lLmpzZnVuY3Rpb24gcmVuZGVyKGN0eCwgZGF0YSwg
    ZnJhbWUpIHsKY29uc3Qgdl9hbHBoYSA9IEFuaW1hdGlvbi5wdWxzZShmcmFtZS50aW1lLCAxMDAwKTsKY3R4LnNl
    dEFscGhhKHZfYWxwaGEpOwpjdHgudGV4dChkYXRhLm5hdmlnYXRpb24uZGlzdGFuY2VUZXh0IHx8IGRhdGEubmF2
    aWdhdGlvbi50aXRsZSwgMTAwLCA4MCwgNDgwLCAxMDAsIDUyLCAiI0ZGRkZGRiIpOwp9ClBLAwQUAAAAAABKb4hd
    EBv58RAAAAAQAAAADwAAAGFzc2V0cy9yb2FkLnBuZ3Jlc291cmNlLXBheWxvYWRQSwECFAAUAAAAAABKb4hdeBKJ
    xd4AAADeAAAADQAAAAAAAAAAAAAAgAEAAAAAbWFuaWZlc3QuanNvblBLAQIUABQAAAAAAEpviF3n4iUm0wAAANMA
    AAAIAAAAAAAAAAAAAACAAQkBAAB0aGVtZS5qc1BLAQIUABQAAAAAAEpviF0QG/nxEAAAABAAAAAPAAAAAAAAAAAA
    AACAAQICAABhc3NldHMvcm9hZC5wbmdQSwUGAAAAAAMAAwCuAAAAPwIAAAAA
    """
    private let invalidPathFixture = """
    UEsDBBQAAAAAAEpviF14EonF3gAAAN4AAAANAAAAbWFuaWZlc3QuanNvbnsidmVyc2lvbiI6MiwiaWRlbnRpZmll
    ciI6ImRhc2hjYXN0LmZpeHR1cmUiLCJuYW1lIjoiRml4dHVyZSIsInRoZW1lVmVyc2lvbiI6IjEuMC4wIiwid2lk
    dGgiOjgwMCwiaGVpZ2h0IjozODQsImJhY2tncm91bmQiOiIjMDAwMDAwIiwiZnBzIjozMCwic291cmNlcyI6WyJu
    YXZpZ2F0aW9uIiwiZ3BzIl0sImJhY2tncm91bmRSZXNvdXJjZSI6eyJhc3NldCI6ImFzc2V0cy9yb2FkLnBuZyJ9
    fVBLAwQUAAAAAABKb4hd5+IlJtMAAADTAAAACAAAAHRoZW1lLmpzZnVuY3Rpb24gcmVuZGVyKGN0eCwgZGF0YSwg
    ZnJhbWUpIHsKY29uc3Qgdl9hbHBoYSA9IEFuaW1hdGlvbi5wdWxzZShmcmFtZS50aW1lLCAxMDAwKTsKY3R4LnNl
    dEFscGhhKHZfYWxwaGEpOwpjdHgudGV4dChkYXRhLm5hdmlnYXRpb24uZGlzdGFuY2VUZXh0IHx8IGRhdGEubmF2
    aWdhdGlvbi50aXRsZSwgMTAwLCA4MCwgNDgwLCAxMDAsIDUyLCAiI0ZGRkZGRiIpOwp9ClBLAwQUAAAAAABKb4hd
    EBv58RAAAAAQAAAAEgAAAGFzc2V0cy8uLi9yb2FkLnBuZ3Jlc291cmNlLXBheWxvYWRQSwECFAAUAAAAAABKb4hd
    eBKJxd4AAADeAAAADQAAAAAAAAAAAAAAgAEAAAAAbWFuaWZlc3QuanNvblBLAQIUABQAAAAAAEpviF3n4iUm0wAA
    ANMAAAAIAAAAAAAAAAAAAACAAQkBAAB0aGVtZS5qc1BLAQIUABQAAAAAAEpviF0QG/nxEAAAABAAAAASAAAAAAAA
    AAAAAACAAQICAABhc3NldHMvLi4vcm9hZC5wbmdQSwUGAAAAAAMAAwCxAAAAQgIAAAAA
    """

    func testStoredPackageWithBackgroundAndAnimation() throws {
        let data = try XCTUnwrap(Data(base64Encoded: fixture, options: .ignoreUnknownCharacters))
        let package = try InstrumentThemePackage(data: data)
        XCTAssertNil(package.manifest.minAppBuild)
        XCTAssertNoThrow(try InstrumentThemePackage(data: data, appBuild: 124))
        XCTAssertEqual(package.manifest.name, "Fixture")
        XCTAssertEqual(package.manifest.fps, 30)
        XCTAssertEqual(package.manifest.backgroundResource?.asset, "assets/road.png")
        XCTAssertEqual(package.resources["assets/road.png"], Data("resource-payload".utf8))
        XCTAssertTrue(package.script.contains("Animation.pulse"))
        var corrupt = data
        corrupt[44] ^= 1
        XCTAssertThrowsError(try InstrumentThemePackage(data: corrupt))
        XCTAssertThrowsError(try InstrumentThemePackage(data: Data(data.dropLast())))
        let invalidPath = try XCTUnwrap(Data(base64Encoded: invalidPathFixture, options: .ignoreUnknownCharacters))
        XCTAssertThrowsError(try InstrumentThemePackage(data: invalidPath))
    }

    func testMinimumAppBuildRejectsOlderAppAndAcceptsBoundary() throws {
        let fixture = """
        UEsDBBQAAAAAABV2iF1gQ3eQnAAAAJwAAAANAAAAbWFuaWZlc3QuanNvbnsidmVyc2lvbiI6MiwiaWRlbnRpZm
        llciI6InRoZW1lLmZpeHR1cmUtYnVpbGQiLCJuYW1lIjoiQnVpbGQgZml4dHVyZSIsInRoZW1lVmVyc2lvbiI6
        IjEiLCJtaW5BcHBCdWlsZCI6MTI1LCJ3aWR0aCI6ODAwLCJoZWlnaHQiOjM4NCwiYmFja2dyb3VuZCI6IiMwMD
        AwMDAifVBLAwQUAAAAAAAVdohdcCNcwzwAAAA8AAAACAAAAHRoZW1lLmpzZnVuY3Rpb24gcmVuZGVyKGN0eCwg
        ZGF0YSwgZnJhbWUpIHsKY3R4LmNsZWFyKCIjMDAwMDAwIik7Cn0KUEsBAhQAFAAAAAAAFXaIXWBDd5CcAAAAnA
        AAAA0AAAAAAAAAAAAAAIABAAAAAG1hbmlmZXN0Lmpzb25QSwECFAAUAAAAAAAVdohdcCNcwzwAAAA8AAAACAAA
        AAAAAAAAAAAAgAHHAAAAdGhlbWUuanNQSwUGAAAAAAIAAgBxAAAAKQEAAAAA
        """
        let data = try XCTUnwrap(Data(base64Encoded: fixture, options: .ignoreUnknownCharacters))
        XCTAssertThrowsError(try InstrumentThemePackage(data: data, appBuild: 124)) { error in
            guard case .requiresAppBuild(125)? = error as? InstrumentThemePackage.Failure else {
                XCTFail("Unexpected error: \(error)")
                return
            }
        }
        XCTAssertEqual(try InstrumentThemePackage(data: data, appBuild: 125).manifest.minAppBuild, 125)
        XCTAssertNoThrow(try InstrumentThemePackage(data: data, appBuild: 126))
        XCTAssertFalse(InstrumentThemePackage.validMinimumAppBuild(0))
        XCTAssertFalse(InstrumentThemePackage.validMinimumAppBuild(1_000_000_000))
    }

    func testDrawingScriptsRestrictDynamicAccessAndControlFlow() throws {
        func script(_ command: String) -> String {
            return "function render(ctx, data, frame) {\n\(command)\n}"
        }
        let accepted = #"if (data.gps.available && Animation.blink(frame.time, 500)) ctx.rect(1, 1, 30, 30, "#FFFFFF");"#
        XCTAssertTrue(try InstrumentThemeScript.validate(script(accepted)).contains("ctx.rect"))
        for line in [
            "while (true) {}", "ctx.text(data.gps.constructor);", "ctx.rect((Math.sin)(0));",
            "ctx.text([1,2][0]);", "ctx.text(data.gps.speed); ctx.clear();", "ctx.text(fetch(1));",
            "ctx.text(Math.sin(1)); // trailing",
        ] {
            XCTAssertThrowsError(try InstrumentThemeScript.validate(script(line)), line)
        }
    }

    func testOptionalStartupInitializesPageAndNumericState() throws {
        let startup = """
        function onStart(state, data) {
        const v_offset = data.gps.available ? 120 : 0;
        state.set("v_offset", v_offset);
        if (data.system.instrumentConnected) state.setPage(1);
        }
        """
        let render = """
        function render(ctx, data, frame) {
        ctx.translate(frame.state.v_offset || 0, 0);
        }
        """
        for source in [startup + "\n" + render, render + "\n" + startup] {
            let validated = try InstrumentThemeScript.validate(source)
            XCTAssertTrue(validated.contains("state.setPage(1)"))
            XCTAssertTrue(validated.contains("frame.state.v_offset"))
        }
        XCTAssertNoThrow(try InstrumentThemeScript.validate(render))
        XCTAssertThrowsError(try InstrumentThemeScript.validate(startup))
        XCTAssertThrowsError(try InstrumentThemeScript.validate([startup, startup, render].joined(separator: "\n")))
        for line in [
            "state.set(\"v_offset\", fetch(1));", "state.set(\"v_offset\", frame.time);",
            "ctx.clear();", "render(state, data, 0);", "state.constructor();",
        ] {
            let invalid = "function onStart(state, data) {\n\(line)\n}"
            XCTAssertThrowsError(try InstrumentThemeScript.validate(invalid + "\n" + render), line)
        }
    }
}
