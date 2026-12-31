// PopupActionPillButton.swift
// OpenClip
//
// Shared capsule action buttons and shortcut chips for result card and search palette footers.
import SwiftUI

struct PopupShortcutChip: View {
    let shortcut: String
    var scale: CGFloat = 1.0
    var color: Color? = nil

    var body: some View {
        Group {
            if shortcut == "⏎" {
                Image(systemName: "return")
                    .font(.system(size: 10 * scale, weight: .semibold, design: .rounded))
            } else {
                Text(shortcut)
                    .font(.system(size: 11 * scale, weight: .semibold, design: .rounded))
            }
        }
        .foregroundColor(color)
        .accessibilityHidden(true)
    }
}

struct PopupActionPillButton: View {
    let title: String
    var shortcut: String? = nil
    var isPrimary: Bool = false
    let effectiveTheme: String
    var scale: CGFloat = 1.0
    var horizontalPadding: CGFloat = 10
    var verticalPadding: CGFloat = 6
    var help: String? = nil
    var accessibilityLabel: String? = nil
    let action: @MainActor () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var isHovered = false

    private var foregroundColor: Color {
        isPrimary ? .white : PopupThemeModel.restForeground(for: effectiveTheme).opacity(0.85)
    }

    private var shortcutColor: Color {
        isPrimary ? .white.opacity(0.9) : PopupThemeModel.restSecondary(for: effectiveTheme)
    }

    var body: some View {
        Button {
            action()
        } label: {
            HStack(spacing: 4 * scale) {
                Text(title)
                    .font(.system(size: 11.5 * scale, weight: isPrimary ? .semibold : .medium))
                if let shortcut {
                    PopupShortcutChip(shortcut: shortcut, scale: scale, color: shortcutColor)
                }
            }
            .lineLimit(1)
            .fixedSize()
            .foregroundColor(foregroundColor)
            .padding(.horizontal, horizontalPadding * scale)
            .padding(.vertical, verticalPadding * scale)
            .popupFooterButtonChrome(
                effectiveTheme: effectiveTheme,
                colorScheme: colorScheme,
                isHovered: isHovered,
                tint: isPrimary ? .accentColor : nil
            )
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help(help ?? "")
        .modifier(OptionalAccessibilityLabelModifier(label: accessibilityLabel))
        .onHover { isHovered = $0 }
    }
}

private struct OptionalAccessibilityLabelModifier: ViewModifier {
    let label: String?

    @ViewBuilder
    func body(content: Content) -> some View {
        if let label {
            content.accessibilityLabel(label)
        } else {
            content
        }
    }
}
