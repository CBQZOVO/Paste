import XCTest
@testable import PasteAgent

final class PanelScrollTests: XCTestCase {
    func testDetailOverlayAlwaysPassesThrough() {
        let input = PanelScrollInput(
            scrollingDeltaY: -24,
            hasPreciseScrollingDeltas: true,
            isDetailOpen: true
        )
        XCTAssertEqual(PanelScrollPlanner.planLocal(for: input), .passThrough)
        XCTAssertNil(PanelScrollPlanner.globalHorizontalDelta(for: input))
    }

    func testPreciseHorizontalTrackpadSwipePassesThroughNatively() {
        let input = PanelScrollInput(
            scrollingDeltaX: -18,
            scrollingDeltaY: 3,
            hasPreciseScrollingDeltas: true
        )
        XCTAssertEqual(PanelScrollPlanner.planLocal(for: input), .passThrough)
        XCTAssertEqual(PanelScrollPlanner.globalHorizontalDelta(for: input), 18)
    }

    func testPreciseVerticalTrackpadProjectsToHorizontal() {
        let down = PanelScrollInput(
            scrollingDeltaX: 1,
            scrollingDeltaY: -15,
            hasPreciseScrollingDeltas: true,
            naturalVerticalProjection: false
        )
        XCTAssertEqual(PanelScrollPlanner.planLocal(for: down), .scrollHorizontally(15))

        let flipped = PanelScrollInput(
            scrollingDeltaX: 1,
            scrollingDeltaY: -15,
            hasPreciseScrollingDeltas: true,
            naturalVerticalProjection: true
        )
        XCTAssertEqual(PanelScrollPlanner.planLocal(for: flipped), .scrollHorizontally(-15))
    }

    func testMouseWheelProjectsDiscreteDelta() {
        let input = PanelScrollInput(
            deltaY: -1,
            hasPreciseScrollingDeltas: false,
            naturalVerticalProjection: false
        )
        XCTAssertEqual(
            PanelScrollPlanner.planLocal(for: input),
            .scrollHorizontally(PanelScrollPlanner.mouseWheelMultiplier)
        )
    }

    func testTinyNoiseReturnsNone() {
        let input = PanelScrollInput(
            scrollingDeltaX: 0.01,
            scrollingDeltaY: -0.02,
            hasPreciseScrollingDeltas: true
        )
        XCTAssertEqual(PanelScrollPlanner.planLocal(for: input), .none)
        XCTAssertNil(PanelScrollPlanner.globalHorizontalDelta(for: input))
    }
}
