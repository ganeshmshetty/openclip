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

    private let selectionCenter: SelectionCenter
    internal var pasteboardAccessProvider: @MainActor () -> PasteboardAccess = { Permissions.current.pasteboard }
    internal var clipboardPasteboard: NSPasteboard = .general
    internal var didLogPasteboardDenied = false

    internal var frontmostAppProvider: @MainActor () -> NSRunningApplication? = {
        NSWorkspace.shared.frontmostApplication
    }
    internal var focusedAppProvider: @MainActor () async -> NSRunningApplication? = {
        await SelectionCenter.focusedApplication()
    }
    internal var currentMouseLocation: @MainActor () -> CGPoint = { NSEvent.mouseLocation }
    internal var now: @MainActor () -> Date = { Date() }
    internal var isExcludedBundle: @MainActor (String) -> Bool = { AppFilter.isExcluded(bundleID: $0) }
    internal var policyResolver: @MainActor (TargetApp) -> AppPolicyContext = { app in
        RuleEngine.shared.resolvePolicies(for: app)
    }
    internal var documentURLProvider: @MainActor (NSRunningApplication) async -> URL?
    internal var captureSelection: (@MainActor (NSRunningApplication) async -> CaptureOutcome)?
    internal lazy var isCaptureTextActive: @MainActor () -> Bool = { [weak captureTextController] in
        captureTextController?.isCapturing == true
    }
    internal var onDidShowActionBar: (@MainActor () -> Void)?

    internal init(
        popupController: PopupWindowController? = nil,
        selectionMonitor: (any SelectionMonitoring)? = nil,
        captureTextController: CaptureTextController? = nil,
        settingsStore: SettingsStore = DefaultSettingsStore.shared,
        selectionCenter: SelectionCenter? = nil
    ) {
        let center = selectionCenter ?? AppSelectionCenter.shared
        self.popupController = popupController
        self.selectionMonitor = selectionMonitor
        self.captureTextController = captureTextController
        self.settingsStore = settingsStore
        self.selectionCenter = center
        self.documentURLProvider = { app in
            await BrowserDocumentURL.shared.focusedDocumentURL(for: app)
        }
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
        let targetApp = TargetApp(frontApp)
        guard targetApp.ruleIdentifier != nil else { return }

        triggerTask?.cancel()
        let taskID = UUID()
        activeTriggerID = taskID
        triggerTask = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.performTrigger(for: frontApp, targetApp: targetApp, taskID: taskID)
        }
    }

    private func performTrigger(
        for frontApp: NSRunningApplication,
        targetApp: TargetApp,
        taskID: UUID
    ) async {
        let focused = await focusedAppProvider()
        guard activeTriggerID == taskID, !Task.isCancelled else { return }
        let resolvedApp = SelectionCenter.preferredActiveApplication(frontmost: frontApp, focused: focused) ?? frontApp
        let resolvedTarget = TargetApp(resolvedApp)
        let isNonActivating = resolvedApp.processIdentifier != frontApp.processIdentifier
        let initialFrontPID = frontApp.processIdentifier
        if let bundleID = resolvedApp.bundleIdentifier, isExcludedBundle(bundleID) {
            Log.selection.debug("doubleTap blocked: excluded bundleID=\(bundleID, privacy: .public)")
            return
        }
        guard resolvedTarget.ruleIdentifier != nil else { return }
        guard !policyResolver(resolvedTarget).disabled else {
            Log.selection.debug("doubleTap blocked: policy disabled bundleID=\(resolvedApp.bundleIdentifier ?? "unknown", privacy: .public)")
            return
        }

        let asyncAuth: (@MainActor () async -> Bool)?
        if isNonActivating {
            asyncAuth = { [weak self] in
                guard let self else { return false }
                return (await self.focusedAppProvider())?.processIdentifier == resolvedApp.processIdentifier
            }
        } else {
            asyncAuth = nil
        }

        let response = await ExplicitSelectionTrigger.collect(.init(
            frontmostApp: resolvedApp,
            requestedPID: resolvedApp.processIdentifier,
            selectionMonitor: selectionMonitor,
            popupController: popupController,
            selectionCenter: selectionCenter,
            captureSelection: captureSelection,
            pasteboardAccessProvider: pasteboardAccessProvider,
            clipboardPasteboard: clipboardPasteboard,
            didLogPasteboardDenied: didLogPasteboardDenied,
            updatePasteboardDeniedFlag: { [weak self] denied in
                self?.didLogPasteboardDenied = denied
            },
            policyResolver: policyResolver,
            documentURLProvider: documentURLProvider,
            currentMouseLocation: currentMouseLocation,
            now: now,
            isAuthorized: { [weak self] _, requiredPID, generation in
                guard let self, self.activeTriggerID == taskID else { return false }
                guard self.configuredModifier != .none else { return false }
                guard self.settingsStore.get(.pauseUntilTimestamp) <= self.now().timeIntervalSince1970 else {
                    return false
                }
                guard !self.isCaptureTextActive() else { return false }
                guard let currentFront = self.frontmostAppProvider() else { return false }
                let activeApp: NSRunningApplication
                if isNonActivating {
                    guard currentFront.processIdentifier == initialFrontPID else { return false }
                    activeApp = resolvedApp
                } else {
                    guard currentFront.processIdentifier == requiredPID else { return false }
                    activeApp = currentFront
                }
                if let popupController = self.popupController {
                    if popupController.cardIsModal,
                       let cardSourceBundleID = popupController.sourceAppBundleID,
                       let activeBundleID = activeApp.bundleIdentifier,
                       cardSourceBundleID == activeBundleID {
                        return false
                    }
                    if popupController.isVisible, popupController.modeStore.mode != .content {
                        return false
                    }
                }
                if let bundleID = activeApp.bundleIdentifier, self.isExcludedBundle(bundleID) {
                    return false
                }
                let currentTarget = TargetApp(activeApp)
                guard currentTarget.ruleIdentifier != nil else { return false }
                guard !self.policyResolver(currentTarget).disabled else { return false }
                if self.settingsStore.get(.isAppEnabled) {
                    guard self.selectionMonitor?.selectionGeneration == generation else { return false }
                }
                return true
            },
            isAsyncAuthorized: asyncAuth,
            deniedStatus: { _ in .targetChanged },
            allowsCachedClipboardFallback: false,
            probePasteWhenCachedCanPasteMissing: true,
            allowsClipboardFallback: false,
            allowsEmptyText: false,
            onClipboardFallback: nil
        ))
        guard let context = response.context else {
            let bundleID = resolvedApp.bundleIdentifier ?? "unknown"
            let readOutcome = response.retrievalStatus?.rawValue ?? "unknown"
            if let traceID = response.traceID {
                Log.selection.debug("[Trace#\(traceID, privacy: .public)] doubleTap delivery outcome: \(response.status.rawValue, privacy: .public); readOutcome=\(readOutcome, privacy: .public) bundleID=\(bundleID, privacy: .public)")
            } else {
                Log.selection.debug("doubleTap delivery outcome: \(response.status.rawValue, privacy: .public); readOutcome=\(readOutcome, privacy: .public) bundleID=\(bundleID, privacy: .public)")
            }
            return
        }
        showActionBar(for: context, pasteAvailable: response.canPaste, enterKeyboardNavigation: true)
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
