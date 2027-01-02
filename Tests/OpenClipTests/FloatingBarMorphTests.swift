import AppKit
import SwiftUI
import XCTest
@testable import Core
@testable import OpenClip

@MainActor
private final class FakeMorphHost {
    var frame: NSRect
    var screenFrame: NSRect?
    var fittingSize: CGSize?
    var pointerX: CGFloat?
    var appliedFrames: [(frame: NSRect, display: Bool)] = []
    var settleCount = 0
    /// Simulates a backing store that rounds `origin.x` on every `setFrame` call.
    var roundsOriginX = false

    init(
        frame: NSRect = NSRect(x: 300, y: 200, width: 200, height: 80),
        screenFrame: NSRect? = NSRect(x: 0, y: 0, width: 1000, height: 800),
        fittingSize: CGSize? = nil,
        pointerX: CGFloat? = nil
    ) {
        self.frame = frame
        self.screenFrame = screenFrame
        self.fittingSize = fittingSize
        self.pointerX = pointerX
    }

    func makeHost() -> FloatingBarMorphHost {
        FloatingBarMorphHost(
            currentFrame: { [weak self] in self?.frame ?? .zero },
            screenFrame: { [weak self] in self?.screenFrame },
            applyFrame: { [weak self] proposed, display in
                guard let self else { return }
                var next = proposed
                if self.roundsOriginX {
                    next.origin.x = next.origin.x.rounded(.down)
                }
                self.frame = next
                self.appliedFrames.append((next, display))
            },
            measureFittingSize: { [weak self] in self?.fittingSize },
            currentPointerX: { [weak self] in self?.pointerX },
            onDidSettle: { [weak self] in self?.settleCount += 1 }
        )
    }
}

@MainActor
private final class ManualMorphClock {
    struct Entry {
        let id: Int
        var isCancelled = false
        let duration: Duration?
        let action: @MainActor () -> Void
    }

    private var nextID = 0
    private(set) var nextTurnQueue: [Entry] = []
    private(set) var delayedQueue: [Entry] = []

    var pendingNextTurnCount: Int { nextTurnQueue.filter { !$0.isCancelled }.count }
    var pendingDelayedCount: Int { delayedQueue.filter { !$0.isCancelled }.count }
    var totalScheduledDelayedCount: Int { delayedQueue.count }

    func makeClock() -> FloatingBarMorphClock {
        FloatingBarMorphClock(
            nextTurn: { [weak self] action in
                guard let self else { return FloatingBarMorphCancellable {} }
                let id = self.nextID
                self.nextID += 1
                self.nextTurnQueue.append(Entry(id: id, duration: nil, action: action))
                return FloatingBarMorphCancellable { [weak self] in
                    self?.cancelNextTurn(id: id)
                }
            },
            after: { [weak self] duration, action in
                guard let self else { return FloatingBarMorphCancellable {} }
                let id = self.nextID
                self.nextID += 1
                self.delayedQueue.append(Entry(id: id, duration: duration, action: action))
                return FloatingBarMorphCancellable { [weak self] in
                    self?.cancelDelayed(id: id)
                }
            }
        )
    }

    private func cancelNextTurn(id: Int) {
        if let idx = nextTurnQueue.firstIndex(where: { $0.id == id }) {
            nextTurnQueue[idx].isCancelled = true
        }
    }

    private func cancelDelayed(id: Int) {
        if let idx = delayedQueue.firstIndex(where: { $0.id == id }) {
            delayedQueue[idx].isCancelled = true
        }
    }

    func flushNextTurns() {
        let snapshot = nextTurnQueue
        nextTurnQueue.removeAll()
        for entry in snapshot where !entry.isCancelled {
            entry.action()
        }
    }

    func flushDelayed() {
        let snapshot = delayedQueue
        delayedQueue.removeAll()
        for entry in snapshot where !entry.isCancelled {
            entry.action()
        }
    }

    /// Runs every queued callback even if cancelled, to verify generation guards independently.
    func forceFireAllIgnoringCancellation() {
        let turns = nextTurnQueue
        nextTurnQueue.removeAll()
        for entry in turns { entry.action() }
        let delayed = delayedQueue
        delayedQueue.removeAll()
        for entry in delayed { entry.action() }
    }
}

@MainActor
private final class MorphIntegrationPanel: PopupPanel {
    var simulatedActiveSpace = false
    var reportedVisible = true
    var reportedKey = false
    override var isOnActiveSpace: Bool { simulatedActiveSpace }
    override var isVisible: Bool { reportedVisible }
    override var isKeyWindow: Bool { reportedKey }
    override func orderOut(_ sender: Any?) {}
    override func orderFront(_ sender: Any?) {}
}

@MainActor
private final class MorphIntegrationSubBarPanel: SubBarPanel {
    var simulatedActiveSpace = false
    var reportedVisible = true
    var reportedKey = false
    override var isOnActiveSpace: Bool { simulatedActiveSpace }
    override var isVisible: Bool { reportedVisible }
    override var isKeyWindow: Bool { reportedKey }
    override func orderOut(_ sender: Any?) {}
    override func orderFront(_ sender: Any?) {}
}

@MainActor
final class FloatingBarMorphTests: XCTestCase {
    override func setUp() {
        super.setUp()
        TestIsolation.reset()
    }

    func testZeroCumulativeDriftAcross100AlternatingCenterTurns() {
        let fakeHost = FakeMorphHost(frame: NSRect(x: 400, y: 200, width: 201, height: 80))
        fakeHost.roundsOriginX = true
        let initialMidX = fakeHost.frame.midX
        let clock = ManualMorphClock()
        let morph = FloatingBarMorph(
            host: fakeHost.makeHost(),
            clock: clock.makeClock(),
            reduceMotion: { false },
            shadowInset: 28,
            screenPadding: 8,
            initialAnchor: .center
        )

        for i in 0..<100 {
            let width: CGFloat = (i % 2 == 0) ? 202 : 201
            morph.paginate(to: .panel(width), anchor: .center) {}
            clock.flushNextTurns()
            clock.flushDelayed()
        }

        XCTAssertEqual(fakeHost.frame.width, 201, accuracy: 0.001)
        XCTAssertEqual(fakeHost.frame.midX, initialMidX, accuracy: 0.001)
        XCTAssertEqual(fakeHost.frame.origin.x, 400, accuracy: 0.001)
    }

    func testScreenEdgeHeadroomClampingForLeftRightAndCenter() {
        let screen = NSRect(x: 0, y: 0, width: 800, height: 600)
        let padding: CGFloat = 8

        let leftFrame = NSRect(x: 600, y: 200, width: 100, height: 80)
        XCTAssertEqual(
            FloatingBarMorph.maxAnchoredWidth(for: leftFrame, anchor: .left, in: screen, padding: padding),
            192,
            accuracy: 0.001
        )

        let rightFrame = NSRect(x: 200, y: 200, width: 100, height: 80)
        XCTAssertEqual(
            FloatingBarMorph.maxAnchoredWidth(for: rightFrame, anchor: .right, in: screen, padding: padding),
            292,
            accuracy: 0.001
        )

        let centerFrame = NSRect(x: 100, y: 200, width: 100, height: 80) // midX = 150, left headroom = 142
        XCTAssertEqual(
            FloatingBarMorph.maxAnchoredWidth(for: centerFrame, anchor: .center, in: screen, padding: padding),
            284,
            accuracy: 0.001
        )

        // Grow with .left near right edge shifts minimally to fit the full 500pt target inside [8, 792]
        // instead of clipping inside the 192pt anchor headroom during the morph.
        let fakeHost = FakeMorphHost(frame: leftFrame, screenFrame: screen)
        let clock = ManualMorphClock()
        let morph = FloatingBarMorph(
            host: fakeHost.makeHost(),
            clock: clock.makeClock(),
            reduceMotion: { false },
            shadowInset: 28,
            screenPadding: padding
        )
        var committed = false
        morph.paginate(to: .panel(500), anchor: .left) { committed = true }
        XCTAssertFalse(committed)
        XCTAssertEqual(fakeHost.frame.origin.x, 292, accuracy: 0.001)
        XCTAssertEqual(fakeHost.frame.width, 500, accuracy: 0.001)
        XCTAssertEqual(fakeHost.frame.maxX, 792, accuracy: 0.001)
        clock.flushNextTurns()
        XCTAssertTrue(committed)

        // Subsequent settle keeps the bar at its screen-clamped position instead of snapping off-screen.
        let nearEdgeCenterFrame = NSRect(x: 760, y: 200, width: 200, height: 80)
        let wideScreen = NSRect(x: 0, y: 0, width: 1000, height: 600)
        let centerHost = FakeMorphHost(frame: nearEdgeCenterFrame, screenFrame: wideScreen)
        let centerClock = ManualMorphClock()
        let centerMorph = FloatingBarMorph(
            host: centerHost.makeHost(),
            clock: centerClock.makeClock(),
            reduceMotion: { false },
            shadowInset: 28,
            screenPadding: padding
        )
        centerMorph.paginate(to: .panel(600), anchor: .center) {}
        XCTAssertEqual(centerHost.frame.width, 600, accuracy: 0.001)
        XCTAssertEqual(centerHost.frame.maxX, 992, accuracy: 0.001)
        XCTAssertEqual(centerHost.frame.minX, 392, accuracy: 0.001)
        centerClock.flushNextTurns()
        centerMorph.contentDidMeasure(CGSize(width: 600, height: 80))
        centerClock.flushDelayed()
        XCTAssertEqual(centerHost.frame.width, 600, accuracy: 0.001)
        XCTAssertEqual(centerHost.frame.maxX, 992, accuracy: 0.001)

        // constrainFrame clamps width and origin.x within padded screen bounds.
        let proposed = NSRect(x: 600, y: 200, width: 900, height: 80)
        let constrained = morph.constrainFrame(proposed, currentFrame: fakeHost.frame, screenFrame: screen)
        XCTAssertEqual(constrained.width, 784, accuracy: 0.001)
        XCTAssertEqual(constrained.minX, 8, accuracy: 0.001)
        XCTAssertEqual(constrained.maxX, 792, accuracy: 0.001)
    }

    func testGrowPreExpandsPreservesClickableRectDefersCommitAndSettles() {
        let shadowInset: CGFloat = 28
        let initial = NSRect(x: 372, y: 200, width: 256, height: 100) // card = 200, midX = 500
        let fakeHost = FakeMorphHost(frame: initial)
        let clock = ManualMorphClock()
        let morph = FloatingBarMorph(
            host: fakeHost.makeHost(),
            clock: clock.makeClock(),
            reduceMotion: { false },
            shadowInset: shadowInset,
            screenPadding: 8
        )

        var events: [String] = []
        morph.paginate(to: .card(400), anchor: .center) { events.append("commit") }

        // Pre-expanded immediately to 400 + 2*28 = 456, centered at 500.
        XCTAssertTrue(morph.isMorphing)
        XCTAssertEqual(morph.activeLayout, FloatingBarMorphLayout(containerWidth: 456, anchor: .center))
        XCTAssertEqual(fakeHost.frame.width, 456, accuracy: 0.001)
        XCTAssertEqual(fakeHost.frame.midX, 500, accuracy: 0.001)
        XCTAssertEqual(fakeHost.appliedFrames.first?.display, false)
        XCTAssertTrue(events.isEmpty)

        // Clickable rect remains at old 200pt card centered inside 456pt bounds.
        let bounds = NSRect(origin: .zero, size: fakeHost.frame.size)
        let clickableBeforeCommit = morph.clickableRect(in: bounds)
        XCTAssertEqual(clickableBeforeCommit, NSRect(x: 128, y: 28, width: 200, height: 44))
        XCTAssertFalse(clickableBeforeCommit.contains(CGPoint(x: 60, y: 50))) // transparent margin
        XCTAssertTrue(clickableBeforeCommit.contains(CGPoint(x: 228, y: 50))) // old card center

        clock.flushNextTurns()
        XCTAssertEqual(events, ["commit"])

        // Real page turns out slightly narrower than estimate (420).
        morph.contentDidMeasure(CGSize(width: 420, height: 100))
        XCTAssertEqual(fakeHost.frame.width, 456, accuracy: 0.001) // does not shrink early

        clock.flushDelayed()
        XCTAssertFalse(morph.isMorphing)
        XCTAssertNil(morph.activeLayout)
        XCTAssertEqual(fakeHost.frame.width, 420, accuracy: 0.001)
        XCTAssertEqual(fakeHost.frame.midX, 500, accuracy: 0.001)
        XCTAssertEqual(fakeHost.settleCount, 1)
    }

    func testShrinkCommitsImmediatelyShrinksClickableRectHoldsFrameThenSettles() {
        let shadowInset: CGFloat = 28
        let initial = NSRect(x: 272, y: 200, width: 456, height: 100) // maxX = 728
        let fakeHost = FakeMorphHost(frame: initial)
        let clock = ManualMorphClock()
        let morph = FloatingBarMorph(
            host: fakeHost.makeHost(),
            clock: clock.makeClock(),
            reduceMotion: { false },
            shadowInset: shadowInset,
            screenPadding: 8
        )

        var committed = false
        morph.paginate(to: .card(200), anchor: .right) { committed = true }

        XCTAssertTrue(committed)
        XCTAssertTrue(morph.isMorphing)
        // Outer frame held at 456 during outgoing animation.
        XCTAssertEqual(fakeHost.frame.width, 456, accuracy: 0.001)
        XCTAssertEqual(morph.activeLayout, FloatingBarMorphLayout(containerWidth: 456, anchor: .right))
        // Vacated left margin is immediately click-through.
        let bounds = NSRect(origin: .zero, size: fakeHost.frame.size)
        let clickable = morph.clickableRect(in: bounds)
        XCTAssertEqual(clickable, NSRect(x: 228, y: 28, width: 200, height: 44))
        XCTAssertFalse(clickable.contains(CGPoint(x: 100, y: 50)))
        XCTAssertTrue(clickable.contains(CGPoint(x: 350, y: 50)))

        clock.flushDelayed()
        XCTAssertFalse(morph.isMorphing)
        XCTAssertEqual(fakeHost.frame.width, 256, accuracy: 0.001)
        XCTAssertEqual(fakeHost.frame.maxX, 728, accuracy: 0.001)
        XCTAssertEqual(fakeHost.settleCount, 1)
    }

    func testRapidABCTurnsCancelStaleCommitsAndSettles() {
        let fakeHost = FakeMorphHost(frame: NSRect(x: 400, y: 200, width: 200, height: 80))
        let clock = ManualMorphClock()
        let morph = FloatingBarMorph(
            host: fakeHost.makeHost(),
            clock: clock.makeClock(),
            reduceMotion: { false },
            shadowInset: 28,
            screenPadding: 8
        )

        var log: [String] = []
        // A (200) -> B (grow to 400): commit deferred
        morph.paginate(to: .panel(400), anchor: .center) { log.append("B") }
        XCTAssertEqual(fakeHost.frame.width, 400, accuracy: 0.001)
        XCTAssertEqual(clock.pendingNextTurnCount, 1)
        XCTAssertEqual(clock.pendingDelayedCount, 1)

        // B (400) -> C (shrink to 260) before B commits
        morph.paginate(to: .panel(260), anchor: .center) { log.append("C") }
        XCTAssertEqual(log, ["C"])
        XCTAssertEqual(fakeHost.frame.width, 400, accuracy: 0.001)
        XCTAssertEqual(clock.pendingNextTurnCount, 0)
        XCTAssertEqual(clock.pendingDelayedCount, 1)

        // Even if stale callbacks fire ignoring cancellation, generation guard drops B.
        clock.forceFireAllIgnoringCancellation()
        XCTAssertEqual(log, ["C"])
        XCTAssertEqual(fakeHost.frame.width, 260, accuracy: 0.001)
        XCTAssertEqual(fakeHost.settleCount, 1)
    }

    func testContentDidMeasureUpdatesSettleTargetWithoutEarlyShrink() {
        let fakeHost = FakeMorphHost(frame: NSRect(x: 300, y: 200, width: 400, height: 80))
        let clock = ManualMorphClock()
        let morph = FloatingBarMorph(
            host: fakeHost.makeHost(),
            clock: clock.makeClock(),
            reduceMotion: { false },
            shadowInset: 28,
            screenPadding: 8
        )

        morph.paginate(to: .panel(260), anchor: .left) {}
        XCTAssertEqual(fakeHost.frame.width, 400, accuracy: 0.001)

        // Inline result expands natural width to 340 mid-turn.
        morph.contentDidMeasure(CGSize(width: 340, height: 80))
        XCTAssertEqual(fakeHost.frame.width, 400, accuracy: 0.001)
        XCTAssertEqual(morph.clickableRect(in: NSRect(x: 0, y: 0, width: 400, height: 80)).width, 340 - 56, accuracy: 0.001)

        // Invalid measurements are ignored.
        morph.contentDidMeasure(CGSize(width: CGFloat.nan, height: 80))
        morph.contentDidMeasure(CGSize(width: 0, height: 80))
        morph.contentDidMeasure(CGSize(width: -50, height: 80))

        clock.flushDelayed()
        XCTAssertEqual(fakeHost.frame.width, 340, accuracy: 0.001)
        XCTAssertEqual(fakeHost.frame.origin.x, 300, accuracy: 0.001)
    }

    func testConstrainFrameBlocksPrematureShrinkAndPreservesVerticalGeometry() {
        let fakeHost = FakeMorphHost(frame: NSRect(x: 300, y: 200, width: 250, height: 80))
        let clock = ManualMorphClock()
        let morph = FloatingBarMorph(
            host: fakeHost.makeHost(),
            clock: clock.makeClock(),
            reduceMotion: { false },
            shadowInset: 28,
            screenPadding: 8
        )

        morph.paginate(to: .panel(420), anchor: .left) {}
        let current = fakeHost.frame // (300, 200, 420, 80)

        let incidentalShrink = NSRect(x: 300, y: 245, width: 180, height: 112)
        let constrained = morph.constrainFrame(incidentalShrink, currentFrame: current, screenFrame: fakeHost.screenFrame)
        XCTAssertEqual(constrained.width, 420, accuracy: 0.001)
        XCTAssertEqual(constrained.origin.y, 245, accuracy: 0.001)
        XCTAssertEqual(constrained.height, 112, accuracy: 0.001)

        // First placement (currentFrame.width == 0) passes proposed origin.x through unchanged.
        morph.reset(anchor: .center)
        let first = morph.constrainFrame(
            NSRect(x: 123, y: 456, width: 200, height: 60),
            currentFrame: .zero,
            screenFrame: fakeHost.screenFrame
        )
        XCTAssertEqual(first, NSRect(x: 123, y: 456, width: 200, height: 60))
    }

    func testReduceMotionDegradesToSynchronousCommitWithoutMorphOrMargin() {
        let fakeHost = FakeMorphHost(frame: NSRect(x: 300, y: 200, width: 200, height: 80))
        let clock = ManualMorphClock()
        let morph = FloatingBarMorph(
            host: fakeHost.makeHost(),
            clock: clock.makeClock(),
            reduceMotion: { true },
            shadowInset: 28,
            screenPadding: 8
        )

        var committed = false
        morph.paginate(to: .panel(400), anchor: .center) { committed = true }

        XCTAssertTrue(committed)
        XCTAssertFalse(morph.isMorphing)
        XCTAssertNil(morph.activeLayout)
        XCTAssertTrue(fakeHost.appliedFrames.isEmpty)
        XCTAssertEqual(clock.pendingNextTurnCount, 0)
        XCTAssertEqual(clock.totalScheduledDelayedCount, 0)
        let bounds = NSRect(x: 0, y: 0, width: 200, height: 80)
        XCTAssertEqual(morph.clickableRect(in: bounds), bounds.insetBy(dx: 28, dy: 28))
    }

    func testWidthTargetConversionAndInvalidInputs() {
        let fakeHost = FakeMorphHost(frame: NSRect(x: 300, y: 200, width: 256, height: 100))
        let clock = ManualMorphClock()
        let morph = FloatingBarMorph(
            host: fakeHost.makeHost(),
            clock: clock.makeClock(),
            reduceMotion: { false },
            shadowInset: 28,
            screenPadding: 8
        )

        XCTAssertEqual(WidthTarget.card(200).resolvedWidth(shadowInset: 28), 256)
        XCTAssertEqual(WidthTarget.panel(200).resolvedWidth(shadowInset: 28), 200)
        XCTAssertNil(WidthTarget.measured.resolvedWidth(shadowInset: 28))
        XCTAssertNil(WidthTarget.card(0).resolvedWidth(shadowInset: 28))
        XCTAssertNil(WidthTarget.card(-10).resolvedWidth(shadowInset: 28))
        XCTAssertNil(WidthTarget.card(.nan).resolvedWidth(shadowInset: 28))
        XCTAssertNil(WidthTarget.panel(.infinity).resolvedWidth(shadowInset: 28))

        // .measured, non-positive, and NaN targets commit synchronously with no pre-expand.
        for badTarget in [WidthTarget.measured, .card(0), .card(.nan), .panel(-5)] {
            var committed = false
            morph.paginate(to: badTarget, anchor: .center) { committed = true }
            XCTAssertTrue(committed)
            XCTAssertFalse(morph.isMorphing)
            XCTAssertEqual(clock.pendingNextTurnCount, 0)
            XCTAssertEqual(clock.pendingDelayedCount, 0)
        }

        XCTAssertEqual(FloatingPanelHorizontalAnchor.left.swiftUIAlignment, .leading)
        XCTAssertEqual(FloatingPanelHorizontalAnchor.right.swiftUIAlignment, .trailing)
        XCTAssertEqual(FloatingPanelHorizontalAnchor.center.swiftUIAlignment, .center)
        XCTAssertEqual(FloatingPanelHorizontalAnchor.none.swiftUIAlignment, .center)
    }

    func testResetClearsStateAndCancelsPendingHandles() {
        let fakeHost = FakeMorphHost(frame: NSRect(x: 300, y: 200, width: 200, height: 80))
        let clock = ManualMorphClock()
        let morph = FloatingBarMorph(
            host: fakeHost.makeHost(),
            clock: clock.makeClock(),
            reduceMotion: { false },
            shadowInset: 28,
            screenPadding: 8
        )

        var committed = false
        morph.paginate(to: .panel(400), anchor: .center) { committed = true }
        XCTAssertTrue(morph.isMorphing)
        XCTAssertEqual(clock.pendingNextTurnCount, 1)
        XCTAssertEqual(clock.pendingDelayedCount, 1)

        morph.reset(anchor: .left)
        XCTAssertFalse(morph.isMorphing)
        XCTAssertNil(morph.activeLayout)
        XCTAssertEqual(morph.anchor, .left)
        XCTAssertEqual(clock.pendingNextTurnCount, 0)
        XCTAssertEqual(clock.pendingDelayedCount, 0)

        clock.forceFireAllIgnoringCancellation()
        XCTAssertFalse(committed)
        XCTAssertEqual(fakeHost.settleCount, 0)
    }

    func testPreCommitContentDidMeasureIsIgnoredDuringGrow() {
        let shadowInset: CGFloat = 28
        let initial = NSRect(x: 372, y: 200, width: 256, height: 100) // card = 200
        let fakeHost = FakeMorphHost(frame: initial)
        let clock = ManualMorphClock()
        let morph = FloatingBarMorph(
            host: fakeHost.makeHost(),
            clock: clock.makeClock(),
            reduceMotion: { false },
            shadowInset: shadowInset,
            screenPadding: 8
        )

        var committed = false
        morph.paginate(to: .card(400), anchor: .center) { committed = true }
        XCTAssertFalse(committed)

        // Stale pre-commit report while commitHandle is still pending must be ignored.
        morph.contentDidMeasure(CGSize(width: 220, height: 100))
        let bounds = NSRect(origin: .zero, size: fakeHost.frame.size)
        XCTAssertEqual(morph.clickableRect(in: bounds).width, 200, accuracy: 0.001)

        clock.flushNextTurns()
        XCTAssertTrue(committed)

        // Without any post-commit measurement, settle falls back to pendingTargetWidth (456), not 220.
        clock.flushDelayed()
        XCTAssertEqual(fakeHost.frame.width, 456, accuracy: 0.001)
    }

    func testOverestimatedGrowSameWidthSettlesToLastObservedWidth() {
        let shadowInset: CGFloat = 28
        let initial = NSRect(x: 300, y: 200, width: 300, height: 100)
        let fakeHost = FakeMorphHost(frame: initial)
        let clock = ManualMorphClock()
        let morph = FloatingBarMorph(
            host: fakeHost.makeHost(),
            clock: clock.makeClock(),
            reduceMotion: { false },
            shadowInset: shadowInset,
            screenPadding: 8
        )

        // Simulate initial onAppear measurement matching the outgoing page width.
        morph.contentDidMeasure(CGSize(width: 300, height: 100))

        // Estimate overshoots to 340, so the panel pre-expands.
        morph.paginate(to: .panel(340), anchor: .right) {}
        XCTAssertEqual(fakeHost.frame.width, 340, accuracy: 0.001)
        clock.flushNextTurns()

        // New page has the exact same width (300), so SwiftUI's onChange never fires;
        // measureFittingSize echoes the held activeLayout container width (340).
        fakeHost.fittingSize = CGSize(width: 340, height: 100)
        clock.flushDelayed()

        XCTAssertEqual(fakeHost.frame.width, 300, accuracy: 0.001)
        XCTAssertEqual(fakeHost.frame.maxX, 600, accuracy: 0.001)
    }

    func testMeasuredFittingSizePreservesActiveLayoutWidth() {
        let fakeHost = FakeMorphHost(frame: NSRect(x: 300, y: 200, width: 200, height: 80))
        let clock = ManualMorphClock()
        let morph = FloatingBarMorph(
            host: fakeHost.makeHost(),
            clock: clock.makeClock(),
            reduceMotion: { false },
            shadowInset: 28,
            screenPadding: 8
        )

        XCTAssertEqual(morph.measuredFittingSize(from: CGSize(width: 180, height: 70)), CGSize(width: 180, height: 70))
        morph.paginate(to: .panel(420), anchor: .left) {}
        XCTAssertEqual(morph.measuredFittingSize(from: CGSize(width: 180, height: 70)), CGSize(width: 420, height: 70))
        XCTAssertEqual(morph.measuredFittingSize(from: CGSize(width: 500, height: 70)), CGSize(width: 500, height: 70))
        morph.reset()
        XCTAssertEqual(morph.measuredFittingSize(from: CGSize(width: 180, height: 70)), CGSize(width: 180, height: 70))
    }

    func testEqualWidthTurnCommitsSynchronouslyAndClearsMorphState() {
        let fakeHost = FakeMorphHost(frame: NSRect(x: 300, y: 200, width: 200, height: 80))
        let clock = ManualMorphClock()
        let morph = FloatingBarMorph(
            host: fakeHost.makeHost(),
            clock: clock.makeClock(),
            reduceMotion: { false },
            shadowInset: 28,
            screenPadding: 8
        )

        var committed = false
        morph.paginate(to: .panel(200.4), anchor: .right) { committed = true }
        XCTAssertTrue(committed)
        XCTAssertFalse(morph.isMorphing)
        XCTAssertEqual(morph.anchor, .right)
        XCTAssertTrue(fakeHost.appliedFrames.isEmpty)
        XCTAssertEqual(clock.pendingNextTurnCount, 0)
        XCTAssertEqual(clock.pendingDelayedCount, 0)
    }

    func testPanelAndHostingViewIntegrationAndSpaceRecoveryTransfer() {
        let shadowInset = PopupMetrics.popupShadowInset
        let initialWidth = 200 + 2 * shadowInset
        let panel = MorphIntegrationPanel()
        panel.setFrame(NSRect(x: 300, y: 200, width: initialWidth, height: 100), display: false)
        let hosting = ShadowInsetHostingView(rootView: Color.clear)
        hosting.frame = NSRect(x: 0, y: 0, width: initialWidth, height: 100)

        let controller = PopupWindowController(settingsStore: MemorySettingsStore())
        controller.panel = panel
        panel.widthMorph = controller.widthMorph
        hosting.widthMorph = controller.widthMorph
        panel.contentView = hosting

        let clock = ManualMorphClock()
        let customMorph = FloatingBarMorph(
            host: FloatingBarMorphHost(
                currentFrame: { [weak panel] in panel?.frame ?? .zero },
                screenFrame: { NSRect(x: 0, y: 0, width: 1200, height: 800) },
                applyFrame: { [weak panel] frame, display in panel?.setFrame(frame, display: display) },
                measureFittingSize: { nil }
            ),
            clock: clock.makeClock(),
            reduceMotion: { false },
            shadowInset: shadowInset,
            screenPadding: PopupMetrics.popupPadding
        )
        panel.widthMorph = customMorph
        hosting.widthMorph = customMorph

        panel.horizontalAnchor = .left
        XCTAssertEqual(customMorph.anchor, .left)
        XCTAssertEqual(panel.horizontalAnchor, .left)

        customMorph.paginate(to: .card(400), anchor: .left) {}
        let expandedWidth = 400 + 2 * shadowInset
        hosting.frame = NSRect(x: 0, y: 0, width: expandedWidth, height: 100)
        let clickable = hosting.clickableRect()
        XCTAssertEqual(clickable.minX, shadowInset, accuracy: 0.001)
        XCTAssertEqual(clickable.width, 200, accuracy: 0.001)
        XCTAssertFalse(clickable.contains(CGPoint(x: shadowInset + 250, y: 50))) // transparent expansion margin
        XCTAssertTrue(clickable.contains(CGPoint(x: shadowInset + 100, y: 50)))  // old card area

        // Space recovery transfers `widthMorph` to the replacement popup panel.
        controller.startTestSession(for: SelectionContext(
            text: "probe",
            sourceApp: TargetApp(bundleID: "com.test.source", pid: 99999)
        ))
        let attempt = controller.presentationAttemptID
        let replacement = MorphIntegrationPanel()
        XCTAssertTrue(controller.recoverPopupSpaceIfNeeded(for: attempt, frontmostPID: 99999, makePanel: { replacement }))
        XCTAssertTrue(replacement.widthMorph === customMorph)
        XCTAssertEqual(replacement.horizontalAnchor, .left)
        controller.hide()

        // SubBarPanel forwarding and space recovery transfer.
        let subPanel = MorphIntegrationSubBarPanel()
        subPanel.reportedVisible = false
        let subController = SubBarPanelController(panel: subPanel, tooltipController: TooltipPanelController())
        defer { subController.hide() }
        let subAction = MorphProbeAction(id: "group.morph.child", title: "Child")
        let subGroup = MorphProbeAction(id: "group.morph", title: "Group")
        _ = subController.show(
            for: subGroup,
            parentIndex: 0,
            subActions: [subAction],
            parentButtonScreenFrame: NSRect(x: 200, y: 200, width: 40, height: 30),
            isPinned: false,
            effectiveTheme: "glass",
            effectiveColorScheme: .dark,
            scale: 1,
            context: ActionContext(selection: SelectionContext(text: "probe")),
            presenter: MorphProbePresenter(),
            onResult: { _ in },
            onRunAI: { _ in },
            onRunLoadingAction: { _, _ in },
            onWillPerformAction: { _, _ in true },
            onActionPerformed: { _ in },
            onClickIntent: { .primary }
        )
        subPanel.reportedVisible = true
        subPanel.simulatedActiveSpace = false
        subPanel.horizontalAnchor = .right
        XCTAssertEqual(subController.widthMorph.anchor, .right)
        let subReplacement = MorphIntegrationSubBarPanel()
        XCTAssertTrue(subController.recoverSubBarSpaceIfNeeded(for: subController.spacePresentationID, makePanel: { subReplacement }))
        XCTAssertTrue(subReplacement.widthMorph === subController.widthMorph)
        XCTAssertEqual(subReplacement.horizontalAnchor, .right)
    }

    // MARK: - Fractional Cursor Pinning

    func testCursorPinKeepsSameRelativeSpotUnderPointerAcrossBackAndForthSwipes() {
        let shadowInset: CGFloat = 28
        let initial = NSRect(x: 200, y: 200, width: 500, height: 100) // card [228, 672], w=444
        let pointerX: CGFloat = 240 // near left edge
        let expectedFraction = (pointerX - 228) / 444
        let fakeHost = FakeMorphHost(frame: initial, pointerX: pointerX)
        fakeHost.roundsOriginX = true
        let clock = ManualMorphClock()
        let morph = FloatingBarMorph(
            host: fakeHost.makeHost(),
            clock: clock.makeClock(),
            reduceMotion: { false },
            shadowInset: shadowInset,
            screenPadding: 8
        )

        // Shrink 500 -> 200 (card 144) pinned at pointerX=240.
        morph.paginate(to: .panel(200), anchor: .right, pinUnderCursor: true) {}
        XCTAssertEqual(morph.activeLayout?.anchorFraction ?? -1, expectedFraction, accuracy: 0.0001)

        // clickableRect matches the fractional alignment inside the 500pt held container.
        let bounds = NSRect(x: 0, y: 0, width: 500, height: 100)
        let click = morph.clickableRect(in: bounds)
        let expectedOuterX = (500 - 200) * expectedFraction
        XCTAssertEqual(click.minX, expectedOuterX + shadowInset, accuracy: 0.001)
        XCTAssertEqual(click.width, 144, accuracy: 0.001)

        // Settle keeps pointerX right inside the narrow card.
        morph.contentDidMeasure(CGSize(width: 200, height: 100))
        clock.flushDelayed()
        let narrowCard = fakeHost.frame.insetBy(dx: shadowInset, dy: 0)
        XCTAssertTrue(narrowCard.minX <= pointerX && pointerX <= narrowCard.maxX,
                      "pointer \(pointerX) must remain inside narrow card \(narrowCard)")

        // Repeat 50 back-and-forth cycles with rounding enabled: zero drift.
        for _ in 0..<50 {
            morph.paginate(to: .panel(500), anchor: .center, pinUnderCursor: true) {}
            clock.flushNextTurns()
            morph.contentDidMeasure(CGSize(width: 500, height: 100))
            clock.flushDelayed()

            morph.paginate(to: .panel(200), anchor: .center, pinUnderCursor: true) {}
            morph.contentDidMeasure(CGSize(width: 200, height: 100))
            clock.flushDelayed()
        }
        XCTAssertEqual(fakeHost.frame.minX, (pointerX - expectedFraction * 144 - shadowInset).rounded(.down), accuracy: 1.0)
        XCTAssertEqual(fakeHost.frame.width, 200, accuracy: 0.001)
    }

    func testCursorPinReLatchesWhenPointerMovesAndFallsBackWhenFarAway() {
        let shadowInset: CGFloat = 28
        let initial = NSRect(x: 200, y: 200, width: 500, height: 100) // card [228, 672]
        let fakeHost = FakeMorphHost(frame: initial, pointerX: 240)
        let clock = ManualMorphClock()
        let morph = FloatingBarMorph(
            host: fakeHost.makeHost(),
            clock: clock.makeClock(),
            reduceMotion: { false },
            shadowInset: shadowInset,
            screenPadding: 8
        )

        morph.paginate(to: .panel(200), anchor: .center, pinUnderCursor: true) {}
        morph.contentDidMeasure(CGSize(width: 200, height: 100))
        clock.flushDelayed()
        let leftSideMaxX = fakeHost.frame.maxX

        // Move pointer to the far right side of the current card and grow back to 500.
        fakeHost.pointerX = fakeHost.frame.maxX - 30
        morph.paginate(to: .panel(500), anchor: .center, pinUnderCursor: true) {}
        clock.flushNextTurns()
        morph.contentDidMeasure(CGSize(width: 500, height: 100))
        clock.flushDelayed()
        XCTAssertLessThanOrEqual(fakeHost.frame.maxX, leftSideMaxX + 100, "right-side cursor pin must grow leftward near pointer")

        // Pointer far away (>60pt outside) falls back to normal anchor instead of pinning.
        fakeHost.pointerX = 950
        morph.paginate(to: .panel(200), anchor: .center, pinUnderCursor: true) {}
        XCTAssertNil(morph.activeLayout?.anchorFraction)

        // Explicit non-cursor pagination (e.g. chevron click) clears pin and restores .right anchoring.
        morph.contentDidMeasure(CGSize(width: 200, height: 100))
        clock.flushDelayed()
        fakeHost.pointerX = fakeHost.frame.minX + 32
        morph.paginate(to: .panel(500), anchor: .center, pinUnderCursor: true) {}
        XCTAssertNotNil(morph.activeLayout?.anchorFraction)
        morph.paginate(to: .panel(200), anchor: .right, pinUnderCursor: false) {}
        XCTAssertNil(morph.activeLayout?.anchorFraction)
    }

    func testCursorPinNearEdgeClampsOnScreenAndClampsFraction() {
        let shadowInset: CGFloat = 28
        let screen = NSRect(x: 0, y: 0, width: 1000, height: 600)
        // Pointer at x=900 near right edge, bar currently 200pt wide [780, 980] (card [808, 952], ~64% across).
        let fakeHost = FakeMorphHost(
            frame: NSRect(x: 780, y: 200, width: 200, height: 100),
            screenFrame: screen,
            pointerX: 900
        )
        let clock = ManualMorphClock()
        let morph = FloatingBarMorph(
            host: fakeHost.makeHost(),
            clock: clock.makeClock(),
            reduceMotion: { false },
            shadowInset: shadowInset,
            screenPadding: 8
        )

        // Growing to 600pt exceeds right headroom at 64%, so it clamps fully inside [8, 992]
        // without clipping AND updates fraction so x=900 stays inside the visible card.
        morph.paginate(to: .panel(600), anchor: .center, pinUnderCursor: true) {}
        XCTAssertEqual(fakeHost.frame.width, 600, accuracy: 0.001)
        XCTAssertEqual(fakeHost.frame.maxX, 992, accuracy: 0.001)
        let expandedCard = fakeHost.frame.insetBy(dx: shadowInset, dy: 0)
        XCTAssertTrue(expandedCard.minX <= 900 && 900 <= expandedCard.maxX)
        let clampedFraction = morph.activeLayout?.anchorFraction ?? -1
        XCTAssertEqual(clampedFraction, (900 - expandedCard.minX) / expandedCard.width, accuracy: 0.001)
        XCTAssertGreaterThan(clampedFraction, 0.8)
        XCTAssertLessThanOrEqual(clampedFraction, 1.0)
    }

    func testCursorPinWorksUnderReduceMotion() {
        let shadowInset: CGFloat = 28
        let fakeHost = FakeMorphHost(
            frame: NSRect(x: 200, y: 200, width: 500, height: 100),
            pointerX: 240
        )
        let clock = ManualMorphClock()
        let morph = FloatingBarMorph(
            host: fakeHost.makeHost(),
            clock: clock.makeClock(),
            reduceMotion: { true },
            shadowInset: shadowInset,
            screenPadding: 8
        )

        var committed = false
        morph.paginate(to: .panel(200), anchor: .right, pinUnderCursor: true) { committed = true }
        XCTAssertTrue(committed)
        XCTAssertNil(morph.activeLayout)
        XCTAssertEqual(clock.pendingDelayedCount, 0)
        let constrained = morph.constrainFrame(
            NSRect(x: 500, y: 200, width: 200, height: 100),
            currentFrame: fakeHost.frame,
            screenFrame: fakeHost.screenFrame
        )
        let card = constrained.insetBy(dx: shadowInset, dy: 0)
        XCTAssertTrue(card.minX <= 240 && 240 <= card.maxX)
    }
}

private struct MorphProbeAction: Action, Sendable {
    let id: String
    let title: String
    var icon: ActionIcon { .symbol("star") }
    @MainActor func isEnabled(for context: ActionContext) -> Bool { true }
    @MainActor func perform(_ context: ActionContext) async throws -> ActionResult { .none }
}

private struct MorphProbePresenter: ActionPresenting {
    func displayTitle(for action: any Action) -> String { action.title }
    func popupIcon(for action: any Action) -> ActionIcon { action.icon }
    func tableIcon(for action: any Action) -> ActionIcon { action.icon }
}
