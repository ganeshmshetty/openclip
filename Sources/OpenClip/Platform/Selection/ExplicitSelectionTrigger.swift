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
        let selectionCenter: SelectionCenter
        let captureSelection: (@MainActor (NSRunningApplication) async -> CaptureOutcome)?
        let pasteboardAccessProvider: @MainActor () -> PasteboardAccess
        let clipboardPasteboard: NSPasteboard
        let didLogPasteboardDenied: Bool
        let updatePasteboardDeniedFlag: @MainActor (_ didLogDenied: Bool) -> Void
        let policyResolver: @MainActor (TargetApp) -> AppPolicyContext
        let documentURLProvider: @MainActor (NSRunningApplication) async -> URL?
        let currentMouseLocation: @MainActor () -> CGPoint
        let now: @MainActor () -> Date
        let isAuthorized: @MainActor (_ frontApp: NSRunningApplication, _ requiredPID: pid_t, _ generation: UInt64?) -> Bool
        let deniedStatus: @MainActor (_ frontApp: NSRunningApplication) -> SelectionTriggerStatus
        let allowsCachedClipboardFallback: Bool
        let probePasteWhenCachedCanPasteMissing: Bool
        let allowsClipboardFallback: Bool
        let allowsEmptyText: Bool
        let onClipboardFallback: (@MainActor (_ changeCount: Int, _ text: String) -> Void)?
    }

    static func collect(_ request: Request) async -> SelectionTriggerResponse {
        let generation = request.selectionMonitor?.selectionGeneration
        guard !Task.isCancelled, let frontApp = request.frontmostApp else {
            return SelectionTriggerResponse(status: Task.isCancelled ? .cancelled : .policyBlocked)
        }

        let requiredPID = request.requestedPID ?? frontApp.processIdentifier
        let isTriggerAuthorized: @MainActor () -> Bool = {
            !Task.isCancelled && request.isAuthorized(frontApp, requiredPID, generation)
        }

        var retrievalTraceID: UInt64?
        func denied() -> SelectionTriggerResponse {
            let status: SelectionTriggerStatus = Task.isCancelled
                ? .cancelled
                : request.deniedStatus(frontApp)
            return SelectionTriggerResponse(status: status, traceID: retrievalTraceID)
        }

        guard isTriggerAuthorized() else { return denied() }

        let targetApp = TargetApp(frontApp)
        var policy = request.policyResolver(targetApp)
        if WebsitePolicyGate.mayCheckDisabledWebsite(bundleID: targetApp.bundleID, policy: policy) {
            let url = await request.documentURLProvider(frontApp)
            guard isTriggerAuthorized() else { return denied() }
            policy = request.policyResolver(targetApp)
            if policy.disabled || WebsitePolicyGate.isDisabled(url: url, policy: policy) {
                return SelectionTriggerResponse(status: .policyBlocked)
            }
        }

        if let monitored = await request.selectionMonitor?.currentSelection(for: targetApp) {
            guard isTriggerAuthorized() else { return denied() }
            let text = monitored.context.text
            let cacheAllowed = request.allowsCachedClipboardFallback || !monitored.context.isClipboardFallback
            if cacheAllowed,
               Constants.isSubstantialText(text),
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
        policy = request.policyResolver(targetApp)
        guard !policy.disabled else { return denied() }
        let probeTask = request.popupController?.preparePasteProbe(for: frontApp, policy: policy)

        var didLogDenied = request.didLogPasteboardDenied
        let accessStatus = request.pasteboardAccessProvider()
        if accessStatus == .denied && !didLogDenied {
            didLogDenied = true
            Log.selection.notice("automatic copy withheld: clipboard reads are denied by the system pasteboard access policy")
        }
        request.updatePasteboardDeniedFlag(didLogDenied)

        let outcome: CaptureOutcome = if let captureSelection = request.captureSelection {
            await captureSelection(frontApp)
        } else {
            await request.selectionCenter.capture(in: frontApp, mode: .explicit, formats: .text)
        }

        guard isTriggerAuthorized() else { return denied() }

        var retrievedText = ""
        var selectionBounds: CGRect?
        var selectionHTML: String?
        var selectionRTF: String?
        var selectionFlavors: [PasteboardFlavor] = []
        var isEditable = false
        var usedKeyboardCopy = false

        let readStatus = SelectionTriggerStatus(outcome: outcome)
        switch outcome {
        case .selected(let selection):
            retrievalTraceID = selection.traceID
            retrievedText = selection.text
            selectionBounds = selection.bounds
            selectionHTML = selection.rich?.html
            selectionRTF = selection.rich?.rtf.flatMap { String(data: $0, encoding: .utf8) }
            selectionFlavors = selection.rich?.flavors ?? []
            isEditable = selection.isEditable
            usedKeyboardCopy = selection.source == .copy && policy.usesKeyboardCopySurface(for: targetApp)
        case .blocked(.pasteboardDenied):
            if !didLogDenied {
                didLogDenied = true
                Log.selection.notice("automatic copy withheld: clipboard reads are denied by the system pasteboard access policy")
                request.updatePasteboardDeniedFlag(didLogDenied)
            }
        case .failed(.cancelled), .failed(.targetChanged), .blocked(.ruleDisabled), .blocked(.excludedApp), .failed(.busy):
            return SelectionTriggerResponse(status: readStatus)
        case .empty, .blocked, .failed:
            break
        }

        var isClipboardFallback = false
        if request.allowsClipboardFallback,
           retrievedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           accessStatus != .denied {
            let pasteboard = request.clipboardPasteboard
            let currentChangeCount = pasteboard.changeCount
            if let clipboard = readClipboardString(from: pasteboard, access: accessStatus, didLogDenied: &didLogDenied),
               !clipboard.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                retrievedText = clipboard
                isClipboardFallback = true
                request.onClipboardFallback?(currentChangeCount, clipboard)
                selectionHTML = pasteboard.string(forType: .html)
                selectionRTF = pasteboard.string(forType: .rtf)
                selectionFlavors = []
            }
            request.updatePasteboardDeniedFlag(didLogDenied)
        }

        if Task.isCancelled { return denied() }
        guard retrievedText.utf8.count <= Constants.maxTextLength else {
            return SelectionTriggerResponse(status: .tooLarge, retrievalStatus: readStatus, traceID: retrievalTraceID)
        }
        if !Constants.isSubstantialText(retrievedText) {
            guard request.allowsEmptyText else {
                return SelectionTriggerResponse(status: readStatus, retrievalStatus: readStatus, traceID: retrievalTraceID)
            }
            retrievedText = ""
            isClipboardFallback = false
            selectionHTML = nil
            selectionRTF = nil
            selectionFlavors = []
        }

        var context = SelectionContext(
            text: retrievedText,
            sourceApp: targetApp,
            cursorPosition: request.currentMouseLocation(),
            selectionBounds: selectionBounds,
            timestamp: request.now(),
            appPolicy: policy,
            isClipboardFallback: isClipboardFallback,
            html: selectionHTML,
            rtf: selectionRTF,
            flavors: selectionFlavors,
            selectionGeneration: generation,
            isEditable: isEditable,
            usedKeyboardCopy: usedKeyboardCopy,
            traceID: retrievalTraceID
        )
        let canPaste = await probeTask?.value
        context = context.with(pasteTargetAvailable: canPaste)
        guard isTriggerAuthorized() else { return denied() }
        return SelectionTriggerResponse(
            context: context,
            canPaste: canPaste,
            status: isClipboardFallback ? .clipboardFallback : (retrievedText.isEmpty ? .noSelection : .selection),
            retrievalStatus: readStatus,
            traceID: retrievalTraceID
        )
    }

    private static func readClipboardString(
        from pasteboard: NSPasteboard,
        access: PasteboardAccess,
        didLogDenied: inout Bool
    ) -> String? {
        guard access != .denied else {
            if !didLogDenied {
                didLogDenied = true
                Log.selection.notice("clipboard reads are denied by the system pasteboard access policy")
            }
            return nil
        }
        return pasteboard.string(forType: .string)
    }
}
