import XCTest
@testable import OpenSelection

final class CocoaWindowFrameIndexTests: XCTestCase {
    private let primaryWindow = CGRect(x: 100, y: 200, width: 400, height: 300)
    private let secondaryDisplayWindow = CGRect(x: 1512, y: -100, width: 800, height: 600)

    func testPointInsideAnyFrameAndHalfOpenBounds() {
        let index = CocoaWindowFrameIndex(cocoaFrames: [.zero, .null, primaryWindow, secondaryDisplayWindow])
        XCTAssertTrue(index.contains(cocoaPoint: CGPoint(x: 300, y: 350)))
        XCTAssertTrue(index.contains(cocoaPoint: CGPoint(x: 1600, y: 100)))
        XCTAssertFalse(index.contains(cocoaPoint: CGPoint(x: primaryWindow.maxX, y: primaryWindow.midY)))
        XCTAssertFalse(index.contains(cocoaPoint: .zero))
        XCTAssertFalse(CocoaWindowFrameIndex(cocoaFrames: []).contains(cocoaPoint: CGPoint(x: 300, y: 350)))
    }
}
