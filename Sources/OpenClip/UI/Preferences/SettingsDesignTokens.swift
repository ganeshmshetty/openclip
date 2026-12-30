// SettingsDesignTokens.swift
// OpenClip
//
// Central design tokens for OpenClip's Settings window.
// Holds semantic colors, materials, radii, spacing, pitch, and icon tile color definitions
// to match the near-black window and inset detail card style.

import SwiftUI
import AppKit
import Core

public enum SettingsDesignTokens {

    // MARK: - Colors

    /// Kept light so the desktop shows through; raise alpha if text over busy wallpapers lacks contrast.
    public static var windowScrim: Color {
        Color(nsColor: NSColor(name: nil, dynamicProvider: { appearance in
            if appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua {
                return NSColor(white: 0.0, alpha: 0.20)
            } else {
                return NSColor(white: 1.0, alpha: 0.24)
            }
        }))
    }

    public static var primaryText: Color {
        Color(nsColor: NSColor(name: nil, dynamicProvider: { appearance in
            if appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua {
                return NSColor.white
            } else {
                return NSColor.labelColor
            }
        }))
    }

    public static var secondaryText: Color {
        Color(nsColor: NSColor(name: nil, dynamicProvider: { appearance in
            if appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua {
                return NSColor(white: 1.0, alpha: 0.65)
            } else {
                return NSColor.secondaryLabelColor
            }
        }))
    }

    public static var tertiaryText: Color {
        Color(nsColor: NSColor(name: nil, dynamicProvider: { appearance in
            if appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua {
                return NSColor(white: 1.0, alpha: 0.38)
            } else {
                return NSColor.tertiaryLabelColor
            }
        }))
    }

    public static var glassButtonBlue: Color {
        Color(nsColor: NSColor(name: nil, dynamicProvider: { appearance in
            if appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua {
                return NSColor(srgbRed: 0.44, green: 0.74, blue: 1.0, alpha: 1.0)
            } else {
                return NSColor(srgbRed: 0.12, green: 0.52, blue: 0.94, alpha: 1.0)
            }
        }))
    }

    public static var glassButtonRed: Color {
        Color(nsColor: NSColor(name: nil, dynamicProvider: { appearance in
            if appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua {
                return NSColor(srgbRed: 1.0, green: 0.48, blue: 0.52, alpha: 1.0)
            } else {
                return NSColor(srgbRed: 0.90, green: 0.28, blue: 0.32, alpha: 1.0)
            }
        }))
    }

    /// Translucent smoked glass matching the sidebar; raise alpha if text over it lacks contrast.
    public static var detailCardBackground: Color {
        Color(nsColor: NSColor(name: nil, dynamicProvider: { appearance in
            if appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua {
                return NSColor(red: 0.086, green: 0.086, blue: 0.098, alpha: 0.42)
            } else {
                return NSColor(white: 1.0, alpha: 0.52)
            }
        }))
    }

    public static var detailCardBorder: Color {
        Color(nsColor: NSColor(name: nil, dynamicProvider: { appearance in
            if appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua {
                return NSColor(white: 1.0, alpha: 0.08)
            } else {
                return NSColor(white: 0.0, alpha: 0.10)
            }
        }))
    }

    /// Sits just above the detail card's translucency so cards read as glass, not opaque slabs.
    public static var sectionCardBackground: Color {
        Color(nsColor: NSColor(name: nil, dynamicProvider: { appearance in
            if appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua {
                return NSColor(red: 0.125, green: 0.125, blue: 0.141, alpha: 0.50)
            } else {
                return NSColor(white: 0.97, alpha: 0.62)
            }
        }))
    }

    public static var sectionCardBorder: Color {
        Color(nsColor: NSColor(name: nil, dynamicProvider: { appearance in
            if appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua {
                return NSColor(white: 1.0, alpha: 0.06)
            } else {
                return NSColor(white: 0.0, alpha: 0.08)
            }
        }))
    }

    public static var sidebarSearchPlaceholder: Color {
        Color(nsColor: NSColor(name: nil, dynamicProvider: { appearance in
            if appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua {
                return NSColor(white: 1.0, alpha: 0.45)
            } else {
                return NSColor(white: 0.0, alpha: 0.45)
            }
        }))
    }

    /// Translucent, not the accent colour.
    public static var selectedRowBackground: Color {
        Color(nsColor: NSColor(name: nil, dynamicProvider: { appearance in
            if appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua {
                return NSColor(white: 1.0, alpha: 0.11)
            } else {
                return NSColor(white: 0.0, alpha: 0.08)
            }
        }))
    }

    public static var hoveredRowBackground: Color {
        Color(nsColor: NSColor(name: nil, dynamicProvider: { appearance in
            if appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua {
                return NSColor(white: 1.0, alpha: 0.05)
            } else {
                return NSColor(white: 0.0, alpha: 0.04)
            }
        }))
    }

    public static var navPillForeground: Color {
        Color(nsColor: NSColor(name: nil, dynamicProvider: { appearance in
            if appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua {
                return NSColor.white
            } else {
                return NSColor.labelColor
            }
        }))
    }

    public static var navPillBackground: Color {
        Color(nsColor: NSColor(name: nil, dynamicProvider: { appearance in
            if appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua {
                return NSColor(white: 1.0, alpha: 0.08)
            } else {
                return NSColor(white: 0.0, alpha: 0.06)
            }
        }))
    }

    public static var navPillBorder: Color {
        Color(nsColor: NSColor(name: nil, dynamicProvider: { appearance in
            if appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua {
                return NSColor(white: 1.0, alpha: 0.10)
            } else {
                return NSColor(white: 0.0, alpha: 0.08)
            }
        }))
    }

    public static var rowDivider: Color {
        Color(nsColor: NSColor(name: nil, dynamicProvider: { appearance in
            if appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua {
                return NSColor(white: 1.0, alpha: 0.065)
            } else {
                return NSColor(white: 0.0, alpha: 0.08)
            }
        }))
    }

    public static var sectionHeaderColor: Color {
        Color(nsColor: NSColor(name: nil, dynamicProvider: { appearance in
            if appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua {
                return NSColor(white: 0.72, alpha: 1.0)
            } else {
                return NSColor(white: 0.28, alpha: 1.0)
            }
        }))
    }

    public static var rowTitleColor: Color {
        Color(nsColor: NSColor(name: nil, dynamicProvider: { appearance in
            if appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua {
                return NSColor.white
            } else {
                return NSColor.labelColor
            }
        }))
    }

    public static var rowSubtitleColor: Color {
        Color(nsColor: NSColor(name: nil, dynamicProvider: { appearance in
            if appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua {
                return NSColor(white: 0.60, alpha: 1.0)
            } else {
                return NSColor.secondaryLabelColor
            }
        }))
    }

    // MARK: - Radii

    public static let detailCardRadius: CGFloat = 22
    public static let sectionCardRadius: CGFloat = 16
    public static let iconTileRadius: CGFloat = 5
    /// Squircle radius scaled to the tile size (about 22%, minimum 5pt).
    public static func iconTileRadius(for size: CGFloat) -> CGFloat {
        max(5, round(size * 0.225))
    }
    public static let sidebarSelectionRadius: CGFloat = 8

    // MARK: - Spacing & Dimensions

    public static let sidebarWidth: CGFloat = 216
    public static let sidebarRowPitch: CGFloat = 28
    public static let detailCardInset: CGFloat = 8
    public static let iconTileSize: CGFloat = 20
    public static let sectionCardPaddingH: CGFloat = 14
    public static let sectionCardPaddingV: CGFloat = 8
    public static let dividerInsetLeading: CGFloat = 42

    // MARK: - Icon Tile Colors

    /// Icon tile colours matching macOS System Settings.
    public static func iconTileColor(for page: SettingsPage) -> Color {
        switch page {
        case .general:
            return SettingsTint.general
        case .appearance:
            return SettingsTint.appearance
        case .customize:
            return SettingsTint.customize
        case .shortcuts:
            return SettingsTint.shortcuts
        case .appRules:
            return SettingsTint.appRules
        case .store:
            return SettingsTint.store
        case .about:
            return SettingsTint.about
        case .ai, .aiNewPreset, .aiPreset:
            return SettingsTint.ai
        case .customActions, .newCustomAction:
            return SettingsTint.openClip
        case .newGroup, .iconPicker, .addApplication:
            return SettingsTint.openClip
        case .builtinAction(let id):
            return SettingsTint.openClip
        case .extensionPackage(let id):
            return SettingsTint.extensionTint(for: id)
        case .storeExtension(let id):
            return SettingsTint.extensionTint(for: id)
        case .action(let id):
            return SettingsTint.openClip
        }
    }

    public static func iconTileColor(forActionID id: String) -> Color {
        let lower = id.lowercased()
        if lower.contains("copy") {
            return Color(red: 0.05, green: 0.72, blue: 0.85) // Cyan
        } else if lower.contains("cut") {
            return Color(red: 0.93, green: 0.28, blue: 0.60) // Pink
        } else if lower.contains("paste") {
            return Color(red: 0.10, green: 0.74, blue: 0.66) // Teal
        } else if lower.contains("search") {
            return Color(red: 0.23, green: 0.51, blue: 0.96) // Blue
        } else if lower.contains("calc") {
            return Color(red: 0.96, green: 0.62, blue: 0.05) // Amber / Gold
        } else if lower.contains("define") || lower.contains("dict") {
            return Color(red: 0.93, green: 0.72, blue: 0.05) // Yellow
        } else if lower.contains("link") || lower.contains("url") {
            return Color(red: 0.08, green: 0.75, blue: 0.52) // Emerald Green
        } else if lower.contains("finder") || lower.contains("reveal") {
            return Color(red: 0.05, green: 0.55, blue: 0.82) // Navy / Cerulean
        } else if lower.contains("event") || lower.contains("cal") {
            return Color(red: 0.15, green: 0.78, blue: 0.40) // Fresh Green
        } else if lower.contains("ai") {
            return Color(red: 0.48, green: 0.36, blue: 0.96) // Indigo
        } else if lower.contains("completion") {
            return Color(red: 0.68, green: 0.35, blue: 0.98) // Purple
        }

        // Deterministic fallback based on hash
        var hash = 0
        for byte in id.utf8 {
            hash = (hash &* 31 &+ Int(byte)) % 360
        }
        return Color(hue: Double(hash) / 360.0, saturation: 0.75, brightness: 0.88)
    }

    public static func iconTileColor(forSystemImage image: String) -> Color {
        let lower = image.lowercased()
        if lower.contains("paint") || lower.contains("brush") || lower.contains("palette") {
            return SettingsTint.appearance // Charcoal / Appearance
        } else if lower.contains("gear") {
            return SettingsTint.general // System Gray
        } else if lower.contains("slider") {
            return SettingsTint.appearance // Customize (Pink)
        } else if lower.contains("square.stack") {
            return SettingsTint.customize // Actions (Purple)
        } else if lower.contains("key") || lower.contains("command") || lower.contains("keyboard") {
            return Color(red: 0.98, green: 0.52, blue: 0.12) // System Orange
        } else if lower.contains("checklist") || lower.contains("rules") {
            return SettingsTint.appRules // Blue
        } else if lower.contains("bag") || lower.contains("cart") {
            return SettingsTint.store // App Store Blue
        } else if lower.contains("question") || lower.contains("info") {
            return SettingsTint.about // System Gray
        } else if lower.contains("shield") || lower.contains("lock") || lower.contains("check") {
            return Color(red: 0.20, green: 0.78, blue: 0.42) // Green
        } else if lower.contains("sparkle") {
            return Color(red: 0.48, green: 0.36, blue: 0.96) // Indigo
        } else if lower.contains("cursor") || lower.contains("mouse") {
            return Color(red: 0.12, green: 0.56, blue: 0.98) // Sky Blue
        } else if lower.contains("hand") || lower.contains("tap") {
            return Color(red: 0.98, green: 0.46, blue: 0.09) // Orange
        } else if lower.contains("folder") {
            return Color(red: 0.05, green: 0.72, blue: 0.85) // Cyan
        } else if lower.contains("menubar") || lower.contains("dock") {
            return Color(red: 0.30, green: 0.65, blue: 0.98) // Light Blue
        } else if lower.contains("clockwise") || lower.contains("update") || lower.contains("download") {
            return Color(red: 0.10, green: 0.74, blue: 0.66) // Teal
        } else if lower.contains("bell") || lower.contains("lightbulb") {
            return Color(red: 0.96, green: 0.62, blue: 0.05) // Amber
        } else if lower.contains("globe") || lower.contains("link") || lower.contains("safari") {
            return Color(red: 0.12, green: 0.56, blue: 0.98) // Safari / Web Blue
        } else if lower.contains("quote") {
            return Color(red: 0.20, green: 0.78, blue: 0.42) // Emerald Green
        } else if lower.contains("terminal") {
            return Color(red: 0.48, green: 0.36, blue: 0.96) // Terminal Purple
        } else if lower.contains("book") {
            return Color(red: 0.98, green: 0.45, blue: 0.09) // Orange
        } else if lower.contains("trash") || lower.contains("delete") {
            return Color(red: 0.92, green: 0.26, blue: 0.21) // Red
        } else if lower.contains("shippingbox") || lower.contains("package") {
            return Color(red: 0.70, green: 0.45, blue: 0.20) // Amber Brown
        } else if lower.contains("exclamationmark") || lower.contains("warning") {
            return Color(red: 0.98, green: 0.46, blue: 0.09) // Orange
        } else if lower.contains("calendar") || lower.contains("event") {
            return Color(red: 0.15, green: 0.78, blue: 0.40) // Fresh Green
        } else if lower.contains("textformat") || lower.contains("font") {
            return Color(red: 0.10, green: 0.74, blue: 0.66) // System Teal
        } else if lower.contains("rectangle.split") || lower.contains("split") {
            return Color(red: 0.35, green: 0.34, blue: 0.84) // System Indigo
        } else if lower.contains("app.dashed") || lower.contains("dashed") {
            return Color(red: 0.65, green: 0.35, blue: 0.95) // System Purple
        } else if lower.contains("magnifyingglass") || lower.contains("search") {
            return Color(red: 0.05, green: 0.52, blue: 0.98) // System Blue
        } else if lower.contains("arrow.turn") || lower.contains("finished") || lower.contains("delivery") {
            return Color(red: 0.20, green: 0.78, blue: 0.42) // System Green
        } else if lower.contains("doc") || lower.contains("file") {
            return Color(red: 0.54, green: 0.54, blue: 0.58) // Gray
        } else if lower.contains("arrow") {
            return Color(red: 0.55, green: 0.45, blue: 0.85) // Slate Purple
        } else if lower.contains("sun") || lower.contains("moon") || lower.contains("circle") {
            return Color(red: 0.45, green: 0.45, blue: 0.50) // Slate
        }

        return SettingsTint.openClip
    }
}

// MARK: - Icon Tints & Tiles

/// Stable palette and hash-based tints for extensions.
enum SettingsTint {
    static let general = Color(nsColor: .systemGray)
    static let appearance = Color(red: 0.95, green: 0.35, blue: 0.60)
    static let customize = Color(red: 0.65, green: 0.35, blue: 0.95)
    static let shortcuts = Color(red: 0.68, green: 0.35, blue: 0.98)
    static let appRules = Color(red: 0.98, green: 0.52, blue: 0.12)
    static let ai = Color(red: 0.10, green: 0.72, blue: 0.84)
    static let store = Color(red: 0.05, green: 0.52, blue: 0.98)
    static let about = Color(red: 0.20, green: 0.78, blue: 0.42)
    static let neutral = Color(nsColor: NSColor(name: nil, dynamicProvider: { appearance in
        if appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua {
            return NSColor(red: 0.22, green: 0.22, blue: 0.25, alpha: 1.0)
        } else {
            return NSColor(red: 0.55, green: 0.55, blue: 0.58, alpha: 1.0)
        }
    }))

    static var openClip: Color {
        Color.accentColor
    }

    static let reservedBlueHues: Range<Int> = 190..<270

    static func extensionTint(for packageID: String) -> Color {
        Color(hue: Double(hue(for: packageID)) / 360.0, saturation: 0.74, brightness: 0.88)
    }

    static func hue(for packageID: String) -> Int {
        var hash = 0
        for byte in packageID.utf8 {
            hash = (hash &* 31 &+ Int(byte)) % 360
        }
        let available = 360 - reservedBlueHues.count
        var value = ((hash % available) + available) % available
        if value >= reservedBlueHues.lowerBound {
            value += reservedBlueHues.count
        }
        return value
    }
}

/// The ~20pt coloured rounded square with a white glyph on front of every sidebar row.
struct SettingsIconTile: View {
    let systemImage: String
    let tint: Color
    var size: CGFloat = SettingsDesignTokens.iconTileSize

    var body: some View {
        SettingsTileBackground(tint: tint, size: size)
            .overlay {
                Image(systemName: systemImage)
                    .font(.system(size: size * 0.56, weight: .semibold))
                    .foregroundStyle(.white)
                    .shadow(color: .black.opacity(0.2), radius: 0.5, y: 0.5)
            }
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

/// The same tile for an extension, drawing whatever icon the package ships.
struct ExtensionIconTile: View {
    let icon: ActionIcon
    let tint: Color
    var size: CGFloat = SettingsDesignTokens.iconTileSize

    var body: some View {
        SettingsTileBackground(tint: tint, size: size)
            .overlay {
                switch icon {
                case .text(let text):
                    Text(String(text.trimmingCharacters(in: .whitespaces).prefix(2)))
                        .font(.system(size: size * 0.48, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                default:
                    ActionIconView(icon: icon, size: size * 0.58)
                        .foregroundStyle(.white)
                        .frame(width: size * 0.72, height: size * 0.72)
                        .clipped()
                }
            }
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

private struct SettingsTileBackground: View {
    let tint: Color
    let size: CGFloat

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: SettingsDesignTokens.iconTileRadius(for: size), style: .continuous)
    }

    var body: some View {
        shape
            .fill(
                LinearGradient(
                    colors: [tint.opacity(0.96), tint],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
            .overlay {
                shape.fill(
                    LinearGradient(
                        colors: [Color.white.opacity(0.18), Color.white.opacity(0.0)],
                        startPoint: .top,
                        endPoint: .center
                    )
                )
            }
    }
}

// MARK: - Liquid Glass Modifiers

private struct SettingsGlassShapeModifier<S: InsettableShape>: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    let shape: S
    let tint: Color?
    let interactive: Bool

    func body(content: Content) -> some View {
        let fill = tint ?? SettingsDesignTokens.navPillBackground
        let border = tint.map { $0.opacity(0.3) } ?? SettingsDesignTokens.navPillBorder
        if reduceTransparency {
            content
                .background {
                    shape.fill(Color(nsColor: .controlBackgroundColor))
                        .overlay {
                            if let tint {
                                shape.fill(tint)
                            }
                        }
                }
                .overlay(shape.strokeBorder(border, lineWidth: 0.5))
        } else if #available(macOS 26.0, *) {
            let base: Glass = tint.map { .regular.tint($0.opacity(0.4)) } ?? .regular
            let glass: Glass = interactive ? base.interactive() : base
            content
                .background(shape.fill(fill))
                .background(.ultraThinMaterial, in: shape)
                .glassEffect(glass, in: shape)
                .overlay(shape.strokeBorder(border, lineWidth: 0.5))
        } else {
            content
                .background(shape.fill(fill))
                .overlay(shape.strokeBorder(border, lineWidth: 0.5))
        }
    }
}

public extension View {
    /// Liquid Glass capsule on macOS 26+; nav pill background before that; opaque under Reduce Transparency.
    func settingsGlassCapsule(tint: Color? = nil, interactive: Bool = true) -> some View {
        modifier(SettingsGlassShapeModifier(shape: Capsule(), tint: tint, interactive: interactive))
    }

    /// Circle variant of `settingsGlassCapsule`.
    func settingsGlassCircle(tint: Color? = nil, interactive: Bool = true) -> some View {
        modifier(SettingsGlassShapeModifier(shape: Circle(), tint: tint, interactive: interactive))
    }
}


/// Highlights the control a search result scrolled to.
struct SettingsSearchHighlight: ViewModifier {
    let isHighlighted: Bool

    func body(content: Content) -> some View {
        content
            .background {
                if isHighlighted {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(Color.accentColor.opacity(0.13))
                        .overlay {
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .strokeBorder(Color.accentColor.opacity(0.32), lineWidth: 1)
                        }
                }
            }
            .animation(.easeInOut(duration: 0.18), value: isHighlighted)
    }
}
