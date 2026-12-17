// PasteboardCopyEngine.swift
// OpenSelection
//
// Standalone clipboard capture engine: archives pasteboard types, runs a copy
// trigger, polls for a changeCount advance with non-empty string content, then
// restores the original items tagged with transient markers.
import AppKit
import Foundation
import os

@MainActor
public struct PasteboardCopyEngine {
    public typealias CopyTrigger = @MainActor () -> Void
    /// Answers whether it is safe to post a synthetic copy that will be delivered to the current key
    /// window. Defaults to the system overlay gate (see `CopyTriggerGate`).
    public typealias CopyAuthorization = @MainActor () -> Bool

    public typealias SafetyPolicy = PasteboardCopySafety.CaptureMode

    /// Test seam for physical copy observation; production also watches untagged key events.
    internal var userCopyObserved: @MainActor () -> Bool = { false }

    private let configuration: SelectionConfiguration
    private let isCopyAuthorized: CopyAuthorization
    private let authorizationFailure: (@MainActor @Sendable () -> SelectionReadStatus?)?
    private let pasteboardAccess: PasteboardAccessPolicy
    private let safetyPolicy: SafetyPolicy?

    public init(
        configuration: SelectionConfiguration = .default,
        authorizationFailure: (@MainActor @Sendable () -> SelectionReadStatus?)? = nil,
        isCopyAuthorized: @escaping CopyAuthorization = {
            !CopyTriggerGate.isForeignOverlayPresent(at: NSEvent.mouseLocation)
        },
        pasteboardAccess: PasteboardAccessPolicy = PasteboardAccessPolicy(),
        safetyPolicy: SafetyPolicy? = nil
    ) {
        self.authorizationFailure = authorizationFailure
        self.configuration = configuration
        self.isCopyAuthorized = isCopyAuthorized
        self.pasteboardAccess = pasteboardAccess
        self.safetyPolicy = safetyPolicy
    }

    /// Runs `trigger` between archiving the pasteboard and polling for a change.
    @MainActor
    /// Compatibility projection for callers that only need text.
    public func capture(pasteboard: NSPasteboard = .general, timeout: TimeInterval? = nil,
                        restoreDelay: TimeInterval? = nil, trigger: CopyTrigger) async -> SelectionResult? {
        await captureResponse(pasteboard: pasteboard, timeout: timeout, restoreDelay: restoreDelay, trigger: trigger).result
    }

    public func captureResponse(
        pasteboard: NSPasteboard = .general,
        timeout: TimeInterval? = nil,
        restoreDelay: TimeInterval? = nil,
        priority: PasteboardOperationPriority = .backgroundCapture,
        trigger: CopyTrigger
    ) async -> SelectionReadResponse {
        await captureResponse(pasteboard: pasteboard, timeout: timeout, restoreDelay: restoreDelay,
                              priority: priority, asyncTrigger: { trigger() })
    }

    /// Explicit action-time reads can await a menu command while retaining clipboard ownership.
    public func captureResponse(
        pasteboard: NSPasteboard = .general,
        timeout: TimeInterval? = nil,
        restoreDelay: TimeInterval? = nil,
        priority: PasteboardOperationPriority = .backgroundCapture,
        asyncTrigger: @MainActor () async -> Void
    ) async -> SelectionReadResponse {
        let trace = SelectionTrace.current
        let phaseStart = trace?.elapsedMicros ?? 0
        defer { if let trace { trace.addMetric("copyCaptureMicros", trace.elapsedMicros - phaseStart) } }
        // Refuse before posting anything: a key window owned by another app means the synthetic ⌘C
        // would fire that overlay's shortcut and tear it down instead of reaching the target app.
        if Task.isCancelled { return SelectionReadResponse(status: .cancelled) }
        guard isCopyAuthorized() else {
            DiagnosticsHub.shared.log(.trace, .pasteboard, "copy engine suppressed, foreign overlay owns key window")
            return SelectionReadResponse(status: authorizationFailure?() ?? .copyBlocked)
        }

        let effectiveSafety = safetyPolicy ?? (priority == .userAction ? .explicit : .automatic)
        switch PasteboardCopySafety.evaluateCaptureSafety(
            mode: effectiveSafety,
            access: pasteboardAccess,
            pasteboard: pasteboard
        ) {
        case .allowed:
            break
        case .deniedByAccessPolicy:
            DiagnosticsHub.shared.log(.info, .pasteboard, "copy engine withheld, clipboard reads denied by access policy")
            return SelectionReadResponse(status: authorizationFailure?() ?? .copyBlocked)
        case .blockedBySlowTypes(let matched):
            DiagnosticsHub.shared.log(.info, .pasteboard, "copy engine withheld, slow or lazy pasteboard types declared", fields: [
                "types": .token(matched.map(\.rawValue).joined(separator: ","))
            ])
            return SelectionReadResponse(status: authorizationFailure?() ?? .copyBlocked)
        case .allowedWithSlowTypes(let matched):
            DiagnosticsHub.shared.log(.debug, .pasteboard, "explicit copy proceeding despite slow pasteboard types", fields: [
                "types": .token(matched.map(\.rawValue).joined(separator: ","))
            ])
        }

        let acquired: PasteboardSession?
        if priority == .userAction {
            acquired = try? await PasteboardCoordinator.shared.acquireSession(priority: priority, pasteboard: pasteboard)
        } else {
            acquired = PasteboardCoordinator.shared.beginSession(priority: priority, pasteboard: pasteboard)
        }
        guard let session = acquired else {
            DiagnosticsHub.shared.log(.trace, .pasteboard, "copy engine suppressed, active higher-priority pasteboard session")
            return SelectionReadResponse(status: Task.isCancelled ? .cancelled : .busy)
        }
        let initialChangeCount = pasteboard.changeCount

        // Watch for the user's own ⌘C/⌘X while the synthetic copy is in flight. Our posted events
        // carry `KeyboardEventPoster.syntheticEventTag`; anything untagged is the user, so the
        // clipboard they just filled must never be clobbered by the snapshot restore below.
        let userCopied = OSAllocatedUnfairLock(initialState: false)
        let keyMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.keyDown]) { event in
            guard event.modifierFlags.contains(.command),
                  event.keyCode == 0x08 || event.keyCode == 0x07,   // kVK_ANSI_C / kVK_ANSI_X
                  event.cgEvent?.getIntegerValueField(.eventSourceUserData)
                      != KeyboardEventPoster.syntheticEventTag
            else { return }
            userCopied.withLock { $0 = true }
        }
        defer { if let keyMonitor { NSEvent.removeMonitor(keyMonitor) } }

        guard !session.isCancelled else { return SelectionReadResponse(status: .cancelled) }
        guard !Task.isCancelled, isCopyAuthorized() else {
            session.commitPermanent()
            return SelectionReadResponse(status: Task.isCancelled ? .cancelled : (authorizationFailure?() ?? .copyBlocked))
        }

        defer {
            PasteboardCoordinator.shared.markCaptureFinished(for: session)
        }
        trace?.recordClipboardRestored(false)
        PasteboardCoordinator.shared.markCopyPosted(for: session)
        await asyncTrigger()

        let resolvedTimeout = timeout ?? Self.pollingTimeout(for: NSWorkspace.shared.frontmostApplication?.bundleIdentifier, configuration: configuration)
        let pollInterval: TimeInterval = 0.001
        // The response window covers a healthy copy. The grace catches a source that copies just
        // after it (first copy after a focus/IPC settle, a busy renderer): reading it inside this
        // bounded extension restores the user's clipboard instead of leaving the selection behind.
        let deadline = Date().addingTimeInterval(resolvedTimeout + configuration.lateCopyGrace)
        var result: SelectionResult?
        // changeCount captured the instant our own synthetic copy was read. The user-copy bail-out
        // below needs it to tell "the user copied something" (their content is now on the pasteboard
        // — leave it alone) from "the user pressed ⌘C and it copied nothing" (the pasteboard still
        // holds OUR synthetic copy, so the snapshot must be restored or their clipboard is lost).
        var postCopyCount: Int?

        // Drain an already-posted copy even if its caller cancels; queued writes must
        // not overtake the target app's bounded copy-response window.
        while Date() < deadline && !session.isCancelled {
            // The user pressed ⌘C/⌘X while our copy was in flight. Bail either way, but only restore
            // when the pasteboard provably still holds our own copy: an untagged keydown does not
            // guarantee a clipboard write (no selection, or an app that ignores the shortcut), and
            // skipping the restore in that case would replace the user's clipboard with our
            // synthetic selection.
            if (userCopied.withLock({ $0 }) || userCopyObserved()) {
                if Self.shouldRestoreAfterUserCopy(changeCount: pasteboard.changeCount, postCopyCount: postCopyCount) {
                    session.restoreImmediately()
                    trace?.recordClipboardRestored(session.didRestore)
                } else {
                    session.commitPermanent()
                }
                return SelectionReadResponse(status: .copyBlocked)
            }

            if pasteboard.changeCount != initialChangeCount {
                if let candidate = pasteboard.string(forType: .string),
                   Self.hasSelection(candidate) {
                    PasteboardCoordinator.shared.markDirty(for: session)
                    // Extract raw pasteboard data synchronously and restore the original items IMMEDIATELY.
                    // This shrinks the clipboard exposure window down to sub-millisecond microseconds,
                    // preventing third-party clipboard managers (Maccy, Paste, etc.) from intercepting
                    // the synthetic copy before the previous clipboard content is restored.
                    let rawHTML = pasteboard.string(forType: .html)
                    let rawRTFData = pasteboard.data(forType: .rtf)
                    let rawRTFString = pasteboard.string(forType: .rtf)
                    let rawFlavors = Self.captureFlavors(from: pasteboard)
                    let observedCopyCount = pasteboard.changeCount
                    postCopyCount = observedCopyCount

                    // No suspension point may sit between reading the synthetic copy and restoring the
                    // snapshot. While the unmarked copy is on the pasteboard a polling clipboard manager
                    // (Maccy reads changeCount every 0.5s) can record it as a ghost history entry, and any
                    // grace window here scales that ghost rate directly: 30ms / 0.5s ≈ 6%. The user-copy
                    // guard is therefore evaluated synchronously — a real ⌘C/⌘X bumps the changeCount (and
                    // the monitor above flags the untagged event even when it races ours), so restoring
                    // the instant after the read keeps the exposure down to microseconds.
                    //
                    // An untagged ⌘C/⌘X that copied *nothing* leaves the changeCount untouched, so it
                    // falls through to the restore below: the pasteboard still holds our synthetic copy,
                    // and bailing out would leave it there in place of the user's clipboard. A user copy
                    // that really landed advanced the changeCount and takes the bail-out instead.
                    guard pasteboard.changeCount == observedCopyCount else {
                        DiagnosticsHub.shared.log(.trace, .pasteboard, "copy engine external copy detected, leaving clipboard untouched")
                        session.commitPermanent()
                        return SelectionReadResponse(status: .copyBlocked)
                    }

                    PasteboardCoordinator.shared.recordOwnedWrite(changeCount: observedCopyCount, for: session)
                    session.restoreImmediately(expectedChangeCount: observedCopyCount)
                    trace?.recordClipboardRestored(session.didRestore)
                    if Task.isCancelled { return SelectionReadResponse(status: .cancelled) }
                    guard isCopyAuthorized() else { return SelectionReadResponse(status: authorizationFailure?() ?? .copyBlocked) }

                    // Post-process HTML/RTF in memory now that the pasteboard is safely restored
                    let html = rawHTML ?? rawRTFData.flatMap(Self.htmlFromRTFData)
                    let rtf = rawRTFData.flatMap(RichTextCoding.string(from:))
                        ?? rawRTFString
                        ?? rawHTML.flatMap(Self.rtfFromHTML)

                    result = SelectionResult(
                        text: candidate,
                        bounds: nil,
                        html: html,
                        rtf: rtf,
                        flavors: rawFlavors,
                        strategy: .keyboardCopy,
                        isEditable: false
                    )
                    break
                }
            }
            let poll = Task { try? await Task.sleep(nanoseconds: UInt64(pollInterval * 1_000_000_000)) }
            _ = await poll.value
        }

        guard let result else {
            let changeCount = pasteboard.changeCount
            let userCopyLanded = (userCopied.withLock({ $0 }) || userCopyObserved())
                && !Self.shouldRestoreAfterUserCopy(changeCount: changeCount, postCopyCount: postCopyCount)
            if !session.isCancelled {
                if changeCount != initialChangeCount, !userCopyLanded {
                    DiagnosticsHub.shared.log(.trace, .pasteboard, "copy engine found no text within deadline, restoring snapshot")
                    PasteboardCoordinator.shared.recordOwnedWrite(changeCount: changeCount, for: session)
                    session.restoreImmediately(expectedChangeCount: changeCount)
                    trace?.recordClipboardRestored(session.didRestore)
                } else {
                    session.commitPermanent()
                }
            }
            let status: SelectionReadStatus = Task.isCancelled ? .cancelled
                : session.isCancelled ? .copyBlocked
                : authorizationFailure?() ?? (userCopyLanded ? .copyBlocked : (changeCount == initialChangeCount ? .timedOut : .noSelection))
            return SelectionReadResponse(status: status)
        }

        return SelectionReadResponse(result: result, status: .selection)
    }

    /// Whether the snapshot must be restored after a user ⌘C/⌘X was observed mid-grab.
    ///
    /// An untagged copy keydown does not guarantee a clipboard write: with nothing selected, or in an
    /// app that ignores the shortcut, the pasteboard is untouched and still holds OUR synthetic copy.
    /// Bailing out without a restore in that case silently replaces the user's clipboard with our
    /// selection. So restore whenever nothing has landed since we read our own copy. When the user
    /// really did copy — the changeCount advanced past our read, or we never saw our copy land at
    /// all — their content is on the pasteboard and must be left alone.
    static func shouldRestoreAfterUserCopy(changeCount: Int, postCopyCount: Int?) -> Bool {
        guard let postCopyCount else { return false }
        return changeCount == postCopyCount
    }

    /// Applies the restore half of that decision to the pasteboard. Returns whether the snapshot was
    /// restored. Internal rather than private so the restore-vs-leave contract is testable directly,
    /// without racing a real untagged key event to set the flag.
    @discardableResult
    static func restoreAfterUserCopyIfNeeded(
        changeCount: Int,
        postCopyCount: Int?,
        snapshot: PasteboardSnapshot,
        pasteboard: NSPasteboard
    ) -> Bool {
        guard shouldRestoreAfterUserCopy(changeCount: changeCount, postCopyCount: postCopyCount) else {
            DiagnosticsHub.shared.log(.trace, .pasteboard, "copy engine user copied during grab, leaving clipboard untouched")
            return false
        }
        snapshot.restore(to: pasteboard, transientMarkers: true)
        DiagnosticsHub.shared.log(.trace, .pasteboard, "copy engine user copy wrote nothing, restored snapshot over stale copy")
        return true
    }

    /// Per-app copy polling timeout. Browsers and Electron apps need more time for multi-process IPC clipboard operations to stabilize.
    public static func pollingTimeout(
        for bundleID: String?,
        configuration: SelectionConfiguration = .default
    ) -> TimeInterval {
        guard let bundleID else { return configuration.pasteboardCopyTimeout }
        if isMultiProcess(bundleID) {
            return configuration.safariPasteboardCopyTimeout
        }
        return configuration.pasteboardCopyTimeout
    }

    public static func isMultiProcess(_ bundleID: String) -> Bool {
        AppMatching.isMultiProcess(bundleID)
    }

    public static func isBrowser(_ bundleID: String) -> Bool {
        AppMatching.isBrowser(bundleID)
    }

    /// Returns `true` only when `text` is non-nil and contains visible, substantial characters.
    public static func hasSelection(_ text: String?) -> Bool {
        TextSanitizer.isSubstantial(text)
    }

    /// Pasteboard types read eagerly when capturing a selection's flavors.
    ///
    /// Deliberately an allowlist, not "every declared type". A type backed by a data provider is
    /// fetched cross-process and synchronously, so reading it while the *unmarked* synthetic copy is
    /// still on the pasteboard holds that content exposed for as long as the provider takes —
    /// reopening exactly the ghost-entry window the read-then-restore ordering exists to close, and
    /// invisibly to the in-process ghost test (which can only sample at suspension points). Only
    /// types that are already materialized are read: the text/rich-text formats OpenClip acts on and
    /// the app-private representation it round-trips (Notes checklists). A promised type is left to
    /// the snapshot restore rather than blocking the capture.
    static let eagerFlavorTypes: Set<NSPasteboard.PasteboardType> = [
        .string, .html, .rtf, .rtfd, .pdf,
        NSPasteboard.PasteboardType("public.tab-separated-text"),
        NSPasteboard.PasteboardType("com.apple.notes.richtext")
    ]

    /// Captures the eagerly-materialized types on the pasteboard's first item as raw bytes, excluding
    /// the transient/auto-generated markers OpenSelection writes. Preserving these is what lets
    /// app-private representations (Notes checklists, etc.) survive a copy→paste round trip.
    static func captureFlavors(from pasteboard: NSPasteboard) -> [PasteboardFlavor] {
        guard let item = pasteboard.pasteboardItems?.first else { return [] }
        let ignored: Set<NSPasteboard.PasteboardType> = [
            PasteboardSnapshot.transientType,
            PasteboardSnapshot.autoGeneratedType,
            PasteboardSnapshot.concealedType,
            PasteboardSnapshot.modifiedType
        ]
        return item.types.compactMap { type in
            guard !ignored.contains(type),
                  eagerFlavorTypes.contains(type),
                  let data = item.data(forType: type) else { return nil }
            return PasteboardFlavor(type: type.rawValue, data: data)
        }
    }

    /// Converts raw RTF bytes into HTML.
    private static func htmlFromRTFData(_ rtfData: Data) -> String? {
        guard let attributed = NSAttributedString(rtf: rtfData, documentAttributes: nil),
              let htmlData = try? attributed.data(
                  from: NSRange(location: 0, length: attributed.length),
                  documentAttributes: [.documentType: NSAttributedString.DocumentType.html]
              ) else { return nil }
        return String(data: htmlData, encoding: .utf8)
    }

    /// Converts an HTML string into an RTF string (see `RichTextCoding` for the byte bridge).
    private static func rtfFromHTML(_ html: String) -> String? {
        guard let data = html.data(using: .utf8),
              let attributed = try? NSAttributedString(
                  data: data,
                  options: [
                      .documentType: NSAttributedString.DocumentType.html,
                      .characterEncoding: String.Encoding.utf8.rawValue
                  ],
                  documentAttributes: nil
              ),
              let rtfData = try? attributed.data(
                  from: NSRange(location: 0, length: attributed.length),
                  documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf]
              ) else { return nil }
        return RichTextCoding.string(from: rtfData)
    }
}
