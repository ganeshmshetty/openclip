// ExplicitSelectionTrigger.swift
// OpenClip
//
// Shared explicit selection-retrieval pipeline for HotkeyManager and DoubleTapModifierMonitor.
import AppKit
import Core
import OpenSelection

@MainActor
internal enum ExplicitSelectionTrigger {
    struct Request {
        let frontmostApp: NSRunningApplication?
        let requestedPID: pid_t?
        let selectionMonitor: (any SelectionMonitoring)?
        let popupController: PopupWindowController?
        let retriever: SelectionRetrievalCoordinator?
        let pasteboardAccess: PasteboardAccessPolicy
        let clipboardPasteboard: NSPasteboard
        let didLogPasteboardDenied: Bool
        let didLogSlowPasteboard: Bool
        let updatePasteboardLogFlags: @MainActor (_ didLogDenied: Bool, _ didLogSlow: Bool) -> Void
        let policyResolver: @MainActor (AppIdentity) -> AppPolicyContext
        let documentURLProvider: @MainActor (NSRunningApplication) async -> URL?
        let currentCursorProvider: @MainActor () -> CursorClass
        let currentMouseLocation: @MainActor () -> CGPoint
        let now: @MainActor () -> Date
        let isAuthorized: @MainActor (_ frontApp: NSRunningApplication, _ requiredPID: pid_t, _ generation: UInt64?) -> Bool
        let deniedStatus: @MainActor (_ frontApp: NSRunningApplication) -> SelectionReadStatus
        let allowsCachedClipboardFallback: Bool
        let probePasteWhenCachedCanPasteMissing: Bool
        let allowsClipboardFallback: Bool
        let allowsEmptyText: Bool
        let onClipboardFallback: (@MainActor (_ changeCount: Int, _ text: String) -> Void)?
    }

    static func makeCopyCapture(
        allowCopyFallback: Bool,
        pasteboardAccess: PasteboardAccessPolicy,
        pasteboard: NSPasteboard,
        isTriggerAuthorized: @escaping PasteboardCopyEngine.CopyAuthorization,
        copyTriggerOverride: (@MainActor @Sendable () -> Void)? = nil
    ) -> SelectionRetrievalCoordinator.DetailedCopyCapture {
        let pasteboardName = pasteboard.name
        return { captureRequest in
            guard allowCopyFallback else {
                return SelectionReadResponse(status: .copyBlocked)
            }
            return await PasteboardCopyEngine(
                authorizationFailure: {
                    if Task.isCancelled { return .cancelled }
                    return isTriggerAuthorized() ? nil : .targetChanged
                },
                isCopyAuthorized: isTriggerAuthorized,
                pasteboardAccess: pasteboardAccess,
                safetyPolicy: .explicit
            ).captureResponse(
                pasteboard: NSPasteboard(name: pasteboardName),
                trigger: copyTriggerOverride ?? captureRequest.trigger
            )
        }
    }

    static func collect(_ request: Request) async -> SelectionTriggerResponse {
        let generation = request.selectionMonitor?.selectionGeneration
        guard !Task.isCancelled, let frontApp = request.frontmostApp else {
            return SelectionTriggerResponse(status: Task.isCancelled ? .cancelled : .policyBlocked)
        }

        let requiredPID = request.requestedPID ?? frontApp.processIdentifier
        let isTriggerAuthorized: PasteboardCopyEngine.CopyAuthorization = {
            !Task.isCancelled && request.isAuthorized(frontApp, requiredPID, generation)
        }

        var retrievalTraceID: UInt64?
        func denied() -> SelectionTriggerResponse {
            let status: SelectionReadStatus = Task.isCancelled
                ? .cancelled
                : request.deniedStatus(frontApp)
            return SelectionTriggerResponse(status: status, traceID: retrievalTraceID)
        }

        guard isTriggerAuthorized() else { return denied() }

        let appIdentity = AppIdentity(frontApp)
        var policy = request.policyResolver(appIdentity)
        if WebsitePolicyGate.mayCheckDisabledWebsite(bundleID: appIdentity.bundleIdentifier, policy: policy) {
            let url = await request.documentURLProvider(frontApp)
            guard isTriggerAuthorized() else { return denied() }
            policy = request.policyResolver(appIdentity)
            if policy.disabled || WebsitePolicyGate.isDisabled(url: url, policy: policy) {
                return SelectionTriggerResponse(status: .policyBlocked)
            }
        }

        if let monitored = await request.selectionMonitor?.currentSelection(for: appIdentity) {
            guard isTriggerAuthorized() else { return denied() }
            let text = monitored.context.text
            let cacheAllowed = request.allowsCachedClipboardFallback || !monitored.context.isClipboardFallback
            if cacheAllowed,
               TextSanitizer.isSubstantial(text),
               text.utf8.count <= Constants.maxTextLength {
                let canPaste: Bool?
                if let cachedCanPaste = monitored.canPaste {
                    canPaste = cachedCanPaste
                } else if request.probePasteWhenCachedCanPasteMissing {
                    canPaste = await request.popupController?.preparePasteProbe(for: frontApp, policy: policy).value
                    guard isTriggerAuthorized() else { return denied() }
                } else {
                    canPaste = nil
                }
                let context = monitored.context
                    .with(cursorPosition: request.currentMouseLocation())
                    .with(pasteTargetAvailable: canPaste)
                return SelectionTriggerResponse(
                    context: context,
                    canPaste: canPaste,
                    status: context.isClipboardFallback ? .clipboardFallback : .selection
                )
            }
        }

        guard isTriggerAuthorized() else { return denied() }
        policy = request.policyResolver(appIdentity)
        guard !policy.disabled else { return denied() }
        let probeTask = request.popupController?.preparePasteProbe(for: frontApp, policy: policy)

        var retrievedText = ""
        var selectionBounds: CGRect?
        var selectionHTML: String?
        var selectionRTF: String?
        var selectionFlavors: [PasteboardFlavor] = []

        var didLogDenied = request.didLogPasteboardDenied
        var didLogSlow = request.didLogSlowPasteboard
        let safety = PasteboardCopySafety.evaluateCaptureSafety(
            mode: .explicit,
            access: request.pasteboardAccess,
            pasteboard: request.clipboardPasteboard
        )
        switch safety {
        case .deniedByAccessPolicy:
            if !didLogDenied {
                didLogDenied = true
                Log.selection.notice("automatic copy withheld: clipboard reads are denied by the system pasteboard access policy")
            }
        case .allowedWithSlowTypes(let matched):
            if !didLogSlow {
                didLogSlow = true
                let names = matched.map(\.rawValue).joined(separator: ", ")
                Log.selection.debug("explicit copy proceeding despite slow pasteboard types: \(names, privacy: .public)")
            }
        case .allowed, .blockedBySlowTypes:
            break
        }
        let allowCopyFallback = safety.allowsCapture
        request.updatePasteboardLogFlags(didLogDenied, didLogSlow)

        let copyCapture = makeCopyCapture(
            allowCopyFallback: allowCopyFallback,
            pasteboardAccess: request.pasteboardAccess,
            pasteboard: request.clipboardPasteboard,
            isTriggerAuthorized: isTriggerAuthorized
        )

        let coordinator = request.retriever ?? SelectionRetrievalCoordinator(detailedCopyCapture: copyCapture)
        let options = SelectionReadOptions(
            trigger: .keyboardShortcut,
            isSelectAll: false,
            copyFallback: allowCopyFallback ? .explicit : .disabled,
            requireCopyEvidence: false
        )
        let read = await coordinator.retrieveResponse(
            for: appIdentity,
            policy: policy.selectionPolicy,
            cursor: request.currentCursorProvider(),
            options: options
        )
        retrievalTraceID = read.traceID
        if let result = read.result {
            retrievedText = result.formattedText
            selectionBounds = result.bounds
            selectionHTML = result.html
            selectionRTF = result.rtf
            selectionFlavors = result.flavors
        }

        guard isTriggerAuthorized() else { return denied() }

        if read.status == .cancelled || read.status == .targetChanged || read.status == .policyBlocked || read.status == .busy {
            return SelectionTriggerResponse(status: read.status)
        }

        var isClipboardFallback = false
        if request.allowsClipboardFallback,
           retrievedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           allowCopyFallback {
            let pasteboard = request.clipboardPasteboard
            let currentChangeCount = pasteboard.changeCount
            if let clipboard = readClipboardString(from: pasteboard, access: request.pasteboardAccess, didLogDenied: &didLogDenied),
               !clipboard.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                retrievedText = clipboard
                isClipboardFallback = true
                request.onClipboardFallback?(currentChangeCount, clipboard)
                selectionHTML = pasteboard.string(forType: .html)
                selectionRTF = pasteboard.string(forType: .rtf)
                selectionFlavors = []
            }
            request.updatePasteboardLogFlags(didLogDenied, didLogSlow)
        }

        if Task.isCancelled { return denied() }
        guard retrievedText.utf8.count <= Constants.maxTextLength else {
            return SelectionTriggerResponse(status: .tooLarge, retrievalStatus: read.status, traceID: read.traceID)
        }
        if !TextSanitizer.isSubstantial(retrievedText) {
            guard request.allowsEmptyText else {
                return SelectionTriggerResponse(status: read.status, retrievalStatus: read.status, traceID: read.traceID)
            }
            retrievedText = ""
            isClipboardFallback = false
            selectionHTML = nil
            selectionRTF = nil
            selectionFlavors = []
        }

        var context = SelectionContext(
            text: retrievedText,
            sourceApp: appIdentity,
            cursorPosition: request.currentMouseLocation(),
            selectionBounds: selectionBounds,
            timestamp: request.now(),
            appPolicy: policy,
            isClipboardFallback: isClipboardFallback,
            html: selectionHTML,
            rtf: selectionRTF,
            flavors: selectionFlavors,
            selectionGeneration: generation,
            isEditable: read.isEditable,
            usedKeyboardCopy: read.result?.strategy == .keyboardCopy,
            traceID: read.traceID
        )
        let canPaste = await probeTask?.value
        context = context.with(pasteTargetAvailable: canPaste)
        guard isTriggerAuthorized() else { return denied() }
        return SelectionTriggerResponse(
            context: context,
            canPaste: canPaste,
            status: isClipboardFallback ? .clipboardFallback : (retrievedText.isEmpty ? .noSelection : .selection),
            retrievalStatus: read.status,
            traceID: read.traceID
        )
    }

    private static func readClipboardString(
        from pasteboard: NSPasteboard,
        access: PasteboardAccessPolicy,
        didLogDenied: inout Bool
    ) -> String? {
        guard !access.deniesReads else {
            if !didLogDenied {
                didLogDenied = true
                Log.selection.notice("clipboard reads are denied by the system pasteboard access policy")
            }
            return nil
        }
        return pasteboard.string(forType: .string)
    }
}
