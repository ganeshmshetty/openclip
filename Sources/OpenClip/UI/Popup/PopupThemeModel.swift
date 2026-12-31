// PopupThemeModel.swift
// OpenClip
//
// Pure resolution logic for popup theme storage, shared by PopupView, ResultCardView and
// PopupThemeSelector. Two axes: category ("classic" | "frosted" | "glass") and appearance ("system" | "light" | "dark").
//
// Storage:
//   "popupTheme": category. Legacy "system"/"light"/"dark" values mean classic.
//   "popupThemeColor": appearance, shared by all categories.
import SwiftUI

enum PopupThemeModel {
    enum Category: String {
        case classic
        case frosted
        case glass
    }

    /// Maps a stored `popupTheme` value to a category; legacy colour values mean classic.
    static func category(fromStored raw: String) -> Category {
        switch raw {
        case "glass":
            return .glass
        case "frosted":
            return .frosted
        default:
            return .classic
        }
    }

    static var supportsLiquidGlass: Bool {
        if #available(macOS 26.0, *) { return true }
        return false
    }

    static func effectiveTheme(
        storedTheme: String,
        appearance: String,
        systemIsDark: Bool,
        supportsLiquidGlass: Bool = supportsLiquidGlass
    ) -> String {
        switch category(fromStored: storedTheme) {
        case .glass: return supportsLiquidGlass ? "glass" : "frosted"
        case .frosted: return "frosted"
        case .classic: return classicToken(appearance: appearance, systemIsDark: systemIsDark)
        }
    }

    static func isTranslucent(_ effectiveTheme: String) -> Bool {
        effectiveTheme == "glass" || effectiveTheme == "frosted"
    }

    static func classicToken(appearance: String, systemIsDark: Bool) -> String {
        if appearance == "system" { return systemIsDark ? "dark" : "light" }
        return appearance
    }

    /// Color scheme for the popup subtree so `.primary` and materials match the theme. Applied only
    /// inside the popup, so Preferences is unaffected.
    static func effectiveScheme(appearance: String, systemIsDark: Bool) -> ColorScheme {
        switch appearance {
        case "light": return .light
        case "dark": return .dark
        default: return systemIsDark ? .dark : .light
        }
    }

    /// Resting foreground color. Glass follows `.primary` so it tracks the forced scheme.
    static func restForeground(for effectiveTheme: String) -> Color {
        switch effectiveTheme {
        case "light": return .black.opacity(0.85)
        case "dark": return .white.opacity(0.90)
        default: return .primary
        }
    }

    /// Slightly softened accent for the popup action bars.
    static var barHoverFill: Color {
        Color(nsColor: NSColor.controlAccentColor.blended(withFraction: 0.08, of: .white) ?? .controlAccentColor)
    }

    /// The secondary foreground color (hints, badges) for the given effective theme token.
    static func restSecondary(for effectiveTheme: String) -> Color {
        switch effectiveTheme {
        case "light": return .black.opacity(0.55)
        case "dark": return .white.opacity(0.60)
        default: return .secondary
        }
    }

    /// The background fill for the classic (solid) popup surface.
    @ViewBuilder
    public static func classicSurfaceBackground(for colorScheme: ColorScheme, in shape: RoundedRectangle) -> some View {
        shape.fill(
            Color(
                red: colorScheme == .dark ? 0.15 : 0.94,
                green: colorScheme == .dark ? 0.15 : 0.94,
                blue: colorScheme == .dark ? 0.165 : 0.96
            )
        )
    }
}

// MARK: - Edge Dissolve

/// Fades scroll content out into the card at the top and bottom edges by masking the content
/// itself, rather than painting a material band over empty space.
struct PopupVerticalDissolve: ViewModifier {
    let topHeight: CGFloat
    let bottomHeight: CGFloat

    private static let edgeStops: [Gradient.Stop] = [
        .init(color: .clear, location: 0.0),
        .init(color: .clear, location: 0.22),
        .init(color: .black.opacity(0.28), location: 0.52),
        .init(color: .black.opacity(0.75), location: 0.80),
        .init(color: .black, location: 1.0)
    ]

    func body(content: Content) -> some View {
        content.mask(
            VStack(spacing: 0) {
                if topHeight > 0 {
                    edgeFade(height: topHeight, fromTop: true)
                }
                Rectangle().fill(.black)
                if bottomHeight > 0 {
                    edgeFade(height: bottomHeight, fromTop: false)
                }
            }
        )
    }

    private func edgeFade(height: CGFloat, fromTop: Bool) -> some View {
        LinearGradient(
            stops: Self.edgeStops,
            startPoint: fromTop ? .top : .bottom,
            endPoint: fromTop ? .bottom : .top
        )
        .frame(height: height)
    }
}

extension View {
    func popupVerticalDissolve(topHeight: CGFloat = 0, bottomHeight: CGFloat = 0) -> some View {
        modifier(PopupVerticalDissolve(topHeight: topHeight, bottomHeight: bottomHeight))
    }
}

// MARK: - Effective Theme Environment Key

/// Empty ("not set") by default, so views hosted outside `PopupView` fall back to the shared
/// `.primary`/`.secondary` tokens. `PopupView` always sets it.
struct PopupEffectiveThemeKey: EnvironmentKey {
    static let defaultValue = ""
}

public extension EnvironmentValues {
    var popupEffectiveTheme: String {
        get { self[PopupEffectiveThemeKey.self] }
        set { self[PopupEffectiveThemeKey.self] = newValue }
    }

    var popupInWindowGlass: Bool {
        get { self[PopupInWindowGlassKey.self] }
        set { self[PopupInWindowGlassKey.self] = newValue }
    }
}

private struct PopupInWindowGlassKey: EnvironmentKey {
    static let defaultValue = false
}

// MARK: - Shared Card Chrome

/// Shared button chrome for popup controls. Glass uses Liquid Glass on macOS 26+; classic keeps its tinted fill.
private struct PopupControlChromeModifier<S: InsettableShape>: ViewModifier {
    let shape: S
    let effectiveTheme: String
    let colorScheme: ColorScheme
    let isHovered: Bool
    var tint: Color? = nil
    var solidTintInLightMode: Bool = false

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func body(content: Content) -> some View {
        Group {
            if PopupThemeModel.isTranslucent(effectiveTheme),
               #available(macOS 26.0, *),
               !reduceTransparency {
                if let tint {
                    let opaqueInLight = solidTintInLightMode && colorScheme == .light
                    content
                        .background(shape.fill(tint.opacity(opaqueInLight ? 1.0 : (isHovered ? 0.38 : 0.28))))
                        .background(.ultraThinMaterial, in: shape)
                        .glassEffect(.regular.tint(tint.opacity(opaqueInLight ? 1.0 : 0.42)).interactive(), in: shape)
                        .overlay(shape.stroke(Color.white.opacity(0.24), lineWidth: 0.5))
                } else {
                    content
                        .background(shape.fill(Color.primary.opacity(isHovered ? 0.14 : 0.08)))
                        .background(.ultraThinMaterial, in: shape)
                        .glassEffect(.regular.interactive(), in: shape)
                        .overlay(
                            shape.stroke(
                                colorScheme == .dark ? Color.white.opacity(0.18) : Color.black.opacity(0.10),
                                lineWidth: 0.5
                            )
                        )
                }
            } else {
                content
                    .background(
                        shape.fill(
                            tint?.opacity(isHovered ? 0.85 : 1.0)
                                ?? Color.primary.opacity(isHovered
                                    ? (colorScheme == .dark ? 0.18 : 0.12)
                                    : (colorScheme == .dark ? 0.12 : 0.07))
                        )
                    )
                    .overlay(
                        shape.stroke(
                            tint == nil
                                ? (colorScheme == .dark ? Color.white.opacity(0.14) : Color.black.opacity(0.08))
                                : Color.white.opacity(0.20),
                            lineWidth: 0.5
                        )
                    )
            }
        }
    }
}

extension View {
    func popupFooterButtonChrome(
        effectiveTheme: String,
        colorScheme: ColorScheme,
        isHovered: Bool,
        tint: Color? = nil
    ) -> some View {
        modifier(
            PopupControlChromeModifier(
                shape: Capsule(),
                effectiveTheme: effectiveTheme,
                colorScheme: colorScheme,
                isHovered: isHovered,
                tint: tint,
                solidTintInLightMode: true
            )
        )
    }

    func popupHeaderButtonChrome(
        effectiveTheme: String,
        colorScheme: ColorScheme,
        isHovered: Bool,
        tint: Color? = nil
    ) -> some View {
        modifier(
            PopupControlChromeModifier(
                shape: Circle(),
                effectiveTheme: effectiveTheme,
                colorScheme: colorScheme,
                isHovered: isHovered,
                tint: tint
            )
        )
    }
}

public struct PopupCardChromeModifier: ViewModifier {
    public let cornerRadius: CGFloat
    public let effectiveTheme: String
    public let colorScheme: ColorScheme
    public let glassTint: Color?
    public let sideHighlightOpacity: Double?
    public let compactShadow: Bool
    @Environment(\.popupInWindowGlass) private var inWindowGlass
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    public init(
        cornerRadius: CGFloat = PopupMetrics.cardCornerRadius,
        effectiveTheme: String,
        colorScheme: ColorScheme,
        glassTint: Color? = nil,
        sideHighlightOpacity: Double? = nil,
        compactShadow: Bool = false
    ) {
        self.cornerRadius = cornerRadius
        self.effectiveTheme = effectiveTheme
        self.colorScheme = colorScheme
        self.glassTint = glassTint
        self.sideHighlightOpacity = sideHighlightOpacity
        self.compactShadow = compactShadow
    }

    @ViewBuilder
    public func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        if effectiveTheme == "glass",
           #available(macOS 26.0, *),
           !reduceTransparency {
            // `glassTint` opts into SwiftUI `.glassEffect` even when `inWindowGlass` is false (e.g. search palette).
            if inWindowGlass || glassTint != nil {
                content
                    .clipShape(shape)
                    .glassEffect(glassTint.map { .regular.tint($0) } ?? .regular, in: shape)
                    .overlay(
                        NativeGlassBorder(
                            cornerRadius: cornerRadius,
                            colorScheme: colorScheme,
                            sideHighlightOpacity: sideHighlightOpacity
                        )
                    )
            } else {
                content
                    .background(NativeGlassBackground(cornerRadius: cornerRadius, colorScheme: colorScheme))
                    .clipShape(shape)
                    .overlay(
                        NativeGlassBorder(
                            cornerRadius: cornerRadius,
                            colorScheme: colorScheme,
                            sideHighlightOpacity: sideHighlightOpacity
                        )
                    )
            }
        } else if PopupThemeModel.isTranslucent(effectiveTheme) && !reduceTransparency {
            content
                .background {
                    if inWindowGlass {
                        LayeredGlassBackground(cornerRadius: cornerRadius, colorScheme: colorScheme)
                    } else {
                        VisualEffectView(
                            material: .popover,
                            blendingMode: .behindWindow,
                            state: .active,
                            colorScheme: colorScheme
                        )
                    }
                }
                .clipShape(shape)
                .overlay(NativeGlassBorder(cornerRadius: cornerRadius, colorScheme: colorScheme))
                .shadow(
                    color: .black.opacity(colorScheme == .dark ? 0.14 : 0.08),
                    radius: 3.0,
                    x: 0,
                    y: 1
                )
        } else if compactShadow {
            // Fits inside smaller shadow rings such as `ToastPanelController`'s `toastShadowInset`.
            content
                .background(PopupThemeModel.classicSurfaceBackground(for: colorScheme, in: shape))
                .clipShape(shape)
                .overlay(NativeGlassBorder(cornerRadius: cornerRadius, colorScheme: colorScheme))
                .shadow(
                    color: .black.opacity(colorScheme == .dark ? 0.28 : 0.12),
                    radius: 4,
                    x: 0,
                    y: 1.5
                )
        } else {
            content
                .clipShape(shape)
                .background {
                    // Rasterize only the surface and shadow. AppKit may promote live buttons to backing
                    // layers after presentation, and their clipping must not change the shadow buffer.
                    shadowed(PopupThemeModel.classicSurfaceBackground(for: colorScheme, in: shape))
                        .padding(PopupMetrics.popupShadowInset)
                        .drawingGroup()
                        .padding(-PopupMetrics.popupShadowInset)
                        .allowsHitTesting(false)
                }
                .overlay(NativeGlassBorder(cornerRadius: cornerRadius, colorScheme: colorScheme))
        }
    }

    private func shadowed<Surface: View>(_ surface: Surface) -> some View {
        surface
            .shadow(
                color: .black.opacity(colorScheme == .dark ? 0.38 : 0.14),
                radius: PopupMetrics.cardShadowContactRadius,
                x: 0,
                y: PopupMetrics.cardShadowContactYOffset
            )
            .shadow(
                color: .black.opacity(colorScheme == .dark ? 0.32 : 0.16),
                radius: PopupMetrics.cardShadowAmbientRadius,
                x: 0,
                y: PopupMetrics.cardShadowAmbientYOffset
            )
    }
}

public extension View {
    func popupCardChrome(
        cornerRadius: CGFloat = PopupMetrics.cardCornerRadius,
        effectiveTheme: String,
        colorScheme: ColorScheme,
        glassTint: Color? = nil,
        sideHighlightOpacity: Double? = nil,
        compactShadow: Bool = false
    ) -> some View {
        modifier(
            PopupCardChromeModifier(
                cornerRadius: cornerRadius,
                effectiveTheme: effectiveTheme,
                colorScheme: colorScheme,
                glassTint: glassTint,
                sideHighlightOpacity: sideHighlightOpacity,
                compactShadow: compactShadow
            )
        )
    }
}

// MARK: - Action Bar Highlight

/// Horizontal insets for an action button's hover pill. The pill is inset only at an exposed
/// island edge; `contentOffset` shifts the label by half the difference so it stays centered in
/// the pill without moving or resizing the pill itself.
struct PopupBarHighlightInsets {
    let leading: CGFloat
    let trailing: CGFloat

    var contentOffset: CGFloat { (leading - trailing) / 2 }

    static func resolve(
        isText: Bool,
        leadingEdge: Bool,
        trailingEdge: Bool,
        outerInset: CGFloat = 3
    ) -> Self {
        Self(
            leading: leadingEdge ? outerInset : (isText ? 0 : 2),
            trailing: trailingEdge ? outerInset : (isText ? 0 : 2)
        )
    }
}

extension View {
    /// Search-style neutral highlight; inset chrome preserves the full button hit area.
    func popupBarHighlight(
        _ fill: Color,
        scale: CGFloat,
        isText: Bool = false,
        leadingEdge: Bool = false,
        trailingEdge: Bool = false,
        outerInset: CGFloat = 3,
        isHovered: Bool,
        namespace: Namespace.ID,
        matchedID: String? = "barHover"
    ) -> some View {
        let shape = UnevenRoundedRectangle(
            topLeadingRadius: (leadingEdge ? 10 : 7) * scale,
            bottomLeadingRadius: (leadingEdge ? 10 : 7) * scale,
            bottomTrailingRadius: (trailingEdge ? 10 : 7) * scale,
            topTrailingRadius: (trailingEdge ? 10 : 7) * scale,
            style: .continuous
        )
        let insets = PopupBarHighlightInsets.resolve(
            isText: isText,
            leadingEdge: leadingEdge,
            trailingEdge: trailingEdge,
            outerInset: outerInset
        )
        return background {
            Group {
                if isHovered, let matchedID {
                    shape.fill(fill)
                        .matchedGeometryEffect(id: matchedID, in: namespace)
                } else {
                    shape.fill(fill)
                }
            }
            .padding(.leading, insets.leading * scale)
            .padding(.trailing, insets.trailing * scale)
            .padding(.vertical, 3 * scale)
        }
    }
}
