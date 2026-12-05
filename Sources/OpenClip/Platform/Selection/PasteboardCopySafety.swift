import AppKit
import Core

/// Refuses automatic copy capture when the current clipboard declares a type a source can fulfill
/// lazily (RTFD packages, PDFs, promised files, large images). The copy engine snapshots every
/// declared type before posting `⌘C`; reading one of these can block the main actor for seconds,
/// during which the synthetic selection is exposed and the popup is late. Only the type list is
/// inspected here, never the data.
internal enum PasteboardCopySafety {
    internal static let slowTypes: Set<NSPasteboard.PasteboardType> = [
        NSPasteboard.PasteboardType("com.apple.flat-rtfd"),
        NSPasteboard.PasteboardType("public.rtfd"),
        NSPasteboard.PasteboardType("com.adobe.pdf"),
        NSPasteboard.PasteboardType("public.pdf"),
        NSPasteboard.PasteboardType("public.tiff"),
        NSPasteboard.PasteboardType("public.png"),
        NSPasteboard.PasteboardType("public.jpeg"),
        NSPasteboard.PasteboardType("public.heic"),
        NSPasteboard.PasteboardType("public.heif"),
        NSPasteboard.PasteboardType("public.webp"),
        NSPasteboard.PasteboardType("public.gif"),
        NSPasteboard.PasteboardType("public.image"),
        NSPasteboard.PasteboardType("com.apple.pasteboard.promised-file-url"),
        NSPasteboard.PasteboardType("com.apple.pasteboard.promised-file-content"),
        NSPasteboard.PasteboardType("NSFilenamesPboardType")
    ]

    internal static func containsSlowType(_ types: [NSPasteboard.PasteboardType]) -> Bool {
        types.contains { slowTypes.contains($0) }
    }

    /// Reads only the declared types. `pasteboardItems` itself is cheap; no item data is fetched.
    internal static func canSnapshot(_ pasteboard: NSPasteboard) -> Bool {
        let types = pasteboard.pasteboardItems?.flatMap(\.types) ?? []
        return !containsSlowType(types)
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
        guard canSnapshot(pasteboard) else {
            if !didLogSlow {
                didLogSlow = true
                Log.selection.notice("automatic copy withheld: clipboard declares a slow or lazy pasteboard type")
            }
            return false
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
