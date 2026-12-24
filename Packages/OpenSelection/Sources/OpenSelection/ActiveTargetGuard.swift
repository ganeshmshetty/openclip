// ActiveTargetGuard.swift
// OpenSelection
//
// Centralizes target liveness checks (frontmost matching, non-activating AX focus
// verification, and foreign-overlay gating) for explicit captures and monitored sessions.
internal import AppKit
internal import CoreGraphics
internal import Foundation

@MainActor
internal struct ActiveTargetGuard: Sendable {
    let targetPID: pid_t?
    let initialFrontmostPID: pid_t?
    let isNonActivating: Bool
    let frontmostPID: @MainActor @Sendable () -> pid_t?
    let verifyNonActivatingFocus: (@MainActor @Sendable (pid_t) async -> Bool)?
    let isOverlayPresent: @MainActor @Sendable () -> Bool
    let isStillCurrent: @MainActor @Sendable () -> Bool

    init(
        targetPID: pid_t?,
        frontmostPID: @escaping @MainActor @Sendable () -> pid_t?,
        excludeSelfPID: Bool = false,
        verifyNonActivatingFocus: (@MainActor @Sendable (pid_t) async -> Bool)? = nil,
        isOverlayPresent: @escaping @MainActor @Sendable () -> Bool,
        isStillCurrent: @escaping @MainActor @Sendable () -> Bool = { true }
    ) {
        let initialFrontmost = frontmostPID()
        let selfPID = ProcessInfo.processInfo.processIdentifier
        let nonActivating: Bool = {
            guard let targetPID, targetPID > 0, targetPID != initialFrontmost else { return false }
            if excludeSelfPID && initialFrontmost == selfPID { return false }
            if verifyNonActivatingFocus != nil { return true }
            guard let app = NSRunningApplication(processIdentifier: targetPID) else { return false }
            return app.activationPolicy != .regular
        }()
        self.targetPID = targetPID
        self.initialFrontmostPID = initialFrontmost
        self.isNonActivating = nonActivating
        self.frontmostPID = frontmostPID
        self.verifyNonActivatingFocus = verifyNonActivatingFocus
        self.isOverlayPresent = isOverlayPresent
        self.isStillCurrent = isStillCurrent
    }

    func isTargetActiveSync() -> Bool {
        let nowFrontmost = frontmostPID()
        guard let targetPID, targetPID > 0 else {
            return initialFrontmostPID == nil || nowFrontmost == initialFrontmostPID
        }
        if nowFrontmost == targetPID { return true }
        return isNonActivating && nowFrontmost == initialFrontmostPID
    }

    func isCurrent() -> Bool {
        !Task.isCancelled && isStillCurrent() && isTargetActiveSync()
    }

    func isAuthorized() -> Bool {
        isCurrent() && !isOverlayPresent()
    }

    func authorizationFailure(fallback: InternalReadStatus? = nil) -> InternalReadStatus? {
        if Task.isCancelled { return .cancelled }
        if !isCurrent() { return .targetChanged }
        if isOverlayPresent() { return .overlayActive }
        return fallback
    }

    func verifyTargetActiveAsync() async -> Bool {
        guard let targetPID, targetPID > 0 else { return isTargetActiveSync() }
        if frontmostPID() == targetPID { return true }
        guard isNonActivating else { return false }
        if let verifyNonActivatingFocus {
            return await verifyNonActivatingFocus(targetPID)
        }
        guard let app = NSRunningApplication(processIdentifier: targetPID) else { return false }
        return await FocusedAppIdentity.isTargetActive(app)
    }

    func verifyAuthorizedAsync() async -> Bool {
        guard isAuthorized() else { return false }
        if isNonActivating, frontmostPID() != targetPID {
            guard await verifyTargetActiveAsync(), isAuthorized() else { return false }
        }
        return true
    }

    static func overlayChecker(
        intent: CopyTriggerGate.Intent,
        override: (@MainActor (CopyTriggerGate.Intent) -> Bool)? = nil,
        mouseLocation: @escaping @MainActor @Sendable () -> CGPoint = { NSEvent.mouseLocation },
        diagnostics: (any DiagnosticSink)? = nil
    ) -> @MainActor @Sendable () -> Bool {
        {
            if let override { return override(intent) }
            return CopyTriggerGate.isForeignOverlayPresent(
                at: mouseLocation(),
                intent: intent,
                diagnostics: diagnostics
            )
        }
    }

    @MainActor
    internal final class Session {
        struct Token: Equatable { let id: UInt64 }

        private var nextID: UInt64 = 0
        private var activeToken: Token?
        private var sourcePID: pid_t?
        private var frontmostPID: pid_t?
        private var isNonActivating = false
        private var focusedValid = true
        var focusedAppProvider: @MainActor () async -> NSRunningApplication? = {
            await FocusedAppIdentity.resolveFocusedApplication()
        }
        var frontmostAppProvider: @MainActor () -> NSRunningApplication? = {
            NSWorkspace.shared.frontmostApplication
        }

        var isCurrentlyNonActivating: Bool { activeToken != nil && isNonActivating }
        var currentToken: Token? { activeToken }

        @discardableResult
        func begin(source: pid_t, frontmost: pid_t?) -> Token {
            nextID &+= 1
            let token = Token(id: nextID)
            activeToken = token
            sourcePID = source
            frontmostPID = frontmost
            isNonActivating = (frontmost != nil && source != frontmost)
            focusedValid = true
            return token
        }

        func setFocusedValid(_ valid: Bool, for token: Token) {
            guard activeToken == token else { return }
            focusedValid = valid
        }

        func invalidateIfNonActivating() {
            if isNonActivating { focusedValid = false }
        }

        func end(_ token: Token) {
            guard activeToken == token else { return }
            activeToken = nil
            sourcePID = nil
            frontmostPID = nil
            isNonActivating = false
            focusedValid = true
        }

        func currentPID() -> pid_t? {
            let frontmostNow = frontmostAppProvider()?.processIdentifier
            guard activeToken != nil, let sourcePID else { return frontmostNow }
            guard frontmostPID == frontmostNow else { return nil }
            guard !isNonActivating || focusedValid else { return nil }
            return sourcePID
        }

        func verifyTargetStillActive() async -> Bool {
            guard isCurrentlyNonActivating, let token = currentToken else { return true }
            guard let expectedPID = currentPID() else { return false }
            guard let focused = await focusedAppProvider() else {
                setFocusedValid(false, for: token)
                return false
            }
            let ok = focused.processIdentifier == expectedPID
            if !ok { setFocusedValid(false, for: token) }
            return ok
        }
    }
}
