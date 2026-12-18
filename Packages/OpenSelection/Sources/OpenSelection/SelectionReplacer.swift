// SelectionReplacer.swift
// OpenSelection
//
// Replaces selection in an active application using direct AX text attribute
// mutation when editable, or non-destructive synthetic ⌘V pasteboard delivery.
internal import AppKit
internal import ApplicationServices
internal import Foundation
internal import OpenSelectionCore
internal import os

@MainActor
internal struct SelectionReplacer {
    typealias FocusedElementProvider = @Sendable (NSRunningApplication) -> AXUIElement?
    typealias DirectAXReplacer = @MainActor @Sendable (AXUIElement, String, (any DiagnosticSink)?) -> Bool
    typealias BoundedDirectAXReplacer = @MainActor @Sendable (pid_t, String) async -> DirectAXReplaceOutcome
    typealias KeyPoster = @MainActor @Sendable (CGKeyCode, CGEventFlags) -> Void
    typealias AppActivator = @MainActor @Sendable (NSRunningApplication) -> Void
    typealias TargetActiveChecker = @MainActor @Sendable (NSRunningApplication) async -> Bool
    typealias CanPasteProvider = @MainActor @Sendable (NSRunningApplication) async -> Bool?

    enum DirectAXReplaceOutcome: Sendable, Equatable {
        case replaced
        case notReplaced
        case unknownInFlight
    }

    private struct DirectAXWriteState: Sendable {
        enum Phase: Sendable {
            case notStarted
            case attempted
            case rejected
            case succeeded
        }
        var timedOut = false
        var phase: Phase = .notStarted
    }

    private static let axReplaceRunner = AXDeadlineRunner(label: "com.openselection.ax-replace")

    let configuration: InternalConfiguration
    let coordinator: PasteboardCoordinator
    let pasteboard: NSPasteboard
    let focusedElementProvider: FocusedElementProvider?
    let directAXReplacer: DirectAXReplacer?
    let boundedDirectAXReplacer: BoundedDirectAXReplacer?
    let keyPoster: KeyPoster
    let appActivator: AppActivator
    let targetActiveChecker: TargetActiveChecker
    let pasteProbe: PasteAvailabilityProbe
    let canPasteProvider: CanPasteProvider?
    let diagnostics: (any DiagnosticSink)?

    init(
        configuration: InternalConfiguration = .default,
        coordinator: PasteboardCoordinator = PasteboardCoordinator(),
        pasteboard: NSPasteboard? = nil,
        focusedElementProvider: FocusedElementProvider? = nil,
        directAXReplacer: DirectAXReplacer? = nil,
        boundedDirectAXReplacer: BoundedDirectAXReplacer? = nil,
        keyPoster: @escaping KeyPoster = { KeyboardEventPoster.postKey(keyCode: $0, flags: $1) },
        appActivator: @escaping AppActivator = { $0.activate() },
        targetActiveChecker: @escaping TargetActiveChecker = SelectionReplacer.defaultTargetActiveChecker,
        pasteProbe: PasteAvailabilityProbe? = nil,
        canPasteProvider: CanPasteProvider? = nil,
        diagnostics: (any DiagnosticSink)? = nil
    ) {
        self.configuration = configuration
        self.coordinator = coordinator
        self.pasteboard = pasteboard ?? configuration.pasteboard
        self.focusedElementProvider = focusedElementProvider
        self.directAXReplacer = directAXReplacer
        self.boundedDirectAXReplacer = boundedDirectAXReplacer
        self.keyPoster = keyPoster
        self.appActivator = appActivator
        self.targetActiveChecker = targetActiveChecker
        self.pasteProbe = pasteProbe ?? PasteAvailabilityProbe(configuration: configuration, diagnostics: diagnostics)
        self.canPasteProvider = canPasteProvider
        self.diagnostics = diagnostics
    }

    private static let richDocumentRestoreDelay: TimeInterval = 0.35

    static let defaultDirectAXReplacer: DirectAXReplacer = { element, text, diagnostics in
        var isSettable: DarwinBoolean = false
        let status = AXUIElementIsAttributeSettable(element, kAXSelectedTextAttribute as CFString, &isSettable)
        if status == .success && isSettable.boolValue {
            let setResult = AXUIElementSetAttributeValue(element, kAXSelectedTextAttribute as CFString, text as CFTypeRef)
            if setResult == .success {
                SelectionTrace.emit(to: diagnostics, .debug, .ax, "selection replacer set kAXSelectedTextAttribute directly")
                return true
            }
        }
        return false
    }

    static let defaultTargetActiveChecker: TargetActiveChecker = { targetApp in
        let deadline = ContinuousClock.now.advanced(by: .milliseconds(300))
        while ContinuousClock.now < deadline, !Task.isCancelled, !targetApp.isTerminated {
            if NSWorkspace.shared.frontmostApplication?.processIdentifier == targetApp.processIdentifier {
                return true
            }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        return NSWorkspace.shared.frontmostApplication?.processIdentifier == targetApp.processIdentifier
    }

    func replace(
        with replacement: Replacement,
        in app: NSRunningApplication? = nil,
        options: ReplaceOptions = .default
    ) async throws {
        let targetApp = app ?? NSWorkspace.shared.frontmostApplication
        let bundleID = targetApp?.bundleIdentifier

        let plainText: String
        let html: String?
        let rtfData: Data?
        let flavors: [PasteboardFlavor]

        switch replacement {
        case .plain(let text):
            plainText = text
            html = nil
            rtfData = nil
            flavors = []
        case .rich(let text, let content):
            plainText = text
            html = content.html
            rtfData = content.rtf
            flavors = content.flavors
        }

        let isRichDocApp = AppCatalog.isRichDocumentApp(bundleID)
        let hasRichContent = (html.map { !$0.isEmpty } ?? false)
            || (rtfData.map { !$0.isEmpty } ?? false)
            || !flavors.isEmpty

        if !isRichDocApp && !hasRichContent && options.restorePasteboard, let targetApp {
            if let focusedElementProvider, let directAXReplacer {
                if let focused = focusedElementProvider(targetApp),
                   directAXReplacer(focused, plainText, diagnostics) {
                    return
                }
            } else if focusedElementProvider != nil || directAXReplacer != nil {
                let resolveFocused = focusedElementProvider ?? Self.defaultFocusedElement
                let replaceAX = directAXReplacer ?? Self.defaultDirectAXReplacer
                if let focused = resolveFocused(targetApp),
                   replaceAX(focused, plainText, diagnostics) {
                    return
                }
            } else if let boundedDirectAXReplacer {
                switch await boundedDirectAXReplacer(targetApp.processIdentifier, plainText) {
                case .replaced, .unknownInFlight:
                    return
                case .notReplaced:
                    break
                }
            } else {
                switch await tryBoundedDirectAXReplace(
                    pid: targetApp.processIdentifier,
                    text: plainText
                ) {
                case .replaced, .unknownInFlight:
                    return
                case .notReplaced:
                    break
                }
            }
        }

        if let targetApp {
            let canPaste: Bool?
            if let canPasteProvider {
                canPaste = await canPasteProvider(targetApp)
            } else {
                let allowsPaste = AppCatalog.allowsPaste(for: TargetApp(targetApp))
                canPaste = await pasteProbe.canPaste(in: targetApp, allowsPaste: allowsPaste)
            }
            if canPaste == false {
                throw OpenSelectionError.commandUnavailable
            }
        }

        let session: PasteboardSession
        do {
            session = try await coordinator.acquireSession(priority: .userAction, pasteboard: pasteboard)
        } catch is CancellationError {
            throw OpenSelectionError.cancelled
        }

        if let targetApp {
            appActivator(targetApp)
            let active = await targetActiveChecker(targetApp)
            if Task.isCancelled {
                session.restoreImmediately()
                throw OpenSelectionError.cancelled
            }
            guard active else {
                session.restoreImmediately()
                throw OpenSelectionError.targetUnavailable
            }
        }
        if Task.isCancelled {
            session.restoreImmediately()
            throw OpenSelectionError.cancelled
        }

        pasteboard.clearContents()
        if !flavors.isEmpty {
            for flavor in flavors {
                pasteboard.setData(flavor.data, forType: NSPasteboard.PasteboardType(flavor.type))
            }
            if configuration.transientMarkers {
                pasteboard.setData(Data(), forType: PasteboardSnapshot.transientType)
                pasteboard.setData(Data(), forType: PasteboardSnapshot.autoGeneratedType)
            }
        } else {
            let item = NSPasteboardItem()
            item.setString(plainText, forType: .string)
            if let html, !html.isEmpty {
                item.setString(html, forType: .html)
            }
            if let rtfData, !rtfData.isEmpty {
                item.setData(rtfData, forType: .rtf)
            }
            if configuration.transientMarkers {
                item.setData(Data(), forType: PasteboardSnapshot.transientType)
                item.setData(Data(), forType: PasteboardSnapshot.autoGeneratedType)
            }
            pasteboard.writeObjects([item])
        }
        let changeCountAfterWrite = pasteboard.changeCount
        coordinator.recordOwnedWrite(changeCount: changeCountAfterWrite, for: session)

        let keyFlags: CGEventFlags = options.matchStyle ? [.maskCommand, .maskAlternate, .maskShift] : .maskCommand
        keyPoster(configuration.pasteVirtualKey, keyFlags)

        let baseDelay = options.restoreDelay ?? configuration.restoreDelay
        let effectiveDelay = isRichDocApp ? max(baseDelay, Self.richDocumentRestoreDelay) : baseDelay

        let deliveryTask = Task { @MainActor in
            if effectiveDelay > 0 {
                try? await Task.sleep(nanoseconds: UInt64(effectiveDelay * 1_000_000_000))
            }
        }
        coordinator.markDelivering(for: session)
        _ = await deliveryTask.result
        if options.restorePasteboard {
            session.restoreImmediately(expectedChangeCount: changeCountAfterWrite)
        } else {
            session.commitPermanent()
        }
    }

    private func tryBoundedDirectAXReplace(pid: pid_t, text: String) async -> DirectAXReplaceOutcome {
        guard pid > 0, AXIsProcessTrusted() else { return .notReplaced }
        return await Self.runBoundedDirectAXReplace(
            runner: Self.axReplaceRunner,
            timeout: configuration.axReadTimeout,
            maxConcurrent: configuration.axMaxConcurrentInspects,
            diagnostics: diagnostics
        ) { deadline, beginWrite in
            let appElement = AXUIElementCreateApplication(pid)
            guard let focused = AXDeadlineRunner.elementAttribute(
                kAXFocusedUIElementAttribute,
                of: appElement,
                deadline: deadline
            ) else { return nil }
            guard AXDeadlineRunner.applyTimeout(to: focused, deadline: deadline) else { return nil }
            var isSettable: DarwinBoolean = false
            let status = AXUIElementIsAttributeSettable(focused, kAXSelectedTextAttribute as CFString, &isSettable)
            guard status == .success, isSettable.boolValue, ContinuousClock.now < deadline else {
                return nil
            }
            guard AXDeadlineRunner.applyTimeout(to: focused, deadline: deadline) else { return nil }
            // Gate the mutating AX call with an atomic lock so the paste fallback never runs
            // once `AXUIElementSetAttributeValue` IPC has been dispatched to the target app.
            guard beginWrite() else { return nil }
            return AXUIElementSetAttributeValue(focused, kAXSelectedTextAttribute as CFString, text as CFTypeRef) == .success
        }
    }

    static func runBoundedDirectAXReplace(
        runner: AXDeadlineRunner,
        timeout: TimeInterval,
        maxConcurrent: Int,
        diagnostics: (any DiagnosticSink)? = nil,
        operation: @escaping @Sendable (_ deadline: ContinuousClock.Instant, _ beginWrite: @Sendable () -> Bool) -> Bool?
    ) async -> DirectAXReplaceOutcome {
        let stateLock = OSAllocatedUnfairLock(initialState: DirectAXWriteState())
        let beginWrite: @Sendable () -> Bool = {
            stateLock.withLock { state in
                guard !state.timedOut else { return false }
                state.phase = .attempted
                return true
            }
        }

        _ = await runner.run(
            timeout: timeout,
            maxConcurrent: maxConcurrent,
            fallback: false,
            onTimeout: {
                stateLock.withLock { $0.timedOut = true }
            }
        ) { deadline in
            guard let wrote = operation(deadline, beginWrite) else { return false }
            stateLock.withLock { state in
                if state.phase == .attempted {
                    state.phase = wrote ? .succeeded : .rejected
                }
            }
            return wrote
        }

        switch stateLock.withLock({ $0.phase }) {
        case .succeeded:
            SelectionTrace.emit(to: diagnostics, .debug, .ax, "selection replacer set kAXSelectedTextAttribute directly")
            return .replaced
        case .attempted:
            SelectionTrace.emit(
                to: diagnostics,
                .warning,
                .ax,
                "selection replacer direct AX write timed out in flight; skipping paste fallback"
            )
            return .unknownInFlight
        case .notStarted, .rejected:
            return .notReplaced
        }
    }

    nonisolated static let defaultFocusedElement: FocusedElementProvider = { app in
        focusedElement(for: app)
    }

    nonisolated private static func focusedElement(for app: NSRunningApplication) -> AXUIElement? {
        let appElement = AXUIElementCreateApplication(app.processIdentifier)
        var focusedElementValue: AnyObject?
        let status = AXUIElementCopyAttributeValue(appElement, kAXFocusedUIElementAttribute as CFString, &focusedElementValue)
        guard status == .success, let focused = focusedElementValue,
              CFGetTypeID(focused) == AXUIElementGetTypeID() else { return nil }
        return (focused as! AXUIElement)
    }
}
