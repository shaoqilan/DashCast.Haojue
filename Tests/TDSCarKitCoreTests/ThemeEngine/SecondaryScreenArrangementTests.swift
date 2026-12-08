import XCTest
@testable import TDSCarKitCore

final class SecondaryScreenArrangementTests: XCTestCase {
    func testCyclesFromSelectedDefaultAndIncludesCarPlay() {
        var arrangement = SecondaryScreenArrangement()
        XCTAssertNil(arrangement.next(after: nil))
        arrangement.add(["A", "B", "A", "C"])
        XCTAssertEqual(arrangement.themes, ["A", "B", "C"])
        arrangement.toggleDefault("B")
        XCTAssertEqual(arrangement.next(after: arrangement.defaultTheme), "C")
        XCTAssertNil(arrangement.next(after: "C"))
        XCTAssertEqual(arrangement.next(after: nil), "A")
        XCTAssertEqual(arrangement.next(after: "outside"), "A")
    }

    func testDefaultIsUniqueAndRemovingOrCancellingRestoresCarPlay() {
        var arrangement = SecondaryScreenArrangement()
        arrangement.add(["A", "B"])
        arrangement.toggleDefault("A")
        arrangement.toggleDefault("B")
        XCTAssertEqual(arrangement.defaultTheme, "B")
        arrangement.toggleDefault("B")
        XCTAssertNil(arrangement.defaultTheme)
        arrangement.toggleDefault("missing")
        XCTAssertNil(arrangement.defaultTheme)
        arrangement.toggleDefault("A")
        arrangement.move("A", toPositionOf: "B")
        XCTAssertEqual(arrangement.themes, ["B", "A"])
        XCTAssertEqual(arrangement.defaultTheme, "A")
        arrangement.remove("A")
        XCTAssertNil(arrangement.defaultTheme)
        XCTAssertEqual(arrangement.next(after: nil), "B")
    }

    func testReorderUsesVisibleThemeIDsAndContinuesAfterPlayingTheme() {
        var arrangement = SecondaryScreenArrangement()
        arrangement.add(["A", "unavailable", "B", "C"])
        arrangement.toggleDefault("A")
        arrangement.move("C", toPositionOf: "A")
        arrangement.move("A", toPositionOf: "B")
        arrangement.remove("unavailable")
        XCTAssertEqual(arrangement.themes, ["C", "B", "A"])
        XCTAssertEqual(arrangement.defaultTheme, "A")
        XCTAssertNil(arrangement.next(after: "A"))
        XCTAssertEqual(arrangement.next(after: nil), "C")
        XCTAssertEqual(arrangement.next(after: "C"), "B")
        XCTAssertEqual(arrangement.next(after: "B"), "A")
    }
}
