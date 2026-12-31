// PopupPageSwipeRecognizer.swift
// OpenClip
//
// Pure state machine turning trackpad/Magic Mouse horizontal scrolling into discrete popup page
// steps. NSEvent fields are normalized and mapped by PopupWindowController; keeping phase and
// momentum handling here makes the gesture deterministic and testable without AppKit events.
import Foundation
import CoreGraphics

public enum PopupPageStepDirection: Int, Equatable, Sendable {
    case previous = -1
    case next = 1
}

public enum PopupPageSwipeResult: Equatable, Sendable {
    /// No axis has been locked yet; leave this event alone.
    case undecided
    /// The gesture is predominantly vertical; let the scroll-to-dismiss path consume it.
    case vertical
    /// The gesture belongs to the bar horizontally. Always swallowed; `step` fires once per gesture.
    case horizontal(step: PopupPageStepDirection?)
}

public struct PopupPageSwipeRecognizer: Equatable, Sendable {
    public enum Phase: Equatable, Sendable {
        case none
        case mayBegin
        case began
        case changed
        case ended
        case cancelled
    }

    /// A normalized scroll sample in screen points. `scrollingDeltaX` sign follows macOS scroll
    /// direction (positive moves content right = previous page; negative moves left = next page).
    public struct Event: Equatable, Sendable {
        public var deltaX: CGFloat
        public var deltaY: CGFloat
        public var phase: Phase
        public var momentumPhase: Phase
        public var timestamp: TimeInterval

        public init(
            deltaX: CGFloat = 0,
            deltaY: CGFloat = 0,
            phase: Phase = .none,
            momentumPhase: Phase = .none,
            timestamp: TimeInterval = 0
        ) {
            self.deltaX = deltaX
            self.deltaY = deltaY
            self.phase = phase
            self.momentumPhase = momentumPhase
            self.timestamp = timestamp
        }
    }

    /// Minimum travel before the gesture is classified horizontally or vertically.
    public static let axisLockDistance: CGFloat = 10.0
    /// How much one axis must dominate the other before it claims the gesture.
    public static let horizontalDominanceRatio: CGFloat = 1.15
    /// Total diagonal travel after which an ambiguous gesture falls back to vertical dismissal.
    public static let ambiguousLockDistance: CGFloat = 18.0
    /// Horizontal travel required before one page step fires.
    public static let stepDistance: CGFloat = 44.0
    /// Phase-less mouse wheel events separated by more than this begin a new gesture.
    public static let discreteIdleGap: TimeInterval = 0.20
    /// Scale applied to line-based (non-precise) wheel deltas. One notch is enough to turn a page.
    public static let nonPreciseLinePoints: CGFloat = 48.0

    private enum Axis: Equatable, Sendable {
        case undecided
        case horizontal
        case vertical
    }

    private var axis: Axis = .undecided
    private var isSessionActive = false
    private var isPhaseDriven = false
    private var hasEndedPhysicalGesture = false
    private var accumulatedX: CGFloat = 0
    private var accumulatedY: CGFloat = 0
    private var didStep = false
    private var lastTimestamp: TimeInterval?

    public init() {}

    /// True between a physical gesture start (or first phase-less wheel event) and its end/momentum end/idle timeout.
    public var hasActiveSession: Bool { isSessionActive }

    public mutating func reset() {
        self = PopupPageSwipeRecognizer()
    }

    /// Starts a fresh gesture after a phase-less wheel gap. Safe to call before every event.
    public mutating func resetIfIdle(at timestamp: TimeInterval) {
        guard !isPhaseDriven || hasEndedPhysicalGesture,
              let last = lastTimestamp,
              timestamp > 0,
              timestamp - last > Self.discreteIdleGap else { return }
        reset()
    }

    public mutating func handle(_ event: Event) -> PopupPageSwipeResult {
        if event.phase == .mayBegin { return .undecided }

        let isMomentum = event.phase == .none && event.momentumPhase != .none
        if isMomentum {
            return handleMomentum(event)
        }

        resetIfIdle(at: event.timestamp)
        if event.timestamp > 0 {
            lastTimestamp = event.timestamp
        }

        switch event.phase {
        case .cancelled:
            let claimed = isSessionActive && axis == .horizontal
            let vertical = isSessionActive && axis == .vertical
            reset()
            if claimed { return .horizontal(step: nil) }
            return vertical ? .vertical : .undecided
        case .began:
            reset()
            isSessionActive = true
            isPhaseDriven = true
        case .changed, .ended, .none:
            if !isSessionActive {
                guard event.phase != .none || event.deltaX != 0 || event.deltaY != 0 else {
                    return .undecided
                }
                reset()
                isSessionActive = true
                isPhaseDriven = event.phase != .none
            }
            if event.phase == .ended {
                hasEndedPhysicalGesture = true
            }
        case .mayBegin:
            return .undecided
        }

        var step: PopupPageStepDirection?
        switch axis {
        case .horizontal:
            accumulatedX += event.deltaX
            step = stepIfNeeded(allowResetForDiscrete: !isPhaseDriven)
        case .vertical:
            break
        case .undecided:
            accumulatedX += event.deltaX
            accumulatedY += event.deltaY
            updateAxisLock()
            if axis == .horizontal {
                step = stepIfNeeded(allowResetForDiscrete: !isPhaseDriven)
            }
        }

        let result: PopupPageSwipeResult
        switch axis {
        case .horizontal:
            result = .horizontal(step: step)
        case .vertical:
            result = .vertical
        case .undecided:
            result = .undecided
        }
        // A physical `.ended` keeps the axis claim through following momentum events; a new
        // `.began` or an idle gap starts the next gesture.
        return result
    }

    /// Maps an `NSEvent.swipe` event's signed delta to a page step. Apple documents
    /// `deltaX == 1` as a leftward swipe and `deltaX == -1` as a rightward swipe.
    public static func swipeStep(deltaX: CGFloat, deltaY: CGFloat = 0) -> PopupPageStepDirection? {
        guard abs(deltaX) > abs(deltaY), deltaX != 0 else { return nil }
        return deltaX > 0 ? .next : .previous
    }

    public static func normalizedScrollDeltas(
        scrollingDeltaX: CGFloat,
        scrollingDeltaY: CGFloat,
        fallbackDeltaX: CGFloat,
        fallbackDeltaY: CGFloat,
        isPrecise: Bool
    ) -> (x: CGFloat, y: CGFloat) {
        let x = (scrollingDeltaX != 0 || scrollingDeltaY != 0) ? scrollingDeltaX : fallbackDeltaX
        let y = (scrollingDeltaX != 0 || scrollingDeltaY != 0) ? scrollingDeltaY : fallbackDeltaY
        let scale = isPrecise ? 1.0 : nonPreciseLinePoints
        return (x * scale, y * scale)
    }

    private mutating func handleMomentum(_ event: Event) -> PopupPageSwipeResult {
        if event.timestamp > 0 {
            lastTimestamp = event.timestamp
        }

        let result: PopupPageSwipeResult
        if isSessionActive && axis == .horizontal {
            result = .horizontal(step: nil)
        } else if isSessionActive && axis == .vertical {
            result = .vertical
        } else {
            result = .undecided
        }

        if event.momentumPhase == .ended || event.momentumPhase == .cancelled {
            reset()
        }
        return result
    }

    private mutating func updateAxisLock() {
        let absX = abs(accumulatedX)
        let absY = abs(accumulatedY)
        let distance = hypot(accumulatedX, accumulatedY)
        guard distance >= Self.axisLockDistance else { return }

        if absX >= absY * Self.horizontalDominanceRatio {
            axis = .horizontal
        } else if absY >= absX * Self.horizontalDominanceRatio {
            axis = .vertical
        } else if distance >= Self.ambiguousLockDistance {
            axis = .vertical
        }
    }

    private mutating func stepIfNeeded(allowResetForDiscrete: Bool) -> PopupPageStepDirection? {
        guard !didStep, abs(accumulatedX) >= Self.stepDistance else { return nil }
        let direction: PopupPageStepDirection = accumulatedX < 0 ? .next : .previous
        if allowResetForDiscrete {
            // Line-based wheel sequences have no phase end; reset the distance so each page
            // requires the same deliberate travel while the idle gap still separates gestures.
            accumulatedX = 0
        } else {
            didStep = true
        }
        return direction
    }
}
