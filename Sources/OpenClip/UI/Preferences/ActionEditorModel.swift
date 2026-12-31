// ActionEditorModel.swift
// OpenClip
//
// State and persistence coordinator for `ActionEditorPage`: initial/manifest loading, a single
// debounced auto-save pipeline, appearance reset, extension updates, and deletion/duplication.
import SwiftUI
import Core

@MainActor
final class ActionEditorModel: ObservableObject {
    enum UpdateCheckState: Equatable {
        case idle
        case checking
        case upToDate
    }

    let initialAction: any Action

    @Published var customTitle: String = "" {
        didSet { if customTitle != oldValue { scheduleSave(immediate: false) } }
    }
    @Published var iconSymbol: String = "" {
        didSet { if iconSymbol != oldValue { scheduleSave(immediate: true) } }
    }
    @Published var displayMode: Int = 0 {
        didSet { if displayMode != oldValue { scheduleSave(immediate: true) } }
    }
    @Published var draft: CustomActionDraft = .editorDefault() {
        didSet {
            guard draft != oldValue else { return }
            if draft.kind != oldValue.kind {
                if currentAction is CustomAction {
                    cachedCanProduceTextOutput = ActionManifestEditor.computeCanProduceTextOutput(
                        for: currentAction,
                        manifestState: nil,
                        customIsOpenURL: draft.kind == .openURL
                    )
                }
                scheduleSave(immediate: true)
            } else if draft.replaceSelection != oldValue.replaceSelection || draft.jsIsAsync != oldValue.jsIsAsync {
                scheduleSave(immediate: true)
            } else {
                scheduleSave(immediate: false)
            }
        }
    }
    @Published var aiPrompt: String = "" {
        didSet { if aiPrompt != oldValue { scheduleSave(immediate: false) } }
    }
    @Published var aiProviderOverride: String? = nil {
        didSet { if aiProviderOverride != oldValue { scheduleSave(immediate: true) } }
    }
    @Published var aiModelOverride: String? = nil {
        didSet { if aiModelOverride != oldValue { scheduleSave(immediate: false) } }
    }
    @Published var aliasText: String = "" {
        didSet { if aliasText != oldValue { scheduleSave(immediate: false) } }
    }
    @Published var deliveryPrefString: String = "default" {
        didSet { if deliveryPrefString != oldValue { scheduleSave(immediate: true) } }
    }

    @Published private(set) var initialIconSymbol: String = ""
    @Published private(set) var initialStoredSymbol: String? = nil
    @Published private(set) var baseIconState: ActionIcon? = nil
    @Published private(set) var manifestState: LocatedManifest? = nil
    @Published private(set) var logicEditable: Bool = false
    @Published private(set) var manifestMissing: Bool = false
    @Published private(set) var cachedCanProduceTextOutput: Bool? = nil
    @Published var saveErrorMessage: String? = nil
    @Published private(set) var aliasError: String? = nil
    @Published private(set) var isUpdating: Bool = false
    @Published private(set) var updateCheckState: UpdateCheckState = .idle

    private var isLoaded = false
    private var isApplyingState = false
    private var isDeleting = false
    private var saveTask: Task<Void, Never>?
    private var updateCheckTask: Task<Void, Never>?

    private let coordinator = ActionCoordinator.shared
    private let customizationManager = ActionCustomizationManager.shared
    private let router = SettingsRouter.shared
    private let updateManager = ExtensionUpdateManager.shared

    init(action: any Action) {
        self.initialAction = action
        let initialDelivery: String
        if let pref = ActionCustomizationManager.shared.override(for: action.id)?.deliveryPreference {
            initialDelivery = pref.rawValue
        } else {
            initialDelivery = Self.defaultDeliveryPrefString(for: action)
        }
        self.isApplyingState = true
        self.deliveryPrefString = initialDelivery
        self.isApplyingState = false
    }

    var currentAction: any Action {
        coordinator.actions.first(where: { $0.id == initialAction.id }) ?? initialAction
    }

    var isCustomAction: Bool {
        SettingsDestination.isCustomAction(currentAction)
    }

    var isAIPreset: Bool {
        ActionIdentity.isAIPreset(currentAction)
    }

    var isBuiltin: Bool {
        ActionIdentity.isBuiltin(currentAction)
    }

    var aiPreset: AIActionPreset? {
        guard isAIPreset else { return nil }
        return AIServiceManager.shared.preset(forActionID: initialAction.id)
    }

    var isCustomAIPreset: Bool {
        guard let aiPreset else { return false }
        return !AIServiceManager.defaultPresets.contains(where: { $0.id == aiPreset.id })
    }

    var extensionPackageID: String? {
        ActionIdentity.extensionPackageID(of: currentAction)
    }

    var canProduceTextOutput: Bool {
        cachedCanProduceTextOutput ?? false
    }

    var previewIcon: ActionIcon {
        ActionAppearanceFields.resolvedPreviewIcon(
            displayMode: 0,
            title: customTitle,
            displayTextFallback: currentAction.title,
            iconSymbol: iconSymbol,
            initialIconSymbol: initialIconSymbol,
            baseIcon: baseIconState,
            textGlyphFallbackSymbol: Self.iconModeFallbackSymbol(for: currentAction)
        )
    }

    // MARK: - Lifecycle

    func onAppear() {
        loadInitialState()
        isLoaded = true
    }

    func onDisappear() {
        saveTask?.cancel()
        saveTask = nil
        updateCheckTask?.cancel()
        updateCheckTask = nil

        if isLoaded && !isDeleting {
            autoSave()
            if let saveErrorMessage {
                // Surface a failed final save on the window since this page is leaving the stack.
                router.notifyError(
                    title: String(localized: "Unable to Save Changes"),
                    message: saveErrorMessage
                )
            }
        }
        router.clearConfigurationRequest(for: initialAction.id)
    }

    func loadInitialState() {
        isApplyingState = true
        defer { isApplyingState = false }

        let action = currentAction
        let override = customizationManager.override(for: action.id)

        aliasText = ActionBindingStore.shared.alias(for: action.id) ?? ""
        aliasError = nil
        customTitle = override?.customTitle ?? action.title
        deliveryPrefString = override?.deliveryPreference?.rawValue ?? Self.defaultDeliveryPrefString(for: action)

        // A saved "star" on an AI preset is a deliberate icon choice, not the legacy placeholder.
        initialStoredSymbol = isAIPreset
            ? override?.customIconSymbol
            : Self.sanitizedStoredSymbol(override?.customIconSymbol, actionIcon: action.icon)
        // Preview the icon that returns when switching back to Show Icon; a Show Text override must not replace it.
        seedBaseline(from: customizationManager.tableIcon(for: action))
        displayMode = Self.initialDisplayMode(
            override: override,
            actionIcon: action.icon,
            barDisplay: action.chrome.barDisplay
        )

        if let customAction = action as? CustomAction {
            manifestState = nil
            logicEditable = true
            manifestMissing = false
            draft.load(from: customAction.type)
            cachedCanProduceTextOutput = ActionManifestEditor.computeCanProduceTextOutput(
                for: action,
                manifestState: nil,
                customIsOpenURL: draft.kind == .openURL
            )
            return
        }

        if isBuiltin || isAIPreset {
            manifestState = nil
            logicEditable = false
            manifestMissing = false
            cachedCanProduceTextOutput = ActionManifestEditor.computeCanProduceTextOutput(
                for: action,
                manifestState: nil,
                customIsOpenURL: false
            )
            aiPrompt = aiPreset?.prompt ?? ""
            aiProviderOverride = aiPreset?.provider
            aiModelOverride = aiPreset?.model
            return
        }

        if manifestState == nil {
            cachedCanProduceTextOutput = nil
        }
    }

    func loadManifestAndScriptState() async {
        let action = currentAction
        guard !(action is CustomAction), !isBuiltin, !isAIPreset else { return }
        let loaded = await Task.detached(priority: .userInitiated) { () -> (LocatedManifest?, Bool) in
            let state = ActionManifestEditor.locateManifest(for: action)
            let canOutput = ActionManifestEditor.computeCanProduceTextOutput(
                for: action,
                manifestState: state,
                customIsOpenURL: false
            )
            return (state, canOutput)
        }.value
        guard !Task.isCancelled else { return }
        applyLocatedManifest(loaded.0)
        cachedCanProduceTextOutput = loaded.1
    }

    private func applyLocatedManifest(_ state: LocatedManifest?) {
        isApplyingState = true
        defer { isApplyingState = false }

        manifestState = state
        guard let state else {
            logicEditable = false
            manifestMissing = true
            return
        }
        manifestMissing = false

        guard ActionManifestEditor.isLogicEditable(manifestIdentifier: state.manifest.identifier) else {
            logicEditable = false
            return
        }
        let meta = state.manifest.actions[state.targetIndex]
        logicEditable = draft.load(from: meta)
    }

    private func seedBaseline(from icon: ActionIcon) {
        if case .symbol(let sym) = icon {
            iconSymbol = sym
            baseIconState = nil
        } else if case .local(let url) = icon, url.path.hasPrefix(Constants.customIconsDirectory.path) {
            iconSymbol = "\(Constants.customIconPrefix)\(url.lastPathComponent)"
            baseIconState = nil
        } else {
            iconSymbol = ""
            baseIconState = icon
        }
        initialIconSymbol = iconSymbol
    }

    // MARK: - Reset & Save Pipeline

    func resetAppearance() {
        isApplyingState = true
        let action = currentAction
        customizationManager.resetOverride(for: action.id)
        initialStoredSymbol = nil
        deliveryPrefString = Self.defaultDeliveryPrefString(for: action)
        seedBaseline(from: action.icon)
        if case .text = action.icon {
            displayMode = 1
        } else {
            displayMode = BarDisplayPicker.displayModeTag(for: action.chrome.barDisplay)
        }
        customTitle = action.title
        aliasText = ""
        _ = ActionBindingStore.shared.setAlias("", for: action.id)
        aliasError = nil
        isApplyingState = false

        saveTask?.cancel()
        saveTask = nil

        if let customAction = action as? CustomAction {
            saveCustomActionChanges(customAction)
        } else if !isBuiltin && !isAIPreset && logicEditable {
            Task {
                _ = await saveManifestChanges()
            }
        }
    }

    private func scheduleSave(immediate: Bool) {
        guard isLoaded, !isApplyingState, !isDeleting else { return }
        saveTask?.cancel()
        saveTask = nil
        if immediate {
            autoSave()
            return
        }
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled, let self, !self.isDeleting else { return }
            self.autoSave()
        }
    }

    private func autoSave() {
        guard isLoaded, !isDeleting, !manifestMissing else { return }
        guard let registered = coordinator.actions.first(where: { $0.id == initialAction.id }) else { return }

        saveErrorMessage = nil
        saveAlias(for: registered)
        saveAppearanceOverride(for: registered)

        if let customAction = registered as? CustomAction {
            saveCustomActionChanges(customAction)
            return
        }
        if isAIPreset {
            saveAIPresetChanges()
            return
        }
        if !isBuiltin && logicEditable {
            Task {
                _ = await saveManifestChanges()
            }
        }
    }

    private func fail(_ message: String) -> Bool {
        withAnimation(.easeInOut(duration: 0.18)) {
            saveErrorMessage = message
        }
        return false
    }

    private func saveAlias(for action: any Action) {
        guard ActionIdentity.isBindable(action) || action.chrome.displayOnly else { return }
        switch ActionBindingStore.shared.setAlias(aliasText, for: action.id) {
        case .accepted, .cleared:
            aliasError = nil
        case .invalid:
            aliasError = String(localized: "Letters, numbers, and hyphens only")
        case .collision:
            aliasError = String(localized: "Alias already in use")
        }
    }

    private func saveAIPresetChanges() {
        let prompt = aiPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        let model = aiModelOverride?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var preset = aiPreset else { return }

        let promptChanged = !prompt.isEmpty && prompt != preset.prompt
        let normalizedModel = model?.isEmpty == true ? nil : model
        let modelChanged = preset.provider != aiProviderOverride || preset.model != normalizedModel
        guard promptChanged || modelChanged else { return }

        if promptChanged { preset.prompt = prompt }
        preset.provider = aiProviderOverride
        preset.model = normalizedModel
        AIServiceManager.shared.updatePreset(preset)
    }

    private func saveCustomActionChanges(_ customAction: CustomAction) {
        let finalTitle = customTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedTitle = finalTitle.isEmpty ? customAction.title : finalTitle
        let finalIcon = (iconSymbol != initialIconSymbol && !iconSymbol.isEmpty) ? iconSymbol : customAction.iconName

        let updated = CustomAction(
            id: customAction.id,
            title: resolvedTitle,
            iconName: finalIcon,
            type: draft.makeCustomActionType(),
            chrome: customAction.chrome,
            rules: customAction.rules
        )
        coordinator.saveCustomAction(updated)
    }

    private func saveAppearanceOverride(for action: any Action) {
        let titleOverride: String? = (customTitle.isEmpty || customTitle == action.title) ? nil : customTitle
        let symbolOverride = Self.resolvedIconModeSymbolOverride(
            displayMode: displayMode,
            current: iconSymbol,
            initial: initialIconSymbol,
            stored: initialStoredSymbol,
            action: action
        )
        let textOverride: String? = (displayMode == 1) ? (customTitle.isEmpty ? action.title : customTitle) : nil
        let selectedDisplay = BarDisplayPicker.barDisplay(forTag: displayMode)
        let defaultDisplay: ActionBarDisplay = {
            if case .text = action.icon { return .title }
            return action.chrome.barDisplay
        }()
        let barDisplayOverride: ActionBarDisplay? = (selectedDisplay == defaultDisplay) ? nil : selectedDisplay

        customizationManager.setOverride(
            for: action.id,
            title: titleOverride,
            symbol: symbolOverride,
            text: textOverride,
            barDisplay: barDisplayOverride
        )

        let defaultPref = Self.defaultDeliveryPrefString(for: action)
        let pref: ResultDeliveryPreference? = (deliveryPrefString == defaultPref)
            ? nil
            : ResultDeliveryPreference(rawValue: deliveryPrefString)
        customizationManager.setDeliveryPreference(pref, for: action.id)
    }

    private func saveManifestChanges() async -> Bool {
        guard logicEditable else { return true }
        guard let state = manifestState else {
            return fail(String(localized: "This action is backed by a standalone script file with no editable manifest, so changes cannot be saved here."))
        }
        guard ActionManifestEditor.locatedEntryBacks(actionID: initialAction.id, in: state) else { return true }

        do {
            try ActionManifestEditor.writeChanges(
                in: state,
                title: customTitle,
                iconSymbol: iconSymbol,
                initialIconSymbol: initialIconSymbol,
                draft: draft
            )
        } catch {
            Log.factory.error("Failed to save action manifest: \(error.localizedDescription)")
            return fail(String(localized: "Failed to save the action manifest: \(error.localizedDescription)"))
        }

        // Re-trust with the new fingerprint only if already trusted: an edit save is not consent.
        await ExtensionManager.shared.retrustAfterAuthorizedEdit(packageID: state.manifest.identifier)
        return true
    }

    // MARK: - Extension Updates & Actions

    func runCheckForUpdates(packageID: String) {
        updateCheckTask?.cancel()
        updateCheckState = .checking
        updateCheckTask = Task { [weak self] in
            guard let self else { return }
            await self.updateManager.checkForUpdates()
            guard !Task.isCancelled else { return }
            if self.updateManager.updatablePackageIDs.contains(packageID) {
                withAnimation(.easeInOut(duration: 0.2)) {
                    self.updateCheckState = .idle
                }
            } else {
                withAnimation(.easeInOut(duration: 0.2)) {
                    self.updateCheckState = .upToDate
                }
                try? await Task.sleep(for: .seconds(4))
                guard !Task.isCancelled else { return }
                if self.updateCheckState == .upToDate {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        self.updateCheckState = .idle
                    }
                }
            }
        }
    }

    func updateExtension(_ packageID: String) {
        isUpdating = true
        Task {
            defer { isUpdating = false }
            do {
                try await updateManager.update(packageID: packageID)
                NotificationCenter.default.post(name: .openClipExtensionsDidChange, object: nil)
            } catch {
                router.notifyError(
                    title: String(localized: "Update Failed"),
                    message: error.localizedDescription
                )
            }
        }
    }

    func uninstallPackage(_ packageID: String) {
        let actionID = InstalledExtensionInfo.info(for: packageID, in: coordinator.actions)?.uninstallActionID ?? packageID
        Task {
            do {
                try await ExtensionManager.shared.uninstallExtension(actionID: actionID)
                NotificationCenter.default.post(name: .openClipExtensionsDidChange, object: nil)
                router.pop()
            } catch {
                router.notifyError(
                    title: String(localized: "Uninstall Failed"),
                    message: error.localizedDescription
                )
            }
        }
    }

    func deleteAction() {
        isDeleting = true
        isLoaded = false
        saveTask?.cancel()
        saveTask = nil
        let id = initialAction.id
        router.pop()
        Task {
            await ActionDeletion.delete(actionID: id)
        }
    }

    func duplicate() {
        let id = initialAction.id
        Task {
            guard let newID = await ActionDuplicator.duplicate(actionID: id),
                  let copy = coordinator.actions.first(where: { $0.id == newID }) else { return }
            SettingsDestination.open(copy)
        }
    }

    // MARK: - Pure Appearance Helpers

    static func defaultDeliveryPrefString(for action: any Action) -> String {
        if let rec = action.chrome.recommendedResult {
            switch rec {
            case .preview: return "preview"
            case .paste, .pasteOrCopy: return "paste"
            case .copy: return "copy"
            case .open, .save: return "paste"
            }
        }
        return "paste"
    }

    static func initialDisplayMode(
        override: ActionOverride?,
        actionIcon: ActionIcon,
        barDisplay: ActionBarDisplay = .icon
    ) -> Int {
        if let explicit = override?.barDisplay {
            return BarDisplayPicker.displayModeTag(for: explicit)
        }
        if override?.customIconText != nil { return 1 }
        if case .text = actionIcon {
            return override?.customIconSymbol != nil ? 0 : 1
        }
        return BarDisplayPicker.displayModeTag(for: barDisplay)
    }

    static func iconModeFallbackSymbol(for action: any Action) -> String? {
        guard case .text = action.icon,
              ActionIdentity.isBuiltin(action) || ActionIdentity.isAIPreset(action) else { return nil }
        return (action as? any ConfigurableAction)?.preferenceIconName
    }

    static func resolvedSymbolOverride(current: String, initial: String, stored: String?) -> String? {
        guard current.isEmpty || current == initial else { return current }
        return stored
    }

    static func resolvedIconModeSymbolOverride(
        displayMode: Int,
        current: String,
        initial: String,
        stored: String?,
        action: any Action
    ) -> String? {
        let fromField = resolvedSymbolOverride(current: current, initial: initial, stored: stored)
        if let fromField { return fromField }
        guard displayMode == 0 || displayMode == 2 else { return nil }
        return iconModeFallbackSymbol(for: action)
    }

    static func sanitizedStoredSymbol(_ raw: String?, actionIcon: ActionIcon) -> String? {
        guard let raw, !raw.isEmpty else { return nil }
        if raw == legacyFallbackSymbol {
            if case .symbol(let sym) = actionIcon, sym == legacyFallbackSymbol { return raw }
            return nil
        }
        return raw
    }

    private static let legacyFallbackSymbol = "star"
}
