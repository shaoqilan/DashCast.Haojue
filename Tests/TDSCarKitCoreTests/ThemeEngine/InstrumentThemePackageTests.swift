import XCTest
@testable import TDSCarKitCore

final class InstrumentThemePackageTests: XCTestCase {
    private let fixture = """
    UEsDBBQAAAAAAEpviF14EonF3gAAAN4AAAANAAAAbWFuaWZlc3QuanNvbnsidmVyc2lvbiI6MiwiaWRlbnRpZmll
    ciI6ImRhc2hjYXN0LmZpeHR1cmUiLCJuYW1lIjoiRml4dHVyZSIsInRoZW1lVmVyc2lvbiI6IjEuMC4wIiwid2lk
    dGgiOjgwMCwiaGVpZ2h0IjozODQsImJhY2tncm91bmQiOiIjMDAwMDAwIiwiZnBzIjozMCwic291cmNlcyI6WyJu
    YXZpZ2F0aW9uIiwiZ3BzIl0sImJhY2tncm91bmRSZXNvdXJjZSI6eyJhc3NldCI6ImFzc2V0cy9yb2FkLnBuZyJ9
    fVBLAwQUAAAAAABKb4hdT3CTMCwBAAAsAQAACAAAAHRoZW1lLmpzZnVuY3Rpb24gcmVuZGVyKGN0eCwgZGF0YSwg
    ZnJhbWUpIHsKY29uc3Qgdl9hbHBoYSA9IEFuaW1hdGlvbi5wdWxzZSh7IHRpbWU6IGZyYW1lLnRpbWUsIHBlcmlv
    ZDogMTAwMCB9KTsKY3R4LnNldEFscGhhKHsgYWxwaGE6IHZfYWxwaGEgfSk7CmN0eC50ZXh0KHsgY29udGVudDog
    ZGF0YS5uYXZpZ2F0aW9uLmRpc3RhbmNlVGV4dCB8fCBkYXRhLm5hdmlnYXRpb24udGl0bGUsIGJveDogeyB4OiAx
    MDAsIHk6IDgwLCB3aWR0aDogNDgwLCBoZWlnaHQ6IDEwMCB9LCBmb250U2l6ZTogNTIsIGNvbG9yOiAiI0ZGRkZG
    RiIgfSk7Cn0KUEsDBBQAAAAAAEpviF0QG/nxEAAAABAAAAAPAAAAYXNzZXRzL3JvYWQucG5ncmVzb3VyY2UtcGF5
    bG9hZFBLAQIUABQAAAAAAEpviF14EonF3gAAAN4AAAANAAAAAAAAAAAAAACAAQAAAABtYW5pZmVzdC5qc29uUEsB
    AhQAFAAAAAAASm+IXU9wkzAsAQAALAEAAAgAAAAAAAAAAAAAAIABCQEAAHRoZW1lLmpzUEsBAhQAFAAAAAAASm+I
    XRAb+fEQAAAAEAAAAA8AAAAAAAAAAAAAAIABWwIAAGFzc2V0cy9yb2FkLnBuZ1BLBQYAAAAAAwADAK4AAACYAgAA
    AAA=
    """
    private let invalidPathFixture = """
    UEsDBBQAAAAAAEpviF14EonF3gAAAN4AAAANAAAAbWFuaWZlc3QuanNvbnsidmVyc2lvbiI6MiwiaWRlbnRpZmll
    ciI6ImRhc2hjYXN0LmZpeHR1cmUiLCJuYW1lIjoiRml4dHVyZSIsInRoZW1lVmVyc2lvbiI6IjEuMC4wIiwid2lk
    dGgiOjgwMCwiaGVpZ2h0IjozODQsImJhY2tncm91bmQiOiIjMDAwMDAwIiwiZnBzIjozMCwic291cmNlcyI6WyJu
    YXZpZ2F0aW9uIiwiZ3BzIl0sImJhY2tncm91bmRSZXNvdXJjZSI6eyJhc3NldCI6ImFzc2V0cy9yb2FkLnBuZyJ9
    fVBLAwQUAAAAAABKb4hdT3CTMCwBAAAsAQAACAAAAHRoZW1lLmpzZnVuY3Rpb24gcmVuZGVyKGN0eCwgZGF0YSwg
    ZnJhbWUpIHsKY29uc3Qgdl9hbHBoYSA9IEFuaW1hdGlvbi5wdWxzZSh7IHRpbWU6IGZyYW1lLnRpbWUsIHBlcmlv
    ZDogMTAwMCB9KTsKY3R4LnNldEFscGhhKHsgYWxwaGE6IHZfYWxwaGEgfSk7CmN0eC50ZXh0KHsgY29udGVudDog
    ZGF0YS5uYXZpZ2F0aW9uLmRpc3RhbmNlVGV4dCB8fCBkYXRhLm5hdmlnYXRpb24udGl0bGUsIGJveDogeyB4OiAx
    MDAsIHk6IDgwLCB3aWR0aDogNDgwLCBoZWlnaHQ6IDEwMCB9LCBmb250U2l6ZTogNTIsIGNvbG9yOiAiI0ZGRkZG
    RiIgfSk7Cn0KUEsDBBQAAAAAAEpviF0QG/nxEAAAABAAAAASAAAAYXNzZXRzLy4uL3JvYWQucG5ncmVzb3VyY2Ut
    cGF5bG9hZFBLAQIUABQAAAAAAEpviF14EonF3gAAAN4AAAANAAAAAAAAAAAAAACAAQAAAABtYW5pZmVzdC5qc29u
    UEsBAhQAFAAAAAAASm+IXU9wkzAsAQAALAEAAAgAAAAAAAAAAAAAAIABCQEAAHRoZW1lLmpzUEsBAhQAFAAAAAAA
    Sm+IXRAb+fEQAAAAEAAAABIAAAAAAAAAAAAAAIABWwIAAGFzc2V0cy8uLi9yb2FkLnBuZ1BLBQYAAAAAAwADALEA
    AACbAgAAAAA=
    """

    func testLocalSelectionSurvivesFailedReplacementAndCompatibleUpdate() throws {
        func manifest(_ types: [String], version: String) throws -> InstrumentThemePackage.Manifest {
            let fields: [String: Any] = ["version": 2, "name": "Test", "identifier": "test",
                "themeVersion": version, "width": 800, "height": 384, "background": "#0A141F",
                "backgroundOverride": ["allowedTypes": types]]
            return try JSONDecoder().decode(InstrumentThemePackage.Manifest.self, from: JSONSerialization.data(withJSONObject: fields))
        }
        let first = try manifest(["image"], version: "1")
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let selection = InstrumentThemeBackgroundSelection(directory: directory)
        let bytes = Data([1, 2, 3])
        try selection.select(bytes, ext: "png") {}
        let original = try XCTUnwrap(selection.localBackground(for: first))
        XCTAssertThrowsError(try selection.select(Data(), ext: "mp4") { throw InstrumentThemePackage.Failure.resource })
        XCTAssertEqual(selection.localBackground(for: first), original)
        XCTAssertEqual(try Data(contentsOf: original), bytes)
        XCTAssertEqual(try selection.localBackground(for: manifest(["video", "image"], version: "2")), original)
        XCTAssertNil(try selection.localBackground(for: manifest(["video", "unknown"], version: "2")))
        try selection.select(Data([4]), ext: "jpg") {}
        XCTAssertFalse(FileManager.default.fileExists(atPath: original.path))
        try selection.restoreBackground()
        XCTAssertFalse(selection.hasSelection)
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.path))
    }

    func testStoredPackageWithBackgroundAndAnimation() throws {
        let data = try XCTUnwrap(Data(base64Encoded: fixture, options: .ignoreUnknownCharacters))
        let package = try InstrumentThemePackage(data: data)
        XCTAssertNil(package.manifest.backgroundOverride)
        XCTAssertNil(package.manifest.minAppBuild)
        XCTAssertNoThrow(try InstrumentThemePackage(data: data, appBuild: 124))
        XCTAssertEqual(package.manifest.name, "Fixture")
        XCTAssertEqual(package.manifest.fps, 30)
        XCTAssertEqual(package.manifest.backgroundResource?.asset, "assets/road.png")
        let info = package.manifest.scriptValues
        XCTAssertEqual(info["name"] as? String, "Fixture")
        XCTAssertEqual(info["width"] as? Int, 800)
        XCTAssertEqual(info["pageCount"] as? Int, 1)
        XCTAssertTrue(info["minAppBuild"] is NSNull)
        let sources = try XCTUnwrap(info["sources"] as? [String: Bool])
        XCTAssertEqual(sources["gps"], true)
        XCTAssertEqual(sources["carplay"], false)
        let background = try XCTUnwrap(info["backgroundResource"] as? [String: Any])
        XCTAssertEqual(background["asset"] as? String, "assets/road.png")
        XCTAssertEqual(background["fit"] as? String, "cover")
        XCTAssertTrue(background["poster"] is NSNull)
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
        UEsDBBQAAAAAABV2iF1gQ3eQnAAAAJwAAAANAAAAbWFuaWZlc3QuanNvbnsidmVyc2lvbiI6MiwiaWRlbnRpZmll
        ciI6InRoZW1lLmZpeHR1cmUtYnVpbGQiLCJuYW1lIjoiQnVpbGQgZml4dHVyZSIsInRoZW1lVmVyc2lvbiI6IjEi
        LCJtaW5BcHBCdWlsZCI6MTI1LCJ3aWR0aCI6ODAwLCJoZWlnaHQiOjM4NCwiYmFja2dyb3VuZCI6IiMwMDAwMDAi
        fVBLAwQUAAAAAAAVdohduiVM7UcAAABHAAAACAAAAHRoZW1lLmpzZnVuY3Rpb24gcmVuZGVyKGN0eCwgZGF0YSwg
        ZnJhbWUpIHsKY3R4LmNsZWFyKHsgY29sb3I6ICIjMDAwMDAwIiB9KTsKfQpQSwECFAAUAAAAAAAVdohdYEN3kJwA
        AACcAAAADQAAAAAAAAAAAAAAgAEAAAAAbWFuaWZlc3QuanNvblBLAQIUABQAAAAAABV2iF26JUztRwAAAEcAAAAI
        AAAAAAAAAAAAAACAAccAAAB0aGVtZS5qc1BLBQYAAAAAAgACAHEAAAA0AQAAAAA=
        """
        let data = try XCTUnwrap(Data(base64Encoded: fixture, options: .ignoreUnknownCharacters))
        XCTAssertThrowsError(try InstrumentThemePackage(data: data, appBuild: 124)) { error in
            guard case .requiresAppBuild(125)? = error as? InstrumentThemePackage.Failure else {
                XCTFail("Unexpected error: \(error)")
                return
            }
        }
        let manifest = try InstrumentThemePackage(data: data, appBuild: 125).manifest
        XCTAssertEqual(manifest.minAppBuild, 125)
        XCTAssertEqual(manifest.scriptValues["minAppBuild"] as? Int, 125)
        XCTAssertEqual(manifest.scriptValues["fps"] as? Int, 0)
        let background = try XCTUnwrap(manifest.scriptValues["backgroundResource"] as? [String: Any])
        XCTAssertTrue(background["asset"] is NSNull && background["fit"] is NSNull && background["poster"] is NSNull)
        XCTAssertNoThrow(try InstrumentThemePackage(data: data, appBuild: 126))
        XCTAssertFalse(InstrumentThemePackage.validMinimumAppBuild(0))
        XCTAssertFalse(InstrumentThemePackage.validMinimumAppBuild(1_000_000_000))
    }

    func testPermissionDeclarationsDistinguishCarPlayMethods() throws {
        let manifest = """
        {"version":2,"identifier":"theme.permissions","name":"Permissions","themeVersion":"1.0",
         "width":800,"height":384,"background":"#000000",
         "permissions":["actions.startCarPlay","carPlay.session","carPlay.startup"]}
        """
        let decoded = try JSONDecoder().decode(InstrumentThemePackage.Manifest.self, from: Data(manifest.utf8))
        XCTAssertEqual(decoded.actionPermissionTitles, ["启动 CarPlay"])
        XCTAssertEqual(decoded.permissions?.contains(.startCarPlay), true)
        XCTAssertEqual(decoded.permissions?.contains(.stopCarPlay), false)
        XCTAssertEqual(decoded.permissions?.contains(.carPlay), false)
    }

    func testContextActionCanShareStateWithRender() throws {
        let script = """
        function onStart(context) {
            if (context.data.carPlay.state === "running") context.actions.carPlay({ command: "maps", whenReady: true });
        }
        function onAction(context) {
            if (context.data.event.key === "countPress") context.state.set({
                key: "v_count", value: (context.frame.state.v_count || 0) + 1
            });
        }
        function render(context) {
            context.ctx.text({ content: "按键次数 " + (context.frame.state.v_count || 0),
                box: { x: 24, y: 24, width: 260, height: 44 }, fontSize: 28, color: "#FFFFFF" });
        }
        """
        let validated = try InstrumentThemeScript.validate(script)
        XCTAssertTrue(validated.contains("function onAction(state, data, actions, frame)"))
        XCTAssertTrue(validated.contains("frame.state.v_count"))
        XCTAssertFalse(validated.contains("context."))
        XCTAssertThrowsError(try InstrumentThemeScript.validate(script.replacingOccurrences(
            of: "context.ctx.text", with: "context.actions.carPlay")))
        XCTAssertThrowsError(try InstrumentThemeScript.validate(script.replacingOccurrences(
            of: "context.actions.carPlay({ command: \"maps\", whenReady: true })", with: "context.actions.startCarPlay({})")))
    }

    func testRideTelemetry() throws {
        let first = InstrumentRideSample(speed: 10, course: 359, timestamp: 1)
        let second = InstrumentRideSample(speed: 12, course: 1, timestamp: 2)
        let values = second.changes(since: first)
        XCTAssertEqual(values["turnRate"], 2)
        XCTAssertEqual(values["acceleration"], 2)
        XCTAssertEqual(try XCTUnwrap(values["lateralAcceleration"]), 11 * Double.pi / 90, accuracy: 0.0001)
        XCTAssertTrue(first.changes(since: second).isEmpty)
        XCTAssertTrue(InstrumentRideSample(speed: 12, course: 1, timestamp: 6).changes(since: first).isEmpty)
        XCTAssertNil(InstrumentRideSample(speed: 0, course: 1, timestamp: 2).changes(since: first)["estimatedLean"])
        XCTAssertNil(InstrumentLeanReference(gravity: SIMD3(0, 0, -1)))
        let portrait = try XCTUnwrap(InstrumentLeanReference(gravity: SIMD3(0, -1, 0)))
        XCTAssertEqual(try XCTUnwrap(portrait.angle(gravity: SIMD3(0.5, -sqrt(0.75), 0))), 30, accuracy: 0.001)
        let landscape = try XCTUnwrap(InstrumentLeanReference(gravity: SIMD3(1, 0, 0)))
        XCTAssertEqual(try XCTUnwrap(landscape.angle(gravity: SIMD3(sqrt(0.75), -0.5, 0))), -30, accuracy: 0.001)
        let source = """
        function render(context) {
        if (context.data.theme.sources.motion && context.data.motion.calibrated) context.ctx.rotate({ angle: context.data.motion.lean });
        context.ctx.text({ content: context.data.system.date + context.data.gps.longitudinalG });
        }
        """
        XCTAssertNoThrow(try InstrumentThemeScript.validate(source))
    }

    func testDrawingScriptsRestrictDynamicAccessAndControlFlow() throws {
        func script(_ command: String) -> String {
            return "function render(ctx, data, frame) {\n\(command)\n}"
        }
        let accepted = """
        if (data.gps.available && Animation.blink({ time: frame.time, period: 500 })) ctx.text({
            content: data.navigation.title,
            box: { x: 1, y: 1, width: 30, height: 30, backgroundColor: "#112233", cornerRadius: 2 },
            offset: { x: 3, y: 4 }, verticalAlign: "bottom"
        });
        """
        let normalized = try InstrumentThemeScript.validate(script(accepted))
        XCTAssertTrue(normalized.contains("ctx.text"))
        XCTAssertTrue(normalized.contains("\"#112233\""))
        for line in [
            "while (true) {}", "ctx.text(data.gps.constructor);", "ctx.rect((Math.sin)(0));",
            "ctx.text([1,2][0]);", "ctx.text(data.gps.speed); ctx.clear();", "ctx.text({ content: fetch(1) });",
            "ctx.text({ content: Math.sin(1) }); // trailing",
            "ctx.text({ box: { constructor: 1 } });", "ctx.text({ offset: { x: 1, x: 2 } });",
            "ctx.setAlpha({ alpha: Animation.easeInOut(0.5) });",
        ] {
            XCTAssertThrowsError(try InstrumentThemeScript.validate(script(line)), line)
        }
    }

    func testCarPlayDrawingRequiresSourceAndPreservesDrawOrder() throws {
        let script = """
        function render(ctx, data, frame) {
            ctx.carplay({ x: 0, y: 0, width: 560, height: 384, fit: "contain" });
            ctx.text({ content: "速度", box: { x: 580, y: 40, width: 200, height: 60 } });
        }
        """
        XCTAssertThrowsError(try InstrumentThemeScript.validate(script))
        let normalized = try InstrumentThemeScript.validate(script, allowsCarPlay: true)
        let lines = normalized.split(separator: "\n")
        XCTAssertEqual(lines[1], "ctx.carplay((0), (0), (560), (384), (\"contain\"));")
        XCTAssertTrue(lines[2].hasPrefix("ctx.text("))
    }

    func testCarPlayExpandDrawingHasItsOwnSourceAndReadinessFlag() throws {
        let script = """
        function render(context) {
            if (context.data.carPlay.expandVideoReady) context.ctx.carplayExpand({ x: 0, y: 0, width: 560, height: 384, fit: "contain" });
            if (!context.data.carPlay.expandVideoReady) context.ctx.text({ content: context.data.navigation.instruction || "等待地图" });
        }
        """
        XCTAssertThrowsError(try InstrumentThemeScript.validate(script, allowsCarPlay: true))
        let normalized = try InstrumentThemeScript.validate(script, allowsCarPlayExpand: true)
        let lines = normalized.split(separator: "\n")
        XCTAssertTrue(lines[1].contains("data.carPlay.expandVideoReady"))
        XCTAssertTrue(lines[1].contains("ctx.carplayExpand((0), (0), (560), (384), (\"contain\"));"))
        XCTAssertTrue(lines[2].contains("data.navigation.instruction"))
        XCTAssertThrowsError(try InstrumentThemeScript.validate(
            script.replacingOccurrences(of: "ctx.carplayExpand", with: "ctx.carplay"), allowsCarPlayExpand: true))
    }

    func testCarPlayExpandActionsAreRestrictedToAuthorizedActionEntrypoints() throws {
        let script = """
        function onStart(context) {
            context.actions.carplayExpand({ command: "day", whenReady: true });
        }
        function render(context) {
            context.ctx.clear({ color: "#000000" });
        }
        function onAction(context) {
            if (context.data.event.key === "zoom") context.actions.carplayExpand({ command: "zoomIn" });
        }
        """
        XCTAssertThrowsError(try InstrumentThemeScript.validate(script, allowsCarPlayExpand: true))
        let validated = try InstrumentThemeScript.validate(script, allowsCarPlayExpand: true, allowsCarPlayExpandActions: true)
        XCTAssertTrue(validated.contains("actions.carplayExpand((\"day\"), (true))"))
        XCTAssertTrue(validated.contains("actions.carplayExpand((\"zoomIn\"), undefined)"))
        let drawAction = script.replacingOccurrences(of: "context.ctx.clear({ color: \"#000000\" });",
                                                       with: "context.actions.carplayExpand({ command: \"zoomIn\" });")
        XCTAssertThrowsError(try InstrumentThemeScript.validate(drawAction, allowsCarPlayExpandActions: true))
    }

    func testThemeMetadataAllowedAtStartupAndDuringDrawing() throws {
        let script = """
        function onStart(state, data) {
            state.set({ key: "v_page", value: data.theme.pageCount - 1 });
        }
        function render(ctx, data, frame) {
            if (data.theme.sources.carplay) ctx.text({
                content: data.theme.name,
                box: { x: 0, y: 0, width: data.theme.width, height: data.theme.height }
            });
        }
        """
        let normalized = try InstrumentThemeScript.validate(script)
        XCTAssertTrue(normalized.contains("data.theme.pageCount"))
        XCTAssertTrue(normalized.contains("data.theme.sources.carplay"))
        for change in [("data.theme.width", "data.theme.unknown"), ("data.theme.name", "data.theme.constructor"),
                       ("data.theme.name", "(data.theme.name = \"修改\")")] {
            XCTAssertThrowsError(try InstrumentThemeScript.validate(script.replacingOccurrences(of: change.0, with: change.1)))
        }
    }

    func testOptionalStartupInitializesPageAndNumericState() throws {
        let startup = """
        function onStart(state, data) {
        const v_offset = data.gps.available ? 120 : 0;
        state.set({ key: "v_offset", value: v_offset });
        if (data.system.instrumentConnected) state.set({ key: "v_page", value: 1 });
        }
        """
        let render = """
        function render(ctx, data, frame) {
        ctx.translate({ x: frame.state.v_offset || 0, y: frame.timeSinceAction });
        }
        """
        for source in [startup + "\n" + render, render + "\n" + startup] {
            let validated = try InstrumentThemeScript.validate(source)
            XCTAssertTrue(validated.contains("state.set((\"v_page\"), (1))"))
            XCTAssertTrue(validated.contains("frame.state.v_offset"))
            XCTAssertTrue(validated.contains("frame.timeSinceAction"))
        }
        XCTAssertNoThrow(try InstrumentThemeScript.validate(render))
        XCTAssertThrowsError(try InstrumentThemeScript.validate(startup))
        XCTAssertThrowsError(try InstrumentThemeScript.validate([startup, startup, render].joined(separator: "\n")))
        for line in [
            "state.set({ key: \"v_offset\", value: fetch(1) });", "state.set({ key: \"v_offset\", value: frame.time });",
            "ctx.clear();", "render(state, data, 0);", "state.constructor();", "state.setPage({ page: 1 });",
        ] {
            let invalid = "function onStart(state, data) {\n\(line)\n}"
            XCTAssertThrowsError(try InstrumentThemeScript.validate(invalid + "\n" + render), line)
        }
        for oldField in ["data.event.page", "data.event.previousPage", "frame.pageTime"] {
            let invalid = render.replacingOccurrences(of: "frame.timeSinceAction", with: oldField)
            XCTAssertThrowsError(try InstrumentThemeScript.validate(invalid), oldField)
        }
    }
}
