// PopupSwatch.swift
// OpenClip
//
// Live preview for the Appearance settings: the real `PopupView` over a procedural fluted-glass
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

    /// Procedural fluted optical-glass backdrop shared across light and dark popup previews.
    private var backdrop: some View {
        BlueDistortionBackdrop()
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

/// Renders the fluted optical-glass cobalt backdrop once into an in-memory `CGImage` (zero assets/disk I/O).
private struct BlueDistortionBackdrop: View {
    private static let cachedImage: CGImage? = renderImage(width: 520, height: 160)

    var body: some View {
        if let image = Self.cachedImage {
            Image(decorative: image, scale: 1.0)
                .resizable()
                .interpolation(.high)
        } else {
            Color(red: 0.09, green: 0.14, blue: 0.24)
        }
    }

    private static func renderImage(width: Int, height: Int) -> CGImage? {
        let byteCount = width * height * 4
        var bytes = [UInt8](repeating: 255, count: byteCount)

        let deep: (Double, Double, Double) = (15, 22, 38)
        let slate: (Double, Double, Double) = (28, 39, 64)
        let indigo: (Double, Double, Double) = (67, 84, 214)
        let cobalt: (Double, Double, Double) = (58, 128, 247)
        let sky: (Double, Double, Double) = (108, 176, 255)
        let ice: (Double, Double, Double) = (214, 234, 255)

        @inline(__always)
        func clamp01(_ x: Double) -> Double {
            min(1.0, max(0.0, x))
        }

        @inline(__always)
        func smoothstep(_ e0: Double, _ e1: Double, _ x: Double) -> Double {
            let t = clamp01((x - e0) / (e1 - e0))
            return t * t * (3.0 - 2.0 * t)
        }

        @inline(__always)
        func mixRGB(_ a: (Double, Double, Double), _ b: (Double, Double, Double), _ t: Double) -> (Double, Double, Double) {
            let k = clamp01(t)
            return (
                a.0 + (b.0 - a.0) * k,
                a.1 + (b.1 - a.1) * k,
                a.2 + (b.2 - a.2) * k
            )
        }

        @inline(__always)
        func evalFluid(u: Double, v: Double) -> (Double, Double, Double) {
            var px = u * 2.4 - 1.2
            var py = v * 1.4 - 0.7
            for i in 0..<3 {
                let fi = Double(i)
                let nx = px + 0.42 * sin(py * 2.4 + fi * 1.3)
                let ny = py + 0.42 * cos(px * 2.1 - fi * 0.9)
                px = nx
                py = ny
            }
            let f1 = 0.5 + 0.5 * sin(px * 1.8 + py * 1.2)
            let f2 = 0.5 + 0.5 * cos(py * 2.3 - px * 1.1)

            var col = mixRGB(deep, slate, smoothstep(0.1, 0.9, f1))
            col = mixRGB(col, indigo, smoothstep(0.35, 0.85, f2) * 0.65)
            col = mixRGB(col, cobalt, smoothstep(0.28, 0.88, f1 * 0.65 + f2 * 0.45))
            col = mixRGB(col, sky, smoothstep(0.68, 1.0, f1 * f2 * 1.35) * 0.75)
            return col
        }

        let fluteCount = 26.0
        let invW = 1.0 / Double(width)
        let invH = 1.0 / Double(height)

        for y in 0..<height {
            let v = Double(y) * invH
            let rowOffset = y * width * 4
            for x in 0..<width {
                let u = Double(x) * invW
                let phase = (u * fluteCount).truncatingRemainder(dividingBy: 1.0)
                let fluteProfile = (phase - 0.5) * 2.0
                let refractU = clamp01(u - fluteProfile * 0.022)
                let refractV = clamp01(v + sin(u * 6.0) * 0.03)

                let fluid = evalFluid(u: refractU, v: refractV)
                let shade = 0.82 + 0.28 * cos(fluteProfile * 1.25)
                let specBase = max(0.0, 1.0 - abs(fluteProfile + 0.52) * 3.4)
                let spec = specBase * specBase * specBase

                let r = min(255.0, max(0.0, fluid.0 * shade + ice.0 * spec * 0.28))
                let g = min(255.0, max(0.0, fluid.1 * shade + ice.1 * spec * 0.28))
                let b = min(255.0, max(0.0, fluid.2 * shade + ice.2 * spec * 0.28))

                let idx = rowOffset + x * 4
                bytes[idx] = UInt8(r)
                bytes[idx + 1] = UInt8(g)
                bytes[idx + 2] = UInt8(b)
                bytes[idx + 3] = 255
            }
        }

        let data = Data(bytes)
        guard let provider = CGDataProvider(data: data as CFData) else { return nil }
        return CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: true,
            intent: .defaultIntent
        )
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
