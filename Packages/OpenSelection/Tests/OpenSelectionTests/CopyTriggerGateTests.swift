import XCTest
import CoreGraphics
import OpenSelectionDiagnostics
@testable import OpenSelection

final class CopyTriggerGateTests: XCTestCase {
    private let selfPID: pid_t = 100
    private let frontmost: pid_t = 200
    private let display = CGRect(x: 0, y: 0, width: 1470, height: 956)

    func testExplicitCopyIsNotBlockedByARecordingSystemPanel() {
        let point = CGPoint(x: 500, y: 400)
        let windows = [OnScreenWindowInfo(ownerPID: 999, ownerBundleID: "com.apple.controlcenter", layer: 25,
                                          frame: CGRect(x: 450, y: 350, width: 200, height: 100))]
        XCTAssertTrue(CopyTriggerGate.isForeignOverlay(windows: windows, at: point, frontmostPID: frontmost,
                                                      selfPID: selfPID, displayBounds: display))
        XCTAssertFalse(CopyTriggerGate.isForeignOverlay(windows: windows, at: point, frontmostPID: frontmost,
                                                       selfPID: selfPID, displayBounds: display, intent: .explicitUserCopy))
    }

    func testExplicitCopyStillRefusesAnActiveCapturePicker() {
        let windows = [OnScreenWindowInfo(ownerPID: 999, ownerBundleID: "com.Snipaste", layer: 100, frame: display)]
        XCTAssertTrue(CopyTriggerGate.isForeignOverlay(windows: windows, at: CGPoint(x: 500, y: 400),
                                                      frontmostPID: frontmost, selfPID: selfPID,
                                                      displayBounds: display, intent: .explicitUserCopy))
    }

    /// A foreign capture tool's full-screen picker (elevated, display-covering) owns the key window
    /// and would swallow the synthetic ⌘C, so the copy must be suppressed.
    func testForeignFullScreenElevatedOverlaySuppresses() {
        let windows = [
            OnScreenWindowInfo(ownerPID: 999, ownerBundleID: "com.macshot.app", layer: 257, frame: display),
            OnScreenWindowInfo(ownerPID: frontmost, ownerBundleID: "com.apple.Safari", layer: 0, frame: display)
        ]
        XCTAssertTrue(CopyTriggerGate.isForeignOverlay(
            windows: windows, at: CGPoint(x: 500, y: 400),
            frontmostPID: frontmost, selfPID: selfPID, displayBounds: display))
    }

    /// Regression: a *normal* (layer 0) window owned by another process — an Electron helper window
    /// (VS Code), a background app, or a stale window-list entry — sits below the frontmost app's key
    /// window and can never receive the synthetic ⌘C. Treating it as an overlay suppressed every
    /// copy-based read whose mouse point happened to overlap it.
    func testForeignFullScreenNormalWindowDoesNotSuppress() {
        let windows = [
            OnScreenWindowInfo(ownerPID: 999, layer: 0, frame: display),
            OnScreenWindowInfo(ownerPID: frontmost, layer: 0, frame: display)
        ]
        XCTAssertFalse(CopyTriggerGate.isForeignOverlay(
            windows: windows, at: CGPoint(x: 500, y: 400),
            frontmostPID: frontmost, selfPID: selfPID, displayBounds: display))
    }

    /// Regression (NotchNook): a notch/HUD app's elevated panel covers only a strip of the screen and
    /// never owns the key window. It used to be mistaken for a capture overlay, dropping the selection
    /// whenever the cursor landed under the notch region.
    func testForeignPartialElevatedPanelDoesNotSuppress() {
        let windows = [
            OnScreenWindowInfo(ownerPID: 999, layer: 25, frame: CGRect(x: 0, y: 707, width: 1470, height: 250)),
            OnScreenWindowInfo(ownerPID: frontmost, layer: 0, frame: display)
        ]
        XCTAssertFalse(CopyTriggerGate.isForeignOverlay(
            windows: windows, at: CGPoint(x: 570, y: 734),
            frontmostPID: frontmost, selfPID: selfPID, displayBounds: display))
    }

    func testFrontmostOwnsTopWindowAllows() {
        let windows = [
            OnScreenWindowInfo(ownerPID: frontmost, layer: 0, frame: display)
        ]
        XCTAssertFalse(CopyTriggerGate.isForeignOverlay(
            windows: windows, at: CGPoint(x: 500, y: 400),
            frontmostPID: frontmost, selfPID: selfPID, displayBounds: display))
    }

    /// Our own popup sits above the frontmost app while visible; it must never count as foreign.
    func testOwnPopupIsNotForeign() {
        let windows = [
            OnScreenWindowInfo(ownerPID: selfPID, layer: 101, frame: display),
            OnScreenWindowInfo(ownerPID: frontmost, layer: 0, frame: display)
        ]
        XCTAssertFalse(CopyTriggerGate.isForeignOverlay(
            windows: windows, at: CGPoint(x: 500, y: 400),
            frontmostPID: frontmost, selfPID: selfPID, displayBounds: display))
    }

    /// CleanShot X activates itself while its picker is up, so `ownerPID == frontmostPID`; the
    /// overlay is recognised structurally as an elevated, display-covering window.
    func testFrontmostFullScreenElevatedWindowIsOverlay() {
        let overlay = OnScreenWindowInfo(ownerPID: frontmost, ownerBundleID: "com.cleanshot.app", layer: 103, frame: display)
        XCTAssertTrue(CopyTriggerGate.isForeignOverlay(
            windows: [overlay], at: CGPoint(x: 700, y: 400),
            frontmostPID: frontmost, selfPID: selfPID, displayBounds: display))
    }

    /// Normal applications (Ghostty, Chrome, Safari, etc.) in fullscreen (layer 500) belong
    /// to the frontmost application and are not capture overlays, so synthetic copy is allowed.
    func testFrontmostFullScreenElevatedNormalAppIsNotOverlay() {
        let window = OnScreenWindowInfo(ownerPID: frontmost, ownerBundleID: "com.mitchellh.ghostty", layer: 500, frame: display)
        XCTAssertFalse(CopyTriggerGate.isForeignOverlay(
            windows: [window], at: CGPoint(x: 700, y: 400),
            frontmostPID: frontmost, selfPID: selfPID, displayBounds: display))
    }

    /// Background utilities (Mac Mouse Fix, HazeOver, etc.) keep display-covering tracking or
    /// dimmer windows on screen (often at layer >= 1000). They never own key window and must
    /// not suppress copy in the frontmost app underneath. This case is excluded by `canOwnKeyWindow`
    /// (layer >= 1000 guard) and also by the inverted catch-all (not a known capture tool).
    func testUtilityOverlayWindowDoesNotSuppress() {
        let windows = [
            OnScreenWindowInfo(ownerPID: 999, ownerBundleID: "com.nuebling.mac-mouse-fix.helper", layer: 2147483628, frame: display),
            OnScreenWindowInfo(ownerPID: frontmost, ownerBundleID: "com.mitchellh.ghostty", layer: 0, frame: display)
        ]
        XCTAssertFalse(CopyTriggerGate.isForeignOverlay(
            windows: windows, at: CGPoint(x: 500, y: 400),
            frontmostPID: frontmost, selfPID: selfPID, displayBounds: display))
    }

    /// Regression: any non-allowlisted utility app (BetterTouchTool, Rectangle, Bartender, OBS, etc.)
    /// that keeps an elevated, display-covering window at a normal layer (< 1000) must NOT suppress
    /// the copy. The earlier catch-all treated every such window as a capture overlay, silently
    /// breaking the popup for any user with a non-allowlisted utility running. The inverted logic
    /// only suppresses for known capture tools, so unknown apps fail open.
    func testUnknownUtilityElevatedFullScreenDoesNotSuppress() {
        let windows = [
            OnScreenWindowInfo(ownerPID: 999, ownerBundleID: "com.hegenberg.BetterTouchTool", layer: 25, frame: display),
            OnScreenWindowInfo(ownerPID: frontmost, ownerBundleID: "com.mitchellh.ghostty", layer: 0, frame: display)
        ]
        XCTAssertFalse(CopyTriggerGate.isForeignOverlay(
            windows: windows, at: CGPoint(x: 500, y: 400),
            frontmostPID: frontmost, selfPID: selfPID, displayBounds: display))
    }

    /// Regression (#104): on macOS 26 with the Dock visible, the Dock owns a full-screen layer-20
    /// window that covers the display. It never owns an app's key window, so it must not be mistaken
    /// for a capture overlay — doing so stripped the copy fallback and killed every selection in
    /// apps that can only be read via copy.
    func testDockFullScreenChromeDoesNotSuppress() {
        let windows = [
            OnScreenWindowInfo(ownerPID: 999, ownerBundleID: "com.apple.dock", layer: 20, frame: display),
            OnScreenWindowInfo(ownerPID: frontmost, ownerBundleID: "com.apple.Safari", layer: 0, frame: display)
        ]
        XCTAssertFalse(CopyTriggerGate.isForeignOverlay(
            windows: windows, at: CGPoint(x: 500, y: 400),
            frontmostPID: frontmost, selfPID: selfPID, displayBounds: display))
    }

    /// Regression (#220): macOS 26/27 can leave the system screenshot UI's layer-24 full-screen
    /// backdrop on screen after a capture finishes. The leftover is inert — the process is idle and
    /// the window never owns the key window — so it must not suppress copy for the rest of the session.
    func testStaleSystemCaptureBackdropDoesNotSuppress() {
        let windows = [
            OnScreenWindowInfo(ownerPID: 999, ownerBundleID: "com.apple.screencaptureui", layer: 24, frame: display),
            OnScreenWindowInfo(ownerPID: frontmost, ownerBundleID: "com.apple.Safari", layer: 0, frame: display)
        ]
        XCTAssertFalse(CopyTriggerGate.isForeignOverlay(
            windows: windows, at: CGPoint(x: 500, y: 400),
            frontmostPID: frontmost, selfPID: selfPID, displayBounds: display))
    }

    /// While the system screenshot UI is live, the same process owns an extreme-layer picker/toolbar
    /// alongside the backdrop. The backdrop can swallow the synthetic ⌘C then, so it still suppresses.
    func testLiveSystemCaptureBackdropStillSuppresses() {
        let windows = [
            OnScreenWindowInfo(ownerPID: 999, ownerBundleID: "com.apple.screencaptureui", layer: 24, frame: display),
            OnScreenWindowInfo(ownerPID: 999, ownerBundleID: "com.apple.screencaptureui", layer: 1499,
                               frame: CGRect(x: 335, y: 0, width: 800, height: 90)),
            OnScreenWindowInfo(ownerPID: frontmost, ownerBundleID: "com.apple.Safari", layer: 0, frame: display)
        ]
        XCTAssertTrue(CopyTriggerGate.isForeignOverlay(
            windows: windows, at: CGPoint(x: 500, y: 400),
            frontmostPID: frontmost, selfPID: selfPID, displayBounds: display))
    }

    /// An unrelated utility's extreme-layer window must not make a stale system capture backdrop
    /// look like a live session; only a companion owned by the same process counts.
    func testStaleSystemCaptureBackdropWithUnrelatedHighLayerWindowDoesNotSuppress() {
        let windows = [
            OnScreenWindowInfo(ownerPID: 999, ownerBundleID: "com.apple.screencaptureui", layer: 24, frame: display),
            OnScreenWindowInfo(ownerPID: 888, ownerBundleID: "com.hegenberg.BetterTouchTool", layer: 1500, frame: display),
            OnScreenWindowInfo(ownerPID: frontmost, ownerBundleID: "com.apple.Safari", layer: 0, frame: display)
        ]
        XCTAssertFalse(CopyTriggerGate.isForeignOverlay(
            windows: windows, at: CGPoint(x: 500, y: 400),
            frontmostPID: frontmost, selfPID: selfPID, displayBounds: display))
    }

    /// A lingering `screencaptureui` can become frontmost; the stale check must run before the
    /// frontmost capture branch, which would otherwise suppress on the backdrop alone.
    func testStaleSystemCaptureBackdropWhileFrontmostDoesNotSuppress() {
        let windows = [
            OnScreenWindowInfo(ownerPID: 999, ownerBundleID: "com.apple.screencaptureui", layer: 24, frame: display)
        ]
        XCTAssertFalse(CopyTriggerGate.isForeignOverlay(
            windows: windows, at: CGPoint(x: 500, y: 400),
            frontmostPID: 999, selfPID: selfPID, displayBounds: display))
    }

    func testLiveSystemCaptureBackdropWhileFrontmostStillSuppresses() {
        let windows = [
            OnScreenWindowInfo(ownerPID: 999, ownerBundleID: "com.apple.screencaptureui", layer: 24, frame: display),
            OnScreenWindowInfo(ownerPID: 999, ownerBundleID: "com.apple.screencaptureui", layer: 1499,
                               frame: CGRect(x: 335, y: 866, width: 800, height: 90))
        ]
        XCTAssertTrue(CopyTriggerGate.isForeignOverlay(
            windows: windows, at: CGPoint(x: 500, y: 400),
            frontmostPID: 999, selfPID: selfPID, displayBounds: display))
    }

    /// An invisible same-process helper is not evidence of a live picker.
    func testInvisibleSystemCaptureCompanionDoesNotCount() {
        let windows = [
            OnScreenWindowInfo(ownerPID: 999, ownerBundleID: "com.apple.screencaptureui", layer: 24, frame: display),
            OnScreenWindowInfo(ownerPID: 999, ownerBundleID: "com.apple.screencaptureui", layer: 1499,
                               frame: CGRect(x: 335, y: 866, width: 800, height: 90), alpha: 0.0),
            OnScreenWindowInfo(ownerPID: frontmost, ownerBundleID: "com.apple.Safari", layer: 0, frame: display)
        ]
        XCTAssertFalse(CopyTriggerGate.isForeignOverlay(
            windows: windows, at: CGPoint(x: 500, y: 400),
            frontmostPID: frontmost, selfPID: selfPID, displayBounds: display))
    }

    /// The companion must be at an extreme layer; a sub-1000 helper cannot stand in for the picker.
    func testSubExtremeSystemCaptureCompanionDoesNotCount() {
        let windows = [
            OnScreenWindowInfo(ownerPID: 999, ownerBundleID: "com.apple.screencaptureui", layer: 24, frame: display),
            OnScreenWindowInfo(ownerPID: 999, ownerBundleID: "com.apple.screencaptureui", layer: 999,
                               frame: CGRect(x: 335, y: 866, width: 800, height: 90)),
            OnScreenWindowInfo(ownerPID: frontmost, ownerBundleID: "com.apple.Safari", layer: 0, frame: display)
        ]
        XCTAssertFalse(CopyTriggerGate.isForeignOverlay(
            windows: windows, at: CGPoint(x: 500, y: 400),
            frontmostPID: frontmost, selfPID: selfPID, displayBounds: display))
    }

    /// The stale check applies to explicit copies too: the leftover cannot swallow the synthetic ⌘C.
    func testStaleSystemCaptureBackdropDoesNotBlockExplicitCopy() {
        let windows = [
            OnScreenWindowInfo(ownerPID: 999, ownerBundleID: "com.apple.screencaptureui", layer: 24, frame: display),
            OnScreenWindowInfo(ownerPID: frontmost, ownerBundleID: "com.apple.Safari", layer: 0, frame: display)
        ]
        XCTAssertFalse(CopyTriggerGate.isForeignOverlay(
            windows: windows, at: CGPoint(x: 500, y: 400),
            frontmostPID: frontmost, selfPID: selfPID, displayBounds: display, intent: .explicitUserCopy))
    }

    func testLiveSystemCaptureBackdropStillBlocksExplicitCopy() {
        let windows = [
            OnScreenWindowInfo(ownerPID: 999, ownerBundleID: "com.apple.screencaptureui", layer: 24, frame: display),
            OnScreenWindowInfo(ownerPID: 999, ownerBundleID: "com.apple.screencaptureui", layer: 1499,
                               frame: CGRect(x: 335, y: 866, width: 800, height: 90)),
            OnScreenWindowInfo(ownerPID: frontmost, ownerBundleID: "com.apple.Safari", layer: 0, frame: display)
        ]
        XCTAssertTrue(CopyTriggerGate.isForeignOverlay(
            windows: windows, at: CGPoint(x: 500, y: 400),
            frontmostPID: frontmost, selfPID: selfPID, displayBounds: display, intent: .explicitUserCopy))
    }

    /// The stale check only runs for IDs that the capture branches recognise; the subset is
    /// load-bearing and must not drift.
    func testSystemCaptureIDsAreRecognisedAsScreenCaptureTools() {
        XCTAssertTrue(CopyTriggerGate.systemCaptureBundleIDs.isSubset(of: CopyTriggerGate.screenCaptureBundleIDs))
    }

    /// The window server owns the menu bar (and other chrome) with no owning application; a
    /// display-covering window server window is not an app overlay either.
    func testWindowServerChromeDoesNotSuppress() {
        let windows = [
            OnScreenWindowInfo(ownerPID: 1, ownerBundleID: nil, layer: 24, frame: display),
            OnScreenWindowInfo(ownerPID: frontmost, ownerBundleID: "com.apple.Safari", layer: 0, frame: display)
        ]
        XCTAssertFalse(CopyTriggerGate.isForeignOverlay(
            windows: windows, at: CGPoint(x: 500, y: 400),
            frontmostPID: frontmost, selfPID: selfPID, displayBounds: display))
    }

    /// Regression: Control Center keeps an invisible (alpha 0) full-height helper window on screen
    /// at layer 22 covering the right of the display. It is not visible, not interactive, and can
    /// never swallow the synthetic ⌘C, so treating it as an overlay stripped every copy-based read
    /// whose point landed on the right half of the screen (e.g. text inputs in a browser).
    func testInvisibleControlCenterHelperDoesNotSuppress() {
        let windows = [
            OnScreenWindowInfo(ownerPID: 999, ownerBundleID: "com.apple.controlcenter", layer: 22,
                               frame: CGRect(x: 990, y: -11, width: 656, height: 967), alpha: 0.0),
            OnScreenWindowInfo(ownerPID: frontmost, ownerBundleID: "com.apple.Safari", layer: 0, frame: display)
        ]
        XCTAssertFalse(CopyTriggerGate.isForeignOverlay(
            windows: windows, at: CGPoint(x: 1200, y: 400),
            frontmostPID: frontmost, selfPID: selfPID, displayBounds: display))
    }

    /// A System UI *panel* (Control Center's open panel, a notification banner) can swallow the
    /// copy even though it does not cover the display, so it still suppresses.
    func testVisibleSystemUIPanelSuppresses() {
        let windows = [
            OnScreenWindowInfo(ownerPID: 999, ownerBundleID: "com.apple.controlcenter", layer: 25,
                               frame: CGRect(x: 1050, y: 500, width: 380, height: 440)),
            OnScreenWindowInfo(ownerPID: frontmost, ownerBundleID: "com.apple.Safari", layer: 0, frame: display)
        ]
        XCTAssertTrue(CopyTriggerGate.isForeignOverlay(
            windows: windows, at: CGPoint(x: 1200, y: 700),
            frontmostPID: frontmost, selfPID: selfPID, displayBounds: display))
    }

    /// Regression: Notification Center's display-covering layer-21 backdrop is a transparent
    /// click-catcher, not a panel. Treating it as an overlay suppressed every copy on screen for as
    /// long as a notification was showing, so a selection far from the banner was dropped.
    func testSystemUIDisplayCoveringBackdropDoesNotSuppress() {
        let windows = [
            OnScreenWindowInfo(ownerPID: 999, ownerBundleID: "com.apple.notificationcenterui", layer: 21, frame: display),
            OnScreenWindowInfo(ownerPID: frontmost, ownerBundleID: "com.apple.Safari", layer: 0, frame: display)
        ]
        XCTAssertFalse(CopyTriggerGate.isForeignOverlay(
            windows: windows, at: CGPoint(x: 570, y: 57),
            frontmostPID: frontmost, selfPID: selfPID, displayBounds: display))
    }

    /// A normal document window (layer 0) covering the display is not an overlay.
    func testFrontmostFullScreenNormalWindowIsNotOverlay() {
        let window = OnScreenWindowInfo(ownerPID: frontmost, layer: 0, frame: display)
        XCTAssertFalse(CopyTriggerGate.isForeignOverlay(
            windows: [window], at: CGPoint(x: 700, y: 400),
            frontmostPID: frontmost, selfPID: selfPID, displayBounds: display))
    }

    /// An elevated but small window (a menu or popover) is not an overlay.
    func testFrontmostSmallElevatedWindowIsNotOverlay() {
        let menu = OnScreenWindowInfo(ownerPID: frontmost, layer: 101, frame: CGRect(x: 400, y: 700, width: 280, height: 240))
        XCTAssertFalse(CopyTriggerGate.isForeignOverlay(
            windows: [menu], at: CGPoint(x: 500, y: 800),
            frontmostPID: frontmost, selfPID: selfPID, displayBounds: display))
    }

    func testUnknownInputsFailOpen() {
        let window = OnScreenWindowInfo(ownerPID: 999, layer: 257, frame: CGRect(x: 0, y: 0, width: 100, height: 100))
        XCTAssertFalse(CopyTriggerGate.isForeignOverlay(
            windows: [window], at: CGPoint(x: 500, y: 500),
            frontmostPID: frontmost, selfPID: selfPID, displayBounds: display),
            "no window under the point must not suppress")
        XCTAssertFalse(CopyTriggerGate.isForeignOverlay(
            windows: [window], at: CGPoint(x: 50, y: 50),
            frontmostPID: nil, selfPID: selfPID, displayBounds: display),
            "unknown frontmost app must not suppress")
        XCTAssertFalse(CopyTriggerGate.isForeignOverlay(
            windows: [], at: CGPoint(x: 50, y: 50),
            frontmostPID: frontmost, selfPID: selfPID, displayBounds: display),
            "no windows must not suppress")
        XCTAssertFalse(CopyTriggerGate.isForeignOverlay(
            windows: [OnScreenWindowInfo(ownerPID: 999, layer: 257, frame: display)],
            at: CGPoint(x: 50, y: 50), frontmostPID: frontmost, selfPID: selfPID, displayBounds: nil),
            "unknown display must not suppress")
    }

    func testOverlaySuppressionDiagnosticIncludesOwnerBundleIDAndLayer() throws {
        let sink = RingBufferSink(capacity: 16, minimumLevel: .debug)
        let top = OnScreenWindowInfo(ownerPID: 999, ownerBundleID: "com.macshot.app", layer: 257, frame: display)

        CopyTriggerGate.logOverlayDecision(
            suppressed: true,
            top: top,
            windows: [top],
            frontmostPID: frontmost,
            selfPID: selfPID,
            diagnostics: sink
        )

        let event = try XCTUnwrap(sink.snapshot().first)
        XCTAssertEqual(event.level, .info)
        XCTAssertEqual(event.category, .gate)
        XCTAssertEqual(event.message, "copy gate suppressed by foreign overlay")
        XCTAssertEqual(event.fields["ownerBundleID"], .privateToken("com.macshot.app"))
        XCTAssertEqual(event.fields["topPID"], .int(999))
        XCTAssertEqual(event.fields["topLayer"], .int(257))
    }

    func testStaleCaptureBackdropDiagnosticIncludesOwnerBundleID() throws {
        let sink = RingBufferSink(capacity: 16, minimumLevel: .debug)
        let top = OnScreenWindowInfo(ownerPID: 888, ownerBundleID: "com.apple.screencaptureui", layer: 24, frame: display)

        CopyTriggerGate.logOverlayDecision(
            suppressed: false,
            top: top,
            windows: [top],
            frontmostPID: frontmost,
            selfPID: selfPID,
            diagnostics: sink
        )

        let event = try XCTUnwrap(sink.snapshot().first)
        XCTAssertEqual(event.level, .debug)
        XCTAssertEqual(event.category, .gate)
        XCTAssertEqual(event.message, "copy gate ignored stale system capture backdrop")
        XCTAssertEqual(event.fields["ownerBundleID"], .privateToken("com.apple.screencaptureui"))
        XCTAssertEqual(event.fields["topPID"], .int(888))
        XCTAssertEqual(event.fields["topLayer"], .int(24))
    }
}
