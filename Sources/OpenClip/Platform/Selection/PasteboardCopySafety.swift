import AppKit
import Core
import OpenSelection

/// Refuses automatic copy capture when the current clipboard declares a compound or promised type
/// a source can fulfill lazily (RTFD packages, PDFs, promised files). Raster images and Finder file
/// lists are allowed because they are normally materialized; explicit user triggers bypass this gate
/// so hotkeys and double-tap remain a reliable escape hatch. Only the declared type list is
/// inspected here, never the item data.
internal enum PasteboardCopySafety {
    internal static let slowTypes: Set<NSPasteboard.PasteboardType> = [
        NSPasteboard.PasteboardType("public.rtfd"),
        NSPasteboard.PasteboardType("com.adobe.pdf"),
        NSPasteboard.PasteboardType("public.pdf"),
        NSPasteboard.PasteboardType("com.apple.pasteboard.promised-file-url"),
        NSPasteboard.PasteboardType("com.apple.pasteboard.promised-file-content")
    ]

    internal static func matchedSlowTypes(_ types: [NSPasteboard.PasteboardType]) -> [NSPasteboard.PasteboardType] {
        types.filter { slowTypes.contains($0) }
    }

    internal static func matchedSlowTypes(in pasteboard: NSPasteboard) -> [NSPasteboard.PasteboardType] {
        let types = pasteboard.pasteboardItems?.flatMap(\.types) ?? []
        return matchedSlowTypes(types)
    }

    internal static func containsSlowType(_ types: [NSPasteboard.PasteboardType]) -> Bool {
        !matchedSlowTypes(types).isEmpty
    }

    /// Reads only the declared types. `pasteboardItems` itself is cheap; no item data is fetched.
    internal static func canSnapshot(_ pasteboard: NSPasteboard) -> Bool {
        matchedSlowTypes(in: pasteboard).isEmpty
    }

    @MainActor
    internal static func evaluateExplicitCopyEligibility(
        access: PasteboardAccessPolicy,
        pasteboard: NSPasteboard,
        didLogDenied: inout Bool,
        didLogSlow: inout Bool
    ) -> Bool {
        if access.deniesReads {
            if !didLogDenied {
                didLogDenied = true
                Log.selection.notice("automatic copy withheld: clipboard reads are denied by the system pasteboard access policy")
            }
            return false
        }
        let matched = matchedSlowTypes(in: pasteboard)
        if !matched.isEmpty, !didLogSlow {
            didLogSlow = true
            let names = matched.map(\.rawValue).joined(separator: ", ")
            Log.selection.debug("explicit copy proceeding despite slow pasteboard types: \(names, privacy: .public)")
        }
        return true
    }

    @MainActor
    internal static func makeExplicitCopyCapture(
        allowCopy: Bool,
        isTriggerAuthorized: @escaping PasteboardCopyEngine.CopyAuthorization
    ) -> SelectionRetrievalCoordinator.DetailedCopyCapture {
        { request in
            guard allowCopy else {
                return SelectionReadResponse(status: .copyBlocked)
            }
            return await PasteboardCopyEngine(authorizationFailure: {
                if Task.isCancelled { return .cancelled }
                return isTriggerAuthorized() ? nil : .targetChanged
            }, isCopyAuthorized: isTriggerAuthorized).captureResponse(trigger: request.trigger)
        }
    }
}

internal enum WebsitePolicyGate {
    static func mayCheckDisabledWebsite(bundleID: String?, policy: AppPolicyContext) -> Bool {
        BrowserDetector.isBrowser(bundleIdentifier: bundleID)
            && policy.websiteRules.contains { $0.mode == .disabled }
    }

    static func isDisabled(url: URL?, policy: AppPolicyContext) -> Bool {
        guard let url else { return false }
        return policy.websiteMode(for: url) == .disabled
    }
}
