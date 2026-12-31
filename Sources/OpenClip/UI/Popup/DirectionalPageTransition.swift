// DirectionalPageTransition.swift
// OpenClip
//
// Directional blur-shift transition and single-pass layouts for horizontal popup bar pagination.
import AppKit
import SwiftUI

/// Directional blur-shift transition for horizontal action-bar pagination.
/// Under Reduce Motion, degrades to a pure opacity cross-fade with no offset, scale, or blur.
public struct DirectionalPageTransition: Transition, Sendable {
    public let direction: Int
    public let travel: CGFloat
    public let reduceMotion: Bool

    public init(
        direction: Int,
        travel: CGFloat = 14,
        reduceMotion: Bool = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    ) {
        self.direction = direction >= 0 ? 1 : -1
        self.travel = travel
        self.reduceMotion = reduceMotion
    }

    public func xOffset(for phase: TransitionPhase) -> CGFloat {
        guard !reduceMotion else { return 0 }
        let sign = CGFloat(direction)
        switch phase {
        case .willAppear: return sign * travel
        case .identity: return 0
        case .didDisappear: return -sign * travel
        }
    }

    public func scale(for phase: TransitionPhase) -> CGFloat {
        (reduceMotion || phase.isIdentity) ? 1.0 : 0.95
    }

    public func blurRadius(for phase: TransitionPhase) -> CGFloat {
        (reduceMotion || phase.isIdentity) ? 0.0 : 3.5
    }

    public func opacity(for phase: TransitionPhase) -> Double {
        phase.isIdentity ? 1.0 : 0.0
    }

    public func body(content: Content, phase: TransitionPhase) -> some View {
        content
            .offset(x: xOffset(for: phase))
            .scaleEffect(scale(for: phase))
            .blur(radius: blurRadius(for: phase))
            .opacity(opacity(for: phase))
    }
}

/// Overlays outgoing and incoming page strips while sizing strictly to the active page so the
/// surrounding capsule width animates smoothly instead of holding at max(outgoing, incoming).
struct PagedStripLayout: Layout, Sendable {
    let activePage: Int

    struct PageIndexKey: LayoutValueKey {
        static let defaultValue: Int? = nil
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let active = subviews.last(where: { $0[PageIndexKey.self] == activePage }) ?? subviews.last
        return active?.sizeThatFits(.unspecified) ?? .zero
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for subview in subviews {
            subview.place(
                at: CGPoint(x: bounds.midX, y: bounds.midY),
                anchor: .center,
                proposal: .unspecified
            )
        }
    }
}

/// Keeps `standardIsland` at a single structural identity across page turns when the contextual
/// island appears on page 0 only, and sizes strictly to `standard` on subsequent pages so an
/// exiting contextual island never holds extra width during the morph.
struct MainBarIslandLayout: Layout, Sendable {
    enum Role: Sendable {
        case standard
        case contextual
    }

    struct RoleKey: LayoutValueKey {
        static let defaultValue: Role? = nil
    }

    let showsContextual: Bool
    let contextualTrailing: Bool
    let spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let standard = subviews.last(where: { $0[RoleKey.self] == .standard })
        let standardSize = standard?.sizeThatFits(.unspecified) ?? .zero
        guard showsContextual,
              let contextual = subviews.last(where: { $0[RoleKey.self] == .contextual }) else {
            return standardSize
        }
        let contextualSize = contextual.sizeThatFits(.unspecified)
        guard contextualSize.width > 0 else { return standardSize }
        return CGSize(
            width: standardSize.width + spacing + contextualSize.width,
            height: max(standardSize.height, contextualSize.height)
        )
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let standard = subviews.last(where: { $0[RoleKey.self] == .standard })
        let standardSize = standard?.sizeThatFits(.unspecified) ?? .zero
        if contextualTrailing {
            standard?.place(
                at: CGPoint(x: bounds.minX, y: bounds.midY),
                anchor: .leading,
                proposal: .unspecified
            )
            for subview in subviews where subview[RoleKey.self] == .contextual {
                subview.place(
                    at: CGPoint(x: bounds.minX + standardSize.width + spacing, y: bounds.midY),
                    anchor: .leading,
                    proposal: .unspecified
                )
            }
        } else {
            standard?.place(
                at: CGPoint(x: bounds.maxX, y: bounds.midY),
                anchor: .trailing,
                proposal: .unspecified
            )
            let standardMinX = bounds.maxX - standardSize.width
            for subview in subviews where subview[RoleKey.self] == .contextual {
                subview.place(
                    at: CGPoint(x: standardMinX - spacing, y: bounds.midY),
                    anchor: .trailing,
                    proposal: .unspecified
                )
            }
        }
    }
}
