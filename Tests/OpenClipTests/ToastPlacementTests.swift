import XCTest
@testable import OpenClip
import Core

@MainActor
final class ToastPlacementTests: XCTestCase {
    private let screen = CGRect(x: 0, y: 0, width: 1200, height: 800)

    override func setUp() {
        super.setUp()
        TestIsolation.reset()
    }

    func testAnchoredPlacesCenteredAboveAnchorCard() {
        let inset = PopupMetrics.popupShadowInset
        let anchorCard = CGRect(x: 400, y: 300, width: 200, height: 40)
        let anchor = anchorCard.insetBy(dx: -inset, dy: -inset)
        let size = CGSize(width: 100, height: 30)

        let origin = ToastPanelController.contentOrigin(
            size: size,
            anchor: anchor,
            visible: screen,
            placement: .anchored
        )

        XCTAssertEqual(origin.x, 450, accuracy: 0.5)
        XCTAssertEqual(origin.y, anchorCard.maxY + PopupMetrics.toastAnchorGap, accuracy: 0.5)
    }

    func testAnchoredFlipsBelowWhenTopEdgeClipped() {
        let inset = PopupMetrics.popupShadowInset
        let anchorCard = CGRect(x: 400, y: 740, width: 200, height: 40)
        let anchor = anchorCard.insetBy(dx: -inset, dy: -inset)
        let size = CGSize(width: 100, height: 30)

        let origin = ToastPanelController.contentOrigin(
            size: size,
            anchor: anchor,
            visible: screen,
            placement: .anchored
        )

        XCTAssertEqual(origin.x, 450, accuracy: 0.5)
        XCTAssertEqual(origin.y, anchorCard.minY - PopupMetrics.toastAnchorGap - size.height, accuracy: 0.5)
    }

    func testAnchoredClearsAvoidanceRectAbove() {
        let inset = PopupMetrics.popupShadowInset
        let anchorCard = CGRect(x: 400, y: 300, width: 200, height: 40)
        let subBarCard = CGRect(x: 410, y: 346, width: 180, height: 36)
        let anchor = anchorCard.insetBy(dx: -inset, dy: -inset)
        let subBar = subBarCard.insetBy(dx: -inset, dy: -inset)
        let size = CGSize(width: 100, height: 30)

        let origin = ToastPanelController.contentOrigin(
            size: size,
            anchor: anchor,
            visible: screen,
            placement: .anchored,
            avoidanceRects: [subBar]
        )

        XCTAssertEqual(origin.y, subBarCard.maxY + PopupMetrics.toastAnchorGap, accuracy: 0.5)
    }

    func testShowWithAnchorFrameDefaultsToOverlayAndWithoutFallsBackToCursor() {
        let cursor = CGPoint(x: 150, y: 200)
        let controller = ToastPanelController(cursorLocation: { cursor })
        let anchor = CGRect(x: 500, y: 400, width: 200, height: 60)

        controller.show(StatusFeedback(message: "Copied", style: .success), anchorFrame: anchor)
        XCTAssertEqual(controller.currentPlacement, .overlay)

        controller.hide()
        controller.show(StatusFeedback(message: "Background", style: .info))
        XCTAssertEqual(controller.currentPlacement, .nearCursor(cursor))
    }

    func testLoadingSwapToPreservesOverlayPlacement() {
        let controller = ToastPanelController(cursorLocation: { CGPoint(x: 100, y: 100) })
        let anchor = CGRect(x: 500, y: 400, width: 200, height: 60)

        controller.showLoading(message: "Working…", anchorFrame: anchor)
        XCTAssertEqual(controller.currentPlacement, .overlay)

        controller.swapTo(StatusFeedback(message: "Done", style: .success))
        XCTAssertEqual(controller.currentPlacement, .overlay)
    }
}
