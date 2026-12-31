// ActionEditorPage.swift
// OpenClip
//
// One action's settings as a Settings window page: appearance, keyboard (alias, hotkey), and the
// action's options or custom execution logic. State and persistence live in `ActionEditorModel`.
import SwiftUI
import Core
import KeyboardShortcuts

@MainActor
public struct ActionEditorPage: View {
    let action: any Action
    /// Built-in sidebar page: kept for API compatibility with sidebar navigation callers.
    let isSidebarPage: Bool
    @ObservedObject private var router = SettingsRouter.shared
    @ObservedObject private var coordinator = ActionCoordinator.shared
    @ObservedObject private var updateManager = ExtensionUpdateManager.shared
    @StateObject private var model: ActionEditorModel
    @Binding var disabledActionIDs: Set<String>
    @Binding var disabledPackages: Set<String>

    @State private var isRenamingTitle = false
    @State private var titleBeforeRename = ""
    @FocusState private var heroNameFocused: Bool
    @State private var isIconPickerPresented = false
    @State private var isPromptExpanded = false
    @Setting(SettingKey.completionOnlyMisspelled) private var completionOnlyMisspelled
    @Setting(SettingKey.completionDisplayMode) private var completionDisplayMode

    public init(
        action: any Action,
        isSidebarPage: Bool = false,
        disabledActionIDs: Binding<Set<String>>,
        disabledPackages: Binding<Set<String>>
    ) {
        self.action = action
        self.isSidebarPage = isSidebarPage
        self._disabledActionIDs = disabledActionIDs
        self._disabledPackages = disabledPackages
        self._model = StateObject(wrappedValue: ActionEditorModel(action: action))
        self._completionOnlyMisspelled = Setting(SettingKey.completionOnlyMisspelled)
        self._completionDisplayMode = Setting(SettingKey.completionDisplayMode)
    }

    /// True when this level of the stack is the one on screen.
    private var isCurrent: Bool {
        switch router.currentPage {
        case .action(let id), .builtinAction(let id): return id == action.id
        case .aiPreset(let id): return id == model.aiPreset?.id
        case .extensionPackage(let id):
            return ActionIdentity.extensionPackageID(of: action) == id
        default: return false
        }
    }

    /// Request that opened this page from the popup because required options are unset.
    private var configurationRequest: ConfigurationRequest? {
        router.configurationRequest(for: action.id)
    }

    /// Banner text for a configuration request; generic when it names missing options but gives no reason.
    private var configurationBannerText: String? {
        guard let configurationRequest else { return nil }
        if let reason = configurationRequest.reason, !reason.isEmpty { return reason }
        if !configurationRequest.missingOptionIDs.isEmpty {
            return String(localized: "This action needs configuration before it can run.")
        }
        return nil
    }

    private var heroTint: Color {
        if let packageID = model.extensionPackageID {
            return SettingsTint.extensionTint(for: packageID)
        }
        return SettingsDesignTokens.iconTileColor(forActionID: action.id)
    }

    private var actionEnabledBinding: Binding<Bool> {
        ActionEnablement.binding(
            for: model.currentAction,
            disabledActionIDs: $disabledActionIDs,
            disabledPackages: $disabledPackages,
            coordinator: coordinator
        )
    }

    private var manifestVersion: String? {
        model.manifestState?.manifest.version
    }

    private var manifestAuthor: String? {
        model.manifestState?.manifest.author
    }

    // MARK: - Body

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                upperHeroCard

                if let bannerText = configurationBannerText {
                    SettingsInlineBanner(message: bannerText, severity: .warning)
                }

                if let saveErrorMessage = model.saveErrorMessage {
                    SettingsInlineBanner(message: saveErrorMessage, severity: .error) {
                        model.saveErrorMessage = nil
                    }
                    .transition(.opacity)
                }

                appearanceCard
                triggersAndOutputCard
                aiPresetCards
                completionCard
                optionsCard
                logicCard

                if !model.isCustomAction {
                    HStack {
                        Button(String(localized: "Reset to Default")) {
                            model.resetAppearance()
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                        .font(.caption)
                        .disabled(model.manifestMissing)

                        Spacer()
                    }
                    .padding(.horizontal, 4)
                }
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 16)
        }
        .scrollIndicators(.hidden)
        .settingsPaneWidth()
        .onAppear { model.onAppear() }
        .task(id: action.id) { await model.loadManifestAndScriptState() }
        .onDisappear { model.onDisappear() }
        .onReceive(router.pageCommands) { command in
            guard isCurrent else { return }
            switch command {
            case SettingsToolbarCommand.actionDuplicate: model.duplicate()
            case SettingsToolbarCommand.actionDelete: confirmDelete()
            default: break
            }
        }
    }

    // MARK: - Hero Card

    @ViewBuilder
    private var headerIconTile: some View {
        let size: CGFloat = 42
        let radius = SettingsDesignTokens.iconTileRadius(for: size)
        let squircle = RoundedRectangle(cornerRadius: radius, style: .continuous)

        ZStack {
            squircle
                .fill(SettingsTint.neutral)
                .shadow(color: Color.black.opacity(0.12), radius: 2, y: 1)

            if case .text(let text) = model.previewIcon {
                Text(String(text.trimmingCharacters(in: .whitespaces).prefix(3)))
                    .font(.system(size: size * 0.44, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
            } else {
                ActionIconView(icon: model.previewIcon, size: size * 0.56)
                    .foregroundStyle(.white)
                    .frame(width: size * 0.72, height: size * 0.72)
            }
        }
        .frame(width: size, height: size)
    }

    private var upperHeroCard: some View {
        SettingsCard {
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .center, spacing: 14) {
                    headerIconTile

                    VStack(alignment: .leading, spacing: 3) {
                        let displayTitle = model.customTitle.trimmingCharacters(in: .whitespacesAndNewlines)
                        HStack(alignment: .center, spacing: 8) {
                            if isRenamingTitle {
                                TextField("Action Name", text: $model.customTitle)
                                    .textFieldStyle(.plain)
                                    .font(.system(size: 16, weight: .semibold))
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 4)
                                    .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.05)))
                                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.accentColor.opacity(0.65), lineWidth: 1))
                                    .frame(maxWidth: 280, alignment: .leading)
                                    .focused($heroNameFocused)
                                    .onAppear { heroNameFocused = true }
                                    .onSubmit { isRenamingTitle = false }
                                    .onExitCommand {
                                        model.customTitle = titleBeforeRename
                                        isRenamingTitle = false
                                    }
                                    .onChange(of: heroNameFocused) { _, focused in
                                        if !focused { isRenamingTitle = false }
                                    }
                            } else {
                                Text(displayTitle.isEmpty ? action.title : displayTitle)
                                    .font(.system(size: 16, weight: .semibold))
                                    .foregroundStyle(SettingsDesignTokens.primaryText)
                                    .lineLimit(1)
                                    .onTapGesture(count: 2) {
                                        titleBeforeRename = model.customTitle
                                        isRenamingTitle = true
                                    }
                            }

                            if let version = manifestVersion, !version.isEmpty {
                                Text("v\(version)")
                                    .font(.system(size: 11, weight: .medium, design: .rounded))
                                    .foregroundStyle(SettingsDesignTokens.secondaryText)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 1.5)
                                    .background(Capsule().fill(SettingsDesignTokens.navPillBackground))
                            }
                        }
                    }

                    Spacer(minLength: 12)

                    Toggle("", isOn: actionEnabledBinding)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.regular)
                        .disabled(coordinator.isDisabledByParentGroup(
                            model.currentAction, disabledActionIDs: disabledActionIDs, disabledPackages: disabledPackages
                        ))
                }

                if let packageID = model.extensionPackageID {
                    Divider()
                        .opacity(0.3)
                        .padding(.vertical, 10)

                    HStack(alignment: .center) {
                        if let author = manifestAuthor, !author.isEmpty {
                            Text("by \(author)")
                                .font(.system(size: 12))
                                .foregroundStyle(SettingsDesignTokens.tertiaryText)
                                .lineLimit(1)
                        }

                        Spacer(minLength: 12)

                        HStack(alignment: .center, spacing: 8) {
                            extensionUpdateStatusView(for: packageID)
                            deleteButton { confirmUninstall(packageID: packageID) }
                        }
                        .fixedSize(horizontal: true, vertical: false)
                    }
                } else if model.isCustomAction || model.isCustomAIPreset {
                    Divider()
                        .opacity(0.3)
                        .padding(.vertical, 10)

                    HStack(alignment: .center) {
                        Spacer(minLength: 12)
                        deleteButton { confirmDelete() }
                            .fixedSize(horizontal: true, vertical: false)
                    }
                }
            }
            .padding(.horizontal, SettingsDesignTokens.sectionCardPaddingH)
            .padding(.vertical, 12)
        }
    }

    @ViewBuilder
    private func deleteButton(_ onTap: @escaping () -> Void) -> some View {
        if #available(macOS 26.0, *) {
            Button(role: .destructive, action: onTap) {
                Label(String(localized: "Delete"), systemImage: "trash")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(SettingsDesignTokens.glassButtonRed)
                    .padding(.horizontal, 10)
                    .frame(height: 24)
            }
            .buttonStyle(.plain)
            .settingsGlassCapsule(tint: SettingsDesignTokens.glassButtonRed.opacity(0.14), interactive: true)
            .contentShape(Capsule())
        } else {
            Button(role: .destructive, action: onTap) {
                Label(String(localized: "Delete"), systemImage: "trash")
            }
            .buttonStyle(.bordered)
            .tint(Color.red)
            .buttonBorderShape(.capsule)
            .controlSize(.small)
        }
    }

    @ViewBuilder
    private func extensionUpdateStatusView(for packageID: String) -> some View {
        if model.isUpdating {
            statusPill(text: String(localized: "Updating…"), showsProgress: true)
        } else if updateManager.updatablePackageIDs.contains(packageID) {
            if #available(macOS 26.0, *) {
                Button { model.updateExtension(packageID) } label: {
                    Label(String(localized: "Update"), systemImage: "arrow.down.circle.fill")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(SettingsDesignTokens.glassButtonBlue)
                        .padding(.horizontal, 10)
                        .frame(height: 24)
                }
                .buttonStyle(.plain)
                .settingsGlassCapsule(tint: SettingsDesignTokens.glassButtonBlue.opacity(0.16), interactive: true)
                .contentShape(Capsule())
            } else {
                Button { model.updateExtension(packageID) } label: {
                    Label(String(localized: "Update"), systemImage: "arrow.down.circle.fill")
                }
                .buttonStyle(.borderedProminent)
                .tint(Color.accentColor)
                .buttonBorderShape(.capsule)
                .controlSize(.small)
            }
        } else if model.updateCheckState == .checking || updateManager.isChecking {
            statusPill(text: String(localized: "Checking…"), showsProgress: true)
        } else if model.updateCheckState == .upToDate {
            HStack(spacing: 5) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Color.green)
                Text(String(localized: "Up to date"))
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(SettingsDesignTokens.secondaryText)
            }
            .padding(.horizontal, 9)
            .frame(height: 24)
            .background(Capsule().fill(Color.green.opacity(0.12)))
            .transition(.opacity)
        } else {
            if #available(macOS 26.0, *) {
                Button { model.runCheckForUpdates(packageID: packageID) } label: {
                    Label(String(localized: "Check for Updates"), systemImage: "arrow.clockwise")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.primary)
                        .padding(.horizontal, 10)
                        .frame(height: 24)
                }
                .buttonStyle(.plain)
                .settingsGlassCapsule(interactive: true)
                .contentShape(Capsule())
            } else {
                Button { model.runCheckForUpdates(packageID: packageID) } label: {
                    Label(String(localized: "Check for Updates"), systemImage: "arrow.clockwise")
                }
                .buttonStyle(.bordered)
                .tint(Color.accentColor)
                .buttonBorderShape(.capsule)
                .controlSize(.small)
            }
        }
    }

    private func statusPill(text: String, showsProgress: Bool) -> some View {
        HStack(spacing: 5) {
            if showsProgress {
                ProgressView().controlSize(.mini)
            }
            Text(text)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(SettingsDesignTokens.secondaryText)
        }
        .padding(.horizontal, 9)
        .frame(height: 24)
        .background(Capsule().fill(Color.primary.opacity(0.06)))
    }

    // MARK: - Section Cards

    private var appearanceCard: some View {
        SettingsCard("Appearance") {
            SettingsRow(
                title: "Icon",
                subtitle: "Choose a custom symbol for the popup bar.",
                systemImage: "app.dashed",
                iconTileTint: heroTint,
                plainIcon: true,
                descriptionOnHover: true
            ) {
                Button {
                    isIconPickerPresented = true
                } label: {
                    HStack(spacing: 6) {
                        ActionIconView(icon: model.previewIcon, size: 14)
                            .foregroundStyle(SettingsDesignTokens.primaryText)
                        Image(systemName: "pencil")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(SettingsDesignTokens.secondaryText)
                    }
                    .padding(.horizontal, 10)
                    .frame(height: 24)
                    .settingsGlassCapsule()
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .disabled(model.manifestMissing)
                .popover(isPresented: $isIconPickerPresented, arrowEdge: .bottom) {
                    IconPickerPopover(selectedSymbol: $model.iconSymbol) {
                        isIconPickerPresented = false
                    }
                }
            }

            SettingsDivider()

            SettingsRow(
                title: "Name",
                subtitle: "Custom title shown in search and the popup bar.",
                systemImage: "textformat",
                iconTileTint: Color(red: 0.10, green: 0.74, blue: 0.66),
                plainIcon: true,
                descriptionOnHover: true
            ) {
                TextField(action.title, text: $model.customTitle, prompt: Text(action.title))
                    .textFieldStyle(.plain)
                    .font(.system(size: 13))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(SettingsDesignTokens.navPillBackground)
                    )
                    .frame(maxWidth: 220)
                    .disabled(model.manifestMissing)
            }

            SettingsDivider()

            SettingsRow(
                title: "Show as",
                subtitle: "Display as an icon, text, or both in the popup bar.",
                systemImage: "rectangle.split.2x1",
                iconTileTint: SettingsTint.customize,
                plainIcon: true,
                descriptionOnHover: true
            ) {
                BarDisplayPicker(displayMode: $model.displayMode, showLabel: false, disabled: model.manifestMissing)
            }
        }
    }

    @ViewBuilder
    private var triggersAndOutputCard: some View {
        // Informational items keep their search alias but have no execution hotkey.
        let hasHotkey = ActionIdentity.isBindable(action)
        let hasAlias = hasHotkey || action.chrome.displayOnly
        let hasOutput = model.canProduceTextOutput
        if hasAlias || hasOutput {
            let cardTitle: LocalizedStringKey = (hasAlias && hasOutput)
                ? "Triggers & Output"
                : (hasAlias ? "Triggers" : "Output")

            SettingsCard(cardTitle) {
                if hasHotkey {
                    SettingsRow(
                        title: "Keyboard Shortcut",
                        subtitle: "Global hotkey to run this action directly.",
                        systemImage: "keyboard",
                        iconTileTint: SettingsDesignTokens.iconTileColor(forSystemImage: "keyboard"),
                        plainIcon: true,
                        descriptionOnHover: true
                    ) {
                        Shortcut(for: .actionHotkey(action.id))
                    }

                    SettingsDivider()
                }

                if hasAlias {
                    SettingsRow(
                        title: "Search Alias",
                        subtitle: "Keyword to jump to this action in the search palette.",
                        systemImage: "text.magnifyingglass",
                        iconTileTint: SettingsDesignTokens.iconTileColor(forSystemImage: "magnifyingglass"),
                        plainIcon: true,
                        descriptionOnHover: true
                    ) {
                        HStack(spacing: 8) {
                            if let aliasError = model.aliasError {
                                Text(aliasError)
                                    .font(.caption2)
                                    .foregroundStyle(.red)
                            }
                            TextField("Alias", text: $model.aliasText, prompt: Text("e.g. tr"))
                                .textFieldStyle(.plain)
                                .font(.system(size: 13))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 5)
                                .background(
                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        .fill(SettingsDesignTokens.navPillBackground)
                                )
                                .frame(maxWidth: 100)
                                .disabled(model.manifestMissing)
                        }
                    }
                }

                if hasAlias && hasOutput {
                    SettingsDivider()
                }

                if hasOutput {
                    SettingsRow(
                        title: "When finished",
                        subtitle: "Where to send the output of this action.",
                        systemImage: "arrow.turn.down.right",
                        iconTileTint: SettingsDesignTokens.iconTileColor(forSystemImage: "arrow.turn.down.right"),
                        plainIcon: true,
                        descriptionOnHover: true
                    ) {
                        Picker("", selection: $model.deliveryPrefString) {
                            Text("Show in card").tag("preview")
                            Text("Paste").tag("paste")
                            Text("Copy").tag("copy")
                        }
                        .labelsHidden()
                        .pickerStyle(.segmented)
                        .frame(width: 250)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var aiPresetCards: some View {
        if model.isAIPreset {
            let promptIsEmpty = model.aiPrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            SettingsCard {
                VStack(alignment: .leading, spacing: 8) {
                    Button {
                        withAnimation(.easeInOut(duration: 0.2)) { isPromptExpanded.toggle() }
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "chevron.right")
                                .font(.system(size: 10, weight: .bold))
                                .rotationEffect(.degrees(isPromptExpanded || promptIsEmpty ? 90 : 0))
                                .frame(width: 10)
                            Text("Prompt Instruction")
                                .font(.system(size: 13, weight: .medium))
                            Spacer()
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityValue(isPromptExpanded ? String(localized: "Expanded") : String(localized: "Collapsed"))

                    if isPromptExpanded || promptIsEmpty {
                        TextField("Prompt instruction...", text: $model.aiPrompt, axis: .vertical)
                            .lineLimit(4...12)
                            .textFieldStyle(.roundedBorder)
                            .accessibilityLabel(String(localized: "Prompt Instruction"))

                        if promptIsEmpty {
                            Text("Prompt cannot be empty.")
                                .font(.caption)
                                .foregroundStyle(.red)
                        }

                        Text("The selected text is appended to the instruction when the action runs.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal, SettingsDesignTokens.sectionCardPaddingH)
                .padding(.vertical, SettingsDesignTokens.sectionCardPaddingV)
            }

            AIPresetModelSection(provider: $model.aiProviderOverride, model: $model.aiModelOverride)
        }
    }

    @ViewBuilder
    private var completionCard: some View {
        if ActionIdentity.isCompletionPseudoAction(action) {
            SettingsCard("Suggestions") {
                SettingsToggleRow(
                    title: "Only suggest for misspelled words",
                    info: "Hide suggestions when the word is spelled correctly in any enabled keyboard input language.",
                    isOn: $completionOnlyMisspelled
                )
                SettingsDivider()
                SettingsRow(
                    title: "Show completions",
                    info: "Inline shows suggestions in the bar. As suggested action shows them as the Word Completion group on hover or search."
                ) {
                    Picker("Show completions", selection: $completionDisplayMode) {
                        Text("Inline").tag(CompletionDisplayMode.inline.rawValue)
                        Text("As suggested action").tag(CompletionDisplayMode.contextual.rawValue)
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .fixedSize()
                }
            }
        }
    }

    @ViewBuilder
    private var optionsCard: some View {
        if !action.actionOptions.isEmpty {
            SettingsCard("Options") {
                VStack(spacing: 0) {
                    ForEach(Array(action.actionOptions.enumerated()), id: \.element.id) { index, option in
                        if index > 0 {
                            SettingsDivider(insetLeading: SettingsDesignTokens.sectionCardPaddingH)
                        }
                        DynamicOptionRowView(
                            actionID: action.id,
                            option: option,
                            optionStore: SecretActionOptionStore(),
                            missingOptionIDs: Set(configurationRequest?.missingOptionIDs ?? [])
                        )
                        .padding(.horizontal, SettingsDesignTokens.sectionCardPaddingH)
                        .padding(.vertical, SettingsDesignTokens.sectionCardPaddingV)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var logicCard: some View {
        if model.logicEditable {
            SettingsCard("Execution Logic") {
                CustomActionLogicForm(draft: $model.draft, showTypePicker: true, showHints: false)
            }
        } else if model.manifestMissing {
            SettingsInlineBanner(
                message: String(localized: "This action is a standalone script file with no editable manifest. Re-create it as an extension package to customize its behavior."),
                severity: .info,
                systemImage: "exclamationmark.triangle"
            )
        }
    }

    // MARK: - Confirmations

    private func confirmDelete() {
        guard model.isCustomAction || model.isCustomAIPreset else { return }
        router.confirmDestructive(
            title: String(localized: "Delete?"),
            message: "",
            confirmTitle: String(localized: "Delete")
        ) {
            model.deleteAction()
        }
    }

    private func confirmUninstall(packageID: String) {
        let displayTitle = model.customTitle.isEmpty ? action.title : model.customTitle
        router.confirmDestructive(
            title: String(localized: "Uninstall \(displayTitle)?"),
            message: String(localized: "This will remove the extension and all of its commands from OpenClip."),
            confirmTitle: String(localized: "Uninstall")
        ) {
            model.uninstallPackage(packageID)
        }
    }

    // MARK: - Compatibility Forwarders (Manifest & Appearance)

    nonisolated static func locateManifest(for action: any Action, in directory: URL = Constants.extensionsDirectory) -> LocatedManifest? {
        ActionManifestEditor.locateManifest(for: action, in: directory)
    }

    static func locatedEntryBacks(actionID: String, in state: LocatedManifest) -> Bool {
        ActionManifestEditor.locatedEntryBacks(actionID: actionID, in: state)
    }

    nonisolated static func targetMetadata(for actionID: String, in state: LocatedManifest) -> ExtensionActionMetadata? {
        ActionManifestEditor.targetMetadata(for: actionID, in: state)
    }

    nonisolated static func scriptContent(for meta: ExtensionActionMetadata, in state: LocatedManifest) -> String? {
        ActionManifestEditor.scriptContent(for: meta, in: state)
    }

    static func isLogicEditable(manifestIdentifier: String) -> Bool {
        ActionManifestEditor.isLogicEditable(manifestIdentifier: manifestIdentifier)
    }

    nonisolated static func unwrapBase(_ action: any Action) -> any Action {
        ActionManifestEditor.unwrapBase(action)
    }

    nonisolated static func computeCanProduceTextOutput(
        for action: any Action,
        manifestState: LocatedManifest?,
        customIsOpenURL: Bool
    ) -> Bool {
        ActionManifestEditor.computeCanProduceTextOutput(
            for: action,
            manifestState: manifestState,
            customIsOpenURL: customIsOpenURL
        )
    }

    static func canProduceTextOutput(for action: any Action, manifestState: LocatedManifest?) -> Bool {
        ActionManifestEditor.computeCanProduceTextOutput(for: action, manifestState: manifestState, customIsOpenURL: false)
    }

    static func jsProducesText(code: String) -> Bool {
        ScriptOutputSniffers.jsProducesText(code: code)
    }

    static func appleScriptProducesText(code: String) -> Bool {
        ScriptOutputSniffers.appleScriptProducesText(code: code)
    }

    static func shellProducesText(code: String) -> Bool {
        ScriptOutputSniffers.shellProducesText(code: code)
    }

    static func rebuiltActionMetadata(
        from meta: ExtensionActionMetadata,
        title: String?,
        icon: String?,
        url: String?,
        type: String?,
        scriptCode: String?,
        isAsync: Bool?,
        keepLocalizedTitle: Bool
    ) -> ExtensionActionMetadata {
        ActionManifestEditor.rebuiltActionMetadata(
            from: meta,
            title: title,
            icon: icon,
            url: url,
            type: type,
            scriptCode: scriptCode,
            isAsync: isAsync,
            keepLocalizedTitle: keepLocalizedTitle
        )
    }

    static func replacingAction(
        in manifest: ExtensionMetadata,
        at index: Int,
        with updatedMeta: ExtensionActionMetadata
    ) -> ExtensionMetadata {
        ActionManifestEditor.replacingAction(in: manifest, at: index, with: updatedMeta)
    }

    static func defaultDeliveryPrefString(for action: any Action) -> String {
        ActionEditorModel.defaultDeliveryPrefString(for: action)
    }

    static func displayModeTag(for barDisplay: ActionBarDisplay) -> Int {
        BarDisplayPicker.displayModeTag(for: barDisplay)
    }

    static func barDisplay(forTag tag: Int) -> ActionBarDisplay {
        BarDisplayPicker.barDisplay(forTag: tag)
    }

    static func initialDisplayMode(
        override: ActionOverride?,
        actionIcon: ActionIcon,
        barDisplay: ActionBarDisplay = .icon
    ) -> Int {
        ActionEditorModel.initialDisplayMode(override: override, actionIcon: actionIcon, barDisplay: barDisplay)
    }

    static func iconModeFallbackSymbol(for action: any Action) -> String? {
        ActionEditorModel.iconModeFallbackSymbol(for: action)
    }

    static func resolvedSymbolOverride(current: String, initial: String, stored: String?) -> String? {
        ActionEditorModel.resolvedSymbolOverride(current: current, initial: initial, stored: stored)
    }

    static func resolvedIconModeSymbolOverride(
        displayMode: Int,
        current: String,
        initial: String,
        stored: String?,
        action: any Action
    ) -> String? {
        ActionEditorModel.resolvedIconModeSymbolOverride(
            displayMode: displayMode,
            current: current,
            initial: initial,
            stored: stored,
            action: action
        )
    }

    static func sanitizedStoredSymbol(_ raw: String?, actionIcon: ActionIcon) -> String? {
        ActionEditorModel.sanitizedStoredSymbol(raw, actionIcon: actionIcon)
    }
}
