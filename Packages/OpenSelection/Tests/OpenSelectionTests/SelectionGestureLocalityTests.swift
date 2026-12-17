import XCTest
@testable import OpenSelectionCore

final class SelectionGestureLocalityTests: XCTestCase {
    private let screens = SelectionGestureLocality.ScreenLayout(
        primaryMaxY: 1000,
        frames: [CGRect(x: 0, y: 0, width: 1440, height: 1000)]
    )

    private func ax(_ cocoa: CGRect) -> CGRect {
        CGRect(x: cocoa.minX, y: screens.primaryMaxY - cocoa.maxY, width: cocoa.width, height: cocoa.height)
    }

    func testDoubleClickAdmitsWordUnderPointerAndRejectsFarWord() {
        let word = ax(CGRect(x: 180, y: 192, width: 60, height: 18))
        XCTAssertTrue(SelectionGestureLocality.admits(
            axBounds: word, gesture: .multiClick(at: CGPoint(x: 200, y: 200)), screens: screens))

        let hiddenLabel = ax(CGRect(x: 16, y: 80, width: 43, height: 18))
        XCTAssertFalse(SelectionGestureLocality.admits(
            axBounds: hiddenLabel, gesture: .multiClick(at: CGPoint(x: 256, y: 200)), screens: screens))
    }

    func testDragAdmitsTouchingAndRejectsStaleSelection() {
        let lines = ax(CGRect(x: 100, y: 300, width: 400, height: 60))
        XCTAssertTrue(SelectionGestureLocality.admits(
            axBounds: lines,
            gesture: .drag(from: CGPoint(x: 120, y: 350), to: CGPoint(x: 480, y: 310)),
            screens: screens))

        let stale = ax(CGRect(x: 900, y: 700, width: 200, height: 18))
        XCTAssertFalse(SelectionGestureLocality.admits(
            axBounds: stale,
            gesture: .drag(from: CGPoint(x: 120, y: 350), to: CGPoint(x: 480, y: 310)),
            screens: screens))
    }

    func testUnusableBoundsFailOpen() {
        let gesture = SelectionGestureLocality.Gesture.multiClick(at: CGPoint(x: 200, y: 200))
        for bounds in [nil, CGRect.zero, CGRect(x: 10, y: 10, width: 0, height: 18), .null,
                       CGRect(x: -50_000, y: -50_000, width: 100, height: 20),
                       CGRect(x: 56, y: 955, width: 1, height: 1)] {
            XCTAssertTrue(SelectionGestureLocality.admits(axBounds: bounds, gesture: gesture, screens: screens))
        }
    }
}
