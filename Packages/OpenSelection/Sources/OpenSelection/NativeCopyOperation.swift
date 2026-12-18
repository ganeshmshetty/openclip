// NativeCopyOperation.swift
// OpenSelection
//
// Explicit menu-based copy execution on bounded menu workers.
internal import AppKit
internal import ApplicationServices
internal import Foundation

@MainActor
internal struct NativeCopyOperation {
    private struct MenuItem: @unchecked Sendable { let element: AXUIElement }

    private let coordinator: PasteboardCoordinator
    private let menuProbe: CopyMenuProbe

    init(
        coordinator: PasteboardCoordinator = PasteboardCoordinator(),
        menuProbe: CopyMenuProbe = CopyMenuProbe()
    ) {
        self.coordinator = coordinator
        self.menuProbe = menuProbe
    }

    static func pressMenuCopy(
        processIdentifier: pid_t,
        timeout: TimeInterval,
        menuProbe: CopyMenuProbe,
        isAuthorized: @MainActor () -> Bool
    ) async throws {
        guard timeout > 0 else { throw OpenSelectionError.commandUnavailable }
        let monotonicDeadline = AXDeadlineRunner.deadline(after: timeout)
        let item: MenuItem? = await menuProbe.run(hardLimit: timeout, fallback: nil) {
            let app = AXUIElementCreateApplication(processIdentifier)
            return AXMenuNavigator.findMenuItem(
                .copy,
                in: app,
                requireEnabled: true,
                timeout: timeout,
                deadline: monotonicDeadline
            ).map { MenuItem(element: $0) }
        }
        try Task.checkCancellation()
        guard isAuthorized() else { throw OpenSelectionError.targetUnavailable }
        guard let item, ContinuousClock.now < monotonicDeadline else {
            throw OpenSelectionError.commandUnavailable
        }
        let remaining = max(0.001, AXDeadlineRunner.remainingSeconds(until: monotonicDeadline))
        let pressed = await menuProbe.run(hardLimit: remaining, fallback: false) {
            guard ContinuousClock.now < monotonicDeadline else { return false }
            AXUIElementSetMessagingTimeout(item.element, Float(remaining))
            return AXUIElementPerformAction(item.element, kAXPressAction as CFString) == .success
        }
        guard pressed else { throw OpenSelectionError.commandUnavailable }
    }

    func perform(
        pasteboard: NSPasteboard = .general,
        timeout: TimeInterval,
        isAuthorized: @MainActor () -> Bool,
        trigger: @MainActor () async throws -> Void
    ) async throws {
        try Task.checkCancellation()
        guard isAuthorized() else { throw OpenSelectionError.targetUnavailable }
        let session = try await coordinator.acquireSession(priority: .userAction, pasteboard: pasteboard)
        defer { session.commitPermanent() }
        try Task.checkCancellation()
        guard isAuthorized() else { throw OpenSelectionError.targetUnavailable }
        let initialCount = pasteboard.changeCount
        coordinator.markCopyPosted(for: session)
        let triggerFailure: (any Error)?
        do {
            try await trigger()
            triggerFailure = nil
        } catch {
            triggerFailure = error
        }

        let changed = await Task { @MainActor in
            let deadline = ContinuousClock.now.advanced(by: .seconds(timeout))
            while pasteboard.changeCount == initialCount, ContinuousClock.now < deadline {
                try? await Task.sleep(for: .milliseconds(2))
            }
            return pasteboard.changeCount != initialCount
        }.value
        try Task.checkCancellation()
        if let triggerFailure { throw triggerFailure }
        guard isAuthorized() else { throw OpenSelectionError.targetUnavailable }
        guard changed else { throw OpenSelectionError.timedOut }
    }
}
