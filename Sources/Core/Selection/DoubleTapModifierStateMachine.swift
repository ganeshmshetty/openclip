// DoubleTapModifierStateMachine.swift
// Core
//
// Pure, deterministic state machine that detects clean modifier double-taps without false triggers.
import Foundation

public struct DoubleTapModifierStateMachine: Sendable, Equatable {
    public enum State: Sendable, Equatable {
        case idle
        case firstDown(at: TimeInterval)
        case firstUp(at: TimeInterval)
        case secondDown(at: TimeInterval)
    }

    public static let defaultMaxTapHold: TimeInterval = 0.30
    public static let defaultMaxTapGap: TimeInterval = 0.30

    public let maxTapHold: TimeInterval
    public let maxTapGap: TimeInterval
    public var target: DoubleTapModifier {
        didSet {
            guard oldValue != target else { return }
            state = .idle
            if target == .none {
                awaitingCleanRelease = false
            }
        }
    }
    public private(set) var state: State = .idle
    // Set when an unexpected modifier appears so unwinding a chord cannot begin a fresh tap.
    private var awaitingCleanRelease: Bool = false

    public init(
        target: DoubleTapModifier = .none,
        maxTapHold: TimeInterval = DoubleTapModifierStateMachine.defaultMaxTapHold,
        maxTapGap: TimeInterval = DoubleTapModifierStateMachine.defaultMaxTapGap
    ) {
        self.target = target
        self.maxTapHold = maxTapHold
        self.maxTapGap = maxTapGap
    }

    /// Cancels any in-progress tap sequence (e.g. keyDown, mouseDown, scrollWheel, or app switch).
    public mutating func interrupt() {
        state = .idle
    }

    /// Evaluates a modifier transition at `timestamp` against `target` and returns `true` only on
    /// the clean release of a qualifying second tap.
    @discardableResult
    public mutating func handleFlagsChanged(
        _ flags: ModifierFlags,
        target: DoubleTapModifier,
        at timestamp: TimeInterval
    ) -> Bool {
        if self.target != target {
            self.target = target
        }
        return handleFlagsChanged(flags, at: timestamp)
    }

    /// Evaluates a modifier transition at `timestamp` and returns `true` only on the clean release
    /// of a qualifying second tap.
    @discardableResult
    public mutating func handleFlagsChanged(_ flags: ModifierFlags, at timestamp: TimeInterval) -> Bool {
        guard let targetFlag = target.modifierFlag else {
            state = .idle
            awaitingCleanRelease = false
            return false
        }

        let active = flags.intersection(.all)
        let targetOnly = ModifierFlags([targetFlag])

        if !active.subtracting(targetOnly).isEmpty {
            state = .idle
            awaitingCleanRelease = true
            return false
        }

        if awaitingCleanRelease {
            if active.isEmpty {
                awaitingCleanRelease = false
            }
            state = .idle
            return false
        }

        if active == targetOnly {
            switch state {
            case .idle:
                state = .firstDown(at: timestamp)
            case .firstDown:
                break
            case .firstUp(let releasedAt):
                let gap = timestamp - releasedAt
                state = (gap >= 0 && gap <= maxTapGap)
                    ? .secondDown(at: timestamp)
                    : .firstDown(at: timestamp)
            case .secondDown:
                break
            }
            return false
        }

        switch state {
        case .idle:
            return false
        case .firstDown(let pressedAt):
            let hold = timestamp - pressedAt
            state = (hold >= 0 && hold <= maxTapHold) ? .firstUp(at: timestamp) : .idle
            return false
        case .firstUp(let releasedAt):
            let gap = timestamp - releasedAt
            if gap < 0 || gap > maxTapGap {
                state = .idle
            }
            return false
        case .secondDown(let pressedAt):
            let hold = timestamp - pressedAt
            state = .idle
            return hold >= 0 && hold <= maxTapHold
        }
    }
}
