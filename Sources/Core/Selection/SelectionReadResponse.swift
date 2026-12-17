import Foundation
import OpenSelectionCore

public enum SelectionTriggerStatus: String, Sendable, Equatable, Codable {
    case selection
    case clipboardFallback
    case noSelection
    case copyBlocked
    case policyBlocked
    case targetChanged
    case timedOut
    case busy
    case cancelled
    case tooLarge

    public init(outcome: CaptureOutcome) {
        switch outcome {
        case .selected:
            self = .selection
        case .empty:
            self = .noSelection
        case .blocked(let reason):
            switch reason {
            case .ruleDisabled, .excludedApp:
                self = .policyBlocked
            case .overlayActive, .pasteboardDenied, .slowPasteboard, .copyEvidenceMissing, .copyBlocked:
                self = .copyBlocked
            }
        case .failed(let reason):
            switch reason {
            case .targetChanged:
                self = .targetChanged
            case .timedOut:
                self = .timedOut
            case .busy:
                self = .busy
            case .cancelled:
                self = .cancelled
            case .tooLarge:
                self = .tooLarge
            case .internalError:
                self = .noSelection
            }
        }
    }
}

public struct TextReadResponse: Sendable {
    public let result: TextResult?
    public let isEditable: Bool
    /// True when the winning retrieval strategy was copy fallback, so Accessibility
    /// could not expose the selection and the app's Paste command is the only editability evidence.
    public let usedKeyboardCopy: Bool
    public let traceID: UInt64?
    public let status: SelectionTriggerStatus

    public init(
        result: TextResult? = nil,
        isEditable: Bool = false,
        usedKeyboardCopy: Bool = false,
        status: SelectionTriggerStatus,
        traceID: UInt64? = nil
    ) {
        self.result = result
        self.isEditable = isEditable
        self.usedKeyboardCopy = usedKeyboardCopy
        self.traceID = traceID
        self.status = status
    }
}

/// Clipboard fallback is a successful trigger with the original read outcome retained.
public struct SelectionTriggerResponse: Sendable {
    public let context: SelectionContext?
    public let canPaste: Bool?
    public let traceID: UInt64?
    public let status: SelectionTriggerStatus
    public let retrievalStatus: SelectionTriggerStatus?

    public init(
        context: SelectionContext? = nil,
        canPaste: Bool? = nil,
        status: SelectionTriggerStatus,
        retrievalStatus: SelectionTriggerStatus? = nil,
        traceID: UInt64? = nil
    ) {
        self.context = context
        self.canPaste = canPaste
        self.traceID = traceID
        self.status = status
        self.retrievalStatus = retrievalStatus
    }
}
