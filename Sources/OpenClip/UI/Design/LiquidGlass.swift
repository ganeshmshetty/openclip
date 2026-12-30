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

@MainActor
public struct LayeredGlassBackground: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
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
        if reduceTransparency {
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

/// Wraps `NSVisualEffectView` for behind-window frosted glass; reacts live to Reduce Transparency.
@MainActor
public struct VisualEffectView: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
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

    public var body: some View {
        if reduceTransparency {
            Color(nsColor: .windowBackgroundColor)
        } else {
            VisualEffectNSView(
                material: material,
                blendingMode: blendingMode,
                state: state,
                colorScheme: colorScheme
            )
        }
    }
}

@MainActor
private struct VisualEffectNSView: NSViewRepresentable {
    var material: NSVisualEffectView.Material
    var blendingMode: NSVisualEffectView.BlendingMode
    var state: NSVisualEffectView.State
    var colorScheme: ColorScheme?

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = blendingMode
        view.state = state
        if let colorScheme {
            view.appearance = NSAppearance(named: colorScheme == .dark ? .darkAqua : .aqua)
        }
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        nsView.material = material
        nsView.blendingMode = blendingMode
        nsView.state = state
        if let colorScheme {
            let targetName: NSAppearance.Name = colorScheme == .dark ? .darkAqua : .aqua
            if nsView.appearance?.name != targetName {
                nsView.appearance = NSAppearance(named: targetName)
            }
        } else if nsView.appearance != nil {
            nsView.appearance = nil
        }
    }
}

/// Behind-window frosted surface with an appearance-aware scrim; solid background under Reduce Transparency.
@MainActor
public struct FrostedWindowBackground: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    public var material: NSVisualEffectView.Material
    public var blendingMode: NSVisualEffectView.BlendingMode
    public var state: NSVisualEffectView.State
    public var scrim: Color

    public static let defaultScrim = Color(nsColor: NSColor(name: nil, dynamicProvider: { appearance in
        if appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua {
            return NSColor(white: 0.0, alpha: 0.36)
        }
        return NSColor(white: 1.0, alpha: 0.28)
    }))

    public init(
        material: NSVisualEffectView.Material = .sidebar,
        blendingMode: NSVisualEffectView.BlendingMode = .behindWindow,
        state: NSVisualEffectView.State = .active,
        scrim: Color = FrostedWindowBackground.defaultScrim
    ) {
        self.material = material
        self.blendingMode = blendingMode
        self.state = state
        self.scrim = scrim
    }

    public var body: some View {
        ZStack {
            VisualEffectView(material: material, blendingMode: blendingMode, state: state)
            if !reduceTransparency {
                scrim
            }
        }
        .ignoresSafeArea()
    }
}

