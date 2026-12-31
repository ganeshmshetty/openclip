// SearchPaletteRow.swift
// OpenClip
//
// Shared row chrome, selection/hover states, and ⌘-digit badge for action and AI prompt rows in PopupSearchView.
import SwiftUI
import Core

struct SearchPaletteRow<Icon: View>: View {
    let index: Int
    let title: String
    let isSelected: Bool
    let isHovered: Bool
    let isCommandPressed: Bool
    let effectiveTheme: String
    let colorScheme: ColorScheme
    let windowScale: CGFloat
    let textScale: CGFloat
    let rowHeight: CGFloat
    let rowCornerRadius: CGFloat
    var badge: String? = nil
    var inlineResult: InlineResultValue? = nil
    var displayOnlyInlineResult: Bool = false
    var shortcutHint: String? = nil
    var accessibilityLabelText: String? = nil
    var accessibilityValueText: String? = nil
    let onClick: @MainActor () -> Void
    let onLocalHover: @MainActor (Bool) -> Void
    @ViewBuilder let icon: () -> Icon

    private var foreground: Color {
        PopupThemeModel.restForeground(for: effectiveTheme)
    }

    private var trailingForeground: Color {
        (isSelected || isHovered)
            ? foreground
            : PopupThemeModel.restSecondary(for: effectiveTheme)
    }

    var body: some View {
        let rowShape = RoundedRectangle(cornerRadius: rowCornerRadius, style: .continuous)

        Button {
            onClick()
        } label: {
            HStack(spacing: 12 * windowScale) {
                icon()
                    .font(.system(size: 13 * textScale, weight: .regular))
                    .frame(width: 20 * windowScale, alignment: .center)
                    .foregroundColor(foreground)

                Text(title)
                    .font(.system(size: 13 * textScale, weight: .regular))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .foregroundColor(foreground)

                Spacer(minLength: 8 * windowScale)

                if let badge {
                    Text(badge)
                        .font(.system(size: 10 * textScale, weight: .medium))
                        .foregroundColor(trailingForeground)
                }

                if let inlineResult, (!isCommandPressed || displayOnlyInlineResult) {
                    InlineResultLabel(
                        value: inlineResult,
                        surface: .search,
                        scale: textScale,
                        foreground: trailingForeground
                    )
                    .helpIfPresent(displayOnlyInlineResult ? inlineResult.rawValue : nil)
                    .transition(.opacity)
                } else if isCommandPressed, let shortcutHint {
                    Text(shortcutHint)
                        .font(.system(size: 11 * textScale, weight: .medium, design: .rounded))
                        .monospacedDigit()
                        .foregroundColor(trailingForeground)
                        .padding(.horizontal, 5 * windowScale)
                        .padding(.vertical, 2 * windowScale)
                        .background(
                            Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.05),
                            in: RoundedRectangle(cornerRadius: 4 * windowScale, style: .continuous)
                        )
                        .transition(.opacity)
                        .accessibilityLabel("Command \(index + 1)")
                }
            }
            .padding(.horizontal, 10 * windowScale)
            .frame(height: rowHeight)
            .animation(.easeInOut(duration: PopupMetrics.inlineCrossFadeDuration), value: isCommandPressed)
            .background(rowBackground(in: rowShape))
            .contentShape(rowShape)
        }
        .buttonStyle(.plain)
        .modifier(RowAccessibilityModifier(label: accessibilityLabelText, value: accessibilityValueText))
        .searchHoverTarget(.row(index))
        .onHover { hovering in
            onLocalHover(hovering)
        }
    }

    @ViewBuilder
    private func rowBackground(in shape: RoundedRectangle) -> some View {
        if isSelected {
            let fillOpacity = colorScheme == .dark
                ? (isHovered ? 0.19 : 0.16)
                : (isHovered ? 0.13 : 0.11)
            let borderOpacity = colorScheme == .dark ? 0.06 : 0.04
            shape
                .fill(Color.primary.opacity(fillOpacity))
                .overlay(shape.stroke(Color.primary.opacity(borderOpacity), lineWidth: 0.5))
        } else if isHovered {
            let fillOpacity = colorScheme == .dark ? 0.08 : 0.05
            let borderOpacity = colorScheme == .dark ? 0.05 : 0.03
            shape
                .fill(Color.primary.opacity(fillOpacity))
                .overlay(shape.stroke(Color.primary.opacity(borderOpacity), lineWidth: 0.5))
        } else {
            Color.clear
        }
    }
}

private struct RowAccessibilityModifier: ViewModifier {
    let label: String?
    let value: String?

    @ViewBuilder
    func body(content: Content) -> some View {
        switch (label, value) {
        case (let label?, let value?):
            content.accessibilityLabel(label).accessibilityValue(value)
        case (let label?, nil):
            content.accessibilityLabel(label)
        case (nil, let value?):
            content.accessibilityValue(value)
        case (nil, nil):
            content
        }
    }
}
