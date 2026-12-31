// LastActionResult.swift
// OpenClip
//
// Pure Core value representing the most recent pasteable text or rich-text output from an action.
import Foundation

public enum LastActionResult: Sendable, Equatable {
    case plain(String)
    case rich(RichPasteboardPayload)

    public static func extract(from result: ActionResult) -> LastActionResult? {
        switch result {
        case .paste(let text), .copy(let text), .text(let text), .presentedText(let text, _):
            return text.isEmpty ? nil : .plain(text)
        case .pasteContent(let payload), .copyContent(let payload):
            guard !(payload.plainText ?? "").isEmpty
                || !(payload.html ?? "").isEmpty
                || !(payload.rtf ?? "").isEmpty
                || !payload.flavors.isEmpty else {
                return nil
            }
            return .rich(payload)
        case .color(let color):
            return .plain(color.hex)
        case .sequence(let items):
            for item in items.reversed() {
                if let extracted = extract(from: item) {
                    return extracted
                }
            }
            return nil
        case .copySelection, .cut, .simulatePaste, .file, .copyFile, .saveFile,
             .openURL, .openURLInApp, .toast, .notify, .showServices, .shareService,
             .showDefinition, .copyDefinition, .openConfiguration, .keyPress,
             .runShortcut, .inlineValue, .success, .failure, .none:
            return nil
        }
    }

    public var pasteActionResult: ActionResult {
        switch self {
        case .plain(let text):
            return .paste(text)
        case .rich(let payload):
            return .pasteContent(payload)
        }
    }

    public var copyActionResult: ActionResult {
        switch self {
        case .plain(let text):
            return .copy(text)
        case .rich(let payload):
            return .copyContent(payload)
        }
    }
}
