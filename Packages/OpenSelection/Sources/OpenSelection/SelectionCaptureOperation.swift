// SelectionCaptureOperation.swift
// OpenSelection
//
// Low-level explicit action-time rich-content capture: validates source frontmost state,
// activates the source app, checks foreign overlays, and performs menu or keyboard Copy.
import AppKit
import Foundation

public enum SelectionCaptureError: Error, Sendable, Equatable {
    case sourceUnavailable
    case copyOverlayPresent
    case copyCommandUnavailable
    case copyTimedOut
}

@MainActor
public struct SelectionCaptureOperation {
    public var configuration: SelectionConfiguration
    public var frontmostPID: @MainActor () -> pid_t?
    public var activateSource: @MainActor (pid_t) async -> Bool
    public var pasteboard: NSPasteboard
    public var postCopy: @MainActor () -> Void
    public var isOverlayPresent: @MainActor () -> Bool
    public var pasteboardAccess: PasteboardAccessPolicy

    public static let defaultActivateSource: @MainActor (pid_t) async -> Bool = { pid in
        guard let app = NSRunningApplication(processIdentifier: pid) else { return false }
        app.activate()
        return await SelectionReplacer.defaultTargetActiveChecker(app)
    }

    public init(
        configuration: SelectionConfiguration = .default,
        frontmostPID: @escaping @MainActor () -> pid_t? = { NSWorkspace.shared.frontmostApplication?.processIdentifier },
        activateSource: @escaping @MainActor (pid_t) async -> Bool = SelectionCaptureOperation.defaultActivateSource,
        pasteboard: NSPasteboard = .general,
        postCopy: @escaping @MainActor () -> Void = {
            KeyboardEventPoster.postKey(keyCode: SelectionConfiguration.default.copyVirtualKey, flags: .maskCommand)
        },
        isOverlayPresent: @escaping @MainActor () -> Bool = {
            CopyTriggerGate.isForeignOverlayPresent(at: NSEvent.mouseLocation, intent: .explicitUserCopy)
        },
        pasteboardAccess: PasteboardAccessPolicy = PasteboardAccessPolicy()
    ) {
        self.configuration = configuration
        self.frontmostPID = frontmostPID
        self.activateSource = activateSource
        self.pasteboard = pasteboard
        self.postCopy = postCopy
        self.isOverlayPresent = isOverlayPresent
        self.pasteboardAccess = pasteboardAccess
    }

    public func capture(
        sourcePID: pid_t,
        bundleIdentifier: String?,
        useMenuCopy: Bool,
        isSelectionCurrent: @escaping @MainActor () -> Bool = { true }
    ) async throws -> SelectionResult {
        guard sourcePID > 0,
              isSelectionCurrent(),
              frontmostPID() == sourcePID || frontmostPID() == ProcessInfo.processInfo.processIdentifier else {
            throw SelectionCaptureError.sourceUnavailable
        }
        guard await activateSource(sourcePID) else {
            throw SelectionCaptureError.sourceUnavailable
        }
        let current: @MainActor () -> Bool = {
            isSelectionCurrent() && frontmostPID() == sourcePID && !Task.isCancelled
        }
        let authorized: @MainActor () -> Bool = {
            current() && !isOverlayPresent()
        }
        guard current() else { throw SelectionCaptureError.sourceUnavailable }
        guard authorized() else { throw SelectionCaptureError.copyOverlayPresent }

        let engine = PasteboardCopyEngine(
            configuration: configuration,
            authorizationFailure: {
                current() ? .copyBlocked : .targetChanged
            },
            isCopyAuthorized: authorized,
            pasteboardAccess: pasteboardAccess,
            safetyPolicy: .explicit
        )
        var commandFailure: (any Error)?
        let response = await engine.captureResponse(
            pasteboard: pasteboard,
            timeout: PasteboardCopyEngine.pollingTimeout(for: bundleIdentifier, configuration: configuration),
            priority: .userAction,
            asyncTrigger: {
                guard authorized() else { return }
                if useMenuCopy {
                    do {
                        try await NativeCopyOperation.pressMenuCopy(
                            processIdentifier: sourcePID,
                            timeout: configuration.axReadTimeout,
                            isAuthorized: authorized
                        )
                    } catch {
                        commandFailure = error
                    }
                } else {
                    postCopy()
                }
            }
        )
        try Task.checkCancellation()
        guard current() else { throw SelectionCaptureError.sourceUnavailable }
        if commandFailure != nil { throw SelectionCaptureError.copyCommandUnavailable }
        guard let content = response.result else {
            if response.status == .copyBlocked, !authorized() {
                throw SelectionCaptureError.copyOverlayPresent
            }
            if response.status == .copyBlocked {
                throw SelectionCaptureError.copyCommandUnavailable
            }
            throw SelectionCaptureError.copyTimedOut
        }
        return content
    }
}
