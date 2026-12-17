// DoubleTapModifierMonitor.swift
// OpenClip
//
// Detects clean modifier double-taps via global/local AppKit event monitors and summons or dismisses
// the action bar for the current selection.
import AppKit
import Core
import OpenSelection

@MainActor
internal final class DoubleTapModifierMonitor {
    private static let modifierKeyCodes: Set<UInt16> = [
        0x36, 0x37, // Right/Left Command
        0x38, 0x3C, // Left/Right Shift
        0x39,       // Caps Lock
        0x3A, 0x3D, // Left/Right Option
        0x3B, 0x3E, // Left/Right Control
        0x3F        // Function
    ]

    private let settingsStore: SettingsStore
    private weak var popupController: PopupWindowController?
    internal weak var selectionMonitor: (any SelectionMonitoring)?
    private weak var captureTextController: CaptureTextController?

    private var globalMonitor: Any?
    private var localMonitor: Any?
    private var appActivationObserver: NSObjectProtocol?

    internal var stateMachine = DoubleTapModifierStateMachine()
    internal private(set) var triggerTask: Task<Void, Never>?
    private var activeTriggerID: UUID?

    internal var pasteboardAccess = PasteboardAccessPolicy()
    internal var clipboardPasteboard: NSPasteboard = .general
    internal var didLogPasteboardDenied = false
    internal var didLogSlowPasteboard = false

    internal var frontmostAppProvider: @MainActor () -> NSRunningApplication? = {
        NSWorkspace.shared.frontmostApplication
    }
    internal var currentMouseLocation: @MainActor () -> CGPoint = { NSEvent.mouseLocation }
    internal var currentCursorProvider: @MainActor () -> CursorClass = { CursorClassifier.current }
    internal var now: @MainActor () -> Date = { Date() }
    internal var isExcludedBundle: @MainActor (String) -> Bool = { AppFilter.isExcluded(bundleID: $0) }
    internal var policyResolver: @MainActor (AppIdentity) -> AppPolicyContext = { identity in
        RuleEngine.shared.resolvePolicies(for: identity)
    }
    internal var documentURLProvider: @MainActor (NSRunningApplication) async -> URL? = { app in
        await BrowserDocumentURL.focusedDocumentURL(for: app, ignoreCache: true)
    }
    internal var retriever: SelectionRetrievalCoordinator?
    internal lazy var isCaptureTextActive: @MainActor () -> Bool = { [weak captureTextController] in
        captureTextController?.isCapturing == true
    }
    internal var onDidShowActionBar: (@MainActor () -> Void)?

    internal init(
        popupController: PopupWindowController? = nil,
        selectionMonitor: (any SelectionMonitoring)? = nil,
        captureTextController: CaptureTextController? = nil,
        settingsStore: SettingsStore = DefaultSettingsStore.shared
    ) {
        self.popupController = popupController
        self.selectionMonitor = selectionMonitor
        self.captureTextController = captureTextController
        self.settingsStore = settingsStore
    }

    internal static func coreModifiers(from flags: NSEvent.ModifierFlags) -> Core.ModifierFlags {
        let cleaned = flags
            .intersection(.deviceIndependentFlagsMask)
            .subtracting([.capsLock, .function, .numericPad, .help])
        var result: Core.ModifierFlags = []
        if cleaned.contains(.shift) { result.insert(.shift) }
        if cleaned.contains(.control) { result.insert(.control) }
        if cleaned.contains(.option) { result.insert(.option) }
        if cleaned.contains(.command) { result.insert(.command) }
        return result
    }

    private var configuredModifier: DoubleTapModifier {
        DoubleTapModifier(rawValue: settingsStore.get(.doubleTapModifier)) ?? .none
    }

    internal func start() {
        guard globalMonitor == nil, localMonitor == nil else { return }
        let mask: NSEvent.EventTypeMask = [
            .flagsChanged,
            .keyDown,
            .leftMouseDown,
            .rightMouseDown,
            .otherMouseDown,
            .scrollWheel
        ]

        // Global monitors run on the main thread; MainActor.assumeIsolated avoids the Swift 6
        // Task-executor crash documented in MacSelectionMonitor.
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] event in
            MainActor.assumeIsolated {
                self?.handleEvent(event)
            }
        }

        localMonitor = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
            MainActor.assumeIsolated {
                self?.handleEvent(event)
            }
            return event
        }

        appActivationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            MainActor.assumeIsolated {
                self?.handleApplicationActivation(app)
            }
        }
    }

    internal func stop() {
        triggerTask?.cancel()
        triggerTask = nil
        activeTriggerID = nil
        stateMachine.interrupt()
        if let globalMonitor {
            NSEvent.removeMonitor(globalMonitor)
            self.globalMonitor = nil
        }
        if let localMonitor {
            NSEvent.removeMonitor(localMonitor)
            self.localMonitor = nil
        }
        if let appActivationObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(appActivationObserver)
            self.appActivationObserver = nil
        }
    }

    private func handleEvent(_ event: NSEvent) {
        switch event.type {
        case .flagsChanged:
            handleFlagsChanged(event.modifierFlags, timestamp: event.timestamp)
        case .keyDown:
            let userData = event.cgEvent?.getIntegerValueField(.eventSourceUserData) ?? 0
            handleKeyDown(keyCode: event.keyCode, eventSourceUserData: userData)
        case .leftMouseDown, .rightMouseDown, .otherMouseDown:
            handleMouseDown()
        case .scrollWheel:
            handleScrollWheel(
                phase: event.phase,
                deltaX: event.scrollingDeltaX,
                deltaY: event.scrollingDeltaY
            )
        default:
            break
        }
    }

    internal func handleFlagsChanged(_ flags: NSEvent.ModifierFlags, timestamp: TimeInterval) {
        let target = configuredModifier
        guard target != .none else {
            stateMachine.target = .none
            return
        }
        let coreFlags = Self.coreModifiers(from: flags)
        if stateMachine.handleFlagsChanged(coreFlags, target: target, at: timestamp) {
            handleDoubleTapFired()
        }
    }

    internal func handleKeyDown(keyCode: UInt16 = 0x00, eventSourceUserData: Int64 = 0) {
        // Ignore synthetic ⌘C/⌘X posted by PasteboardCopyEngine so keyboard-copy apps don't self-cancel.
        guard eventSourceUserData != KeyboardEventPoster.syntheticEventTag else { return }
        guard !Self.modifierKeyCodes.contains(keyCode) else { return }
        stateMachine.interrupt()
        cancelTrigger()
    }

    internal func handleMouseDown() {
        stateMachine.interrupt()
        cancelTrigger()
    }

    internal func handleScrollWheel(
        phase: NSEvent.Phase = [],
        deltaX: CGFloat = 0,
        deltaY: CGFloat = 1
    ) {
        // Trackpads emit zero-delta mayBegin/cancelled touch events before a click or tap.
        if (phase == .mayBegin || phase == .cancelled) && deltaX == 0 && deltaY == 0 {
            return
        }
        stateMachine.interrupt()
        cancelTrigger()
    }

    internal func handleApplicationActivation(_ app: NSRunningApplication? = nil) {
        stateMachine.interrupt()
        cancelTrigger()
    }

    private func cancelTrigger() {
        triggerTask?.cancel()
        triggerTask = nil
        activeTriggerID = nil
    }

    internal func handleDoubleTapFired() {
        guard configuredModifier != .none else { return }
        guard settingsStore.get(.pauseUntilTimestamp) <= now().timeIntervalSince1970 else { return }
        guard !isCaptureTextActive() else { return }

        if let popupController {
            if popupController.cardIsModal,
               let cardSourceBundleID = popupController.sourceAppBundleID,
               let activeBundleID = frontmostAppProvider()?.bundleIdentifier,
               cardSourceBundleID == activeBundleID {
                return
            }
            if popupController.isVisible {
                switch popupController.modeStore.mode {
                case .actions:
                    if !popupController.modeStore.keyboardNavigation.isActive,
                       popupController.enterBarKeyboardNavigation() {
                        return
                    }
                    popupController.hide(reason: "doubleTap")
                    return
                case .search:
                    return
                case .content:
                    break
                }
            }
        }

        guard let frontApp = frontmostAppProvider() else { return }
        if let bundleID = frontApp.bundleIdentifier, isExcludedBundle(bundleID) {
            return
        }
        let appIdentity = AppIdentity(frontApp)
        guard appIdentity.ruleIdentifier != nil else { return }
        let initialPolicy = policyResolver(appIdentity)
        guard !initialPolicy.disabled else { return }

        triggerTask?.cancel()
        let taskID = UUID()
        activeTriggerID = taskID
        triggerTask = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.performTrigger(for: frontApp, appIdentity: appIdentity, taskID: taskID)
        }
    }

    private func performTrigger(
        for frontApp: NSRunningApplication,
        appIdentity: AppIdentity,
        taskID: UUID
    ) async {
        let generation = selectionMonitor?.selectionGeneration
        let requiredPID = frontApp.processIdentifier

        let isTriggerAuthorized: PasteboardCopyEngine.CopyAuthorization = { [weak self] in
            guard let self, !Task.isCancelled, self.activeTriggerID == taskID else { return false }
            guard self.configuredModifier != .none else { return false }
            guard self.settingsStore.get(.pauseUntilTimestamp) <= self.now().timeIntervalSince1970 else {
                return false
            }
            guard !self.isCaptureTextActive() else { return false }
            guard let currentApp = self.frontmostAppProvider(),
                  currentApp.processIdentifier == requiredPID else { return false }
            if let popupController = self.popupController {
                if popupController.cardIsModal,
                   let cardSourceBundleID = popupController.sourceAppBundleID,
                   let activeBundleID = currentApp.bundleIdentifier,
                   cardSourceBundleID == activeBundleID {
                    return false
                }
                if popupController.isVisible, popupController.modeStore.mode != .content {
                    return false
                }
            }
            if let bundleID = currentApp.bundleIdentifier, self.isExcludedBundle(bundleID) {
                return false
            }
            let currentIdentity = AppIdentity(currentApp)
            guard currentIdentity.ruleIdentifier != nil else { return false }
            guard !self.policyResolver(currentIdentity).disabled else { return false }
            guard self.selectionMonitor?.selectionGeneration == generation else { return false }
            return true
        }

        guard isTriggerAuthorized() else { return }

        var policy = policyResolver(appIdentity)
        if WebsitePolicyGate.mayCheckDisabledWebsite(bundleID: appIdentity.bundleIdentifier, policy: policy) {
            let url = await documentURLProvider(frontApp)
            guard isTriggerAuthorized() else { return }
            policy = policyResolver(appIdentity)
            if policy.disabled || WebsitePolicyGate.isDisabled(url: url, policy: policy) {
                return
            }
        }

        if let monitored = await selectionMonitor?.currentSelection(for: appIdentity) {
            guard isTriggerAuthorized() else { return }
            let text = monitored.context.text
            if !monitored.context.isClipboardFallback,
               TextSanitizer.isSubstantial(text),
               text.utf8.count <= Constants.maxTextLength {
                let canPaste: Bool?
                if let cachedCanPaste = monitored.canPaste {
                    canPaste = cachedCanPaste
                } else {
                    canPaste = await popupController?.preparePasteProbe(for: frontApp, policy: policy).value
                    guard isTriggerAuthorized() else { return }
                }
        let context = monitored.context
                    .with(cursorPosition: currentMouseLocation())
                    .with(pasteTargetAvailable: canPaste)
                showActionBar(for: context, pasteAvailable: canPaste, enterKeyboardNavigation: true)
                return
            }
        }

        guard isTriggerAuthorized() else { return }
        policy = policyResolver(appIdentity)
        guard !policy.disabled else { return }
        let probeTask = popupController?.preparePasteProbe(for: frontApp, policy: policy)

        let allowCopyFallback = PasteboardCopySafety.evaluateExplicitCopyEligibility(
            access: pasteboardAccess,
            pasteboard: clipboardPasteboard,
            didLogDenied: &didLogPasteboardDenied,
            didLogSlow: &didLogSlowPasteboard
        )
        let copyCapture = PasteboardCopySafety.makeExplicitCopyCapture(
            allowCopy: allowCopyFallback,
            isTriggerAuthorized: isTriggerAuthorized
        )

        let coordinator = retriever ?? SelectionRetrievalCoordinator(detailedCopyCapture: copyCapture)
        let read = await coordinator.retrieveResponse(
            for: appIdentity,
            policy: policy.selectionPolicy,
            cursor: currentCursorProvider(),
            allowCopyFallback: allowCopyFallback,
            requireCopyEvidence: false,
            trigger: .keyboardShortcut
        )
        guard isTriggerAuthorized() else { return }
        guard read.status != .cancelled,
              read.status != .targetChanged,
              read.status != .policyBlocked,
              read.status != .busy,
              let result = read.result else {
            return
        }
        let text = result.formattedText
        guard TextSanitizer.isSubstantial(text),
              text.utf8.count <= Constants.maxTextLength else {
            return
        }

        let canPaste = await probeTask?.value
        guard isTriggerAuthorized() else { return }

        let context = SelectionContext(
            text: text,
            sourceApp: appIdentity,
            cursorPosition: currentMouseLocation(),
            selectionBounds: result.bounds,
            timestamp: now(),
            appPolicy: policy,
            isClipboardFallback: false,
            html: result.html,
            rtf: result.rtf,
            flavors: result.flavors,
            selectionGeneration: generation,
            isEditable: read.isEditable,
            usedKeyboardCopy: result.strategy == .keyboardCopy,
            pasteTargetAvailable: canPaste,
            traceID: read.traceID
        )
        showActionBar(for: context, pasteAvailable: canPaste, enterKeyboardNavigation: true)
    }

    private func showActionBar(
        for context: SelectionContext,
        pasteAvailable: Bool?,
        enterKeyboardNavigation: Bool = false
    ) {
        onDidShowActionBar?()
        popupController?.show(for: context, pasteAvailable: pasteAvailable, initialMode: .actions)
        if enterKeyboardNavigation {
            _ = popupController?.enterBarKeyboardNavigation()
        }
    }
}
