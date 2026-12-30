// PopupBarActionLabel.swift
// OpenClip
//
// Shared popup-bar / sub-bar action label supporting icon-only, title-only, and icon + title (`both`).

import SwiftUI
import Core

@MainActor
struct PopupBarActionLabel: View {
    let icon: ActionIcon
    let title: String
    let display: ActionBarDisplay
    let scale: CGFloat
    var textHorizontalPadding: CGFloat = 7.0

    static func isWidePill(icon: ActionIcon, title: String, display: ActionBarDisplay) -> Bool {
        if display == .both {
            return !title.isEmpty
        }
        if display == .title {
            if case .text(let txt) = icon { return !ActionTextIconStyle.isCompactGlyph(txt) }
            return !ActionTextIconStyle.isCompactGlyph(title)
        }
        if case .text(let txt) = icon {
            return !ActionTextIconStyle.isCompactGlyph(txt)
        }
        return false
    }

    private var isWidePill: Bool {
        Self.isWidePill(icon: icon, title: title, display: display)
    }

    var body: some View {
        Group {
            switch display {
            case .icon:
                ActionIconView(icon: icon, size: 15.5, scale: scale)
            case .title:
                let textIcon: ActionIcon = {
                    if case .text = icon { return icon }
                    return .text(title)
                }()
                ActionIconView(icon: textIcon, size: 15.5, scale: scale)
            case .both:
                HStack(spacing: 5 * scale) {
                    ActionIconView(icon: icon, size: 14, scale: scale)
                    if !title.isEmpty {
                        Text(title)
                            .font(.system(size: 14 * scale, weight: .regular))
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .frame(maxWidth: 120 * scale, alignment: .leading)
                    }
                }
            }
        }
        .padding(.horizontal, isWidePill ? (display == .both ? 9.0 : textHorizontalPadding) * scale : 0.0)
    }
}
