import AppKit
import Core
import OpenSelection

/// Explicit action-time enrichment; discovery remains free of extra clipboard operations.
@MainActor
struct ActionSelectionCapture {
    var isSelectionCurrent: @MainActor @Sendable (SelectionContext) -> Bool = { _ in true }
    var frontmostPID: @MainActor () -> pid_t? = { NSWorkspace.shared.frontmostApplication?.processIdentifier }
    var activateSource: @MainActor (pid_t) async -> Bool = SelectionCaptureOperation.defaultActivateSource
    var pasteboard: NSPasteboard = .general
    var postCopy: @MainActor () -> Void = {
        KeyboardEventPoster.postKey(keyCode: SelectionConfiguration.default.copyVirtualKey, flags: .maskCommand)
    }

    func capture(_ selection: SelectionContext) async throws -> SelectionContext {
        guard selection.source == .selection else { return selection }
        guard let pid = selection.sourceApp.processIdentifier, pid > 0 else {
            throw failure(for: .sourceUnavailable)
        }
        let operation = SelectionCaptureOperation(
            frontmostPID: frontmostPID,
            activateSource: activateSource,
            pasteboard: pasteboard,
            postCopy: postCopy
        )
        do {
            let content = try await operation.capture(
                sourcePID: pid,
                bundleIdentifier: selection.sourceApp.bundleIdentifier,
                useMenuCopy: selection.appPolicy.useMenuCopy || selection.appPolicy.retrievalMode == .menuCopy,
                isSelectionCurrent: { isSelectionCurrent(selection) }
            )
            return selection.withRichContent(html: content.html, rtf: content.rtf, flavors: content.flavors)
        } catch let error as SelectionCaptureError {
            throw failure(for: error)
        }
    }

    private func failure(for error: SelectionCaptureError) -> NSError {
        let message: String
        switch error {
        case .sourceUnavailable:
            message = String(localized: "The source selection is no longer available.")
        case .copyOverlayPresent:
            message = String(localized: "Finish the screen capture before copying.")
        case .copyCommandUnavailable:
            message = String(localized: "The application's Copy command is unavailable.")
        case .copyTimedOut:
            message = String(localized: "The application did not confirm Copy in time.")
        }
        return NSError(
            domain: Constants.actionErrorDomain,
            code: Int(Constants.actionErrorCode),
            userInfo: [NSLocalizedDescriptionKey: message]
        )
    }
}
