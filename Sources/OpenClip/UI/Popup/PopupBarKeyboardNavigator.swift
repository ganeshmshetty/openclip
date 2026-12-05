// PopupBarKeyboardNavigator.swift
// OpenClip
//
// Pure state and stepping logic for keyboard navigation across the main popup bar
// (contextual + paginated standard actions, or inline completions) and open group sub-bars.
import AppKit
import SwiftUI
import Core

public enum PopupKeyboardFocusZone: Equatable, Sendable {
    case mainBar
    case subBar
}

public struct PopupKeyboardMainSlot: Equatable {
    public let action: any Action
    public let actionID: String
    public let isGroup: Bool
    /// Nil for contextual-island items visible on every page; non-nil switches to that standard page.
    public let page: Int?
    public let localIndex: Int

    public static func == (lhs: PopupKeyboardMainSlot, rhs: PopupKeyboardMainSlot) -> Bool {
        lhs.actionID == rhs.actionID
            && lhs.isGroup == rhs.isGroup
            && lhs.page == rhs.page
            && lhs.localIndex == rhs.localIndex
    }
}

public struct PopupKeyboardSubSlot: Equatable {
    public let action: any Action
    public let actionID: String
    public let page: Int
    public let localIndex: Int

    public static func == (lhs: PopupKeyboardSubSlot, rhs: PopupKeyboardSubSlot) -> Bool {
        lhs.actionID == rhs.actionID
            && lhs.page == rhs.page
            && lhs.localIndex == rhs.localIndex
    }
}

public struct PopupBarNavigationLayout: Equatable {
    public let slots: [PopupKeyboardMainSlot]
    public let completions: [String]
    public let inCompletionMode: Bool
    public let contextualCount: Int
    public let standardPageCounts: [Int]
    public let contextualIslandTrailing: Bool
    public let showsInlineCompletionChevron: Bool
    public let showSearchAllActions: Bool

    public init(
        slots: [PopupKeyboardMainSlot] = [],
        completions: [String] = [],
        inCompletionMode: Bool = false,
        contextualCount: Int = 0,
        standardPageCounts: [Int] = [],
        contextualIslandTrailing: Bool = false,
        showsInlineCompletionChevron: Bool = false,
        showSearchAllActions: Bool = false
    ) {
        self.slots = slots
        self.completions = completions
        self.inCompletionMode = inCompletionMode
        self.contextualCount = contextualCount
        self.standardPageCounts = standardPageCounts
        self.contextualIslandTrailing = contextualIslandTrailing
        self.showsInlineCompletionChevron = showsInlineCompletionChevron
        self.showSearchAllActions = showSearchAllActions
    }

    public var itemCount: Int {
        inCompletionMode ? completions.count : slots.count
    }

    public var isEmpty: Bool { itemCount == 0 }

    /// Builds navigable main-bar slots across contextual actions and all standard pages, skipping `displayOnly` badges.
    @MainActor
    public static func build(
        contextualActions: [any Action],
        standardPages: [[any Action]],
        contextualIslandTrailing: Bool,
        showsInlineCompletionChevron: Bool,
        showSearchAllActions: Bool = false,
        inCompletionMode: Bool = false,
        completions: [String] = []
    ) -> PopupBarNavigationLayout {
        let pages = standardPages.isEmpty ? [[]] : standardPages
        if inCompletionMode {
            return PopupBarNavigationLayout(
                slots: [],
                completions: completions,
                inCompletionMode: true,
                contextualCount: contextualActions.count,
                standardPageCounts: pages.map(\.count),
                contextualIslandTrailing: contextualIslandTrailing,
                showsInlineCompletionChevron: showsInlineCompletionChevron,
                showSearchAllActions: showSearchAllActions
            )
        }

        func makeContextualSlots() -> [PopupKeyboardMainSlot] {
            contextualActions.enumerated().compactMap { offset, action in
                guard !action.chrome.displayOnly else { return nil }
                return PopupKeyboardMainSlot(
                    action: action,
                    actionID: action.id,
                    isGroup: action.opensSubActions,
                    page: nil,
                    localIndex: offset
                )
            }
        }

        func makeStandardSlots() -> [PopupKeyboardMainSlot] {
            var result: [PopupKeyboardMainSlot] = []
            for (pageIndex, pageActions) in pages.enumerated() {
                for (offset, action) in pageActions.enumerated() {
                    guard !action.chrome.displayOnly else { continue }
                    result.append(PopupKeyboardMainSlot(
                        action: action,
                        actionID: action.id,
                        isGroup: action.opensSubActions,
                        page: pageIndex,
                        localIndex: offset
                    ))
                }
            }
            return result
        }

        let orderedSlots = contextualIslandTrailing
            ? makeStandardSlots() + makeContextualSlots()
            : makeContextualSlots() + makeStandardSlots()

        return PopupBarNavigationLayout(
            slots: orderedSlots,
            completions: completions,
            inCompletionMode: false,
            contextualCount: contextualActions.count,
            standardPageCounts: pages.map(\.count),
            contextualIslandTrailing: contextualIslandTrailing,
            showsInlineCompletionChevron: showsInlineCompletionChevron,
            showSearchAllActions: showSearchAllActions
        )
    }

    public func resolvedTarget(
        at linearIndex: Int,
        currentPage: Int
    ) -> (target: PopupHoverTarget, effectivePage: Int, barSlotIndex: Int?) {
        if inCompletionMode {
            guard linearIndex >= 0, linearIndex < completions.count else {
                return (.completion(0), currentPage, nil)
            }
            return (.completion(linearIndex), currentPage, nil)
        }

        let slot = slots[linearIndex]
        let clampedCurrent = max(0, min(currentPage, max(0, standardPageCounts.count - 1)))
        let effectivePage = slot.page ?? clampedCurrent
        let pageActionCount = standardPageCounts.indices.contains(effectivePage) ? standardPageCounts[effectivePage] : 0
        let totalPages = max(1, standardPageCounts.count)
        let leadingChevron = showsInlineCompletionChevron ? 1 : 0
        let trailingChevrons = (effectivePage > 0 ? 1 : 0) + (effectivePage < totalPages - 1 ? 1 : 0)
        let standardSlotCount = leadingChevron + pageActionCount + trailingChevrons + (showSearchAllActions ? 1 : 0)

        if slot.page == nil {
            let visibleIndex = contextualIslandTrailing ? (pageActionCount + slot.localIndex) : slot.localIndex
            let contextualStart = contextualIslandTrailing ? standardSlotCount : 0
            return (.action(visibleIndex), effectivePage, contextualStart + slot.localIndex)
        } else {
            let visibleIndex = contextualIslandTrailing ? slot.localIndex : (contextualCount + slot.localIndex)
            let standardStart = contextualIslandTrailing ? 0 : contextualCount
            return (.action(visibleIndex), effectivePage, standardStart + leadingChevron + slot.localIndex)
        }
    }

    /// Resolves a mouse-hovered target back to its navigable linear index when active, or `nil` for chevrons/search.
    public func linearIndex(for target: PopupHoverTarget, currentPage: Int) -> Int? {
        if inCompletionMode {
            guard case .completion(let idx) = target, idx >= 0, idx < completions.count else { return nil }
            return idx
        }
        guard case .action(let visibleIndex) = target else { return nil }
        return slots.firstIndex { slot in
            let resolved = resolvedTargetForSlot(slot, currentPage: currentPage)
            return resolved == .action(visibleIndex)
        }
    }

    /// Resolves a 1-based shortcut digit (`1...9`) on the currently visible page to its index in `slots` (or completion index).
    public func linearIndex(forVisibleDigit digit: Int, currentPage: Int) -> Int? {
        guard (1...9).contains(digit) else { return nil }
        let zeroBased = digit - 1
        if inCompletionMode {
            return zeroBased < completions.count ? zeroBased : nil
        }

        let clampedPage = max(0, min(currentPage, max(0, standardPageCounts.count - 1)))
        let contextualIndices = slots.indices.filter { slots[$0].page == nil }
        let pageIndices = slots.indices.filter { slots[$0].page == clampedPage }
        let visibleOrderedIndices = contextualIslandTrailing
            ? (pageIndices + contextualIndices)
            : (contextualIndices + pageIndices)
        guard zeroBased < visibleOrderedIndices.count else { return nil }
        return visibleOrderedIndices[zeroBased]
    }

    private func resolvedTargetForSlot(_ slot: PopupKeyboardMainSlot, currentPage: Int) -> PopupHoverTarget {
        let clampedCurrent = max(0, min(currentPage, max(0, standardPageCounts.count - 1)))
        let pageActionCount = standardPageCounts.indices.contains(clampedCurrent) ? standardPageCounts[clampedCurrent] : 0
        if slot.page == nil {
            return .action(contextualIslandTrailing ? (pageActionCount + slot.localIndex) : slot.localIndex)
        }
        guard slot.page == clampedCurrent else { return .action(-1) }
        return .action(contextualIslandTrailing ? slot.localIndex : (contextualCount + slot.localIndex))
    }
}

public struct PopupSubBarNavigationLayout: Equatable {
    public let groupID: String
    public let slots: [PopupKeyboardSubSlot]

    public init(groupID: String = "", slots: [PopupKeyboardSubSlot] = []) {
        self.groupID = groupID
        self.slots = slots
    }

    public var isEmpty: Bool { slots.isEmpty }

    @MainActor
    public static func build(groupID: String, subPages: [[any Action]]) -> PopupSubBarNavigationLayout {
        var slots: [PopupKeyboardSubSlot] = []
        for (pageIndex, pageActions) in subPages.enumerated() {
            for (offset, action) in pageActions.enumerated() {
                guard !action.chrome.displayOnly else { continue }
                slots.append(PopupKeyboardSubSlot(
                    action: action,
                    actionID: action.id,
                    page: pageIndex,
                    localIndex: offset
                ))
            }
        }
        return PopupSubBarNavigationLayout(groupID: groupID, slots: slots)
    }

    /// Resolves a 1-based shortcut digit (`1...9`) on the current sub-bar page to its index in `slots`.
    public func slotIndex(forVisibleDigit digit: Int, page: Int) -> Int? {
        guard (1...9).contains(digit) else { return nil }
        let visibleIndices = slots.indices.filter { slots[$0].page == page }
        let zeroBased = digit - 1
        guard zeroBased < visibleIndices.count else { return nil }
        return visibleIndices[zeroBased]
    }
}

public struct PopupKeyboardNavigationState: Equatable, Sendable {
    public var isActive: Bool = false
    public var zone: PopupKeyboardFocusZone = .mainBar
    public var mainBarLinearIndex: Int = 0
    public var mainBarPage: Int = 0
    public var mainBarTarget: PopupHoverTarget? = nil
    public var focusedMainActionID: String? = nil
    public var focusedMainSlotIndex: Int? = nil
    public var subBarLinearIndex: Int = 0
    public var subBarPage: Int = 0
    public var subBarTarget: PopupHoverTarget? = nil
    public var focusedSubActionID: String? = nil
    public var suppressAutoSubBarForGroupID: String? = nil
    /// True while Command is held during bar keyboard navigation, revealing `1…9` hints and enabling `⌘1…⌘9`.
    public var isCommandHintsActive: Bool = false

    public init() {}

    /// Enters keyboard navigation on the first navigable action of `currentPage`.
    @discardableResult
    public mutating func focusFirst(in layout: PopupBarNavigationLayout, currentPage: Int = 0) -> Bool {
        guard !layout.isEmpty else { return false }
        isActive = true
        zone = .mainBar
        suppressAutoSubBarForGroupID = nil
        clearSubBarFocus()
        let initialIndex = layout.linearIndex(forVisibleDigit: 1, currentPage: currentPage) ?? 0
        applyMainIndex(initialIndex, in: layout, currentPage: currentPage)
        return true
    }

    /// Focuses the first navigable action on `page` when manual chevron pagination changes the visible page.
    @discardableResult
    public mutating func selectMainBarPage(_ page: Int, in layout: PopupBarNavigationLayout) -> Bool {
        guard !layout.isEmpty else { return false }
        let targetIndex = layout.linearIndex(forVisibleDigit: 1, currentPage: page) ?? 0
        isActive = true
        zone = .mainBar
        suppressAutoSubBarForGroupID = nil
        clearSubBarFocus()
        applyMainIndex(targetIndex, in: layout, currentPage: page)
        return true
    }

    /// Moves horizontally on the main bar, wrapping at either end.
    @discardableResult
    public mutating func stepMainBar(delta: Int, in layout: PopupBarNavigationLayout) -> Bool {
        let count = layout.itemCount
        guard count > 0 else { return false }
        let start = isActive ? mainBarLinearIndex : 0
        let next = ((start + delta) % count + count) % count
        isActive = true
        zone = .mainBar
        if let prevID = focusedMainActionID,
           !layout.inCompletionMode,
           layout.slots[next].actionID != prevID {
            suppressAutoSubBarForGroupID = nil
        }
        clearSubBarFocus()
        applyMainIndex(next, in: layout, currentPage: mainBarPage)
        return true
    }

    /// Steps into the active sub-bar and focuses its first navigable item.
    @discardableResult
    public mutating func enterSubBar(in subLayout: PopupSubBarNavigationLayout) -> Bool {
        guard !subLayout.isEmpty else { return false }
        isActive = true
        zone = .subBar
        suppressAutoSubBarForGroupID = nil
        applySubIndex(0, in: subLayout)
        return true
    }

    /// Focuses the first navigable item on `page` when cursor chevron pagination changes the sub-bar page.
    @discardableResult
    public mutating func selectSubBarPage(_ page: Int, in subLayout: PopupSubBarNavigationLayout) -> Bool {
        guard !subLayout.isEmpty else { return false }
        isActive = true
        zone = .subBar
        suppressAutoSubBarForGroupID = nil
        if let targetIndex = subLayout.slots.firstIndex(where: { $0.page == page }) {
            applySubIndex(targetIndex, in: subLayout)
        } else {
            subBarPage = max(0, page)
            subBarTarget = nil
            focusedSubActionID = nil
        }
        return true
    }

    /// Moves horizontally across all sub-bar items/pages, wrapping at either end.
    @discardableResult
    public mutating func stepSubBar(delta: Int, in subLayout: PopupSubBarNavigationLayout) -> Bool {
        let count = subLayout.slots.count
        guard count > 0 else { return false }
        let start = zone == .subBar ? subBarLinearIndex : 0
        let next = ((start + delta) % count + count) % count
        isActive = true
        zone = .subBar
        applySubIndex(next, in: subLayout)
        return true
    }

    /// Leaves `.subBar` back to the focused parent slot on `.mainBar`.
    public mutating func exitSubBar(suppressAutoOpen: Bool) {
        if suppressAutoOpen {
            suppressAutoSubBarForGroupID = focusedMainActionID
        }
        zone = .mainBar
        clearSubBarFocus()
    }

    /// Jumps main-bar keyboard focus directly to a known linear slot index.
    @discardableResult
    public mutating func selectMainBar(linearIndex: Int, in layout: PopupBarNavigationLayout) -> Bool {
        guard linearIndex >= 0, linearIndex < layout.itemCount else { return false }
        isActive = true
        zone = .mainBar
        suppressAutoSubBarForGroupID = nil
        clearSubBarFocus()
        applyMainIndex(linearIndex, in: layout, currentPage: mainBarPage)
        return true
    }

    /// Syncs main-bar page/target when a visible layout changes without stealing focus.
    public mutating func resyncMainBar(in layout: PopupBarNavigationLayout, currentPage: Int) {
        guard isActive else { return }
        guard !layout.isEmpty else {
            self = PopupKeyboardNavigationState()
            return
        }
        if !layout.inCompletionMode,
           let actionID = focusedMainActionID,
           let matchedIndex = layout.slots.firstIndex(where: { $0.actionID == actionID }) {
            applyMainIndex(matchedIndex, in: layout, currentPage: currentPage)
        } else {
            let clamped = max(0, min(mainBarLinearIndex, layout.itemCount - 1))
            applyMainIndex(clamped, in: layout, currentPage: currentPage)
        }
    }

    private mutating func applyMainIndex(_ index: Int, in layout: PopupBarNavigationLayout, currentPage: Int) {
        mainBarLinearIndex = index
        let resolved = layout.resolvedTarget(at: index, currentPage: currentPage)
        mainBarTarget = resolved.target
        mainBarPage = resolved.effectivePage
        focusedMainSlotIndex = resolved.barSlotIndex
        focusedMainActionID = layout.inCompletionMode ? nil : layout.slots[index].actionID
    }

    private mutating func applySubIndex(_ index: Int, in subLayout: PopupSubBarNavigationLayout) {
        let slot = subLayout.slots[index]
        subBarLinearIndex = index
        subBarPage = slot.page
        subBarTarget = .subAction(slot.localIndex)
        focusedSubActionID = slot.actionID
    }

    private mutating func clearSubBarFocus() {
        subBarLinearIndex = 0
        subBarPage = 0
        subBarTarget = nil
        focusedSubActionID = nil
    }
}

extension Action {
    /// Group rows and the AI Tools launcher own a sub-bar; normal rows execute directly.
    @MainActor
    var opensSubActions: Bool {
        gesturePolicy.singleClick == .openSubActions || chrome.launchesAI
    }
}

public enum PopupKeyboardDigitResolver {
    private static let keyCodeDigits: [UInt16: Int] = [
        // Top-row ANSI physical digit keys (consistent on AZERTY / QWERTZ / CJK IMEs).
        18: 1, 19: 2, 20: 3, 21: 4, 23: 5, 22: 6, 26: 7, 28: 8, 25: 9,
        // Numeric keypad 1...9.
        83: 1, 84: 2, 85: 3, 86: 4, 87: 5, 88: 6, 89: 7, 91: 8, 92: 9,
    ]

    /// Extracts `1...9` when Command (or Command+Shift) is held; rejects Option/Control chords and unmodified digits.
    public static func digit(for event: NSEvent) -> Int? {
        let modifiers = event.modifierFlags
            .intersection(.deviceIndependentFlagsMask)
            .subtracting([.capsLock, .function, .numericPad, .help])
        guard modifiers == .command || modifiers == [.command, .shift] else { return nil }

        if let chars = event.charactersIgnoringModifiers, chars.count == 1,
           let scalar = chars.unicodeScalars.first,
           scalar.value >= 0x31 && scalar.value <= 0x39 {
            return Int(scalar.value - 0x30)
        }
        return keyCodeDigits[event.keyCode]
    }
}

/// Compact 1...9 digit hint pinned to the corner of active-zone buttons during keyboard navigation.
struct KeyboardShortcutHintBadge: View {
    let digit: Int
    let scale: CGFloat
    let isHovered: Bool
    let colorScheme: ColorScheme

    var body: some View {
        Text("\(digit)")
            .font(.system(size: 8.5 * scale, weight: .semibold, design: .rounded).monospacedDigit())
            .foregroundColor(
                isHovered
                    ? Color.white.opacity(0.92)
                    : (colorScheme == .dark ? Color.white.opacity(0.68) : Color.black.opacity(0.58))
            )
            .padding(.top, 2.5 * scale)
            .padding(.trailing, 3.5 * scale)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}
