// ActionAppearanceFields.swift
// OpenClip
//
// Provides reusable SwiftUI form controls for customizing action titles, icon symbols, and display modes.
import SwiftUI
import Core

/// Reusable appearance configuration form fields: Hero Icon on the left, Title + Display Mode on the right.
struct ActionAppearanceFields: View {
    @Binding var title: String
    /// Native title shown in Show-Text mode when the name field is empty.
    let displayTextFallback: String
    @Binding var iconSymbol: String
    /// Seed symbol ("" when not symbol-representable); tells a user-picked symbol from the baseline.
    let initialIconSymbol: String
    /// Effective current icon until the user picks a replacement; nil when `iconSymbol` fully describes it.
    let baseIcon: ActionIcon?
    @Binding var displayMode: Int // 0 = Show Icon, 1 = Show Text, 2 = Both
    /// Show-Icon fallback for text-glyph builtins (Copy/Cut/Paste) until a replacement is picked.
    var textGlyphFallbackSymbol: String? = nil
    var onPickIcon: (() -> Void)? = nil

    private var previewIcon: ActionIcon {
        Self.resolvedPreviewIcon(
            displayMode: 0,
            title: title,
            displayTextFallback: displayTextFallback,
            iconSymbol: iconSymbol,
            initialIconSymbol: initialIconSymbol,
            baseIcon: baseIcon,
            textGlyphFallbackSymbol: textGlyphFallbackSymbol
        )
    }

    /// Mirrors `ActionCustomizationManager.popupIcon`; keep the two in sync.
    static func resolvedPreviewIcon(
        displayMode: Int,
        title: String,
        displayTextFallback: String,
        iconSymbol: String,
        initialIconSymbol: String,
        baseIcon: ActionIcon?,
        textGlyphFallbackSymbol: String? = nil
    ) -> ActionIcon {
        if displayMode == 1 {
            let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
            return .text(trimmed.isEmpty ? displayTextFallback : trimmed)
        }
        if iconSymbol.isEmpty {
            if case .text? = baseIcon, let fallback = textGlyphFallbackSymbol {
                return .symbol(fallback)
            }
            return baseIcon ?? .symbol(Constants.defaultIconSymbol)
        }
        if iconSymbol == initialIconSymbol, let base = baseIcon {
            return base
        }
        return ActionIcon.resolve(from: iconSymbol)
    }

    private var iconButtonHelp: String {
        switch previewIcon {
        case .symbol(let name):
            return name.isEmpty ? String(localized: "Choose icon") : String(localized: "Icon: \(name) — click to change")
        case .text(let text):
            if displayMode == 1 {
                return String(localized: "Popup bar shows “\(text)” — click to choose the icon for icon mode")
            }
            return String(localized: "Text glyph “\(text)” — click to replace with an icon")
        case .url:
            return String(localized: "Remote image — click to replace with an icon")
        case .local(let url):
            if url.path.hasPrefix(Constants.customIconsDirectory.path) {
                return String(localized: "Custom icon “\(url.lastPathComponent)” — click to change")
            }
            return String(localized: "Package image “\(url.lastPathComponent)” — click to replace with an icon")
        }
    }

    var body: some View {
        HStack(alignment: .center, spacing: 14) {
            HeroIconPickerButton(
                selectedSymbol: $iconSymbol,
                previewIcon: previewIcon,
                iconSize: 22,
                helpText: iconButtonHelp,
                onOpen: onPickIcon
            )

            VStack(alignment: .leading, spacing: 8) {
                TextField("Action Name", text: $title)
                    .font(.system(size: 13, weight: .medium))
                    .textFieldStyle(.roundedBorder)

                BarDisplayPicker(displayMode: $displayMode)
            }
        }
        .padding(14)
    }
}

// MARK: - Icon Picker Page

/// Icon chooser page. Writes to the binding the router was handed; picking an icon leaves the page.
@MainActor
struct IconPickerPage: View {
    @ObservedObject private var router = SettingsRouter.shared

    var body: some View {
        if let target = router.iconTarget {
            IconPickerView(selectedSymbol: target, fillsAvailableHeight: true) {
                router.pop()
            }
            .padding(20)
            .settingsPaneWidth()
        } else {
            // Nothing to write to: the chooser was reached without an editor underneath it.
            Color.clear.onAppear { router.pop() }
        }
    }
}
