// HotkeyManager.swift
// OpenClip
//
// Manages global keyboard shortcuts using macOS event monitors and KeyboardShortcuts registrations.
import Foundation
import AppKit
import Combine
import KeyboardShortcuts
import Core
import OpenSelection

extension KeyboardShortcuts.Name {
    public static let togglePopup = Self("togglePopup", initial: .init(.c, modifiers: [.command, .option]))
    public static let captureText = Self("captureText", initial: .init(.o, modifiers: [.command, .option]))
    public static let pasteLastResult = Self("pasteLastResult")
    static let cancelCaptureText = Self("cancelCaptureText", initial: .init(.escape))

    static func actionHotkey(_ actionID: String) -> Self {
        Self("actionHotkey.\(actionID)")
    }
}

@MainActor
public final class HotkeyManager {
    public static let shared = HotkeyManager()
    private var lastFallbackClipboard: (changeCount: Int, text: String)?
    private weak var popupController: PopupWindowController?
    private weak var captureTextController: CaptureTextController?
    public weak var selectionMonitor: (any SelectionMonitoring)?
    internal var selectionCenter: SelectionCenter = AppSelectionCenter.shared
    internal var captureSelection: (@MainActor (NSRunningApplication) async -> CaptureOutcome)?
    internal var frontmostPIDProvider: @MainActor @Sendable () -> pid_t? = { NSWorkspace.shared.frontmostApplication?.processIdentifier }
    internal var focusedAppProvider: @MainActor () async -> NSRunningApplication? = {
        await ApplicationFocus.focusedApplication()
    }
    private var cancellables = Set<AnyCancellable>()
    internal private(set) var enabledHotkeyIDs: Set<String> = []
    internal private(set) var registeredHandlerIDs: Set<String> = []
    private var lastBindableHotkeyIDs: Set<String>?
    internal var enableActionHotkey: @MainActor (KeyboardShortcuts.Name) -> Void = {
        KeyboardShortcuts.enable($0)
    }
    internal var disableActionHotkey: @MainActor (KeyboardShortcuts.Name) -> Void = {
        KeyboardShortcuts.disable($0)
    }
    internal var installActionHotkeyHandler: @MainActor (KeyboardShortcuts.Name, @escaping () -> Void) -> Void = {
        KeyboardShortcuts.onKeyUp(for: $0, action: $1)
    }
    internal var pasteboardAccessProvider: @MainActor () -> PasteboardAccess = { Permissions.current.pasteboard }
    /// Clipboard used by the hotkey fast path. Production uses the general pasteboard; tests inject
    /// a unique named board so they never read or overwrite the user's real clipboard.
    internal var clipboardPasteboard: NSPasteboard = .general
    internal var didLogPasteboardDenied = false
    internal var cachedDocumentURLProvider: @MainActor (NSRunningApplication) -> URL?? = { app in
        BrowserDocumentURL.shared.cachedDocumentURL(for: app)
    }
    internal var documentURLProvider: @MainActor (NSRunningApplication) async -> URL? = { app in
        await BrowserDocumentURL.shared.focusedDocumentURL(for: app)
    } {
        didSet {
            cachedDocumentURLProvider = { _ in .none }
        }
    }
    internal private(set) var togglePopupTask: Task<Void, Never>?
    internal private(set) var pasteLastResultTask: Task<Void, Never>?
    private var pasteLastResultRequestID: UUID?
    internal var lastResultStore: LastActionResultStore = .shared
    internal var actionResultHandler: any ActionResultHandler = DefaultActionResultHandler()
    internal var toastPresenter: (@MainActor (StatusFeedback, CGPoint) -> Void)?

    internal func resetDocumentURLProviders() {
        documentURLProvider = { app in
            await BrowserDocumentURL.shared.focusedDocumentURL(for: app)
        }
        cachedDocumentURLProvider = { app in
            BrowserDocumentURL.shared.cachedDocumentURL(for: app)
        }
    }
    
    /// Does not consult `isAppEnabled` ("Appear Automatically" only gates the automatic popup).
    /// Pause, app exclusions, and per-app `disabled` rules still apply.
    internal static func triggerAllowed(
        frontmost: NSRunningApplication?,
        settingsStore: SettingsStore = DefaultSettingsStore.shared
    ) -> Bool {
        if settingsStore.get(.pauseUntilTimestamp) > Date().timeIntervalSince1970 {
            return false
        }
        guard let frontmost else { return false }
        if let bundleID = frontmost.bundleIdentifier, AppFilter.isExcluded(bundleID: bundleID) {
            return false
        }
        // Bundle-less transient helpers cannot be configured, so never trigger.
        let targetApp = TargetApp(frontmost)
        guard targetApp.ruleIdentifier != nil else { return false }
        return !RuleEngine.shared.resolvePolicies(for: targetApp).disabled
    }

    public func setup(
        popupController: PopupWindowController,
        selectionMonitor: (any SelectionMonitoring)? = nil
    ) {
        setup(popupController: popupController, selectionMonitor: selectionMonitor, captureTextController: nil)
    }

    func setup(
        popupController: PopupWindowController,
        selectionMonitor: (any SelectionMonitoring)?,
        captureTextController: CaptureTextController?
    ) {
        self.popupController = popupController
        self.selectionMonitor = selectionMonitor
        self.captureTextController = captureTextController
        // ⌘1…⌘9 must be global hot keys, not panel key equivalents (see PaletteRowShortcuts).
        PaletteRowShortcuts.install { [weak popupController] row in
            popupController?.runPaletteRow(row) ?? false
        }

        KeyboardShortcuts.onKeyDown(for: .togglePopup) { [weak self] in
            MainActor.assumeIsolated {
                self?.handleTogglePopup()
            }
        }
        KeyboardShortcuts.onKeyDown(for: .captureText) { [weak self] in
            MainActor.assumeIsolated { self?.captureTextController?.toggleCapture() }
        }
        KeyboardShortcuts.onKeyUp(for: .pasteLastResult) { [weak self] in
            MainActor.assumeIsolated { self?.handlePasteLastResult() }
        }
        KeyboardShortcuts.onKeyDown(for: .cancelCaptureText) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.captureTextController?.isCapturing == true else { return }
                self.captureTextController?.cancel()
            }
        }
        KeyboardShortcuts.disable(.cancelCaptureText)

        ActionCoordinator.shared.$actions
            .sink { [weak self] actions in
                self?.registerActionHotkeys(actions)
            }
            .store(in: &cancellables)
    }

    public func handlePasteLastResult(
        frontmostApp: NSRunningApplication? = NSWorkspace.shared.frontmostApplication,
        settingsStore: SettingsStore = DefaultSettingsStore.shared
    ) {
        guard KeyboardShortcuts.isEnabled else { return }
        guard settingsStore.get(.pauseUntilTimestamp) <= Date().timeIntervalSince1970 else { return }
        if let popupController, popupController.isVisible {
            selectionMonitor?.cancelPendingSelection()
            popupController.hide()
        }
        let mousePoint = NSEvent.mouseLocation
        guard let lastResult = lastResultStore.current else {
            presentPasteLastResultToast(
                StatusFeedback(
                    message: String(localized: "No recent result to paste"),
                    style: .info,
                    symbolName: "doc.on.clipboard"
                ),
                at: mousePoint
            )
            return
        }
        let initialFrontPID = frontmostApp?.processIdentifier
        let requestID = UUID()
        pasteLastResultTask?.cancel()
        pasteLastResultRequestID = requestID
        pasteLastResultTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                if self.pasteLastResultRequestID == requestID {
                    self.pasteLastResultTask = nil
                    self.pasteLastResultRequestID = nil
                }
            }
            let focused = await self.focusedAppProvider()
            guard !Task.isCancelled,
                  KeyboardShortcuts.isEnabled,
                  self.frontmostPIDProvider() == initialFrontPID else { return }
            guard let targetApp = ApplicationFocus.preferredActiveApplication(frontmost: frontmostApp, focused: focused),
                  Self.triggerAllowed(frontmost: targetApp, settingsStore: settingsStore) else { return }
            let target = TargetApp(targetApp)
            var policy = RuleEngine.shared.resolvePolicies(for: target)
            if WebsitePolicyGate.mayCheckDisabledWebsite(bundleID: target.bundleID, policy: policy) {
                let url = await self.documentURLProvider(targetApp)
                guard !Task.isCancelled,
                      KeyboardShortcuts.isEnabled,
                      self.frontmostPIDProvider() == initialFrontPID,
                      Self.triggerAllowed(frontmost: targetApp, settingsStore: settingsStore) else { return }
                if targetApp.processIdentifier != initialFrontPID {
                    guard (await self.focusedAppProvider())?.processIdentifier == targetApp.processIdentifier else { return }
                }
                policy = RuleEngine.shared.resolvePolicies(for: target)
                guard !policy.disabled,
                      !WebsitePolicyGate.isDisabled(url: url, policy: policy) else { return }
            }
            let actionResult = policy.denyPaste ? lastResult.copyActionResult : lastResult.pasteActionResult
            do {
                try await self.actionResultHandler.handle(actionResult, in: nil, targetApp: targetApp)
                if policy.denyPaste {
                    self.presentPasteLastResultToast(
                        StatusFeedback(
                            message: String(localized: "Copied"),
                            style: .success,
                            symbolName: "checkmark",
                            isCopyable: false
                        ),
                        at: mousePoint
                    )
                }
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                Log.selection.error("Paste Last Result failed (\(String(describing: type(of: error)), privacy: .public)): \(error.localizedDescription)")
                self.presentPasteLastResultToast(StatusFeedback(error: error), at: mousePoint)
            }
        }
    }

    private func presentPasteLastResultToast(_ feedback: StatusFeedback, at point: CGPoint) {
        if let toastPresenter {
            toastPresenter(feedback, point)
        } else {
            popupController?.showToast(feedback, at: point)
        }
    }

    func enableCaptureCancellation() { KeyboardShortcuts.enable(.cancelCaptureText) }
    func disableCaptureCancellation() { KeyboardShortcuts.disable(.cancelCaptureText) }

    public func handleTogglePopup(
        frontmostApp: NSRunningApplication? = NSWorkspace.shared.frontmostApplication,
        settingsStore: SettingsStore = DefaultSettingsStore.shared
    ) {
        guard KeyboardShortcuts.isEnabled else { return }
        togglePopupTask?.cancel()
        togglePopupTask = nil
        // Visible popup: search mode toggles off; actions bar switches into search.
        if let popupController = self.popupController, popupController.isVisible {
            if popupController.modeStore.mode == .search {
                popupController.hide()
            } else {
                popupController.enterSearch()
            }
            return
        }

        if let frontmostApp {
            let targetApp = TargetApp(frontmostApp)
            if targetApp.ruleIdentifier != nil {
                if let bundleID = targetApp.bundleID, AppFilter.isExcluded(bundleID: bundleID) {
                    return
                }
                let policy = RuleEngine.shared.resolvePolicies(for: targetApp)
                guard !policy.disabled else { return }
                guard settingsStore.get(.pauseUntilTimestamp) <= Date().timeIntervalSince1970 else { return }
                if WebsitePolicyGate.mayCheckDisabledWebsite(bundleID: targetApp.bundleID, policy: policy) {
                    let initialPID = frontmostPIDProvider()
                    togglePopupTask = Task { @MainActor [weak self] in
                        guard let self else { return }
                        let url = await self.documentURLProvider(frontmostApp)
                        guard !Task.isCancelled,
                              KeyboardShortcuts.isEnabled,
                              self.popupController?.isVisible != true,
                              self.frontmostPIDProvider() == initialPID else { return }
                        let latestPolicy = RuleEngine.shared.resolvePolicies(for: targetApp)
                        guard !latestPolicy.disabled,
                              !WebsitePolicyGate.isDisabled(url: url, policy: latestPolicy) else { return }
                        guard let trigger = self.resolveSynchronousTrigger(
                            frontmostApp: frontmostApp,
                            settingsStore: settingsStore,
                            skipWebsiteCheck: true
                        ) else { return }
                        self.selectionMonitor?.cancelPendingSelection()
                        self.showSearch(for: trigger)
                    }
                    return
                }
            }
        }

        guard let trigger = resolveSynchronousTrigger(
            frontmostApp: frontmostApp,
            settingsStore: settingsStore
        ) else { return }
        // A focused palette must never receive a synthetic copy from an in-flight passive read.
        selectionMonitor?.cancelPendingSelection()
        showSearch(for: trigger)
    }

    private func showSearch(for trigger: (context: SelectionContext, canPaste: Bool?)) {
        // Empty selection and clipboard with no standalone actions: toast instead of an empty palette.
        if trigger.context.text.isEmpty {
            let actionContext = ActionContext(selection: trigger.context, modifiers: [])
            let catalog = ActionCoordinator.shared.searchCatalog(for: actionContext)
            let hasStandaloneActions = catalog.contains { $0.id != "builtin.paste" }
            if !hasStandaloneActions {
                popupController?.showToast(
                    StatusFeedback(
                        message: String(localized: "No text selected or on clipboard"),
                        style: .info,
                        symbolName: "doc.on.clipboard"
                    ),
                    at: NSEvent.mouseLocation
                )
                return
            }
        }

        self.popupController?.show(for: trigger.context, pasteAvailable: trigger.canPaste, initialMode: .search)
    }

    /// Synchronous ⌥⌘C path: monitored selection, then clipboard, then empty context (zero delay).
    /// A nil `frontmostApp` skips per-app gating; the global pause still applies.
    internal func resolveSynchronousTrigger(
        frontmostApp: NSRunningApplication? = NSWorkspace.shared.frontmostApplication,
        settingsStore: SettingsStore = DefaultSettingsStore.shared,
        skipWebsiteCheck: Bool = false
    ) -> (context: SelectionContext, canPaste: Bool?)? {
        if settingsStore.get(.pauseUntilTimestamp) > Date().timeIntervalSince1970 {
            return nil
        }

        // A nil frontmost app (clipboard-manager handoff) skips per-app checks.
        let targetApp: TargetApp
        let policy: AppPolicyContext
        let canUseMonitoredSelection: Bool

        if let resolvedTarget = frontmostApp.map(TargetApp.init), resolvedTarget.ruleIdentifier != nil {
            if let bundleID = resolvedTarget.bundleID, AppFilter.isExcluded(bundleID: bundleID) { return nil }
            let resolved = RuleEngine.shared.resolvePolicies(for: resolvedTarget)
            if resolved.disabled { return nil }
            if !skipWebsiteCheck,
               let frontmostApp,
               WebsitePolicyGate.mayCheckDisabledWebsite(bundleID: resolvedTarget.bundleID, policy: resolved),
               case .some(let cachedURL) = cachedDocumentURLProvider(frontmostApp),
               WebsitePolicyGate.isDisabled(url: cachedURL, policy: resolved) {
                return nil
            }
            targetApp = resolvedTarget
            policy = resolved
            canUseMonitoredSelection = true
        } else {
            // No identifiable app: per-app rules cannot apply; only the global pause does.
            targetApp = TargetApp(bundleID: nil, name: nil)
            policy = .default
            canUseMonitoredSelection = false
        }

        // 1. Fast path: reuse active monitored selection if fresh (requires a known app)
        if canUseMonitoredSelection,
           let monitored = selectionMonitor?.synchronousSelection(for: targetApp) {
            let text = monitored.context.text
            if Constants.isSubstantialText(text),
               text.utf8.count <= Constants.maxTextLength {
                let context = monitored.context.with(cursorPosition: NSEvent.mouseLocation)
                return (context, monitored.canPaste)
            }
        }

        // 2. Paste fallback: read clipboard text synchronously
        let pasteboard = clipboardPasteboard
        let currentChangeCount = pasteboard.changeCount
        var retrievedText = ""
        var isClipboardFallback = false
        if let clipboard = clipboardString(from: pasteboard),
           !clipboard.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            retrievedText = clipboard
            isClipboardFallback = true
            lastFallbackClipboard = (currentChangeCount, clipboard)
        }

        if Constants.isSubstantialText(retrievedText),
           retrievedText.utf8.count <= Constants.maxTextLength {
            let context = SelectionContext(
                text: retrievedText,
                sourceApp: targetApp,
                cursorPosition: NSEvent.mouseLocation,
                selectionBounds: nil,
                timestamp: Date(),
                appPolicy: policy,
                isClipboardFallback: isClipboardFallback,
                html: pasteboard.string(forType: .html),
                rtf: pasteboard.string(forType: .rtf),
                isEditable: nil
            )
            return (context, nil)
        }

        // 3. Fallback to empty context so search palette still opens for standalone actions
        let emptyContext = SelectionContext(
            text: "",
            sourceApp: targetApp,
            cursorPosition: NSEvent.mouseLocation,
            selectionBounds: nil,
            timestamp: Date(),
            appPolicy: policy,
            isClipboardFallback: false,
            isEditable: nil
        )
        return (emptyContext, nil)
    }

    private func clipboardString(from pasteboard: NSPasteboard) -> String? {
        guard pasteboardAccessProvider() != .denied else {
            if !didLogPasteboardDenied {
                didLogPasteboardDenied = true
                Log.selection.notice("clipboard reads are denied by the system pasteboard access policy")
            }
            return nil
        }
        return pasteboard.string(forType: .string)
    }

    func registerActionHotkeys(_ actions: [any Action]) {
        let bindableActions = actions.filter { ActionIdentity.isBindable($0) }
        let bindableIDs = Set(bindableActions.map { $0.id })
        guard bindableIDs != lastBindableHotkeyIDs else { return }
        lastBindableHotkeyIDs = bindableIDs

        let removedIDs = enabledHotkeyIDs.subtracting(bindableIDs)
        for actionID in removedIDs {
            disableActionHotkey(.actionHotkey(actionID))
        }
        enabledHotkeyIDs.subtract(removedIDs)

        for actionID in bindableIDs.subtracting(enabledHotkeyIDs) {
            enableActionHotkey(.actionHotkey(actionID))
            enabledHotkeyIDs.insert(actionID)
        }

        for action in bindableActions {
            let actionID = action.id
            guard registeredHandlerIDs.insert(actionID).inserted else { continue }
            installActionHotkeyHandler(.actionHotkey(actionID)) { [weak self] in
                Task { @MainActor in
                    self?.handleActionHotkey(actionID)
                }
            }
        }
    }

    internal func handleActionHotkey(_ actionID: String, settingsStore: SettingsStore = DefaultSettingsStore.shared) {
        guard let popupController else { return }
        guard let action = ActionCoordinator.shared.actions.first(where: { $0.id == actionID }),
              ActionIdentity.isBindable(action),
              !(action is GatedExtensionAction) else { return }

        let disabledIDs = settingsStore.get(.disabledActionIDs)
        let disabledPackages = settingsStore.get(.disabledPackages)
        guard !disabledIDs.contains(action.id) else { return }
        if let pkgID = ActionIdentity.extensionPackageID(of: action), disabledPackages.contains(pkgID) {
            return
        }
        if action.chrome.launchesAI, !AIServiceManager.shared.isAIEnabled {
            return
        }
        if ActionIdentity.isAIPreset(action) {
            guard AIServiceManager.shared.isAIEnabled,
                  AIServiceManager.shared.preset(forActionID: action.id)?.isEnabled == true else {
                return
            }
        }
        guard !ActionCoordinator.shared.isDisabledByParentGroup(
            action, disabledActionIDs: disabledIDs, disabledPackages: disabledPackages
        ) else { return }

        if popupController.isVisible, let context = popupController.currentActionContext {
            popupController.runBoundAction(action, with: context)
            return
        }

        Task { @MainActor in
            guard let trigger = await self.collectTrigger() else { return }
            let context = ActionContext(selection: trigger.context, modifiers: [])
            popupController.runBoundAction(action, with: context, pasteAvailable: trigger.canPaste)
        }
    }

    /// Async retrieve path for per-action hotkeys and other explicit reads. ⌥⌘C resolves synchronously so it never waits for AX.
    internal private(set) var lastTriggerResponse: SelectionTriggerResponse?
    internal var onTriggerOutcome: ((SelectionTriggerResponse) -> Void)?

    internal func collectTrigger(
        frontmostApp: NSRunningApplication? = NSWorkspace.shared.frontmostApplication,
        allowsEmptyText: Bool = false,
        requestedPID: pid_t? = nil,
        settingsStore: SettingsStore = DefaultSettingsStore.shared
    ) async -> (context: SelectionContext, canPaste: Bool?)? {
        let response = await collectTriggerResponse(
            frontmostApp: frontmostApp,
            allowsEmptyText: allowsEmptyText,
            requestedPID: requestedPID,
            settingsStore: settingsStore
        )
        guard let context = response.context else { return nil }
        return (context, response.canPaste)
    }

    internal func collectTriggerResponse(
        frontmostApp: NSRunningApplication? = NSWorkspace.shared.frontmostApplication,
        allowsEmptyText: Bool = false,
        requestedPID: pid_t? = nil,
        settingsStore: SettingsStore = DefaultSettingsStore.shared
    ) async -> SelectionTriggerResponse {
        func finish(_ response: SelectionTriggerResponse) -> SelectionTriggerResponse {
            lastTriggerResponse = response
            onTriggerOutcome?(response)
            if let traceID = response.traceID, [.clipboardFallback, .targetChanged, .cancelled, .tooLarge].contains(response.status) {
                Log.selection.debug("[Trace#\(traceID, privacy: .public)] hotkey delivery outcome: \(response.status.rawValue, privacy: .public); readOutcome=\(response.retrievalStatus?.rawValue ?? "unknown", privacy: .public)")
            }
            return response
        }
        guard !Task.isCancelled else {
            return finish(.init(status: .cancelled))
        }
        let resolvedFrontApp: NSRunningApplication?
        let isNonActivating: Bool
        let initialFrontPID = frontmostApp?.processIdentifier
        if requestedPID == nil {
            let focused = await focusedAppProvider()
            let preferred = ApplicationFocus.preferredActiveApplication(frontmost: frontmostApp, focused: focused)
            resolvedFrontApp = preferred
            isNonActivating = (preferred != nil && preferred?.processIdentifier != initialFrontPID)
        } else {
            resolvedFrontApp = frontmostApp
            isNonActivating = false
        }
        guard !Task.isCancelled,
              Self.triggerAllowed(frontmost: resolvedFrontApp, settingsStore: settingsStore),
              let frontApp = resolvedFrontApp else {
            return finish(.init(status: Task.isCancelled ? .cancelled : .policyBlocked))
        }

        let asyncAuth: (@MainActor () async -> Bool)?
        if isNonActivating {
            asyncAuth = { [weak self] in
                guard let self else { return false }
                return (await self.focusedAppProvider())?.processIdentifier == frontApp.processIdentifier
            }
        } else {
            asyncAuth = nil
        }

        let response = await ExplicitSelectionTrigger.collect(.init(
            frontmostApp: frontApp,
            requestedPID: requestedPID ?? frontApp.processIdentifier,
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
            policyResolver: { RuleEngine.shared.resolvePolicies(for: $0) },
            documentURLProvider: documentURLProvider,
            currentMouseLocation: { NSEvent.mouseLocation },
            now: { Date() },
            isAuthorized: { [weak self] app, requiredPID, generation in
                guard let self, Self.triggerAllowed(frontmost: app, settingsStore: settingsStore) else { return false }
                let currentFrontPID = self.frontmostPIDProvider()
                if isNonActivating {
                    guard currentFrontPID == initialFrontPID else { return false }
                } else {
                    guard currentFrontPID == requiredPID else { return false }
                }
                if settingsStore.get(.isAppEnabled) {
                    guard self.selectionMonitor?.selectionGeneration == generation else { return false }
                }
                return true
            },
            isAsyncAuthorized: asyncAuth,
            deniedStatus: { app in
                !Self.triggerAllowed(frontmost: app, settingsStore: settingsStore) ? .policyBlocked : .targetChanged
            },
            allowsCachedClipboardFallback: true,
            probePasteWhenCachedCanPasteMissing: false,
            allowsClipboardFallback: true,
            allowsEmptyText: allowsEmptyText,
            onClipboardFallback: { [weak self] changeCount, text in
                self?.lastFallbackClipboard = (changeCount, text)
            }
        ))
        return finish(response)
    }
}
