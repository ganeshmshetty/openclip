// PopupSwatch.swift
// OpenClip
//
// Live preview for the Appearance settings: the real `PopupView` over a procedural silk-ribbon
// backdrop, reading the same theme, color mode and scale as the live popup.

import SwiftUI
import AppKit
import Core

@MainActor
struct PopupSwatch: View {
    /// Fixed 13-action set, independent of the user's bar, so pagination is exercised.
    static let actions: [any Action] = [
        CalculateAction(),
        CustomAction(id: "swatch.search", title: "Search", iconName: "magnifyingglass", type: .textSnippet(template: "")),
        CopyAction(),
        CutAction(),
        PasteAction(),
        CustomAction(id: "swatch.define", title: "Define", iconName: "book.closed", type: .textSnippet(template: "")),
        CustomAction(id: "swatch.calendar", title: "Add Event", iconName: "calendar.badge.plus", type: .textSnippet(template: "")),
        CustomAction(id: "swatch.uppercase", title: "Uppercase", iconName: "textformat.size.larger", type: .textSnippet(template: "")),
        CustomAction(id: "swatch.lowercase", title: "Lowercase", iconName: "textformat.size.smaller", type: .textSnippet(template: "")),
        CustomAction(id: "swatch.share", title: "Share", iconName: "square.and.arrow.up", type: .textSnippet(template: "")),
        CustomAction(id: "swatch.translate", title: "Translate", iconName: "character.book.closed", type: .textSnippet(template: "")),
        CustomAction(id: "swatch.summarize", title: "Summarize", iconName: "doc.text.magnifyingglass", type: .textSnippet(template: "")),
        CustomAction(id: "swatch.notes", title: "Add to Notes", iconName: "note.text.badge.plus", type: .textSnippet(template: ""))
    ]

    /// Resting hover state; the preview never observes it, so it can't leak into the real popup.
    private static let hoverState = PopupHoverState()

    var height: CGFloat = 116
    /// Extra headroom above the bar so the drop shadow doesn't make the preview look top-heavy.
    var topInset: CGFloat = 12

    @Setting(SettingKey.popupTheme) private var storedTheme
    @Setting(SettingKey.popupThemeColor) private var storedColor
    @Environment(\.colorScheme) private var systemScheme

    private var category: PopupThemeModel.Category {
        PopupThemeModel.category(fromStored: storedTheme)
    }

    private var effectiveTheme: String {
        if category == .glass { return "glass" }
        return PopupThemeModel.classicToken(appearance: storedColor, systemIsDark: systemScheme == .dark)
    }

    private var effectiveScheme: ColorScheme {
        PopupThemeModel.effectiveScheme(appearance: storedColor, systemIsDark: systemScheme == .dark)
    }

    @StateObject private var modeStore: PopupModeStore = {
        let store = PopupModeStore()
        store.subBarAbove = true
        return store
    }()

    var body: some View {
        let context = ActionContext(selection: mockContext.selection, modifiers: [])
        // The stage owns its size; a wider popup must not enlarge the settings pane.
        Color.clear
        .frame(maxWidth: .infinity)
        .frame(height: height)
        .background {
            GeometryReader { geometry in
                backdrop
                    .frame(width: geometry.size.width, height: geometry.size.height)
                    .clipped()
            }
        }
        .overlay {
            PopupPreviewLayout {
                PopupView(
                    actions: Self.actions,
                    context: context,
                    hoverState: Self.hoverState,
                    presenter: PopupPreviewPresenter(),
                    isStatic: true,
                    modeStore: modeStore
                ) { _ in }
                .fixedSize(horizontal: true, vertical: false)
                .padding(.top, topInset)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: PopupMetrics.cardCornerRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: PopupMetrics.cardCornerRadius, style: .continuous)
                .strokeBorder(SettingsDesignTokens.sectionCardBorder, lineWidth: 0.5)
        )
        .environment(\.colorScheme, effectiveScheme)
        .environment(\.popupInWindowGlass, true)
        .allowsHitTesting(false)
        .animation(.easeInOut(duration: 0.15), value: effectiveTheme)
        .animation(.easeInOut(duration: 0.15), value: effectiveScheme)
    }

    /// Procedural flowing silk ribbons for the glass to blur; palette follows color mode.
    private var backdrop: some View {
        SilkRibbonBackdrop(colorScheme: effectiveScheme)
    }

    private var mockContext: ActionContext {
        let context = SelectionContext(
            text: "OpenClip",
            sourceApp: AppIdentity(NSRunningApplication.current),
            cursorPosition: .zero,
            selectionBounds: nil,
            timestamp: Date(),
            appPolicy: .default
        )
        return ActionContext(selection: context, modifiers: [])
    }
}

/// Procedural flowing silk ribbons for the swatch backdrop, avoiding disk reads and bundle assets.
private struct SilkRibbonBackdrop: View {
    let colorScheme: ColorScheme

    private static let darkBaseColors: [Color] = [
        Color(red: 0.039, green: 0.059, blue: 0.141),
        Color(red: 0.098, green: 0.078, blue: 0.204),
        Color(red: 0.149, green: 0.063, blue: 0.161)
    ]

    private static let lightBaseColors: [Color] = [
        Color(red: 0.957, green: 0.969, blue: 1.000),
        Color(red: 0.933, green: 0.945, blue: 0.988),
        Color(red: 0.984, green: 0.949, blue: 0.969)
    ]

    private static let darkPalettes: [[Color]] = [
        [
            Color(red: 0.231, green: 0.510, blue: 0.965, opacity: 0.58),
            Color(red: 0.545, green: 0.361, blue: 0.965, opacity: 0.52),
            Color(red: 0.925, green: 0.282, blue: 0.600, opacity: 0.45)
        ],
        [
            Color(red: 0.024, green: 0.714, blue: 0.831, opacity: 0.52),
            Color(red: 0.231, green: 0.510, blue: 0.965, opacity: 0.45),
            Color(red: 0.576, green: 0.200, blue: 0.918, opacity: 0.42)
        ],
        [
            Color(red: 0.976, green: 0.451, blue: 0.086, opacity: 0.42),
            Color(red: 0.925, green: 0.282, blue: 0.600, opacity: 0.48),
            Color(red: 0.486, green: 0.227, blue: 0.929, opacity: 0.38)
        ],
        [
            Color(red: 0.204, green: 0.827, blue: 0.600, opacity: 0.36),
            Color(red: 0.220, green: 0.741, blue: 0.973, opacity: 0.45),
            Color(red: 0.388, green: 0.400, blue: 0.945, opacity: 0.42)
        ]
    ]

    private static let lightPalettes: [[Color]] = [
        [
            Color(red: 0.376, green: 0.647, blue: 0.980, opacity: 0.48),
            Color(red: 0.655, green: 0.545, blue: 0.980, opacity: 0.45),
            Color(red: 0.957, green: 0.447, blue: 0.714, opacity: 0.38)
        ],
        [
            Color(red: 0.133, green: 0.827, blue: 0.933, opacity: 0.42),
            Color(red: 0.506, green: 0.549, blue: 0.973, opacity: 0.42),
            Color(red: 0.753, green: 0.518, blue: 0.988, opacity: 0.38)
        ],
        [
            Color(red: 0.984, green: 0.573, blue: 0.235, opacity: 0.35),
            Color(red: 0.957, green: 0.447, blue: 0.714, opacity: 0.40),
            Color(red: 0.655, green: 0.545, blue: 0.980, opacity: 0.32)
        ],
        [
            Color(red: 0.431, green: 0.906, blue: 0.718, opacity: 0.38),
            Color(red: 0.490, green: 0.827, blue: 0.988, opacity: 0.44),
            Color(red: 0.647, green: 0.706, blue: 0.988, opacity: 0.40)
        ]
    ]

    var body: some View {
        Canvas { context, size in
            guard size.width > 0, size.height > 0 else { return }
            let isDark = colorScheme == .dark
            let baseColors = isDark ? Self.darkBaseColors : Self.lightBaseColors
            let palettes = isDark ? Self.darkPalettes : Self.lightPalettes
            let rect = CGRect(origin: .zero, size: size)

            context.fill(
                Path(rect),
                with: .linearGradient(
                    Gradient(colors: baseColors),
                    startPoint: .zero,
                    endPoint: CGPoint(x: size.width, y: size.height)
                )
            )

            var crestPaths: [Path] = []
            crestPaths.reserveCapacity(palettes.count)

            context.drawLayer { layer in
                layer.blendMode = isDark ? .screen : .multiply
                for index in palettes.indices {
                    let crest = ribbonCrestPath(in: size, index: index)
                    crestPaths.append(crest)

                    var fillPath = crest
                    fillPath.addLine(to: CGPoint(x: size.width, y: size.height))
                    fillPath.addLine(to: CGPoint(x: 0, y: size.height))
                    fillPath.closeSubpath()

                    layer.fill(
                        fillPath,
                        with: .linearGradient(
                            Gradient(colors: palettes[index]),
                            startPoint: .zero,
                            endPoint: CGPoint(x: size.width, y: size.height)
                        )
                    )
                }
            }

            let strokeColor = Color.white.opacity(isDark ? 0.22 : 0.72)
            for crest in crestPaths {
                context.stroke(crest, with: .color(strokeColor), lineWidth: 1.0)
            }
        }
    }

    private func ribbonCrestPath(in size: CGSize, index: Int) -> Path {
        let baseY = size.height * (0.22 + CGFloat(index) * 0.14)
        let phase = Double(index) * 1.3
        let step: CGFloat = 6

        var path = Path()
        var x: CGFloat = 0
        while x <= size.width {
            let nx = Double(x / size.width)
            let wave1 = sin(nx * 3.4 + phase) * size.height * 0.22
            let wave2 = cos(nx * 5.1 - phase * 0.7) * size.height * 0.10
            let y = baseY + wave1 + wave2
            if x == 0 {
                path.move(to: CGPoint(x: 0, y: y))
            } else {
                path.addLine(to: CGPoint(x: x, y: y))
            }
            x += step
        }
        if x - step < size.width {
            let wave1 = sin(3.4 + phase) * size.height * 0.22
            let wave2 = cos(5.1 - phase * 0.7) * size.height * 0.10
            path.addLine(to: CGPoint(x: size.width, y: baseY + wave1 + wave2))
        }
        return path
    }
}

/// Preview glyphs are fixed samples rather than the user's saved action customizations.
@MainActor
private struct PopupPreviewPresenter: ActionPresenting {
    func displayTitle(for action: any Action) -> String { action.title }
    func popupIcon(for action: any Action) -> ActionIcon { action.icon }
    func tableIcon(for action: any Action) -> ActionIcon { action.icon }
}

/// Centers the popup when it fits; otherwise keeps a leading inset. Never changes the proposed size.
private struct PopupPreviewLayout: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let popup = subviews.first else { return }
        let size = popup.sizeThatFits(.unspecified)
        popup.place(
            at: CGPoint(
                x: bounds.minX + max(16, (bounds.width - size.width) / 2),
                y: bounds.midY - size.height / 2
            ),
            anchor: .topLeading,
            proposal: ProposedViewSize(size)
        )
    }
}
