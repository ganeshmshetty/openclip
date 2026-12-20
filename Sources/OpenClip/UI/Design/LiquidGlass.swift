// LiquidGlass.swift
// OpenClip
//
// Shared view modifiers for adopting Apple's Liquid Glass material on macOS 26+,
// with graceful standard-material fallbacks for macOS 14-15.
// Liquid Glass is a macOS 26 / iOS 26 material reserved for the navigation/functional
// layer (sidebars, toolbars, tab bars) that floats above content — see HIG "Materials".
// The regular variant adapts to what scrolls beneath it; the clear variant is only for
// media-rich backgrounds. Both variants need a dimming layer for legibility.
import SwiftUI
import AppKit

public enum LiquidGlassVariant {
    /// Adaptive glass that maintains legibility over any content. Default.
    case regular
    /// Permanently more transparent; for media-rich backgrounds only.
    case clear
}

@MainActor
public struct LayeredGlassBackground: View {
    public let cornerRadius: CGFloat
    public let colorScheme: ColorScheme

    public init(cornerRadius: CGFloat = 14, colorScheme: ColorScheme) {
        self.cornerRadius = cornerRadius
        self.colorScheme = colorScheme
    }

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
    }

    private var scrimColor: Color {
        colorScheme == .dark ? Color.black.opacity(0.38) : Color.white.opacity(0.26)
    }

    public var body: some View {
        if NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency {
            shape.fill(Color(nsColor: .windowBackgroundColor))
        } else {
            ZStack {
                shape.fill(.ultraThinMaterial)
                shape.fill(scrimColor)
            }
        }
    }
}

/// Native AppKit Liquid Glass surface (`NSGlassEffectView`, `.regular` style) for macOS 26+.
@available(macOS 26.0, *)
@MainActor
public struct NativeGlassBackground: NSViewRepresentable {
    public let cornerRadius: CGFloat
    public let colorScheme: ColorScheme

    public init(cornerRadius: CGFloat = 14, colorScheme: ColorScheme) {
        self.cornerRadius = cornerRadius
        self.colorScheme = colorScheme
    }

    public func makeNSView(context: Context) -> NSGlassEffectView {
        let view = NSGlassEffectView()
        view.style = .regular
        view.cornerRadius = cornerRadius
        view.appearance = NSAppearance(named: colorScheme == .dark ? .darkAqua : .aqua)
        return view
    }

    public func updateNSView(_ nsView: NSGlassEffectView, context: Context) {
        if nsView.cornerRadius != cornerRadius {
            nsView.cornerRadius = cornerRadius
        }
        let targetName: NSAppearance.Name = colorScheme == .dark ? .darkAqua : .aqua
        if nsView.appearance?.name != targetName {
            nsView.appearance = NSAppearance(named: targetName)
        }
    }
}

/// Crisp single-pass outer contour + inner specular bevel for popup cards and toasts.
public struct NativeGlassBorder: View {
    public let cornerRadius: CGFloat
    public let colorScheme: ColorScheme
    public let sideHighlightOpacity: Double?

    public init(cornerRadius: CGFloat = 14, colorScheme: ColorScheme, sideHighlightOpacity: Double? = nil) {
        self.cornerRadius = cornerRadius
        self.colorScheme = colorScheme
        self.sideHighlightOpacity = sideHighlightOpacity
    }

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
    }

    public var body: some View {
        let isProminent = sideHighlightOpacity != nil
        let midOpacity = sideHighlightOpacity ?? (colorScheme == .dark ? 0.12 : 0.22)
        // `.glassEffect` already lights top/bottom edges; boost the middle stops for vertical sides
        // and inset past the outer hairline so the dark contour does not dim the inner bevel.
        let topOpacity = isProminent ? (colorScheme == .dark ? 0.34 : 0.68) : (colorScheme == .dark ? 0.36 : 0.68)
        let bottomOpacity = isProminent ? (colorScheme == .dark ? 0.28 : 0.56) : (colorScheme == .dark ? max(0.18, midOpacity) : max(0.30, midOpacity))
        let outerOpacity = isProminent ? (colorScheme == .dark ? 0.34 : 0.18) : (colorScheme == .dark ? 0.28 : 0.14)
        ZStack {
            shape.inset(by: isProminent ? 0.75 : 0.5).strokeBorder(
                LinearGradient(
                    colors: [
                        Color.white.opacity(topOpacity),
                        Color.white.opacity(midOpacity),
                        Color.white.opacity(bottomOpacity)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                ),
                lineWidth: isProminent ? 1.0 : 0.75
            )
            shape.strokeBorder(
                Color.black.opacity(outerOpacity),
                lineWidth: isProminent ? 0.75 : 0.5
            )
        }
        .allowsHitTesting(false)
    }
}

public struct LayeredGlassBorder: View {
    public let cornerRadius: CGFloat
    public let colorScheme: ColorScheme

    public init(cornerRadius: CGFloat = 14, colorScheme: ColorScheme) {
        self.cornerRadius = cornerRadius
        self.colorScheme = colorScheme
    }

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
    }

    public var strokeGradient: LinearGradient {
        if NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency {
            return LinearGradient(
                colors: [Color.primary.opacity(0.15), Color.primary.opacity(0.08)],
                startPoint: .top,
                endPoint: .bottom
            )
        }
        return LinearGradient(
            colors: colorScheme == .dark
                ? [
                    Color.white.opacity(0.40),
                    Color.white.opacity(0.14),
                    Color.black.opacity(0.22)
                ]
                : [
                    Color.white.opacity(0.70),
                    Color.white.opacity(0.25),
                    Color.black.opacity(0.16)
                ],
            startPoint: .top,
            endPoint: .bottom
        )
    }

    public var body: some View {
        shape.stroke(strokeGradient, lineWidth: 1.0)
    }
}

@MainActor
public extension View {
    /// Frosted glass surface: scrim, Liquid Glass material, specular rim, and depth shadows.
    func layeredGlassSurface(
        cornerRadius: CGFloat = 14,
        colorScheme: ColorScheme
    ) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        return self
            .background(LayeredGlassBackground(cornerRadius: cornerRadius, colorScheme: colorScheme))
            .clipShape(shape)
            .overlay(LayeredGlassBorder(cornerRadius: cornerRadius, colorScheme: colorScheme))
            .overlay(
                shape.inset(by: 0.5).stroke(
                    LinearGradient(
                        colors: [
                            Color.white.opacity(colorScheme == .dark ? 0.35 : 0.65),
                            Color.white.opacity(0.0)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: 1.0
                )
                .allowsHitTesting(false)
            )
            .shadow(
                color: Color.black.opacity(colorScheme == .dark ? 0.35 : 0.14),
                radius: PopupMetrics.cardShadowContactRadius,
                x: 0,
                y: PopupMetrics.cardShadowContactYOffset
            )
            .shadow(
                color: Color.black.opacity(colorScheme == .dark ? 0.30 : 0.16),
                radius: PopupMetrics.cardShadowAmbientRadius,
                x: 0,
                y: PopupMetrics.cardShadowAmbientYOffset
            )
    }

    /// Liquid Glass on macOS 26+, thin material on 14-15; solid background under Reduce Transparency.
    @ViewBuilder
    func glassSurface(
        _ variant: LiquidGlassVariant = .regular,
        cornerRadius: CGFloat = 14
    ) -> some View {
        if NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency {
            background(
                Color(nsColor: .windowBackgroundColor),
                in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            )
        } else {
            if #available(macOS 26.0, *) {
                self.glassEffect(variant == .clear ? .clear : .regular, in: .rect(cornerRadius: cornerRadius))
            } else {
                background(
                    variant == .clear ? .ultraThinMaterial : .thinMaterial,
                    in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                )
            }
        }
    }
}

/// Wraps `NSVisualEffectView` for behind-window frosted glass; solid background under Reduce Transparency.
@MainActor
public struct VisualEffectView: NSViewRepresentable {
    public var material: NSVisualEffectView.Material
    public var blendingMode: NSVisualEffectView.BlendingMode
    public var state: NSVisualEffectView.State
    public var colorScheme: ColorScheme?

    public init(
        material: NSVisualEffectView.Material = .sidebar,
        blendingMode: NSVisualEffectView.BlendingMode = .behindWindow,
        state: NSVisualEffectView.State = .active,
        colorScheme: ColorScheme? = nil
    ) {
        self.material = material
        self.blendingMode = blendingMode
        self.state = state
        self.colorScheme = colorScheme
    }

    public func makeNSView(context: Context) -> NSView {
        if NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency {
            let solidView = NSView()
            solidView.wantsLayer = true
            solidView.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
            return solidView
        }
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = blendingMode
        view.state = state
        if let colorScheme {
            view.appearance = NSAppearance(named: colorScheme == .dark ? .darkAqua : .aqua)
        }
        return view
    }

    public func updateNSView(_ nsView: NSView, context: Context) {
        if let ve = nsView as? NSVisualEffectView {
            if ve.material != material {
                ve.material = material
            }
            if ve.blendingMode != blendingMode {
                ve.blendingMode = blendingMode
            }
            if ve.state != state {
                ve.state = state
            }
            if let colorScheme {
                let targetName: NSAppearance.Name = colorScheme == .dark ? .darkAqua : .aqua
                if ve.appearance?.name != targetName {
                    ve.appearance = NSAppearance(named: targetName)
                }
            } else if ve.appearance != nil {
                ve.appearance = nil
            }
        } else {
            nsView.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
        }
    }
}

