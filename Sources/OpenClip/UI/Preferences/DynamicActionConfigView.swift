// DynamicActionConfigView.swift
// OpenClip
//
// Dynamically constructs configuration form rows for extension options, reading and writing
// values through the injected option store (KeychainActionOptionStore since Phase 7 — secrets
// route to Keychain, non-secrets to SettingsStore). Rows for required-but-unset options are
// highlighted with a red border + "Required" caption (surfaced via `missingOptionIDs`).
// Formatted with macOS Inset Grouped horizontal alignment (label on left, control on right).
import SwiftUI
import Core

@MainActor
public struct DynamicActionConfigView: View {
    let actionID: String
    let options: [ExtensionOption]
    let optionStore: any ActionOptionReading & ActionOptionWriting
    var missingOptionIDs: Set<String> = []

    public init(
        actionID: String,
        options: [ExtensionOption],
        optionStore: any ActionOptionReading & ActionOptionWriting = SecretActionOptionStore(),
        missingOptionIDs: Set<String> = []
    ) {
        self.actionID = actionID
        self.options = options
        self.optionStore = optionStore
        self.missingOptionIDs = missingOptionIDs
    }

    public var body: some View {
        ForEach(options, id: \.id) { option in
            DynamicOptionRowView(
                actionID: actionID,
                option: option,
                optionStore: optionStore,
                missingOptionIDs: missingOptionIDs
            )
        }
    }
}

@MainActor
struct DynamicOptionRowView: View {
    let actionID: String
    let option: ExtensionOption
    let optionStore: any ActionOptionReading & ActionOptionWriting
    var missingOptionIDs: Set<String> = []

    @State private var storedValue: String
    @State private var persistedValue: String
    @State private var pendingWriteTask: Task<Void, Never>?
    @State private var isSecretRevealed = false
    @FocusState private var isFieldFocused: Bool

    private static let writeDebounceNanoseconds: UInt64 = 350_000_000

    init(
        actionID: String,
        option: ExtensionOption,
        optionStore: any ActionOptionReading & ActionOptionWriting,
        missingOptionIDs: Set<String> = []
    ) {
        self.actionID = actionID
        self.option = option
        self.optionStore = optionStore
        self.missingOptionIDs = missingOptionIDs
        let initialValue = optionStore.stringValue(actionID: actionID, option: option)
        _storedValue = State(initialValue: initialValue)
        _persistedValue = State(initialValue: initialValue)
    }

    private var isMissing: Bool { missingOptionIDs.contains(option.identifier) }

    private var immediateBinding: Binding<String> {
        Binding(
            get: { storedValue },
            set: { writeImmediately($0) }
        )
    }

    private var debouncedBinding: Binding<String> {
        Binding(
            get: { storedValue },
            set: { newValue in
                storedValue = newValue
                schedulePendingWrite()
            }
        )
    }

    private func schedulePendingWrite() {
        pendingWriteTask?.cancel()
        pendingWriteTask = nil
        guard storedValue != persistedValue else { return }
        pendingWriteTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: Self.writeDebounceNanoseconds)
            guard !Task.isCancelled else { return }
            pendingWriteTask = nil
            flushPendingWrite()
        }
    }

    private func flushPendingWrite() {
        pendingWriteTask?.cancel()
        pendingWriteTask = nil
        guard storedValue != persistedValue else { return }
        persist(storedValue)
    }

    private func writeImmediately(_ newValue: String) {
        pendingWriteTask?.cancel()
        pendingWriteTask = nil
        storedValue = newValue
        guard newValue != persistedValue else { return }
        persist(newValue)
    }

    private func persist(_ value: String) {
        optionStore.setStringValue(value, actionID: actionID, option: option)
        let readback = optionStore.stringValue(actionID: actionID, option: option)
        if Self.writeSucceeded(value: value, readback: readback, defaultValue: option.defaultValue) {
            persistedValue = value
        }
    }

    nonisolated static func writeSucceeded(value: String, readback: String, defaultValue: String?) -> Bool {
        readback == value || (value.isEmpty && readback == (defaultValue ?? ""))
    }

    var body: some View {
        if isSearchURLOption {
            SearchEngineURLOptionView(
                actionID: actionID,
                option: option,
                optionStore: optionStore,
                isMissing: isMissing
            )
        } else {
            standardRowBody
        }
    }

    /// Search action's `url` option gets a search-engine preset picker instead of a bare template field.
    private var isSearchURLOption: Bool {
        actionID == SearchAction().id && option.identifier == "url"
    }

    private func pasteFromClipboard(isSecret: Bool) {
        guard let clipboardText = NSPasteboard.general.string(forType: .string) else { return }
        let textToPaste = isSecret ? clipboardText.trimmingCharacters(in: .whitespacesAndNewlines) : clipboardText
        guard !textToPaste.isEmpty else { return }
        writeImmediately(textToPaste)
    }

    private func clearField() {
        writeImmediately("")
    }

    @ViewBuilder
    private func contextMenuContent(isSecret: Bool) -> some View {
        Button(String(localized: "Paste")) {
            pasteFromClipboard(isSecret: isSecret)
        }
        if !storedValue.isEmpty {
            Button(String(localized: "Copy")) {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(storedValue, forType: .string)
            }
            Divider()
            Button(String(localized: "Clear")) {
                clearField()
            }
        }
    }

    @ViewBuilder
    private var secretInputField: some View {
        HStack(spacing: 5) {
            Group {
                if isSecretRevealed {
                    TextField("", text: debouncedBinding, prompt: Text(option.label))
                        .focused($isFieldFocused)
                        .onSubmit { flushPendingWrite() }
                } else {
                    SecureField("", text: debouncedBinding, prompt: Text(option.label))
                        .focused($isFieldFocused)
                        .onSubmit { flushPendingWrite() }
                }
            }
            .textFieldStyle(.roundedBorder)
            .labelsHidden()
            .frame(maxWidth: 200)
            .missingFieldHighlight(isMissing)
            .contextMenu {
                contextMenuContent(isSecret: true)
            }

            Button {
                isSecretRevealed.toggle()
            } label: {
                Image(systemName: isSecretRevealed ? "eye.slash" : "eye")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .frame(width: 18, height: 18)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(isSecretRevealed ? String(localized: "Hide Secret") : String(localized: "Show Secret"))
        }
    }

    @ViewBuilder
    private func stringInputField(isSecret: Bool) -> some View {
        TextField("", text: debouncedBinding, prompt: Text(option.label))
            .focused($isFieldFocused)
            .onSubmit { flushPendingWrite() }
            .textFieldStyle(.roundedBorder)
            .labelsHidden()
            .frame(maxWidth: 200)
            .missingFieldHighlight(isMissing)
            .contextMenu {
                contextMenuContent(isSecret: isSecret)
            }
    }

    private var standardRowBody: some View {
        HStack(spacing: 12) {
            HStack(spacing: 6) {
                Text(option.label)
                    .font(.subheadline)
                    .foregroundColor(.primary)

                if isMissing {
                    Text("Required")
                        .font(.caption2)
                        .fontWeight(.semibold)
                        .foregroundColor(.red)
                }
            }

            Spacer(minLength: 8)

            switch option.type {
            case .boolean:
                Toggle("", isOn: Binding(
                    get: { storedValue == "true" },
                    set: { writeImmediately($0 ? "true" : "false") }
                ))
                .toggleStyle(.switch)
                .labelsHidden()
                .missingFieldHighlight(isMissing)

            case .multiple:
                if let structuredChoices = option.choices, !structuredChoices.isEmpty {
                    Picker("", selection: immediateBinding) {
                        ForEach(structuredChoices) { choice in
                            Text(choice.label).tag(choice.value)
                        }
                    }
                    .pickerStyle(.menu)
                    .labelsHidden()
                    .missingFieldHighlight(isMissing)
                } else if let choices = option.options, !choices.isEmpty {
                    Picker("", selection: immediateBinding) {
                        ForEach(choices, id: \.self) { choice in
                            Text(Self.choiceDisplayLabel(choice)).tag(choice)
                        }
                    }
                    .pickerStyle(.menu)
                    .labelsHidden()
                    .missingFieldHighlight(isMissing)
                } else {
                    stringInputField(isSecret: false)
                }

            case .secret:
                secretInputField

            case .string:
                stringInputField(isSecret: false)
            }
        }
        .padding(.vertical, 2)
        .onChange(of: isFieldFocused) { _, focused in
            if !focused {
                flushPendingWrite()
            }
        }
        .onDisappear {
            flushPendingWrite()
        }
    }

    static func choiceDisplayLabel(_ choice: String) -> String {
        switch choice.lowercased() {
        case "card": return String(localized: "Return meaning")
        case "popover": return String(localized: "Show Look Up popover")
        case "dictionary": return String(localized: "Open in Dictionary app")
        case "native": return String(localized: "Native (Default .ics)")
        case "busycal": return "BusyCal"
        case "fantastical": return "Fantastical"
        case "apple": return String(localized: "Apple Calendar")
        case "google": return String(localized: "Google Calendar")
        default:
            // Preserve author-specified casing (e.g. "UTC", "USD", "12h", "CET").
            // Only title-case letter-leading, all-lowercase slugs (e.g. "english" -> "English").
            if choice.first?.isLetter == true, choice == choice.lowercased() {
                return choice.capitalized
            }
            return choice
        }
    }
}

/// Search-engine preset picker for the built-in Search action's URL option; a `{query}` template stays reachable via "Custom...".
/// Writes go through the injected option store, which stays the single source of truth.
@MainActor
private struct SearchEngineURLOptionView: View {
    let actionID: String
    let option: ExtensionOption
    let optionStore: any ActionOptionReading & ActionOptionWriting
    var isMissing: Bool

    private enum SearchEngineSelection: Hashable {
        case preset(String) // stable preset id
        case custom
    }

    @State private var selection: SearchEngineSelection
    @State private var customTemplate: String

    init(
        actionID: String,
        option: ExtensionOption,
        optionStore: any ActionOptionReading & ActionOptionWriting,
        isMissing: Bool
    ) {
        self.actionID = actionID
        self.option = option
        self.optionStore = optionStore
        self.isMissing = isMissing
        let stored = optionStore.stringValue(actionID: actionID, option: option)
        _selection = State(initialValue: Self.initialSelection(for: stored))
        _customTemplate = State(initialValue: stored)
    }

    /// Preset only on exact match; hand-edited or self-hosted endpoints fall back to Custom and are never snapped back.
    private static func initialSelection(for stored: String) -> SearchEngineSelection {
        SearchEnginePreset.preset(matching: stored).map { .preset($0.id) } ?? .custom
    }

    private var pickerBinding: Binding<SearchEngineSelection> {
        Binding(
            get: { selection },
            set: { newValue in
                selection = newValue
                if case .preset(let presetID) = newValue, let preset = SearchEnginePreset.preset(id: presetID) {
                    customTemplate = preset.urlTemplate
                    optionStore.setStringValue(preset.urlTemplate, actionID: actionID, option: option)
                }
            }
        )
    }

    private var customTemplateBinding: Binding<String> {
        Binding(
            get: { customTemplate },
            set: { newValue in
                customTemplate = newValue
                optionStore.setStringValue(newValue, actionID: actionID, option: option)
            }
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                HStack(spacing: 6) {
                    Text(option.label)
                        .font(.subheadline)
                        .foregroundColor(.primary)

                    if isMissing {
                        Text("Required")
                            .font(.caption2)
                            .fontWeight(.semibold)
                            .foregroundColor(.red)
                    }
                }

                Spacer(minLength: 8)

                Picker("", selection: pickerBinding) {
                    ForEach(SearchEnginePreset.all) { preset in
                        Text(preset.displayName).tag(SearchEngineSelection.preset(preset.id))
                    }
                    Text(String(localized: "Custom...")).tag(SearchEngineSelection.custom)
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .frame(maxWidth: 200)
                .missingFieldHighlight(isMissing)
            }

            if selection == .custom {
                TextField("https://example.com/search?q={query}", text: customTemplateBinding)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(.body, design: .monospaced))
                    .missingFieldHighlight(isMissing)
                    .contextMenu {
                        Button(String(localized: "Paste")) {
                            if let pasted = NSPasteboard.general.string(forType: .string) {
                                customTemplate = pasted
                                optionStore.setStringValue(pasted, actionID: actionID, option: option)
                            }
                        }
                        if !customTemplate.isEmpty {
                            Button(String(localized: "Copy")) {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(customTemplate, forType: .string)
                            }
                            Divider()
                            Button(String(localized: "Clear")) {
                                customTemplate = ""
                                optionStore.setStringValue("", actionID: actionID, option: option)
                            }
                        }
                    }
            }
        }
        .padding(.vertical, 2)
    }
}

private extension View {
    /// Emphasizes a required-but-unset option field with a red rounded border. No-op when not missing.
    @ViewBuilder
    func missingFieldHighlight(_ isMissing: Bool) -> some View {
        if isMissing {
            self
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .stroke(Color.red.opacity(0.7), lineWidth: 1)
                )
        } else {
            self
        }
    }
}
