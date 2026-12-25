// PasteboardCopyEngine.swift
// OpenSelection
//
// Clipboard capture engine: archives pasteboard types, runs a copy trigger,
// polls for a changeCount advance with substantial string content, then restores
// the original items tagged with transient markers.
internal import AppKit
internal import Foundation
internal import OpenSelectionCore
internal import os

@MainActor
internal struct PasteboardCopyEngine {
    typealias CopyTrigger = @MainActor () -> Void
    typealias CopyAuthorization = @MainActor () -> Bool
    typealias SafetyPolicy = PasteboardCopySafety.CaptureMode

    /// Grace window after `changeCount` advances with non-substantial text so two-phase writers
    /// (e.g. transient `""` followed by real text) can still land without stalling the full deadline.
    static let nonSubstantialCopySettle: Duration = .milliseconds(80)

    /// Test seam for physical copy observation.
    var userCopyObserved: @MainActor () -> Bool = { false }

    private let configuration: InternalConfiguration
    private let coordinator: PasteboardCoordinator
    private let isCopyAuthorized: CopyAuthorization
    private let authorizationFailure: (@MainActor @Sendable () -> InternalReadStatus?)?
    private let pasteboardAccess: PasteboardAccessPolicy
    private let safetyPolicy: SafetyPolicy?
    private let safetyDecision: PasteboardCopySafety.CaptureDecision?
    private let safetyDecisionProvider: (@MainActor () -> PasteboardCopySafety.CaptureDecision)?
    private let diagnostics: (any DiagnosticSink)?

    init(
        configuration: InternalConfiguration = .default,
        coordinator: PasteboardCoordinator = PasteboardCoordinator(),
        authorizationFailure: (@MainActor @Sendable () -> InternalReadStatus?)? = nil,
        isCopyAuthorized: @escaping CopyAuthorization = {
            !CopyTriggerGate.isForeignOverlayPresent(at: NSEvent.mouseLocation)
        },
        pasteboardAccess: PasteboardAccessPolicy = PasteboardAccessPolicy(),
        safetyPolicy: SafetyPolicy? = nil,
        safetyDecision: PasteboardCopySafety.CaptureDecision? = nil,
        safetyDecisionProvider: (@MainActor () -> PasteboardCopySafety.CaptureDecision)? = nil,
        diagnostics: (any DiagnosticSink)? = nil
    ) {
        self.configuration = configuration
        self.coordinator = coordinator
        self.authorizationFailure = authorizationFailure
        self.isCopyAuthorized = isCopyAuthorized
        self.pasteboardAccess = pasteboardAccess
        self.safetyPolicy = safetyPolicy
        self.safetyDecision = safetyDecision
        self.safetyDecisionProvider = safetyDecisionProvider
        self.diagnostics = diagnostics
    }

    func capture(
        pasteboard: NSPasteboard? = nil,
        timeout: TimeInterval? = nil,
        restoreDelay: TimeInterval? = nil,
        trigger: CopyTrigger
    ) async -> CapturedSelection? {
        await captureResponse(
            pasteboard: pasteboard,
            timeout: timeout,
            restoreDelay: restoreDelay,
            trigger: trigger
        ).result
    }

    func captureResponse(
        pasteboard: NSPasteboard? = nil,
        timeout: TimeInterval? = nil,
        restoreDelay: TimeInterval? = nil,
        priority: PasteboardPriority = .backgroundCapture,
        trigger: CopyTrigger
    ) async -> InternalReadResponse {
        await captureResponse(
            pasteboard: pasteboard,
            timeout: timeout,
            restoreDelay: restoreDelay,
            priority: priority,
            asyncTrigger: { trigger() }
        )
    }

    func captureResponse(
        pasteboard: NSPasteboard? = nil,
        timeout: TimeInterval? = nil,
        restoreDelay: TimeInterval? = nil,
        priority: PasteboardPriority = .backgroundCapture,
        asyncTrigger: @MainActor () async -> Void
    ) async -> InternalReadResponse {
        let board = pasteboard ?? configuration.pasteboard
        let trace = SelectionTrace.current
        let phaseStart = trace?.elapsedMicros ?? 0
        defer { if let trace { trace.addMetric("copyCaptureMicros", trace.elapsedMicros - phaseStart) } }

        if Task.isCancelled { return InternalReadResponse(status: .cancelled) }
        guard isCopyAuthorized() else {
            let failure = authorizationFailure?() ?? .overlayActive
            SelectionTrace.emit(
                to: diagnostics,
                .debug,
                .pasteboard,
                "copy engine suppressed before safety check",
                fields: ["reason": .staticToken(SelectionTrace.statusToken(failure))]
            )
            return InternalReadResponse(status: failure)
        }

        let decision = evaluateSafetyDecision(priority: priority, board: board)
        switch decision {
        case .allowed:
            break
        case .deniedByAccessPolicy:
            SelectionTrace.emit(
                to: diagnostics,
                .info,
                .pasteboard,
                "copy engine withheld, clipboard reads denied by access policy",
                fields: ["reason": .blockReason(.pasteboardDenied)]
            )
            return InternalReadResponse(status: .pasteboardDenied)
        case .blockedBySlowTypes(let matched):
            let slowTypes = Array(Set(matched.map(\.rawValue))).sorted().joined(separator: ",")
            SelectionTrace.emit(
                to: diagnostics,
                .info,
                .pasteboard,
                "copy engine withheld, slow or lazy pasteboard types declared",
                fields: [
                    "reason": .blockReason(.slowPasteboard),
                    "slowTypes": .privateToken(slowTypes)
                ]
            )
            return InternalReadResponse(status: .slowPasteboard)
        case .allowedWithSlowTypes(let matched):
            let slowTypes = Array(Set(matched.map(\.rawValue))).sorted().joined(separator: ",")
            SelectionTrace.emit(
                to: diagnostics,
                .debug,
                .pasteboard,
                "explicit copy proceeding despite slow pasteboard types",
                fields: ["slowTypes": .privateToken(slowTypes)]
            )
        }

        let acquired: PasteboardSession?
        if priority == .userAction {
            acquired = try? await coordinator.acquireSession(priority: priority, pasteboard: board)
        } else if let session = coordinator.beginSession(priority: priority, pasteboard: board) {
            acquired = session
        } else if coordinator.hasExclusiveBackgroundCapture(on: board), !Task.isCancelled {
            let waitTimeout = timeout ?? Self.pollingTimeout(
                for: NSWorkspace.shared.frontmostApplication?.bundleIdentifier,
                configuration: configuration
            )
            let waitDeadline = AXDeadlineRunner.deadline(after: waitTimeout + configuration.lateCopyGrace)
            acquired = await coordinator.waitForBackgroundCaptureSlot(on: board, deadline: waitDeadline)
        } else {
            acquired = nil
        }
        guard let session = acquired else {
            SelectionTrace.emit(to: diagnostics, .debug, .pasteboard, "copy engine suppressed, active higher-priority pasteboard session")
            return InternalReadResponse(status: Task.isCancelled ? .cancelled : .busy)
        }
        let initialChangeCount = board.changeCount

        let userCopied = OSAllocatedUnfairLock(initialState: false)
        let keyMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.keyDown]) { event in
            guard event.modifierFlags.contains(.command),
                  event.keyCode == 0x08 || event.keyCode == 0x07,
                  event.cgEvent?.getIntegerValueField(.eventSourceUserData)
                      != KeyboardEventPoster.syntheticEventTag
            else { return }
            userCopied.withLock { $0 = true }
        }
        defer { if let keyMonitor { NSEvent.removeMonitor(keyMonitor) } }

        guard !session.isCancelled else { return InternalReadResponse(status: .cancelled) }
        guard !Task.isCancelled, isCopyAuthorized() else {
            session.commitPermanent()
            let status: InternalReadStatus = Task.isCancelled ? .cancelled : (authorizationFailure?() ?? .copyBlocked)
            if status != .cancelled {
                SelectionTrace.emit(
                    to: diagnostics,
                    .debug,
                    .pasteboard,
                    "copy engine unauthorized before trigger",
                    fields: ["reason": .staticToken(SelectionTrace.statusToken(status))]
                )
            }
            return InternalReadResponse(status: status)
        }

        defer {
            coordinator.markCaptureFinished(for: session)
        }
        trace?.recordClipboardRestored(false)
        coordinator.markCopyPosted(for: session)
        await asyncTrigger()
        if (Task.isCancelled || !isCopyAuthorized()), board.changeCount == initialChangeCount {
            session.commitPermanent()
            let status: InternalReadStatus = Task.isCancelled ? .cancelled : (authorizationFailure?() ?? .copyBlocked)
            if status != .cancelled {
                SelectionTrace.emit(
                    to: diagnostics,
                    .debug,
                    .pasteboard,
                    "copy engine unauthorized after trigger",
                    fields: ["reason": .staticToken(SelectionTrace.statusToken(status))]
                )
            }
            return InternalReadResponse(status: status)
        }

        let resolvedTimeout = timeout ?? Self.pollingTimeout(
            for: NSWorkspace.shared.frontmostApplication?.bundleIdentifier,
            configuration: configuration
        )
        let pollInterval: TimeInterval = 0.001
        let deadline = AXDeadlineRunner.deadline(after: resolvedTimeout + configuration.lateCopyGrace)
        var result: CapturedSelection?
        var postCopyCount: Int?
        var nonSubstantialObservedAt: ContinuousClock.Instant?

        while ContinuousClock.now < deadline && !session.isCancelled {
            if userCopied.withLock({ $0 }) || userCopyObserved() {
                if Self.shouldRestoreAfterUserCopy(changeCount: board.changeCount, postCopyCount: postCopyCount) {
                    session.restoreImmediately()
                    trace?.recordClipboardRestored(session.didRestore)
                } else {
                    session.commitPermanent()
                }
                SelectionTrace.emit(
                    to: diagnostics,
                    .debug,
                    .pasteboard,
                    "copy engine aborted, user copy observed",
                    fields: ["reason": .staticToken("userCopyObserved")]
                )
                return InternalReadResponse(status: .copyBlocked)
            }

            if board.changeCount != initialChangeCount {
                if let candidate = board.string(forType: .string),
                   Self.hasSelection(candidate) {
                    coordinator.markDirty(for: session)
                    // Extract raw pasteboard data synchronously and restore immediately to prevent
                    // polling clipboard managers from recording the synthetic copy.
                    let rawHTML = board.string(forType: .html)
                    let rawRTFData = board.data(forType: .rtf)
                    let rawFlavors = Self.captureFlavors(from: board)
                    let observedCopyCount = board.changeCount
                    postCopyCount = observedCopyCount

                    guard board.changeCount == observedCopyCount else {
                        SelectionTrace.emit(to: diagnostics, .debug, .pasteboard, "copy engine external copy detected, leaving clipboard untouched")
                        session.commitPermanent()
                        return InternalReadResponse(status: .copyBlocked)
                    }

                    coordinator.recordOwnedWrite(changeCount: observedCopyCount, for: session)
                    session.restoreImmediately(expectedChangeCount: observedCopyCount)
                    trace?.recordClipboardRestored(session.didRestore)
                    if Task.isCancelled { return InternalReadResponse(status: .cancelled) }
                    guard isCopyAuthorized() else {
                        let status = authorizationFailure?() ?? .copyBlocked
                        SelectionTrace.emit(
                            to: diagnostics,
                            .debug,
                            .pasteboard,
                            "copy engine unauthorized after restore",
                            fields: ["reason": .staticToken(SelectionTrace.statusToken(status))]
                        )
                        return InternalReadResponse(status: status)
                    }

                    let html = rawHTML ?? rawRTFData.flatMap(Self.htmlFromRTFData)
                    let rtfData = rawRTFData ?? rawHTML.flatMap(Self.rtfDataFromHTML)

                    result = CapturedSelection(
                        text: candidate,
                        bounds: nil,
                        html: html,
                        rtfData: rtfData,
                        flavors: rawFlavors,
                        strategy: .keyboardCopy,
                        isEditable: false
                    )
                    break
                }
                if let observedAt = nonSubstantialObservedAt {
                    if ContinuousClock.now - observedAt >= Self.nonSubstantialCopySettle {
                        break
                    }
                } else {
                    nonSubstantialObservedAt = ContinuousClock.now
                }
            }
            let poll = Task { try? await Task.sleep(nanoseconds: UInt64(pollInterval * 1_000_000_000)) }
            _ = await poll.value
        }

        guard let result else {
            let changeCount = board.changeCount
            let userCopyLanded = (userCopied.withLock({ $0 }) || userCopyObserved())
                && !Self.shouldRestoreAfterUserCopy(changeCount: changeCount, postCopyCount: postCopyCount)
            if !session.isCancelled {
                if changeCount != initialChangeCount, !userCopyLanded {
                    SelectionTrace.emit(to: diagnostics, .debug, .pasteboard, "copy engine found no text within deadline, restoring snapshot")
                    coordinator.recordOwnedWrite(changeCount: changeCount, for: session)
                    session.restoreImmediately(expectedChangeCount: changeCount)
                    trace?.recordClipboardRestored(session.didRestore)
                } else {
                    session.commitPermanent()
                }
            }
            let status: InternalReadStatus = Task.isCancelled ? .cancelled
                : session.isCancelled ? .copyBlocked
                : authorizationFailure?() ?? (userCopyLanded ? .copyBlocked : (changeCount == initialChangeCount ? .timedOut : .noSelection))
            if status == .copyBlocked {
                let reason: DiagnosticEvent.StaticToken = session.isCancelled ? "sessionCancelled"
                    : userCopyLanded ? "userCopyLanded"
                    : "authorizationFailure"
                SelectionTrace.emit(
                    to: diagnostics,
                    .debug,
                    .pasteboard,
                    "copy engine ended without selection",
                    fields: ["reason": .staticToken(reason)]
                )
            }
            return InternalReadResponse(status: status)
        }

        return InternalReadResponse(result: result, status: .selection)
    }

    private func evaluateSafetyDecision(
        priority: PasteboardPriority,
        board: NSPasteboard
    ) -> PasteboardCopySafety.CaptureDecision {
        if let safetyDecisionProvider {
            return safetyDecisionProvider()
        }
        let effectiveSafety = safetyPolicy ?? (priority == .userAction ? .explicit : .automatic)
        let live = PasteboardCopySafety.evaluateCaptureSafety(
            mode: effectiveSafety,
            access: pasteboardAccess,
            pasteboard: board
        )
        guard let safetyDecision else { return live }
        switch safetyDecision {
        case .deniedByAccessPolicy, .blockedBySlowTypes:
            return live.allowsCapture ? safetyDecision : live
        case .allowed, .allowedWithSlowTypes:
            return live
        }
    }

    static func shouldRestoreAfterUserCopy(changeCount: Int, postCopyCount: Int?) -> Bool {
        guard let postCopyCount else { return false }
        return changeCount == postCopyCount
    }

    @discardableResult
    static func restoreAfterUserCopyIfNeeded(
        changeCount: Int,
        postCopyCount: Int?,
        snapshot: PasteboardSnapshot,
        pasteboard: NSPasteboard,
        diagnostics: (any DiagnosticSink)? = nil
    ) -> Bool {
        guard shouldRestoreAfterUserCopy(changeCount: changeCount, postCopyCount: postCopyCount) else {
            SelectionTrace.emit(to: diagnostics, .debug, .pasteboard, "copy engine user copied during grab, leaving clipboard untouched")
            return false
        }
        snapshot.restore(to: pasteboard, transientMarkers: true)
        SelectionTrace.emit(to: diagnostics, .debug, .pasteboard, "copy engine user copy wrote nothing, restored snapshot over stale copy")
        return true
    }

    static func pollingTimeout(
        for bundleID: String?,
        isBrowser: Bool? = nil,
        configuration: InternalConfiguration = .default
    ) -> TimeInterval {
        if isBrowser == true {
            return configuration.multiProcessCopyTimeout
        }
        guard let bundleID else { return configuration.pasteboardCopyTimeout }
        if isMultiProcess(bundleID, isBrowser: isBrowser) {
            return configuration.multiProcessCopyTimeout
        }
        return configuration.pasteboardCopyTimeout
    }

    static func isMultiProcess(_ bundleID: String, isBrowser: Bool? = nil) -> Bool {
        AppCatalog.isMultiProcess(bundleID, isBrowser: isBrowser)
    }

    static func isBrowser(_ bundleID: String) -> Bool {
        AppCatalog.isBrowser(bundleID: bundleID)
    }

    static func hasSelection(_ text: String?) -> Bool {
        TextSanitizer.isSubstantial(text)
    }

    static let eagerFlavorTypes: Set<NSPasteboard.PasteboardType> = [
        .string, .html, .rtf, .rtfd, .pdf,
        NSPasteboard.PasteboardType("public.tab-separated-text"),
        NSPasteboard.PasteboardType("com.apple.notes.richtext")
    ]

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

    private static func htmlFromRTFData(_ rtfData: Data) -> String? {
        guard let attributed = NSAttributedString(rtf: rtfData, documentAttributes: nil),
              let htmlData = try? attributed.data(
                  from: NSRange(location: 0, length: attributed.length),
                  documentAttributes: [.documentType: NSAttributedString.DocumentType.html]
              ) else { return nil }
        return String(data: htmlData, encoding: .utf8)
    }

    private static func rtfDataFromHTML(_ html: String) -> Data? {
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
        return rtfData
    }
}
