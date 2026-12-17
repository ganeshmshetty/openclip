import AppKit
import Core
import OpenSelection

/// Explicit action-time enrichment; discovery remains free of extra clipboard operations.
@MainActor
struct ActionSelectionCapture {
    var selectionCenter: SelectionCenter = AppSelectionCenter.shared
    var isSelectionCurrent: @MainActor @Sendable (SelectionContext) -> Bool = { _ in true }
    var runningAppProvider: @MainActor @Sendable (pid_t) -> NSRunningApplication? = { pid in
        NSRunningApplication(processIdentifier: pid)
    }
    var captureRich: (@MainActor @Sendable (NSRunningApplication) async -> CaptureOutcome)? = nil

    func capture(_ selection: SelectionContext) async throws -> SelectionContext {
        guard selection.source == .selection else { return selection }
        guard isSelectionCurrent(selection),
              let pid = selection.sourceApp.pid, pid > 0,
              let app = runningAppProvider(pid) else {
            throw failure(for: .targetUnavailable)
        }
        let outcome = if let captureRich {
            await captureRich(app)
        } else {
            await selectionCenter.capture(in: app, mode: .explicit, formats: .rich)
        }
        guard isSelectionCurrent(selection) else {
            throw failure(for: .targetUnavailable)
        }
        switch outcome {
        case .selected(let captured):
            let rtfString = captured.rich?.rtf.flatMap { String(data: $0, encoding: .utf8) }
            return selection.withRichContent(
                html: captured.rich?.html,
                rtf: rtfString,
                flavors: captured.rich?.flavors ?? []
            )
        case .empty:
            throw failure(for: .targetUnavailable)
        case .blocked(let reason):
            switch reason {
            case .overlayActive:
                throw failure(for: .copyBlocked)
            case .pasteboardDenied, .slowPasteboard, .copyEvidenceMissing, .copyBlocked:
                throw failure(for: .commandUnavailable)
            case .ruleDisabled, .excludedApp:
                throw failure(for: .targetUnavailable)
            }
        case .failed(let reason):
            switch reason {
            case .timedOut:
                throw failure(for: .timedOut)
            case .targetChanged, .busy, .cancelled, .tooLarge, .internalError:
                throw failure(for: .targetUnavailable)
            }
        }
    }

    private func failure(for error: OpenSelectionError) -> NSError {
        let message: String
        switch error {
        case .targetUnavailable, .cancelled:
            message = String(localized: "The source selection is no longer available.")
        case .copyBlocked:
            message = String(localized: "Finish the screen capture before copying.")
        case .commandUnavailable, .pasteboardDenied:
            message = String(localized: "The application's Copy command is unavailable.")
        case .timedOut:
            message = String(localized: "The application did not confirm Copy in time.")
        }
        return NSError(
            domain: Constants.actionErrorDomain,
            code: Int(Constants.actionErrorCode),
            userInfo: [NSLocalizedDescriptionKey: message]
        )
    }
}
