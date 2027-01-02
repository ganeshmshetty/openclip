// FloatingBarMorph.swift
// OpenClip
//
// Coordinates horizontal panel pre-expansion, shrink-hold, unrounded anchor latching,
// hit-test exclusion of transparent margins, and deterministic settle timing during pagination.
import AppKit
import SwiftUI
import Core

public enum WidthTarget: Sendable, Equatable {
    case card(CGFloat)
    case panel(CGFloat)
    case measured

    func resolvedWidth(shadowInset: CGFloat) -> CGFloat? {
        switch self {
        case .card(let width):
            guard width.isFinite, width > 0 else { return nil }
            let inset = (shadowInset.isFinite && shadowInset > 0) ? shadowInset : 0
            let total = width + 2 * inset
            return (total.isFinite && total > 0) ? total : nil
        case .panel(let width):
            guard width.isFinite, width > 0 else { return nil }
            return width
        case .measured:
            return nil
        }
    }
}

public struct FloatingBarMorphLayout: Equatable, Sendable {
    public let containerWidth: CGFloat
    public let anchor: FloatingPanelHorizontalAnchor
    /// Optional 0...1 fractional alignment across the card while pinned under the cursor.
    public let anchorFraction: CGFloat?

    public init(
        containerWidth: CGFloat,
        anchor: FloatingPanelHorizontalAnchor,
        anchorFraction: CGFloat? = nil
    ) {
        self.containerWidth = containerWidth
        self.anchor = anchor
        self.anchorFraction = anchorFraction
    }
}

public extension FloatingPanelHorizontalAnchor {
    var swiftUIAlignment: Alignment {
        switch self {
        case .left:
            return .leading
        case .right:
            return .trailing
        case .center, .none:
            return .center
        }
    }
}

@MainActor
public struct FloatingBarMorphHost {
    public var currentFrame: @MainActor () -> NSRect
    public var screenFrame: @MainActor () -> NSRect?
    public var applyFrame: @MainActor (NSRect, _ display: Bool) -> Void
    public var measureFittingSize: @MainActor () -> CGSize?
    public var currentPointerX: @MainActor () -> CGFloat?
    public var onDidSettle: @MainActor () -> Void

    public init(
        currentFrame: @escaping @MainActor () -> NSRect,
        screenFrame: @escaping @MainActor () -> NSRect?,
        applyFrame: @escaping @MainActor (NSRect, _ display: Bool) -> Void,
        measureFittingSize: @escaping @MainActor () -> CGSize?,
        currentPointerX: @escaping @MainActor () -> CGFloat? = { nil },
        onDidSettle: @escaping @MainActor () -> Void = {}
    ) {
        self.currentFrame = currentFrame
        self.screenFrame = screenFrame
        self.applyFrame = applyFrame
        self.measureFittingSize = measureFittingSize
        self.currentPointerX = currentPointerX
        self.onDidSettle = onDidSettle
    }
}

public struct FloatingBarMorphCancellable {
    public var cancel: @MainActor () -> Void

    public init(cancel: @escaping @MainActor () -> Void) {
        self.cancel = cancel
    }
}

@MainActor
private final class MorphCancelFlag {
    var isCancelled = false
}

public struct FloatingBarMorphClock: Sendable {
    public var nextTurn: @MainActor @Sendable (@escaping @MainActor () -> Void) -> FloatingBarMorphCancellable
    public var after: @MainActor @Sendable (Duration, @escaping @MainActor () -> Void) -> FloatingBarMorphCancellable

    public init(
        nextTurn: @escaping @MainActor @Sendable (@escaping @MainActor () -> Void) -> FloatingBarMorphCancellable,
        after: @escaping @MainActor @Sendable (Duration, @escaping @MainActor () -> Void) -> FloatingBarMorphCancellable
    ) {
        self.nextTurn = nextTurn
        self.after = after
    }

    public static let live = FloatingBarMorphClock(
        nextTurn: { action in
            let flag = MorphCancelFlag()
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard !flag.isCancelled else { return }
                    action()
                }
            }
            return FloatingBarMorphCancellable {
                flag.isCancelled = true
            }
        },
        after: { duration, action in
            let task = Task { @MainActor in
                do {
                    try await Task.sleep(for: duration)
                } catch {
                    return
                }
                guard !Task.isCancelled else { return }
                action()
            }
            return FloatingBarMorphCancellable {
                task.cancel()
            }
        }
    )
}

@MainActor
public final class FloatingBarMorph: ObservableObject {
    public static let detached = FloatingBarMorph(host: nil)

    private let host: FloatingBarMorphHost?
    private let clock: FloatingBarMorphClock
    private let reduceMotion: @MainActor () -> Bool
    public let shadowInset: CGFloat
    public let screenPadding: CGFloat
    public let settleDelay: Duration

    public private(set) var anchor: FloatingPanelHorizontalAnchor
    @Published public private(set) var activeLayout: FloatingBarMorphLayout?
    public var isMorphing: Bool { activeLayout != nil }
    /// True during the one-turn gap between pre-expansion and committing the incoming page content.
    public var isAwaitingCommit: Bool { commitHandle != nil }

    private struct CursorPin: Equatable, Sendable {
        let screenX: CGFloat
        let fraction: CGFloat
    }

    private var generation: UInt64 = 0
    private var commitHandle: FloatingBarMorphCancellable?
    private var settleHandle: FloatingBarMorphCancellable?
    /// Unrounded anchor edge/center in panel coordinates, latched to prevent cumulative 1 pt rounding drift.
    private var anchorCoordinate: CGFloat?
    /// Latched cursor screen-X and 0...1 fractional card position during cursor-pinned swipes.
    private var cursorPin: CursorPin?
    private static let cursorPinReLatchTolerance: CGFloat = 1.0
    private static let cursorPinMaxOutsideSlack: CGFloat = 60.0
    private var visibleContentWidth: CGFloat?
    private var latestMeasuredWidth: CGFloat?
    private var lastObservedContentWidth: CGFloat?
    private var pendingTargetWidth: CGFloat?
    private var isApplyingInternalFrame = false
    private var isSettling = false

    public init(
        host: FloatingBarMorphHost? = nil,
        clock: FloatingBarMorphClock = .live,
        reduceMotion: @escaping @MainActor () -> Bool = {
            NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        },
        shadowInset: CGFloat = PopupMetrics.popupShadowInset,
        screenPadding: CGFloat = PopupMetrics.popupPadding,
        settleDelay: Duration = .milliseconds(220),
        initialAnchor: FloatingPanelHorizontalAnchor = .none
    ) {
        self.host = host
        self.clock = clock
        self.reduceMotion = reduceMotion
        self.shadowInset = shadowInset
        self.screenPadding = screenPadding
        self.settleDelay = settleDelay
        self.anchor = initialAnchor
        if initialAnchor != .none, let frame = host?.currentFrame(), frame.width > 0 {
            self.anchorCoordinate = Self.coordinate(for: frame, anchor: initialAnchor)
        }
    }

    public func paginate(
        to target: WidthTarget,
        anchor newAnchor: FloatingPanelHorizontalAnchor,
        pinUnderCursor: Bool = false,
        commit: @escaping @MainActor () -> Void
    ) {
        generation &+= 1
        let currentGen = generation
        cancelPendingHandles()

        guard let host else {
            setAnchor(newAnchor)
            clearMorphState()
            commit()
            return
        }

        let currentFrame = host.currentFrame()
        let screenFrame = host.screenFrame()
        if pinUnderCursor, let pointerX = host.currentPointerX(), pointerX.isFinite, currentFrame.width > 0 {
            updateCursorPin(for: pointerX, currentFrame: currentFrame, fallbackAnchor: newAnchor)
        } else {
            cursorPin = nil
            updateAnchorForTransition(newAnchor, frame: currentFrame)
        }

        if reduceMotion() {
            clearMorphState()
            commit()
            return
        }

        guard let rawTargetWidth = target.resolvedWidth(shadowInset: shadowInset) else {
            clearMorphState()
            commit()
            return
        }

        let clampedTargetWidth = HorizontalAnchorClamper.clampedWidth(
            rawTargetWidth,
            screenFrame: screenFrame,
            padding: screenPadding
        )
        guard clampedTargetWidth.isFinite, clampedTargetWidth > 0, currentFrame.width > 0 else {
            clearMorphState()
            commit()
            return
        }

        let delta = clampedTargetWidth - currentFrame.width
        if delta > 0.5 {
            let maxAllowed: CGFloat
            if let pin = cursorPin {
                maxAllowed = Self.maxCursorPinnedWidth(
                    pin: pin,
                    in: screenFrame,
                    shadowInset: shadowInset,
                    padding: screenPadding
                )
            } else {
                maxAllowed = maxAnchoredWidth(for: currentFrame, anchor: newAnchor, in: screenFrame)
            }
            let exceededAnchorHeadroom = clampedTargetWidth > maxAllowed + 0.5
            // When the incoming page cannot fit at the current anchor without sliding on screen,
            // pre-expand to the full clamped target at its final screen-clamped origin instead of
            // clipping inside the smaller anchor headroom until settle.
            let preExpandedWidth = exceededAnchorHeadroom ? clampedTargetWidth : min(clampedTargetWidth, maxAllowed)
            guard preExpandedWidth > currentFrame.width + 0.5 else {
                clearMorphState()
                commit()
                return
            }

            let previousVisible = visibleContentWidth ?? currentFrame.width
            visibleContentWidth = min(previousVisible, preExpandedWidth)
            latestMeasuredWidth = nil
            pendingTargetWidth = preExpandedWidth
            activeLayout = FloatingBarMorphLayout(
                containerWidth: preExpandedWidth,
                anchor: newAnchor,
                anchorFraction: cursorPin?.fraction
            )

            let proposed = NSRect(
                x: currentFrame.origin.x,
                y: currentFrame.origin.y,
                width: preExpandedWidth,
                height: currentFrame.height
            )
            let constrained = constrainFrameInternal(
                proposed,
                currentFrame: currentFrame,
                screenFrame: screenFrame,
                enforceActiveLayout: true
            )
            applyFrameInternally(constrained, display: false, using: host)
            if exceededAnchorHeadroom {
                if let pin = cursorPin {
                    let inset = (shadowInset.isFinite && shadowInset > 0) ? shadowInset : 0
                    let card = Self.safeInsetRect(constrained, inset: inset)
                    if card.width > 0 {
                        let clampedFraction = min(max((pin.screenX - card.minX) / card.width, 0), 1)
                        cursorPin = CursorPin(screenX: pin.screenX, fraction: clampedFraction)
                        activeLayout = FloatingBarMorphLayout(
                            containerWidth: preExpandedWidth,
                            anchor: newAnchor,
                            anchorFraction: clampedFraction
                        )
                    }
                } else {
                    anchorCoordinate = Self.coordinate(for: constrained, anchor: newAnchor)
                }
            }

            commitHandle = clock.nextTurn { [weak self] in
                guard let self, self.generation == currentGen else { return }
                self.commitHandle = nil
                commit()
            }
            settleHandle = clock.after(settleDelay) { [weak self] in
                guard let self, self.generation == currentGen else { return }
                self.settle(for: currentGen)
            }
        } else if delta < -0.5 {
            visibleContentWidth = clampedTargetWidth
            latestMeasuredWidth = nil
            pendingTargetWidth = clampedTargetWidth
            activeLayout = FloatingBarMorphLayout(
                containerWidth: currentFrame.width,
                anchor: newAnchor,
                anchorFraction: cursorPin?.fraction
            )

            commit()

            settleHandle = clock.after(settleDelay) { [weak self] in
                guard let self, self.generation == currentGen else { return }
                self.settle(for: currentGen)
            }
        } else {
            clearMorphState()
            commit()
        }
    }

    public func contentDidMeasure(_ size: CGSize) {
        guard size.width.isFinite, size.width > 0 else { return }
        // Ignore stale pre-commit reports of the outgoing page while a grow commit is queued.
        guard commitHandle == nil else { return }
        latestMeasuredWidth = size.width
        lastObservedContentWidth = size.width
        if let activeLayout {
            visibleContentWidth = min(size.width, activeLayout.containerWidth)
        }
    }

    public func setAnchor(_ newAnchor: FloatingPanelHorizontalAnchor) {
        cursorPin = nil
        if newAnchor == .none {
            anchor = .none
            anchorCoordinate = nil
            return
        }
        let changed = newAnchor != anchor
        let previousAnchor = anchor
        anchor = newAnchor
        if changed || anchorCoordinate == nil, let frame = host?.currentFrame(), frame.width > 0 {
            let referenceRect = visibleOuterRect(in: frame, alignedBy: previousAnchor)
            anchorCoordinate = Self.coordinate(for: referenceRect, anchor: newAnchor)
        }
    }

    public func reset(anchor newAnchor: FloatingPanelHorizontalAnchor = .none) {
        generation &+= 1
        cancelPendingHandles()
        clearMorphState()
        lastObservedContentWidth = nil
        anchorCoordinate = nil
        cursorPin = nil
        anchor = newAnchor
    }

    public func constrainFrame(_ proposed: NSRect, currentFrame: NSRect, screenFrame: NSRect?) -> NSRect {
        constrainFrameInternal(
            proposed,
            currentFrame: currentFrame,
            screenFrame: screenFrame,
            enforceActiveLayout: !isSettling
        )
    }

    public func clickableRect(in bounds: NSRect) -> NSRect {
        let inset = (shadowInset.isFinite && shadowInset > 0) ? shadowInset : 0
        guard let visible = visibleContentWidth,
              visible.isFinite,
              visible > 0,
              visible < bounds.width - 0.5 else {
            return Self.safeInsetRect(bounds, inset: inset)
        }

        let clampedVisible = min(visible, bounds.width)
        let alignedX = alignedOriginX(
            containerWidth: bounds.width,
            containerMinX: bounds.minX,
            visibleWidth: clampedVisible,
            alignedBy: anchor
        )
        let activeOuter = NSRect(
            x: max(bounds.minX, min(alignedX, bounds.maxX - clampedVisible)),
            y: bounds.minY,
            width: clampedVisible,
            height: bounds.height
        )
        return Self.safeInsetRect(activeOuter, inset: inset)
    }

    public func measuredFittingSize(from rawFittingSize: CGSize) -> CGSize {
        guard let activeLayout else { return rawFittingSize }
        return CGSize(
            width: max(rawFittingSize.width, activeLayout.containerWidth),
            height: rawFittingSize.height
        )
    }

    public func maxAnchoredWidth(
        for frame: NSRect,
        anchor targetAnchor: FloatingPanelHorizontalAnchor,
        in screenFrame: NSRect?
    ) -> CGFloat {
        let coord: CGFloat? = (targetAnchor == anchor) ? anchorCoordinate : nil
        return Self.maxAnchoredWidth(
            for: frame,
            anchor: targetAnchor,
            anchorCoordinate: coord,
            in: screenFrame,
            padding: screenPadding
        )
    }

    public nonisolated static func maxAnchoredWidth(
        for frame: NSRect,
        anchor: FloatingPanelHorizontalAnchor,
        in screenFrame: NSRect?,
        padding: CGFloat = PopupMetrics.popupPadding
    ) -> CGFloat {
        maxAnchoredWidth(
            for: frame,
            anchor: anchor,
            anchorCoordinate: nil,
            in: screenFrame,
            padding: padding
        )
    }

    private nonisolated static func maxAnchoredWidth(
        for frame: NSRect,
        anchor: FloatingPanelHorizontalAnchor,
        anchorCoordinate: CGFloat?,
        in screenFrame: NSRect?,
        padding: CGFloat
    ) -> CGFloat {
        guard let screenFrame else { return .greatestFiniteMagnitude }
        let safePadding = (padding.isFinite && padding > 0) ? padding : 0
        let minX = screenFrame.minX + safePadding
        let maxX = screenFrame.maxX - safePadding
        let fullSpan = max(0, maxX - minX)
        guard frame.width > 0 else { return fullSpan }
        let coord = anchorCoordinate ?? coordinate(for: frame, anchor: anchor)
        let raw: CGFloat
        switch anchor {
        case .left:
            raw = maxX - (coord ?? frame.minX)
        case .right:
            raw = (coord ?? frame.maxX) - minX
        case .center:
            let midX = coord ?? frame.midX
            raw = min(midX - minX, maxX - midX) * 2
        case .none:
            raw = fullSpan
        }
        return max(0, min(raw, fullSpan))
    }

    private nonisolated static func coordinate(
        for frame: NSRect,
        anchor: FloatingPanelHorizontalAnchor
    ) -> CGFloat? {
        guard frame.width > 0 else { return nil }
        switch anchor {
        case .none: return nil
        case .center: return frame.midX
        case .left: return frame.minX
        case .right: return frame.maxX
        }
    }

    private nonisolated static func safeInsetRect(_ rect: NSRect, inset: CGFloat) -> NSRect {
        guard rect.width > inset * 2, rect.height > inset * 2 else {
            return .zero
        }
        return rect.insetBy(dx: inset, dy: inset)
    }

    private func visibleOuterRect(in frame: NSRect, alignedBy currentAnchor: FloatingPanelHorizontalAnchor) -> NSRect {
        guard let visible = visibleContentWidth,
              visible.isFinite,
              visible > 0,
              visible < frame.width - 0.5 else {
            return frame
        }
        let clampedVisible = min(visible, frame.width)
        let alignedX = alignedOriginX(
            containerWidth: frame.width,
            containerMinX: frame.minX,
            visibleWidth: clampedVisible,
            alignedBy: currentAnchor
        )
        return NSRect(
            x: max(frame.minX, min(alignedX, frame.maxX - clampedVisible)),
            y: frame.minY,
            width: clampedVisible,
            height: frame.height
        )
    }

    private func alignedOriginX(
        containerWidth: CGFloat,
        containerMinX: CGFloat,
        visibleWidth: CGFloat,
        alignedBy currentAnchor: FloatingPanelHorizontalAnchor
    ) -> CGFloat {
        if let fraction = activeLayout?.anchorFraction {
            return containerMinX + max(0, containerWidth - visibleWidth) * fraction
        }
        switch currentAnchor {
        case .left:
            return containerMinX
        case .right:
            return containerMinX + containerWidth - visibleWidth
        case .center, .none:
            return containerMinX + (containerWidth - visibleWidth) / 2
        }
    }

    private func updateCursorPin(
        for pointerX: CGFloat,
        currentFrame: NSRect,
        fallbackAnchor: FloatingPanelHorizontalAnchor
    ) {
        let withinRange = pointerX >= currentFrame.minX - Self.cursorPinMaxOutsideSlack
            && pointerX <= currentFrame.maxX + Self.cursorPinMaxOutsideSlack
        guard withinRange else {
            cursorPin = nil
            updateAnchorForTransition(fallbackAnchor, frame: currentFrame)
            return
        }
        if let existing = cursorPin, abs(pointerX - existing.screenX) <= Self.cursorPinReLatchTolerance {
            anchor = fallbackAnchor
            return
        }
        let inset = (shadowInset.isFinite && shadowInset > 0) ? shadowInset : 0
        let visibleOuter = visibleOuterRect(in: currentFrame, alignedBy: anchor)
        let visibleCard = Self.safeInsetRect(visibleOuter, inset: inset)
        let fraction: CGFloat
        if visibleCard.width > 0 {
            fraction = min(max((pointerX - visibleCard.minX) / visibleCard.width, 0), 1)
        } else {
            fraction = 0.5
        }
        anchor = fallbackAnchor
        cursorPin = CursorPin(screenX: pointerX, fraction: fraction)
        anchorCoordinate = Self.coordinate(for: visibleOuter, anchor: fallbackAnchor)
    }

    private nonisolated static func maxCursorPinnedWidth(
        pin: CursorPin,
        in screenFrame: NSRect?,
        shadowInset: CGFloat,
        padding: CGFloat
    ) -> CGFloat {
        guard let screenFrame else { return .greatestFiniteMagnitude }
        let inset = (shadowInset.isFinite && shadowInset > 0) ? shadowInset : 0
        let leftRoom = max(0, pin.screenX - (screenFrame.minX + padding + inset))
        let rightRoom = max(0, (screenFrame.maxX - padding - inset) - pin.screenX)
        let maxCardLeft = pin.fraction > 0 ? leftRoom / pin.fraction : .greatestFiniteMagnitude
        let maxCardRight = pin.fraction < 1 ? rightRoom / (1 - pin.fraction) : .greatestFiniteMagnitude
        let maxCard = min(maxCardLeft, maxCardRight)
        guard maxCard.isFinite else { return .greatestFiniteMagnitude }
        return maxCard + 2 * inset
    }

    private func updateAnchorForTransition(_ newAnchor: FloatingPanelHorizontalAnchor, frame: NSRect) {
        if newAnchor == .none {
            anchor = .none
            anchorCoordinate = nil
            return
        }
        if newAnchor != anchor || anchorCoordinate == nil {
            let referenceRect = visibleOuterRect(in: frame, alignedBy: anchor)
            anchor = newAnchor
            anchorCoordinate = Self.coordinate(for: referenceRect, anchor: newAnchor)
        }
    }

    private func constrainFrameInternal(
        _ proposed: NSRect,
        currentFrame: NSRect,
        screenFrame: NSRect?,
        enforceActiveLayout: Bool
    ) -> NSRect {
        var result = proposed
        var targetWidth = HorizontalAnchorClamper.clampedWidth(
            proposed.size.width,
            screenFrame: screenFrame,
            padding: screenPadding
        )

        if enforceActiveLayout, let activeLayout {
            let floorWidth = HorizontalAnchorClamper.clampedWidth(
                activeLayout.containerWidth,
                screenFrame: screenFrame,
                padding: screenPadding
            )
            targetWidth = max(targetWidth, floorWidth)
        }

        result.size.width = targetWidth

        guard currentFrame.width > 0, anchor != .none, abs(targetWidth - currentFrame.width) > 0.5 else {
            return result
        }

        let unconstrainedX: CGFloat
        if let pin = cursorPin {
            let inset = (shadowInset.isFinite && shadowInset > 0) ? shadowInset : 0
            let targetCardWidth = max(0, targetWidth - 2 * inset)
            unconstrainedX = pin.screenX - pin.fraction * targetCardWidth - inset
        } else if let anchorCoordinate {
            switch anchor {
            case .none:
                unconstrainedX = proposed.origin.x
            case .center:
                unconstrainedX = anchorCoordinate - targetWidth / 2
            case .left:
                unconstrainedX = anchorCoordinate
            case .right:
                unconstrainedX = anchorCoordinate - targetWidth
            }
        } else {
            unconstrainedX = HorizontalAnchorClamper.horizontalOrigin(
                width: targetWidth,
                currentFrame: currentFrame,
                proposedMinX: proposed.origin.x,
                anchor: anchor,
                screenFrame: nil,
                padding: screenPadding
            )
        }

        if let screenFrame {
            let minX = screenFrame.minX + screenPadding
            let maxX = screenFrame.maxX - targetWidth - screenPadding
            result.origin.x = maxX >= minX ? max(minX, min(unconstrainedX, maxX)) : minX
        } else {
            result.origin.x = unconstrainedX
        }

        if isSettling {
            let clamped = result.origin.x.rounded()
            if let screenFrame {
                let minX = screenFrame.minX + screenPadding
                let maxX = screenFrame.maxX - targetWidth - screenPadding
                result.origin.x = maxX >= minX ? max(minX, min(clamped, maxX)) : minX
            } else {
                result.origin.x = clamped
            }
        }

        return result
    }

    private func applyFrameInternally(_ frame: NSRect, display: Bool, using host: FloatingBarMorphHost) {
        guard !isApplyingInternalFrame else { return }
        isApplyingInternalFrame = true
        defer { isApplyingInternalFrame = false }
        host.applyFrame(frame, display)
    }

    private func settle(for expectedGeneration: UInt64) {
        guard generation == expectedGeneration, let host else { return }
        settleHandle = nil
        let currentFrame = host.currentFrame()
        let screenFrame = host.screenFrame()

        let candidateWidth: CGFloat
        if let measured = latestMeasuredWidth, measured.isFinite, measured > 0 {
            candidateWidth = measured
        } else if let fit = host.measureFittingSize(), fit.width.isFinite, fit.width > 0,
                  lastObservedContentWidth == nil
                      || abs(fit.width - (activeLayout?.containerWidth ?? -1)) > 0.5 {
            candidateWidth = fit.width
        } else if let last = lastObservedContentWidth, last.isFinite, last > 0 {
            candidateWidth = last
        } else if let pending = pendingTargetWidth, pending.isFinite, pending > 0 {
            candidateWidth = pending
        } else {
            candidateWidth = currentFrame.width
        }

        let settledWidth = max(0, HorizontalAnchorClamper.clampedWidth(
            candidateWidth,
            screenFrame: screenFrame,
            padding: screenPadding
        )).rounded(.up)

        if currentFrame.width > 0, abs(currentFrame.width - settledWidth) > 0.5 {
            let proposed = NSRect(
                x: currentFrame.origin.x,
                y: currentFrame.origin.y,
                width: settledWidth,
                height: currentFrame.height
            )
            isSettling = true
            let constrained = constrainFrameInternal(
                proposed,
                currentFrame: currentFrame,
                screenFrame: screenFrame,
                enforceActiveLayout: false
            )
            applyFrameInternally(constrained, display: true, using: host)
            isSettling = false
        }
        clearMorphState()

        host.onDidSettle()
    }

    private func cancelPendingHandles() {
        commitHandle?.cancel()
        commitHandle = nil
        settleHandle?.cancel()
        settleHandle = nil
    }

    private func clearMorphState() {
        activeLayout = nil
        visibleContentWidth = nil
        latestMeasuredWidth = nil
        pendingTargetWidth = nil
    }
}

private struct FloatingBarMorphAlignmentLayout: Layout {
    let fraction: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let child = subviews.first else { return .zero }
        let childSize = child.sizeThatFits(.unspecified)
        return CGSize(
            width: proposal.width ?? childSize.width,
            height: proposal.height ?? childSize.height
        )
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let child = subviews.first else { return }
        let childSize = child.sizeThatFits(.unspecified)
        let x = bounds.minX + max(0, bounds.width - childSize.width) * fraction
        child.place(at: CGPoint(x: x, y: bounds.midY), anchor: .leading, proposal: .unspecified)
    }
}

private struct FloatingBarMorphContainerModifier: ViewModifier {
    @ObservedObject var morph: FloatingBarMorph

    func body(content: Content) -> some View {
        let measured = content
            .background(
                GeometryReader { proxy in
                    Color.clear
                        .onAppear {
                            morph.contentDidMeasure(proxy.size)
                        }
                        .onChange(of: proxy.size) { _, newSize in
                            morph.contentDidMeasure(newSize)
                        }
                }
            )
        Group {
            if let layout = morph.activeLayout, let fraction = layout.anchorFraction {
                FloatingBarMorphAlignmentLayout(fraction: fraction) {
                    measured
                }
                .frame(width: layout.containerWidth)
            } else {
                measured
                    .frame(
                        width: morph.activeLayout?.containerWidth,
                        alignment: morph.activeLayout?.anchor.swiftUIAlignment ?? .center
                    )
            }
        }
        .coordinateSpace(name: "popupHoverSpace")
    }
}

public extension View {
    /// Measures the wrapped view's outer (shadow-inset-included) width, holds the alignment frame
    /// during morphs, and keeps `popupHoverSpace` anchored outside the alignment frame.
    func floatingBarMorphContainer(_ morph: FloatingBarMorph) -> some View {
        modifier(FloatingBarMorphContainerModifier(morph: morph))
    }
}
