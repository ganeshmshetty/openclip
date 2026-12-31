// ActionAppearanceComponents.swift
// OpenClip
//
// Shared building blocks for action and group editors: hero icon picker button, popup-bar display
// mode picker, monospaced code editor chrome, and custom action execution-logic form/draft.
import SwiftUI
import Core

// MARK: - Hero Icon Picker Button

struct HeroIconPickerButton: View {
    @Binding var selectedSymbol: String
    let previewIcon: ActionIcon
    var iconSize: CGFloat = 22
    var helpText: String = String(localized: "Choose icon")
    var onOpen: (() -> Void)? = nil

    @State private var isPresented = false
    @State private var isHovered = false

    @ViewBuilder
    private var iconContent: some View {
        if case .text(let text) = previewIcon, !text.isEmpty, !ActionTextIconStyle.isCompactGlyph(text) {
            Text(text)
                .font(.system(size: 13, weight: .semibold, design: .rounded))
                .lineLimit(1)
                .padding(.horizontal, 4)
        } else {
            ActionIconView(icon: previewIcon, size: iconSize)
        }
    }

    var body: some View {
        Button {
            isPresented = true
            onOpen?()
        } label: {
            ZStack(alignment: .bottomTrailing) {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color.primary.opacity(isHovered ? 0.09 : 0.05))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .stroke(Color.primary.opacity(isHovered ? 0.22 : 0.10), lineWidth: 1)
                    )
                    .frame(width: 48, height: 48)

                iconContent
                    .frame(width: 48, height: 48)

                Image(systemName: "pencil.circle.fill")
                    .font(.system(size: 17))
                    .foregroundStyle(.secondary)
                    .background(Circle().fill(Color(nsColor: .windowBackgroundColor)).padding(1))
                    .offset(x: 2, y: 2)
                    .opacity(isHovered ? 1.0 : 0.6)
            }
        }
        .buttonStyle(.plain)
        .help(helpText)
        .onHover { isHovered = $0 }
        .accessibilityLabel(String(localized: "Choose icon"))
        .popover(isPresented: $isPresented, arrowEdge: .bottom) {
            IconPickerPopover(selectedSymbol: $selectedSymbol) {
                isPresented = false
            }
        }
    }
}

// MARK: - Bar Display Picker

struct BarDisplayPicker: View {
    @Binding var displayMode: Int
    var showLabel: Bool = true
    var disabled: Bool = false

    static func displayModeTag(for barDisplay: ActionBarDisplay) -> Int {
        switch barDisplay {
        case .icon: return 0
        case .title: return 1
        case .both: return 2
        }
    }

    static func barDisplay(forTag tag: Int) -> ActionBarDisplay {
        switch tag {
        case 1: return .title
        case 2: return .both
        default: return .icon
        }
    }

    var body: some View {
        HStack(spacing: 8) {
            if showLabel {
                Text("Show as:")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Picker("", selection: $displayMode) {
                Text("Icon").tag(0)
                Text("Text").tag(1)
                Text("Both").tag(2)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 195)
            .disabled(disabled)
        }
    }
}

// MARK: - Monospaced Code Editor Box

struct MonospacedCodeEditorBox: View {
    @Binding var text: String
    let height: CGFloat

    var body: some View {
        TextEditor(text: $text)
            .font(.system(.body, design: .monospaced))
            .frame(height: height)
            .scrollContentBackground(.hidden)
            .padding(6)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(SettingsDesignTokens.navPillBackground)
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .stroke(SettingsDesignTokens.navPillBorder)
                    )
            )
    }
}

// MARK: - Custom Action Draft & Logic Form

enum CustomActionKind: Hashable, Sendable {
    case openURL
    case textSnippet
    case shellScript
    case javaScript

    init(initialKind: String?) {
        switch initialKind {
        case "snippet", "textSnippet": self = .textSnippet
        case "shell", "shellScript": self = .shellScript
        case "js", "javascript": self = .javaScript
        default: self = .openURL
        }
    }

    var defaultIconSymbol: String {
        switch self {
        case .openURL: return "safari.fill"
        case .textSnippet: return "text.quote"
        case .shellScript: return "terminal.fill"
        case .javaScript: return "curlybraces"
        }
    }
}

struct CustomActionDraft: Equatable, Sendable {
    var kind: CustomActionKind
    var urlTemplate: String
    var snippetTemplate: String
    var shellScript: String
    var javaScript: String
    var jsIsAsync: Bool
    var replaceSelection: Bool

    static func editorDefault() -> CustomActionDraft {
        CustomActionDraft(
            kind: .textSnippet,
            urlTemplate: "https://www.google.com/search?q={text}",
            snippetTemplate: "{text}",
            shellScript: "echo $OPENCLIP_TEXT",
            javaScript: "function action(text) {\n    return text.toUpperCase();\n}",
            jsIsAsync: false,
            replaceSelection: true
        )
    }

    static func newActionDefault(kind: CustomActionKind) -> CustomActionDraft {
        CustomActionDraft(
            kind: kind,
            urlTemplate: "https://google.com/search?q={text}",
            snippetTemplate: "**{text}**",
            shellScript: "echo \"$OPENCLIP_TEXT\" | tr '[:lower:]' '[:upper:]'",
            javaScript: "function action(text) {\n    return text.toUpperCase();\n}",
            jsIsAsync: false,
            replaceSelection: kind == .javaScript
        )
    }

    mutating func load(from type: CustomActionType) {
        switch type {
        case .openURL(let url):
            kind = .openURL
            urlTemplate = url
        case .textSnippet(let snippet):
            kind = .textSnippet
            snippetTemplate = snippet
        case .shellScript(let script, let replace):
            kind = .shellScript
            shellScript = script
            replaceSelection = replace
        case .javaScript(let script, let isAsync, let replace):
            kind = .javaScript
            javaScript = script
            jsIsAsync = isAsync
            replaceSelection = replace
        }
    }

    mutating func load(from metadata: ExtensionActionMetadata) -> Bool {
        switch metadata.kind {
        case .url, .webSearch:
            urlTemplate = metadata.url ?? ""
            kind = .openURL
            return true
        case .textSnippet:
            snippetTemplate = metadata.scriptCode ?? ""
            kind = .textSnippet
            return true
        case .shellInline:
            shellScript = metadata.scriptCode ?? ""
            kind = .shellScript
            return true
        case .js:
            javaScript = metadata.scriptCode ?? ""
            jsIsAsync = metadata.isAsync ?? false
            kind = .javaScript
            return true
        default:
            return false
        }
    }

    func makeCustomActionType() -> CustomActionType {
        switch kind {
        case .openURL:
            return .openURL(urlTemplate: urlTemplate)
        case .textSnippet:
            return .textSnippet(template: snippetTemplate)
        case .shellScript:
            return .shellScript(script: shellScript, replaceSelection: replaceSelection)
        case .javaScript:
            return .javaScript(script: javaScript, isAsync: jsIsAsync, replaceSelection: replaceSelection)
        }
    }
}

struct CustomActionLogicForm: View {
    @Binding var draft: CustomActionDraft
    var showTypePicker: Bool = true
    var showHints: Bool = false

    var body: some View {
        VStack(spacing: 0) {
            if showTypePicker {
                HStack {
                    Text("Type")
                        .font(.subheadline)
                        .foregroundStyle(.primary)
                    Spacer()
                    Picker("", selection: $draft.kind) {
                        Text("Open URL").tag(CustomActionKind.openURL)
                        Text("Text Snippet").tag(CustomActionKind.textSnippet)
                        Text("Shell Script").tag(CustomActionKind.shellScript)
                        Text("JavaScript").tag(CustomActionKind.javaScript)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                }
                .padding(.horizontal, SettingsDesignTokens.sectionCardPaddingH)
                .padding(.vertical, SettingsDesignTokens.sectionCardPaddingV)

                SettingsDivider(insetLeading: SettingsDesignTokens.sectionCardPaddingH)
            }

            Group {
                switch draft.kind {
                case .openURL:
                    VStack(alignment: .leading, spacing: 6) {
                        Text("URL Template")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        TextField("https://example.com/search?q={text}", text: $draft.urlTemplate)
                            .textFieldStyle(.plain)
                            .padding(8)
                            .background(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(SettingsDesignTokens.navPillBackground)
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                                            .stroke(SettingsDesignTokens.navPillBorder)
                                    )
                            )
                        if showHints {
                            Text("Use **{text}** or **{selection}** as a placeholder for the selected text.")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                case .textSnippet:
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Snippet Template")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        MonospacedCodeEditorBox(text: $draft.snippetTemplate, height: 90)
                        if showHints {
                            Text("Use **{text}** or **{selection}** as a placeholder for the selected text.")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                case .shellScript:
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Shell Script (Zsh)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        MonospacedCodeEditorBox(text: $draft.shellScript, height: 110)
                        Toggle("Replace selected text with output", isOn: $draft.replaceSelection)
                            .font(.subheadline)
                        if showHints {
                            Text("Use **$OPENCLIP_TEXT** for the selected text.")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                case .javaScript:
                    VStack(alignment: .leading, spacing: 8) {
                        Text("JavaScript (JSC)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        MonospacedCodeEditorBox(text: $draft.javaScript, height: 120)
                        Toggle("Replace selected text with output", isOn: $draft.replaceSelection)
                            .font(.subheadline)
                        Toggle("Run asynchronously (enable promises & fetch)", isOn: $draft.jsIsAsync)
                            .font(.subheadline)
                        if showHints {
                            Text("Return a value from **action(text)**, or use **openclip.copy()**, **openclip.paste()**, **openclip.fetch()**, etc.")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, SettingsDesignTokens.sectionCardPaddingH)
            .padding(.vertical, 10)
        }
    }
}
