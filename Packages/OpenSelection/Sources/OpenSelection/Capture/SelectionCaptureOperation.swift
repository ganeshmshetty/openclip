// SelectionCaptureOperation.swift
// OpenSelection
//
// Explicit action-time rich-content capture: validates source frontmost state,
// activates the source app, checks foreign overlays, and performs menu or keyboard Copy.
internal import AppKit
internal import Foundation

@MainActor
internal struct SelectionCaptureOperation {
    var configuration: InternalConfiguration
    var coordinator: PasteboardCoordinator
    var menuProbe: CopyMenuProbe
    var frontmostPID: @MainActor () -> pid_t?
    var targetActiveChecker: (@MainActor (pid_t) async -> Bool)?
    var activateSource: @MainActor (pid_t) async -> Bool
    var pasteboard: NSPasteboard
    var postCopy: @MainActor () -> Void
    var waitForModifiers: @MainActor () async -> Void
    var isOverlayPresent: @MainActor () -> Bool
    var pasteboardAccess: PasteboardAccessPolicy
    var diagnostics: (any DiagnosticSink)?

    static let defaultActivateSource: @MainActor (pid_t) async -> Bool = { pid in
        guard let app = NSRunningApplication(processIdentifier: pid) else { return false }
        if app.activationPolicy != .regular, await FocusedAppIdentity.isTargetActive(app) {
            return true
        }
        app.activate()
        return await SelectionReplacer.defaultTargetActiveChecker(app)
    }

    init(
        configuration: InternalConfiguration = .default,
        coordinator: PasteboardCoordinator = PasteboardCoordinator(),
        menuProbe: CopyMenuProbe = CopyMenuProbe(),
        frontmostPID: @escaping @MainActor () -> pid_t? = { NSWorkspace.shared.frontmostApplication?.processIdentifier },
        targetActiveChecker: (@MainActor (pid_t) async -> Bool)? = nil,
        activateSource: @escaping @MainActor (pid_t) async -> Bool = SelectionCaptureOperation.defaultActivateSource,
        pasteboard: NSPasteboard? = nil,
        postCopy: (@MainActor () -> Void)? = nil,
        waitForModifiers: (@MainActor () async -> Void)? = nil,
        isOverlayPresent: (@MainActor () -> Bool)? = nil,
        pasteboardAccess: PasteboardAccessPolicy = PasteboardAccessPolicy(),
        diagnostics: (any DiagnosticSink)? = nil
    ) {
        self.configuration = configuration
        self.coordinator = coordinator
        self.menuProbe = menuProbe
        self.frontmostPID = frontmostPID
        self.targetActiveChecker = targetActiveChecker
        self.activateSource = activateSource
        self.pasteboard = pasteboard ?? configuration.pasteboard
        let copyKey = configuration.copyVirtualKey
        self.postCopy = postCopy ?? {
            KeyboardEventPoster.postKey(keyCode: copyKey, flags: .maskCommand)
        }
        self.waitForModifiers = waitForModifiers ?? {
            await KeyboardEventPoster.waitForConflictingModifiersToRelease()
        }
        self.isOverlayPresent = isOverlayPresent ?? {
            CopyTriggerGate.isForeignOverlayPresent(
                at: NSEvent.mouseLocation,
                intent: .explicitUserCopy,
                diagnostics: diagnostics
            )
        }
        self.pasteboardAccess = pasteboardAccess
        self.diagnostics = diagnostics
    }

    func capture(
        sourcePID: pid_t,
        bundleIdentifier: String?,
        isBrowser: Bool? = nil,
        useMenuCopy: Bool,
        fallbackToKeyboardCopy: Bool = false,
        isSelectionCurrent: @escaping @MainActor () -> Bool = { true }
    ) async -> InternalReadResponse {
        guard sourcePID > 0, isSelectionCurrent() else {
            return InternalReadResponse(status: .targetChanged)
        }
        let targetGuard = ActiveTargetGuard(
            targetPID: sourcePID,
            frontmostPID: frontmostPID,
            excludeSelfPID: true,
            verifyNonActivatingFocus: targetActiveChecker,
            isOverlayPresent: isOverlayPresent,
            isStillCurrent: isSelectionCurrent
        )
        let selfPID = ProcessInfo.processInfo.processIdentifier
        if targetGuard.initialFrontmostPID != sourcePID && targetGuard.initialFrontmostPID != selfPID {
            guard targetGuard.isNonActivating, await targetGuard.verifyTargetActiveAsync() else {
                return InternalReadResponse(status: .targetChanged)
            }
        }
        guard await activateSource(sourcePID) else {
            return InternalReadResponse(status: .targetChanged)
        }
        guard targetGuard.isCurrent() else { return InternalReadResponse(status: .targetChanged) }
        guard targetGuard.isAuthorized() else { return InternalReadResponse(status: .overlayActive) }

        let engine = PasteboardCopyEngine(
            configuration: configuration,
            coordinator: coordinator,
            authorizationFailure: { targetGuard.authorizationFailure(fallback: .copyBlocked) },
            isCopyAuthorized: { targetGuard.isAuthorized() },
            pasteboardAccess: pasteboardAccess,
            safetyPolicy: .explicit,
            diagnostics: diagnostics
        )
        var commandFailure: (any Error)?
        var finalStrategy: InternalStrategy = useMenuCopy ? .menuCopy : .keyboardCopy
        let response = await engine.captureResponse(
            pasteboard: pasteboard,
            timeout: PasteboardCopyEngine.pollingTimeout(
                for: bundleIdentifier,
                isBrowser: isBrowser,
                configuration: configuration
            ),
            priority: .userAction,
            asyncTrigger: {
                guard await targetGuard.verifyAuthorizedAsync() else { return }
                if useMenuCopy {
                    do {
                        try await NativeCopyOperation.pressMenuCopy(
                            processIdentifier: sourcePID,
                            timeout: configuration.axReadTimeout,
                            menuProbe: menuProbe,
                            isAuthorized: { targetGuard.isAuthorized() }
                        )
                        return
                    } catch {
                        guard fallbackToKeyboardCopy, !(error is CancellationError), targetGuard.isAuthorized() else {
                            commandFailure = error
                            return
                        }
                        finalStrategy = .keyboardCopy
                    }
                }
                await waitForModifiers()
                guard targetGuard.isAuthorized() else { return }
                postCopy()
            }
        )
        if Task.isCancelled { return InternalReadResponse(status: .cancelled) }
        guard targetGuard.isCurrent() else { return InternalReadResponse(status: .targetChanged) }
        if commandFailure != nil { return InternalReadResponse(status: .copyBlocked) }
        guard let content = response.result else {
            return InternalReadResponse(status: response.status)
        }
        let adjusted = CapturedSelection(
            text: content.text,
            bounds: content.bounds,
            html: content.html,
            rtfData: content.rtfData,
            flavors: content.flavors,
            strategy: finalStrategy,
            isEditable: content.isEditable
        )
        return InternalReadResponse(result: adjusted, status: .selection)
    }
}
